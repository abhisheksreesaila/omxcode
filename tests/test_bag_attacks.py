"""What someone who can write to a watched folder can do to the server that reads it: nothing but a failed bag (the security
audit of robotics round 1: H1, H2, M1–M3, L1–L4). Each attack was run against the code before its fix, and worked.

    scripts/build.sh omxplorer web && scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o build/omxplorer/web/fleet_ingest
    pixi run python tests/test_bag_attacks.py [spans|sizes|files|swap|names|jail|room|log|story]     (none: all)
"""
import contextlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [os.environ.get("OLD_HOSTS", str(ROOT / "mojoui" / "hosts")), str(ROOT / "tests")]
import bagwatch
import test_bagwatch as tb

READER = Path(os.environ.get("OLD_READER", tb.READER))


def attack(kind, out, seed="a"):
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([ROOT / ".pixi/envs/bagcheck/bin/python", "-I", ROOT / "tests/attack_bag.py", kind, out, seed], check=True)


def looked(td, watch=("bags",)):
    """One look at td/data's folders → the watcher, and {bag: its result} of the first."""
    w = bagwatch.BagWatcher(td / "data", td / "state", list(watch), READER, 0.0)
    for x in w.watches.values():
        w.look(x) if hasattr(w, "look") else x.look()
    return w, {b["bag"]: b for b in w.watches[watch[0]].report().get("bags", [])}


def runs(w, name="bags"):
    return [r["run"] for r in tb.rows(w.watches[name].current() / "runs.csv")]


def test_spans(td):
    """H1: a few hundred bytes claiming a week, or times at the end of 64 bits: refused with why, at once; a good bag beside them reads."""
    drop = td / "data/bags"
    for kind in ("week", "forever", "backwards", "good"):
        attack(kind, drop / f"{kind}.mcap")
    assert (drop / "week.mcap").stat().st_size < 1000
    t0 = time.monotonic()
    w, by = looked(td)
    assert by["week.mcap"]["status"] == "failed" and "24 hours" in by["week.mcap"]["error"], by
    assert by["backwards.mcap"]["status"] == "failed" and by["backwards.mcap"]["error"], by
    assert by["forever.mcap"]["status"] == "ok" and by["good.mcap"]["status"] == "ok", by
    assert runs(w) == ["forever", "good"] and time.monotonic() - t0 < 30


def test_sizes(td):
    """H1: a metadata.yaml of 200 GB (sparse), a bag that needs more memory, time or disk than a reader gets: each fails in words."""
    drop = td / "data/bags"
    attack("good", drop / "huge_1/huge_1_0.mcap")
    with open(drop / "huge_1/metadata.yaml", "wb") as f:
        f.truncate(200 << 30)
    attack("good", drop / "good.mcap")
    w, by = looked(td)
    assert by["huge_1"]["status"] == "failed" and "metadata.yaml" in by["huge_1"]["error"] and "1 MB" in by["huge_1"]["error"], by
    assert runs(w) == ["good"]
    python = sys.executable
    out = td / "out"
    out.mkdir()
    said = w.run([python, "-c", "x = bytearray(20 << 30)"], out, 1 << 20, [])
    assert "MemoryError" in said, said
    assert "too large" in w.run([python, "-c", f"import signal\nsignal.signal(signal.SIGXFSZ, signal.SIG_DFL)\nopen({str(out / 'big')!r}, 'wb').write(bytes(9 << 20))"], out, 8 << 20, [])
    assert "too large" in w.run([python, "-c", "import signal\nsignal.signal(signal.SIGXFSZ, signal.SIG_DFL)\nwhile True: print('x' * 9999)"], out, 8 << 20, [])
    was, bagwatch.BAG_MAX_S = bagwatch.BAG_MAX_S, 1
    try:
        assert "not read in" in w.run([python, "-c", "import time\ntime.sleep(60)"], out, 1 << 20, [])
        assert "not read in" in w.run([python, "-c", "while True: pass"], out, 1 << 20, [])
    finally:
        bagwatch.BAG_MAX_S = was


def test_files(td):
    """M3: pipes, sockets and folders where a bag's files should be: said, and nothing waits on them."""
    drop = td / "data/bags"
    attack("good", drop / "pipe_1/pipe_1_0.mcap")
    os.mkfifo(drop / "pipe_1/metadata.yaml")
    (drop / "pipe_2").mkdir()
    os.mkfifo(drop / "pipe_2/pipe_2_0.db3")
    os.mkfifo(drop / "loose.mcap")
    attack("good", drop / "sock_1/sock_1_0.mcap")
    here = os.getcwd()
    os.chdir(drop / "sock_1")  # (a socket's path has a length limit)
    with socket.socket(socket.AF_UNIX) as s:
        s.bind("sock_1_1.mcap")
    os.chdir(here)
    (drop / "dir_1/dir_1_0.mcap").mkdir(parents=True)
    attack("good", drop / "good.mcap")
    t0 = time.monotonic()
    w, by = looked(td)
    assert time.monotonic() - t0 < 20
    for bag, why in (("pipe_1", "metadata.yaml: not a regular file"), ("pipe_2", "pipe_2_0.db3: not a regular file"), ("loose.mcap", "not a regular file"),
                     ("sock_1", "sock_1_1.mcap: not a regular file"), ("dir_1", "dir_1_0.mcap: a folder")):
        assert by[bag]["status"] == "failed" and why in by[bag]["error"], (bag, by[bag])
    assert runs(w) == ["good"]
    # (one put there after the look: the reader itself doesn't wait on it)
    for bag in ("pipe_1", "pipe_2", "loose.mcap"):
        out = td / f"out-{bag}"
        assert subprocess.run([READER, "read", drop, drop / bag, out], timeout=10, stdout=subprocess.DEVNULL).returncode == 1
        assert "not a regular file" in json.loads((out / "bag.json").read_text())["error"], bag


