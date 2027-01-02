# mojoui.chartask (goal 28 M2): phrases that edit a chart's spec, on a small table read from CSV (amount, qty,
# region, product, paid: true/false → Yes/No). Each phrase: the spec it leaves, what it understood, what it skipped.
#   scripts/mxbuild.sh tests/test_chartask.mojo -o build/test_chartask && build/test_chartask
from std.testing import assert_equal, assert_true
from mojoui.csvio import read_csv
from mojoui.sheet import Sheet
from mojoui.shared import make_dir
from mojoui.sheetpage import (SheetObject, slot_text, chart_sentence, COMBINE_SUM, COMBINE_AVERAGE, COMBINE_COUNT, ORDER_TABLE, ORDER_LARGEST,
                              ORDER_SMALLEST, ORDER_AZ, CHART_BAR, CHART_LINE, SLOT_TOP, SLOT_FILTER, SLOT_MARK, SLOT_ORDER)
from mojoui.chartask import ask, ask_reply, typed_amount, metres_or_millions, words_of


def sheet() raises -> Sheet:
    make_dir("build/test-chartask")
    var path = String("build/test-chartask/orders.csv")
    with open(path, "w") as f:
        f.write("amount,qty,region,product,paid,day\n12.50,3,North,Bolt,true,2025-01-15\n7.25,1,West,Nut,false,2025-02-03\n9.00,2,North,Gear,true,2025-02-20\n"
                + "4.75,5,South,Bolt,false,2025-04-01\n3.10,4,West,Gear,true,2025-06-30\n")
    return Sheet(read_csv(path).table)


def fresh() -> SheetObject:
    return SheetObject.chart(0, 2, 0, 0)  # sum of amount by region, in data order, every region, every row, bars


def said(phrase: String, s: Sheet) -> String:
    """The chart's sentence after the phrase, then what the field said."""
    var o = fresh()
    var r = ask(o, s, phrase)
    return chart_sentence(o, s) + " | " + ask_reply(r)


def check(phrase: String, s: Sheet, sentence: String) raises:
    var o = fresh()
    _ = ask(o, s, phrase)
    assert_equal(chart_sentence(o, s), sentence, "“" + phrase + "”")


@fieldwise_init
struct Typed(Copyable, Movable):
    var text: String
    var gives: String  # as the chart says it: "1,000.00"; "": not understood


