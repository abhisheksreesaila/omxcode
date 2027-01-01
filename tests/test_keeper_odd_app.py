"""Keeper, while it looks through its folder: a note renamed to a name that isn't UTF-8 leaves the search, and one renamed from
such a name comes in, though the scan that runs has listed the folder already (it looks once more when that one ends). A log
under such a name isn't a note: writing it starts no scan.
  pixi run python tests/test_keeper_odd_app.py [binary]"""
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


def main():
    headless.ensure()
    tmp = Path(tempfile.mkdtemp(prefix="keeper-odd-"))
    notes, db, log = tmp / "notes", tmp / "keeper.db", tmp / "out.txt"
    for i in range(NOTES):
        folder = notes / f"{i // 1000:02}"
        if i % 1000 == 0:
            folder.mkdir(parents=True)
        (folder / f"{i}.md").write_text(f"note {i}\n")
    at = os.fsencode(notes) + b"/"
    for i in range(MOVED):
        (notes / f"goes{i}.md").write_text("goes\n")
        with open(at + UEB + b"%d.md" % i, "w") as f:
            f.write("comes\n")

    def said():
        return log.read_text(errors="replace")

    def indexed(like):
        try:
            with sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=5) as c:
                return c.execute("SELECT count(*) FROM files WHERE path LIKE ?", (like,)).fetchone()[0]
        except sqlite3.OperationalError:  # (not made yet)
            return 0

    with open(log, "w") as out:
        app = subprocess.Popen([str(BINARY)], cwd=ROOT, stdout=out, stderr=subprocess.STDOUT, start_new_session=True,
                               env=dict(os.environ, HOME=str(tmp), KEEPER_DIR=str(notes), KEEPER_DB=str(db)))
    try:
        wait("the scan's first notes in the index", lambda: indexed("%") > 0, 60)  # (it has listed the folder by now)
        for i in range(MOVED):
            os.rename(notes / f"goes{i}.md", at + b"gone" + UEB + b"%d.md" % i)
            os.rename(at + UEB + b"%d.md" % i, notes / f"comes{i}.md")
        time.sleep(0.3)
        assert "KEEPER SCAN: done" not in said(), "the scan ended before the renames: this run shows nothing, more NOTES are needed"
        wait("the first scan's end", lambda: "KEEPER SCAN: done" in said(), 120)
        end = time.monotonic() + 60
        while (indexed("%/goes%"), indexed("%/comes%")) != (0, MOVED):
            assert time.monotonic() < end, f"{indexed('%/goes%')} notes that left are still found, {indexed('%/comes%')} of {MOVED} that came are"
            time.sleep(0.2)
        time.sleep(2)  # (the scan that brought them in has ended)
        scans = said().count("KEEPER SCAN: start")
        with open(at + UEB + b".log", "w") as f:
            f.write("not a note\n")
        time.sleep(2)
        assert said().count("KEEPER SCAN: start") == scans, "a log under such a name started a scan"
        assert app.poll() is None, "Keeper ended"
        print("keeper odd names: ok")
        return 0
    except AssertionError as e:
        print(f"keeper odd names: WRONG {e}\n{said()[-600:]}")
        return 1
    finally:
        if app.poll() is None:
            os.killpg(app.pid, signal.SIGTERM)
            app.wait(timeout=10)
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
