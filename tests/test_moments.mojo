# What is made from a date with a time, beside showing it (tests/test_csv_times.mojo): a big table's figures, a header's
# little histogram, a formula, a workbook reopened with one, a log's row that moves its video, a log's card beside a video.
# Each once counted in billionths of a second, or went quiet. Every part runs; the ones that are wrong are named at the end.
#   scripts/mxbuild.sh tests/test_moments.mojo -o build/test_moments && build/test_moments
from std.testing import assert_equal, assert_true, assert_false
from omxcore import Catalog, JobCtl
from mojoui.csvio import read_csv
from mojoui.links import Links, Link, End, Selection
from mojoui.omxfile import save_investigation, open_investigation, open_omx, Investigation
from mojoui.reportpage import ReportTile, ReportFilter
from mojoui.sheet import Sheet, DATE, INT, TIMESTAMP
from mojoui.sheetjobs import ColumnJob, ColumnFigures
from mojoui.sheetpage import SheetObject, shape_of
from mojoui.tablecard import add_sheet, query_table, picked_row
from mojoui.tablejobs import TableFileJob
from mojoui.trackcard import series_from_sheet
from themes.liquid import liquid_palette

comptime CSV = "build/test_moments.csv"
comptime LOG = "build/test_moments_log.csv"
comptime OMX = "build/test_moments.omx"


def read(path: String, text: String) raises -> Sheet:
    with open(path, "w") as f:
        f.write(text)
    return Sheet(read_csv(path).table, False)


def times() raises -> Sheet:
    return read(CSV, "id,ordered,shipped,day,ok\n"
                     "1,2026-05-01 10:00:00,2026-05-04 10:00:00,2026-05-01,true\n"
                     "2,2026-05-01 10:00:00,2026-05-04 10:30:00,2026-05-02,false\n"
                     "3,,,,\n")


def figures(s: Sheet, c: Int) raises -> ColumnFigures:
    var job = ColumnJob(s.snapshot(), c, True)
    return job.run(JobCtl())


def big_figures() raises:
    """A big table's figures come from a job: no mean or median of times, days or yes/no, and the counts stay."""
    var s = times()
    for c in [1, 3, 4]:
        var f = figures(s, c)
        assert_equal(f.present, 2, s.name(c) + ": values")
        assert_equal(f.distinct, 1 if c == 1 else 2, s.name(c) + ": distinct")
        assert_false(f.has_median, s.name(c) + " has a median: " + String(f.median))
    assert_true(figures(s, 0).has_median, "a number keeps its median")


def wide_shape() raises:
    """A column whose ends are more than 64 bits of nanoseconds apart (292 years) keeps its histogram."""
    var s = read(CSV, "id,at\n1,1700-01-01 00:00:00\n2,2026-05-01 09:05:00\n3,2026-05-01 09:05:00\n4,1850-01-01 00:00:00\n")
    assert_equal(s.kind(1), TIMESTAMP)
    var bars = shape_of(s, 1)
    assert_equal(len(bars), 16)
    assert_equal(bars[0], 0.5)
    assert_equal(bars[7], 0.5)
    assert_equal(bars[15], 1.0)
    var n = read(CSV, "id,n\n1,-9000000000000000000\n2,9000000000000000000\n3,0\n")
    var whole = shape_of(n, 1)
    assert_equal(whole[0], 1.0)
    assert_equal(whole[15], 1.0)
    assert_equal(whole[8] + whole[7], 1.0)


def formulas() raises:
    """A formula counts in numbers and days. A time in one is refused with what to do instead, and that works."""
    var s = times()
    var said = String("")
    try:
        _ = s.formula("took = shipped - ordered")
    except e:
        said = String(e)
    assert_true("`shipped` is a date and time" in said and "EXTRACT(EPOCH FROM" in said, "a formula over times: " + (said if said != "" else String("taken")))
    assert_equal(s.columns(), s.stored(), "a refused formula leaves no column")
    var c = s.formula("later = day + 7")
    assert_equal(s.value(c, 0) - s.value(3, 0), 7)
    _ = s.formula("ordered_2 = id * 1.5e3 + later")  # (names and numbers that only look like it)
    var catalog = Catalog()
    add_sheet(catalog, "t", s.frame)
    var took = Sheet(query_table(catalog, "SELECT EXTRACT(EPOCH FROM shipped - ordered) AS took FROM t WHERE id = 2").share(), False)
    assert_equal(took.display(0, 0), "261000.0")


