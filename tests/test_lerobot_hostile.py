"""A LeRobot dataset somebody else made, wrong or on purpose (robotics round 2, L1, review round 1): paths, numbers, statistics, links
and pipes in its meta/ and its videos. Nothing hangs, nothing outside the dataset is read or fetched, one bad episode costs only its own cells.

    pixi run python -I tests/test_lerobot_hostile.py [FLEET BINARY] [WATCH BINARY] [case …]
    (tests/test_lerobotfleet.mojo and tests/test_episodewatch.mojo built; every case runs, those that fail are listed)"""
import ctypes
import http.server
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import traceback
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

ROOT = Path(__file__).resolve().parent.parent
FLEET, WATCH = ROOT / "build/l1/test_lerobotfleet", ROOT / "build/l1/test_episodewatch"
GRIP, CAM = "observation.gripper_position", "observation.images.top"
VIDEO = "videos/{video_key}/chunk-{chunk_index:03d}/file-{file_index:03d}.mp4"


def v3(folder, info=(), **columns):
    """Four episodes; `columns` replace meta/episodes' own (None: gone)."""
    (folder / "meta/episodes/chunk-000").mkdir(parents=True)
    said = {"codebase_version": "v3.0", "robot_type": "arm", "fps": 10, "data_path": "data/chunk-{chunk_index:03d}/file-{file_index:03d}.parquet", "video_path": VIDEO,
            "features": {GRIP: {"dtype": "float32", "shape": [1]}, "next.success": {"dtype": "bool", "shape": [1]}, CAM: {"dtype": "video", "shape": [2, 2, 3]}}, **dict(info)}
    (folder / "meta/info.json").write_text(json.dumps(said))
    t = {"episode_index": [0, 1, 2, 3], "length": [10, 11, 12, 13], "tasks": [["Put it away"], ["Open it"], ["Take it"], ["Pick it up"]], "data/chunk_index": [0] * 4, "data/file_index": [0, 0, 1, 1],
         f"videos/{CAM}/chunk_index": [0] * 4, f"videos/{CAM}/file_index": [0, 0, 1, 1], f"videos/{CAM}/from_timestamp": [0.0, 1.0, 0.0, 1.2], f"videos/{CAM}/to_timestamp": [1.0, 2.1, 1.2, 2.5],
         f"stats/{GRIP}/min": [[0.0]] * 4, f"stats/{GRIP}/max": [[0.01], [0.9], [0.8], [0.02]], "stats/next.success/mean": [[0.1]] * 4, **columns}
    pq.write_table(pa.table({k: v for k, v in t.items() if v is not None}), folder / "meta/episodes/chunk-000/file-000.parquet")
    return folder


def v21(folder, stats):
    (folder / "meta").mkdir(parents=True)
    (folder / "meta/info.json").write_text(json.dumps({"codebase_version": "v2.1", "fps": 10, "chunks_size": 1000, "data_path": "data/{episode_index:06d}.parquet", "video_path": "v/{video_key}/{episode_index:06d}.mp4",
                                                       "features": {GRIP: {"dtype": "float32", "shape": [1]}, "next.success": {"dtype": "bool", "shape": [1]}}}))
    (folder / "meta/episodes.jsonl").write_text("".join(json.dumps({"episode_index": i, "tasks": ["Put it"], "length": 9}) + "\n" for i in range(len(stats))))
    (folder / "meta/episodes_stats.jsonl").write_text("".join(json.dumps({"episode_index": i, "stats": s}) + "\n" for i, s in enumerate(stats)))
    return folder


def read(data, ok=True):
    """(the episodes as columns, what the reader said): at most 10 s, 2 GB."""
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as out:
        p = subprocess.run(["prlimit", "--as=8000000000", FLEET, "read", data, out], capture_output=True, text=True, timeout=10)
        assert (p.returncode == 0) == ok, p.stdout[-1500:] + p.stderr[-1500:]
        return (pq.read_table(out + "/episodes.parquet").to_pydict() if ok else None), p.stdout + p.stderr


