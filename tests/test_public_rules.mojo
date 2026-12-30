# Goal 62 round 3: the public copy's rules, one at a time (each a finding of the round-3 review):
#   - capped_sql and public_refusal: one SELECT at a time (WITH anywhere, behind parentheses or comments; UNION,
#     INTERSECT and EXCEPT; words inside quotes don't count); the cap past a trailing comment; a desktop takes anything
#   - the server's places for questions (MOJOUI_QUESTIONS): taken and given back, a desktop counts nothing
#   - check_budget and parking: a question stopped at the time budget still counts, for its visitor and the server,
#     until the engine ends it; then the visitor may ask again
#   - visitor_path_ok; files.mojo keeps nothing on disk in public mode; control_event takes no number a choice lacks
#   scripts/mxbuild.sh tests/test_public_rules.mojo -o build/test_public_rules && CUDA_VISIBLE_DEVICES= build/test_public_rules
# Prints "public rules: ok".
from std.testing import assert_equal, assert_true, assert_false
from std.os import setenv, getenv, makedirs
from std.time import sleep
from mojoui.tablejobs import TableWork, capped_sql, public_refusal, take_question, give_back_question, questions_running, answer_width
from mojoui.tablecard import TableCards
from mojoui.sheet import Sheet
from mojoui.csvio import read_table
from mojoui.files import visitor_path_ok, read_setting, write_setting, read_recent, remember, config_dir, file_exists, safe_name, export_path, media_path_ok
from mojoui.hosts.web import control_event
from mojoui.view import View, Dropdown, VStack
from mojoui.clock import now_ns
from themes.liquid import liquid_palette


def public(on: Bool):
    _ = setenv("MOJOUI_PUBLIC", "1" if on else "0", True)


def sql_rules() raises:
    public(True)
    assert_equal(public_refusal("SELECT 1"), "")
    assert_equal(public_refusal("  -- a note\n/* another */ select a FROM t WHERE b = 'WITH x UNION y'"), "")
    assert_equal(public_refusal("((SELECT a FROM t))"), "")
    assert_equal(public_refusal("SELECT * FROM (SELECT a FROM t ORDER BY a) AS s"), "")  # (a subquery: the engine's budgets hold it)
    assert_equal(public_refusal('SELECT "union" FROM t'), "")
    assert_true(public_refusal("WITH x AS (SELECT 1) SELECT * FROM x").find("one SELECT").or_else(-1) >= 0)
    assert_true(public_refusal("(WITH x AS (SELECT 1) SELECT * FROM x)").find("WITH").or_else(-1) >= 0, "(WITH … passed the rule")
    assert_true(public_refusal("( ( with x AS (SELECT 1) SELECT * FROM x ) )").find("WITH").or_else(-1) >= 0)
    assert_true(public_refusal("/* x */ (\n-- y\nWITH x AS (SELECT 1) SELECT * FROM x)").find("WITH").or_else(-1) >= 0)
    assert_true(public_refusal("SELECT * FROM (WITH x AS (SELECT 1) SELECT * FROM x) AS y").find("WITH").or_else(-1) >= 0)
    assert_true(public_refusal("SELECT a FROM t UNION ALL SELECT a FROM t").find("UNION").or_else(-1) >= 0)
    assert_true(public_refusal("SELECT a FROM t INTERSECT SELECT a FROM u").find("INTERSECT").or_else(-1) >= 0)
    assert_true(public_refusal("SELECT * FROM (SELECT a FROM t EXCEPT SELECT a FROM u) AS d").find("EXCEPT").or_else(-1) >= 0)
    assert_true(public_refusal("DELETE FROM t") != "")
    assert_true(public_refusal("(VALUES (1))") != "")
    assert_true(public_refusal("   ") != "")
    var capped = capped_sql("SELECT a FROM t -- the last word", 10)
    assert_true(capped.find("LIMIT 11").or_else(-1) >= 0 and capped.find("\n) AS answer").or_else(-1) >= 0, capped)  # (the comment ends at its line)
    assert_true(capped_sql("/* first */ SELECT a FROM t;", 10).find("LIMIT 11").or_else(-1) >= 0)
    assert_equal(capped_sql("SELECT a FROM t", 0), "SELECT a FROM t")
    public(False)
    assert_equal(public_refusal("WITH x AS (SELECT 1) SELECT * FROM x"), "")  # (a desktop: anything the engine takes)
    print("sql rules: ok")


