#!/usr/bin/env python3
"""Bags nobody records: what someone who can write to a watched folder could put there (tests/test_bag_attacks.py).

    .pixi/envs/bagcheck/bin/python -I tests/attack_bag.py week|forever|backwards|names|topics|wide|good OUT.mcap [SEED]"""
import struct
import sys

from mcap.writer import Writer

kind, out, seed = sys.argv[1], sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else "a"
NS, T0 = 10**9, 1_700_000_000 * 10**9
with open(out, "wb") as f:
    w = Writer(f)
    w.start("ros2", "omxcode tests/attack_bag.py")
    number = w.register_schema("std_msgs/msg/Float64", "ros2msg", b"float64 data")
    value = b"\0\1\0\0" + struct.pack("<d", 1.5)

    def say(topic, *times, schema=number, encoding="cdr"):
        c = w.register_channel(topic, encoding, schema)
        for t in times:
            w.add_message(c, t, value, t)

    if kind == "week":  # a few hundred bytes that span a week: a moment every tenth of a second is six million
        say("/a", T0, T0 + 7 * 86400 * NS)
    elif kind == "forever":  # (its last moment and one step more don't fit in 64 bits)
        say("/a", 2**63 - 2 * 10**7, 2**63 - 1)
    elif kind == "backwards":  # (past the middle of 64 bits: negative when read as signed)
        say("/a", T0, 2**64 - 1)
    elif kind == "names":  # a cell past what Python's csv takes
        say("/" + "n" * 140_000, T0, T0 + NS, encoding="protobuf")
    elif kind == "topics":
        for k in range(2500):
            say(f"/t{k}", T0)
    elif kind == "wide":  # 3,000 number fields, called differently in each bag
        big = w.register_schema(f"x_msgs/msg/Wide{seed}", "ros2msg", "\n".join(f"float64 {seed}{k}" for k in range(3000)).encode())
        c = w.register_channel("/wide", "cdr", big)
        w.add_message(c, T0, b"\0\1\0\0" + struct.pack("<3000d", *range(3000)), T0)
        w.add_message(c, T0 + NS, b"\0\1\0\0" + struct.pack("<3000d", *range(3000)), T0 + NS)
    else:
        say("/load", *(T0 + k * NS // 10 for k in range(20)))
    w.finish()