def case_wide_template(tmp):
    t, said = read(v3(tmp / "a", {"video_path": VIDEO.replace("chunk_index:03d", "chunk_index:99999999d")}))
    assert "top" not in t and len(t["episode"]) == 4 and CAM in said, said
    _, said = read(v3(tmp / "b", {"data_path": "data/{chunk_index:9999999999999999999999d}/{file_index:03d}.parquet"}), ok=False)
    assert "digits wide" in said, said
    _, said = read(v3(tmp / "c", {"data_path": "data/" + "x" * 5000 + "{file_index:03d}.parquet"}), ok=False)
    assert "too long" in said, said


def case_template_leaves(tmp):
    for i, path in enumerate(["../../{file_index:03d}.mp4", "/etc/{file_index:03d}.mp4", "videos/../../{video_key}.mp4"]):
        t, said = read(v3(tmp / f"v{i}", {"video_path": path}))
        assert "top" not in t and "isn't a path inside the dataset" in said, (path, said)
        read(v3(tmp / f"d{i}", {"data_path": path.replace("mp4", "parquet")}), ok=False)


def case_numbers(tmp):
    t, said = read(v3(tmp / "a", **{"data/chunk_index": [0, 1, 0, 0], "data/file_index": [-1, -1, 1, 1 << 32], f"videos/{CAM}/chunk_index": [-3, 0, 0, 1 << 31], f"videos/{CAM}/file_index": [0, 0, 1, 0]}))
    assert [x is None for x in t["data_file"]] == [True, True, False, True] and t["data_file"][2].endswith("/data/chunk-000/file-001.parquet"), t["data_file"]
    assert [x is None for x in t["top"]] == [True, False, False, True], t["top"]
    assert "data_file" in said.split("SKIPPED")[1] and "3 episodes" in said, said  # (never silent)


def case_not_finite(tmp):
    inf = float("inf")
    t, said = read(v3(tmp / "a", **{f"stats/{GRIP}/min": [[0.0], [-inf], [0.0], [0.0]], f"stats/{GRIP}/max": [[0.01], [0.9], [inf], [0.8]],
                                    f"videos/{CAM}/to_timestamp": [1.0, inf, 9.3e12, 2.5], f"videos/{CAM}/from_timestamp": [0.0, 1.0, 0.0, float("nan")]}))
    assert t["gripper_range"][1:3] == [None, None] and t["gripper_min"][1] is None and t["gripper_max"][2] is None, t
    assert "ANSWER never_closed 1 rows" in said, said
    assert t["top"][0].endswith("#t=0,1") and t["top"][1:] == [None] * 3, t["top"]
    read(v3(tmp / "b", {"fps": 1e308}), ok=False)


def case_one_episode_without_tasks(tmp):
    t, _ = read(v3(tmp / "a", tasks=[["Put it away"], [], ["Take it"], None]))
    assert t["task"] == ["Put it away", None, "Take it", None], t["task"]
    t, _ = read(v3(tmp / "b", tasks=[["Put it away"], [], ["Take it"], ["Pick it up"]], task=["x", "Open it (flat)", "x", "x"]))
    assert t["task"] == ["Put it away", "Open it (flat)", "Take it", "Pick it up"], t["task"]
    d = v3(tmp / "c", tasks=pa.array([[], ["Open it"], [], []], pa.list_(pa.string())), **{"stats/task_index/min": [[1], [0], [0], [7]]})
    pq.write_table(pa.table({"task_index": [0, 1], "task": ["first", "second"]}), d / "meta/tasks.parquet")
    t, _ = read(d)
    assert t["task"] == ["second", "Open it", "first", None], t["task"]
    many = [["Put it away"]] * 40_000 + [[]] + [[f"Take {i}"] for i in range(40_000)]  # (several pages, and row groups)
    d = v3(tmp / "d")
    n = len(many)
    pq.write_table(pa.table({"episode_index": range(n), "length": [9] * n, "tasks": many}), d / "meta/episodes/chunk-000/file-000.parquet", row_group_size=30_000, data_page_size=4096, compression="zstd")
    t, _ = read(d)
    assert t["task"] == [x[0] if x else None for x in many]
    t, said = read(v3(tmp / "e", tasks=[["a", "b"], ["c"], ["d"], ["e"]]))
    assert t["task"] == [None] * 4 and "lists of tasks can't be read" in said, said
    t, said = read(v3(tmp / "f", **{f"stats/{GRIP}/min": [[0.0], [], [0.0], [0.0]]}))  # (its statistics go, the episodes stay)
    assert len(t["episode"]) == 4 and "statistics" in said, said


