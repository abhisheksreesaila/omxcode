#!/usr/bin/env python3
"""Small ROS 2 bag folders for tests: a few seconds of a real MCAP file, messages byte for byte (the official `mcap` writer).

    pixi run -e bagcheck python -I tests/small_bag.py IN.mcap OUT_FOLDER START_S SECONDS [SPLITS]

OUT_FOLDER/<its name>_0.mcap … cut by time into SPLITS files (default 1); at most 3 messages of each picture topic in a file.
Source for the tests: ~/.cache/omxcode/bags (NavWareSet, CC BY 4.0; scripts/fetch_bags.py)."""
import sys
from pathlib import Path

from mcap.reader import make_reader
from mcap.writer import Writer


def main():
    src, out, start, seconds = sys.argv[1], Path(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
    splits = int(sys.argv[5]) if len(sys.argv) > 5 else 1
    out.mkdir(parents=True, exist_ok=True)
    parts = [[] for _ in range(splits)]
    with open(src, "rb") as f:
        t0 = None
        for schema, channel, m in make_reader(f).iter_messages():
            t0 = m.log_time if t0 is None else t0
            at = (m.log_time - t0) / 1e9 - start
            if at >= seconds:
                break
            if at >= 0:
                parts[int(at / seconds * splits)].append((schema, channel, m))
    for k, messages in enumerate(parts):
        with open(out / f"{out.name}_{k}.mcap", "wb") as g:
            w = Writer(g)
            w.start("ros2", "omxcode tests/small_bag.py")
            schemas, channels, pictures, n = {}, {}, {}, 0
            for schema, channel, m in messages:
                if "Image" in schema.name or "PointCloud" in schema.name:
                    pictures[channel.id] = pictures.get(channel.id, 0) + 1
                    if pictures[channel.id] > 3:
                        continue
                if schema.id not in schemas:
                    schemas[schema.id] = w.register_schema(schema.name, schema.encoding, schema.data)
                if channel.id not in channels:
                    channels[channel.id] = w.register_channel(channel.topic, channel.message_encoding, schemas[schema.id], channel.metadata)
                w.add_message(channels[channel.id], m.log_time, m.data, m.publish_time, m.sequence)
                n += 1
            w.finish()
        print(f"{out.name}_{k}.mcap: {n} messages")


main()
