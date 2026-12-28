#!/usr/bin/env python3
"""Small ROS 2 bag folders for tests: a few seconds of a real MCAP file, messages byte for byte (the official `mcap` writer).

    pixi run -e bagcheck python -I tests/small_bag.py IN.mcap OUT_FOLDER START_S SECONDS [PICTURES]

OUT_FOLDER/<its name>_0.mcap; at most PICTURES messages of each picture topic (default 3): the numbers stay, the bytes go.
Source for the tests: ~/.cache/omxcode/bags (NavWareSet, CC BY 4.0; scripts/fetch_bags.py)."""
import sys
from pathlib import Path

from mcap.reader import make_reader
from mcap.writer import Writer


def main():
    src, out, start, seconds = sys.argv[1], Path(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
    pictures = int(sys.argv[5]) if len(sys.argv) > 5 else 3
    out.mkdir(parents=True, exist_ok=True)
    with open(src, "rb") as f, open(out / f"{out.name}_0.mcap", "wb") as g:
        w = Writer(g)
        w.start("ros2", "omxcode tests/small_bag.py")
        schemas, channels, counts, t0, n = {}, {}, {}, None, 0
        for schema, channel, m in make_reader(f).iter_messages():
            t0 = m.log_time if t0 is None else t0
            at = (m.log_time - t0) / 1e9
            if at < start:
                continue
            if at >= start + seconds:
                break
            if "Image" in schema.name or "PointCloud" in schema.name:
                counts[channel.id] = counts.get(channel.id, 0) + 1
                if counts[channel.id] > pictures:
                    continue
            if schema.id not in schemas:
                schemas[schema.id] = w.register_schema(schema.name, schema.encoding, schema.data)
            if channel.id not in channels:
                channels[channel.id] = w.register_channel(channel.topic, channel.message_encoding, schemas[schema.id], channel.metadata)
            w.add_message(channels[channel.id], m.log_time, m.data, m.publish_time, m.sequence)
            n += 1
        w.finish()
    print(f"{out}: {n} messages")


main()
