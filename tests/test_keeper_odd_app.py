"""Keeper, while it looks through its folder: a note renamed to a name that isn't UTF-8 leaves the search, and one renamed from
such a name comes in, though the scan that runs has listed the folder already (it looks once more when that one ends). A log
under such a name isn't a note: writing it starts no scan. And while another program holds the index for longer than Keeper
waits for it, the scan fails: it is done again, and the notes are found. The same when the index's folder isn't there yet when
Keeper starts (a drive not mounted).
  pixi run python tests/test_keeper_odd_app.py [binary] [odd | locked | late]
Exit 1: what is being tested is wrong; 3: this run shows nothing about it (the machine was too fast or too slow)."""
import os
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
os.environ["CUDA_VISIBLE_DEVICES"] = ""
import headless  # noqa: E402

BINARY = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/keeper/linux/keeper").resolve()
NOTES, MOVED = 30000, 5
UEB = b"\xdcb"


def wait(what, ok, seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        got = ok()
        if got:
            return got
        time.sleep(0.02)
    raise AssertionError(f"not in {seconds} s: {what}")


class Unshown(Exception):
    """The run didn't come to what it is about."""


class Keeper:
    """Keeper over a folder of its own, headless."""

    def __init__(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="keeper-odd-"))
        self.notes, self.db, self.log = self.tmp / "notes", self.tmp / "keeper.db", self.tmp / "out.txt"
        self.notes.mkdir()
        self.app = None

    def start(self):
        with open(self.log, "w") as out:
            self.app = subprocess.Popen([str(BINARY)], cwd=ROOT, stdout=out, stderr=subprocess.STDOUT, start_new_session=True,
                                        env=dict(os.environ, HOME=str(self.tmp), KEEPER_DIR=str(self.notes), KEEPER_DB=str(self.db)))

    def said(self):
        return self.log.read_text(errors="replace")

    def indexed(self, like="%"):
        """How many notes the index holds (-1: it isn't made yet)."""
        try:
            with sqlite3.connect(f"file:{self.db}?mode=ro", uri=True, timeout=5) as c:
                return c.execute("SELECT count(*) FROM files WHERE path LIKE ?", (like,)).fetchone()[0]
        except sqlite3.OperationalError:
            return -1

    def end(self):
        if self.app and self.app.poll() is None:
            os.killpg(self.app.pid, signal.SIGTERM)
            self.app.wait(timeout=10)
        shutil.rmtree(self.tmp, ignore_errors=True)


def odd(k):
    for i in range(NOTES):
        folder = k.notes / f"{i // 1000:02}"
        if i % 1000 == 0:
            folder.mkdir(parents=True)
        (folder / f"{i}.md").write_text(f"note {i}\n")
    at = os.fsencode(k.notes) + b"/"
    for i in range(MOVED):
        (k.notes / f"goes{i}.md").write_text("goes\n")
        with open(at + UEB + b"%d.md" % i, "w") as f:
            f.write("comes\n")
    k.start()
    wait("the scan's first notes in the index", lambda: k.indexed() > 0, 60)  # (it has listed the folder by now)
    for i in range(MOVED):
        os.rename(k.notes / f"goes{i}.md", at + b"gone" + UEB + b"%d.md" % i)
        os.rename(at + UEB + b"%d.md" % i, k.notes / f"comes{i}.md")
    time.sleep(0.3)
    if "KEEPER SCAN: done" in k.said():
        raise Unshown("the scan ended before the renames: more NOTES are needed")
    wait("the first scan's end", lambda: "KEEPER SCAN: done" in k.said(), 120)
    end = time.monotonic() + 60
    while (k.indexed("%/goes%"), k.indexed("%/comes%")) != (0, MOVED):
        assert time.monotonic() < end, f"{k.indexed('%/goes%')} notes that left are still found, {k.indexed('%/comes%')} of {MOVED} that came are"
        time.sleep(0.2)
    time.sleep(2)  # (the scan that brought them in has ended)
    scans = k.said().count("KEEPER SCAN: start")
    with open(at + UEB + b".log", "w") as f:
        f.write("not a note\n")
    time.sleep(2)
    assert k.said().count("KEEPER SCAN: start") == scans, "a log under such a name started a scan"


def locked(k):
    """The scan begins with the index in another program's hands, and gets it when that one is done."""
    for i in range(MOVED):
        (k.notes / f"{i}.md").write_text(f"note {i}\n")
    k.start()
    wait("the index", lambda: k.indexed() >= 0, 30)
    with sqlite3.connect(k.db, timeout=5, isolation_level=None) as other:
        other.execute("BEGIN IMMEDIATE")
        if k.indexed() > 0:
            raise Unshown("the scan was faster than the lock")
        wait("the scan's failure", lambda: any(w in k.said() for w in ("KEEPER SCAN: again", "KEEPER ERROR")), 60)
        other.execute("ROLLBACK")
    other.close()
    end = time.monotonic() + 30
    while k.indexed() != MOVED:
        assert time.monotonic() < end, f"a scan that failed is not done again: {k.indexed()} of {MOVED} notes are found"
        time.sleep(0.2)


def late(k):
    """The index's folder comes some time after Keeper."""
    for i in range(MOVED):
        (k.notes / f"{i}.md").write_text(f"note {i}\n")
    k.db = k.tmp / "drive" / "keeper.db"
    k.start()
    wait("the scan's failure", lambda: "KEEPER SCAN: again" in k.said() or k.app.poll() is not None, 60)
    k.db.parent.mkdir()
    end = time.monotonic() + 30
    while k.indexed() != MOVED:
        assert k.app.poll() is None, "Keeper ended"
        assert time.monotonic() < end, f"the folder is there now, and {k.indexed()} of {MOVED} notes are found"
        time.sleep(0.2)
    wait("the scan's end", lambda: "KEEPER SCAN: done" in k.said() or k.app.poll() is not None, 10)
    time.sleep(1)


def main():
    headless.ensure()
    bad = 0
    for part in [p for p in (odd, locked, late) if p.__name__ in sys.argv[2:] or len(sys.argv) < 3]:
        k = Keeper()
        try:
            part(k)
            assert k.app.poll() is None, "Keeper ended"
            print(f"keeper {part.__name__}: ok")
        except Unshown as e:
            print(f"keeper {part.__name__}: NOT SHOWN {e}\n{k.said()[-600:]}")
            bad = bad or 3
        except AssertionError as e:
            print(f"keeper {part.__name__}: WRONG {e}\n{k.said()[-600:]}")
            bad = 1
        finally:
            k.end()
    return bad


if __name__ == "__main__":
    sys.exit(main())
