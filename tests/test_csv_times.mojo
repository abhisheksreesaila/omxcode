# A date with a time in a CSV file. The engine before omxcore 1.0.2 read `2026-05-01 09:05:00` as the date alone, without an
# error: hours were 0, a GROUP BY and a comparison used whole days. Here every door a time goes through: the import, the
# grid's text, SQL, sorting, editing, charts by month, the workbook file, the CSV written back, a log's clock.
#   scripts/mxbuild.sh tests/test_csv_times.mojo -o build/test_csv_times && build/test_csv_times
from std.testing import assert_equal, assert_true, assert_false
from omxcore import Catalog
from mojoui.csvio import read_csv, kind_name, cell_text
from mojoui.json import Json
from mojoui.numformat import ColumnFormat, DATE_LONG, DATE_MONTH
from mojoui.omxfile import (save_omx, open_omx, save_investigation, open_investigation, serialize_inline_table, deserialize_inline_table, read_spec,
                            Investigation)
from mojoui.reportpage import ReportTile, ReportFilter
from mojoui.sheet import Sheet, DATE, TEXT, TIMESTAMP
from mojoui.sheetpage import (SheetObject, compute, chart_text, chart_choices, date_columns, shape_of, total_of, SLOT_GROUP, COMBINE_COUNT,
                              ORDER_TABLE, PART_MONTH, PART_QUARTER, PART_WEEKDAY)
from mojoui.tablecard import add_sheet, query_table
from mojoui.trackcard import series_from_sheet, time_column

comptime CSV = "build/test_csv_times.csv"
comptime BACK = "build/test_csv_times_back.csv"
comptime LATE = "build/test_csv_times_late.csv"
comptime LOG = "build/test_csv_times_log.csv"
comptime OMX = "build/test_csv_times.omx"
comptime ROWS = 7
comptime FILE = ("id,at,zoned,day,amount\n"
                 "1,2026-05-01 09:05:00,2026-05-01T09:05:00Z,2026-05-01,10\n"
                 "2,2026-05-01 14:30:15,2026-05-01T23:30:00-05:00,2026-05-01,20\n"
                 "3,2026-05-01 09:05:00,2026-05-02T01:00:00+02:00,2026-05-02,30\n"
                 "4,,,,40\n"
                 "5,2026-05-02 00:00:00,2026-05-02T00:00:00Z,2026-05-03,50\n"
                 "6,1969-12-31 23:59:59.25,1969-12-31T23:59:59Z,1969-12-31,60\n"
                 "7,2026-04-30 23:59:59,2026-04-30T23:59:59Z,2026-04-30,70\n")


def answer(sheet: Sheet, text: String) raises -> String:
    """A query's cells as the grid shows them: "a|b;c|d;"."""
    var catalog = Catalog()
    add_sheet(catalog, "t", sheet.frame)
    var s = Sheet(query_table(catalog, text).share(), False)
    var out = String("")
    for r in range(s.rows()):
        for c in range(s.columns()):
            out += ("|" if c > 0 else "") + s.display(c, r)
        out += ";"
    return out


def column(s: Sheet, c: Int) -> String:
    var out = String("")
    for r in range(s.rows()):
        out += s.display(c, r) + ";"
    return out


def by(sheet: Sheet, group: Int, part: Int) raises -> String:
    var o = SheetObject.chart(4, group, 0, 0)
    o.combine = COMBINE_COUNT
    o.order = ORDER_TABLE
    o.part = part
    compute(o, sheet)
    var lines = chart_text(o, sheet).split("\n")
    var out = String("")
    for k in range(1, len(lines)):
        if not String(lines[k]).endswith("\t0"):  # (56 years of empty months between the first row and the others)
            out += String(lines[k]) + ";"
    return out


comptime AT = "2026-05-01 09:05:00;2026-05-01 14:30:15;2026-05-01 09:05:00;;2026-05-02 00:00:00;1969-12-31 23:59:59.25;2026-04-30 23:59:59;"
comptime ZONED = "2026-05-01 09:05:00Z;2026-05-02 04:30:00Z;2026-05-01 23:00:00Z;;2026-05-02 00:00:00Z;1969-12-31 23:59:59Z;2026-04-30 23:59:59Z;"
comptime DAYS = "2026-05-01;2026-05-01;2026-05-02;;2026-05-03;1969-12-31;2026-04-30;"


