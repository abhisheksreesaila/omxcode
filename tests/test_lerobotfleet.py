"""mojoui.lerobotfleet against pyarrow: the same meta/episodes files read by both, every value of every row compared, and the
story's questions answered by both (robotics round 2, L1).

    pixi run python -I tests/test_lerobotfleet.py DATASET [binary] [--cold]     (the binary: tests/test_lerobotfleet.mojo built)

--cold: the dataset's files leave the page cache first, so the time is the disk's too. Nothing may change in DATASET."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq

ROOT = Path(__file__).resolve().parent.parent
GRIP = re.compile(r"(^|[\s,.|])(put|place|take|remove|pick|grab|lift|insert|hang|stack)($|[\s,.|])", re.I)


def listing(folder):
    return sorted((str(p.relative_to(folder)), p.stat().st_size, p.stat().st_mtime_ns) for p in folder.rglob("*"))


def only(column):
    """A list column of one value a row, as its values."""
    c = column.combine_chunks()
    assert pc.all(pc.equal(pc.list_value_length(c), 1)).as_py()
    return c.flatten()


def main():
    args = [a for a in sys.argv[1:] if a != "--cold"]
    data = Path(args[0]).expanduser().resolve()
    binary = Path(args[1] if len(args) > 1 else ROOT / "build/l1/test_lerobotfleet").resolve()
    files = sorted((data / "meta/episodes").rglob("*.parquet"))
    before = listing(data)
    if "--cold" in sys.argv:
        for f in [*files, data / "meta/info.json", data / "meta/tasks.parquet"]:
            fd = os.open(f, os.O_RDONLY)
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
            os.close(fd)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        said = subprocess.run([binary, "read", data, tmp], capture_output=True, text=True, timeout=120)
        assert said.returncode == 0, said.stdout + said.stderr
        ours = pq.read_table(Path(tmp) / "episodes.parquet")
        assert sorted(os.listdir(tmp)) == ["episodes.parquet", "skipped.csv", "story.json"]
    assert listing(data) == before, "something was written into the dataset"
    print("cold" if "--cold" in sys.argv else "warm", *[x for x in said.stdout.splitlines() if x.startswith("MS")])

    schema = pq.read_schema(files[0])
    names = schema.names
    has = {k: f"stats/{f}/{k}" for f in ["observation.state.gripper_position"] for k in ("min", "max")}
    won = "stats/is_episode_successful/mean"
    cams = sorted({n.split("/")[1] for n in names if n.startswith("videos/")})
    want = [n for n in names if n in ("episode_index", "length", "tasks", "task", "uuid", "data/chunk_index", "data/file_index", won, *has.values()) or n.startswith("videos/")]
    t0 = time.time()
    t = pa.concat_tables([pq.read_table(f, columns=want) for f in files])
    read_s = time.time() - t0
    assert ours.num_rows == t.num_rows
    assert ours["episode"].equals(t["episode_index"]) and ours["length"].equals(t["length"])
    lengths = pc.list_value_length(t["tasks"])
    tasks = only(t["tasks"]) if pc.min(lengths).as_py() == pc.max(lengths).as_py() == 1 else t["task"].combine_chunks()
    assert ours["task"].combine_chunks().cast(pa.string()).equals(tasks.cast(pa.string()))
    fps = 15
    assert max(abs(a - b / fps) for a, b in zip(ours["seconds"].to_pylist(), t["length"].to_pylist())) < 1e-9
    checked = ["episode", "length", "task", "seconds"]
    if won in names:
        assert ours["success"].to_pylist() == [v > 0 for v in only(t[won]).to_pylist()]
        lo, hi = only(t[has["min"]]).to_pylist(), only(t[has["max"]]).to_pylist()
        assert ours["gripper_min"].to_pylist() == lo and ours["gripper_max"].to_pylist() == hi
        assert ours["gripper_range"].to_pylist() == [b - a for a, b in zip(lo, hi)]
        checked += ["success", "gripper_min", "gripper_max", "gripper_range"]
    else:
        assert "success" not in ours.column_names and "gripper_range" not in ours.column_names
    if "uuid" in names:
        assert ours["uuid"].combine_chunks().cast(pa.string()).equals(t["uuid"].combine_chunks().cast(pa.string()))
        checked.append("uuid")
    sep = "-" if "/file-{" in json.loads((data / "meta/info.json").read_text())["data_path"] else "_"
    for cam in cams:
        short = cam.split(".")[-1]
        rows = zip(*[t[f"videos/{cam}/{k}"].to_pylist() for k in ("chunk_index", "file_index", "from_timestamp", "to_timestamp")])
        for got, (chunk, file, a, b) in zip(ours[short].to_pylist(), rows, strict=True):
            path, span = got.split("#t=")
            assert path == f"{data}/videos/{cam}/chunk-{chunk:03d}/file{sep}{file:03d}.mp4", got
            x, y = map(float, span.split(","))
            assert abs(x - a) < 1e-6 and abs(y - b) < 1e-6, (got, a, b)
        checked.append(short)
    files_of = zip(t["data/chunk_index"].to_pylist(), t["data/file_index"].to_pylist())
    assert ours["data_file"].to_pylist() == [f"{data}/data/chunk-{c:03d}/file{sep}{f:03d}.parquet" for c, f in files_of]
    print(f"rows: ok ({t.num_rows:,} episodes, equal in {', '.join(checked)}, data_file; pyarrow read them in {read_s:.2f} s)")

    answers = {w[1]: [int(x) for x in w[6:]] for w in (x.split() for x in said.stdout.splitlines()) if w and w[0] == "ANSWER"}
    if won in names:
        tiny = 0.1 * (max(hi) - min(lo))
        rows = list(zip(t["episode_index"].to_pylist(), ours["success"].to_pylist(), tasks.to_pylist(), ours["gripper_range"].to_pylist()))
        never = [(r, e) for e, s, w, r in rows if s and GRIP.search(w or "") and r < tiny]
        assert answers["never_closed"] == [e for _, e in sorted(never)]
        assert answers["gripper_still"] == [e for e, s, _, r in rows if s and r == 0]
        assert answers["no_instruction"] == [e for e, s, w, _ in rows if s and not w]
        print(f"questions: ok (never_closed {len(never)}, under half of that range {sum(r < tiny / 2 for r, _ in never)}; "
              f"gripper_still {len(answers['gripper_still'])}; no_instruction {len(answers['no_instruction'])}; of {sum(ours['success'].to_pylist()):,} successes)")
    else:
        assert "never_closed" not in answers and "success_by_task" not in answers
        assert answers["no_instruction"] == [e for e, w in zip(t["episode_index"].to_pylist(), tasks.to_pylist()) if not w]
        print(f"questions: ok (no success, no gripper min and max: neither is asked; no_instruction {len(answers['no_instruction'])})")


if __name__ == "__main__":
    main()