def case_links(tmp):
    d = v3(tmp / "a")
    other = v3(tmp / "secret")
    (d / "meta/episodes/chunk-000/file-001.parquet").symlink_to(other / "meta/episodes/chunk-000/file-000.parquet")
    t, _ = read(d)
    assert len(t["episode"]) == 4, "a linked file from outside was read"
    d = v3(tmp / "b")
    (d / "meta/info.json").unlink()
    (d / "meta/info.json").symlink_to(other / "meta/info.json")
    read(d, ok=False)
    # the Hugging Face cache's own layout: every file a link into the same dataset's blobs
    repo = tmp / "hub/datasets--me--mine"
    d = v3(repo / "snapshots/0123abcd")
    (repo / "blobs").mkdir()
    for i, f in enumerate([d / "meta/info.json", d / "meta/episodes/chunk-000/file-000.parquet"]):
        f.rename(repo / f"blobs/{i}")
        f.symlink_to(os.path.relpath(repo / f"blobs/{i}", f.parent))
    t, _ = read(d)
    assert len(t["episode"]) == 4
    (d / "meta/episodes/chunk-000/file-001.parquet").symlink_to(other / "meta/episodes/chunk-000/file-000.parquet")
    t, _ = read(d)
    assert len(t["episode"]) == 4, "a snapshot's link out of its own blobs was read"
    # a newer cache: each file once for all datasets in hub/blobs/<two digits>/<hash>, the dataset's own blobs links to it
    # (every dataset such a cache holds was refused: "has no meta/episodes/*.parquet", 2026-12-31)
    hub = tmp / "shared/hub"
    repo = hub / "datasets--me--mine"
    d = v3(repo / "snapshots/0123abcd")
    (repo / "blobs").mkdir()

    def share(f, digest, own):
        (hub / "blobs" / digest[:2]).mkdir(parents=True, exist_ok=True)
        f.rename(hub / "blobs" / digest[:2] / digest)
        (repo / "blobs" / own).symlink_to(f"../../blobs/{digest[:2]}/{digest}")
        f.symlink_to(os.path.relpath(repo / "blobs" / own, f.parent))

    share(d / "meta/info.json", "0a" * 32, "info")
    share(d / "meta/episodes/chunk-000/file-000.parquet", "1b" * 32, "episodes")
    t, _ = read(d)
    assert len(t["episode"]) == 4, "a dataset in the shared store wasn't read"
    # out of the store's own layout, or into another dataset's folder: still nobody's
    away = v3(hub / "datasets--you--yours/snapshots/9") / "meta/episodes/chunk-000/file-000.parquet"
    beside = [hub / "blobs/loose.parquet", hub / "blobs/ff" / ("1b" * 32), hub / "blobs/zz" / ("zz" * 32)]
    for f in beside:  # (not in a folder, in another hash's folder, not a hash)
        f.parent.mkdir(exist_ok=True)
        shutil.copy(away, f)
    for k, target in enumerate([away] + beside):
        (d / f"meta/episodes/chunk-000/file-00{k + 1}.parquet").symlink_to(target)
    t, _ = read(d)
    assert len(t["episode"]) == 4, "a link beside the shared store's files was read"


def case_pipes(tmp):
    d = v3(tmp / "a")
    (d / "meta/info.json").unlink()
    os.mkfifo(d / "meta/info.json")
    read(d, ok=False)
    good = {GRIP: {"min": [0.0], "max": [0.5]}, "next.success": {"mean": [1.0]}}
    d = v21(tmp / "b", [good])
    (d / "meta/episodes_stats.jsonl").unlink()
    os.mkfifo(d / "meta/episodes_stats.jsonl")
    t, _ = read(d)
    assert t["episode"] == [0]
    (d / "meta/episodes.jsonl").unlink()
    os.mkfifo(d / "meta/episodes.jsonl")
    read(d, ok=False)
    d = v3(tmp / "c", tasks=None, **{"stats/task_index/min": [[0]] * 4})
    os.mkfifo(d / "meta/tasks.parquet")
    t, _ = read(d)
    assert t["task"] == [None] * 4
    d = v3(tmp / "d")
    (d / "meta/info.json").write_text(json.dumps({**json.loads((d / "meta/info.json").read_text()), "pad": "x" * (17 << 20)}))
    read(d, ok=False)


