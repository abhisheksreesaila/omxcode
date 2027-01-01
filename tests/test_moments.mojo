# What is made from a date with a time, beside showing it (tests/test_csv_times.mojo): a big table's figures, a header's
# little histogram, a formula, a workbook reopened with one, a log's row that moves its video, a log's card beside a video.
# Each once counted in billionths of a second, or went quiet. Every part runs; the ones that are wrong are named at the end.
#   scripts/mxbuild.sh tests/test_moments.mojo -o build/test_moments && build/test_moments
from std.sys import argv
from std.testing import assert_equal, assert_true, assert_false
from omxcore import Catalog, JobCtl, Table
from mojoui.cellstyle import BOLD, ITALIC
from mojoui.numformat import ColumnFormat, CURRENCY
from mojoui.csvio import read_csv
from mojoui.json import Json
from mojoui.links import Links, Link, End, Selection
from mojoui.logindex import build_key_index
from mojoui.omxfile import save_investigation, open_investigation, open_omx, read_meta, Investigation
from mojoui.reportpage import ReportTile, ReportFilter, new_tile, TILE_SUM, TILE_CHART
from mojoui.sheet import Sheet, DATE, INT, TIMESTAMP, STYLE_COLS
from mojoui.sheetjobs import ColumnJob, ColumnFigures
from mojoui.sheetpage import SheetObject, shape_of, compute, NUM_OVER
from mojoui.tablecard import add_sheet, query_table, picked_row
from mojoui.tablejobs import TableFileJob
from mojoui.trackcard import series_from_sheet, track_series, last_off_mark, TrackCards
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
    var ns = read(CSV, "id,t_ns\n1,1777626300000000000\n2,1777626301000000000\n3,\n4,1777626303000000000\n5,1777626304000000000\n6,1777626305000000000\n7,1777626306000000000\n8,1777626307000000000\n")
    var f = figures(ns, 1)
    assert_true(f.no_sum != "" and f.present == 7 and f.distinct == 7, "values that don't add up are still counted: " + f.no_sum)
    assert_equal(figures(s, 0).no_sum, "")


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
    # two of them in one bar: their sum passes 64 bits, their count doesn't
    var two = shape_of(read(CSV, "id,n\n1,-9000000000000000000\n2,9000000000000000000\n3,9000000000000000000\n"), 1)
    assert_true(len(two) == 16 and two[0] == 0.5 and two[15] == 1.0, String(len(two)) + " bars")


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


