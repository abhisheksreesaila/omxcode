# Opening bags from the command line, and saying what wasn't read (robotics round 1, R3): mojoui.fleetjobs.bag_argument_in,
# fleet_out, not_read; and mojoui.handoff.in_file, a run's folder → the file to open.
#   scripts/mxbuild.sh tests/test_fleetopen.mojo -o build/r3/test_fleetopen && build/r3/test_fleetopen build/r3/tmp build/robotics
# (the second folder holds nav15, a bag in five splits whose last is empty: tests/split_bags.py)
from std.os import makedirs
from std.sys import argv
from std.testing import assert_equal
from omxcore import Table, TEXT
from mojoui import libc
from mojoui.bag import Bag, bag_splits
from mojoui.fleet import bag_folders
from mojoui.fleetjobs import is_bag_file, bag_argument_in, fleet_out, not_read, not_read_words
from mojoui.handoff import BagMoment, in_file
from mojoui.sheet import Sheet


def words(*ws: String) -> List[String]:
    var out = List[String]()
    for w in ws:
        out.append(String(w))
    return out^


def touch(path: String) raises:
    makedirs(path[byte = : path.rfind("/").or_else(-1)], exist_ok=True)
    with open(path, "w") as f:
        f.write("x")


def copy(a: String, b: String) raises:
    makedirs(b[byte = : b.rfind("/").or_else(-1)], exist_ok=True)
    with open(a, "r") as f:
        var bytes = f.read_bytes()
        with open(b, "w") as g:
            g.write_bytes(bytes)


