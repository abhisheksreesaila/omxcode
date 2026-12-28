"""S2: the server reads new bags on its own (mojoui/hosts/bagwatch.py, hosts/fleet_ingest_main.mojo), on real bags: slices
of NavWareSet (CC BY 4.0, ~/.cache/omxcode/bags, scripts/fetch_bags.py) and a real server, its data folder read-only.

    scripts/build.sh omxplorer web && scripts/mxbuild.sh hosts/fleet_ingest_main.mojo -o build/omxplorer/web/fleet_ingest
    pixi run python tests/test_bagwatch.py [inside|links|joined|sqlite|copying|stopped|server]     (none: all; each is on its own, so they can run side by side)
"""
import csv
import json
import os
import re
import shutil
import signal
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mojoui" / "hosts"))
sys.path.insert(0, str(ROOT / "scripts"))
import bagwatch
import drive

WEB = ROOT / "build/omxplorer/web"
READER = WEB / "fleet_ingest"
SLICES = Path(os.environ.get("OMX_CACHE", Path.home() / ".cache/omxcode")) / "bags"
KEY = "bagwatch-test-key-0123456789abcdef"
WORK = ROOT / "build/s2"  # (on the big disk, not /tmp)


def make_bags():
    """Two 4-second bags of two real runs (the first in two splits), made once."""
    out = {}
    for name, scene, start, splits in (("jackal_15", "15", 0, 2), ("jackal_25", "25", 3, 1)):
        folder = WORK / "src" / name
        if not folder.is_dir():
            subprocess.run([ROOT / ".pixi/envs/bagcheck/bin/python", "-I", ROOT / "tests/small_bag.py",
                            SLICES / f"navwareset_{scene}.slice.mcap", folder, str(start), "4", str(splits)], check=True)
        out[name] = folder
    return out


def modes(folder, writable):
    for d, _, files in os.walk(folder):
        os.chmod(d, 0o755 if writable else 0o555)
        for f in files:
            os.chmod(Path(d) / f, 0o644 if writable else 0o444)


def tree(folder):
    return {str(p.relative_to(folder)): (p.stat().st_size, p.stat().st_mtime_ns) for p in sorted(folder.rglob("*"))}


def until(what, ask, seconds=60):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        got = ask()
        if got:
            return got
        time.sleep(0.2)
    raise AssertionError(f"not within {seconds} s: {what}")