def places() raises:
    public(True)
    _ = setenv("MOJOUI_QUESTIONS", "2", True)
    _ = setenv("MOJOUI_QUESTION_WAIT_S", "1", True)
    var before = questions_running()
    var a = take_question()
    var b = take_question()
    assert_true(a and b)
    assert_equal(questions_running(), before + 2)
    var refused = False
    try:
        _ = take_question()
    except e:
        refused = String(e).find("other visitors").or_else(-1) >= 0  # (after waiting MOJOUI_QUESTION_WAIT_S for a place)
    assert_true(refused, "a third question at once was let in")
    assert_equal(questions_running(), before + 2)
    give_back_question(a)
    give_back_question(b)
    assert_equal(questions_running(), before)
    public(False)
    assert_false(take_question())  # (a desktop: no limit, nothing counted)
    assert_equal(questions_running(), before)
    print("question places: ok")


def write_numbers(path: String, rows: Int) raises:
    var out = String("id,v\n")
    for i in range(rows):
        out += String(i) + "," + String((i * 7919) % 1000003) + "\n"
    with open(path, "w") as f:
        f.write(out)


def parking(folder: String) raises:
    public(True)
    _ = setenv("MOJOUI_QUESTIONS", "2", True)
    _ = setenv("MOJOUI_QUERY_THREADS", "1", True)
    _ = setenv("MOJOUI_QUERY_S", "1", True)
    var path = folder + "/public_rules_numbers.csv"
    write_numbers(path, 12_000_000)
    var pal = liquid_palette()
    var tables = TableCards(4100, 230, 4)
    var page = Sheet(read_table(path).table, False)
    var work = TableWork()
    var before = questions_running()
    # a sort inside a subquery: the engine has no stop check in it, so it runs on after the stop (the review's case)
    var slow = String("SELECT * FROM (SELECT id, v FROM nums ORDER BY v DESC, id) AS s")
    assert_true(work.ask(tables, slow, "nums", page, "Q1", pal), work.problem)
    sleep(0.3)  # (into its sort: a stop asked before the engine's first check would end it there)
    work.query_t0 = now_ns() - 100 * 1_000_000_000  # (as if it had run past the budget already)
    assert_true(work.check_budget(), "the time budget didn't stop the question")
    assert_true(work.problem.find("was stopped").or_else(-1) >= 0, work.problem)
    assert_false(Bool(work.take_answer()))  # (parked: its thread still sorts)
    assert_equal(questions_running(), before + 1, "a stopped question no longer counted for the server while the engine ran it")
    assert_false(work.ask(tables, "SELECT COUNT(*) AS n FROM nums", "nums", page, "Q2", pal), "a second question started while the first still ran")
    assert_true(work.problem.find("still finishing").or_else(-1) >= 0, work.problem)
    var waited = 0
    while questions_running() > before and waited < 120_000:
        sleep(0.01)
        waited += 10
    assert_equal(questions_running(), before, "the engine's end didn't give the place back")
    assert_true(work.ask(tables, "SELECT COUNT(*) AS n FROM nums", "nums", page, "Q3", pal), work.problem)
    var got = work.take_answer()
    waited = 0
    while not got and waited < 60_000:
        sleep(0.01)
        waited += 10
        got = work.take_answer()
    assert_true(Bool(got), "the next question never landed: " + work.problem)
    assert_equal(got.value().card.sheet.rows(), 1)
    assert_equal(questions_running(), before)
    public(False)
    print("check_budget and parking: ok (the stopped sort held its places, for the visitor and the server, until the engine ended it)")


