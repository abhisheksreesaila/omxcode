"""omxplorer Server: watched folders of ROS 2 bags become fleets on their own (robotics round 1, S2).

    OMX_WATCH="bags\\nrobots/spot"   (one folder under OMX_DATA_DIR a line; scripts/omxplorer-server --watch bags --watch robots/spot)

A thread of the server looks at each watched folder every few seconds. A bag (a subfolder holding .mcap/.db3 files, or such
a file) is read once nothing in it has changed for STABLE_S seconds, by a process of its own (hosts/fleet_ingest_main.mojo:
CPU only, at most 6 cores, nice 10), one bag at a time; a crash there is that bag's failure, not the server's. A bag whose
file names, sizes and times are those of the last read (by the same reader) is skipped, a failed one too: touch it to try again. Links under a watched folder are never followed: reported as failed.

Nothing is ever written under OMX_DATA_DIR. Everything goes to OMX_STATE_DIR/fleets:
    <name>                  → .versions/<name>/<stamp>: runs.csv, moments.csv, stops.csv, skipped.csv, story.json, ingest_report.json.
                              A link, swapped by one rename, so a reader sees a whole old fleet or a whole new one; the
                              version before stays for tabs that opened it.
    <name>.ingest.jsonl     every batch's report, a line each, only ever appended
    .bags/<name>/<sha256>/  one bag's own tables and result (its fingerprint decides whether it's read again)
"""
import csv
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

BAG_EXTS = (".mcap", ".db3")
TABLES = ("runs.csv", "moments.csv", "stops.csv", "skipped.csv")
CORES = 6
STABLE_S = 10.0  # nothing in a bag changed for this long: whole
POLL_S = 5.0
BAG_MAX_S = 3600.0  # one bag's longest read
KEEP_VERSIONS = 2


def _utc():
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _unfinished(name):
    """A file still being copied: rsync's (.name.Xy12Zz), and the usual .part and .tmp."""
    return name.startswith(".") or name.lower().endswith((".part", ".tmp"))


def _write_json(path, value):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(value, indent=1) + "\n")
    os.replace(tmp, path)


def fleet_name(rel):
    """robots/spot → robots-spot: one plain file name, never hidden, never a path."""
    name = re.sub(r"[^A-Za-z0-9._-]+", "-", rel).strip(".-")
    return name[:100]


def join_tables(parts, out):
    """Each bag's tables → one of each: the columns are the bags' together, in first-seen order, empty
    where a bag has none (what mojoui.fleet does for a folder read whole)."""
    for table in TABLES:
        columns = {}
        for p in parts:
            with open(p / table, newline="", encoding="utf-8") as f:
                columns.update(dict.fromkeys(next(csv.reader(f), [])))
        with open(out / table, "w", newline="", encoding="utf-8") as g:
            w = csv.DictWriter(g, list(columns), restval="", lineterminator="\n")
            w.writeheader()
            for p in parts:
                with open(p / table, newline="", encoding="utf-8") as f:
                    w.writerows(csv.DictReader(f))


