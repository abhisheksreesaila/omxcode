# A question over a big table runs on the graphics card, says so, and gives the CPU's answer (D-12641): mojoui.cardsql,
# mojoui.gputurn and mojoui.tablejobs, on a real NVIDIA card (without one it says so and fails: it shows nothing there).
#   scripts/mxbuild.sh tests/test_gpu_sql.mojo -o build/test_gpu_sql && build/test_gpu_sql
# answers: every question, CPU against card, row by row; the plain ones must have run on the card, and one with a step on each says so.
# work: the app's own door (TableWork.ask, a script, Insert > Table…) says "on <card>", and "on CPU" for a small or edited table.
# threads: questions in the background while this thread adds up and groups the same table, and while the table is replaced.
# full: a card with no memory left, and one whose allocation fails; an ASOF JOIN (the engine starts the card for it by itself) there too; cancel: a stopped question harms none after it.
from max.gpu.host import DeviceContext, DeviceBuffer
from std.os import setenv, unsetenv, remove, rmdir
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_true
from std.time import sleep
from omxcore import Catalog, Table, SharedTable, PlannerOptions, TEXT, INT, DECIMAL, DATE, FLOAT, BOOL, TIMESTAMP, CPU, GPU, col, gpu_available
from mojoui.cardsql import ask_sql, cards_of, card_name, place_words, ON_CARD, ON_CPU, ON_BOTH
from mojoui.sheet import Sheet
from mojoui.tablecard import TableCards, TableCard, add_sheet, sql_name
from mojoui.tablejobs import TableWork
from mojoui.utf8 import head
from mojoui.videoscript import VideoFunctions
from themes.liquid import liquid_palette

comptime ROWS = 2_000_000
comptime ANY = -1
comptime ASOF = "SELECT COUNT(*) AS n, SUM(b.seconds) AS s, MAX(b.episode) AS e FROM runs a ASOF JOIN runs b ON a.at >= b.at"


def big_table() raises -> Table:
    """runs: robot (24 words, a few empty), episode, day, seconds, distance (some below 0, some empty), paid (2 places), x (a double), ok, at."""
    var t = Table.empty()
    var robot = t.add_column("robot", TEXT)
    var episode = t.add_column("episode", INT)
    var day = t.add_column("day", DATE)
    var seconds = t.add_column("seconds", INT)
    var distance = t.add_column("distance", INT)
    var paid = t.add_column("paid", DECIMAL, 2)
    var x = t.add_column("x", FLOAT)
    var ok = t.add_column("ok", BOOL)
    var at = t.add_column("at", TIMESTAMP)
    var words = List[Int64]()
    for w in range(24):
        words.append(Int64(t.add_word(robot, "café-" + String(w) if w % 2 == 0 else "robot " + String(w))))
    var s: UInt64 = 88172645463325252
    for i in range(ROWS):
        s ^= s << 13
        s ^= s >> 7
        s ^= s << 17
        if i % 977 == 0:
            t.append_null(robot)
        else:
            t.append(robot, words[Int(s % 24)])
        t.append(episode, Int64(Int((s >> 8) % 5000)))
        t.append(day, Int64(20454 + Int((s >> 20) % 330)))
        t.append(seconds, Int64(Int((s >> 30) % 600)))
        if i % 13 == 0:
            t.append_null(distance)
        else:
            t.append(distance, Int64(Int((s >> 40) % 9000) - 2000))
        t.append(paid, Int64(Int((s >> 12) % 100_000)))
        t.append_float(x, Float64(Int((s >> 24) % 10_000)) / 7.0)
        t.append(ok, Int64(Int((s >> 33) & 1)))
        t.append(at, Int64(1_767_000_000_000_000_000) + Int64(i) * 1_000_000_007)
    t.check()
    return t^


def small_table() raises -> Table:
    var t = Table.empty()
    var robot = t.add_column("robot", TEXT)
    var site = t.add_column("site", TEXT)
    for w in range(0, 24, 3):
        t.append_text(robot, "café-" + String(w) if w % 2 == 0 else "robot " + String(w))
        t.append_text(site, "Zürich" if w % 2 == 0 else "Lyon")
    return t^


def said(sheet: Sheet) -> String:
    var out = String("")
    for r in range(min(sheet.rows(), 6000)):
        for c in range(sheet.columns()):
            out += ("<empty>" if sheet.is_null(c, r) else sheet.plain_text(c, r)) + "|"
        out += "\n"
    return String(sheet.rows()) + "\n" + out


