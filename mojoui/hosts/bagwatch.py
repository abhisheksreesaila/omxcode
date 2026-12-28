"""omxplorer Server: watched folders of ROS 2 bags become fleets on their own (robotics round 1, S2).

    OMX_WATCH="bags\\nrobots/spot"   (one folder under OMX_DATA_DIR a line; scripts/omxplorer-server --watch bags --watch robots/spot)

A thread of the server looks at each watched folder every few seconds. A bag (a subfolder holding .mcap/.db3 files, or such
a file) is read once nothing in it has changed for STABLE_S seconds, by a process of its own (hosts/fleet_ingest_main.mojo:
CPU only, at most 6 cores, nice 10), one bag at a time; a crash there is that bag's failure, not the server's. A bag whose
file names, sizes and times are those of the last read (by the same reader) is skipped, a failed one too: touch it to try again.

Whoever can write to the share chooses what is read, so: links under a watched folder are never followed, and nothing but
plain files is read (both reported as failed); the reader and the join run through bagjail.py, with limits on memory,
processor time, wall time and file size, and (where the system has Landlock) no way to any file but the bag's and its own output;
nothing is read while the state's disk has under MIN_FREE left. Whatever goes wrong with one bag fails that bag; what goes wrong
with a folder is said on its line in the Data Folder drawer, tried again after RETRY_S, and holds up no other folder. A folder has
MAX_BAGS bags at most, a fleet a size (bagjoin.py) and all a folder keeps here a share of the disk: over it bags are left out by
name, those already in the fleet last. A bag left out keeps no tables; it is read again when one of the fleet's goes or changes.

Nothing is ever written under OMX_DATA_DIR. Everything goes to OMX_STATE_DIR/fleets:
    <name>                  → .versions/<name>/<stamp>: runs.csv, moments.csv, stops.csv, skipped.csv, story.json, ingest_report.json.
                              A link, swapped by one rename, so a reader sees a whole old fleet or a whole new one; the
                              version before stays for tabs that opened it. bag_dir and bag_file are relative to OMX_DATA_DIR
                              (a shared investigation carries them): join them with it to find the file.
    <name>.ingest.jsonl     every batch: its counts and the bags it read, a line each (.1: the 5 MB before)
    .bags/<name>/<sha256>/  one bag's own tables and result (its fingerprint decides whether it's read again)
"""
import csv
import fcntl
import hashlib
import json
import os
import platform
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

import bagjail
import bagjoin
from bagjoin import TABLES

BAG_EXTS = (".mcap", ".db3")
CORES = 6
STABLE_S = 10.0  # nothing in a bag changed for this long: whole
POLL_S = 5.0
BAG_MAX_S = 300  # one bag's longest read, on the clock and of the processor
ADDRESSES = 4 << 30  # a reader's least address space: its runtime sets aside far more than it uses, and ends under about 3 GB
MEMORY = 8 << 30  # a reader's most, or half the machine's when that is less
MAX_BAGS = 2000  # in one watched folder
FILES_MAX = 10_000  # in one bag's folder
TURN_S = 60  # how long one folder's bags are read before the others have their turn
MIN_FREE = 1 << 30  # what stays free on the disk that holds the state (its key and shares too)
TOPICS_SAID = 50  # skipped topics named in a report (skipped.csv has them all)
JOINS = 3  # tries at one fleet in one look
LOG_MAX = 5 << 20
RETRY_S = (30, 300, 3600)  # after a folder's fleet failed once, twice, more often
FULL = "the server's disk is nearly full: bags are read again once there is room"
LATE = "the folder has more than {:,} bags: not read"
SHARES = 6  # what a folder keeps, in fleets: its bags' tables, as much again while they are read, two versions, the next one
KEEP_VERSIONS = 2  # (a tab reads its tables as it opens the fleet; one that is two new fleets late opens it again)


class Stopped(Exception):
    """The reader was told to stop (the server is stopping, or someone ended it): no bag's fault, tried again."""


class NoRoom(Exception):
    """The disk is too full to read a bag: nobody's fault, tried again."""


def _utc():
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _unfinished(name):
    """A file still being copied: rsync's (.name.Xy12Zz), and the usual .part and .tmp."""
    return name.startswith(".") or name.lower().endswith((".part", ".tmp"))


def shown(text):
    """A name from the disk as text that every page and JSON can carry: what isn't UTF-8, or can't be printed, as \ufffd."""
    text = text.encode("utf-8", "surrogateescape").decode("utf-8", "replace")
    return "".join(c if c.isprintable() else "\ufffd" for c in text)


