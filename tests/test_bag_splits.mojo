# Split bags (R1): a rosbag2 folder's files read as one bag, topics that don't decode named, exact times kept in the fleet.
#   .pixi/envs/bagcheck/bin/python -I tests/split_bags.py     # build/bags-split, from build/bags
#   scripts/mxbuild.sh tests/test_bag_splits.mojo -o build/test_bag_splits && build/test_bag_splits [build/bags-split]
# (every message against the official decoders: tests/bag_dump.mojo + docs/goals/68/bagref.py on split/nav15)
from std.sys import argv
from std.os import makedirs
from mojoui.bag import Bag, camera_video, natural_less, metadata_files
from mojoui.fleet import read_fleet, bag_folders, Fleet
from mojoui.sheet import Sheet
from mojoui.csvio import read_csv
from mojoui import libc
from omxcore import INT


def check(ok: Bool, what: String) raises:
    if not ok:
        raise Error(what)


def same_but_file(a: Sheet, b: Sheet) raises -> Int:
    """Every cell of a and b alike but bag_file's, and the columns that say how a bag is stored; the cells compared."""
    check(a.rows() == b.rows() and a.columns() == b.columns(), "rows and columns alike")
    var n = 0
    for c in range(a.columns()):
        check(a.name(c) == b.name(c), "column " + a.name(c))
        if a.name(c) in ["bag_file", "bag_dir", "splits", "bytes"]:
            continue
        for r in range(a.rows()):
            check(a.plain_text(c, r) == b.plain_text(c, r), a.name(c) + " row " + String(r) + ": " + a.plain_text(c, r) + " / " + b.plain_text(c, r))
            n += 1
    return n


def cell(s: Sheet, name: String, r: Int) raises -> String:
    check(s.index(name) >= 0, "a column " + name)
    return s.plain_text(s.index(name), r)


def refused(path: String, words: List[String]) raises:
    """The bag fails, opening or reading, and its error says every word."""
    var said = String("")
    try:
        var bag = Bag.open(path)
        var all = List[Int]()
        for k in range(len(bag.topics)):
            all.append(k)
        var tables = bag.tables(all)
        said = "read " + String(len(tables)) + " topics"
    except e:
        said = String(e)
        print("  ", said)
        for w in words:
            check(w in said, path + ": '" + w + "' in: " + said)
        return
    raise Error(path + ": must fail, but " + said)


def is_int(s: Sheet, names: List[String]) raises:
    for n in names:
        check(s.index(n) >= 0 and s.kind(s.index(n)) == INT.value, n + " is INT through the CSV")