class Watch:
    """One watched folder: what's in it, what was read, and the fleet they make."""

    def __init__(self, owner, rel, folder):
        self.owner, self.rel, self.folder = owner, rel, folder
        self.name = fleet_name(rel)
        self.bags_dir = owner.root / ".bags" / self.name
        self.versions = owner.root / ".versions" / self.name
        self.link = owner.root / self.name
        self.seen = {}  # bag → (everything in it, since when)
        self.first = True
        self.reading = ""  # the bag being read now

    # ---- what's there

    def _link(self, path):
        """Why `path` isn't followed ("": it's no link). Whoever can write to the share could point one anywhere the server
        can read, so none is: not a run's folder, not a bag's file."""
        if not os.path.islink(path):
            return ""
        real, root = os.path.realpath(path), str(self.folder).rstrip("/") + "/"
        return "a link: not read (what it points at is read by its own name)" if real.startswith(root) else "link outside the watched folder"

    def _entry(self, name):
        """(every file with its size and time, the bag's own files, a problem) for one name in the folder; None: no bag."""
        path = os.path.join(self.folder, name)
        if link := self._link(path):  # (said, never opened)
            st = os.lstat(path)
            bag = name.lower().endswith(BAG_EXTS) or os.path.isdir(path)
            return ([("", st.st_size, st.st_mtime_ns)], [], link) if bag else None
        if os.path.isdir(path):
            names = sorted(os.listdir(path))
            if not any(n.lower().endswith(BAG_EXTS) for n in names if not _unfinished(n)):
                return None
        elif name.lower().endswith(BAG_EXTS):
            names = [""]
        else:
            return None
        every, own, problem = [], [], ""
        for n in names:
            full = os.path.join(path, n) if n else path
            if link := self._link(full):
                if n.lower().endswith((*BAG_EXTS, ".db3-wal", ".db3-shm")) or n == "metadata.yaml":  # (the reader opens nothing else)
                    problem = f"{n}: {link}"
                continue
            st = os.stat(full)
            if not os.path.isfile(full):
                continue
            if n.endswith(".db3-wal") and st.st_size > 0:  # (SQLite would write beside it to read it, and without it messages are missing)
                problem = f"{n}: the recording wasn't closed (its last messages are still in this file)"
            every.append((n, st.st_size, st.st_mtime_ns))
            if not _unfinished(n):
                own.append((n, st.st_size, st.st_mtime_ns))
        return every, own, problem

    def scan(self):
        """{bag: (fingerprint, bytes, problem, whole)}, or None when the folder can't be read (a share that went away)."""
        if os.path.realpath(self.folder) != str(self.folder):  # (it became a link since the server started)
            return None
        try:
            names = sorted(n for n in os.listdir(self.folder) if not _unfinished(n))
        except OSError:
            return None
        found, now = {}, time.monotonic()
        for name in names:
            try:
                entry = self._entry(name)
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
        self.seen = {k: v for k, v in self.seen.items() if k in found}
        return found

    # ---- what was read

    def part(self, bag):
        return self.bags_dir / hashlib.sha256(os.fsencode(bag)).hexdigest()

    def result(self, bag):
        try:
            return json.loads((self.part(bag) / "result.json").read_text())
        except (OSError, ValueError):
            return {}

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
        old = {bag: self.result(bag) for bag in found}
        changed = [b for b in found if old[b].get("fingerprint") != found[b][0]]
        due = [b for b in changed if found[b][3]]
        kept = [b for b in found if b not in due and old[b]]  # (one still being copied over keeps its last read meanwhile)
        built = self.report().get("made_of", self.made_of({}))  # (no report yet: a fleet of nothing)
        if not due and self.made_of({b: old[b] for b in kept}) == built and (not self.first or changed):
            return
        self.first = False
        self.batch(found, due, kept, changed)

    @staticmethod
    def made_of(results):
        return hashlib.sha256(json.dumps(sorted((b, r["fingerprint"]) for b, r in results.items())).encode()).hexdigest()

    def batch(self, found, due, kept, changed):
        """Reads the bags due, puts the fleet together again when any of its bags changed or went, and reports."""
        started, t0 = _utc(), time.monotonic()
        for bag in due:
            if self.owner.stopping.is_set():
                return
            self.reading = bag
            try:
                self.read(bag, *found[bag][:3])
            finally:
                self.reading = ""
        if self.owner.stopping.is_set():
            return
        results = {b: self.result(b) for b in sorted(due + kept)}
        bags = [dict({k: v for k, v in r.items() if k != "fingerprint"}, unchanged=b not in changed) for b, r in results.items()]

        def count(status, among):
            return sum(results[b].get("status") == status for b in among)

        report = {
            "watch": self.rel, "fleet": self.name, "started_at": started, "finished_at": "", "total_ms": 0,
            "bags_ok": count("ok", due), "bags_partial": count("partial", due), "bags_failed": count("failed", due),
            "bags_skipped_unchanged": sum(b not in changed for b in results),
            "fleet_now": {s: count(s, results) for s in ("ok", "partial", "failed")},
            "made_of": self.made_of(results), "bags": bags,
        }
        here, before = self.current(), self.report().get("made_of")
        read = [self.part(b) for b, r in results.items() if r.get("status") in ("ok", "partial")]
        if here and before == report["made_of"]:  # (nothing changed: the same fleet, a new report)
            report["finished_at"], report["total_ms"] = _utc(), round((time.monotonic() - t0) * 1000)
            _write_json(here / "ingest_report.json", report)
        else:
            self.build(read, report, t0)
        for d in self.bags_dir.iterdir() if self.bags_dir.is_dir() else []:  # (bags that are gone)
            if d.name not in {self.part(b).name for b in found}:
                shutil.rmtree(d, ignore_errors=True)
        line = json.dumps(report)
        with open(self.owner.root / f"{self.name}.ingest.jsonl", "a") as f:
            f.write(line + "\n")
        print(json.dumps({"event": "ingest", **{k: v for k, v in report.items() if k not in ("bags", "made_of")}}), flush=True)

    def read(self, bag, mark, size, problem):
        """One bag → its own folder of tables and result.json, put in place whole."""
        part = self.part(bag)
        tmp = part.with_name(part.name + ".tmp")
        shutil.rmtree(tmp, ignore_errors=True)
        tmp.mkdir(parents=True)
        t0 = time.monotonic()
        said, skipped = {}, []
        if not problem:
            problem = self.owner.run(["read", str(self.folder), os.path.join(self.folder, bag), str(tmp)])
            try:
                said = json.loads((tmp / "bag.json").read_text())
            except (OSError, ValueError):
                problem = problem or "the reader left no result"
            if not problem:
                with open(tmp / "skipped.csv", newline="", encoding="utf-8") as f:
                    skipped = [{"topic": r["topic"], "type": r["type"], "encoding": r["encoding"], "reason": r["reason"],
                                "messages": int(r["messages"])} for r in csv.DictReader(f)]
        error = self.owner.without_paths(said.get("error") or problem)
        status = "failed" if problem else ("partial" if skipped or error else "ok")  # (read, with an error: a file of it left out)
        _write_json(tmp / "result.json", {
            "bag": bag, "status": status, "splits_read": said.get("splits_read", 0), "bytes": size,
            "duration_s": round(said.get("duration_s", 0), 3), "messages_read": said.get("messages_read", 0),
            "cameras": said.get("cameras", 0), "skipped_topics": skipped,
            "ingest_ms": round((time.monotonic() - t0) * 1000), "error": error, "fingerprint": mark,
        })
        if self.owner.stopping.is_set():  # (stopped halfway: not this bag's fault, so it's read again next time)
            shutil.rmtree(tmp, ignore_errors=True)
            return
        shutil.rmtree(part, ignore_errors=True)
        os.replace(tmp, part)

    def build(self, parts, report, t0):
        """The bags' tables as one fleet in a new version, then the link swapped to it."""
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%f")
        tmp, new = self.versions / f".{stamp}.tmp", self.versions / stamp
        tmp.mkdir(parents=True)
        if parts:
            join_tables(parts, tmp)
            why = self.owner.run(["story", self.rel, str(tmp)])  # (its words name the folder as the team knows it, not the server's path)
            if why:
                raise RuntimeError(f"the fleet's story: {why}")
        report["finished_at"], report["total_ms"] = _utc(), round((time.monotonic() - t0) * 1000)
        _write_json(tmp / "ingest_report.json", report)
        os.replace(tmp, new)
        link = self.owner.root / f".{self.name}.link"
        link.unlink(missing_ok=True)
        link.symlink_to(os.path.relpath(new, self.owner.root))
        os.replace(link, self.link)
        for d in sorted(self.versions.iterdir())[:-KEEP_VERSIONS]:
            shutil.rmtree(d, ignore_errors=True)

    def line(self):
        """The Data Folder drawer's line: counts, when, and what wasn't read (no server path in it)."""
        r = self.report()
        now = r.get("fleet_now", {})
        problems = []
        for b in r.get("bags", []):
            if b.get("status") == "failed":
                problems.append(f"{b['bag']}: {b['error']}")
            elif b.get("status") == "partial":
                if b["skipped_topics"]:
                    problems.append(f"{b['bag']}: not read: " + ", ".join(f"{t['topic']} ({t['reason']})" for t in b["skipped_topics"]))
                if b["error"]:
                    problems.append(f"{b['bag']}: {b['error']}")
        return {
            "name": self.name, "ok": now.get("ok", 0), "partial": now.get("partial", 0), "failed": now.get("failed", 0),
            "finished_at": r.get("finished_at", ""), "reading": self.reading, "problems": problems[:20],
            "more_problems": max(0, len(problems) - 20), "ready": self.story() is not None,
        }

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
        self.reader, self.stable_s, self.poll_s = str(Path(reader).resolve()), stable_s, min(POLL_S, stable_s / 2)
        if not os.access(self.reader, os.X_OK):
            raise ValueError(f"--watch needs the bag reader at {reader}: scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o {reader}")
        if self.inside(str(self.root)):
            raise ValueError(f"the state folder ({state_dir}) is inside the data folder: nothing is written there")
        self.reader_id = hashlib.sha256(Path(self.reader).read_bytes()).hexdigest()  # (a new reader reads everything again)
        self.stopping, self.child, self.lock = threading.Event(), None, None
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
        for d in (self.root, self.root / ".bags", self.root / ".versions"):
            d.mkdir(parents=True, exist_ok=True)
            os.chmod(d, 0o700)

    def inside(self, path):
        real = os.path.realpath(path)
        return real == self.data or real.startswith(self.data.rstrip("/") + "/")

    def without_paths(self, text):
        """A reader's words without the server's own folders."""
        return text.replace(self.data.rstrip("/") + "/", "").replace(str(self.root) + "/", "")[:500]

    def run(self, args):
        """The bag reader on `args` (a list, never a shell's words): "" when it worked, else why not."""
        env = {k: os.environ[k] for k in ("PATH", "HOME", "LD_LIBRARY_PATH", "TMPDIR", "LANG") if k in os.environ}
        env["CUDA_VISIBLE_DEVICES"] = ""  # (and no access key: the server's environment isn't passed on)
        held = ["setpriv", "--pdeathsig", "KILL"] if shutil.which("setpriv") else []  # (the server dies, however: so does it)
        p = subprocess.Popen([*held, self.reader, *args], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, errors="replace")
        self.child = p
        try:
            Path(f"/proc/{p.pid}/oom_score_adj").write_text("500")  # (short of memory, the system ends the reader, not the server)
        except OSError:
            pass
        try:
            if self.stopping.is_set():
                p.kill()
            out, _ = p.communicate(timeout=BAG_MAX_S)
        except subprocess.TimeoutExpired:
            p.kill()
            p.communicate()
            return f"not read in {BAG_MAX_S / 60:.0f} minutes"
        finally:
            self.child = None
        if p.returncode < 0:
            return f"the reader crashed ({signal.Signals(-p.returncode).name})"
        return "" if p.returncode == 0 else (out.strip().splitlines() or [f"the reader ended with {p.returncode}"])[-1]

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
        self.stopping.set()
        if self.child is not None:
            self.child.kill()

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
                try:
                    w.look()
                except Exception as e:  # (a full disk, say: said, and tried again at the next look)
                    print(json.dumps({"event": "ingest_error", "fleet": w.name, "error": str(e)}), flush=True)
                    self.stopping.wait(30.0)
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
