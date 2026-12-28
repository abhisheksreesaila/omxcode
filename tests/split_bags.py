"""Split bags for R1 (tests/test_bag_splits.mojo, tests/bag_dump.mojo), made from a real one with the official mcap writer.

    .pixi/envs/bagcheck/bin/python -I tests/split_bags.py [BAGS] [OUT]     (build/bags, build/bags-split)

From NavWareSet scene 15 (CC BY 4.0, scripts/fetch_bags.py), every message byte for byte, the same files every run:
  whole/nav15       the unsplit file (a link)
  split/nav15       cut by time into 4 files (zstd, lz4 and stored chunks), then an empty one, as a recorder leaves; each
                    file numbers its channels its own way; metadata.yaml lists them
  bare/nav15        the small topics in 12 files and no metadata.yaml: nav15_2 must read before nav15_10
  renamed/a         listed out of name order in metadata.yaml (z.mcap, then b.mcap), and a stray file it doesn't list
  odd/odd           made up: a topic each in XCDR2, with a wstring, in an unknown encoding, with a message cut short, and
                    one good one on two channels
"""
import os
import shutil
import struct
import sys
from pathlib import Path

from mcap.reader import make_reader
from mcap.writer import CompressionType, Writer

BIG = ("/robot/camera/color/image_raw", "/robot/rslidar_points")
COMP = [CompressionType.ZSTD, CompressionType.LZ4, CompressionType.NONE]


def write(path, rows, comp, backwards=False):
    """rows: (schema, channel, message), in order; channels numbered from the last topic when backwards."""
    path.parent.mkdir(parents=True, exist_ok=True)
    seen = {}
    for s, c, _ in rows:
        seen.setdefault(c.id, (s, c))
    with open(path, "wb") as f:
        w = Writer(f, compression=comp, chunk_size=1024 * 1024)
        w.start(profile="ros2", library="omxcode split_bags")
        ids, schemas = {}, {}
        for cid, (s, c) in sorted(seen.items(), reverse=backwards):
            if s.id not in schemas:
                schemas[s.id] = w.register_schema(s.name, s.encoding, s.data)
            ids[cid] = w.register_channel(c.topic, c.message_encoding, schemas[s.id], dict(c.metadata))
        for _, c, m in rows:
            w.add_message(ids[c.id], m.log_time, m.data, m.publish_time, m.sequence)
        w.finish()


def metadata(folder, names):
    (folder / "metadata.yaml").write_text(
        "rosbag2_bagfile_information:\n  version: 9\n  storage_identifier: mcap\n  relative_file_paths:\n"
        + "".join(f"    - {n}\n" for n in names)
        + "  compression_format: \"\"\n  compression_mode: \"\"\n"
    )


def cut(rows, n):
    """n runs of rows, each an equal share of the time."""
    a, b = min(m.log_time for _, _, m in rows), max(m.log_time for _, _, m in rows) + 1
    out = [[] for _ in range(n)]
    for r in rows:
        out[(r[2].log_time - a) * n // (b - a)].append(r)
    return out


def odd(path):
    text = b"string data"
    good = lambda s: b"\x00\x01\x00\x00" + struct.pack("<I", len(s) + 1) + s + b"\x00"
    with open(path, "wb") as f:
        w = Writer(f, compression=CompressionType.NONE)
        w.start(profile="ros2", library="omxcode split_bags")
        string = w.register_schema("std_msgs/msg/String", "ros2msg", text)
        wide = w.register_schema("x_msgs/msg/Wide", "ros2msg", b"int32 n\nwstring words")
        blob = w.register_schema("x.Blob", "flatbuffer", b"\x01")
        a = w.register_channel("/good", "cdr", string, {})
        b = w.register_channel("/good", "cdr", string, {"publisher": "2"})
        x = w.register_channel("/two", "cdr", string, {})
        ws = w.register_channel("/wide", "cdr", wide, {})
        fb = w.register_channel("/blob", "flatbuffer", blob, {})
        sh = w.register_channel("/short", "cdr", string, {})
        t = 1_700_000_000_123_456_789
        for i in range(4):
            w.add_message(a if i % 2 == 0 else b, t + i, good(b"m%d" % i), t + i, i)
            w.add_message(x, t + i, b"\x00\x07" + good(b"two")[2:], t + i, i)
            w.add_message(ws, t + i, b"\x00\x01\x00\x00" + bytes(8), t + i, i)
            w.add_message(fb, t + i, b"\x01\x02", t + i, i)
            w.add_message(sh, t + i, good(b"ok") if i < 3 else good(b"cut")[:-2], t + i, i)
        w.finish()


def main():
    bags = Path(sys.argv[1] if len(sys.argv) > 1 else "build/bags").resolve()
    out = Path(sys.argv[2] if len(sys.argv) > 2 else "build/bags-split")
    src = bags / "navwareset_15" / "navwareset_15_0.mcap"
    for d in ("whole/nav15", "split/nav15", "bare/nav15", "renamed/a", "odd/odd"):
        shutil.rmtree(out / d, ignore_errors=True)
        (out / d).mkdir(parents=True)
    os.symlink(src, out / "whole/nav15/nav15_0.mcap")
    metadata(out / "whole/nav15", ["nav15_0.mcap"])
    with open(src, "rb") as f:
        rows = list(make_reader(f).iter_messages(log_time_order=False))
    names = []
    for i, part in enumerate(cut(rows, 4) + [[]]):
        names.append(f"nav15_{i}.mcap")
        write(out / "split/nav15" / names[-1], part, COMP[i % 3], i % 2 == 1)
    metadata(out / "split/nav15", names)
    small = [r for r in rows if r[1].topic not in BIG]
    for i, part in enumerate(cut(small, 12)):
        write(out / "bare/nav15" / f"nav15_{i}.mcap", part, COMP[0])
    first, last = cut(small, 2)
    write(out / "renamed/a/z.mcap", first, COMP[0])
    write(out / "renamed/a/b.mcap", last, COMP[0])
    write(out / "renamed/a/stray.mcap", last, COMP[0])
    metadata(out / "renamed/a", ["'a/z.mcap'", "b.mcap"])
    odd(out / "odd/odd/odd_0.mcap")
    print(f"SPLIT_BAGS: {len(rows)} messages in 4 files + 1 empty, {len(small)} in 12, in {out}")


if __name__ == "__main__":
    main()