def reopened() raises:
    """A workbook that points at its CSV, saved when its times were read as days: the formula over them isn't rebuilt, and
    the workbook says so; its rows and the formula before it are there. Those after it aren't: a chart names its columns
    by number, and none may slip into another's place."""
    var days = read(CSV, "id,ordered,shipped\n1,2026-05-01,2026-05-04\n2,2026-05-01,2026-05-05\n")
    _ = days.formula("twice = id * 2")
    _ = days.formula("took = shipped - ordered")
    _ = days.formula("thrice = id * 3")
    assert_equal(days.display(4, 0), "3")
    var inv = Investigation()
    inv.ref_only = True
    inv.source_abs = CSV
    save_investigation(OMX, days, inv, [SheetObject.chart(5, 0, 0, 0)])
    var now = read(CSV, "id,ordered,shipped\n1,2026-05-01 10:00:00,2026-05-04 10:00:00\n2,2026-05-01 10:00:00,2026-05-05 10:00:00\n")
    assert_equal(now.kind(1), TIMESTAMP)
    var back = Investigation()
    var objects = List[SheetObject]()
    var tiles = List[ReportTile]()
    var filter = ReportFilter(-1, 0)
    var tabs = List[String]()
    var canvas = List[Int]()
    var s = open_investigation(OMX, back, objects, tiles, filter, tabs, canvas, use_gpu=False)
    assert_equal(s.rows(), 2)
    assert_equal(len(back.missing_refs), 0, "its CSV is there")
    assert_equal(s.columns(), 4)
    assert_equal(s.display(3, 1), "4")
    assert_true("took" in s.unbuilt and "`shipped` is a date and time" in s.unbuilt and "thrice" in s.unbuilt, "says: " + s.unbuilt)
    assert_equal(len(objects), 0)
    # one whose rows are inside it opens too
    var whole = read(CSV, "id,ordered\n1,2026-05-01 10:00:00\n")
    save_investigation(OMX, whole, Investigation(), [])
    assert_equal(open_omx(OMX, False).unbuilt, "")


def row_to_video() raises:
    """A row of a log whose clock is a time moves the video linked to it, whatever the column's format, before 1970 too."""
    var links = Links()
    links.add(Link.time(End("log", "time"), End("run.mp4", "t"), offset=-1777626300.0))
    var log = read(LOG, "time,speed\n2026-05-01 09:05:00,1\n2026-05-01 09:05:02.5,2\n,3\n1969-12-31 23:59:58,4\n")
    var f = links.follow(picked_row(log, "log", 1, 1))
    assert_equal(len(f), 1)
    assert_true(abs(f[0].time - 2.5) < 1e-5, "2.5 s, not " + String(f[0].time))
    assert_equal(len(links.follow(picked_row(log, "log", 2, 1))), 0, "a row without a time")
    var old = Links()
    old.add(Link.time(End("log", "time"), End("run.mp4", "t"), offset=10.0))
    var g = old.follow(picked_row(log, "log", 3, 1))
    assert_equal(len(g), 1, "a clock before 1970")
    assert_true(abs(g[0].time - 8.0) < 1e-9)
    # and the way back: the video's 8 s is that row; seconds before zero typed as a number are a time too
    var h = old.follow(Selection.at_time("run.mp4", 8.0))
    assert_true(abs(h[0].time + 2.0) < 1e-9)
    var secs = read(LOG, "t,speed\n-2.5,1\n0,2\n")
    var by_t = Links()
    by_t.add(Link.time(End("log", "t"), End("run.mp4", "t"), offset=10.0))
    assert_true(abs(by_t.follow(picked_row(secs, "log", 0, 1))[0].time - 7.5) < 1e-9, "-2.5 s")
    assert_equal(len(by_t.follow(Selection("log", "log", 0, "speed", "1"))), 0, "a selection that knows no time")


def log_of(text: String) raises -> List[Float64]:
    _ = read(LOG, text)
    var job = TableFileJob(LOG, liquid_palette())
    var f = job.run(JobCtl())
    assert_true(Bool(f.log), "it's a track")
    return f.log.value().times.copy()


def track_beside_video() raises:
    """A track whose clock is a time of day, or seconds since 1970, starts at its first row: a video's clock starts at 0."""
    for head in ["2026-05-01 09:05:0", "177762630"]:
        var t = log_of("time,lat,lon\n" + head + "0,1.5,2.5\n" + head + "1.5,1.6,2.6\n" + head + "4,1.7,2.7\n")
        assert_true(abs(t[0]) < 1e-5 and abs(t[1] - 1.5) < 1e-5 and abs(t[2] - 4.0) < 1e-5, head + ": " + String(t[0]) + ", " + String(t[2]))
    assert_equal(log_of("time,lat,lon\n12.5,1.5,2.5\n13,1.6,2.6\n")[0], 12.5, "a clock of its own keeps its start")
    # (a time link has the log's own clock in its offset: that series isn't moved)
    assert_true(series_from_sheet(read(LOG, "time,lat,lon\n1777626300,1.5,2.5\n"), "time").times[0] == 1777626300.0)


def main() raises:
    var bad = List[String]()
    try:
        big_figures()
    except e:
        bad.append("a big table's figures: " + String(e))
    try:
        wide_shape()
    except e:
        bad.append("a header's histogram: " + String(e))
    try:
        formulas()
    except e:
        bad.append("a formula: " + String(e))
    try:
        reopened()
    except e:
        bad.append("a reopened workbook: " + String(e))
    try:
        row_to_video()
    except e:
        bad.append("a row to its video: " + String(e))
    try:
        track_beside_video()
    except e:
        bad.append("a track beside a video: " + String(e))
    for b in bad:
        print("WRONG " + b)
    if len(bad) > 0:
        raise Error(String(len(bad)) + " of 6 parts are wrong")
    print("MOMENTS TESTS PASSED")