def rows(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def refused(*args):
    try:
        bagwatch.BagWatcher(*args)
    except ValueError as e:
        return str(e)
    raise AssertionError(f"taken: {args}")


def test_watches_stay_inside(td):
    data, state = td / "data", td / "state"
    (data / "bags").mkdir(parents=True)
    (data / "robots" / "bags").mkdir(parents=True)
    (data / "robots-bags").mkdir()
    (td / "outside").mkdir()
    (data / "out").symlink_to(td / "outside")
    for bad in ("../outside", "/etc", str(data / "bags"), "bags/../../outside", "out"):
        assert "name a folder inside" in refused(data, state, [bad], READER), bad
    assert "already" in refused(data, state, ["robots/bags", "robots-bags"], READER)
    assert "is inside the data folder" in refused(data, data / "state", ["bags"], READER)
    assert "fleet_ingest_main.mojo" in refused(data, state, ["bags"], td / "none")
    assert "doesn't start under its limits" in refused(data, state, ["bags"], Path("/usr/bin/false"))
    w = bagwatch.BagWatcher(data, state, ["bags", "robots/bags"], READER)
    assert list(w.watches) == ["bags", "robots-bags"]
    for name in ("../bags", "robots/bags", ".bags", "", "bags/..", ".versions/bags"):
        assert w.story(name) is None, name
    print("bagwatch-inside: ok")


def test_joined_like_one_read(td):
    """Bags read one at a time and put together say what mojoui.fleet says of the folder read whole."""
    bags = make_bags()
    folder = td / "bags"
    for name, b in bags.items():
        shutil.copytree(b, folder / name)
    subprocess.run([ROOT / ".pixi/envs/bagcheck/bin/python", "-I", ROOT / "tests/attack_bag.py", "good", folder / "tiny.mcap"], check=True)  # (a topic of its own)
    whole = td / "whole"
    subprocess.run([READER, "whole", folder, whole], check=True, env=dict(os.environ, CUDA_VISIBLE_DEVICES=""))
    w = bagwatch.BagWatcher(td, td.parent / (td.name + "-state"), ["bags"], READER, 0.0)
    w.watches["bags"].look()
    fleet = w.watches["bags"].current()
    for t in bagwatch.TABLES:
        want = [{k: v.removeprefix(str(td) + "/") if k in ("bag_dir", "bag_file") else v for k, v in r.items()} for r in rows(whole / t)]
        assert (fleet / t).open().readline() == (whole / t).open().readline(), f"{t}: its columns in another order"
        assert rows(fleet / t) == want and want, t  # (the server's tables name each file under the data folder, never the server's path)
    assert json.loads((fleet / "story.json").read_text()) == json.loads((whole / "story.json").read_text().replace(str(folder), "bags"))
    shutil.rmtree(w.root.parent)
    print("bagwatch-joined: ok")


def test_sqlite_bags(td):
    """A .db3 left in WAL mode (rosbag2's resilient preset) reads from a folder nobody may write, and nothing is left beside
    it; one with its -wal still there wasn't closed: said, not read short."""
    data = td / "data"
    for name in ("wal_1", "open_1"):
        (data / "bags" / name).mkdir(parents=True)
        db = sqlite3.connect(data / "bags" / name / f"{name}_0.db3")
        db.executescript("""PRAGMA journal_mode = WAL;
            CREATE TABLE topics(id INTEGER PRIMARY KEY, name TEXT, type TEXT, serialization_format TEXT, offered_qos_profiles TEXT);
            CREATE TABLE messages(id INTEGER PRIMARY KEY, topic_id INTEGER, timestamp INTEGER, data BLOB);
            CREATE TABLE message_definitions(id INTEGER PRIMARY KEY, topic_type TEXT, encoding TEXT, encoded_message_definition TEXT);
            INSERT INTO topics VALUES (1, '/load', 'std_msgs/msg/Float64', 'cdr', '');
            INSERT INTO message_definitions VALUES (1, 'std_msgs/msg/Float64', 'ros2msg', 'float64 data');""")
        for k in range(20):
            db.execute("INSERT INTO messages(topic_id, timestamp, data) VALUES (1, ?, ?)", (10**18 + k * 10**8, b"\0\1\0\0" + struct.pack("<d", k)))
        db.commit()
        if name == "wal_1":
            db.close()
        else:
            held = db  # (the recorder that never closed)
    modes(data, writable=False)
    before = tree(data)
    w = bagwatch.BagWatcher(data, td / "state", ["bags"], READER, 0.0)
    w.watches["bags"].look()
    held.close()
    by = {b["bag"]: b for b in w.watches["bags"].report()["bags"]}
    modes(data, writable=True)
    assert by["wal_1"]["status"] == "ok" and by["wal_1"]["messages_read"] == 20, by
    assert by["open_1"]["status"] == "failed" and "wasn't closed" in by["open_1"]["error"], by
    assert set(before) == {"bags", "bags/wal_1", "bags/wal_1/wal_1_0.db3", "bags/open_1", "bags/open_1/open_1_0.db3",
                           "bags/open_1/open_1_0.db3-wal", "bags/open_1/open_1_0.db3-shm"}
    assert {k: v for k, v in tree(data).items() if "wal_1" in k} == {k: v for k, v in before.items() if "wal_1" in k}
    # an empty -wal (rosbag2 leaves one), in a run and beside a loose file: read, in a folder that can be written, and nothing made there
    data = td / "empty"
    for f in ("run_1/run_1_0.db3", "loose.db3", "open.db3"):
        (data / "bags" / f).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(td / "data/bags/wal_1/wal_1_0.db3", data / "bags" / f)
        (data / "bags" / f"{f}-wal").write_bytes(b"x" * 64 if f == "open.db3" else b"")
    os.mkfifo(data / "bags/pipe.db3-wal")
    shutil.copy(data / "bags/loose.db3", data / "bags/pipe.db3")
    before = tree(data)
    w = bagwatch.BagWatcher(data, td / "state2", ["bags"], READER, 0.0)
    w.watches["bags"].look()
    by = {b["bag"]: b for b in w.watches["bags"].report()["bags"]}
    assert all(by[b]["status"] == "ok" and by[b]["messages_read"] == 20 for b in ("run_1", "loose.db3")), by
    assert by["open.db3"]["status"] == "failed" and "wasn't closed" in by["open.db3"]["error"], by["open.db3"]
    assert by["pipe.db3"]["status"] == "failed" and "not a regular file" in by["pipe.db3"]["error"], by["pipe.db3"]
    for b in ("bags/run_1", "bags/loose.db3"):  # (and the reader asked straight, without the jail that would stop it)
        assert subprocess.run([READER, "read", data / "bags", data / b, td / ("o-" + b.replace("/", "-"))]).returncode == 0
    assert tree(data) == before, sorted(set(tree(data)) ^ set(before))
    print("bagwatch-sqlite: ok")


def test_still_copying(td):
    """A bag that is changing again keeps its last read, and the report counts it as not read this time."""
    data = td / "data"
    for name in ("one", "two"):
        shutil.copytree(make_bags()["jackal_25"], td / name)
    shutil.copytree(td / "one", data / "bags/one")
    w = bagwatch.BagWatcher(data, td / "state", ["bags"], READER, 0.0)
    x = w.watches["bags"]
    x.look()
    w.stable_s = 0.5
    shutil.copytree(td / "two", data / "bags/two")
    x.scan()
    time.sleep(0.6)
    os.utime(next((data / "bags/one").iterdir()))
    x.look()
    r = x.report()
    assert {b["bag"]: b["unchanged"] for b in r["bags"]} == {"one": True, "two": False} and r["bags_skipped_unchanged"] == 1, r
    print("bagwatch-copying: ok")


def children(pid):
    """The bag reader's process under pid, or None."""
    for d in Path("/proc").iterdir():
        if d.name.isdigit():
            try:
                if int((d / "stat").read_text().rsplit(")", 1)[1].split()[1]) == pid and (d / "comm").read_text().strip() == "fleet_ingest" and b"\0read\0" in (d / "cmdline").read_bytes():
                    return int(d.name)
            except (OSError, IndexError):
                pass


def test_stopped_while_reading(td):
    """The server told to stop while a bag is read (SIGTERM to it; to it and all it started, as Ctrl+C and systemd do): that bag
    isn't blamed, and is read when the server is back."""
    data, state = td / "data", td / "state"
    (data / "bags").mkdir(parents=True)
    state.mkdir()
    first = data / "bags/r0.mcap"
    shutil.copy(SLICES / "navwareset_15.slice.mcap", first)
    for k in range(1, 4):  # (180 MB each: long enough to be caught reading)
        os.link(first, data / f"bags/r{k}.mcap")
    for group in (False, True):
        server = Server(data, state, stable="1")
        try:
            end, reader = time.monotonic() + 30, None
            while reader is None and time.monotonic() < end:
                reader = children(server.p.pid)
            assert reader, "no reader was seen"
            os.kill(reader, signal.SIGSTOP)  # (held, so the server is told to stop while it reads)
            time.sleep(0.3)
            (os.killpg if group else os.kill)(server.p.pid, signal.SIGTERM)
            if group:
                os.kill(reader, signal.SIGCONT)
            server.p.wait(15)
        finally:
            if server.p.poll() is None:
                server.stop(signal.SIGKILL)
        assert not Path(f"/proc/{reader}").exists(), "the reader outlived the server"
        kept = [json.loads(f.read_text()) for f in (state / "fleets/.bags/bags").glob("*/result.json")]
        assert not [r for r in kept if r["status"] == "failed"], (group, kept)
    server = Server(data, state, stable="1")
    try:
        until("the bags are read after all", lambda: server.fleet()["ok"] + server.fleet()["partial"] == 4)
        assert server.fleet()["failed"] == 0
    finally:
        server.stop(signal.SIGKILL)
    print("bagwatch-stopped: ok")


class Server:
    def __init__(self, data, state, watch=("bags",), stable="2", **env):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        self.base = f"http://127.0.0.1:{self.port}"
        self.log = open(state.parent / "server.log", "a+")
        args = [ROOT / "scripts/omxplorer-server", "--data", data, "--state", state, "--host", "127.0.0.1", "--port", str(self.port), "--cpu"]
        for w in watch:
            args += ["--watch", w]
        self.p = subprocess.Popen(args, stdout=self.log, stderr=subprocess.STDOUT, start_new_session=True, env=dict(
            os.environ, OMX_ACCESS_KEY=KEY, OMX_CONFIG=str(state / "cfg"), OMX_WATCH_STABLE_S=stable, MOJOUI_PYTHON=sys.executable, **env))
        self.http = httpx.Client(base_url=self.base, headers={"Authorization": f"Bearer {KEY}"}, timeout=20)
        until("the server is up", self.up, 30)

    def up(self):
        assert self.p.poll() is None, self.text()
        try:
            return self.http.get("/health").status_code == 200
        except httpx.TransportError:
            return False

    def text(self):
        return Path(self.log.name).read_text()

    def ingests(self):
        return [json.loads(x) for x in self.text().splitlines() if x.startswith('{"event": "ingest"')]

    def fleet(self, name="bags"):
        return next(f for f in self.http.get("/api/data").json()["fleets"] if f["name"] == name)

    def stop(self, how=signal.SIGTERM):
        self.p.send_signal(how)
        self.p.wait(10)


LINKED = {"linked": "link outside the watched folder", "loose.mcap": "link outside the watched folder",
          "mixed": "mixed_1.mcap: link outside the watched folder", "latest": "a link: not read (what it points at is read by its own name)"}


def links(td, drop):
    """Links in a watched folder: to a run elsewhere, to a loose bag file, one split of a run, and one to a run beside it."""
    (drop / "linked").symlink_to(td / "secret")
    (drop / "loose.mcap").symlink_to(td / "secret" / "x.mcap")
    (drop / "mixed").mkdir()
    shutil.copy(td / "secret" / "x.mcap", drop / "mixed" / "mixed_0.mcap")
    (drop / "mixed" / "mixed_1.mcap").symlink_to(td / "secret" / "x.mcap")
    (drop / "latest").symlink_to("jackal_25")


def test_links_are_refused(td):
    """Without a server: what a look says about links, a watched folder turned into one, and the reader asked all the same."""
    bags = make_bags()
    data, state, drop = td / "data", td / "state", td / "data/bags"
    shutil.copytree(bags["jackal_25"], drop / "jackal_25")
    (td / "secret").mkdir()
    shutil.copy(bags["jackal_25"] / "jackal_25_0.mcap", td / "secret/x.mcap")
    links(td, drop)
    (drop / "notes").symlink_to(td / "outside.txt")  # (no bag: not listed)
    w = bagwatch.BagWatcher(data, state, ["bags"], READER)
    found = w.watches["bags"].scan()
    assert {b: f[2] for b, f in found.items()} == {**LINKED, "jackal_25": ""}, found
    for bag in ("linked", "loose.mcap"):
        out = td / f"out-{bag}"
        assert subprocess.run([READER, "read", drop, drop / bag, out]).returncode == 1
        assert json.loads((out / "bag.json").read_text()) == {"error": "link outside the watched folder"} and len(list(out.iterdir())) == 1
    assert subprocess.run([READER, "read", drop, drop / "jackal_25", td / "out"]).returncode == 0  # (the same reader, a bag of its own)
    drop.rename(td / "moved")
    drop.symlink_to(td / "moved")
    assert w.watches["bags"].scan() is None, "a watched folder that became a link is still looked at"
    print("bagwatch-links: ok")


def test_on_the_server(td, shots):
    bags = make_bags()
    data, state = td / "data", td / "state"
    drop = data / "bags"
    drop.mkdir(parents=True)
    state.mkdir()
    (td / "secret").mkdir()
    (td / "secret" / "x.mcap").write_bytes((bags["jackal_25"] / "jackal_25_0.mcap").read_bytes())
    server = Server(data, state)
    try:
        assert server.fleet() == {"name": "bags", "ok": 0, "partial": 0, "failed": 0, "finished_at": "", "reading": "",
                                  "problems": [], "more_problems": 0, "ready": False}

        # a bag copied in slowly, as rsync --partial or a browser would: a .part first, longer than the 2 s of stillness
        src = bags["jackal_15"]
        (drop / "jackal_15").mkdir()
        for k in range(2):  # (while the second split is on its way the first is whole and still: not read yet)
            whole = (src / f"jackal_15_{k}.mcap").read_bytes()
            part = drop / "jackal_15" / f"jackal_15_{k}.mcap.part"
            with open(part, "wb") as f:
                for i in range(8):
                    f.write(whole[i * len(whole) // 8:(i + 1) * len(whole) // 8])
                    f.flush()
                    time.sleep(0.5)
            part.rename(part.with_suffix(""))
        assert server.ingests() == [], "read before its copy ended"
        modes(data, writable=False)  # (from here on nobody can write there, as a read-only mount)
        before = tree(data)
        until("the first fleet", lambda: server.fleet()["ready"])
        time.sleep(5)
        assert len(server.ingests()) == 1, server.text()
        report = json.loads((state / "fleets/bags/ingest_report.json").read_text())
        assert (report["bags_ok"] + report["bags_partial"], report["bags_failed"], report["bags_skipped_unchanged"]) == (1, 0, 0)
        b = report["bags"][0]
        assert b["bag"] == "jackal_15" and b["splits_read"] == 2 and b["bytes"] == sum(f.stat().st_size for f in src.iterdir()) and b["error"] == "" and b["cameras"] > 0
        assert abs(b["duration_s"] - 4) < 0.2 and 0 < b["ingest_ms"] <= report["total_ms"]
        assert {t["topic"] for t in b["skipped_topics"]} == {"/annotations/pedestrians", "/annotations/robot_pose"} and b["status"] == "partial", b
        assert all(t["reason"] == "protobuf" and t["messages"] > 0 for t in b["skipped_topics"])
        assert b["messages_read"] + sum(t["messages"] for t in b["skipped_topics"]) == int(rows(state / "fleets/bags/runs.csv")[0]["messages"])
        assert tree(data) == before and not (drop / "fleet").exists(), "the data folder was written to"

        # a broken bag and a good one together: one failed, with why; the others read; the first not read again
        modes(data, writable=True)
        shutil.copytree(bags["jackal_25"], drop / "jackal_25")
        (drop / "cut_1").mkdir()
        (drop / "cut_1" / "cut_1_0.mcap").write_bytes(b"not an mcap file at all" * 100)
        links(td, drop)
        modes(data, writable=False)
        until("the second fleet", lambda: len(server.ingests()) == 2)
        report = json.loads((state / "fleets/bags/ingest_report.json").read_text())
        assert (report["bags_ok"] + report["bags_partial"], report["bags_failed"], report["bags_skipped_unchanged"]) == (2 - 1, 1 + 4, 1), report
        by = {b["bag"]: b for b in report["bags"]}
        assert by["cut_1"]["status"] == "failed" and by["cut_1"]["error"] and str(td) not in by["cut_1"]["error"], by["cut_1"]
        assert by["jackal_15"]["unchanged"] and not by["jackal_25"]["unchanged"]
        for bag, why in LINKED.items():
            b = by[bag]
            assert b["status"] == "failed" and b["error"] == why and (b["splits_read"], b["messages_read"]) == (0, 0), b
        assert not [f for f in (state / "fleets").rglob("*") if f.is_file() and b"secret" in f.read_bytes()], "a link's target is named"
        assert [r["run"] for r in rows(state / "fleets/bags/runs.csv")] == ["jackal_15", "jackal_25"]
        line = server.fleet()
        assert (line["ok"] + line["partial"], line["failed"]) == (2, 1 + 4) and any(p.startswith("cut_1: ") for p in line["problems"])
        assert str(td) not in json.dumps(line)

        # who may ask: nobody without the key; a fleet by its name only
        anon = httpx.Client(base_url=server.base, headers={"Origin": server.base})
        assert anon.get("/api/data").status_code == 401
        page = server.http.get("/", headers={"Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document"}).text
        sid = re.search(r'data-sid="([0-9a-f]+)"', page).group(1)
        assert anon.post(f"/api/open/{sid}", json={"scope": "fleets", "path": "bags"}).status_code == 401
        for bad in ("nope", "../fleets/bags", "bags/", ".bags", "bags/story.json", "../../mojoui/server-access-key"):
            assert server.http.post(f"/api/open/{sid}", json={"scope": "fleets", "path": bad}).status_code == 404, bad

        browser(server, shots)
        versions = sorted((state / "fleets/.versions/bags").iterdir())
        server.stop()

        # a server started again: the same bags, nothing read, the same fleet, a line in the log
        server = Server(data, state)
        until("the pass after a restart", lambda: len(server.ingests()) == 3)
        last = server.ingests()[-1]
        assert (last["bags_ok"], last["bags_partial"], last["bags_failed"], last["bags_skipped_unchanged"]) == (0, 0, 0, 3 + 4), last
        assert sorted((state / "fleets/.versions/bags").iterdir()) == versions, "the fleet was made again"
        assert len((state / "fleets/bags.ingest.jsonl").read_text().splitlines()) == 3

        # the share goes away (an empty folder looks like it): the fleet stays; one bag gone: the fleet without it
        modes(data, writable=True)
        drop.rename(data / "away")
        drop.mkdir()
        time.sleep(3)
        assert server.fleet()["ready"] and len(server.ingests()) == 3
        drop.rmdir()
        (data / "away").rename(drop)
        shutil.rmtree(drop / "jackal_15")
        until("the fleet without a bag", lambda: len(server.ingests()) == 4)
        assert [r["run"] for r in rows(state / "fleets/bags/runs.csv")] == ["jackal_25"]
        assert "INGEST_ERROR" not in server.text().upper(), server.text()
    finally:
        server.stop(signal.SIGKILL)
        modes(data, writable=True)
    print("bagwatch-server: ok")


def browser(server, shots):
    """The Fleets line in the Data Folder drawer, and the fleet it opens."""
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
        ctx = b.new_context(viewport={"width": 1440, "height": 900})
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto(f"{server.base}/login")
        page.fill("input[type=password]", KEY)
        page.keyboard.press("Enter")
        page.wait_for_selector("#mojoui-server-toggle", timeout=20000)
        page.click("#mojoui-server-toggle")
        line = page.wait_for_selector(".mojoui-srv-fleet", timeout=10000)
        assert re.fullmatch(r"bags · 0 ok · 2 partial · 5 failed · \d\d:\d\d", line.inner_text()), line.inner_text()
        notes = [n.inner_text() for n in page.query_selector_all(".mojoui-srv-note")]
        assert any(n.startswith("cut_1: ") for n in notes) and any("/annotations/pedestrians (protobuf)" in n for n in notes), notes
        page.screenshot(path=str(shots / "fleets-line.png"))
        line.click()
        page.get_by_text("Which runs stood still").first.wait_for(timeout=30000)
        page.wait_for_timeout(5000)
        page.screenshot(path=str(shots / "fleet-open.png"))
        seen = page.inner_text("body")
        assert all(t in seen for t in ("A fleet of 2 robot runs", "Every bag in bags as a run", "jackal_15, jackal_25", "moments", "stops", "Rows 2")), seen
        assert page.locator("#mojoui-server-drawer").is_hidden()
        assert not errors, errors
        b.close()


if __name__ == "__main__":
    shots = WORK / "shots"
    shots.mkdir(parents=True, exist_ok=True)
    tests = {"inside": test_watches_stay_inside, "links": test_links_are_refused, "joined": test_joined_like_one_read, "sqlite": test_sqlite_bags, "copying": test_still_copying, "stopped": test_stopped_while_reading, "server": lambda td: test_on_the_server(td, shots)}
    for name in sys.argv[1:] or tests:
        with tempfile.TemporaryDirectory(dir=WORK) as td:
            tests[name](Path(td))
    print("S2 BAGWATCH TESTS PASSED: " + ", ".join(sys.argv[1:] or tests))