def case_v21_numbers(tmp):
    t, said = read(v21(tmp / "a", [{GRIP: {"min": 0.0, "max": 0.5}, "next.success": {"mean": 0.5}}, {GRIP: {"min": [None], "max": [None]}, "next.success": {"mean": [None]}},
                                   {GRIP: {"min": [[0.25]], "max": [[1.0]]}, "next.success": {"mean": [False]}}, {GRIP: {"min": [], "max": "x"}, "next.success": {}}]))
    assert t["gripper_range"] == [0.5, None, 0.75, None] and t["success"] == [True, None, False, None], t


def case_tiny_range(tmp):
    """A gripper that moved less than any number can be rounded by: no "hardly moved" rule, and no loop without an end (round 2)."""
    for i, most in enumerate([1e-307, 5e-324, 1e-14]):
        t, _ = read(v21(tmp / f"a{i}", [{GRIP: {"min": [0.0], "max": [most]}, "next.success": {"mean": [1.0]}}] * 2))
        assert t["gripper_range"] == [most] * 2, t
        t, said = read(v3(tmp / f"b{i}", **{f"stats/{GRIP}/min": pa.array([0.0] * 4), f"stats/{GRIP}/max": pa.array([most] * 4), "stats/next.success/mean": pa.array([1.0] * 4)}))
        assert len(t["episode"]) == 4 and "ANSWER never_closed 0 rows" in said, said


def case_frame_rate(tmp):
    for i, fps in enumerate([1e-300, 0.01, 0, -30, 20_000, 1e308]):
        _, said = read(v3(tmp / f"a{i}", {"fps": fps}), ok=False)
        assert "frame rate" in said, said
    for i, fps in enumerate([0.5, 29.97, 1000]):
        t, _ = read(v3(tmp / f"b{i}", {"fps": fps}))
        assert abs(t["seconds"][0] - 10 / fps) < 1e-9, t["seconds"]


def case_task_that_is_null(tmp):
    """A list whose one task is NULL costs its own row, not the file's."""
    t, _ = read(v3(tmp / "a", tasks=pa.array([["Put"], [None], [], ["Pick"]], pa.list_(pa.string()))))
    assert t["task"] == ["Put", None, None, "Pick"], t["task"]
    t, _ = read(v3(tmp / "b", tasks=pa.array([[None], None, ["Open"], [None]], pa.list_(pa.string())), task=["x", "y", "z", None]))
    assert t["task"] == ["x", "y", "Open", None], t["task"]


def case_left_out(tmp):
    """A file whose name isn't UTF-8 and a folder that can't be opened in meta/episodes: the rest opens, and both are in skipped.csv's list."""
    f = v3(tmp / "a")
    (Path(os.fsdecode(os.fsencode(f) + b"/meta/episodes/\x83f.parquet"))).write_bytes(b"x")
    shut = f / "meta/episodes/chunk-001"
    shut.mkdir()
    shut.chmod(0)
    try:
        t, said = read(f)
    finally:
        shut.chmod(0o700)
    assert len(t["episode"]) == 4, t
    assert "its name isn't UTF-8 text: rename it" in said and "meta/episodes/chunk-001 [meta/episodes] couldn't be opened" in said, said


def opened(folder):
    """Whether anyone listed `folder` since this was called (inotify): a function to ask."""
    c = ctypes.CDLL(None, use_errno=True)
    fd = c.inotify_init1(os.O_NONBLOCK)
    assert fd >= 0 and c.inotify_add_watch(fd, os.fsencode(folder), 0x20) >= 0  # IN_OPEN

    def ask():
        try:
            return bool(os.read(fd, 4096))
        except BlockingIOError:
            return False
        finally:
            os.close(fd)

    return ask


def case_linked_folder(tmp):
    """meta/episodes (or a chunk's folder in it) that is a link out of the dataset isn't walked."""
    other = v3(tmp / "other")
    for name in ["meta/episodes", "meta/episodes/chunk-000"]:
        d = v3(tmp / name.replace("/", "-"))
        (d / name).rename(d / "gone")
        (d / name).symlink_to(other / name)
        listed = opened(other / name)
        read(d, ok=False)
        assert not listed(), name + ": the folder outside was listed"
    d = v3(tmp / "within")  # (a link that stays inside is the dataset's own business)
    (d / "meta/episodes").rename(d / "kept")
    (d / "meta/episodes").symlink_to(d / "kept")
    assert len(read(d)[0]["episode"]) == 4