def paths_and_files(folder: String) raises:
    public(True)
    var own = folder + "/visitor"
    assert_true(visitor_path_ok(own + "/a.csv", own))
    assert_true(visitor_path_ok(own + "/sub/a.csv", own + "/"))
    assert_false(visitor_path_ok(own + "/../a.csv", own))
    assert_false(visitor_path_ok(own + "x/a.csv", own))  # (a sibling folder that starts with the same name)
    assert_false(visitor_path_ok("/etc/passwd", own))
    assert_false(visitor_path_ok(own + "/a.csv", ""))
    public(False)
    assert_true(visitor_path_ok("/etc/passwd", own))  # (a desktop: anywhere)
    # files.mojo keeps nothing on disk in public mode: settings and the recent list stay in the session
    var home = folder + "/home" + String(now_ns())  # (a fresh one each run: the desktop half below writes there)
    makedirs(home, exist_ok=True)
    _ = setenv("XDG_CONFIG_HOME", home, True)
    _ = setenv("HOME", home, True)
    public(True)
    write_setting("publicrules", "skin", "dark")
    assert_equal(read_setting("publicrules", "skin", "light"), "light")
    var recent = List[String]()
    remember("publicrules", "/srv/visitor-a/secret.csv", recent)
    assert_equal(len(read_recent("publicrules")), 0)
    assert_false(file_exists(config_dir("publicrules") + "/settings.txt"), "public mode wrote a settings file")
    public(False)
    write_setting("publicrules", "skin", "dark")
    assert_equal(read_setting("publicrules", "skin", "light"), "dark")  # (a desktop keeps them)
    print("visitor paths and files: ok")


def choices() raises:
    var shown = VStack(Dropdown(["a", "b"], 0, 7))
    var at = -1
    for i in range(len(shown.nodes)):
        if shown.nodes[i].msg == 7:
            at = i
    assert_true(at >= 0, "no dropdown node")
    var e = control_event(shown, at, False, "anything", 1)
    assert_equal(e.message, 7)
    assert_equal(e.text, "b")  # (the option's text from the screen, not the sender)
    assert_equal(control_event(shown, at, False, "", 2).message, 0)  # (a number no option has: no event)
    assert_equal(control_event(shown, at, False, "", -1).message, 0)
    assert_equal(control_event(shown, len(shown.nodes), False, "", 0).message, 0)  # (no such node)
    print("control_event's choices: ok")


def peak_mb() -> Int:
    try:
        var text: String
        with open("/proc/self/status", "r") as f:
            text = f.read()
        for line in text.split("\n"):
            if line.startswith("VmHWM:"):
                return Int(String(String(String(line[byte = 6 :]).strip()).split(" ")[0])) // 1024
    except:
        pass
    return 0


def land(mut work: TableWork) raises -> Bool:
    var waited = 0
    while waited < 120_000:
        var a = work.take_answer()
        if a:
            return True
        if not work.query:
            return False
        sleep(0.01)
        waited += 10
    return False


