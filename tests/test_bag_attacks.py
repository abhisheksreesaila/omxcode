"""What someone who can write to a watched folder can do to the server that reads it: nothing but a failed bag (the security
audits of robotics round 1: H1, H2, M1–M3, L1–L4). Each attack was run against the code before its fix, and worked.

    scripts/build.sh omxplorer web && scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o build/omxplorer/web/fleet_ingest
    pixi run python tests/test_bag_attacks.py [spans|gaps|fleet|heavy|many|turns|small|sizes|files|swap|names|jail|room|log|story|open]     (none: all)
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
import threading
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


def lines_in(path):
    with open(path, "rb") as f:
        return sum(1 for _ in f) - 1


def test_gaps(td):
    """H1: moments only where something was recorded: 703 bytes a day apart are two moments, not 864,001; up to 5 s of nothing
    is filled in as always; over it there is none, and a stop doesn't run across it."""
    drop = td / "data/bags"
    for kind in ("day", "gaps", "long"):
        attack(kind, drop / f"{kind}.mcap")
    assert (drop / "day.mcap").stat().st_size < 800
    w, by = looked(td)
    here = w.watches["bags"].current()
    m = tb.rows(here / "moments.csv")
    of = {run: [r for r in m if r["run"] == run] for run in ("day", "gaps")}
    assert len(of["day"]) == 2, len(of["day"])
    t0 = int(of["gaps"][0]["t_ns"])
    assert [(int(r["t_ns"]) - t0) // 10**8 for r in of["gaps"]] == [*range(46), *range(105, 111)], [r["t_ns"] for r in of["gaps"]]
    stops = [r for r in tb.rows(here / "stops.csv") if r["run"] == "gaps"]
    assert [(float(r["t"]), float(r["stopped_for"])) for r in stops] == [*((k / 2, k / 2) for k in range(9)), (10.5, 0.0)], stops
    assert "24.5 hours" in by["long.mcap"]["error"], by["long.mcap"]["error"]


def test_fleet(td):
    """H1, M2: a joined fleet has a size. Seven day-long bags are six million moments: the longest are left out by name until
    it's five million, and 3,000 fields beside a day (2.6 GB of commas) cost the wide bag its place, not the folder."""
    drop = td / "data/bags"
    attack("sparse", drop / "day_0.mcap")
    for k in range(1, 7):
        shutil.copy(drop / "day_0.mcap", drop / f"day_{k}.mcap")
    attack("good", drop / "good.mcap")
    attack("wide", drop / "wide.mcap")
    t0 = time.monotonic()
    w, by = looked(td)
    failed = {b: r["error"] for b, r in by.items() if r["status"] == "failed"}
    here = w.watches["bags"].current()
    print(f"  {time.monotonic() - t0:.0f} s; left out: {failed}", flush=True)
    assert here and w.watches["bags"].error == "", w.lines()
    assert "columns" in failed.pop("wide.mcap") and len(failed) == 2 and all("5,000,000 moments" in e for e in failed.values()), failed
    assert lines_in(here / "moments.csv") == 5 * 864_001 + 20 and (here / "moments.csv").stat().st_size <= 1 << 30
    assert "good" in runs(w)


def test_heavy(td):
    """M2: the bag that costs the most is the one left out, whatever else is there; the join's own end blames it too; a server
    with less memory has a smaller fleet; what was left out is said again without building again."""
    sys.path.insert(0, str(ROOT / "mojoui/hosts"))
    drop = td / "data/bags"
    for kind in ("wide", "sparse", "good"):
        attack(kind, drop / f"{kind}.mcap")
    os.environ["OMX_TABLE_MAX_BYTES"] = str(100 << 20)
    try:
        w, by = looked(td)
    finally:
        del os.environ["OMX_TABLE_MAX_BYTES"]
    assert {b for b, r in by.items() if r["status"] == "failed"} == {"wide.mcap", "sparse.mcap"}, by
    assert "100 MB" in by["wide.mcap"]["error"] or "too large" in by["wide.mcap"]["error"] or "columns" in by["wide.mcap"]["error"], by
    x = w.watches["bags"]
    before = x.current()
    x.look()
    assert x.current() == before and w.lines()[0]["failed"] == 2 and runs(w) == ["good"]
    # (the join ends for a reason nobody worked out before: the largest is left out, then the fleet is made)
    os.unlink(drop / "wide.mcap")
    os.unlink(drop / "sparse.mcap")
    attack("day", drop / "zz.mcap")
    run, ended = w.run, []

    def once(args, out, most, read):
        if "bagjoin.py" in str(args) and not ended:
            ended.append(1)
            (Path(out) / "join.json").write_text('{"bad": {}, "largest": 0}')
            return "not read in 5 minutes"
        return run(args, out, most, read)

    w.run = once
    x.look()
    by = {b["bag"]: b for b in x.report()["bags"]}
    assert by["good.mcap"]["status"] == "failed" and "not read in 5 minutes" in by["good.mcap"]["error"] and runs(w) == ["zz"], by


def test_many(td):
    """H1: a watched folder has a number of bags: those over it are named and not read, those already in keep their place."""
    drop = td / "data/bags"
    for k in range(4):
        attack("good", drop / f"m{k}.mcap")
    was, bagwatch.MAX_BAGS = getattr(bagwatch, "MAX_BAGS", 0), 4
    try:
        w, by = looked(td)
        x = w.watches["bags"]
        for k in range(110):  # (named so they come first)
            shutil.copy(drop / "m0.mcap", drop / f"a{k:03}.mcap")
        x.look()
        by = {b["bag"]: b for b in x.report()["bags"]}
        assert runs(w) == ["m0", "m1", "m2", "m3"], runs(w)
        assert sum(r["status"] == "failed" and "more than 4 bags" in r["error"] for r in by.values()) == 100, len(by)
        assert any("and 10 more bags" in p for p in w.lines()[0]["problems"]), w.lines()
        os.unlink(drop / "m0.mcap")
        x.look()
        assert "a000" in runs(w) and "m3" in runs(w), runs(w)
        x.look()
        assert "a000" in runs(w), "read, then forgotten"
    finally:
        bagwatch.MAX_BAGS = was


def test_turns(td):
    """M2: a folder whose fleet can't be made waits 30 s, 5 minutes, then an hour, and one with much to read stops for the
    others after its turn: each other folder is served between."""
    for k in range(3):
        attack("good", td / f"data/bags/t{k}.mcap")
    attack("good", td / "data/other/fine.mcap")
    w = bagwatch.BagWatcher(td / "data", td / "state", ["bags", "other"], READER, 0.0)
    x, y = w.watches.values()
    run = w.run
    w.run = lambda args, out, most, read: "it broke" if "bagjoin.py" in str(args) and read[0][1] == ".bags/bags" else run(args, out, most, read)
    waits = []
    for _ in range(4):
        x.again = 0
        w.look(x)
        w.look(y)
        waits.append(round(x.again - time.monotonic()))
    assert waits == [30, 300, 3600, 3600] and "it broke" in w.lines()[0]["problems"][0] and w.lines()[1]["ok"] == 1, (waits, w.lines())
    w.run, x.again = run, 0
    w.look(x)
    assert x.error == "" and x.tries == 0 and w.lines()[0]["ok"] == 3
    was, bagwatch.TURN_S = bagwatch.TURN_S, 0
    try:
        for k in range(3):
            attack("good", td / f"data/bags/u{k}.mcap")
        x.scan()  # (first seen; whole a moment later)
        w.look(x)
        assert 3 < len(runs(w)) < 6, "one folder's new bags were all read in one turn: " + str(runs(w))
    finally:
        bagwatch.TURN_S = was
    w.look(x)
    assert len(runs(w)) == 6, runs(w)


def test_small(td):
    """A machine with 2 GB (half of it is the reader's): it starts and reads a real bag; a program that holds more is ended
    and says so; and a reader that can't start isn't called a damaged bag."""
    (td / "data/bags").mkdir(parents=True)
    shutil.copytree(tb.make_bags()["jackal_25"], td / "data/bags/jackal_25")
    sysconf = os.sysconf
    os.sysconf = lambda name: (2 << 30) // sysconf("SC_PAGE_SIZE") if name == "SC_PHYS_PAGES" else sysconf(name)
    try:
        w, by = looked(td)
    finally:
        os.sysconf = sysconf
    assert by["jackal_25"]["status"] in ("ok", "partial") and w.memory == 1 << 30, by
    out = td / "out"
    out.mkdir()
    said = w.run([sys.executable, "-c", "import time\nx = bytearray(b'x' * (1400 << 20))\ntime.sleep(20)"], out, 1 << 20, [])
    assert said == "it needs more than 1,024 MB of memory", said
    # (its words, when it can't start)
    abort = td / "abort"
    abort.write_text("#!/bin/sh\nkill -ABRT $$\n")
    abort.chmod(0o755)
    said = tb.refused(td / "data", td / "state2", ["bags"], abort)
    assert "damaged bag" not in said and "doesn't start under its limits" in said, said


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
    # (loose in the data folder itself, which is watched: its folder is ".", not the server's path)
    shutil.copy(drop / "good.mcap", td / "data/fine.mcap")
    dot = bagwatch.BagWatcher(td / "data", td / "dot", ["."], READER, 0.0)
    dot.watches["data"].look()
    here = dot.watches["data"].current()
    assert {r["bag_dir"] for r in tb.rows(here / "runs.csv")} == {".", "other"} and not [f for f in here.iterdir() if str(td).encode() in f.read_bytes()], tb.rows(here / "runs.csv")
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
    can(lambda: socket.socket(socket.AF_UNIX)), can(lambda: socket.socket(socket.AF_INET, socket.SOCK_DGRAM)), can(lambda: socket.socketpair()),
    can(lambda: os.chmod({str(out / 'x')!r}, 0o777)), can(lambda: os.utime({str(out / 'x')!r}, (1, 1))), can(lambda: os.chown({str(out / 'x')!r}, -1, -1)),
    can(lambda: os.setxattr({str(out / 'x')!r}, 'user.a', b'1')), can(lambda: os.kill(os.getpid(), 0)), can(lambda: open('/etc/passwd')), can(lambda: open('/proc/{os.getpid()}/environ')), can(lambda: os.kill({os.getpid()}, 0)),
    can(lambda: socket.create_connection(('127.0.0.1', {s.getsockname()[1]}), 2)), 'PDF' in os.environ])