def amounts() -> List[Typed]:
    """What a person may type for an amount, and the one number it is: for the Ask field ("over …") and the inspector's From
    and To alike. A wrong number is never right: what has two readings, or none, gives none."""
    return [
        # as in the US
        Typed("1000", "1,000.00"), Typed("1,000", "1,000.00"), Typed("1,000.50", "1,000.50"), Typed("12,345", "12,345.00"), Typed("1,234,567.89", "1,234,567.89"), Typed("2.5", "2.50"), Typed("$1,000", "1,000.00"),
        Typed("$ 1,000", "1,000.00"), Typed("0.125k", "125.00"), Typed("1234.50", "1,234.50"), Typed("007", "7.00"), Typed("0", "0.00"),
        # as in Europe
        Typed("2,50", "2.50"), Typed("2,5", "2.50"), Typed("1 000", "1,000.00"), Typed("1\u202f000,50", "1,000.50"), Typed("1\u00a0000", "1,000.00"), Typed("1.000,50", "1,000.50"), Typed("1.000.000", "1,000,000.00"), Typed("2,50 €", "2.50"), Typed("€ 2,50", "2.50"),
        Typed("1 000 €", "1,000.00"), Typed("10 000,5", "10,000.50"), Typed("0,5", "0.50"),
        # as in Switzerland and in India
        Typed("1'000", "1,000.00"), Typed("1’000.50", "1,000.50"), Typed("1'000'000", "1,000,000.00"), Typed("1,00,000", "100,000.00"), Typed("12,34,567.50", "1,234,567.50"), Typed("₹1,00,000", "100,000.00"), Typed("1,00,00,000", "10,000,000.00"),
        # a mark first
        Typed(".5", "0.50"), Typed("$.50", "0.50"), Typed(".125k", "125.00"), Typed(",5", "0.50"), Typed("-.5", "−0.50"), Typed("€ ,50", "0.50"),
        # with a unit, close or apart
        Typed("5k", "5,000.00"), Typed("5 k", "5,000.00"), Typed("1.5mn", "1,500,000.00"), Typed("2 mln", "2,000,000.00"), Typed("2 million", "2,000,000.00"), Typed("2 mio €", "2,000,000.00"), Typed("€ 2 million", "2,000,000.00"), Typed("50%", "0.50"), Typed("50 %", "0.50"), Typed("50 percent", "0.50"),
        Typed("50 per cent", "0.50"), Typed("3 thousand", "3,000.00"), Typed("2 lakh", "200,000.00"), Typed("1 crore", "10,000,000.00"), Typed("3bn", "3,000,000,000.00"), Typed("5k €", "5,000.00"), Typed("1 000 k", "1,000,000.00"),
        # a unit of measure written close: the number isn't taken apart, and "m" is metres or millions however it's written
        Typed("2 m", ""), Typed("2m", ""), Typed("1.5m", ""), Typed("$2m", ""), Typed("€ 2 m", ""), Typed("2 M", ""), Typed("5kg", ""), Typed("3s", ""), Typed("90deg", ""), Typed("2m/s", ""), Typed("2 m / s", ""), Typed("10cm", ""), Typed("5mm", ""), Typed("20°", ""),
        # below zero
        Typed("-5", "−5.00"), Typed("−5", "−5.00"), Typed("-$5", "−5.00"), Typed("$-5", "−5.00"), Typed("(1,234.50)", "−1,234.50"), Typed("($5)", "−5.00"), Typed("+5", "5.00"),
        # two readings, or none
        Typed("1.000", ""), Typed("12.345", ""), Typed("€1.000", ""), Typed("1 00", ""), Typed("1 0000", ""), Typed("1,0000", ""), Typed("1.000.00", ""), Typed("1,000,50", ""), Typed("1,00,00", ""), Typed("1,000,00,000", ""), Typed("2€50", ""), Typed("1.5.2", ""), Typed("1.000k", ""),
        Typed(",500", ""), Typed("1, 000", ""), Typed("5 100,000", ""), Typed("1 ,000", ""), Typed("1,000 500", ""), Typed("2025 100", ""), Typed("5-10", ""), Typed("5 - 10", ""), Typed("5–10", ""), Typed("5 to 10", ""), Typed("10 -5", ""), Typed("1/2", ""), Typed("1 / 2", ""), Typed("2 x 3", ""),
        Typed("2 dozen", ""), Typed("50 cents", ""), Typed("50c", ""), Typed("5 b", ""), Typed("2 trillion", ""), Typed("5k million", ""), Typed("2 hundred thousand", ""), Typed("2 and a half", ""), Typed("2½", ""), Typed("2 ½", ""), Typed("5 bp", ""), Typed("5 ‰", ""), Typed("1e6", ""),
        Typed("2.505", ""), Typed("0.001", ""), Typed("five", ""), Typed("$", ""), Typed("-", ""), Typed("--5", ""), Typed("(-5)", ""), Typed("5)", ""), Typed("%", ""), Typed("k", ""), Typed(".", ""), Typed("٥", ""), Typed("2024-01-01", ""), Typed("10:30", "")]


