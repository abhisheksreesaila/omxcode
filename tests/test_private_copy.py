"""The server's own copies of the files it opens (mojoui/tableroom.mojo; Neon's review of round 5).

    scripts/mxbuild.sh tests/test_private_copy.mojo -o build/s2/test_private_copy
    CUDA_VISIBLE_DEVICES= .pixi/envs/default/bin/python tests/test_private_copy.py build/s2/test_private_copy [new|grows|cancel|clone|says]

The first three on a disk of 96 MB of their own (a user namespace's tmpfs, no root).
new: a copy is made for nobody else. grows: a file longer than it was when measured is refused with the disk's room kept.
cancel: a copy whose reads are short stops when it's told to.
clone: the disk's room and the largest file hold on a disk that clones too (CLONE_DIR: a folder on btrfs or XFS, else ~/.cache).
says: whatever names the folder of those copies reaches no visitor with it."""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "scripts")]
from test_robot_away import page, says, served


def on_a_small_disk(td, program, part):
    r = subprocess.run(["unshare", "-rm", "sh", "-c", 'mount -t tmpfs -o size=96m t "$1" && exec "$2" "$1" "$3"', "sh", td, program, part],
                       capture_output=True, text=True, timeout=120)
    assert r.returncode == 0 and "private copy: ok" in r.stdout, r.stdout[-800:] + r.stderr[-800:]


def test_new(td, program):
    on_a_small_disk(td, program, "new")


def test_grows(td, program):
    on_a_small_disk(td, program, "grows")


def test_cancel(td, program):
    on_a_small_disk(td, program, "cancel")


def test_clone(td, program):
    where = Path(os.environ.get("CLONE_DIR", Path.home() / ".cache"))
    with tempfile.TemporaryDirectory(dir=where, prefix="omx-clone-") as d:  # (6 MB at most)
        r = subprocess.run([program, d, "clone"], capture_output=True, text=True, timeout=60)
    assert r.returncode == 0 and "private copy: ok" in r.stdout, r.stdout[-800:] + r.stderr[-800:]


def test_says(td, program):
    (td / "home").mkdir()
    with tempfile.TemporaryDirectory() as other:  # (under none of the folders the server cuts from its answers anyway)
        (td / "t.csv").write_text(f"a,b\nseen,{other}/opening/open-1/x.csv\n")  # (a cell stands in for the error: an answer that names it)
        with served(td, MOJOUI_PUBLIC=1, HOME=td / "home", OMX_PRIVATE_DIR=f"{other}/opening") as (url, p), page(url) as g:
            says(g, "Open file")
            g.locator("input[type=file][accept*='.csv']").first.set_input_files(str(td / "t.csv"))
            says(g, "seen")
            says(g, "open-1/x.csv")
            assert other not in g.content(), "the server's own folder is on the page"


if __name__ == "__main__":
    tests = {k.removeprefix("test_"): f for k, f in list(globals().items()) if k.startswith("test_") and callable(f)}
    os.makedirs(ROOT / "build/s2", exist_ok=True)
    for name in sys.argv[2:] or tests:
        with tempfile.TemporaryDirectory(dir=ROOT / "build/s2") as d:
            tests[name](Path(d), Path(sys.argv[1]).resolve())
        print(f"private-{name}: ok", flush=True)
    print("PRIVATE COPY TESTS PASSED")