raise SystemExit(1)"""
        os.environ["PDF"] = "1"
        said = w.run([sys.executable, "-c", tries], out, 1 << 20, [[str(td / "data"), "bags/one"]])
    assert said == str([True, True] + [False] * 17), said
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
    room, w.room = w.room, lambda most, shares: room(most, shares) if most == w.table_max else 256
    for _ in range(2):
        x.again = 0
        w.look(x)
    assert w.lines()[0]["ok"] == 1 and "disk is nearly full" in w.lines()[0]["problems"][0], w.lines()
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
    """L: brackets nested past what Python follows, posted to a check: refused, not a crash. H2: a story.json uploaded to a session, whose sheet is story.json: the server is still there."""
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
        deep = server.http.post("/api/publish/check", content=b'{"refs": ' + b"[" * 200_000 + b"]" * 200_000 + b"}", headers={"Authorization": f"Bearer {tb.KEY}", "Content-Type": "application/json"})
        assert deep.status_code == 400, f"brackets 200,000 deep: {deep.status_code}"
        assert server.p.poll() is None and server.http.get("/health").status_code == 200, "the upload ended the server"
    finally:
        with contextlib.suppress(ProcessLookupError, subprocess.TimeoutExpired):
            server.stop(signal.SIGKILL)


def test_open(td):
    """H1: a tab opens no table the server hasn't the memory for: it says so on the page, opens the others, and the server's
    memory stays as it was. Three day-long bags are 2.6 million moments a tab would read into the server's own process."""
    from playwright.sync_api import sync_playwright
    import drive
    (td / "state").mkdir()
    for k in range(3):
        attack("sparse", td / f"data/bags/day_{k}.mcap")
    server = tb.Server(td / "data", td / "state", stable="0.2")
    tb.until("the fleet", lambda: server.fleet()["ready"], 60)
    server.stop()
    size = (td / "state/fleets/bags/moments.csv").stat().st_size
    server = tb.Server(td / "data", td / "state", stable="0.2", OMX_TABLE_MAX_BYTES=str(64 << 20))

    def held():
        return max(int(Path(f"/proc/{p}/statm").read_text().split()[1]) * 4096 >> 20 for p in [server.p.pid, *subprocess.run(["pgrep", "-g", str(server.p.pid)], capture_output=True, text=True).stdout.split()])

    try:
        with sync_playwright() as p:
            b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
            page = b.new_page(viewport={"width": 1440, "height": 900})
            page.goto(f"{server.base}/login")
            page.fill("input[type=password]", tb.KEY)
            page.keyboard.press("Enter")
            page.wait_for_selector("#mojoui-server-toggle", timeout=20000)
            page.click("#mojoui-server-toggle")
            line, before, most = page.wait_for_selector(".mojoui-srv-fleet", timeout=10000), held(), 0
            line.click()
            for _ in range(24):
                page.wait_for_timeout(500)
                most = max(most, held())
            seen = page.inner_text("body")
            page.screenshot(path=str(tb.WORK / "shots/refused.png"))
            b.close()
        print(f"  moments.csv {size >> 20} MB; the server held {before} MB, then {most} MB at most", flush=True)
        assert "moments.csv is" in seen and "this server opens text tables up to 64 MB" in seen, seen[-1500:]
        assert "stops" in seen and "Rows 3" in seen and most - before < 200, (before, most)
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
