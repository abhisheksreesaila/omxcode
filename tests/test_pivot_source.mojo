# A pivot's size and cut-off (a table card's is capped, the sheet's own draws everything), its limit on cells, and the
# stamp that tells a table card was replaced (omxplorer's card pivots):
#   scripts/mxbuild.sh tests/test_pivot_source.mojo -o build/test_pivot_source && build/test_pivot_source
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns

from mojoui.view import View, TEXT
from mojoui.sheet import Sheet
from mojoui.csvio import read_table
from mojoui.sheetpage import SheetObject, compute, pivot_view, pivot_height, pivot_shown, pivot_too_big, number_columns, text_columns, HEADER_H, PIVOT_ROW_H, PIVOT_MOST_ROWS, PIVOT_MOST_CELLS
from mojoui.tablecard import TableCards
from mojoui.sheetjobs import ChartQueue
from mojoui.text import Font
from themes.liquid import liquid_palette


def texts(v: View) -> List[String]:
    var out = List[String]()
    for node in v.nodes:
        if node.kind == TEXT:
            out.append(node.text)
    return out^


def sheet_of(path: String, text: String) raises -> Sheet:
    with open(path, "w") as f:
        f.write(text)
    return Sheet(read_table(path).table, False)


def main() raises:
    # ---- 13 labs, a card's pivot and the sheet's own: a card tall enough shows every row and the totals ----
    var labs: List[String] = ["AUTOLab", "CLVR", "GuptaLab", "ILIAD", "IPRL", "IRIS", "PennPAL", "RAD", "RAIL", "REAL", "RPL", "TRI", "WEIRD"]
    var csv = String("lab,outcome,n\n")
    for lab in labs:
        csv += lab + ",success,1\n" + lab + ",failure,1\n"
    var sheet = sheet_of("build/test_pivot_labs.csv", csv)
    var sources: List[String] = ["", "fleet"]
    for source in sources:
        var obj = SheetObject.pivot(number_columns(sheet)[0], text_columns(sheet)[0], text_columns(sheet)[1], 0, 0, 1300, 340)
        obj.source = source
        compute(obj, sheet)
        var h = pivot_height(obj)
        assert_true(h - HEADER_H - 24 >= (13 + 2) * PIVOT_ROW_H, "room for the header, 13 labs and the totals: " + String(h))
        assert_true(h < 500, "and no taller than it needs: " + String(h))
        var shown = texts(pivot_view(obj, sheet, h - HEADER_H - 24))
        for lab in labs:
            assert_true(lab in shown, lab + " is in the pivot")

    # ---- thousands of groups on a card: the first rows are drawn, the totals are over all, and it says so ----
    var big = String("run,outcome,n\n")
    for i in range(1000):
        big += "r" + String(i) + "," + ("success" if i % 2 else "failure") + ",1\n"
    var many = sheet_of("build/test_pivot_many.csv", big)
    var wide = SheetObject.pivot(number_columns(many)[0], many.index("run"), many.index("outcome"), 0, 0, 640, 340)
    wide.source = "many"
    compute(wide, many)
    assert_equal(pivot_shown(wide)[0], PIVOT_MOST_ROWS)
    var cut = texts(pivot_view(wide, many, 300))
    assert_true("Showing 200 of 1,000 rows. Totals are over all of them." in cut, "the cut is said")
    assert_true("1,000" in cut, "the grand total counts every row")
    assert_true("r999" not in cut)

    # ---- the sheet's own table's pivot draws every row, as before ----
    var own = SheetObject.pivot(number_columns(many)[0], many.index("run"), many.index("outcome"), 0, 0, 640, 340)
    compute(own, many)
    assert_equal(pivot_shown(own)[0], 1000)
    assert_true(pivot_height(own) > 1000 * PIVOT_ROW_H)
    var all_rows = texts(pivot_view(own, many, 300))
    assert_true("r999" in all_rows and "r200" in all_rows, "every row is there")
    for line in all_rows:
        assert_true("Showing" not in line, "nothing is left out: " + line)

    # ---- more columns than a card holds (a card's pivot), and all of them on the sheet's own ----
    var across = SheetObject.pivot(number_columns(many)[0], many.index("outcome"), many.index("run"), 0, 0, 640, 340)
    compute(across, many)
    assert_equal(pivot_shown(across)[1], 1000, "the sheet's own: every column")
    var every = texts(pivot_view(across, many, 300))
    assert_true("r999" in every)
    across.source = "many"
    assert_equal(pivot_shown(across)[1], 5, "a 640 pt card: (640 - 200) / 76 columns")
    var some = texts(pivot_view(across, many, 300))
    assert_true("r999" not in some)
    assert_true("Showing 5 of 1,000 columns (widen the card). Totals are over all of them." in some, "the columns cut is said")

    # ---- two columns of many values: refused before anything is allocated, and the pivot keeps what it had ----
    var square = String("a,b,n\n")
    for i in range(1100):
        square += "a" + String(i) + ",b" + String(i) + ",1\n"
    var huge = sheet_of("build/test_pivot_square.csv", square)
    assert_true(1100 * 1100 > PIVOT_MOST_CELLS)
    var kept = SheetObject.pivot(number_columns(huge)[0], huge.index("a"), -1, 0, 0, 640, 340)
    assert_equal(pivot_too_big(kept, huge), "")
    compute(kept, huge)
    kept.across = huge.index("b")
    assert_true("1,100 a values × 1,100 b values is more than a pivot's 1,000,000 cells" in pivot_too_big(kept, huge), pivot_too_big(kept, huge))
    var refused = False
    try:
        compute(kept, huge)
    except e:
        refused = "group the table with a query first" in String(e)
    assert_true(refused, "compute refuses, saying what to do")
    assert_equal(len(kept.labels), 1100, "the numbers it had are untouched")
    assert_equal(len(kept.sums), 1100)

    # ---- a pivot that reads another table now: what was still being computed for it never lands ----
    var queue = ChartQueue()
    var first_spec = SheetObject.pivot(number_columns(many)[0], many.index("run"), -1, 0, 0, 640, 340)
    var second_spec = SheetObject.pivot(number_columns(many)[0], many.index("outcome"), -1, 0, 0, 640, 340)
    queue.ask(0, first_spec, many)
    queue.ask(1, second_spec, many)  # (one job at a time: this one waits)
    assert_equal(queue.wanted(0).value().group, first_spec.group)
    assert_equal(queue.wanted(1).value().group, second_spec.group)
    queue.drop(0, many)
    assert_true(not queue.wanted(0), "dropped: nothing on the way")
    var landed = List[Int]()
    var t0 = perf_counter_ns()
    while queue.busy():
        var got = queue.poll(many)
        if got:
            landed.append(got.value()[0])
        assert_true(perf_counter_ns() - t0 < 30_000_000_000, "the queue never settled")
    assert_equal(len(landed), 1, "only the other one lands")
    assert_equal(landed[0], 1)

    # ---- a table card's stamp: replaced under the same name, a new one; named() is the exact name ----
    var font = Font()
    var pal = liquid_palette()
    var cards = TableCards(msg_base=4100, canvas_base=230)
    var k = cards.add("Sample", sheet_of("build/test_pivot_a.csv", "a,n\nx,1\ny,2\n"), 0, 0, 400, 300, font, pal)
    var first = cards.cards[k].stamp
    assert_true(first > 0)
    k = cards.add("Sample", sheet_of("build/test_pivot_b.csv", "a,n\nz,3\nw,4\n"), 0, 0, 400, 300, font, pal)
    assert_true(cards.cards[k].stamp > first, "the replaced card has a new stamp")
    assert_equal(cards.named("Sample"), k)
    assert_equal(cards.named("sample"), -1, "named() isn't the SQL name")
    print("pivot_source: ok")