def main() raises:
    var args = argv()
    var d = String(args[1]) if len(args) > 1 else String("build/r3/tmp")
    makedirs(d, exist_ok=True)
    d = libc.realpath(d)  # (a line names files from the root)
    var bags = libc.realpath(String(args[2]) if len(args) > 2 else String("build/robotics"))
    touch(d + "/fleet/walk/walk_0.mcap")
    touch(d + "/fleet/walk/walk_2.mcap")
    touch(d + "/fleet/walk/walk_10.mcap")
    touch(d + "/fleet/old/old_0.db3")
    touch(d + "/loose/a_1.mcap")
    touch(d + "/loose/b_1.mcap")
    touch(d + "/none/readme.txt")

    assert_equal(bag_argument_in(words("omxplorer", d + "/fleet")), d + "/fleet", "a folder of bag folders")
    assert_equal(bag_argument_in(words("omxplorer", d + "/fleet/walk")), d + "/fleet/walk", "a bag's own folder")
    assert_equal(bag_argument_in(words("omxplorer", d + "/loose/a_1.mcap")), d + "/loose/a_1.mcap", "one file")
    assert_equal(bag_argument_in(words("omxplorer", d + "/fleet/old/old_0.db3")), d + "/fleet/old/old_0.db3", "the older storage")
    assert_equal(bag_argument_in(words("omxplorer", d + "/none")), d + "/none", "a folder without bags is opened too: it says there are none")
    assert_equal(bag_argument_in(words("omxplorer", "--flag", d + "/loose")), d + "/loose")
    assert_equal(bag_argument_in(words("omxplorer", d + "/missing", "x.csv")), "", "nothing there")
    assert_equal(bag_argument_in(words("omxplorer")), "")
    touch(d + "/python_runs/a_1.mcap")
    assert_equal(bag_argument_in(words("omxplorer", d + "/python_runs")), d + "/python_runs", "a folder called python_… is a folder")
    assert_equal(bag_argument_in(words("omxplorer", "hf://lab/python_demo")), "hf://lab/python_demo", "and a dataset a dataset")
    assert_equal(bag_argument_in(words("omxplorer", "hf://lab/foo.py")), "hf://lab/foo.py")
    # (the web and agent hosts: their own folders, and a server's --data, are never opened as bags)
    assert_equal(bag_argument_in(words("mojoui/hosts/web.py", d + "/fleet")), "")
    assert_equal(bag_argument_in(words("python3", "mojoui/hosts/agent.py", d + "/fleet")), "")
    assert_equal(bag_argument_in(words("python3.12", "-m", "web", d + "/fleet")), "")
    assert_equal(is_bag_file("/d/A.MCAP") and is_bag_file("a.Db3") and not is_bag_file("a.mcap.txt"), True, "a suffix in any case")
    print("bag-argument: ok")

    assert_equal(fleet_out(d + "/fleet"), d + "/fleet/fleet")
    assert_equal(fleet_out(d + "/loose/a_1.mcap"), d + "/loose/fleet/a_1", "a file's fleet goes beside it")
    print("fleet-out: ok")

    var walk = in_file(BagMoment("walk", "walk", d + "/fleet/walk", 5, 9, "0.0"))
    assert_equal(walk.file, d + "/fleet/walk", "files that don't read name no split")
    var nav = bags + "/nav15"
    var problems = List[String]()
    for f in bag_splits(nav, problems):  # (each split's own start names it, the first that holds the time)
        var one = Bag.open(f)
        if one.files[0].messages() > 0:
            var got = in_file(BagMoment("nav15", "nav", nav, one.start_ns, one.end_ns, "0.0")).file
            var holds = Bag.open(got)
            assert_equal(holds.start_ns <= one.start_ns <= holds.end_ns, True, got)
    # (metadata.yaml's order and names, not the listing's: an empty split first, the run's start in the third)
    var mixed = d + "/mixed"
    for k in ["4", "1", "0"]:
        copy(nav + "/nav15_" + k + ".mcap", mixed + "/nav15_" + k + ".mcap")
    with open(mixed + "/metadata.yaml", "w") as f:
        f.write("rosbag2_bagfile_information:\n  relative_file_paths:\n    - nav15_4.mcap\n    - nav15_1.mcap\n    - nav15_0.mcap\n")
    var start = Bag.open(mixed).start_ns
    assert_equal(in_file(BagMoment("mixed", "", mixed, start, start, "0.0")).file, mixed + "/nav15_0.mcap", "the split holding the start")
    assert_equal(in_file(BagMoment("mixed", "", mixed, 1, 1, "0.0")).file, mixed + "/nav15_1.mcap", "a time nothing holds: the first with a message")
    copy(nav + "/nav15_0.mcap", d + "/upper/LOG.MCAP")
    assert_equal(len(bag_folders(d + "/upper")), 1, "a recorder's .MCAP is read")
    assert_equal(in_file(BagMoment("LOG", "", d + "/upper", start, start, "0.0")).file, d + "/upper/LOG.MCAP")
    var b = in_file(BagMoment("b_1", "b", d + "/loose", 5, 9, "0.0"))
    assert_equal(b.file, d + "/loose/b_1.mcap", "a loose run is its own file, not its neighbour's")
    var gone = in_file(BagMoment("c_1", "c", d + "/loose", 5, 9, "0.0"))
    assert_equal(gone.file, d + "/loose", "never another run's file")
    print("in-file: ok")

    var t = Table.empty()
    var run = t.add_column("run", TEXT)
    var sk = t.add_column("skipped", TEXT)
    var said: List[Tuple[String, String]] = [("a", "/annotations (protobuf); /names (wstring)"), ("b", ""), ("c", "/annotations (protobuf)"),
                                             ("d", "/annotations (unknown encoding: x (v2); beta)")]
    for r in said:
        t.append_text(run, r[0])
        t.append_text(sk, r[1])
    var n = not_read(Sheet(t^.share(), False))
    assert_equal(len(n), 3, "a topic and its reason, once")
    assert_equal(n[0].topic + "|" + n[0].reason + "|" + ",".join(n[0].runs), "/annotations|protobuf|a,c")
    assert_equal(n[1].topic + "|" + n[1].reason + "|" + ",".join(n[1].runs), "/names|wstring|a")
    assert_equal(n[2].reason, "unknown encoding: x (v2); beta")
    assert_equal(not_read_words(n, 0), "2 topics not read")
    assert_equal(not_read_words(n, 1), "2 topics and 1 file not read")
    assert_equal(not_read_words([], 2), "2 files not read")
    assert_equal(not_read_words([], 0), "")
    print("not-read: ok")