# ------------------------------------------------------------------------------------------------------------------- videos


def watch(tmp, part):
    p = subprocess.run([WATCH, "watch", part, "", "0"], capture_output=True, text=True, env={**os.environ, "XDG_CACHE_HOME": str(tmp / "cache"), "MOJOUI_HF_BASE": part[: part.find("/", 8)] if part.startswith("http:") else ""}, timeout=60)  # (plain http: a test's own server only)
    line = next((x for x in p.stdout.splitlines() if x.startswith("CLIP ")), p.stdout + p.stderr)
    return line, list((tmp / "cache/omxplorer/clips").glob("*"))


def opens(path):
    """What a player makes of a file: "OPENED width height frames", its first picture decoded."""
    p = subprocess.run([WATCH, "open", path], capture_output=True, text=True, timeout=30)
    return next((x for x in p.stdout.splitlines() if "OPENED" in x), p.stdout + p.stderr)


def film(path, *how):
    subprocess.run(["ffmpeg", "-nostdin", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=2:r=10", "-pix_fmt", "yuv420p", *how, path], check=True, stderr=subprocess.DEVNULL)


def case_playlists(tmp):
    film(tmp / "secret.ts", "-f", "mpegts")
    (tmp / "list.mp4").write_text("ffconcat version 1.0\nfile secret.ts\n")
    line, clips = watch(tmp, f"{tmp}/list.mp4#t=0,1")
    assert not clips and "/clips/" not in line, "the file it lists was cut: " + line
    asked = []

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            asked.append(self.path)
            body = (tmp / "secret.ts").read_bytes() if self.path.endswith(".ts") else f"#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:2,\nhttp://127.0.0.1:{self.server.server_port}/inside.ts\n#EXT-X-ENDLIST\n".encode()
            self.send_response(200)
            self.send_header("Content-Type", "video/mp2t" if self.path.endswith(".ts") else "application/vnd.apple.mpegurl")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=web.serve_forever, daemon=True).start()
    line, clips = watch(tmp, f"http://127.0.0.1:{web.server_port}/evil.mp4#t=0,1")
    web.shutdown()
    assert "/inside.ts" not in asked and not clips, (asked, line)
    assert "/evil.mp4" in asked, line


def case_whole_file_playlists(tmp):
    """A whole file (LeRobot v2's, or one a visitor uploads) is a video or a picture of its own, never a list of others, whatever its name."""
    film(tmp / "secret.mp4", "-c:v", "libx264")
    film(tmp / "secret.ts", "-f", "mpegts")
    lists = {"concat": "ffconcat version 1.0\nfile secret.mp4\n", "hls": "#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:2,\nsecret.ts\n#EXT-X-ENDLIST\n"}
    for name, text in lists.items():
        for ext in ["mp4", "webm", "avi", "png", "jpg"]:
            (tmp / f"{name}.{ext}").write_text(text)
            said = opens(tmp / f"{name}.{ext}")
            assert said.startswith("NOT OPENED"), (name, ext, said)
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", tmp / "secret.mp4", "-frames:v", "3", tmp / "shot%03d.jpg"], check=True)
    (tmp / "shot%03d.jpg").write_bytes(b"not a picture")  # (a name that is a pattern: the files it would match aren't read for it)
    assert opens(tmp / "shot%03d.jpg").startswith("NOT OPENED")
    for ext in ["jpg", "jpeg", "ppm", "pgm", "pbm", "tga", "dpx", "jp2", "jxl", "qoi", "sgi", "pcx", "exr", "png", "bmp", "webp", "gif", "tif", "mp4"]:  # (whatever kind ffmpeg knows: siblings by a pattern aren't read)
        made = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", tmp / "secret.mp4", "-frames:v", "3", "-f", "image2", tmp / f"row%03d.{ext}"], capture_output=True).returncode == 0
        (tmp / f"row%03d.{ext}").write_bytes(b"not a picture, just a name")
        assert opens(tmp / f"row%03d.{ext}").startswith("NOT OPENED"), (ext, made)
        for name, reads in python_readers().items():
            assert not reads(tmp / f"row%03d.{ext}"), (name, ext, made)


def python_readers():
    """pack_pdf.py's and plugin_py.py's own ways to a video's first picture: whether they get one."""
    out = {}
    for name in ["pack_pdf", "plugin_py"]:
        words = {}
        source = (ROOT / f"mojoui/{name}.py").read_text()
        found = re.search(r"^FILE_FORMATS = .*?^    return .*?\n", source, re.S | re.M)
        exec(found.group(0), words)
        reads_as = words["reads_as"]
        out[name] = lambda path, reads_as=reads_as: len(subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *reads_as(str(path)), "-i", path, "-frames:v", "1", "-f", "rawvideo", "-"], capture_output=True).stdout) > 0
    return out