def answers(folder: String) raises:
    """Round 4: an answer's bytes (columns × rows) are budgeted, kept answers count in the visitor's tables, and answers
    are capped: the review's 400 columns over 1M rows took ~4.8 GB."""
    public(True)
    assert_equal(answer_width("SELECT a, b, c FROM t", 10), 3)
    assert_equal(answer_width("SELECT COUNT(*), f(x, y) FROM t", 10), 2)
    assert_equal(answer_width("SELECT * FROM t", 10), 10)
    assert_equal(answer_width("SELECT t.*, x FROM t", 7), 8)
    assert_equal(answer_width("-- a, b\nSELECT 'a,b', (SELECT 1 FROM u) FROM t", 3), 2)
    assert_equal(answer_width("SELECT * FROM (SELECT a, b, c, d FROM t) AS s", 2), 4)  # (round 5: the inner list's width)
    _ = setenv("MOJOUI_QUERY_S", "60", True)
    _ = setenv("MOJOUI_QUESTION_WAIT_S", "1", True)
    var path = folder + "/public_rules_wide.csv"
    var out = String("id,v\n")
    for i in range(1_000_000):
        out += String(i) + "," + String(i % 997) + "\n"
    with open(path, "w") as f:
        f.write(out)
    var pal = liquid_palette()
    var tables = TableCards(4100, 230, 4)
    var page = Sheet(read_table(path).table, False)
    var work = TableWork()
    var cols = String("")
    for i in range(400):
        cols += ("" if i == 0 else ", ") + "v AS c" + String(i)
    with open("/proc/self/clear_refs", "w") as f:  # (5: the peak starts again from now)
        f.write("5")
    var before = peak_mb()
    assert_true(work.ask(tables, "SELECT " + cols + " FROM wide", "wide", page, "Q", pal), work.problem)
    assert_false(land(work), "400 columns of 1M rows were kept")
    var grew = peak_mb() - before
    assert_true(work.problem.find("would take more than").or_else(-1) >= 0, work.problem)
    assert_true(grew < 600, "the refused wide answer took " + String(grew) + " MB at its peak")
    # round 5: 40 columns behind a subquery's SELECT * (the outer list says 1), and strings the question builds
    var forty = String("")
    for i in range(40):
        forty += ("" if i == 0 else ", ") + "v AS c" + String(i)
    var tail = String("")
    for _ in range(50):
        tail += "0123456789"
    var cases: List[String] = ["SELECT * FROM (SELECT " + forty + " FROM wide) AS s",
                               "SELECT CAST(id AS TEXT) || '" + tail + "' AS s FROM wide"]
    for q in cases:
        with open("/proc/self/clear_refs", "w") as f:
            f.write("5")
        before = peak_mb()
        assert_true(work.ask(tables, q, "wide", page, "Q", pal), work.problem)
        assert_false(land(work), "an answer past 64 MB was kept: " + String(q[byte=0:60]))
        grew = peak_mb() - before
        assert_true(work.problem.find("would take more than").or_else(-1) >= 0 or work.problem.find("could take more than").or_else(-1) >= 0, work.problem)
        assert_true(grew < 400, "a refused answer took " + String(grew) + " MB at its peak: " + String(q[byte=0:60]))
    # a string-building answer over a small table lands (over the 1M-row one it's refused before it runs: its worst case)
    var small_path = folder + "/public_rules_small.csv"
    var small_out = String("id,v\n")
    for i in range(5000):
        small_out += String(i) + "," + String(i % 97) + "\n"
    with open(small_path, "w") as f:
        f.write(small_out)
    var small = Sheet(read_table(small_path).table, False)
    assert_true(work.ask(tables, "SELECT CAST(id AS TEXT) || '-x' AS s FROM small", "small", small, "S", pal), work.problem)
    assert_true(land(work), "a small string answer didn't land: " + work.problem)
    # an answer within the budget lands; with MOJOUI_ANSWERS=1 the next is refused until it's removed
    _ = setenv("MOJOUI_ANSWERS", "1", True)
    assert_true(work.ask(tables, "SELECT id, v FROM wide WHERE id < 200000", "wide", page, "A1", pal), work.problem)
    var got = work.take_answer()
    var waited = 0
    while not got and waited < 60_000:
        sleep(0.01)
        waited += 10
        got = work.take_answer()
    assert_true(Bool(got), work.problem)
    _ = tables.adopt(got.take().take_card(), 0, 0, 400, 300)
    assert_false(work.ask(tables, "SELECT id FROM wide WHERE id < 10", "wide", page, "A2", pal), "a second answer past MOJOUI_ANSWERS=1")
    assert_true(work.problem.find("answers on the page").or_else(-1) >= 0, work.problem)
    # kept answers count in the visitor's tables: the kept one is 3.2 MB (200,000 rows × 2 columns); a 3 MB budget for
    # the visitor leaves no room only if it's counted (round 5: the old check passed either way, with a budget of 0)
    _ = setenv("MOJOUI_ANSWERS", "8", True)
    _ = setenv("MOJOUI_VISITOR_TABLES_MB", "3", True)
    assert_false(work.ask(tables, "SELECT id FROM wide WHERE id < 10", "wide", page, "A3", pal), "a question past the visitor's tables: the kept answer wasn't counted")
    assert_true(work.problem.find("Your tables and answers").or_else(-1) >= 0, work.problem)
    _ = setenv("MOJOUI_VISITOR_TABLES_MB", "384", True)
    public(False)
    print("answers: ok (400 columns, 40 behind a subquery and built strings refused at small peaks; real sizes counted; the answer cap and the visitor's budget hold)")


