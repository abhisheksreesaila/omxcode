"""Split bags for R1 (tests/test_bag_splits.mojo, tests/bag_dump.mojo), made from a real one with the official mcap writer.

    .pixi/envs/bagcheck/bin/python -I tests/split_bags.py [BAGS] [OUT]     (build/bags, build/bags-split)

From NavWareSet scene 15 (CC BY 4.0, scripts/fetch_bags.py), every message byte for byte, the same files every run:
  whole/nav15       the unsplit file
  split/nav15       cut by time into 4 files (zstd, lz4 and stored chunks), then an empty one, as a recorder leaves; each
                    file numbers its channels its own way; metadata.yaml lists them
  bare/nav15        the small topics in 12 files and no metadata.yaml: nav15_2 must read before nav15_10
  renamed/a         listed out of name order in metadata.yaml (z.mcap, then b.mcap), and a stray file it doesn't list
  odd/odd           made up: a topic each in XCDR2, with a wstring, in an unknown encoding, with a message cut short, a camera in protobuf, and
                    one good one on two channels
  db3/nav15         navwareset_15_sqlite (scripts/fetch_bags.py) cut by time into 3 .db3 files, with a metadata.yaml
                    rosbags' own Reader takes
  bad/<case>/b      bags that must fail and say which file: metadata.yaml entries that leave the folder (up, abs, sub), a
                    link out of it (link, bare_link, meta_link), a listed file that isn't there (missing, stale), damaged
                    splits (cut, chunk, db3); bad/loose holds a loose link out of the folder. outside/ is what they point at
"""
import os
import re
import shutil
import sqlite3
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
        cam = w.register_channel("/cam", "protobuf", w.register_schema("sensor_msgs/msg/CompressedImage", "protobuf", b"\x01"), {})
        t = 1_700_000_000_123_456_789
        for i in range(4):
            w.add_message(a if i % 2 == 0 else b, t + i, good(b"m%d" % i), t + i, i)
            w.add_message(x, t + i, b"\x00\x07" + good(b"two")[2:], t + i, i)
            w.add_message(ws, t + i, b"\x00\x01\x00\x00" + bytes(8), t + i, i)
            w.add_message(fb, t + i, b"\x01\x02", t + i, i)
            w.add_message(cam, t + i, b"\x01", t + i, i)
            w.add_message(sh, t + i, good(b"ok") if i < 3 else good(b"cut")[:-2], t + i, i)
        w.finish()


def db3(src, out):
    """src's one .db3 as 3 files by time, its metadata.yaml listing them."""
    whole = next(src.glob("*.db3"))
    out.mkdir(parents=True)
    with sqlite3.connect(whole) as c:
        a, b = c.execute("SELECT min(timestamp), max(timestamp) FROM messages").fetchone()
    step = (b - a) // 3 + 1
    names, files = [], []
    for i in range(3):
        names.append(f"nav15_{i}.db3")
        shutil.copyfile(whole, out / names[-1])
        c = sqlite3.connect(out / names[-1])
        c.execute("DELETE FROM messages WHERE timestamp < ? OR timestamp >= ?", (a + i * step, a + (i + 1) * step))
        c.commit()
        n, t0, t1 = c.execute("SELECT count(*), min(timestamp), max(timestamp) FROM messages").fetchone()
        c.execute("VACUUM")
        c.close()
        files.append((names[-1], n, t0, t1))
    text = (src / "metadata.yaml").read_text()
    text = re.sub(r"(relative_file_paths:\n)(\s*)- .*\n", lambda m: m[1] + "".join(f"{m[2]}- {n}\n" for n in names), text)
    (out / "metadata.yaml").write_text(text)


def bad(out, good, more):
    """The bags that must not read; good, more: two small splits."""
    outside = out / "outside"
    outside.mkdir()
    shutil.copyfile(good, outside / "secret_0.mcap")
    metadata(outside, ["b_0.mcap"])

    def bag(case, listed, *files):
        d = out / "bad" / case / "b"
        d.mkdir(parents=True)
        for name, src in files:
            shutil.copyfile(src, d / name)
        if listed:
            metadata(d, listed)
        return d

    secret = (outside / "secret_0.mcap").resolve()
    bag("up", ["b_0.mcap", "../../../outside/secret_0.mcap"], ("b_0.mcap", good))
    bag("abs", [str(secret)], ("secret_0.mcap", good))
    bag("sub", ["b/b_0.mcap"], ("b_0.mcap", good))
    os.symlink(secret, bag("link", ["b_0.mcap", "b_1.mcap"], ("b_0.mcap", good)) / "b_1.mcap")
    os.symlink(secret, bag("bare_link", [], ("b_0.mcap", good)) / "b_1.mcap")
    os.symlink((outside / "metadata.yaml").resolve(), bag("meta_link", [], ("b_0.mcap", good)) / "metadata.yaml")
    bag("missing", ["b_0.mcap", "b_1.mcap"], ("b_0.mcap", good))
    bag("stale", ["old_0.mcap"], ("stray.mcap", good))
    d = bag("cut", ["b_0.mcap", "b_1.mcap"], ("b_0.mcap", good), ("b_1.mcap", more))
    data = (d / "b_1.mcap").read_bytes()
    (d / "b_1.mcap").write_bytes(data[: len(data) // 2])
    d = bag("chunk", ["b_0.mcap", "b_1.mcap"], ("b_0.mcap", good), ("b_1.mcap", more))
    data = bytearray((d / "b_1.mcap").read_bytes())  # (its summary whole: it opens, and fails when its chunk is read)
    data[len(data) // 4 : len(data) // 4 + 64] = b"\xff" * 64
    (d / "b_1.mcap").write_bytes(data)
    d = bag("db3", ["b_0.db3"])
    (d / "b_0.db3").write_bytes(b"not a database, though its name says so. " * 40)
    (out / "bad/loose").mkdir()
    shutil.copyfile(good, out / "bad/loose/run.mcap")
    os.symlink(secret, out / "bad/loose/escape.mcap")


def main():
    bags = Path(sys.argv[1] if len(sys.argv) > 1 else "build/bags").resolve()
    out = Path(sys.argv[2] if len(sys.argv) > 2 else "build/bags-split")
    src = bags / "navwareset_15" / "navwareset_15_0.mcap"
    for d in ("whole/nav15", "split/nav15", "bare/nav15", "renamed/a", "odd/odd"):
        shutil.rmtree(out / d, ignore_errors=True)
        (out / d).mkdir(parents=True)
    for d in ("db3", "bad", "outside"):
        shutil.rmtree(out / d, ignore_errors=True)
    shutil.copyfile(src, out / "whole/nav15/nav15_0.mcap")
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
    metadata(out / "renamed/a", ["'z.mcap'", "b.mcap"])
    odd(out / "odd/odd/odd_0.mcap")
    db3(bags / "navwareset_15_sqlite", out / "db3/nav15")
    bad(out, out / "renamed/a/z.mcap", out / "renamed/a/b.mcap")
    print(f"SPLIT_BAGS: {len(rows)} messages in 4 files + 1 empty, {len(small)} in 12, in {out}")


if __name__ == "__main__":
    main()