def main() raises:
    var args = argv()
    var root = String(args[1]) if len(args) > 1 else String("build/bags-split")
    var abs = libc.realpath(root)

    check(natural_less("x_2.mcap", "x_10.mcap") and not natural_less("x_10.mcap", "x_2.mcap"), "x_2 before x_10")
    check(natural_less("a1b3", "a01b20") and not natural_less("x_2", "x_2") and natural_less("x", "x_1"), "natural order")
    check(natural_less("x_01", "x_1") != natural_less("x_1", "x_01"), "one order for equal numbers")
    var m = metadata_files("i:\n  relative_file_paths:\n    - 'bag/b_1.db3'\n    - \"../../etc/b_0.db3\"\n  duration:\n    - no.db3\n")
    check(len(m) == 2 and m[0] == "bag/b_1.db3" and m[1] == "../../etc/b_0.db3", "metadata.yaml's entries as written (Bag.open refuses the second)")
    var flow = metadata_files("relative_file_paths: [a_0.mcap, 'a_1.mcap']\n")
    check(len(flow) == 2 and flow[1] == "a_1.mcap", "a flow list")
    print("split-names: ok")

    var whole = Bag.open(root + "/whole/nav15")
    var split = Bag.open(root + "/split/nav15")
    check(len(split.files) == 5 and split.files[4].messages() == 0 and len(split.problems) == 0, "five files, the last empty")
    check(split.start_ns == whole.start_ns and split.end_ns == whole.end_ns and len(split.topics) == len(whole.topics), "one clock, the same topics")
    var camera = split.find("/robot/camera/color/image_raw").or_else(-1)
    for t in whole.topics:
        var k = split.find(t.name).or_else(-1)
        check(k >= 0 and split.topics[k].count == t.count and split.topics[k].type == t.type and split.topics[k].unread == t.unread, t.name)
    check(split.file_at(split.start_ns) == split.files[0].path and split.file_at(split.end_ns) == split.files[3].path, "file_at's ends")
    check(split.file_at(split.files[1].end_ns + 1) == split.files[1].path, "a time between two files is the earlier's")
    makedirs("build/r1", exist_ok=True)
    var v = camera_video(split, camera, "build/r1/split_camera.avi")
    var w = camera_video(whole, whole.find("/robot/camera/color/image_raw").or_else(-1), "build/r1/whole_camera.avi")
    check(len(v.times_ns) == 333 and v.times_ns == w.times_ns, "a camera across the files")
    check(open(v.path, "r").read_bytes() == open(w.path, "r").read_bytes(), "the same video, byte for byte")
    print("split-bag: ok", len(split.topics), "topics,", len(split.files), "files,", len(v.times_ns), "pictures")

    var bare = Bag.open(root + "/bare/nav15")
    check(len(bare.files) == 12, "12 files")
    for i in range(12):
        check(bare.files[i].path.endswith("/nav15_" + String(i) + ".mcap"), "file " + String(i) + " is " + bare.files[i].path)
        check(i == 0 or bare.files[i].start_ns > bare.files[i - 1].end_ns, "in time order")
    var tf = bare.table(bare.find("/robot/tf").or_else(-1))
    var tf0 = whole.table(whole.find("/robot/tf").or_else(-1))
    check(tf.rows == tf0.rows and tf.int_at(0, tf.rows - 1) == tf0.int_at(0, tf0.rows - 1), "tf whole")
    var renamed = Bag.open(root + "/renamed/a")
    check(len(renamed.files) == 2 and renamed.files[0].path.endswith("/z.mcap") and renamed.files[1].path.endswith("/b.mcap"), "metadata.yaml's order")
    check(len(renamed.problems) == 1 and "stray.mcap" in renamed.problems[0], "a file it doesn't list is said")
    check(len(bag_folders(root + "/bare/nav15")) == 1 and len(bag_folders(root + "/split/nav15")) == 1 and len(bag_folders(root + "/split")) == 1, "a bag's own folder is one bag")
    check(len(bag_folders(root + "/bare/nav15/nav15_3.mcap")) == 1, "a file is one bag")
    print("split-order: ok")

    var fw = read_fleet(root + "/whole")
    var fs = read_fleet(root + "/split")
    var moments = Sheet(fs.moments, False)
    var cells = same_but_file(Sheet(fw.runs_table, False), Sheet(fs.runs_table, False)) + same_but_file(Sheet(fw.moments, False), moments)
    cells += same_but_file(Sheet(fw.stops, False), Sheet(fs.stops, False)) + same_but_file(Sheet(fw.skipped, False), Sheet(fs.skipped, False))
    var files = List[String]()
    for r in range(moments.rows()):
        check(cell(moments, "t_ns", r) == String(split.start_ns + r * 100_000_000), "t_ns is exact")
        var file = cell(moments, "bag_file", r)
        check(file == abs + "/split/nav15/" + String(file[byte = file.rfind("/").or_else(-1) + 1 :]), "bag_file is absolute: " + file)
        if not (file in files):
            files.append(file)
    check(len(files) == 4, "moments in 4 files")
    var runs = Sheet(fs.runs_table, False)
    check(cell(runs, "bag_dir", 0) == abs + "/split/nav15" and cell(runs, "splits", 0) == "5" and cell(runs, "bytes", 0) == String(split.bytes()), "runs' provenance")
    check(cell(runs, "start_ns", 0) == String(whole.start_ns) and cell(runs, "end_ns", 0) == String(whole.end_ns), "runs' exact clock")
    check(cell(runs, "skipped_topics", 0) == "2" and cell(runs, "skipped", 0) == "/annotations/pedestrians (protobuf); /annotations/robot_pose (protobuf)", "runs name what wasn't read: " + cell(runs, "skipped", 0))
    var stops = Sheet(fs.stops, False)
    for r in range(stops.rows()):
        var a = Int(cell(stops, "t_start_ns", r))
        var b = Int(cell(stops, "t_end_ns", r))
        check((a - split.start_ns) % 100_000_000 == 0 and (b == a + 500_000_000 or b == split.end_ns) and cell(stops, "bag_file", r) == split.file_at(a).replace(root, abs), "a stop's window")
    fs.write("build/r1/split_fleet")
    var said = open("build/r1/split_fleet/skipped.csv", "r").read()
    check(said == "run,topic,type,encoding,reason,messages\nnav15,/annotations/pedestrians,foxglove.SceneUpdate,protobuf,protobuf,111\nnav15,/annotations/robot_pose,foxglove.SceneUpdate,protobuf,protobuf,111\n", said)
    var back = Sheet(read_csv("build/r1/split_fleet/moments.csv").table, False)  # (as the app opens it)
    var stops_back = Sheet(read_csv("build/r1/split_fleet/stops.csv").table, False)
    var runs_back = Sheet(read_csv("build/r1/split_fleet/runs.csv").table, False)
    is_int(back, ["t_ns"])
    is_int(stops_back, ["t_start_ns", "t_end_ns"])
    is_int(runs_back, ["start_ns", "end_ns", "bytes", "splits", "skipped_topics"])
    for r in range(moments.rows()):
        check(cell(back, "t_ns", r) == cell(moments, "t_ns", r) and cell(back, "bag_file", r) == cell(moments, "bag_file", r), "t_ns and bag_file through the CSV")
    for r in range(stops.rows()):
        check(cell(stops_back, "t_start_ns", r) == cell(stops, "t_start_ns", r) and cell(stops_back, "t_end_ns", r) == cell(stops, "t_end_ns", r), "a stop's window through the CSV")
    check(cell(runs_back, "end_ns", 0) == cell(runs, "end_ns", 0) and cell(runs_back, "skipped", 0) == cell(runs, "skipped", 0), "runs through the CSV")
    print("split-fleet: ok", moments.rows(), "moments,", stops.rows(), "stops,", cells, "cells alike")

    var odd = Bag.open(root + "/odd/odd")
    check(len(odd.topics) == 6 and odd.topics[odd.find("/good").or_else(-1)].count == 4, "two channels of a topic are one")
    var good = odd.table(odd.find("/good").or_else(-1))
    check(good.rows == 4 and good.text_at(1, 3) == "m3" and good.int_at(0, 3) == 1_700_000_000_123_456_792, "the good topic reads")
    check(odd.table(odd.find("/two").or_else(-1)).note == "xcdr2" and odd.table(odd.find("/two").or_else(-1)).rows == 0, "xcdr2 is said")
    var fo = read_fleet(root + "/odd")
    var sk = Sheet(fo.skipped, False)
    var got = String("")
    for r in range(sk.rows()):
        got += cell(sk, "topic", r) + " (" + cell(sk, "reason", r) + ") " + cell(sk, "messages", r) + "\n"
    check(got == "/wide (wstring) 4\n/blob (unknown encoding: flatbuffer) 4\n/cam (protobuf) 4\n/two (xcdr2) 4\n/short (a CDR string runs past its message) 4\n", got)
    check(len(fo.runs[0].cameras) == 0, "a camera that can't be read isn't one of the run's cameras")
    print("split-unread: ok", sk.rows(), "topics named")

    var db = Bag.open(root + "/db3/nav15")
    var one = Bag.open("build/bags/navwareset_15_sqlite")
    check(db.format == "sqlite3" and len(db.files) == 3 and db.start_ns == one.start_ns and db.end_ns == one.end_ns, "3 .db3 files, one clock")
    var rows = 0
    for k in range(len(one.topics)):
        var a = one.table(k)
        var b = db.table(db.find(one.topics[k].name).or_else(-1))
        check(a.rows == b.rows and a.names == b.names and one.topics[k].count == db.topics[db.find(one.topics[k].name).or_else(-1)].count, one.topics[k].name)
        for c in range(a.columns()):
            for r in range(a.rows):
                check(a.text_at(c, r) == b.text_at(c, r), one.topics[k].name + "." + a.names[c] + " row " + String(r))
        rows += a.rows
    print("split-db3: ok", len(db.topics), "topics,", rows, "rows alike")

    var bad = root + "/bad/"
    refused(bad + "up/b", ["metadata.yaml", "../../../outside/secret_0.mcap", "outside the folder"])
    refused(bad + "abs/b", ["metadata.yaml", "/outside/secret_0.mcap", "outside the folder"])
    refused(bad + "sub/b", ["metadata.yaml", "b/b_0.mcap"])
    refused(bad + "link/b", ["link/b/b_1.mcap", "outside the folder"])
    refused(bad + "bare_link/b", ["bare_link/b/b_1.mcap", "outside the folder"])
    refused(bad + "meta_link/b", ["meta_link/b/metadata.yaml", "outside the folder"])
    refused(bad + "missing/b", ["b_1.mcap", "not in the folder"])
    refused(bad + "stale/b", ["old_0.mcap", "not in the folder"])
    refused(bad + "cut/b", ["cut/b/b_1.mcap"])
    refused(bad + "chunk/b", ["chunk/b/b_1.mcap"])
    refused(bad + "db3/b", ["db3/b/b_0.db3"])
    var loose = read_fleet(bad + "loose")
    check(len(loose.runs) == 1 and loose.runs[0].name == "run" and len(loose.problems) == 1 and "escape.mcap" in loose.problems[0] and "outside the folder" in loose.problems[0], "a loose link out of the folder is said, not read")
    print("split-refused: ok")

    var dotted = read_fleet(root + "/split/../split/./")
    check(dotted.runs[0].bag_dir == abs + "/split/nav15", "no .. or . in bag_dir: " + dotted.runs[0].bag_dir)
    print("split-absolute: ok")
