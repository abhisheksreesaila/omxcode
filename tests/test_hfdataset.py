"""A LeRobot dataset opened from a link (mojoui.lerobothub, robotics round 2, L2), against a stand-in Hub (tests/fake_hub.py) that serves a
folder by range and counts what it sends.

    .pixi/envs/default/bin/python tests/test_hfdataset.py [DATASET] [binary]     DATASET: DROID 1.0.1's tables (default /mnt/data/datasets/droid_1.0.1)

From an empty cache: the table equals the one the local folder gives, value by value; what crossed is a small share; a second open asks
nothing; a stopped one goes on where it was; a token isn't seen by `ps` nor by another host; every bad dataset is refused in words."""
import fcntl
import http.server
import json
import os
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import numpy as np
import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tests"))
from fake_hub import SHA, FakeHub  # noqa: E402

TOKEN = "hf_test-only-not-a-key"


def main():
    data = Path(sys.argv[1] if len(sys.argv) > 1 else "/mnt/data/datasets/droid_1.0.1").resolve()
    binary = Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "build/l2/test_hfdataset").resolve()
    fleet = Path(sys.argv[3] if len(sys.argv) > 3 else binary.parent / "test_lerobotfleet").resolve()  # (built beside it: scripts/robotdata_tests.sh)
    (ROOT / "build").mkdir(exist_ok=True)
    tmp = Path(tempfile.mkdtemp(dir=ROOT / "build", prefix="hf-"))
    small, big = tmp / "small", data
    make_small(small)
    hub = FakeHub({"lab/droid": big, "lab/small": small})
    try:
        run(tmp, hub, data, binary, small, fleet)
    finally:
        hub.close()
        shutil.rmtree(tmp)
    print("hfdataset: ok")