def early_seconds() raises:
    """The query the formula names, for times before 1970 and across it, and one time's own seconds (an error after April
    1970 before omxcore 1.0.3); parts of a time and the latest rows, whose fast paths came with it."""
    var s = read(CSV, "id,earlier,later\n"
                      "1,1960-01-01 00:00:00,1960-01-02 06:30:01\n"
                      "2,1969-12-31 23:59:58.500,1970-01-01 00:00:01\n"
                      "3,1959-07-04 12:00:00,2026-05-01 10:00:00\n"
                      "4,,1970-04-20 00:00:00\n")
    var catalog = Catalog()
    add_sheet(catalog, "t", s.frame)
    var a = Sheet(query_table(catalog, "SELECT EXTRACT(EPOCH FROM later - earlier) AS took, EXTRACT(EPOCH FROM earlier - later) AS back,"
                              + " EXTRACT(EPOCH FROM earlier) AS at, EXTRACT(EPOCH FROM later) AS until, EXTRACT(HOUR FROM earlier) AS h FROM t ORDER BY id").share(), False)
    var want: List[String] = ["109801.0", "-109801.0", "-315619200.0", "-315509399.0", "0",
                              "2.5", "-2.5", "-1.5", "1.0", "23",
                              "2108844000.0", "-2108844000.0", "-331214400.0", "1777629600.0", "12",
                              "", "", "", "9417600.0", ""]
    for i in range(len(want)):
        assert_equal(a.plain_text(i % 5, i // 5), want[i], "row " + String(i // 5 + 1) + ", column " + a.name(i % 5))
    var last = Sheet(query_table(catalog, "SELECT id FROM t ORDER BY earlier DESC NULLS LAST LIMIT 2").share(), False)
    assert_equal(last.plain_text(0, 0) + last.plain_text(0, 1), "21")
    var months = Sheet(query_table(catalog, "SELECT EXTRACT(YEAR FROM earlier) AS y, COUNT(*) AS n FROM t WHERE earlier IS NOT NULL GROUP BY EXTRACT(YEAR FROM earlier) ORDER BY y").share(), False)
    assert_equal(months.plain_text(0, 0) + " " + months.plain_text(0, 1) + " " + months.plain_text(0, 2), "1959 1960 1969")


struct Page(Movable):
    """An opened workbook: its sheet and what's on its page."""

    var s: Sheet
    var objects: List[SheetObject]
    var tiles: List[ReportTile]

    def __init__(out self) raises:
        var inv = Investigation()
        self.objects = List[SheetObject]()
        self.tiles = List[ReportTile]()
        var filter = ReportFilter(-1, 0)
        var tabs = List[String]()
        var canvas = List[Int]()
        self.s = open_investigation(OMX, inv, self.objects, self.tiles, filter, tabs, canvas, use_gpu=False)
        assert_equal(len(inv.missing_refs), 0, "its rows are there")

    def chart(self, k: Int) raises -> String:
        """What chart k says: its value and group, its condition, its labels and sums."""
        var o = self.objects[k].copy()
        compute(o, self.s)
        var out = self.s.name(o.value) + " by " + self.s.name(o.group)
        if o.num_op != 0:
            out += " where " + self.s.name(o.num_col)
        for i in range(len(o.labels)):
            out += " " + o.labels[i] + "=" + self.s.format_value(o.value, Int64(o.sums[i]), total=True)
        return out^

    def save(self) raises:
        save_investigation(OMX, self.s, Investigation(), self.objects, self.tiles)


def reopened() raises:
    """A workbook that points at its CSV, saved when its times were read as days: the formula over them isn't rebuilt, and
    the workbook says so; its rows, the other formulas and the chart on one of them are there."""
    var days = read(CSV, "id,ordered,shipped,robot\n1,2026-05-01,2026-05-04,a\n2,2026-05-01,2026-05-05,b\n")
    _ = days.formula("twice = id * 2")
    _ = days.formula("took = shipped - ordered")
    _ = days.formula("thrice = id * 3")
    assert_equal(days.display(5, 0), "3")
    var inv = Investigation()
    inv.ref_only = True
    inv.source_abs = CSV
    save_investigation(OMX, days, inv, [SheetObject.chart(6, 3, 0, 0), SheetObject.chart(5, 3, 0, 0)])
    var now = read(CSV, "id,ordered,shipped,robot\n1,2026-05-01 10:00:00,2026-05-04 10:00:00,a\n2,2026-05-01 10:00:00,2026-05-05 10:00:00,b\n")
    assert_equal(now.kind(1), TIMESTAMP)
    var p = Page()
    assert_equal(p.s.rows(), 2)
    assert_equal(p.s.columns(), 6)
    assert_equal(p.s.name(5) + " " + p.s.display(4, 1) + " " + p.s.display(5, 1), "thrice 4 6")
    var said = p.s.waiting_words()
    assert_true("took" in said and "`shipped` is a date and time" in said and "thrice" not in said and "1 chart" in said, "says: " + said)
    assert_equal(len(p.objects), 1)
    assert_equal(p.chart(0), "thrice by robot a=3 b=6", "its column had another number in the file")
    # one whose rows are inside it opens too, with nothing to say
    var whole = read(CSV, "id,ordered\n1,2026-05-01 10:00:00\n")
    save_investigation(OMX, whole, Investigation(), [])
    assert_equal(open_omx(OMX, False).waiting_words(), "")


def older_workbook(path: String) raises:
    """A workbook an earlier version made: its rows inside, a formula over times (it took one), one that reads that, and one that
    has nothing to do with it; charts and tiles on each, and charts with a condition on each."""
    var s = read(CSV, "region,started,ended,revenue,cost\n"
                      "north,2026-05-01 10:00:00,2026-05-01 10:00:40,500.00,100.00\n"
                      "north,2026-05-01 10:00:00,2026-05-01 10:00:50,120.00,100.00\n"
                      "south,2026-05-01 10:00:00,2026-05-01 10:01:30,300.00,150.00\n")
    _ = s.frame.formula("secs = (ended - started) // 1000000000")  # (what that version asked its engine)
    _ = s.frame.formula("mins = secs * 60")
    _ = s.formula("margin = revenue - cost")
    var money = ColumnFormat(CURRENCY, 2, True, False, "$")
    s.set_format(7, money)
    s.set_format(5, money)
    s.set_column_style(7, BOLD)
    s.set_cell_style(5, 1, BOLD)
    s.set_cell_style(7, 2, ITALIC)
    var over = SheetObject.chart(3, 0, 10, 20)  # (revenue by region, where margin is over 100)
    over.num_col = 7
    over.num_op = NUM_OVER
    over.num_lo = 10000
    over.num_hi = 10000
    var slow = over.copy()  # (the same where secs is over 45)
    slow.num_col = 5
    slow.num_lo = 45
    slow.num_hi = 45
    slow.x = 77
    var tile = new_tile(TILE_CHART, 3, 0)
    tile.chart = slow.copy()
    save_investigation(path, s, Investigation(), [over^, slow^, SheetObject.chart(5, 0, 0, 0), SheetObject.chart(7, 0, 0, 0)],
                       [new_tile(TILE_SUM, 7, 0), new_tile(TILE_SUM, 6, 0), tile^])


def nothing_lost() raises:
    """older_workbook() opened, changed, saved and opened again: what can be shown is right, what can't is said, never
    shown without its condition, and still in the file, its numbers those it has there."""
    older_workbook(OMX)
    for turn in range(3):  # (opened, then changed, saved and opened again, twice)
        var p = Page()
        var said = p.s.waiting_words()
        assert_equal(p.s.columns(), 6 + turn, "margin, and what was added")
        assert_equal(p.s.name(5) + " " + p.s.frame.formula_text(5) + " " + p.s.display(5, 0), "margin margin = revenue - cost $400.00")
        assert_true(p.s.column_style(5).bits == BOLD and p.s.cell_styles.get(2 * STYLE_COLS + 5).or_else(0) == ITALIC, "margin's look")
        assert_true("secs, mins" in said and "4 charts and tiles" in said and "margin" not in said, "says: " + said)
        assert_equal(len(p.objects), 2, "charts")
        assert_equal(p.chart(0), "revenue by region where margin north=500.00 south=300.00")
        assert_equal(p.chart(1), "margin by region north=$420.00 south=$150.00")
        assert_equal(len(p.tiles), 1)
        assert_equal(p.s.name(p.tiles[0].col), "margin")
        ref w = p.s.waiting
        assert_equal(w.formulas[0].text + " / " + w.formulas[1].text, "secs = (ended - started) // 1000000000 / mins = secs * 60")
        assert_true(w.formulas[0].format.style == CURRENCY and len(w.formulas[0].cells) == 1 and w.formulas[0].cells[0][0] == 1, "secs' look")
        assert_equal(len(w.objects), 2)
        assert_equal(len(w.tiles), 2)
        assert_true('"x":77' in w.objects[0].body, w.objects[0].body)
        _ = p.s.formula("extra" + String(turn) + " = revenue * 2")
        p.save()
    # the version that took it opens this file as it was: every formula has its place, and what's saved names them by it
    var j = Json()
    var table = Table()
    j = read_meta(OMX, table)
    var names = List[String]()
    for c in ["region", "started", "ended", "revenue", "cost"]:
        names.append(c)
    var formulas = j.get(0, "formulas")
    for k in range(j.size(formulas)):
        names.append(String(j.text(j.get(j.at(formulas, k), "text")).split(" =")[0]))
    var objects = j.get(0, "objects")
    var seen = List[String]()
    for k in range(j.size(objects)):
        var o = j.at(objects, k)
        var only = j.number(j.get(o, "num_col"), -1)
        seen.append(names[j.number(j.get(o, "value"))] + ("" if only < 0 else " where " + names[only]))
    assert_equal(", ".join(seen), "revenue where margin, margin, revenue where secs, secs")
    # its name taken by a formula of now: the old one is let go, and the chart that asks for it has the new one
    var p = Page()
    var said = p.s.waiting_words()
    _ = p.s.formula("secs = cost // 10")
    var now = p.s.waiting_words()
    assert_true("not rebuilt: mins. What it reads is here now" in now and "4 charts and tiles" in now, "says: " + now)
    assert_true(p.s.undo() and p.s.index("secs") < 0, "a formula of now is undone: the old one waits again")
    assert_equal(p.s.waiting_words(), said)
    _ = p.s.formula("secs = cost // 10")
    p.save()
    var q = Page()
    assert_true(q.s.waiting_words() == "" and q.s.index("mins") >= 0, "nothing waits: " + q.s.waiting_words())
    assert_equal(len(q.objects), 4)
    assert_equal(len(q.tiles), 3)


def waiting_alone(path: String) raises:
    """older_workbook() without the charts and tiles this version can show: margin is read only by a chart that waits for secs."""
    older_workbook(OMX)
    var p = Page()
    for i in range(len(p.s.waiting.objects[0].columns)):
        if p.s.waiting.objects[0].columns[i][0] == "value":
            p.s.waiting.objects[0].columns[i] = ("value", 5, "margin")
    save_investigation(path, p.s, Investigation(), [], [])


def undone() raises:
    """Undo right after opening: the formula column a waiting chart reads stays, and that's said; what the message says the file
    keeps is in it."""
    waiting_alone(OMX)
    var p = Page()
    assert_equal(len(p.objects) + len(p.tiles), 0)
    var said = p.s.waiting_words()
    assert_true("secs, mins" in said and "4 charts and tiles" in said, "says: " + said)
    assert_equal(p.s.undo_drops(), 5)
    assert_equal(p.s.waits_for(5), "a chart that isn't shown")
    assert_false(p.s.undo(), "margin stays")
    assert_equal(p.s.name(p.s.columns() - 1), "margin")
    _ = p.s.formula("extra = revenue * 2")  # (one of now, which nothing waiting reads)
    assert_true(p.s.undo() and p.s.index("extra") < 0)
    p.save()
    var q = Page()
    assert_equal(q.s.waiting_words(), said)
    assert_equal(len(q.s.waiting.objects) + len(q.s.waiting.tiles), 4)
    # a formula that waits keeps the one it reads too
    q.s.waiting.objects = []
    q.s.waiting.tiles = []
    q.s.waiting.formulas[1].text = "mins = secs * margin"
    assert_equal(q.s.waits_for(5), "the formula column mins, which isn't rebuilt,")
    assert_false(q.s.undo())


def names_of_functions() raises:
    """A time column called min or max: a formula's min() and max() are the functions, never that column."""
    var s = read(CSV, "min,max,a,b\n2026-05-01 10:00:00,2026-05-04 10:00:00,1,2\n")
    assert_equal(s.kind(1), TIMESTAMP)
    var c = s.formula("peak = max(a, b) - min(a, b)")
    assert_equal(s.display(c, 0), "1")


def last_event() raises:
    """The last "off" event of a recording on the time link's clock: the video's own time, whatever the log's clock is; an
    event before the clock's zero is one too; none is said by the row."""
    var log = read(LOG, "run,time,t,gripper\n"
                        "a,2026-05-01 09:05:00,100,close\n"
                        "a,2026-05-01 09:05:12,112,open\n"
                        "a,2026-05-01 09:05:20,120,\n"
                        "b,1969-12-31 23:59:50,5,open\n"
                        "b,1969-12-31 23:59:58,6,\n"
                        "c,2026-05-01 09:05:00,7,\n")
    var ix = build_key_index(log, "run")
    var m = last_off_mark(log, "run", "a", ix, "time", -1777626300.0)
    assert_true(abs(m[0] - 12.0) < 1e-5 and m[1] == 1 and abs(m[2] - 20.0) < 1e-5, "12 s into the video, not " + String(m[0]))
    var n = last_off_mark(log, "run", "a", ix, "t", -100.0)
    assert_true(abs(n[0] - 12.0) < 1e-9 and n[1] == 1, "its link's own column: " + String(n[0]))
    var early = last_off_mark(log, "run", "b", ix, "time")
    assert_true(early[1] == 3 and abs(early[0] + 10.0) < 1e-9, "before 1970: row " + String(early[1]))
    assert_equal(last_off_mark(log, "run", "c", ix, "time")[1], -1, "no event")


def track_on_its_link() raises:
    """A log with a time link to its video runs on that link's clock, as its lane does; one whose offset isn't set, or with no
    link, counts from its first row."""
    var log = read(LOG, "time,t,lat,lon\n2026-05-01 09:05:00,100,1.5,2.5\n2026-05-01 09:05:10,110,1.6,2.6\n")
    assert_equal(log.kind(1), INT)
    var t = track_series(log, "time", -1777626310.0).times.copy()
    assert_true(abs(t[0] + 10.0) < 1e-5 and abs(t[1]) < 1e-5, "the video began at the second row: " + String(t[0]))
    assert_true(abs(track_series(log, "time").times[0]) < 1e-5, "no link: from its first row")
    assert_true(abs(track_series(log, "time", 0.0).times[1] - 10.0) < 1e-5, "a link with no offset yet: from its first row")
    assert_equal(track_series(log, "t", -100.0).times[1], 10.0, "the link's own column")
    var cards = TrackCards(4200, 250, 2)
    var k = cards.add("log", track_series(log), "/v/run.mp4", 0, 0, 900, 400)
    cards.cards[k].retime(track_series(log, "time", -1777626310.0), "time")
    assert_true(abs(cards.cards[k].series.at("lat", 0.0) - 1.6) < 1e-5, "at 0:00 it is on its second row")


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
    if len(argv()) > 2 and String(argv()[1]) == "older":  # (tests/test_waiting_app.py opens it in the app)
        older_workbook(String(argv()[2]))
        return
    if len(argv()) > 2 and String(argv()[1]) == "alone":
        waiting_alone(String(argv()[2]))
        return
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
        early_seconds()
    except e:
        bad.append("seconds before 1970: " + String(e))
    try:
        reopened()
    except e:
        bad.append("a reopened workbook: " + String(e))
    try:
        nothing_lost()
    except e:
        bad.append("a workbook saved again: " + String(e))
    try:
        undone()
    except e:
        bad.append("undo in a workbook with something waiting: " + String(e))
    try:
        names_of_functions()
    except e:
        bad.append("min and max: " + String(e))
    try:
        last_event()
    except e:
        bad.append("a pack's last event: " + String(e))
    try:
        track_on_its_link()
    except e:
        bad.append("a track on its link: " + String(e))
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
        raise Error(String(len(bad)) + " of 11 parts are wrong")
    print("MOMENTS TESTS PASSED")