struct Asked(Copyable, Movable):
    var text: String
    var place: Int

    def __init__(out self, text: String, place: Int = ANY):
        self.text = text
        self.place = place


def questions() -> List[Asked]:
    var q = List[Asked]()
    q.append(Asked("SELECT robot, COUNT(*) AS n, SUM(distance) AS m FROM runs GROUP BY robot ORDER BY robot", ON_CARD))
    q.append(Asked("SELECT episode, COUNT(*) AS n, SUM(distance) AS m, MAX(seconds) AS s FROM runs GROUP BY episode ORDER BY episode", ON_CARD))
    q.append(Asked("SELECT robot, episode, SUM(distance) AS m, COUNT(*) AS n FROM runs GROUP BY robot, episode ORDER BY m DESC NULLS LAST, robot, episode LIMIT 50", ON_CARD))
    q.append(Asked("SELECT robot, MIN(day) AS first, MAX(day) AS last, COUNT(*) AS n FROM runs WHERE seconds > 300 AND day >= DATE '2026-06-01' GROUP BY robot ORDER BY robot", ON_CARD))
    q.append(Asked("SELECT robot, AVG(distance) AS a FROM runs WHERE episode < 50 GROUP BY robot ORDER BY robot", ON_CARD))
    q.append(Asked("SELECT COUNT(*) AS n, COUNT(distance) AS d, SUM(distance) AS m, MIN(distance) AS lo, MAX(distance) AS hi FROM runs", ON_CARD))
    q.append(Asked("SELECT SUM(paid) AS p, AVG(paid) AS a, MIN(paid) AS lo, MAX(paid) AS hi FROM runs WHERE robot = 'café-4'", ON_CARD))
    q.append(Asked("SELECT robot, SUM(paid) AS p FROM runs WHERE robot IN ('café-2', 'robot 3', 'nobody') GROUP BY robot ORDER BY robot", ON_CARD))
    q.append(Asked("SELECT robot, SUM(distance * seconds) AS w FROM runs GROUP BY robot ORDER BY robot"))
    q.append(Asked("SELECT robot, COUNT(*) AS n FROM runs GROUP BY robot HAVING COUNT(*) > 80000 ORDER BY n DESC, robot"))
    q.append(Asked("SELECT robot, CASE WHEN COUNT(*) > 83000 THEN SUM(distance) ELSE SUM(seconds) END AS v FROM runs GROUP BY robot ORDER BY robot"))
    q.append(Asked("SELECT robot, COALESCE(SUM(distance), AVG(x)) AS v FROM runs GROUP BY robot ORDER BY robot"))
    q.append(Asked("SELECT robot, SUM(x) AS v FROM runs GROUP BY robot ORDER BY robot", ON_CPU))  # (a double's sum has one order: the CPU's)
    q.append(Asked("SELECT ok, COUNT(*) AS n, SUM(distance) AS m FROM runs GROUP BY ok ORDER BY ok"))
    q.append(Asked("SELECT day, SUM(seconds) AS s FROM runs GROUP BY day ORDER BY day"))
    q.append(Asked("SELECT EXTRACT(MONTH FROM day) AS month, COUNT(*) AS n, SUM(paid) AS p FROM runs GROUP BY EXTRACT(MONTH FROM day) ORDER BY month"))
    q.append(Asked("SELECT COUNT(DISTINCT episode) AS e, COUNT(DISTINCT robot) AS r FROM runs"))
    q.append(Asked("SELECT robot, COUNT(DISTINCT episode) AS e FROM runs GROUP BY robot ORDER BY robot"))
    q.append(Asked("SELECT DISTINCT robot FROM runs ORDER BY robot"))
    q.append(Asked("SELECT COUNT(*) AS n FROM runs WHERE robot LIKE 'café%' AND distance IS NULL"))
    q.append(Asked("SELECT COUNT(*) AS n, MIN(at) AS first, MAX(at) AS last FROM runs WHERE at >= TIMESTAMP '2026-01-05 00:00:00'"))
    q.append(Asked("SELECT a.robot, COUNT(*) AS n, SUM(a.distance) AS m FROM runs a JOIN (SELECT episode, SUM(distance) AS t FROM runs GROUP BY episode HAVING SUM(distance) > 950000) b ON a.episode = b.episode GROUP BY a.robot ORDER BY a.robot"))
    q.append(Asked("SELECT s.site, COUNT(*) AS n, SUM(r.distance) AS m FROM runs r JOIN sites s ON r.robot = s.robot GROUP BY s.site ORDER BY s.site"))
    q.append(Asked("SELECT s.site, COUNT(*) AS n FROM runs r LEFT JOIN sites s ON r.robot = s.robot GROUP BY s.site ORDER BY s.site"))
    q.append(Asked("SELECT COUNT(*) AS n, SUM(seconds) AS s FROM runs WHERE robot NOT IN (SELECT robot FROM sites)", ON_BOTH))  # (the small table's step is the CPU's)
    q.append(Asked("WITH b AS (SELECT episode, MEDIAN(seconds) AS m FROM runs GROUP BY episode) SELECT a.robot, COUNT(*) AS n FROM runs a JOIN b ON a.episode = b.episode WHERE b.m > 300 GROUP BY a.robot ORDER BY a.robot", ON_BOTH))  # (… and so is a median)
    q.append(Asked("WITH e AS (SELECT episode, SUM(distance) AS m FROM runs GROUP BY episode) SELECT COUNT(*) AS n, MAX(m) AS hi, MIN(m) AS lo FROM e"))
    q.append(Asked("SELECT 'a' AS k, SUM(distance) AS v FROM runs UNION ALL SELECT 'b' AS k, SUM(seconds) AS v FROM runs ORDER BY k"))
    q.append(Asked("SELECT robot, episode, distance FROM runs WHERE distance > 6990 AND episode < 20 ORDER BY distance DESC, episode, robot, seconds, day LIMIT 40", ON_CPU))
    q.append(Asked("SELECT robot, SUM(distance) AS m, RANK() OVER (ORDER BY SUM(distance) DESC) AS place FROM runs GROUP BY robot ORDER BY place, robot"))
    q.append(Asked("SELECT COUNT(*) AS n, SUM(distance) AS m FROM runs WHERE distance > 100000"))  # (no row: a 0 and an empty sum)
    q.append(Asked(ASOF))
    return q^


