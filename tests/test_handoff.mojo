# mojoui.handoff (robotics round 1, R2): the line a person pastes into Foxglove or Rerun, ns → ISO, which table rows know
# their bag, and the rows + windows.json a dataloader reads.
#   scripts/mxbuild.sh tests/test_handoff.mojo -o build/r2/test_handoff && build/r2/test_handoff build/r2/out
# (tests/test_handoff.py reads the files it leaves with polars, and runs the quoted lines through a real shell)
from std.os import makedirs
from std.sys import argv
from omxcore import Table, TEXT, INT, DECIMAL
from mojoui.handoff import shell_quote, iso_utc, BagMoment, foxglove_line, rerun_line, path_line, BagColumns, moment_at, export_rows, export_name
from mojoui.json import Json
from mojoui.sheet import Sheet

comptime T0 = 1709296496123456789  # 2024-03-01T12:34:56.123456789Z


def same(got: String, want: String) raises:
    if got != want:
        raise Error("got  " + got + "\nwant " + want)


def moments() raises -> Sheet:
    var t = Table.empty()
    var run = t.add_column("run", TEXT)
    var robot = t.add_column("robot", TEXT)
    var at = t.add_column("t", DECIMAL, 2)  # (as a CSV reader gives it back: 6.40)
    var speed = t.add_column("speed", DECIMAL, 3)
    var ns = t.add_column("t_ns", INT)
    var file = t.add_column("bag_file", TEXT)
    for k in range(4):
        t.append_text(run, "spot_a" if k < 2 else "spot_b")
        t.append_text(robot, "spot")
        t.append(at, Int64(k * 640))
        t.append(speed, Int64(k * 250))
        if k == 3:  # (a row that lost its bag)
            t.append_null(ns)
            t.append_text(file, "")
        else:
            t.append(ns, Int64(T0 + k))
            t.append_text(file, "/data/it's here/spot_" + String(k) + ".mcap")
    return Sheet(t^.share(), False)