def test_swap(td):
    """M1: the watched folder, or a bag in it, swapped for a link between the look and the read: not followed."""
    drop = td / "data/bags"
    for name in ("one", "two"):
        attack("good", drop / f"{name}/{name}_0.mcap")
        attack("good", td / f"outside/{name}/{name}_0.mcap", )
    w = bagwatch.BagWatcher(td / "data", td / "state", ["bags"], READER, 0.0)
    x = w.watches["bags"]
    found = x.scan()
    drop.rename(td / "data/away")
    drop.symlink_to(td / "outside")
    x.read("one", *found["one"][:3])
    assert x.result("one")["status"] == "failed" and "link" in x.result("one")["error"], x.result("one")
    drop.unlink()
    (td / "data/away").rename(drop)
    shutil.rmtree(drop / "two")
    (drop / "two").symlink_to(td / "outside/two")
    x.read("two", *found["two"][:3])
    assert x.result("two")["status"] == "failed" and "link" in x.result("two")["error"], x.result("two")
    # (and the reader alone, without the jail)
    drop.rename(td / "data/away")
    drop.symlink_to(td / "outside")
    assert subprocess.run([READER, "read", drop, drop / "one", td / "out"], stdout=subprocess.DEVNULL).returncode == 1
    assert "link" in json.loads((td / "out/bag.json").read_text())["error"]


def test_names(td):
    """M2, L1, L3: names too long for a cell, too many topics, too many columns together, not UTF-8: that bag fails or reads,
    the others make their fleet, what's said can be sent, and no path of the server's is in the tables."""
    drop = td / "data/bags"
    for kind in ("names", "topics", "good"):
        attack(kind, drop / f"{kind}.mcap")
    attack("wide", drop / "wide_a.mcap", "a")
    attack("wide", drop / "wide_b.mcap", "b")
    attack("good", td / "data/other/fine.mcap")
    bad = os.fsencode(drop) + b"/caf\xe9_1.mcap"
    with open(drop / "good.mcap", "rb") as f, open(bad, "wb") as g:
        g.write(f.read())
    w, by = looked(td, ("bags", "other"))
    assert by["names.mcap"]["status"] == "failed" and "name" in by["names.mcap"]["error"], by["names.mcap"]
    assert by["topics.mcap"]["status"] == "failed" and "2,000 topics" in by["topics.mcap"]["error"], by["topics.mcap"]
    assert sorted(by[f"wide_{k}.mcap"]["status"] for k in "ab") == ["failed", "ok"], (by["wide_a.mcap"], by["wide_b.mcap"])
    assert any("columns" in by[f"wide_{k}.mcap"]["error"] for k in "ab")
    assert by["good.mcap"]["status"] == "ok" and by["caf\ufffd_1.mcap"]["status"] == "ok", by
    assert len(runs(w)) == 3 and runs(w, "other") == ["fine"]
    json.dumps(w.lines(), ensure_ascii=False).encode()
    for x in ("bags", "other"):
        here = w.watches[x].current()
        assert not [f for f in here.iterdir() if str(td).encode() in f.read_bytes()], x
    assert {r["bag_dir"] for r in tb.rows(w.watches["other"].current() / "runs.csv")} == {"other"}
    assert {r["bag_file"] for r in tb.rows(w.watches["other"].current() / "moments.csv")} == {"other/fine.mcap"}
    import web
    odd = td / "listed"
    odd.mkdir()
    open(os.fsencode(odd) + b"/caf\xe9.csv", "w").close()
    assert json.dumps(web.list_safe_files(odd), ensure_ascii=False).encode() and web.list_safe_files(odd)[0]["path"] == "caf\ufffd.csv"


