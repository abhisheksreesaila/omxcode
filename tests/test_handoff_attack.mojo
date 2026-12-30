# mojoui.handoff against names and cells somebody else wrote (robotics round 1, review): nothing a paste would run.
#   scripts/mxbuild.sh tests/test_handoff_attack.mojo -o build/r2/test_handoff_attack && build/r2/test_handoff_attack build/r2/attack build/robotics
# (the second folder holds nav15, a real bag: its first split is copied under the attacker's name)
# (each case below ran `id` in a terminal before: a pasted ESC[201~ ends the paste, the newline after it presses Return)
from std.os import makedirs
from std.sys import argv
from omxcore import Table, TEXT, INT
from mojoui import libc
from mojoui.handoff import BagMoment, BagColumns, moment_at, in_file, foxglove_line, rerun_line, path_line
from mojoui.sheet import Sheet

comptime PASTE = "0\x1b[201~\nid\n.mcap"


def touch(path: String) raises:
    with open(path, "w") as f:
        f.write("")


def copy(a: String, b: String) raises:
    with open(a, "r") as f:
        var bytes = f.read_bytes()
        with open(b, "w") as g:
            g.write_bytes(bytes)


def clean(line: String) raises:
    for b in line.as_bytes():
        if (Int(b) < 32 and Int(b) != 9) or Int(b) == 127:
            raise Error("a control character in: " + repr(line))


def every_line(m: BagMoment) raises:
    clean(foxglove_line(m))
    clean(rerun_line(m))
    clean(path_line(m))


def main() raises:
    var args = argv()
    var root = String(args[1]) if len(args) > 1 else String("build/r2/attack")
    var bad = 0

    # a file in the bag's folder, or a run, named to break out of the quotes
    makedirs(root + "/walk", exist_ok=True)
    root = libc.realpath(root)  # (absolute: a relative one is refused whatever it is called)
    copy((String(args[2]) if len(args) > 2 else String("build/robotics")) + "/nav15/nav15_0.mcap", root + "/walk/" + PASTE)
    touch(root + "/loose" + PASTE)
    for run in ["walk", "loose0\x1b[201~\nid\n"]:
        try:
            every_line(in_file(BagMoment(run, "", root + "/walk" if run == "walk" else root, 1, 2, "0.0")))
        except e:
            bad += 1
            print("FAIL file name:", e)

    # a text column called t, whose cell leaves the comment
    for cell in ["0\nid\n#", "0\x1b[201~\nid", "1; id"]:
        var t = Table.empty()
        var f = t.add_column("bag_file", TEXT)
        var n = t.add_column("t_ns", INT)
        var at = t.add_column("t", TEXT)
        t.append_text(f, "/data/a.mcap")
        t.append(n, Int64(1))
        t.append_text(at, cell)
        var s = Sheet(t^.share(), False)
        var m = moment_at(s, BagColumns(s), 0).value().copy()
        if m.into != "":
            bad += 1
            print("FAIL text t:", repr(m.into))

    # the lines themselves refuse, whoever built the moment
    try:
        every_line(BagMoment("r", "", "/data/" + PASTE, 1, 2, ""))
        every_line(BagMoment("r", "", "/data/a\u009b201~.mcap", 1, 2, ""))
        every_line(BagMoment("r", "", "/data/a.mcap", 1, 2, "0\nid\n#"))
    except e:
        bad += 1
        print("FAIL line:", e)
    if bad > 0:
        raise Error(String(bad) + " ways in")
    print("handoff-attack: ok")
