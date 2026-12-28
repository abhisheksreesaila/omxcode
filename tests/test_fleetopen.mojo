# Opening bags from the command line, and saying what wasn't read (robotics round 1, R3): mojoui.fleetjobs.bag_argument_in,
# fleet_out, not_read; and mojoui.handoff.in_file, a run's folder → the file to open.
#   scripts/mxbuild.sh tests/test_fleetopen.mojo -o build/r3/test_fleetopen && build/r3/test_fleetopen build/r3/tmp
from std.os import makedirs
from std.sys import argv
from std.testing import assert_equal
from omxcore import Table, TEXT
from mojoui.fleetjobs import bag_argument_in, fleet_out, not_read, not_read_words
from mojoui.handoff import BagMoment, in_file
from mojoui.sheet import Sheet


def words(*ws: String) -> List[String]:
    var out = List[String]()
    for w in ws:
        out.append(String(w))
    return out^


def touch(path: String) raises:
    makedirs(path[byte = : path.rfind("/")], exist_ok=True)
    with open(path, "w") as f:
        f.write("x")


def main() raises:
    var args = argv()
    var d = String(args[1]) if len(args) > 1 else String("build/r3/tmp")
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
    # (the web and agent hosts: their own folders, and a server's --data, are never opened as bags)
    assert_equal(bag_argument_in(words("mojoui/hosts/web.py", d + "/fleet")), "")
    assert_equal(bag_argument_in(words("python3", "mojoui/hosts/agent.py", d + "/fleet")), "")
    assert_equal(bag_argument_in(words("python3.12", "-m", "web", d + "/fleet")), "")
    print("bag-argument: ok")

    assert_equal(fleet_out(d + "/fleet"), d + "/fleet/fleet")
    assert_equal(fleet_out(d + "/loose/a_1.mcap"), d + "/loose/fleet/a_1", "a file's fleet goes beside it")
    print("fleet-out: ok")

    var walk = in_file(BagMoment("walk", "walk", d + "/fleet/walk", 5, 9, "0.0"))
    assert_equal(walk.file, d + "/fleet/walk/walk_0.mcap", "a split run starts in its first file")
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