def make_small(folder, **info):
    """Three episodes, two of them with a gripper that closes; one camera; a video of six seconds."""
    noise = np.random.default_rng(1)  # (columns nobody asks for, which don't pack)
    (folder / "meta/episodes/chunk-000").mkdir(parents=True)
    (folder / "data/chunk-000").mkdir(parents=True)
    (folder / "videos/observation.images.top/chunk-000").mkdir(parents=True)
    f32 = {"dtype": "float32", "shape": [1], "names": None}
    said = {"codebase_version": "v3.0", "robot_type": "arm", "fps": 10, "total_episodes": 3, "data_path": "data/chunk-{chunk_index:03d}/file-{file_index:03d}.parquet",
            "video_path": "videos/{video_key}/chunk-{chunk_index:03d}/file-{file_index:03d}.mp4",
            "features": {"observation.images.top": {"dtype": "video", "shape": [96, 128, 3]}, "observation.gripper_position": f32, "action.gripper_position": f32}} | info
    (folder / "meta/info.json").write_text(json.dumps(said))
    cam = "videos/observation.images.top/"
    pq.write_table(pa.table({
        "episode_index": [0, 1, 2], "length": [20, 20, 20], "tasks": [["put it away"], ["open the drawer"], ["take the cup"]], "building": ["A", "B", None],
        "data/chunk_index": [0, 0, 0], "data/file_index": [0, 0, 0], cam + "chunk_index": [0, 0, 0], cam + "file_index": [0, 0, 0], cam + "from_timestamp": [0.0, 2.0, 4.0], cam + "to_timestamp": [2.0, 4.0, 6.0],
        "stats/observation.gripper_position/min": [[0.0], [0.0], [0.5]], "stats/observation.gripper_position/max": [[0.9], [0.8], [0.5]],
        "stats/other/mean": [noise.random(60_000).tolist() for _ in range(3)]}), folder / "meta/episodes/chunk-000/file-000.parquet")
    n = 60
    pq.write_table(pa.table({"episode_index": [i // 20 for i in range(n)], "timestamp": pa.array([(i % 20) / 10 for i in range(n)], pa.float32()), "observation.gripper_position": pa.array([i / n for i in range(n)], pa.float32()),
                             "action.gripper_position": pa.array([i / n / 2 for i in range(n)], pa.float32()), "state": [noise.random(3_000).tolist() for _ in range(n)]}), folder / "data/chunk-000/file-000.parquet")
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=128x96:rate=10:duration=6", "-c:v", "libx264", "-g", "5", "-pix_fmt", "yuv420p", folder / "videos/observation.images.top/chunk-000/file-000.mp4"], check=True)


def run(tmp, hub, data, binary, small, fleet):
    env = {**os.environ, "MOJOUI_HF_BASE": hub.url, "XDG_CACHE_HOME": str(tmp / "cache")}
    env.pop("HF_TOKEN", None)
    kept = tmp / "cache/omxplorer/hub"

    def call(*words, fails=False, **more):
        p = subprocess.run([binary, *map(str, words)], capture_output=True, text=True, env={**env, **more}, timeout=60)
        assert (p.returncode != 0) == fails, p.stdout[-1500:] + p.stderr[-1500:]
        if fails:
            return p.stdout + p.stderr
        return {k: v.replace(",", "") if k == "FETCHED" else v for k, _, v in (x.partition(" ") for x in p.stdout.splitlines())}

    print(subprocess.run([binary, "links"], capture_output=True, text=True, env=env, check=True).stdout.strip())
    print(subprocess.run([binary, "links"], capture_output=True, text=True, env={k: v for k, v in env.items() if k != "MOJOUI_HF_BASE"}, check=True).stdout.strip(), "(the real Hub's addresses too)")
    redirects(tmp, small, binary, env)
    print(subprocess.run([binary, "spans"], capture_output=True, text=True, env=env, check=True, timeout=30).stdout.strip())

    # from an empty cache: the same table as the folder on the disk gives
    hub.reset()
    said = call("open", "hf://lab/droid", tmp / "far")
    whole = sum(f.stat().st_size for f in (data / "meta/episodes").rglob("*.parquet"))
    got, asked, ms = said["FETCHED"].split()
    assert said["NAME"] == "lab/droid" and Path(said["FOLDER"]) == (kept / "lab--droid" / SHA).resolve(), said
    assert abs(hub.sent - int(got)) < 20_000 and hub.sent < 12_000_000 and whole > 50 * hub.sent, (hub.sent, got, whole)
    assert len(hub.asked) < 120, len(hub.asked)
    here = tmp / "here"
    here.mkdir()
    near = subprocess.run([fleet, "read", data, here], capture_output=True, text=True, env=env, timeout=60)
    assert near.returncode == 0, near.stderr
    a, b = pq.read_table(tmp / "far/episodes.parquet"), pq.read_table(here / "episodes.parquet")
    assert a.column_names == b.column_names and a.num_rows == b.num_rows == int(said["EPISODES"])
    for c in a.column_names:
        x, y = a[c].combine_chunks(), b[c].combine_chunks()
        if pa.types.is_string(x.type) or pa.types.is_dictionary(x.type) or pa.types.is_large_string(x.type):
            x, y = x.cast(pa.string()), pc.replace_substring(y.cast(pa.string()), str(data) + "/", said["FOLDER"] + "/")
        assert x.equals(y), c
    print(f"open: ok ({a.num_rows:,} episodes, {len(a.column_names)} columns equal to the local folder's; {hub.sent / 1e6:.1f} of {whole / 1e6:.0f} MB in {asked} requests, {float(ms):.0f} ms)")

    hub.reset()
    said = call("open", "https://huggingface.co/datasets/lab/droid/tree/main/meta")
    assert hub.asked == [] and said["FETCHED"].startswith("0 0 ") and int(said["EPISODES"]) == a.num_rows, (hub.asked, said)
    print(f"again: ok (nothing asked, {float(said['FETCHED'].split()[2]):.0f} ms)")
    call("open", "hf://lab/droid@main")
    assert hub.asked == ["/api/datasets/lab/droid/revision/main"], hub.asked
    print("newest: ok (@main asks for the commit, and nothing else when it's the same)")

    # stopped half way: nothing broken is kept, and the rest is all that's asked for
    shutil.rmtree(kept)
    hub.delay = 0.03
    hub.reset()
    said = call("stop", "hf://lab/droid", 4_000_000)
    assert said["STOPPED"].startswith("True"), said
    time.sleep(0.3)
    first = hub.sent
    folder = kept / "lab--droid" / SHA
    kept_already = sum(int(w[2]) - int(w[1]) for w in (x.split() for x in (folder / "fetched.txt").read_text().splitlines()) if w[0] == "here")
    assert not list(kept.rglob(".fetch-*")) and 0 < kept_already < first + 1, (kept_already, first)
    with open(folder / "fetched.txt", "a") as f:  # (and the power went in the middle of a line)
        f.write("here 0 99999")
    hub.delay = 0.0
    hub.reset()
    said = call("open", "hf://lab/droid", tmp / "far2")
    assert pq.read_table(tmp / "far2/episodes.parquet").equals(a) and "FETCHED" in said
    assert hub.sent + kept_already < 12_000_000 and int(said["FETCHED"].split()[0]) < int(got) - kept_already + 200_000, (hub.sent, kept_already, got)
    print(f"stopped: ok (at {first / 1e6:.1f} MB sent, {kept_already / 1e6:.1f} MB kept; the next open fetched {hub.sent / 1e6:.1f} MB)")
    held = next(folder.rglob("*.parquet"))
    held.unlink()  # (a file someone deleted comes again)
    hub.reset()
    call("open", "hf://lab/droid", tmp / "far3")
    assert pq.read_table(tmp / "far3/episodes.parquet").equals(a) and 0 < hub.sent < 3_000_000
    print("deleted: ok")

    # a picked episode: its part of the video, and its gripper
    hub.reset()
    p = subprocess.run([binary, "watch", "hf://lab/small", "1", "top"], capture_output=True, text=True, env=env, timeout=60)
    lines = [x.split() for x in p.stdout.splitlines()]
    clip = next(x for x in lines if x[0] == "CLIP")
    frames = subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", clip[1]], capture_output=True, text=True).stdout.strip()
    assert frames == "20" and clip[1].startswith(str(tmp / "cache/omxplorer/clips/")), (p.stdout, frames)
    told = {x[1]: [float(v) for v in x[2:]] for x in lines if x[0] == "CHANNEL"}
    t = pq.read_table(small / "data/chunk-000/file-000.parquet").slice(20, 20)
    assert told == {"measured": t["observation.gripper_position"].to_pylist(), "told": t["action.gripper_position"].to_pylist()}, told
    shard = small / "data/chunk-000/file-000.parquet"
    assert hub.sent < shard.stat().st_size, (hub.sent, shard.stat().st_size)
    print(f"watch: ok (20 pictures, 2 gripper lines equal to pyarrow's; clip {float(clip[2].replace(",", "")):.0f} ms)")

    # a token: to the Hub alone, and never on a command line
    shutil.rmtree(kept / "lab--small")
    hub.reset()
    hub.delay = 0.05
    seen = []

    def look():
        while not done.is_set():
            for c in Path("/proc").glob("[0-9]*/cmdline"):
                try:
                    seen.append(c.read_bytes())
                except OSError:
                    pass

    done = threading.Event()
    eye = threading.Thread(target=look)
    eye.start()
    call("open", "hf://lab/small", HF_TOKEN=TOKEN)
    done.set()
    eye.join()
    hub.delay = 0.0
    assert any(c.startswith(b"curl\0") for c in seen) and not any(TOKEN.encode() in c for c in seen)
    assert all((auth == f"Bearer {TOKEN}") == (not path.startswith("/cdn/")) for path, auth in hub.auth) and any(p.startswith("/cdn/") for p, _ in hub.auth), hub.auth
    assert not any(TOKEN.encode() in f.read_bytes() for f in kept.rglob("*") if f.is_file() and f.stat().st_size < 1 << 20)
    print("token: ok (sent to the Hub, not to where it redirects; in no command line, in no file)")

    bad(tmp, hub, call, kept)
    greedy(tmp, hub, call, kept)
    together(tmp, hub, call, kept, binary, env)


def greedy(tmp, hub, call, kept):
    """A server that says too much, or sends too much: refused in words, and nothing of it stays."""
    make_small(tmp / "greedy")
    hub.folders["lab/greedy"] = tmp / "greedy"
    table = "file-000.parquet"

    def left():
        """The longest file kept, holes included; temporary files gone."""
        assert not list(kept.rglob(".fetch-*")) and not list(kept.rglob("*.part")) and not list(kept.rglob("*.tmp-*"))
        return max([f.stat().st_size for f in (kept / "lab--greedy").rglob("*") if f.is_file()], default=0)

    for claim in [5 * 10**12, 100 * 10**9, 5 * 10**9]:
        hub.claims = {table: claim}
        said = call("open", "hf://lab/greedy", fails=True)
        assert "GB" in said and left() < 1_000_000, (claim, said[-300:], left())
        shutil.rmtree(kept / "lab--greedy")
    hub.claims = {table: 3 * 10**9}  # (long for what it is, and not for a file: it opens)
    assert call("open", "hf://lab/greedy")["EPISODES"] == "3"
    shutil.rmtree(kept / "lab--greedy")
    hub.claims = {}
    size = (tmp / "greedy/meta/info.json").stat().st_size
    hub.listing = [{"type": "file", "path": "meta/info.json", "size": size}] + [{"type": "file", "path": f"meta/episodes/{i:03d}.parquet", "size": 3 * 10**9} for i in range(40)]
    said = call("open", "hf://lab/greedy", fails=True)
    assert "120.0 GB" in said and left() < 1_000_000, (said[-300:], left())
    shutil.rmtree(kept / "lab--greedy")
    hub.listing = [{"type": "directory", "path": f"meta/d{i}", "size": 0} for i in range(400)] + [{"type": "file", "path": f"meta/{i}", "size": 1} for i in range(600)]
    said = call("open", "hf://lab/greedy", fails=True)
    assert "1000 files" in said, said[-300:]  # (the Hub's page counts folders too: there may be a next one)
    hub.listing = None

    # more bytes than were asked for, in chunks that say no length
    hub.chunked = ("/meta/info.json", b"{" + b" " * 5000)
    said = call("open", "hf://lab/greedy", fails=True)
    record = kept / "lab--greedy" / SHA / "fetched.txt"
    assert "more than was asked for" in said and "info.json" not in "".join(x for x in (record.read_text().splitlines(True) if record.exists() else []) if x.startswith("here")), said[-300:]
    hub.chunked = ("/tree/", b"[" + b" " * (5 << 20) + b"]")
    shutil.rmtree(kept / "lab--greedy")
    said = call("open", "hf://lab/greedy", fails=True)
    assert "more than was asked for" in said and not list(kept.rglob("lab--greedy/*/listed-*")), said[-300:]
    hub.chunked = None
    hub.once = ("/meta/info.json", 503)  # (once busy, then well: curl asks again)
    assert call("open", "hf://lab/greedy")["EPISODES"] == "3"
    call("greedy", hub.url, tmp / "store")
    f = tmp / "greedy/meta/episodes/chunk-000/file-000.parquet"  # (a footer made to be slow: a row group a row)
    row = pq.read_table(f).slice(0, 1).select(["episode_index", "length"])
    with pq.ParquetWriter(f, row.schema) as w:
        for _ in range(20_001):
            w.write_table(row)
    shutil.rmtree(kept / "lab--greedy")
    t0 = time.monotonic()
    said = call("open", "hf://lab/greedy", fails=True)
    assert "20001 row groups" in said and time.monotonic() - t0 < 5, (said[-300:], time.monotonic() - t0)
    print("greedy: ok (sizes, sums, folders in a listing, bodies without a length; nothing of them is kept)")


def together(tmp, hub, call, kept, binary, env):
    """Two windows on one dataset: one fetches at a time, the other finds what it brought; every byte noted as here is the Hub's."""
    folder = kept / "lab--droid" / SHA
    if (kept / "lab--droid").exists():
        shutil.rmtree(kept / "lab--droid")
    hub.reset()
    call("open", "hf://lab/droid")
    alone = len(hub.asked)
    shutil.rmtree(kept / "lab--droid")
    hub.reset()
    both = [subprocess.Popen([binary, "open", "hf://lab/droid"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env) for _ in range(2)]
    said = [p.communicate(timeout=60)[0] for p in both]
    assert all(p.returncode == 0 for p in both) and all("EPISODES 95658" in s for s in said), said
    assert len(hub.asked) < alone * 1.3 + 8, (len(hub.asked), alone)
    n = 0
    for w in (x.split(" ", 3) for x in (folder / "fetched.txt").read_text().splitlines()):
        if w[0] == "here":
            a, b = int(w[1]), int(w[2])
            with open(folder / w[3], "rb") as x, open(hub.folders["lab/droid"] / w[3], "rb") as y:
                x.seek(a), y.seek(a)
                assert x.read(b - a) == y.read(b - a), w
            n += b - a
    # a window that is fetching: the other waits for it, and stops waiting when it's told to
    shutil.rmtree(folder)
    folder.mkdir()
    with open(folder / ".lock", "w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        p = subprocess.Popen([binary, "open", "hf://lab/droid"], stdout=subprocess.PIPE, text=True, env=env)
        time.sleep(1)
        assert p.poll() is None and not (folder / "fetched.txt").exists(), "it wrote while another window was fetching"
    assert "EPISODES 95658" in p.communicate(timeout=60)[0]
    shutil.rmtree(kept / "lab--droid")
    assert call("open", "hf://lab/small", MOJOUI_NO_FLOCK="1", XDG_CACHE_HOME=str(tmp / "nolocks"))["EPISODES"] == "3"  # (a disk without locks)
    call("stale", hub.url, tmp / "stale")
    print(f"together: ok (two at once: {len(said)} open, {n / 1e6:.1f} MB noted, each equal to the Hub's; one waits for the other)")


def redirects(tmp, small, binary, env):
    """A clip over https follows a redirect on the same server (the Hub's own storage: test_hfdataset.mojo's leads), never one to
    plain http, to another host, or on and on, whether the server says so at once or only to ffmpeg; a certificate nobody trusts ends it."""
    video = (small / "videos/observation.images.top/chunk-000/file-000.mp4").read_bytes()
    asked = []

    class Site(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_HEAD(self):
            self.answer(True)

        def do_GET(self):
            self.answer(False)

        def answer(self, head):
            asked.append((self.server.kind, self.headers["Host"].split(":")[0], self.path))
            if self.path == "/late.mp4" and head:  # (it shows where it leads only to the one who fetches)
                self.send_response(200)
                self.send_header("Content-Length", "9")
                return self.end_headers()
            if self.path != "/v.mp4":
                other = f"https://127.0.0.1:{tls.server_port}/v.mp4"
                self.send_response(302)
                self.send_header("Location", {"/https": f"https://localhost:{tls.server_port}/v.mp4", "/http": f"http://localhost:{plain.server_port}/v.mp4", "/twice": "/https.mp4", "/round": "/round.mp4",
                                              "/other": other, "/late": other, "/user": f"https://localhost:{tls.server_port}@127.0.0.1:{tls.server_port}/v.mp4"}[self.path.removesuffix(".mp4")])
                self.send_header("Content-Length", "0")
                return self.end_headers()
            a = int(self.headers["Range"].removeprefix("bytes=").split("-")[0]) if "Range" in self.headers else 0
            self.send_response(206 if "Range" in self.headers else 200)
            self.send_header("Content-Range", f"bytes {a}-{len(video) - 1}/{len(video)}")
            self.send_header("Content-Length", str(len(video) - a))
            self.end_headers()
            if not head:
                self.wfile.write(video[a:])

    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1", "-keyout", tmp / "key.pem", "-out", tmp / "cert.pem"],
                   check=True, capture_output=True)
    tls, plain = (http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site) for _ in range(2))
    tls.kind, plain.kind = "https", "http"
    tls.handle_error = lambda *_: None
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain(tmp / "cert.pem", tmp / "key.pem")
    tls.socket = c.wrap_socket(tls.socket, server_side=True)
    for s in (tls, plain):
        threading.Thread(target=s.serve_forever, daemon=True).start()

    def cut(name, **more):
        asked.clear()
        p = subprocess.run([binary, "cut", f"https://localhost:{tls.server_port}/{name}.mp4#t=1,2"], capture_output=True, text=True, timeout=60, env={**{k: v for k, v in env.items() if k != "MOJOUI_HF_BASE"}, **more})
        return p.returncode == 0 and "CLIP /" in p.stdout, p.stdout + p.stderr

    trust = {"SSL_CERT_FILE": str(tmp / "cert.pem")}
    ok, said = cut("https", **trust)
    assert ok and ("https", "localhost", "/v.mp4") in asked, (said, asked)
    ok, said = cut("twice", **trust)
    assert ok, (said, asked)
    for bad in ["http", "other", "late", "user", "round"]:
        ok, said = cut(bad, **trust)
        assert not ok and asked and all(a[:2] == ("https", "localhost") and a[2] != "/v.mp4" for a in asked), (bad, said, asked)
        assert bad != "other" or "isn't its own" in said, said
    ok, said = cut("v")
    assert not ok and not asked, (said, asked)
    for s in (tls, plain):
        s.shutdown()
        s.server_close()
    print("redirects: ok (on the same server plays; to plain http, to another host, or on and on isn't followed; a certificate nobody trusts isn't either)")


def bad(tmp, hub, call, kept):
    """What a dataset, or its server, may try."""
    def refused(name, words, build=None, **info):
        if build is None:
            build = tmp / name
            make_small(build, **info)
        hub.folders["lab/" + name] = build
        said = call("open", "hf://lab/" + name, fails=True)
        assert words in said, (name, said)
        return said

    up = "../../../../../../tmp/x-{file_index}.mp4"
    for name, info in {"up": {"video_path": up}, "root": {"video_path": "/etc/{video_key}.mp4"}, "web": {"video_path": "file:///etc/passwd"}, "web2": {"video_path": "videos/http://evil/{file_index}"},
                       "data-up": {"data_path": "data/../../{file_index}.parquet"}, "over": {"data_path": "meta/info.json"}, "record": {"data_path": "fetched.txt"},
                       "key": {"features": {"../../../x": {"dtype": "video", "shape": [1]}}}, "field": {"video_path": "videos/{evil}.mp4"},
                       "no-features": {"features": {}, "data_path": "../../etc/passwd"}, "no-features2": {"features": {}, "data_path": "fetched.txt"}, "no-video": {"features": {}, "video_path": up},
                       "wide": {"data_path": "data/{file_index:0999999999d}.parquet"}}.items():
        refused(name, "isn't a path inside it", **info)
    refused("not-lerobot", "isn't a LeRobot dataset", build=tmp / "far")
    old = tmp / "v1"
    make_small(old, codebase_version="v1.6")
    refused("v1", "v2 and v3 open here", build=old)
    hub.listing = [{"type": "file", "path": "meta/../../../x", "size": 5}]
    refused("listing", "leaves its folder")
    hub.listing = [{"type": "file", "path": "meta/info.json", "size": 5 << 30}, {"type": "file", "path": "meta/episodes/a.parquet", "size": 100}]
    refused("huge", "too big for what it should be")
    hub.listing = [{"type": "file", "path": "meta/info.json", "size": 50}, {"type": "file", "path": "meta/episodes/a.parquet", "size": -4}]
    refused("negative", "has no size")
    hub.listing = [{"type": "file", "path": f"meta/{i}", "size": 1} for i in range(1000)]
    refused("many", "1000 files")
    hub.listing = None
    junk = tmp / "junk"
    make_small(junk)
    (junk / "meta/episodes/chunk-000/file-000.parquet").write_bytes(b"PAR1" + os.urandom(4000) + b"\xff\xff\xff\x7fPAR1")
    refused("junk", "isn't a Parquet file", build=junk)
    hub.no_ranges = True  # (a server that answers a range with the whole file)
    fat = tmp / "fat"
    make_small(fat)
    refused("fat", "more than was asked for", build=fat)
    hub.no_ranges = False
    for code, words in {404: "no such thing", 403: "private", 429: "too many requests"}.items():
        hub.refuse = ("/tree/", code)
        refused(f"code{code}", words)
    hub.refuse = None
    assert "isn't there, or it's private" in call("open", "hf://lab/nobody", fails=True)
    for away in ({"MOJOUI_PUBLIC": "1"}, {"OMX_SERVER": "1"}):
        hub.reset()
        assert "on your own machine" in call("open", "hf://lab/small", fails=True, **away) and hub.asked == []
    assert "Hugging Face: curl: (" in call("open", "hf://lab/gone", fails=True, MOJOUI_HF_BASE="http://127.0.0.1:9")
    assert not list(kept.rglob(".fetch-*")) and not Path("/tmp/x-0.mp4").exists()
    print("refused: ok (paths out of the dataset, listings, sizes, junk, a server without ranges, no such dataset, a shared copy, no network)")


if __name__ == "__main__":
    main()