def main() raises:
    var s = sheet()
    for a in amounts():
        var o = fresh()
        var r = ask(o, s, "over " + a.text)
        assert_equal(slot_text(o, s, SLOT_FILTER), "amount over " + a.gives if a.gives != "" else "every row", "“over " + a.text + "”")
        assert_equal("over" in r.skipped, a.gives == "", "“over " + a.text + "” says what it couldn't read")
        var field = typed_amount(a.text, s, 0)
        assert_equal(s.format_value(0, Int64(field.value()), total=True) if field else String(""), a.gives, "“" + a.text + "” in the inspector's field")
    # … in a phrase: what goes on after it isn't its, and a second number is
    var phrases: List[Typed] = [Typed("over 1,000 90th percentile", "amount over 1,000.00"), Typed("over 50 3rd", "amount over 50.00"), Typed("over 1 000, 90th percentile", "amount over 1,000.00"), Typed("over 5 top 3", "amount over 5.00"),
                Typed("over .5,top 3", "amount over 0.50"), Typed("over 5, m", "amount over 5.00"), Typed("over 5 kg", "amount over 5.00"), Typed("over 5 million, as a line", "amount over 5,000,000.00"), Typed("amount >.5", "every row"),
                Typed("over 50 % as bars", "amount over 0.50"), Typed("at least 2 k by product", "amount at least 2,000.00"), Typed("between 5, 10", "amount between 5.00 and 10.00"), Typed("between 10 and 5", "amount between 5.00 and 10.00"),
                Typed("between .5 and .9", "amount between 0.50 and 0.90"), Typed("between -5 and 5", "amount between −5.00 and 5.00"), Typed("between 1 million and 2 million", "amount between 1,000,000.00 and 2,000,000.00"),
                Typed("between 500 and 2k", "amount between 500.00 and 2,000.00"), Typed("between 1 and 2 million", "every row"), Typed("between 5 and 10 %", "every row"), Typed("between 5k and 10", "every row"), Typed("between 5 to 10", "every row"),
                Typed("over 1,000-2,000", "every row"), Typed("top 3 ,90th percentile", "every row")]
    for p in phrases:
        var o = fresh()
        _ = ask(o, s, p.text)
        assert_equal(slot_text(o, s, SLOT_FILTER), p.gives, "“" + p.text + "”")
    # a unit of measure apart: the number as it stands and the word said as skipped; a field, which holds one amount, doesn't take it
    for unit in ["kg", "s", "deg", "m/s", "cm", "mm", "km", "ms", "min", "rad", "hz", "g"]:
        var o = fresh()
        var r = ask(o, s, "over 5 " + String(unit))
        assert_equal(slot_text(o, s, SLOT_FILTER), "amount over 5.00", "“over 5 " + String(unit) + "”")
        assert_true(String(unit) in r.skipped and not typed_amount("5 " + String(unit), s, 0), String(unit) + " is said as skipped")
    assert_equal(said("over 2 m", s), "Sum of amount by region, in data order, every region, every row, as bars | Didn't understand that: write “2” or “2 million”")
    assert_equal(said("over $1.5m", s), "Sum of amount by region, in data order, every region, every row, as bars | Didn't understand that: write “$1.5” or “$1.5 million”")
    assert_equal(said("over 2m, top 3", s), "Sum of amount by region, largest first, top 3, every row, as bars | Took top 3; skipped “over”, “2m”: write “2” or “2 million”")
    assert_equal(metres_or_millions(words_of("2-3m")) + metres_or_millions(words_of("from")) + metres_or_millions(words_of("m")), "")
    var late = fresh()
    _ = ask(late, s, "over 1,000 90th percentile")
    assert_equal(chart_sentence(late, s), "p90 of amount by region, in data order, every region, amount over 1,000.00, as bars")
    assert_true(not typed_amount("over 5", s, 0) and not typed_amount("5, 100", s, 0) and not typed_amount("5 kg", s, 0) and not typed_amount("", s, 0), "a field holds one amount and nothing else")
    assert_true(not typed_amount("2.5", s, 1) and typed_amount("2.0", s, 1).value() == 2, "a whole-number column has no places")
    var base = "Sum of amount by region, in data order, every region, every row, as bars"
    assert_equal(chart_sentence(fresh(), s), base)
    # the spec's words
    check("average", s, "Average of amount by region, in data order, every region, every row, as bars")
    check("mean", s, "Average of amount by region, in data order, every region, every row, as bars")
    check("count", s, "Count of rows by region, in data order, every region, every row, as bars")
    check("how many", s, "Count of rows by region, in data order, every region, every row, as bars")
    check("total", s, base)
    check("largest first", s, "Sum of amount by region, largest first, every region, every row, as bars")
    check("biggest", s, "Sum of amount by region, largest first, every region, every row, as bars")
    check("smallest first", s, "Sum of amount by region, smallest first, every region, every row, as bars")
    check("ascending", s, "Sum of amount by region, smallest first, every region, every row, as bars")
    check("a to z", s, "Sum of amount by region, A to Z, every region, every row, as bars")
    check("alphabetical", s, "Sum of amount by region, A to Z, every region, every row, as bars")
    check("top 3", s, "Sum of amount by region, largest first, top 3, every row, as bars")
    check("top three", s, "Sum of amount by region, largest first, top 3, every row, as bars")
    check("bottom 2", s, "Sum of amount by region, smallest first, top 2, every row, as bars")
    check("top 2 smallest first", s, "Sum of amount by region, smallest first, top 2, every row, as bars")
    check("as a line", s, "Sum of amount by region, in data order, every region, every row, as a line")
    check("line chart", s, "Sum of amount by region, in data order, every region, every row, as a line")
    # the table's words
    check("by product", s, "Sum of amount by product, in data order, every product, every row, as bars")
    check("qty", s, "Sum of qty by region, in data order, every region, every row, as bars")
    check("average qty by product", s, "Average of qty by product, in data order, every product, every row, as bars")
    check("paid", s, "Sum of amount by region, in data order, every region, only paid, as bars")
    check("unpaid", s, "Sum of amount by region, in data order, every region, not paid, as bars")
    check("not paid", s, "Sum of amount by region, in data order, every region, not paid, as bars")
    check("only bolt", s, "Sum of amount by region, in data order, every region, only Bolt, as bars")
    check("Gear", s, "Sum of amount by region, in data order, every region, only Gear, as bars")
    # several at once (the owner's examples), any order, punctuation or none
    check("top 3, unpaid, as a line", s, "Sum of amount by region, largest first, top 3, not paid, as a line")
    check("average by region", s, "Average of amount by region, in data order, every region, every row, as bars")
    check("as a line top 3 unpaid", s, "Sum of amount by region, largest first, top 3, not paid, as a line")
    check("Count of rows by product, A to Z", s, "Count of rows by product, A to Z, every product, every row, as bars")
    check("show me the average qty per product, largest first, only paid, as bars", s,
          "Average of qty by product, largest first, every product, only paid, as bars")
    check("count, then qty", s, "Sum of qty by region, in data order, every region, every row, as bars")  # (a column to count reads as its sum)
    # undoing settings by words
    var o = fresh()
    _ = ask(o, s, "top 3, unpaid")
    _ = ask(o, s, "every row, every region, in data order")
    assert_equal(chart_sentence(o, s), base, "words put settings back")
    # what it says, what it skips, and nothing changes when it understood nothing
    assert_equal(said("top 3 please, bananas", s), "Sum of amount by region, largest first, top 3, every row, as bars | Took top 3; skipped “bananas”")
    var before = fresh()
    var r = ask(before, s, "bananas and apples")
    assert_equal(chart_sentence(before, s), base, "nothing understood: nothing changed")
    assert_true(ask_reply(r).startswith("Didn't understand"))
    var c = fresh()
    var r2 = ask(c, s, "top 3, unpaid, as a line")
    assert_equal(len(r2.changed), 4, "top, order, filter and mark changed")
    var flagged = 0
    for slot in r2.changed:
        if slot == SLOT_TOP or slot == SLOT_FILTER or slot == SLOT_MARK or slot == SLOT_ORDER:
            flagged += 1
    assert_equal(flagged, 4)
    # the table's own words come first: a column called Total, a value called Line, a column called Name
    with open("build/test-chartask/clash.csv", "w") as f:
        f.write("total,region,name,product\n5,North,Ann,Line\n7,West,Bob,Bar\n2,North,Cy,Line\n")
    var t = Sheet(read_csv("build/test-chartask/clash.csv").table)
    var clash = SheetObject.chart(0, 1, 0, 0)  # sum of total by region
    var r3 = ask(clash, t, "average total")
    assert_equal(chart_sentence(clash, t), "Average of total by region, in data order, every region, every row, as bars", "“total” is the column")
    _ = ask(clash, t, "Line")
    assert_equal(slot_text(clash, t, SLOT_FILTER), "only Line", "“Line” is a product, not the mark")
    _ = ask(clash, t, "by name")
    assert_equal(chart_sentence(clash, t), "Average of total by name, in data order, every name, only Line, as bars", "“by name” groups by the Name column")
    # an ask that changes nothing says so and lights nothing
    var same = fresh()
    _ = ask(same, s, "top 3")
    var r4 = ask(same, s, "top 3")
    assert_equal(len(r4.changed), 0)
    assert_equal(ask_reply(r4), "Already so: top 3")
    assert_equal(r3.understood[0], "average")
    assert_equal(r3.understood[1], "total")
    # the chart's choices list a filter an ask set on a column too long to list, and picking it keeps it
    from mojoui.sheetpage import chart_choices, apply_choice, chosen, SLOT_FILTER
    var long = fresh()
    long.only_col = 2  # region = (its code 1), set by hand as an ask on a long column would
    long.only_code = 1
    var choices = chart_choices(long, s, SLOT_FILTER)
    assert_equal(choices[chosen(long, s, SLOT_FILTER)], slot_text(long, s, SLOT_FILTER), "the current filter is listed")
    _ = apply_choice(long, s, SLOT_FILTER, len(choices) - 1) if choices[len(choices) - 1] == slot_text(long, s, SLOT_FILTER) else True
    assert_equal(long.only_col, 2, "picking the current filter keeps it")
    # number conditions (goal 29): on the chart's value, or on a column named before them; with a text filter too
    check("over 9", s, "Sum of amount by region, in data order, every region, amount over 9.00, as bars")
    check("amount under 5", s, "Sum of amount by region, in data order, every region, amount under 5.00, as bars")
    check("qty between 2 and 4", s, "Sum of amount by region, in data order, every region, qty between 2 and 4, as bars")
    check("only bolt and more than 4.5", s, "Sum of amount by region, in data order, every region, only Bolt, amount over 4.50, as bars")
    check("qty at least 3", s, "Sum of amount by region, in data order, every region, qty at least 3, as bars")
    check("over 1,000", s, "Sum of amount by region, in data order, every region, amount over 1,000.00, as bars")
    check("over 1k", s, "Sum of amount by region, in data order, every region, amount over 1,000.00, as bars")
    # … with its currency sign, close to it or apart, on either side (a sign alone was read as 0: "over € 1,000" gave over 0)
    for amount in ["$1,000", "$ 1,000", "€1,000", "€ 1,000", "£ 1,000", "₹ 1,000", "€ 1k", "1,000 €"]:
        check("over " + String(amount), s, "Sum of amount by region, in data order, every region, amount over 1,000.00, as bars")
    # … as it's written elsewhere: understood when it has one reading, left alone and said when it has two or none
    for thousand in ["1 000", "1\u00a0000", "€ 1 000", "1 000 €", "€1 000", "1.000,00", "1,000.00", "1 000,00", "€1.000,00"]:
        check("over " + String(thousand), s, "Sum of amount by region, in data order, every region, amount over 1,000.00, as bars")
    for some in ["2,50", "2,5", "€ 2,50", "2,50 €", "2.50", "2.500000"]:
        check("over " + String(some), s, "Sum of amount by region, in data order, every region, amount over 2.50, as bars")
    for million in ["1.000.000", "1,000,000", "1 000 000", "1mn", "1 000k"]:
        check("under " + String(million), s, "Sum of amount by region, in data order, every region, amount under 1,000,000.00, as bars")
    check("under 0,125k", s, "Sum of amount by region, in data order, every region, amount under 125.00, as bars")
    check("between 1 000 and 2 000", s, "Sum of amount by region, in data order, every region, amount between 1,000.00 and 2,000.00, as bars")
    check("over 5, 100", s, "Sum of amount by region, in data order, every region, amount over 5.00, as bars")  # (two numbers)
    check("qty over 1 000", s, "Sum of amount by region, in data order, every region, qty over 1,000, as bars")
    check("qty over 1,5", s, base)
    for unclear in ["1.000", "€1.000", "€ 1.000", "1.000 €", "1 00", "1 0000", "1,0000", "1.000.00", "0.000.000", "1,000,50", "2€50", "1.5.2", "1.000k"]:
        var left = fresh()
        var told = ask(left, s, "over " + String(unclear))
        assert_equal(left.num_op, 0, "“over " + String(unclear) + "” filters nothing")
        assert_true("over" in told.skipped, "“over " + String(unclear) + "” is said as not understood")
    check("under £ 500", s, "Sum of amount by region, in data order, every region, amount under 500.00, as bars")
    check("more than € 4.5", s, "Sum of amount by region, in data order, every region, amount over 4.50, as bars")
    for both in ["between 100 € and 200 €", "between € 100 and 200 €", "between 100€ and 200 €"]:
        check(both, s, "Sum of amount by region, in data order, every region, amount between 100.00 and 200.00, as bars")
    check("between € 100 and € 200", s, "Sum of amount by region, in data order, every region, amount between 100.00 and 200.00, as bars")
    check("between 100 and £ 200", s, "Sum of amount by region, in data order, every region, amount between 100.00 and 200.00, as bars")
    for nothing in ["over €", "over -", "over $ please", "between € and €", "between € 100 and €", "qty under € 2.5"]:
        check(String(nothing), s, base)
    var nums = fresh()
    _ = ask(nums, s, "only bolt, over 9")
    _ = ask(nums, s, "every row")
    assert_equal(chart_sentence(nums, s), base, "every row clears both conditions")
    check("by month", s, "Sum of amount by month, in data order, every month, every row, as bars")
    check("monthly, as a line", s, "Sum of amount by month, in data order, every month, every row, as a line")
    check("by quarter of day", s, "Sum of amount by quarter, in data order, every quarter, every row, as bars")
    check("count by weekday", s, "Count of rows by weekday, in data order, every weekday, every row, as bars")
    check("by month of day", s, "Sum of amount by month, in data order, every month, every row, as bars")  # (naming the one date column still works)
    var all_months = fresh()  # (the sentence's own words read back: "every month" is the Top word of a month chart)
    _ = ask(all_months, s, "top 3")
    _ = ask(all_months, s, "by month, every month")
    assert_equal(chart_sentence(all_months, s), "Sum of amount by month, largest first, every month, every row, as bars")
    check("sum every month", s, "Sum of amount by month, in data order, every month, every row, as bars")  # (on a text chart: by month, all of them)
    var quarters = fresh()
    _ = ask(quarters, s, "by month, top 3")
    _ = ask(quarters, s, "every quarter")
    assert_equal(chart_sentence(quarters, s), "Sum of amount by quarter, largest first, every quarter, every row, as bars")
    assert_equal(said("by month, as a line", s), "Sum of amount by month, in data order, every month, every row, as a line | Took by month · a line")
    var months = fresh()
    _ = ask(months, s, "by month")
    _ = ask(months, s, "by region")
    assert_equal(slot_text(months, s, SLOT_FILTER), "every row")
    assert_equal(chart_sentence(months, s), base, "by region after by month: the region's values again")
    check("median", s, "Median of amount by region, in data order, every region, every row, as bars")
    check("90th percentile", s, "p90 of amount by region, in data order, every region, every row, as bars")
    # review round 1 (goal 29): exact amounts, strict words, one number condition, the choice lists
    check("qty under 2.5", s, base)  # (2.5 on a whole-number column: skipped, not rounded)
    var frac = fresh()
    var rf = ask(frac, s, "qty under 2.5")
    assert_true(len(rf.skipped) > 0, "a fraction on a whole-number column is skipped")
    check("over 1.5k", s, "Sum of amount by region, in data order, every region, amount over 1,500.00, as bars")
    check("p95", s, base)  # (only p90 is offered: p95 isn't silently p90)
    var two = fresh()
    var r5 = ask(two, s, "over 5, under 10")
    assert_equal(slot_text(two, s, SLOT_FILTER), "amount over 5.00")
    assert_true("under" in r5.skipped, "a second number condition is skipped and said")
    var named = fresh()  # (review round 2: two conditions naming their columns: the first stays, the second is said skipped)
    var r6 = ask(named, s, "amount over 5, qty under 3")
    assert_equal(slot_text(named, s, SLOT_FILTER), "amount over 5.00")
    assert_true("qty" in r6.skipped and "under" in r6.skipped, "a second named condition is skipped and said")
    var huge = fresh()  # (an amount past what a column can hold is skipped, not wrapped round)
    _ = ask(huge, s, "over 99999999999999999k")
    assert_equal(huge.num_op, 0)
    _ = ask(huge, s, "over 99999999999999")  # (fits as a number, not once scaled to the parse's places)
    assert_true(huge.num_op == 0 or huge.num_lo == 9999999999999900, "a big amount is exact or skipped")
    from mojoui.sheetpage import SLOT_GROUP, SLOT_TOP, PART_WEEKDAY
    var g = fresh()
    var groups = chart_choices(g, s, SLOT_GROUP)  # (text columns, then each date column's month, quarter, weekday)
    var at = -1
    for k in range(len(groups)):
        if groups[k] == "weekday":
            at = k
    assert_true(at >= 0, "the group choices offer the date's weekday")
    _ = apply_choice(g, s, SLOT_GROUP, at)
    assert_true(g.part == PART_WEEKDAY and s.name(g.group) == "day")
    assert_equal(groups[chosen(g, s, SLOT_GROUP)], "weekday")
    assert_equal(chart_choices(g, s, SLOT_TOP)[0], "every weekday")
    var anyc = fresh()
    _ = ask(anyc, s, "only bolt, over 9")
    var rows = chart_choices(anyc, s, SLOT_FILTER)
    assert_equal(rows[chosen(anyc, s, SLOT_FILTER)], "only Bolt, amount over 9.00", "the combined filter is listed and marked")
    var any_at = -1
    for k in range(len(rows)):
        if rows[k] == "any amount":
            any_at = k
    _ = apply_choice(anyc, s, SLOT_FILTER, any_at)
    assert_equal(slot_text(anyc, s, SLOT_FILTER), "only Bolt", "any amount clears the number condition only")
    # two date columns: the group names its column again ("month of shipped"), one date column reads just "month"
    var path2 = String("build/test-chartask/two-dates.csv")
    with open(path2, "w") as f:
        f.write("amount,region,day,shipped\n12.50,North,2025-01-15,2025-01-20\n7.25,West,2025-02-03,2025-03-01\n")
    var s2 = Sheet(read_csv(path2).table)
    var two_dates = SheetObject.chart(0, 1, 0, 0)
    _ = ask(two_dates, s2, "by month of shipped")
    assert_equal(slot_text(two_dates, s2, SLOT_GROUP), "month of shipped")
    assert_equal(ask_reply(ask(two_dates, s2, "by quarter of day")), "Took by quarter of day")
    assert_true("month of day" in chart_choices(two_dates, s2, SLOT_GROUP), "two date columns: each named in the choices")
    # a word that begins outside ASCII isn't an amount, and isn't cut in two (it once stopped the program)
    var far = fresh()
    for w in ["over ñandú", "over 😀", "only café", "by 地域", "é"]:
        _ = ask(far, s, w)
        assert_equal(far.num_op, 0, w)
    for w in ["over €1,000", "over 1,000€", "over £1k", "over $1,000"]:
        var paid = fresh()
        _ = ask(paid, s, w)
        assert_equal(slot_text(paid, s, SLOT_FILTER), "amount over 1,000.00", w)
    print("CHARTASK TESTS PASSED")