def first_rows(table: SharedTable, rows: Int) raises -> SharedTable:
    """A table of its own with `table`'s first rows: too small for a copy on the card, big enough for an ASOF JOIN there."""
    var t = Table.empty()
    for c in range(table.columns()):
        if table.name(c) in ["at", "seconds", "episode"]:
            var to = t.add_column(table.name(c), table.kind(c))
            for r in range(rows):
                t.append(to, table.get(c, r))
    return t^.share()


def ask(sheets: List[Sheet], text: String, card: Bool) raises -> Tuple[String, Int]:
    var catalog = Catalog()
    add_sheet(catalog, "runs", sheets[0].frame)
    add_sheet(catalog, "sites", sheets[1].frame)
    var o = PlannerOptions()
    if card:
        o.device_tables = cards_of(sheets)
    else:
        o.device = CPU
    var a = ask_sql(catalog, text, o^)
    var place = a.place
    return (said(Sheet(a^.take_table().share(), False)), place)


def taken(ctx: DeviceContext, size: Int) -> Optional[DeviceBuffer[DType.uint8]]:
    """`size` bytes of the card's memory; None when it hasn't that much left."""
    try:
        var block = ctx.enqueue_create_buffer[DType.uint8](size)
        ctx.synchronize()
        return block^
    except:
        return None


def waited(mut work: TableWork) raises -> Tuple[String, String]:
    """The running question's rows and where they came from (or why not)."""
    while work.query:
        var a = work.take_answer()
        if a:
            var got = a.take()
            var place = got.place
            return (said(got.card.sheet), place)
        sleep(0.002)
    return (String("FAILED: ") + work.problem, String(""))