def _write_json(path, value):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(value, indent=1) + "\n")
    os.replace(tmp, path)


def fleet_name(rel):
    """robots/spot → robots-spot: one plain file name, never hidden, never a path."""
    name = re.sub(r"[^A-Za-z0-9._-]+", "-", rel).strip(".-")
    return name[:100]


class Watch:
    """One watched folder: what's in it, what was read, and the fleet they make."""

    def __init__(self, owner, rel, folder):
        self.owner, self.rel, self.folder = owner, rel, folder
        self.under = os.path.relpath(folder, owner.data)  # (the same, but for the data folder itself: ".")
        self.name = fleet_name(rel)
        self.bags_dir = owner.root / ".bags" / self.name
        self.versions = owner.root / ".versions" / self.name
        self.link = owner.root / self.name
        self.seen = {}  # bag → (everything in it, since when)
        self.first = True
        self.reading = ""  # the bag being read now
        self.results = {}  # bag → its result.json, as last read
        self.last = self.report()  # the last report
        self.taken = {b.get("bag") for b in self.last.get("bags", []) if b.get("error") != LATE.format(MAX_BAGS)}  # (first in a folder with too many)
        self.unlisted = 0  # bags over MAX_BAGS that aren't even named
        self.tries = 0  # looks in a row that failed
        self.error = ""  # why the folder's fleet isn't kept up now ("": it is)
        self.again = 0.0  # (not looked at before then)
        self.said = self._said(self.last)  # the drawer's line, as of the last report (asked for on the server's own loop)

    # ---- what's there

    def _link(self, path):
        """Why the link at `path` isn't followed. Whoever can write to the share could point one anywhere the server
        can read, so none is: not a run's folder, not a bag's file."""
        real, root = os.path.realpath(path), str(self.folder).rstrip("/") + "/"
        return "a link: not read (what it points at is read by its own name)" if real.startswith(root) else bagjail.LINK

    def _entry(self, here, name):
        """(every file with its size and time, the bag's own files, a problem) for one name in the folder (open as `here`);
        None: no bag. Asked of the open folder, never by path: a folder swapped for a link meanwhile isn't followed."""
        path = os.path.join(self.folder, name)
        st = os.stat(name, dir_fd=here, follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode):  # (said, never opened)
            bag = name.lower().endswith(BAG_EXTS) or os.path.isdir(path)
            return ([("", st.st_size, st.st_mtime_ns)], [], self._link(path)) if bag else None
        if stat.S_ISDIR(st.st_mode):
            inner = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=here)
            try:
                names = sorted(os.listdir(inner))
                if len(names) > FILES_MAX:
                    return ([("", len(names), st.st_mtime_ns)], [("", 0, st.st_mtime_ns)], f"more than {FILES_MAX:,} files in it") if any(n.lower().endswith(BAG_EXTS) for n in names) else None
                stats = [(n, os.stat(n, dir_fd=inner, follow_symlinks=False)) for n in names]
            finally:
                os.close(inner)
            if not any(n.lower().endswith(BAG_EXTS) for n, _ in stats if not _unfinished(n)):
                return None
        elif name.lower().endswith(BAG_EXTS):
            stats = [("", st)]
            for beside in (f"{name}-wal", f"{name}-shm") if name.lower().endswith(".db3") else ():
                try:
                    stats.append((beside, os.stat(beside, dir_fd=here, follow_symlinks=False)))
                except FileNotFoundError:
                    pass
        else:
            return None
        top, every, own, problem = st.st_mode, [], [], ""
        for n, st in stats:
            read = n == "" or n.lower().endswith((*BAG_EXTS, ".db3-wal", ".db3-shm")) or n == "metadata.yaml"  # (the reader opens nothing else)
            if not stat.S_ISREG(st.st_mode):
                if read and not _unfinished(n):
                    problem = (n + ": " if n else "") + (self._link(os.path.join(path if stat.S_ISDIR(top) else self.folder, n)) if stat.S_ISLNK(st.st_mode) else
                                                         "a folder, not a file" if stat.S_ISDIR(st.st_mode) else "not a regular file (a pipe, a socket or a device)")
                continue
            if n.endswith(".db3-wal") and st.st_size > 0:  # (SQLite would write beside it to read it, and without it messages are missing)
                problem = f"{n}: the recording wasn't closed (its last messages are still in this file)"
            every.append((n, st.st_size, st.st_mtime_ns))
            if not _unfinished(n):
                own.append((n, st.st_size, st.st_mtime_ns))
        return every, own, problem

    def scan(self):
        """{bag: (fingerprint, bytes, problem, whole)}, or None when the folder can't be read (a share that went away, a
        link now)."""
        try:
            held = bagjail.beneath(self.owner.data, self.under)
            try:
                here = os.open(".", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC, dir_fd=held)
            finally:
                os.close(held)
        except OSError:
            return None
        found, now, late, self.unlisted = {}, time.monotonic(), 0, 0
        try:
            names = sorted(n for n in os.listdir(here) if not _unfinished(n))
            if len(names) > MAX_BAGS:  # (those already in the fleet keep their place)
                names.sort(key=lambda n: shown(n) not in self.taken)
            for name in names:
                if len(found) - late >= MAX_BAGS:
                    try:
                        bag = name.lower().endswith(BAG_EXTS) or stat.S_ISDIR(os.lstat(name, dir_fd=here).st_mode)
                    except OSError:  # (gone meanwhile)
                        continue
                    if bag:
                        if late < 100:
                            why = LATE.format(MAX_BAGS)
                            found[name] = (hashlib.sha256(why.encode()).hexdigest(), 0, why, True)
                            late += 1
                        else:
                            self.unlisted += 1
                    continue
                try:
                    entry = self._entry(here, name)
                except OSError:  # (gone or renamed while we looked: the next look sees it as it is)
                    self.seen.pop(name, None)
                    continue
                if entry is None:
                    continue
                every, own, problem = entry
                if self.seen.get(name, (None, 0))[0] != every:
                    self.seen[name] = (every, now)
                whole = now - self.seen[name][1] >= self.owner.stable_s
                mark = hashlib.sha256(json.dumps([self.owner.reader_id, own, problem]).encode()).hexdigest()
                found[name] = (mark, sum(size for _, size, _ in own), problem, whole)
        except OSError:
            return None
        finally:
            os.close(here)
        self.seen = {k: v for k, v in self.seen.items() if k in found}
        self.taken = {shown(b) for b, f in found.items() if f[2] != LATE.format(MAX_BAGS)}
        return found

    # ---- what was read

    def part(self, bag):
        return self.bags_dir / hashlib.sha256(os.fsencode(bag)).hexdigest()

    def result(self, bag):
        if bag not in self.results:
            try:
                self.results[bag] = json.loads((self.part(bag) / "result.json").read_text())
            except (OSError, ValueError):
                return {}
        return self.results[bag]

    def current(self):
        """The fleet's folder now (inside the fleets folder, or None)."""
        real = Path(os.path.realpath(self.link))
        return real if real.is_dir() and real.parent == Path(os.path.realpath(self.versions)) else None

    def report(self):
        try:
            return json.loads((self.link / "ingest_report.json").read_text())
        except (OSError, ValueError):
            return {}

    # ---- one look

    def look(self):
        found = self.scan()
        if not found:  # (nothing there: an unmounted share looks just like this, so a fleet already read stays)
            return
        self.results = {b: r for b, r in self.results.items() if b in found}
        old = {bag: self.result(bag) for bag in found}
        changed = [b for b in found if old[b].get("fingerprint") != found[b][0]]
        due = [b for b in changed if found[b][3]]
        there = {self.part(b).name for b in found if b not in due}
        if any(p not in there for p in self.last.get("in_fleet", {})) or self.last.get("limits", self.owner.limits) != self.owner.limits:
            for b in [b for b in found if old[b].get("left_out") and b not in due]:  # (one of the fleet's went or changed: there may be room)
                self.results[b] = old[b] = {**old[b], "fingerprint": ""}  # (to be read again, at a later look when this one's turn ends first)
                _write_json(self.part(b) / "result.json", old[b])
                if found[b][3]:
                    due.append(b)
        kept = [b for b in found if b not in due and old[b]]  # (one still being copied over keeps its last read meanwhile)
        built = self.last.get("made_of", "") if self.current() else self.made_of({})  # (no fleet yet, or it was taken away: one of nothing)
        if not due and self.made_of({b: old[b] for b in kept}) == built and (not self.first or changed):
            return
        self.first = False
        self.batch(found, due, kept)

    @staticmethod
    def made_of(results):
        return hashlib.sha256(json.dumps(sorted((b, r["fingerprint"], bool(r.get("left_out"))) for b, r in results.items())).encode()).hexdigest()

    def in_fleet(self, results):
        return {self.part(b).name: r["fingerprint"] for b, r in results.items() if r.get("status") in ("ok", "partial") and not r.get("left_out")}

    def tables_bytes(self, bag):
        size = 0
        for t in TABLES:
            try:
                size += (self.part(bag) / t).stat().st_size
            except OSError:
                pass
        return size

    def leave_out(self, bag, why):
        """The fleet has no room for a bag: said, and its tables go (small bags can make large ones)."""
        self.results[bag] = {**self.result(bag), "left_out": why}
        _write_json(self.part(bag) / "result.json", self.results[bag])
        for t in TABLES:
            (self.part(bag) / t).unlink(missing_ok=True)

    def batch(self, found, due, kept):
        """Reads the bags due, puts the fleet together again when any of its bags changed or went, and reports."""
        started, t0 = _utc(), time.monotonic()
        read, share, held = [], self.owner.share(), sum(self.tables_bytes(b) for b in self.results)
        for bag in due:
            if self.owner.stopping.is_set():
                return
            if read and (time.monotonic() - t0 > TURN_S or held > 2 * share):  # (the rest at the next look, after the other folders' turn, and once those too many are left out)
                break
            self.reading = bag
            try:
                held -= self.tables_bytes(bag)
                self.read(bag, *found[bag][:3], share)
                held += self.tables_bytes(bag)
            finally:
                self.reading = ""
            read.append(bag)
        kept += [b for b in due if b not in read and self.result(b)]
        self.put_together(found, read, kept, started, t0, share)

    def put_together(self, found, due, kept, started, t0, share):
        """The fleet and the report from the bags' results. A bag the fleet has no room for is left out of it and failed in
        the report."""
        names = sorted(due + kept)
        for _ in range(JOINS):  # (what doesn't fit is worked out at once; only a limit that was hit all the same takes a round each)
            results = {b: self.result(b) for b in names}
            fleet = self.in_fleet(results)
            report = self.reported(results, due, fleet, started)
            if self.current() is not None and self.last.get("in_fleet") == fleet and self.last.get("limits") == self.owner.limits:  # (the same bags under the same limits as before: the same fleet, a new report)
                report["finished_at"], report["total_ms"] = _utc(), round((time.monotonic() - t0) * 1000)
                _write_json(self.current() / "ingest_report.json", report)
                break
            bad = self.build([b for b in names if self.part(b).name in fleet], report, t0, share)
            if not bad:
                break
            for b, why in bad.items():
                self.leave_out(b, self.owner.without_paths(why))
        else:
            raise RuntimeError("the bags' tables don't fit in one fleet")
        self.last = report
        for d in self.bags_dir.iterdir() if self.bags_dir.is_dir() else []:  # (bags that are gone)
            if d.name not in {self.part(b).name for b in found}:
                shutil.rmtree(d, ignore_errors=True)
        self.said = self._said(report)
        log = self.owner.root / f"{self.name}.ingest.jsonl"
        if log.exists() and log.stat().st_size > LOG_MAX:
            os.replace(log, log.with_name(log.name + ".1"))
        with open(log, "a") as f:
            f.write(json.dumps({**{k: v for k, v in report.items() if k != "in_fleet"}, "bags": [b for b in report["bags"] if not b["unchanged"]]}) + "\n")
        print(json.dumps({"event": "ingest", **{k: v for k, v in report.items() if k not in ("bags", "made_of", "in_fleet", "limits")}}), flush=True)

    def reported(self, results, due, fleet, started):
        made = self.made_of(results)
        results = {b: {**r, "status": "failed", "error": r["left_out"]} if r.get("left_out") else r for b, r in results.items()}

        def count(status, among):
            return sum(results[b].get("status") == status for b in among)

        return {
            "watch": self.rel, "fleet": self.name, "started_at": started, "finished_at": "", "total_ms": 0,
            "bags_ok": count("ok", due), "bags_partial": count("partial", due), "bags_failed": count("failed", due),
            "bags_skipped_unchanged": sum(b not in due for b in results),
            "fleet_now": {s: count(s, results) for s in ("ok", "partial", "failed")}, "made_of": made, "in_fleet": fleet, "limits": self.owner.limits,
            "bags": [dict({k: v for k, v in r.items() if k not in ("fingerprint", "left_out")}, unchanged=b not in due) for b, r in results.items()],
        }

    def read(self, bag, mark, size, problem, share=bagjoin.MAX_BYTES):
        """One bag → its own folder of tables and result.json, put in place whole. Whatever goes wrong with it is its result
        (but for a full disk, NoRoom, and a stop halfway, Stopped: it's read again)."""
        part = self.part(bag)
        tmp = part.with_name(part.name + ".tmp")
        shutil.rmtree(tmp, ignore_errors=True)
        tmp.mkdir(parents=True)
        t0 = time.monotonic()
        said, skipped = {}, []
        if not problem:
            most = self.owner.room(min(self.owner.table_max, share), 4)
            problem = self.owner.run([self.owner.reader, "read", str(self.folder), os.path.join(self.folder, bag), str(tmp)], tmp, most,
                                     [[self.owner.data, os.path.join(self.under, bag)]])
            try:
                said = self._answer(tmp / "bag.json")
                if not problem:
                    skipped = self._skipped(tmp / "skipped.csv")
            except Exception as e:
                problem = problem or f"the reader left no result ({e})"
        error = self.owner.without_paths(said["error"] if said.get("error") else problem)
        status = "failed" if problem else ("partial" if skipped or error else "ok")  # (read, with an error: a file of it left out)
        result = {
            "bag": shown(bag), "status": status, "splits_read": said.get("splits_read", 0), "bytes": size,
            "duration_s": round(said.get("duration_s", 0), 3), "messages_read": said.get("messages_read", 0),
            "cameras": said.get("cameras", 0), "skipped_topics": skipped[:TOPICS_SAID], "more_skipped": max(0, len(skipped) - TOPICS_SAID),
            "ingest_ms": round((time.monotonic() - t0) * 1000), "error": error, "fingerprint": mark,
        }
        _write_json(tmp / "result.json", result)
        shutil.rmtree(part, ignore_errors=True)
        os.replace(tmp, part)
        self.results[bag] = result

    @staticmethod
    def _answer(path):
        """bag.json, held to its shape."""
        with open(path, "rb") as f:
            said = json.loads(f.read(1 << 20).decode("utf-8", "replace"))
        kinds = {"error": str, "splits_read": int, "duration_s": (int, float), "messages_read": int, "cameras": int}
        if not isinstance(said, dict) or any(not isinstance(said[k], kind) for k, kind in kinds.items() if k in said):
            raise ValueError("not its shape")
        return said

    @staticmethod
    def _skipped(path):
        csv.field_size_limit(bagjoin.FIELD_MAX)
        with bagjoin.open_table(path) as f:
            return [{**{k: shown(r[k])[:200] for k in ("topic", "type", "encoding", "reason")}, "messages": int(r["messages"])} for r in csv.DictReader(f)]

    def build(self, bags, report, t0, share):
        """The bags' tables as one fleet in a new version, then the link swapped to it → {bag: why it can't be in}, and
        nothing changed."""
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%f")
        tmp, new = self.versions / f".{stamp}.tmp", self.versions / stamp
        tmp.mkdir(parents=True)
        try:
            if bags:
                _write_json(tmp / "join.json", {"parts": [str(self.part(b)) for b in bags], "data": self.owner.data, "most": self.owner.table_max, "all": share, "memory": self.owner.table_memory,
                                                "kept": [k for k, b in enumerate(bags) if self.last.get("in_fleet", {}).get(self.part(b).name) == self.result(b)["fingerprint"]]})
                most = self.owner.room(self.owner.table_max + (1 << 20), len(TABLES))
                why = self.owner.run([sys.executable, "-I", os.path.abspath(bagjoin.__file__), str(tmp)], tmp, most, [[str(self.owner.root), f".bags/{self.name}"]])
                said = json.loads((tmp / "join.json").read_text() or "{}")
                (tmp / "join.json").unlink()
                if why and most < self.owner.table_max and "too large" in why:
                    raise NoRoom(FULL)
                if why and said.get("largest") is None:
                    raise RuntimeError(f"the bags' tables weren't put together: {why}")
                bad = {said["largest"]: f"left out: the fleet couldn't be put together with it ({why})"} if why else said["bad"]
                if bad:
                    return {bags[int(k)]: why for k, why in bad.items()}
                why = self.owner.run([self.owner.reader, "story", shown(self.rel), str(tmp)], tmp, most, [])  # (its words name the folder as the team knows it, not the server's path)
                if why:
                    raise RuntimeError(f"the fleet's story: {why}")
            report["finished_at"], report["total_ms"] = _utc(), round((time.monotonic() - t0) * 1000)
            _write_json(tmp / "ingest_report.json", report)
            os.replace(tmp, new)
        finally:  # (put in place, or half made: nothing is left to fill the disk)
            shutil.rmtree(tmp, ignore_errors=True)
        link = self.owner.root / f".{self.name}.link"
        link.unlink(missing_ok=True)
        link.symlink_to(os.path.relpath(new, self.owner.root))
        os.replace(link, self.link)
        for d in sorted(self.versions.iterdir())[:-KEEP_VERSIONS]:
            shutil.rmtree(d, ignore_errors=True)
        return {}

    @staticmethod
    def _said(r):
        """The Data Folder drawer's line for a report: counts, when, and what wasn't read (no server path in it)."""
        now = r.get("fleet_now", {})
        problems = []
        for b in r.get("bags", []):
            if b.get("status") == "failed":
                problems.append(f"{b['bag']}: {b['error']}")
            elif b.get("status") == "partial":
                if names := b["skipped_topics"]:
                    more = len(names) - 10 + b.get("more_skipped", 0)
                    problems.append(f"{b['bag']}: not read: " + ", ".join(f"{t['topic']} ({t['reason']})" for t in names[:10]) + (f" and {more} more" if more > 0 else ""))
                if b["error"]:
                    problems.append(f"{b['bag']}: {b['error']}")
        return {
            "ok": now.get("ok", 0), "partial": now.get("partial", 0), "failed": now.get("failed", 0), "finished_at": r.get("finished_at", ""),
            "problems": [p[:600] for p in problems[:20]], "more_problems": max(0, len(problems) - 20),
        }

    def line(self):
        """What the drawer shows now (asked on the server's own loop: no report is read here)."""
        said, error, more = self.said, self.error, self.unlisted
        return {"name": self.name, **said, "problems": ([f"Not kept up to date: {error}"] if error else []) + said["problems"]
                + ([f"and {more:,} more bags: " + LATE.format(MAX_BAGS)] if more else []),
                "reading": shown(self.reading), "ready": self.story() is not None}

    def story(self):
        """The fleet's story.json, by its real path (so a tab reads one version throughout), or None."""
        here = self.current()
        return here / "story.json" if here and (here / "story.json").is_file() else None