def case_python_reads_the_same(tmp):
    """The Python beside the app (a pack's PDF, a plugin's model, an upload's check) takes a video as the app does."""
    said = (ROOT / "mojoui/mediaspan.mojo").read_text()
    part, more = (re.search(name + r" = (?:PART_FORMATS \+ )?(.*?)\n(?:#|\n)", said, re.S).group(1) for name in ["comptime PART_FORMATS", "comptime FILE_FORMATS"])
    part, more = ("".join(re.findall(r'"([^"]*)"', x)) for x in (part, more))
    for name in ["pack_pdf.py", "plugin_py.py"]:
        found = {}
        exec(re.search(r"^FILE_FORMATS = .*?^    return .*?\n", (ROOT / "mojoui" / name).read_text(), re.S | re.M).group(0), found)
        assert found["FILE_FORMATS"] == part + more and "image2" not in part + more, name
        assert found["reads_as"]("a.mp4") == ["-protocol_whitelist", "file", "-format_whitelist", part + more], name
    assert f'VIDEO_FORMATS = "{part}"' in (ROOT / "mojoui/hosts/web.py").read_text()
    text = "".join((ROOT / f).read_text() for f in ["mojoui/pack_pdf.py", "mojoui/plugin_py.py", "mojoui/hosts/web.py"])
    for call in re.findall(r'\["ff(?:mpeg|probe)", .*?"-i"', text, re.S):
        assert "reads_as(" in call or "VIDEO_FORMATS" in call or "rawvideo" in call, call


def case_every_kind_opens(tmp):
    """What the app takes as a video or a picture still opens, a name with a % in it too."""
    for name, how in {"a.mp4": ["-c:v", "libx264"], "a.mov": ["-c:v", "libx264"], "a.m4v": ["-c:v", "libx264"], "a.mkv": ["-c:v", "libx264"], "a.webm": ["-c:v", "libvpx"], "a.avi": ["-c:v", "mpeg4"]}.items():
        film(tmp / name, *how)
        assert opens(tmp / name) == "OPENED 64 64 20", (name, opens(tmp / name))
    for name in ["a.png", "a.jpg", "a.jpeg", "a.bmp", "a.webp", "a.gif", "50%.jpg", "%03d.png", "a%d.jpg", "b*.webp"]:
        plain = tmp / ("plain" + Path(name).suffix)
        film(plain, "-frames:v", "1", "-pix_fmt", {".jpg": "yuvj420p", ".jpeg": "yuvj420p", ".gif": "rgb8", ".bmp": "bgr24", ".png": "rgb24"}.get(plain.suffix, "yuv420p"))
        plain.rename(tmp / name)
        assert opens(tmp / name).startswith("OPENED 64 64"), (name, opens(tmp / name))
        for reader, reads in python_readers().items():
            assert reads(tmp / name), (reader, name)
    for real, called in [("a.png", "c.jpg"), ("a.webp", "d.jpg"), ("a.jpg", "e.png"), ("50%.jpg", "f")]:  # (what is in it counts, not what it's called)
        shutil.copy(tmp / real, tmp / called)
        assert opens(tmp / called).startswith("OPENED 64 64"), (called, opens(tmp / called))


