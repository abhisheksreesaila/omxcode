# A sheet pivot's size and cut-off, and the stamp that tells a table card was replaced (omxplorer's card pivots):
#   scripts/mxbuild.sh tests/test_pivot_source.mojo -o build/test_pivot_source && build/test_pivot_source
from std.testing import assert_equal, assert_true

from mojoui.view import View, TEXT
from mojoui.sheet import Sheet
from mojoui.csvio import read_table
from mojoui.sheetpage import SheetObject, compute, pivot_view, pivot_height, pivot_shown, number_columns, text_columns, HEADER_H, PIVOT_ROW_H, PIVOT_MOST_ROWS
from mojoui.tablecard import TableCards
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
    # ---- 13 labs: a card tall enough shows every row and the totals ----
    var labs: List[String] = ["AUTOLab", "CLVR", "GuptaLab", "ILIAD", "IPRL", "IRIS", "PennPAL", "RAD", "RAIL", "REAL", "RPL", "TRI", "WEIRD"]
    var csv = String("lab,outcome,n\n")
    for lab in labs:
        csv += lab + ",success,1\n" + lab + ",failure,1\n"
    var sheet = sheet_of("build/test_pivot_labs.csv", csv)
    var obj = SheetObject.pivot(number_columns(sheet)[0], text_columns(sheet)[0], text_columns(sheet)[1], 0, 0, 1300, 340)
    compute(obj, sheet)
    var h = pivot_height(obj)
    assert_true(h - HEADER_H - 24 >= (13 + 2) * PIVOT_ROW_H, "room for the header, 13 labs and the totals: " + String(h))
    assert_true(h < 500, "and no taller than it needs: " + String(h))
    var shown = texts(pivot_view(obj, sheet, h - HEADER_H - 24))
    for lab in labs:
        assert_true(lab in shown, lab + " is in the pivot")

    # ---- thousands of groups: the first rows are drawn, the totals are over all, and it says so ----
    var big = String("run,outcome,n\n")
    for i in range(1000):
        big += "r" + String(i) + "," + ("success" if i % 2 else "failure") + ",1\n"
    var many = sheet_of("build/test_pivot_many.csv", big)
    var wide = SheetObject.pivot(number_columns(many)[0], many.index("run"), many.index("outcome"), 0, 0, 640, 340)
    compute(wide, many)
    assert_equal(pivot_shown(wide)[0], PIVOT_MOST_ROWS)
    var cut = texts(pivot_view(wide, many, 300))
    assert_true("Showing 200 of 1,000 rows. Totals are over all of them." in cut, "the cut is said")
    assert_true("1,000" in cut, "the grand total counts every row")
    assert_true("r999" not in cut)

    # ---- more columns than the card holds ----
    var across = SheetObject.pivot(number_columns(many)[0], many.index("outcome"), many.index("run"), 0, 0, 640, 340)
    compute(across, many)
    assert_equal(pivot_shown(across)[1], 4, "a 640 pt card: (640 - 200) / 90 columns")
    assert_true("Showing 4 of 1,000 columns (widen the card). Totals are over all of them." in texts(pivot_view(across, many, 300)) or
                "Showing 2 of 2 rows, 4 of 1,000 columns (widen the card). Totals are over all of them." in texts(pivot_view(across, many, 300)), "the columns cut is said")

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