class BagWatcher:
    def __init__(self, data_dir, state_dir, watches, reader, stable_s=STABLE_S):
        """Raises ValueError, in plain words, for a watch that isn't a folder under data_dir."""
        if data_dir is None:
            raise ValueError("--watch needs --data")
        self.data = os.path.realpath(data_dir)
        self.root = Path(os.path.realpath(state_dir)) / "fleets"
        self.table_memory = int(os.environ.get("OMX_TABLE_MEMORY") or 0)  # (what a tab may take to open one: a fleet nobody could open is no use)
        self.table_max = bagjoin.MAX_BYTES
        self.limits = [self.table_memory, self.table_max]
        self.reader, self.stable_s, self.poll_s = str(Path(reader).resolve()), stable_s, min(POLL_S, stable_s / 2)
        if not os.access(self.reader, os.X_OK):
            raise ValueError(f"--watch needs the bag reader at {reader}: scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o {reader}")
        if self.inside(str(self.root)):
            raise ValueError(f"the state folder ({state_dir}) is inside the data folder: nothing is written there")
        self.reader_id = hashlib.sha256(Path(self.reader).read_bytes()).hexdigest()  # (a new reader reads everything again)
        self.stopping, self.child, self.lock = threading.Event(), None, None
        for d in (self.root, self.root / ".bags", self.root / ".versions"):
            d.mkdir(parents=True, exist_ok=True)
            os.chmod(d, 0o700)
        self._try_out()
        self.watches = {}
        for rel in watches:
            folder = os.path.realpath(os.path.join(self.data, rel))
            if os.path.isabs(rel) or not self.inside(folder):
                raise ValueError(f"--watch {rel}: name a folder inside {data_dir}")
            w = Watch(self, os.path.relpath(folder, self.data), Path(folder))
            if folder == self.data:
                w = Watch(self, os.path.basename(self.data), Path(folder))
            if not w.name or w.name in self.watches:
                raise ValueError(f"--watch {rel}: another watch is called {w.name!r} already" if w.name else f"--watch {rel}: no name to call it by")
            self.watches[w.name] = w

    def inside(self, path):
        real = os.path.realpath(path)
        return real == self.data or real.startswith(self.data.rstrip("/") + "/")

    def without_paths(self, text):
        """A reader's words without the server's own folders."""
        return shown(text.replace(self.data.rstrip("/") + "/", "").replace(str(self.root) + "/", ""))[:500]

    # ---- the programs it runs (bagjail.py)

    def _try_out(self):
        """The limits hold and the reader starts under them, or ValueError: nobody's bags are read without."""
        self.memory = max(512 << 20, min(MEMORY, bagjail.memory() // 2))
        self.landlock = bagjail.landlock_version() > 0
        try:
            needs = subprocess.run(["ldd", self.reader], capture_output=True, text=True, timeout=20).stdout  # (our own program: safe to ask)
        except (OSError, subprocess.TimeoutExpired):
            needs = ""
        libs = {os.path.dirname(x) for x in re.findall(r"=> (/\S+)", needs)} | {os.path.dirname(os.path.realpath(x)) for x in re.findall(r"=> (/\S+)", needs)}
        self.system = ["/usr", "/lib", "/lib64", "/etc/ld.so.cache", "/dev/urandom", "/sys/devices/system", "/proc/cpuinfo", "/proc/meminfo", self.reader, os.path.abspath(bagjoin.__file__),
                       sys.prefix, sys.base_prefix, os.path.realpath(sys.prefix), *sorted(libs),
                       *(p for p in os.environ.get("LD_LIBRARY_PATH", "").split(":") if p)]
        with tempfile.TemporaryDirectory(dir=self.root, prefix=".try-") as out:
            why = self.run([self.reader], out, 1 << 20, [])
        if "usage: fleet_ingest" not in why:
            raise ValueError(f"--watch: the bag reader doesn't start under its limits ({why or 'no answer'}): is it built for this machine, and is there {self.memory >> 20:,} MB of memory for it?")
        if not bagjail.has_filter():
            print(json.dumps({"event": "ingest_warning", "warning": f"no system-call filter for this processor ({platform.machine()}): the bag reader "
                              "isn't kept from sockets other than TCP, nor from sending signals"}), flush=True)
        if not self.landlock:
            print(json.dumps({"event": "ingest_warning", "warning": "this system has no Landlock: the bag reader is limited in memory, time and "
                              "disk, but not kept from the server's other files"}), flush=True)

    def room(self, most, shares):
        """How large one file may get: `most`, or its share of what the disk can spare. NoRoom when that is nothing."""
        spare = shutil.disk_usage(self.root).free - MIN_FREE
        if spare < 64 << 20:
            raise NoRoom(FULL)
        return min(most, spare // shares)

    def share(self):
        """How large one folder's fleet may be, all its tables together: a folder keeps SHARES times that at most, and what the
        disk can spare is every folder's alike, whatever any of them holds now."""
        held = 0
        for root in (self.root / ".bags", self.root / ".versions"):
            for d, _, files in os.walk(root):
                for f in files:
                    try:
                        held += os.lstat(os.path.join(d, f)).st_size
                    except OSError:
                        pass
        spare = shutil.disk_usage(self.root).free - MIN_FREE + held
        return min(self.table_max * 5 // 4, max(0, spare) // max(1, len(self.watches)) // SHARES)

    def run(self, args, out, most, read):
        """A program on `args` (a list, never a shell's words), able to read only `read` ([root, path under it]) and write
        only the folder `out`, no file over `most` bytes: "" when it worked, else why not."""
        job = {"memory": max(ADDRESSES, self.memory), "cpu": BAG_MAX_S, "file": most, "read": read, "write": str(out), "system": self.system, "landlock": self.landlock}
        env = {k: os.environ[k] for k in ("PATH", "LD_LIBRARY_PATH", "LANG") if k in os.environ}
        env |= {"HOME": str(out), "TMPDIR": str(out), "CUDA_VISIBLE_DEVICES": ""}  # (and no access key: the server's environment isn't passed on)
        with tempfile.TemporaryFile(dir=self.root) as said:  # (a file, not a pipe: what it prints has a limit too)
            p = subprocess.Popen([sys.executable, "-I", os.path.abspath(bagjail.__file__), json.dumps(job), *map(str, args)], env=env, stdin=subprocess.DEVNULL,
                                 stdout=said, stderr=subprocess.STDOUT)
            self.child = p
            try:
                if self.stopping.is_set():
                    p.kill()
                why = self._watched(p)
            finally:
                self.child = None
            said.seek(max(0, said.seek(0, 2) - 4096))
            words = said.read().decode("utf-8", "replace").strip().splitlines()
        if why:
            return why
        if self.stopping.is_set() or p.returncode in (-signal.SIGTERM, -signal.SIGINT, -signal.SIGHUP):  # (Ctrl+C and systemd tell the reader itself, maybe before the server)
            raise Stopped("the reading was stopped")
        if p.returncode == -signal.SIGXCPU:
            return f"not read in {BAG_MAX_S // 60} minutes of the processor's time"
        if p.returncode == -signal.SIGXFSZ:
            return f"its tables are too large (one over {most >> 20:,} MB)"
        if p.returncode < 0:
            return f"the reader ended with {signal.Signals(-p.returncode).name}" + (": a damaged bag, or one that needs more memory than there is" if read else "")
        return "" if p.returncode == 0 else (words or [f"the reader ended with {p.returncode}"])[-1]

    def _watched(self, p):
        """Waits for a program: "" when it ended by itself, else why it was ended (the clock; the memory it holds, which an
        address-space limit doesn't measure)."""
        end = time.monotonic() + BAG_MAX_S
        while True:
            try:
                p.wait(0.2)
                return ""
            except subprocess.TimeoutExpired:
                pass
            try:
                held = int(Path(f"/proc/{p.pid}/statm").read_text().split()[1]) * os.sysconf("SC_PAGE_SIZE")
            except (OSError, ValueError, IndexError):
                held = 0
            if held > self.memory or time.monotonic() > end:
                p.kill()
                p.wait()
                return f"it needs more than {self.memory >> 20:,} MB of memory" if held > self.memory else f"not read in {BAG_MAX_S // 60} minutes"

    def lines(self):
        return [w.line() for w in self.watches.values()]

    def story(self, name):
        """The story.json of the fleet called `name` (one of the watches', looked up, never joined to a path), or None."""
        w = self.watches.get(name)
        return w.story() if w else None

    # ---- the thread

    def start(self):
        threading.Thread(target=self._loop, name="bagwatch", daemon=True).start()

    def stop(self):
        """As the server begins to stop (from its signal handler: nothing here waits): no other bag is begun, and the one being
        read is left for next time. Asked again: nothing more."""
        self.stopping.set()
        child = self.child  # (the thread empties it when the reader ends)
        if child is not None:
            child.kill()

    def look(self, w):
        """One look at one watched folder; what goes wrong is said on its line, and the next folder has its turn."""
        if time.monotonic() < w.again:
            return
        try:
            w.look()
            w.error, w.tries = "", 0
        except Exception as e:
            if self.stopping.is_set():
                return
            w.tries += 1
            wait = RETRY_S[0 if isinstance(e, (NoRoom, Stopped)) else min(w.tries, len(RETRY_S)) - 1]
            w.error, w.again = self.without_paths(str(e) or type(e).__name__), time.monotonic() + wait
            print(json.dumps({"event": "ingest_error", "fleet": w.name, "error": w.error}), flush=True)

    def _loop(self):
        try:  # (this thread's cores and niceness: its children start with them)
            os.sched_setaffinity(0, sorted(os.sched_getaffinity(0))[:CORES])
            os.setpriority(os.PRIO_PROCESS, threading.get_native_id(), 10)
        except (OSError, AttributeError):
            pass
        self.lock = open(self.root / ".lock", "w")
        waiting = False
        while not self.stopping.is_set():
            try:
                fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if not waiting:
                    print("bagwatch: another server watches with this state folder: waiting for it to stop", flush=True)
                waiting = True
                self.stopping.wait(1.0)
        for folder in [*(self.root / ".versions").glob("*/.*.tmp"), *(self.root / ".bags").glob("*/*.tmp")]:
            shutil.rmtree(folder, ignore_errors=True)  # (what a killed server left half made)
        while not self.stopping.is_set():
            for w in self.watches.values():
                self.look(w)
            self.stopping.wait(self.poll_s)


def from_environment(data_dir, state_dir, module_dir):
    """The server's watcher, or None when OMX_WATCH names nothing."""
    watches = [w.strip() for w in os.environ.get("OMX_WATCH", "").splitlines() if w.strip()]
    if not watches:
        return None
    reader = os.environ.get("OMX_FLEET_INGEST") or str(Path(module_dir) / "fleet_ingest")
    stable = float(os.environ.get("OMX_WATCH_STABLE_S", STABLE_S))
    try:
        return BagWatcher(data_dir, state_dir, watches, reader, stable_s=stable)
    except ValueError as e:
        raise SystemExit(f"omxplorer server: {e}")
