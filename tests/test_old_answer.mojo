# A table card whose question was asked again and failed (TableCards.keeps_old): it still shows the answer before, says so in
# plain words and offers no Export; the next answer clears it, and a saved workbook keeps it.
#   scripts/mxbuild.sh tests/test_old_answer.mojo -o build/test_old_answer && build/test_old_answer
from std.os import makedirs
from std.testing import assert_equal, assert_true
from omxcore import Table, INT
from mojoui import View, Event
from mojoui.omxfile import Investigation, SavedTableRef, save_investigation, open_investigation, serialize_inline_table
from mojoui.sheet import Sheet
from mojoui.reportpage import ReportTile, ReportFilter
from mojoui.sheetpage import SheetObject
from mojoui.tablecard import TableCard, TableCards, TC_EXPORT
from mojoui.text import Font
from themes.liquid import liquid_palette


def shows(v: View, tag: String) -> String:
    """What the node tagged `tag` says ("-": there is none)."""
    for n in v.nodes:
        if n.name == tag:
            return n.text
    return "-"


def numbers(first: Int) raises -> Sheet:
    var t = Table.empty()
    var c = t.add_column("n", INT)
    for i in range(3):
        t.append(c, Int64(first + i))
    return Sheet(t^.share(), False)


def main() raises:
    var font = Font()
    var pal = liquid_palette()
    var cards = TableCards(msg_base=4100, canvas_base=230, most=4)
    var k = cards.add("Query 1", numbers(1), 0, 0, 640, 320, font, pal)
    assert_equal(shows(cards.view(k, 1), "old-answer"), "-")
    assert_equal(shows(cards.view(k, 1), "export-query-1"), "Export CSV")

    cards.keeps_old("Query 1")
    cards.keeps_old("no such card")
    assert_true(shows(cards.view(k, 1), "old-answer").find("question before").or_else(-1) >= 0)
    assert_equal(shows(cards.view(k, 1), "export-query-1"), "-")
    _ = cards.update(Event(4100 + TC_EXPORT, "", 0), font, pal, "docs")  # (a click drawn before the failure)
    assert_equal(cards.export_asked, -1)

    # a saved workbook says it again; one saved before this has no such word
    makedirs("build/old_answer", exist_ok=True)
    var inv = Investigation()
    for old in [True, False]:
        var t = SavedTableRef("Query 1", "", "", "SELECT nosuch", "a query", 0, 0, 640, 320, serialize_inline_table(cards.cards[k].sheet))
        t.old_answer = old
        inv.tables.append(t^)
    save_investigation("build/old_answer/w.omx", numbers(1), inv)
    var back = Investigation()
    var objects = List[SheetObject]()
    var tiles = List[ReportTile]()
    var filt = ReportFilter(-1, 0)
    var tabs = List[String]()
    var canvas = List[Int]()
    _ = open_investigation("build/old_answer/w.omx", back, objects, tiles, filt, tabs, canvas, "", False)
    assert_true(back.tables[0].old_answer and not back.tables[1].old_answer)

    # the next answer that works takes its place
    k = cards.adopt(TableCard("Query 1", numbers(7), 0, 0, 0, 640, 320, font, pal), 0, 0, 640, 320)
    assert_equal(shows(cards.view(k, 1), "old-answer"), "-")
    assert_equal(shows(cards.view(k, 1), "export-query-1"), "Export CSV")
    _ = cards.update(Event(4100 + TC_EXPORT, "", 0), font, pal, "docs")
    assert_equal(cards.export_asked, k)
    print("old answer: ok")