def is_as_read(s: Sheet, what: String) raises:
    assert_equal(s.rows(), ROWS, what)
    assert_equal(s.kind(1), TIMESTAMP, what)
    assert_equal(s.kind(3), DATE, what)
    assert_equal(column(s, 1), AT, what)
    assert_equal(column(s, 2), ZONED, what)
    assert_equal(column(s, 3), DAYS, what)


def main() raises:
    with open(CSV, "w") as f:
        f.write(FILE)
    var imp = read_csv(CSV)
    var s = Sheet(imp.table, False)

    # ---- the import and the grid ----
    is_as_read(s, "read")
    assert_equal(kind_name(imp.columns[1].kind), "Date and time")
    assert_equal(kind_name(imp.columns[3].kind), "Date")
    assert_equal(cell_text(s.frame.bake(), 1, 0), "2026-05-01 09:05:00")
    assert_equal(cell_text(s.frame.bake(), 2, 1), "2026-05-02 04:30:00Z")
    assert_equal(s.grid_badge(1), "time")
    assert_equal(s.grid_badge(3), "date")
    assert_true(s.grid_type_width(1) > s.grid_type_width(3), "a time needs more room than a date")
    assert_false(s.grid_numeric(1), "a time isn't a number")

    # ---- SQL: hours, groups, a comparison inside one day, an answer that is a time ----
    assert_equal(answer(s, "SELECT id, hour(at) AS h, EXTRACT(MINUTE FROM at) AS m FROM t WHERE id < 4 ORDER BY id"), "1|9|5;2|14|30;3|9|5;")
    assert_equal(answer(s, "SELECT at, COUNT(*) AS n FROM t WHERE at >= TIMESTAMP '2026-05-01 00:00:00' GROUP BY at ORDER BY at"),
                 "2026-05-01 09:05:00|2;2026-05-01 14:30:15|1;2026-05-02 00:00:00|1;")
    assert_equal(answer(s, "SELECT id FROM t WHERE at >= TIMESTAMP '2026-05-01 12:00:00' AND at < TIMESTAMP '2026-05-02 00:00:00'"), "2;")
    assert_equal(answer(s, "SELECT MIN(at) AS a, MAX(at) AS b FROM t"), "1969-12-31 23:59:59.25|2026-05-02 00:00:00;")
    assert_equal(answer(s, "SELECT id FROM t WHERE day = DATE '2026-05-01' ORDER BY id"), "1;2;")

    # ---- sorted, selected, its shape in the header: no sum of times on the way ----
    var order = String("")
    for r in s.permutation(1):
        if not s.is_null(1, r):
            order += String(r + 1)
    assert_equal(order, "671325")
    var totals = s.totals(1)
    assert_equal(totals.sums[0], 0)  # (the sum of six moments is no moment, and it doesn't fit 64 bits)
    assert_equal(totals.counts[0], ROWS)
    assert_equal(totals.present[0], ROWS - 1)
    assert_equal(s.distinct(1), 5)
    assert_equal(len(shape_of(s, 1)), 16)

    # ---- an edit, taken back; words that are no time are refused ----
    s.set_text(1, 3, "2026-05-03 07:08:09")
    assert_equal(s.display(1, 3), "2026-05-03 07:08:09")
    _ = s.undo()
    var raised = False
    try:
        s.set_text(1, 3, "soon")
    except:
        raised = True
    assert_true(raised, "'soon' was taken for a time")
    is_as_read(s, "undone")

    # ---- formats: the day of it, as for a date ----
    s.set_format(1, ColumnFormat(DATE_LONG, -1, True, False, "$"))
    assert_equal(s.display(1, 1), "1 May 2026")
    assert_equal(s.display(1, 5), "31 Dec 1969")  # (before 1970: the day it fell on, not the next)
    s.set_format(1, ColumnFormat(DATE_MONTH, -1, True, False, "$"))
    assert_equal(s.display(1, 6), "Apr 2026")
    assert_equal(s.plain_text(1, 1), "2026-05-01 14:30:15")  # (typed, it stays whole)
    s.set_format(1, ColumnFormat.auto())

    # ---- charts by its month, quarter, weekday ----
    assert_equal(len(date_columns(s)), 3)
    assert_equal(by(s, 1, PART_MONTH), "Dec 1969\t1;Apr 2026\t1;May 2026\t4;(blank)\t1;")
    assert_equal(by(s, 1, PART_QUARTER), "Q4 1969\t1;Q2 2026\t5;(blank)\t1;")
    assert_equal(by(s, 1, PART_WEEKDAY), "Wed\t1;Thu\t1;Fri\t3;Sat\t1;(blank)\t1;")
    assert_equal(by(s, 3, PART_WEEKDAY), "Wed\t1;Thu\t1;Fri\t2;Sat\t1;Sun\t1;(blank)\t1;")
    assert_true("month of at" in chart_choices(SheetObject.chart(4, 1, 0, 0), s, SLOT_GROUP), "a chart offers the month of a time")
    var o = SheetObject.chart(4, 1, 0, 0)
    read_spec(Json.parse('{"part": 2}'), 0, o, s)
    assert_equal(o.part, PART_QUARTER)

    # ---- written as CSV and read again ----
    s.write_csv(BACK)
    is_as_read(Sheet(read_csv(BACK).table, False), "CSV written and read")

    # ---- the workbook: its table, a small table inside it, one that points at its file ----
    save_omx(OMX, s)
    is_as_read(open_omx(OMX, False), "workbook")
    is_as_read(deserialize_inline_table(Json.parse(serialize_inline_table(s)), 0), "table inside a workbook")
    var inv = Investigation()
    inv.ref_only = True
    inv.source_abs = CSV
    var chart = SheetObject.chart(4, 1, 0, 0)
    chart.part = PART_MONTH
    save_investigation(OMX, s, inv, [chart.copy()])
    var stub = open_omx(OMX, False)
    assert_equal(stub.kind(1), TIMESTAMP)
    assert_equal(stub.kind(3), DATE)
    var back = Investigation()
    var objects = List[SheetObject]()
    var tiles = List[ReportTile]()
    var filter = ReportFilter(-1, 0)
    var tabs = List[String]()
    var canvas = List[Int]()
    is_as_read(open_investigation(OMX, back, objects, tiles, filter, tabs, canvas, use_gpu=False), "workbook that points at its CSV")
    assert_equal(len(objects), 1)
    assert_equal(objects[0].part, PART_MONTH)

    # ---- a log whose clock is such a column: seconds between its rows ----
    with open(LOG, "w") as f:
        f.write("time,lat,lon\n2026-05-01 09:05:00,1.5,2.5\n2026-05-01 09:05:00.5,1.6,2.6\n2026-05-01 09:06:00,1.7,2.7\n")
    var log = Sheet(read_csv(LOG).table, False)
    assert_equal(time_column(log, "time"), 0)
    var ts = series_from_sheet(log)
    assert_true(abs(ts.times[1] - ts.times[0] - 0.5) < 1e-5 and abs(ts.times[2] - ts.times[0] - 60.0) < 1e-5, "seconds between the rows")

    # ---- the first time after 100,000 rows of dates: the whole column becomes one of times ----
    var text = String("n,at,day\n")
    for i in range(100_500):
        text += String(i) + ",2026-05-0" + String(i % 9 + 1) + ",2026-05-0" + String(i % 9 + 1) + "\n"
    text += "100500,2026-05-01 09:05:00,2026-05-01\n"
    with open(LATE, "w") as f:
        f.write(text)
    var late = Sheet(read_csv(LATE).table, False)
    assert_equal(late.kind(1), TIMESTAMP)
    assert_equal(late.kind(2), DATE)
    assert_equal(late.display(1, 0), "2026-05-01 00:00:00")
    assert_equal(late.display(1, 100_500), "2026-05-01 09:05:00")
    assert_equal(answer(late, "SELECT hour(at) AS h, COUNT(*) AS n FROM t GROUP BY hour(at) ORDER BY h"), "0|100500;9|1;")
    print("CSV TIMES TESTS PASSED")
