# Answers that once came back wrong without an error, through the door every query of the app takes (mojoui.tablecard's
# query_table): totals of an INT and a DOUBLE in one COALESCE or CASE (select list and HAVING), and SELECT * with a filter
# and a correlated EXISTS. The expected values are worked out here, row by row, not by the engine.
#   scripts/mxbuild.sh tests/test_sql_answers.mojo -o build/test_sql_answers && build/test_sql_answers
from std.testing import assert_equal, assert_true
from omxcore import Catalog
from mojoui.csvio import read_csv
from mojoui.sheet import Sheet
from mojoui.tablecard import add_sheet, query_table

comptime CSV = "build/test_sql_answers.csv"
comptime ROWS = 1000


def answer(sheet: Sheet, text: String) raises -> Sheet:
    var catalog = Catalog()
    add_sheet(catalog, "t", sheet.frame)
    return Sheet(query_table(catalog, text).share(), False)


def main() raises:
    # k: four groups, d of them with no int at all (its SUM is NULL); n an INT, x a DOUBLE (eight decimals: never a DECIMAL)
    var keys: List[String] = ["a", "b", "c", "d"]
    var sums: List[Int] = [0, 0, 0, 0]
    var floats: List[Float64] = [0, 0, 0, 0]
    var counts: List[Int] = [0, 0, 0, 0]
    var text = String("k,n,x,m\n")
    for i in range(ROWS):
        var g = min(i % 5, 3)  # (d: twice as many rows)
        var n = (i * 37) % 500
        var x = Float64((i * 13) % 800) + 0.12345678
        counts[g] += 1
        floats[g] += x
        if g != 3:
            sums[g] += n
        text += keys[g] + "," + (String(n) if g != 3 else "") + "," + String(x) + "," + String(i) + "\n"
    with open(CSV, "w") as f:
        f.write(text)
    var sheet = Sheet(read_csv(CSV).table, False)

    var bad = List[String]()

    def near(what: String, got: String, want: Float64) raises {mut bad}:
        var v = atof(got) if got != "" else -1.0
        if abs(v - want) > 1e-6 * max(1.0, abs(want)):
            bad.append(what + ": " + got + ", not " + String(want))

    var s = answer(sheet, "SELECT k, COALESCE(SUM(n), AVG(x)) AS v FROM t GROUP BY k ORDER BY k")
    assert_equal(s.rows(), 4)
    for g in range(4):
        near("COALESCE " + keys[g], s.plain_text(1, g), Float64(sums[g]) if g != 3 else floats[g] / Float64(counts[g]))
    s = answer(sheet, "SELECT k, CASE WHEN COUNT(*) > 300 THEN AVG(x) ELSE SUM(n) END AS v FROM t GROUP BY k ORDER BY k")
    for g in range(4):
        near("CASE " + keys[g], s.plain_text(1, g), Float64(sums[g]) if g != 3 else floats[g] / Float64(counts[g]))
    s = answer(sheet, "SELECT k FROM t GROUP BY k HAVING COALESCE(SUM(n), AVG(x)) > 1000 ORDER BY k")
    var kept = String("")
    for r in range(s.rows()):
        kept += s.plain_text(0, r)
    if kept != "abc":  # (a, b and c sum to tens of thousands; d's average is about 400)
        bad.append("HAVING COALESCE keeps '" + kept + "', not 'abc'")
    s = answer(sheet, "SELECT k FROM t GROUP BY k HAVING CASE WHEN COUNT(*) > 300 THEN AVG(x) ELSE SUM(n) END < 1000 ORDER BY k")
    if s.rows() != 1 or s.plain_text(0, 0) != "d":
        bad.append("HAVING CASE keeps " + String(s.rows()) + " groups, not only d")

    # every column, in the table's order, and the rows: m > 990 whose group has a row with m = 0 (only a)
    s = answer(sheet, "SELECT * FROM t o WHERE m > 990 AND EXISTS (SELECT 1 FROM t i WHERE i.k = o.k AND i.m = 0) ORDER BY m")
    var names = String("")
    for c in range(s.columns()):
        names += s.name(c) + " "
    if names != "k n x m ":
        bad.append("SELECT * with EXISTS has the columns '" + names + "', not 'k n x m '")
    elif s.rows() != 1 or s.plain_text(0, 0) != "a" or s.plain_text(1, 0) != "315" or s.plain_text(3, 0) != "995":
        bad.append("SELECT * with EXISTS has other rows")
    else:
        near("SELECT * with EXISTS", s.plain_text(2, 0), Float64((995 * 13) % 800) + 0.12345678)
    for b in bad:
        print("WRONG", b)
    assert_true(len(bad) == 0, String(len(bad)) + " wrong answers")
    print("sql answers: ok")