def main() raises:
    assert_true(gpu_available(), "NOT RUN: no graphics card here, and that is what this test is about")
    var pal = liquid_palette()
    var base = big_table().share()
    var sheets = List[Sheet]()
    sheets.append(Sheet(base))
    sheets.append(Sheet(small_table().share()))
    var card = card_name(sheets)
    var bad = List[String]()

    # answers
    var on_card = 0
    var want = List[String]()
    var asked = questions()
    for q in asked:
        var c = ask(sheets, q.text, False)
        var g = ask(sheets, q.text, True)
        var again = ask(sheets, q.text, True)
        want.append(c[0])
        on_card += 1 if g[1] == ON_CARD or g[1] == ON_BOTH else 0
        if c[0] != g[0] or c[0] != again[0]:
            bad.append("another answer on the card: " + q.text + "\n CPU:\n" + head(c[0], 400) + "\n card:\n" + head(g[0], 400))
        if c[1] != ON_CPU:
            bad.append("asked of the CPU, and it says" + place_words(c[1], card) + ": " + q.text)
        if q.place != ANY and g[1] != q.place:
            bad.append("ran" + place_words(g[1], card) + ": " + q.text)
        print("  " + place_words(g[1], card) + ": " + q.text, flush=True)
    print("answers: " + String(len(asked)) + " questions, " + String(on_card) + " on " + card, flush=True)

    # work: the app's own door
    var work = TableWork()
    var tables = TableCards(4100, 230, 6)
    assert_true(work.ask(tables, asked[0].text, "runs", sheets[0], "Query 1", pal), work.problem)
    var a = waited(work)
    if a[0] != want[0] or a[1] != " on " + card:
        bad.append("the app's question: " + ("right" if a[0] == want[0] else "WRONG") + a[1])
    assert_true(work.ask(tables, "SELECT COUNT(*) AS n FROM sites", "sites", sheets[1], "Query 2", pal), work.problem)
    a = waited(work)
    if a[1] != " on CPU":
        bad.append("a small table's question ran" + a[1])
    var edited = sheets[0].snapshot()
    edited.set_text(edited.index("distance"), 5, "1000000")
    assert_true(not edited.on_card(), "an edited table is asked on the card, which has it as it was")
    assert_true(work.ask(tables, "SELECT MAX(distance) AS hi FROM runs", "runs", edited, "Query 3", pal), work.problem)
    a = waited(work)
    if a[0] != "1\n1000000|\n" or a[1] != " on CPU":
        bad.append("the edited table answers " + a[0] + a[1])
    assert_true(work.script(tables, "a = " + asked[0].text + ";\nb = SELECT COUNT(*) AS n FROM a;", "runs", sheets[0], VideoFunctions(), pal), work.problem)
    var s = work.take_script()
    while not s and work.script_:
        sleep(0.002)
        s = work.take_script()
    if not s or len(s.value().log) != 2 or not s.value().log[0].endswith(" ms on " + card) or not s.value().log[1].endswith(" ms on CPU"):
        bad.append("the script's log: " + (", ".join(s.value().log) if s else work.problem))

    # … and a table put in with Insert > Table…
    var folder = mkdtemp()
    sheets[0].write_csv(folder + "/runs.csv")
    assert_true(work.insert(folder + "/runs.csv", pal), work.problem)
    var f = work.take_file()
    while not f and work.file:
        sleep(0.01)
        f = work.take_file()
    remove(folder + "/runs.csv")
    rmdir(folder)
    assert_true(Bool(f), work.problem)
    var at = tables.adopt(f.take().take_card(), 0, 0, 400, 300)
    assert_true(work.ask(tables, asked[0].text.replace("FROM runs", "FROM " + sql_name(tables.cards[at].name)), "page", sheets[1], "Query 4", pal), work.problem)
    a = waited(work)
    if a[0] != want[0] or a[1] != " on " + card:
        bad.append("an inserted table's question: " + ("right" if a[0] == want[0] else "WRONG " + head(a[0], 400)) + a[1])
    print("work: an inserted table is asked" + a[1], flush=True)
    tables = TableCards(4100, 230, 6)

    # threads: questions in the background, this thread at the same table meanwhile
    var d = sheets[0].index("distance")
    var robot = sheets[0].index("robot")
    sheets[0].mode = CPU
    var total = sheets[0].totals(d)
    var groups = sheets[0].totals(d, Optional(col("robot")), 25)
    sheets[0].mode = PlannerOptions().device
    var turns = 0
    var here_on_card = 0
    for i in range(60):
        var k = i % len(asked)
        assert_true(work.ask(tables, asked[k].text, "runs", sheets[0], "Query 1", pal), work.problem)
        while work.query and work.query.value().poll() == 0:
            var t = sheets[0].totals(d)
            var g = sheets[0].totals(d, Optional(col("robot")), 25)
            turns += 1
            here_on_card += 1 if t.on_gpu else 0
            if t.sums != total.sums or g.sums != groups.sums or g.counts != groups.counts:
                bad.append("this thread's totals beside question " + String(k))
        a = waited(work)
        if "FROM sites" not in asked[k].text and "JOIN sites" not in asked[k].text and a[0] != want[k]:
            bad.append("another answer beside this thread's totals: " + asked[k].text + " " + (a[0] if a[0].startswith("FAILED") else String("")))
    for _ in range(4):  # (the ASOF JOIN's turn came at most twice)
        assert_true(work.ask(tables, ASOF, "runs", sheets[0], "Query 1", pal), work.problem)
        while work.query and work.query.value().poll() == 0:
            if sheets[0].totals(d).sums != total.sums:
                bad.append("this thread's totals beside an ASOF JOIN")
        a = waited(work)
        if a[0] != want[len(want) - 1]:
            bad.append("an ASOF JOIN beside this thread's totals: " + head(a[0], 400))
    print("threads: 64 questions, this thread added up " + String(turns) + " times beside them, " + String(here_on_card) + " on the card", flush=True)
    # … the table replaced while a question runs over it, and a new one asked at once
    for i in range(12):
        var mine = Sheet(base)
        assert_true(work.ask(tables, asked[1].text, "runs", mine, "Query 1", pal), work.problem)
        sleep(0.0005 * Float64(i))
        mine.release()
        a = waited(work)
        if a[0] != want[1]:
            bad.append("a table replaced during its question: " + (a[0] if a[0].startswith("FAILED") else String("another answer")))
    # … and stopped
    for i in range(12):
        assert_true(work.ask(tables, asked[2].text, "runs", sheets[0], "Query 1", pal), work.problem)
        sleep(0.0007 * Float64(i))
        work.query.value().cancel()
        _ = work.query.value().wait()
        _ = work.take_answer()
        if work.query:
            _ = work.query.take()
        a = (ask(sheets, asked[0].text, True)[0], String(""))
        if a[0] != want[0]:
            bad.append("the question after a stopped one")
    print("replaced and stopped: 12 of each", flush=True)

    # full: an allocation that fails, then a card with nothing left
    _ = setenv("MXFRAME_GPU_FAIL_PIECE", "1")
    for k in [0, 1, 2, 5, 21]:
        if ask(sheets, asked[k].text, True)[0] != want[k]:
            bad.append("another answer when the card can't take the question: " + asked[k].text)
    if sheets[0].totals(d).sums != total.sums:
        bad.append("another total when the card can't take it")
    _ = unsetenv("MXFRAME_GPU_FAIL_PIECE")
    var ctx = DeviceContext()
    var held = List[DeviceBuffer[DType.uint8]]()
    for size in [1 << 30, 128 << 20, 16 << 20, 1 << 20]:
        while len(held) < 4000:
            var block = taken(ctx, size)
            if not block:
                break
            held.append(block.take())
    print("full: " + String(len(held)) + " blocks hold the card's memory", flush=True)
    for k in range(len(asked)):
        try:
            if ask(sheets, asked[k].text, True)[0] != want[k]:
                bad.append("another answer with the card full: " + asked[k].text)
        except e:
            bad.append("no answer with the card full: " + asked[k].text + ": " + String(e))
    var late = List[Sheet]()
    late.append(Sheet(base))  # (opened while there is no room for its copy)
    late.append(Sheet(small_table().share()))
    var l = ask(late, asked[0].text, True)
    if l[0] != want[0]:
        bad.append("another answer for a table opened with the card full")
    if l[1] != ON_CPU:
        bad.append("a table that didn't fit on the card is asked" + place_words(l[1], card))
    print("full: a table opened then is asked" + place_words(l[1], card), flush=True)
    var few = List[Sheet]()
    few.append(Sheet(first_rows(base, 200_000)))  # (no copy: nothing of it is on the card, and the engine would start it all the same)
    few.append(Sheet(small_table().share()))
    for tables_of in range(2):
        try:
            var j = ask(few, ASOF, True) if tables_of == 0 else ask(late, ASOF, True)
            var right = ask(few, ASOF, False)[0] if tables_of == 0 else want[len(want) - 1]
            if j[0] != right or j[1] != ON_CPU:
                bad.append("an ASOF JOIN with the card full: " + ("right" if j[0] == right else "WRONG") + place_words(j[1], card))
        except e:
            bad.append("no answer for an ASOF JOIN with the card full: " + String(e))
    held.clear()
    ctx.synchronize()
    l = ask(sheets, asked[0].text, True)
    if l[0] != want[0] or l[1] != ON_CARD:
        bad.append("with room again the question runs" + place_words(l[1], card))

    for b in bad:
        print("WRONG", b)
    assert_true(len(bad) == 0, String(len(bad)) + " wrong")
    print("gpu sql: ok")