def case_address_with_a_line_break(tmp):
    asked = []

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            asked.append(dict(self.headers))
            self.send_error(404)

        def log_message(self, *_):
            pass

    web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
    threading.Thread(target=web.serve_forever, daemon=True).start()
    for bad in ["a HTTP/1.1\r\nX-Mine: 1\r\nY: b.mp4", "a b.mp4", "a\tb.mp4", "a\x7fb.mp4"]:
        line, _ = watch(tmp, f"http://127.0.0.1:{web.server_port}/{bad}#t=0,1")
        assert not asked, (bad, asked)
    web.shutdown()


def case_stalled_server(tmp):
    """A row passed by while its server says nothing: the look-up stops at once too."""
    with socket.create_server(("127.0.0.1", 0)) as s:
        base = f"http://127.0.0.1:{s.getsockname()[1]}"
        p = subprocess.run([WATCH, "cancel", base + "/a.mp4#t=0,1"], capture_output=True, text=True, timeout=30, env={**os.environ, "XDG_CACHE_HOME": str(tmp / "cache"), "MOJOUI_HF_BASE": base})
        assert "CANCELLED" in p.stdout, p.stdout + p.stderr
        assert not list((tmp / "cache/omxplorer/clips").glob("*"))


def case_good_containers(tmp):
    """What LeRobot writes still cuts: H.264 and AV1 in .mp4, in a folder with a space too."""
    (tmp / "my data").mkdir()
    film(tmp / "my data/h.mp4", "-c:v", "libx264")
    film(tmp / "my data/a.mp4", "-c:v", "libsvtav1", "-svtav1-params", "lp=2")
    for name in ["h.mp4", "a.mp4"]:
        line, clips = watch(tmp, f"{tmp}/my data/{name}#t=0.5,1.5")
        assert "/clips/" in line, line
    assert len([c for c in clips if c.suffix == ".mp4"]) == len(clips) == 2, clips


def case_capped(tmp):
    film(tmp / "noise.mp4", "-vf", "scale=640:480,noise=alls=80:allf=t", "-c:v", "libx264", "-preset", "ultrafast")
    p = subprocess.run([WATCH, "capped", f"{tmp}/noise.mp4#t=0,2"], capture_output=True, text=True, env={**os.environ, "XDG_CACHE_HOME": str(tmp / "cache")}, timeout=60)
    assert "capped: ok" in p.stdout, p.stdout + p.stderr


def case_command(tmp):
    (tmp / "few.csv").write_text("episode,seconds\n1,2.5\n2,3.5\n")
    (tmp / "many.csv").write_text("episode,seconds\n" + "".join(f"{i},2.5\n" for i in range(30_000)))

    def listing(csv, root):
        out = tmp / f"o{len(list(tmp.iterdir()))}"
        out.mkdir()
        p = subprocess.run([WATCH, "list", tmp / csv, out, root], capture_output=True, text=True, timeout=60)
        assert p.returncode == 0, p.stdout + p.stderr
        return p.stdout, [json.loads(f.read_text()) for f in out.glob("*.json")]

    said, _ = listing("few.csv", "/data/droid/")
    assert "--root '/data/droid' " in said and "--new_root '/data/droid_kept' " in said, said
    _, wrote = listing("many.csv", "/data/droid/")
    assert wrote[0]["root"] == "/data/droid" and wrote[0]["new_root"] == "/data/droid_kept", wrote[0]["new_root"]
    for root in ["", "/", "data/droid", "/data/a\nb", "/data/a\x1b[2J"]:
        said, wrote = listing("many.csv", root)
        assert not wrote and said.rstrip().endswith("LINE"), (root, said[-300:])


def main():
    global FLEET, WATCH
    cases = {k.removeprefix("case_"): f for k, f in globals().items() if k.startswith("case_")}
    args = [a for a in sys.argv[1:] if a not in cases]
    FLEET, WATCH = [Path(a).resolve() for a in args] + [FLEET, WATCH][len(args) :]
    wrong = []
    for name in [a for a in sys.argv[1:] if a in cases] or cases:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
            try:
                cases[name](Path(tmp))
                print(f"{name}: ok", flush=True)
            except Exception as e:
                wrong.append(name)
                print(f"{name}: WRONG {type(e).__name__}: {str(e)[-400:]}", flush=True)
                if len(sys.argv) > 1 and sys.argv[-1] == name:
                    traceback.print_exc()
    if wrong:
        sys.exit("lerobot hostile: failed: " + ", ".join(wrong))
    print("lerobot hostile: ok")


if __name__ == "__main__":
    main()