def main() raises:
    var args = argv()
    var out = String(args[1]) if len(args) > 1 else String("build/r2/out")
    makedirs(out + "/more", exist_ok=True)

    same(shell_quote("/data/a b.mcap"), "'/data/a b.mcap'")
    same(shell_quote("/d/it's $HOME `x`.mcap"), "'/d/it'\\''s $HOME `x`.mcap'")
    same(iso_utc(T0), "2024-03-01T12:34:56.123456789Z")
    same(iso_utc(0), "1970-01-01T00:00:00.000000000Z")
    same(iso_utc(-1), "1969-12-31T23:59:59.999999999Z")
    print("handoff-text: ok")

    var m = BagMoment("spot_a", "spot", "/data/it's here/spot_1.mcap", T0, T0, "12.8")
    same(foxglove_line(m), "foxglove-studio '/data/it'\\''s here/spot_1.mcap'  # t_ns=1709296496123456789 (2024-03-01T12:34:56.123456789Z, +12.8s)")
    same(rerun_line(m), "rerun '/data/it'\\''s here/spot_1.mcap'  # t_ns=1709296496123456789 (+12.8s)")
    same(path_line(m), "/data/it's here/spot_1.mcap\t1709296496123456789")
    m.into = ""  # (a query's answer without t: nothing is claimed)
    same(rerun_line(m), "rerun '/data/it'\\''s here/spot_1.mcap'  # t_ns=1709296496123456789")
    m.file = "/data/数据 É/x.mcap"  # (another script's name is no control character)
    same(rerun_line(m), "rerun '/data/数据 É/x.mcap'  # t_ns=1709296496123456789")
    print("handoff-lines: ok")

    var s = moments()
    var c = BagColumns(s)
    if not c.known():
        raise Error("moments know their bag")
    var got = moment_at(s, c, 1).value().copy()
    same(path_line(got), "/data/it's here/spot_1.mcap\t1709296496123456790")
    same(got.into, "6.4")
    if moment_at(s, c, 3) or moment_at(s, c, -1) or moment_at(s, c, 4):
        raise Error("a row without its bag, or no row, hands nothing off")
    var bare = Table.empty()
    var bc = bare.add_column("bag_file", TEXT)  # (a file and no time)
    bare.append_text(bc, "/x.mcap")
    if BagColumns(Sheet(bare^.share(), False)).known():
        raise Error("a table without exact times has no provenance")
    # (a cell is data somebody else wrote: a relative path or control characters never reach a shell line)
    for bad in ["spot.mcap", "-rf", "/data/a\nrm x.mcap", "/data/a\x1b[201~.mcap"]:
        var t = Table.empty()
        var f = t.add_column("bag_file", TEXT)
        var n = t.add_column("t_ns", INT)
        t.append_text(f, bad)
        t.append(n, Int64(1))
        var bs = Sheet(t^.share(), False)
        if moment_at(bs, BagColumns(bs), 0):
            raise Error("handed off " + bad)
    print("handoff-provenance: ok")

    # (sorted by t downwards on screen, the second row removed: the file has what was on screen, in its order)
    s.frame.remove(1)
    var order: List[Int] = [3, 2, 1, 0]
    var r = export_rows(s, order.copy(), out, "moments", "/data/it's here", "SELECT * FROM \"moments\"")
    if r.rows != 3 or r.windows != 2 or not r.path.endswith(".parquet") or not r.windows_path.endswith(".windows.json"):
        raise Error("exported " + String(r.rows) + " rows, " + String(r.windows) + " windows, " + r.path)
    with open(r.windows_path, "r") as f:
        var j = Json.parse(f.read())
        same(j.text(j.get(0, "schema")), "omxplorer.windows.v1")
        same(j.text(j.get(0, "query")), "SELECT * FROM \"moments\"")
        if j.size(j.get(0, "windows")) != 2 or j.size(j.get(0, "runs")) != 2:
            raise Error("windows.json holds " + String(j.size(j.get(0, "windows"))) + " windows")
    print("handoff-export: ok", r.path)

    # (no rows on screen: none written; None: all of them; two in a second: two names; a long name keeps its stamp)
    var none = export_rows(s, List[Int](), out + "/more", "moments", "", "")
    var every = export_rows(s, None, out + "/more", "moments", "", "")
    if none.rows != 0 or every.rows != 3 or none.path == every.path:
        raise Error("none " + String(none.rows) + ", every " + String(every.rows) + ", " + none.path + ", " + every.path)
    var long = String("")
    for _ in range(30):
        long += "moments_"
    var kept = export_name(out, long, 1709296496)
    if not kept.endswith("_20240301T123456Z") or kept.byte_length() - out.byte_length() > 101:
        raise Error("a long name lost its stamp: " + kept)
    var both = export_rows(s, None, out + "/more", "moments", "", "", together=True)
    if not both.path.startswith(both.folder + "/moments_") or not both.windows_path.startswith(both.folder + "/moments_") or both.folder == out + "/more":
        raise Error("not together: " + both.path + " in " + both.folder)
    # (a window whose row names no run is a window, and no name in runs)
    var t = Table.empty()
    var run = t.add_column("run", TEXT)
    var ns = t.add_column("t_ns", INT)
    var file = t.add_column("bag_file", TEXT)
    for name in ["a", "", "a", "b", "a"]:
        t.append_text(run, name)
        t.append(ns, Int64(T0))
        t.append_text(file, "/data/x.mcap")
    var named = export_rows(Sheet(t^.share(), False), None, out + "/more", "named", "", "")
    with open(named.windows_path, "r") as f:
        var j = Json.parse(f.read())
        if j.size(j.get(0, "windows")) != 5 or j.size(j.get(0, "runs")) != 2:
            raise Error("runs: " + String(j.size(j.get(0, "runs"))))
    print("handoff-names: ok")