def round6(folder: String) raises:
    """Round 6: strings built from two large dictionaries (the engine makes a word per combination, whatever the rows);
    export names from cells; video paths from cells."""
    public(True)
    _ = setenv("MOJOUI_QUESTION_WAIT_S", "1", True)
    var path = folder + "/public_rules_pairs.csv"
    var pad = String("")
    for _ in range(700):
        pad += "abcdefghij"
    var out = String("w,v\n")
    for i in range(1023):
        out += "w" + String(i) + pad + ",v" + String(i) + pad + "\n"
    with open(path, "w") as f:
        f.write(out)
    var pal = liquid_palette()
    var tables = TableCards(4100, 230, 4)
    var page = Sheet(read_table(path).table, False)
    var work = TableWork()
    with open("/proc/self/clear_refs", "w") as f:
        f.write("5")
    var before = peak_mb()
    assert_true(work.ask(tables, "SELECT w || v AS s FROM pairs", "pairs", page, "P", pal), work.problem)
    assert_false(land(work), "strings from 1,023 × 1,023 words of 7 KB were built")
    var grew = peak_mb() - before
    assert_true(work.problem.find("joins words from large lists").or_else(-1) >= 0, work.problem)
    assert_true(grew < 100, "the refused pairs question took " + String(grew) + " MB at its peak")
    assert_true(work.ask(tables, "SELECT w || '-' AS s FROM pairs", "pairs", page, "P1", pal), work.problem)  # (one list: lands)
    assert_true(land(work), "one dictionary's words with a suffix didn't land: " + work.problem)
    # export names from a cell's words
    assert_equal(safe_name("../../../g62escaped", "row-1"), "g62escaped")
    assert_equal(export_path("/tmp/pack", "../../../g62escaped", ".pdf", "row-1"), "/tmp/pack/g62escaped.pdf")
    assert_equal(export_path("/tmp/pack", "...", ".pdf", "row-7"), "/tmp/pack/row-7.pdf")
    assert_equal(export_path("/tmp/pack", "F00118", ".mp4", "row-1"), "/tmp/pack/F00118.mp4")
    assert_equal(export_path("/tmp/pack/", "a/b\\c d", ".pdf", "r"), "/tmp/pack/abcd.pdf")
    # video paths from cells: the starter and the visitor's own folders only
    _ = setenv("OMX_STARTER", "/data/robot", True)
    var own: List[String] = ["/tmp/omx/documents/abc", "/tmp/omx/uploads/abc"]
    assert_true(media_path_ok("/data/robot/clips/F00118.mp4", own))
    assert_true(media_path_ok("/tmp/omx/uploads/abc/x/clip.mp4", own))
    assert_false(media_path_ok("/home/someone/secret.mp4", own), "a server path outside the starter played")
    assert_false(media_path_ok("/data/robot/../../etc/x.mp4", own))
    assert_false(media_path_ok("/tmp/omx/uploads/abcd/clip.mp4", own))
    public(False)
    assert_true(media_path_ok("/home/someone/secret.mp4", own))  # (a desktop: anywhere)
    _ = setenv("OMX_SERVER", "1", True)  # (a team's server is other people's too: L1's review, round 2)
    assert_false(media_path_ok("/home/someone/secret.mp4", own), "a team's server: a path outside the starter played")
    assert_false(media_path_ok("/home/someone/secret.mp4#t=0,1", own), "a team's server: a part of a video outside the starter played")
    assert_true(media_path_ok("/data/robot/clips/F00118.mp4#t=0,1", own) and media_path_ok("/tmp/omx/uploads/abc/x/clip.mp4", own))
    _ = setenv("OMX_SERVER", "", True)
    print("round 6: ok (two 1,023-word lists refused at +" + String(grew) + " MB; export names stay in their folder; videos only from the starter and the visitor's folders)")


def main() raises:
    var folder = getenv("PUBLIC_RULES_DIR", "build/test_public_rules.d")
    makedirs(folder, exist_ok=True)
    sql_rules()
    places()
    paths_and_files(folder)
    choices()
    parking(folder)
    answers(folder)
    round6(folder)
    print("public rules: ok")
