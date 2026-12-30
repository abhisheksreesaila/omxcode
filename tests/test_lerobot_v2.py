"""A LeRobot v2.1 dataset as episodes (robotics round 2, L1): one made here with a gripper and a success flag, and any given.

    pixi run python -I tests/test_lerobot_v2.py [DATASET] [--binary BIN]     (tests/test_lerobotfleet.mojo built)"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import pyarrow.parquet as pq

ROOT = Path(__file__).resolve().parent.parent
binary = ROOT / "build/l1/test_lerobotfleet"


def made(folder):
    (folder / "meta").mkdir(parents=True)
    info = {"codebase_version": "v2.1", "robot_type": "arm", "fps": 10, "chunks_size": 1000, "data_path": "data/chunk-{episode_chunk:03d}/episode_{episode_index:06d}.parquet",
            "video_path": "videos/chunk-{episode_chunk:03d}/{video_key}/episode_{episode_index:06d}.mp4",
            "features": {"observation.gripper_position": {"dtype": "float32", "shape": [1]}, "next.success": {"dtype": "bool", "shape": [1]}, "observation.images.top": {"dtype": "video", "shape": [2, 2, 3]}}}
    (folder / "meta/info.json").write_text(json.dumps(info))
    eps = [{"episode_index": i, "tasks": ["Put it away"] if i % 2 else ["Open it", "shut it"], "length": 10 + i} for i in (*range(5), 1003)]
    (folder / "meta/episodes.jsonl").write_text("\n".join(map(json.dumps, eps)) + "\n")
    stats = [{"episode_index": e["episode_index"], "stats": {"observation.gripper_position": {"min": [0.0], "max": [0.25 * (k % 3)], "mean": [0.1]}, "next.success": {"min": [False], "max": [k > 1], "mean": [0.1 if k > 1 else 0.0]}}} for k, e in enumerate(eps)]
    (folder / "meta/episodes_stats.jsonl").write_text("\n".join(map(json.dumps, stats)) + "\n")
    return folder


def read(data):
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        said = subprocess.run([binary, "read", data, tmp], capture_output=True, text=True, timeout=100)
        assert said.returncode == 0, said.stdout[-2000:] + said.stderr[-2000:]
        return pq.read_table(tmp + "/episodes.parquet"), said.stdout


def main():
    global binary
    args = sys.argv[1:]
    if "--binary" in args:
        k = args.index("--binary")
        binary = Path(args[k + 1]).resolve()
        del args[k : k + 2]
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        d = made(Path(tmp) / "v2")
        t, said = read(d)
        assert t["episode"].to_pylist() == [0, 1, 2, 3, 4, 1003] and t["task"].to_pylist()[:2] == ["Open it|shut it", "Put it away"]
        assert t["success"].to_pylist() == [False, False, True, True, True, True] and t["gripper_range"].to_pylist() == [0.0, 0.25, 0.5] * 2
        assert t["top"].to_pylist()[-1] == f"{d}/videos/chunk-001/observation.images.top/episode_001003.mp4" and t["data_file"].to_pylist()[0] == f"{d}/data/chunk-000/episode_000000.parquet"
        assert "ANSWER never_closed 1 rows" in said and said.split("ANSWER never_closed")[1].split("\n")[0].endswith(": 3"), said
    print("v2.1, made here: ok")
    for a in args:
        data = Path(a).expanduser().resolve()
        eps = [json.loads(x) for x in (data / "meta/episodes.jsonl").read_text().splitlines() if x.strip()]
        t, said = read(data)
        assert t["episode"].to_pylist() == [e["episode_index"] for e in eps] and t["length"].to_pylist() == [e["length"] for e in eps]
        assert t["task"].to_pylist() == ["|".join(e["tasks"]) for e in eps]
        cams = [k for k, f in json.loads((data / "meta/info.json").read_text())["features"].items() if f["dtype"] == "video"]
        assert all(Path(t[c.split(".")[-1]][0].as_py()).exists() for c in cams)
        print(f"{data.name}: ok ({len(t):,} episodes; {[x for x in said.splitlines() if x.startswith('MS')][0]})")


if __name__ == "__main__":
    main()
