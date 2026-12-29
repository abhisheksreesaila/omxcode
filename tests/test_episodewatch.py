"""A picked episode's clip, gripper and keep / drop list, checked from outside (robotics round 2, L1).

    pixi run python -I tests/test_episodewatch.py DATASET [binary] [--lerobot BIN]

DATASET: a LeRobot v3 dataset with videos (droid720). The clip: as many pictures as the episode has frames, a key frame every 15, the
same first picture as the packed file's, nothing written into the dataset. The same cut over http: only a part of the file crosses.
The gripper: equal to pyarrow's reading. The list: the files and the command; with --lerobot (a folder holding lerobot-edit-dataset
and python), the command is run on a small dataset made here."""
import csv
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import pyarrow.compute as pc
import pyarrow.parquet as pq

ROOT = Path(__file__).resolve().parent.parent
sent = []


class Ranges(http.server.BaseHTTPRequestHandler):
    """A file server that answers byte ranges, as the Hub does, and counts what it sends."""

    def do_GET(self):
        f = Path(self.server.folder) / self.path.lstrip("/")
        size = f.stat().st_size
        a, b = 0, size - 1
        if "Range" in self.headers:
            x, y = self.headers["Range"].removeprefix("bytes=").split("-")
            a, b = int(x), int(y) if y else size - 1
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {a}-{b}/{size}")
        self.send_header("Content-Length", str(b - a + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        with open(f, "rb") as h:
            h.seek(a)
            left = b - a + 1
            while left > 0:
                piece = h.read(min(left, 65536))
                try:
                    self.wfile.write(piece)
                except OSError:
                    return
                sent.append(len(piece))
                left -= len(piece)

    def log_message(self, *a):
        pass


def probe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames", "-show_entries", "stream=codec_name,nb_read_frames,pix_fmt",
                          "-show_entries", "frame=key_frame,pts_time", "-of", "json", path], capture_output=True, text=True, check=True).stdout
    j = json.loads(out)
    return j["streams"][0], j["frames"]


def picture(path, at):
    """One small grey picture, for a mean difference."""
    return subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-ss", str(at), "-i", path, "-frames:v", "1", "-vf", "scale=64:36,format=gray", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout


def main():
    args = sys.argv[1:]
    lerobot = None
    if "--lerobot" in args:
        k = args.index("--lerobot")
        lerobot = Path(args[k + 1])
        del args[k : k + 2]
    data = Path(args[0]).expanduser().resolve()
    binary = Path(args[1] if len(args) > 1 else ROOT / "build/l1/test_episodewatch").resolve()
    meta = pq.read_table(sorted((data / "meta/episodes").rglob("*.parquet"))[0]).slice(0, 40)
    info = json.loads((data / "meta/info.json").read_text())
    cam = next(k for k, f in info["features"].items() if f["dtype"] == "video")
    before = sorted((str(p), p.stat().st_size, p.stat().st_mtime_ns) for p in data.rglob("*"))
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        env = {**os.environ, "XDG_CACHE_HOME": tmp + "/cache"}

        def run(*words):
            p = subprocess.run([binary, *map(str, words)], capture_output=True, text=True, env=env, timeout=100)
            assert p.returncode == 0, p.stdout[-2000:] + p.stderr[-2000:]
            return {l.split(" ", 1)[0]: l.split(" ", 1)[1] for l in p.stdout.splitlines() if " " in l and l.split(" ", 1)[0] != "CHANNEL"}, [l.split() for l in p.stdout.splitlines() if l.startswith("CHANNEL")]

        print(subprocess.run([binary, "bound"], capture_output=True, text=True, env=env, check=True).stdout.strip())
        row = meta.slice(17, 1).to_pylist()[0]
        ep, frames = row["episode_index"], row["length"]
        a, b = row[f"videos/{cam}/from_timestamp"], row[f"videos/{cam}/to_timestamp"]
        fill = dict(chunk_index=row[f"videos/{cam}/chunk_index"], file_index=row[f"videos/{cam}/file_index"], video_key=cam)
        rel = info["video_path"].format(**fill)
        packed = data / rel
        shard = data / info["data_path"].format(chunk_index=row["data/chunk_index"], file_index=row["data/file_index"])
        said, channels = run("watch", f"{packed}#t={a},{b}", shard, ep)
        clip = said["CLIP"].split()[0]
        assert clip.startswith(tmp + "/cache/omxplorer/clips/") and said["AGAIN"].split()[0] == clip
        s, fr = probe(clip)
        assert s["codec_name"] == "h264" and s["pix_fmt"] == "yuv420p" and int(s["nb_read_frames"]) == frames, (s, frames)
        assert float(fr[0]["pts_time"]) == 0 and [i for i, f in enumerate(fr) if f["key_frame"]] == list(range(0, frames, 15))
        for i in (0, frames // 2, frames - 1):
            mine, theirs = picture(clip, (i + 0.5) / info["fps"] - 0.5 / info["fps"]), picture(packed, a + i / info["fps"] - 0.001)
            off = sum(abs(x - y) for x, y in zip(mine, theirs, strict=True)) / len(mine)
            assert off < 3, f"picture {i} is another one ({off:.1f})"
        print(f"clip: ok (episode {ep}: {frames} pictures of {packed.stat().st_size / 1e6:.0f} MB, {Path(clip).stat().st_size / 1e6:.1f} MB, cut in {said['CLIP'].split()[1]} ms; again {said['AGAIN'].split()[1]} ms)")

        t = pq.read_table(shard, columns=["episode_index", "timestamp", *[f for f in info["features"] if "gripper_position" in f]])
        t = t.filter(pc.equal(t["episode_index"], ep))
        assert [float(x) for x in said["TIMES"].split()] == [float(x) for x in t["timestamp"].to_pylist()] and len(t) == frames
        for _, name, *v in channels:
            col = next(c for c in t.column_names[2:] if c.startswith("action") == (name == "told")) if len(channels) == 2 else name if name in t.column_names else "observation." + name
            assert [float(x) for x in v] == [float(x) for x in t[col].to_pylist()], name
        assert [c[1] for c in channels] == ["measured", "told"], [c[1] for c in channels]
        print(f"gripper: ok ({len(channels)} channels, {frames} frames equal to pyarrow's, {said['SERIES'].split()[1]} ms)")

        web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Ranges)
        web.folder = data
        threading.Thread(target=web.serve_forever, daemon=True).start()
        env["MOJOUI_HF_BASE"] = f"http://127.0.0.1:{web.server_port}"  # (plain http: a test's own server only)
        far = meta.slice(30, 1).to_pylist()[0]
        said, _ = run("watch", f"http://127.0.0.1:{web.server_port}/{rel}#t={far[f'videos/{cam}/from_timestamp']},{far[f'videos/{cam}/to_timestamp']}", "", 0)
        s, _ = probe(said["CLIP"].split()[0])
        assert int(s["nb_read_frames"]) == far["length"] and sum(sent) < packed.stat().st_size / 4, sum(sent)
        web.shutdown()
        print(f"over http: ok ({sum(sent) / 1e6:.1f} of {packed.stat().st_size / 1e6:.0f} MB sent, {said['CLIP'].split()[1]} ms)")

        last = meta.slice(39, 1).to_pylist()[0]
        said, _ = run("cancel", f"{packed}#t={last[f'videos/{cam}/from_timestamp']},{last[f'videos/{cam}/to_timestamp']}")
        assert not [n for n in os.listdir(tmp + "/cache/omxplorer/clips") if "part" in n or n.endswith(".log")]
        print("cancel: ok", said["CANCELLED"])

        sheet = Path(tmp) / "sheet.csv"
        root = Path(tmp) / "tiny"
        if lerobot:
            make = "import sys, numpy as np\nfrom lerobot.datasets.lerobot_dataset import LeRobotDataset\nd = LeRobotDataset.create(repo_id='local/tiny', fps=10, root=sys.argv[1], use_videos=False, features={'observation.gripper_position': {'dtype': 'float32', 'shape': (1,), 'names': None}})\nfor e in range(6):\n    for i in range(9): d.add_frame({'observation.gripper_position': np.array([i * e / 100], dtype=np.float32), 'task': f'put {e} away'})\n    d.save_episode()\nd.finalize()\n"
            env2 = {**os.environ, "HF_HUB_OFFLINE": "1", "HF_LEROBOT_HOME": tmp + "/home", "HF_HOME": tmp + "/hf", "CUDA_VISIBLE_DEVICES": "", "PYTHONDONTWRITEBYTECODE": "1"}
            subprocess.run([lerobot / "python", "-c", make, root], env=env2, check=True, capture_output=True, cwd=tmp)
        for name, rows, want, by in [
            ("labelled", [("episode", "verdict", "verdict (learned)"), (0, "keep", "keep"), (1, "", "drop"), (2, "drop", "keep"), (3, "", ""), (4, "", "keep"), (4, "drop", "")], {0: "keep", 1: "drop", 2: "drop", 4: "keep"}, {1: "learned", 4: "learned", 0: "you", 2: "you"}),
            ("an answer", [("episode", "seconds"), (5, 1.5), (3, 2.5)], {5: "drop", 3: "drop"}, {5: "shown", 3: "shown"})]:
            with open(sheet, "w", newline="") as f:
                csv.writer(f).writerows(rows)
            folder = Path(tmp) / name
            folder.mkdir()
            said, _ = run("list", sheet, folder, root)
            t = pq.read_table(said["LIST"])
            assert t.column_names == ["episode_index", "label", "labelled_by"] and dict(zip(t["episode_index"].to_pylist(), t["label"].to_pylist())) == want
            assert dict(zip(t["episode_index"].to_pylist(), t["labelled_by"].to_pylist())) == by
            with open(said["CSV"], newline="") as f:
                assert {int(r["episode_index"]): r["label"] for r in csv.DictReader(f)} == want
            gone = sorted(e for e, w in want.items() if w == "drop")
            assert said["LINE"].endswith(f"--operation.type delete_episodes --operation.episode_indices '{gone}'"), said["LINE"]
            if lerobot and name == "labelled":
                r = subprocess.run(said["LINE"], shell=True, env={**env2, "PATH": f"{lerobot}:{os.environ['PATH']}"}, capture_output=True, text=True, cwd=tmp)
                assert r.returncode == 0, r.stderr[-1500:]
                kept = pq.read_table(sorted((Path(tmp) / "tiny_kept/meta/episodes").rglob("*.parquet"))[0], columns=["tasks"])
                assert [x[0] for x in kept["tasks"].to_pylist()] == [f"put {e} away" for e in range(6) if e not in gone]
                assert json.loads((root / "meta/info.json").read_text())["total_episodes"] == 6
                print("lerobot-edit-dataset: ok (it dropped", gone, "into tiny_kept; tiny keeps its 6)")
            print(f"list of {name}: ok ({said['SAID']})")
    assert sorted((str(p), p.stat().st_size, p.stat().st_mtime_ns) for p in data.rglob("*")) == before, "something was written into the dataset"


if __name__ == "__main__":
    main()