def test_jail(td):
    """L4: what runs in the reader's place reaches its bag and its own folder, and nothing else of the server's."""
    drop = td / "data/bags"
    attack("good", drop / "one/one_0.mcap")
    attack("good", drop / "two/two_0.mcap")
    w = bagwatch.BagWatcher(td / "data", td / "state", ["bags"], READER, 0.0)
    assert w.landlock, "this machine has no Landlock: this part can't be proven here"
    (td / "state/key").write_text("secret")
    out = td / "out"
    out.mkdir()
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        s.listen()
        tries = f"""
import os, socket
def can(f):
    try:
        f()
        return True
    except OSError:
        return False
print([can(lambda: open({str(drop / 'one/one_0.mcap')!r}, 'rb')), can(lambda: open({str(out / 'x')!r}, 'w')), can(lambda: open({str(drop / 'two/two_0.mcap')!r}, 'rb')),
    can(lambda: open({str(td / 'state/key')!r})), can(lambda: os.listdir({str(td / 'state')!r})), can(lambda: open({str(drop / 'one/new')!r}, 'w')),
    can(lambda: open('/etc/passwd')), can(lambda: open('/proc/{os.getpid()}/environ')), can(lambda: os.kill({os.getpid()}, 0)),
    can(lambda: socket.create_connection(('127.0.0.1', {s.getsockname()[1]}), 2)), 'PDF' in os.environ])
raise SystemExit(1)"""
        os.environ["PDF"] = "1"
        said = w.run([sys.executable, "-c", tries], out, 1 << 20, [[str(td / "data"), "bags/one"]])
    assert said == str([True, True] + [False] * 9), said
    assert w.run([READER, "read", drop, drop / "one", out], out, 1 << 30, [[str(td / "data"), "bags/one"]]) == ""


def test_room(td):
    """H1: a disk nearly full: no bag is read or blamed, the drawer says why, and they are read once there is room."""
    attack("good", td / "data/bags/good.mcap")
    attack("good", td / "data/other/fine.mcap")
    was, bagwatch.MIN_FREE = bagwatch.MIN_FREE, 1 << 60
    w, by = looked(td)
    line = w.lines()[0]
    assert by == {} and line["failed"] == 0 and "disk is nearly full" in line["problems"][0], line
    bagwatch.MIN_FREE = was
    x = w.watches["bags"]
    w.look(x)
    assert w.lines()[0]["ok"] == 0, "looked again before its time"
    x.again = 0
    w.look(x)
    assert w.lines()[0]["ok"] == 1 and w.lines()[0]["problems"] == []
    # (it fills up between the reads and the join: the fleet before stays, and no half fleet is left to fill it more)
    attack("good", td / "data/bags/more.mcap")
    room, w.room = w.room, lambda most, shares: room(most, shares) if shares == 4 else 256
    for _ in range(2):
        x.again = 0
        w.look(x)
    assert w.lines()[0]["ok"] == 1 and "too large" in w.lines()[0]["problems"][0], w.lines()
    assert len(list(x.versions.iterdir())) == 1, list(x.versions.iterdir())


def test_log(td):
    """L2: a batch's line names the bags it read, not every bag; the log is kept to its size; the drawer's line reads no file."""
    drop = td / "data/bags"
    for k in range(4):
        attack("good", drop / f"r{k}.mcap")
    w, _ = looked(td)
    x, log = w.watches["bags"], td / "state/fleets/bags.ingest.jsonl"
    attack("good", drop / "late.mcap")
    x.look()
    lines = [json.loads(s) for s in log.read_text().splitlines()]
    assert [len(s["bags"]) for s in lines] == [4, 1] and lines[1]["bags_skipped_unchanged"] == 4, lines
    with open(log, "a") as f:
        f.write("x" * (6 << 20))
    (drop / "late.mcap").unlink()
    x.look()
    assert log.stat().st_size < 10_000 and log.with_name(log.name + ".1").stat().st_size > 6 << 20
    (x.current() / "ingest_report.json").unlink()
    assert w.lines()[0]["ok"] == 4


def test_story(td):
    """H2: a story.json uploaded to a session, whose sheet is story.json: the server is still there."""
    from playwright.sync_api import sync_playwright
    import drive
    (td / "data/bags").mkdir(parents=True)
    (td / "state").mkdir()
    (td / "story.json").write_text('{"title": "again", "sheet": "story.json"}')
    server = tb.Server(td / "data", td / "state")
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
            page = b.new_page(viewport={"width": 1440, "height": 900})
            page.goto(f"{server.base}/login")
            page.fill("input[type=password]", tb.KEY)
            page.keyboard.press("Enter")
            page.wait_for_selector("input[type=file]", state="attached", timeout=20000)
            page.locator("input[type=file]").first.set_input_files(str(td / "story.json"))
            page.wait_for_timeout(5000)
            b.close()
        assert server.p.poll() is None and server.http.get("/health").status_code == 200, "the upload ended the server"
    finally:
        with contextlib.suppress(ProcessLookupError, subprocess.TimeoutExpired):
            server.stop(signal.SIGKILL)


if __name__ == "__main__":
    tests = {k.removeprefix("test_"): f for k, f in list(globals().items()) if k.startswith("test_") and callable(f)}
    tb.WORK.mkdir(parents=True, exist_ok=True)
    for name in sys.argv[1:] or tests:
        with tempfile.TemporaryDirectory(dir=tb.WORK) as td:
            tests[name](Path(td))
        print(f"attack-{name}: ok", flush=True)
    print("BAG ATTACKS TESTS PASSED: " + ", ".join(sys.argv[1:] or tests))
