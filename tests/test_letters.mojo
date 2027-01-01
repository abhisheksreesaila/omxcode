# Text in any alphabet, everywhere the framework cuts text by bytes (D-12626): a cut in the middle of a character stops the
# program (release builds too, nothing catches it), and every one here did, until mojoui.utf8's helpers cut them all. Without
# an argument every part runs; with a part's name only that one (a stop then names its part by itself).
#   scripts/mxbuild.sh tests/test_letters.mojo -o build/test_letters && CUDA_VISIBLE_DEVICES="" build/test_letters [part]
from std.os import getenv, makedirs
from std.sys import argv
from std.testing import assert_equal, assert_true, assert_false

from mojoui import libc
from mojoui.a2ui import A2ui, BASIC_CATALOG
from mojoui.agentedit import _count
from mojoui.archive import read_folder
from mojoui.bag import MsgTypes
from mojoui.canvas import rgba
from mojoui.csvio import read_csv
from mojoui.dictation import DictationText
from mojoui.fleetjobs import not_read
from mojoui.handoff import export_name
from mojoui.links import Links
from mojoui.migrate import Migrations
from mojoui.notesshell import Boxes
from mojoui.pageink import PageInk
from mojoui.pagesheet import PageSheet
from mojoui.robotsearch import robot_name
from mojoui.scene import Scene
from mojoui.script import _short
from mojoui.sheet import Sheet
from mojoui.speech import SpeechEvent, FINAL
from mojoui.sqlite import Database
from mojoui.telemetrychart import family_title
from mojoui.textedit import Pos, TextEdit
from mojoui.timeseries import metric_label
from mojoui.watch import list_dir

comptime PARTS = ["labels", "names", "links", "speech", "caret", "composing", "ink", "formula", "bag", "fleet", "agent", "files", "database",
                  "edits", "migrations"]
comptime WORDS = ["é", "日本語", "😀", "İ", "öldruck", "", "e\u0301"]  # (one to four bytes a letter, small letters longer than the capital, none)


def folder(name: String) raises -> String:
    var dir = getenv("TMPDIR", "/tmp") + "/mojoui-letters-" + String(libc.getpid()) + "-" + name
    makedirs(dir, exist_ok=True)
    return dir


def whole(text: String) raises:
    """Every byte of `text` belongs to a character."""
    _ = String(from_utf8=text.as_bytes())


def labels() raises:
    """A label starts with a whole letter, large when it has one."""
    assert_equal(metric_label("öldruck"), "Öldruck")
    assert_equal(metric_label("日本_語"), "日本 語")
    assert_equal(family_title("öldruck_vel"), "Öldruck velocity")
    assert_equal(robot_name("机械臂"), "机械臂")
    assert_equal(robot_name("épaule"), "Épaule")
    for w in materialize[WORDS]():
        whole(metric_label(w) + family_title(w) + robot_name(w))


def names() raises:
    """A long name shortened to a size in bytes, at every place its cut can fall."""
    for w in materialize[WORDS]():
        for before in range(5):  # (the cut moves through the character)
            var long = String("a") * before + w * 60
            whole(_short(long))
            assert_true(_short(long).byte_length() <= 76, "short: " + _short(long))
            whole(export_name("/nowhere", long, 1_800_000_000))
    assert_equal(_short("日本語"), "日本語")


def links() raises:
    """A link's completions when the small letters are longer than the capitals, and a chip for a long name."""
    var l = Links()
    l.know_card("DENİZLİ", ["şehir", "İl"])
    l.know_card("STRAẞE", ["größe"])
    l.know_card("телеметрия_очень_длинное_название_карточки", ["температура_охлаждающей_жидкости_двигателя"])
    var got = l.complete("DENİZLİ.")
    assert_equal(len(got), 2)
    assert_equal(got[0].text, "DENİZLİ.şehir ")
    assert_equal(l.complete("DENİZLİ.ş")[0].text, "DENİZLİ.şehir ")
    assert_equal(l.complete("STRAẞE.g")[0].text, "STRAẞE.größe ")
    for room in range(60, 130):
        l.chip_room = room
        for draft in ["т", "телеметрия_очень_длинное_название_карточки."]:
            l.draft = String(draft)
            var v = l.chips()
            for ref n in v.nodes:
                whole(n.text)


def speech() raises:
    """The word after a whole letter outside ASCII gets its space."""
    for before in ["un café", "日本語", "a😀"]:
        var d = DictationText()
        d.start(before)
        assert_equal(d.hear(SpeechEvent(FINAL, "bon café", 0, 0, 0)).commit, " bon café", String(before))
        assert_equal(d.hear(SpeechEvent(FINAL, "encore", 0, 0, 0)).commit, " encore")
    var d = DictationText()
    d.start("")
    assert_equal(d.hear(SpeechEvent(FINAL, "été", 0, 0, 0)).commit, "été")


def caret() raises:
    """A kept place that is inside a character now: typing there goes before that character."""
    for byte in range(-1, 12):
        var e = TextEdit("日本語")
        e.move_to(Pos(0, byte), False)
        assert_true(e.caret.byte % 3 == 0 and e.caret.byte <= 9, String(byte) + " -> " + String(e.caret.byte))
        e.insert("é", 0)
        whole(e.paras[0])
        assert_equal(e.paras[0].byte_length(), 11)
    var e = TextEdit("é")
    e.move_to(Pos(0, 1), False)
    e.insert("x", 0)
    assert_equal(e.paras[0], "xé")


def composing() raises:
    """A page with marks on its words while a letter is being composed before them (´ then e; kana; a dictated half line)."""
    for held in ["´", "に", "にほ", "un café é", ""]:
        var p = PageSheet()
        p.text_w = 300
        p.set_markdown("日本語 é некоторые слова 😀 here\nlast é line")
        p.ink.add("red", [0, 0, 10, 2], 10, 12, 0, 0)
        p.ink.add("red", [0, 0, 10, 2], 3, 6, 0, 0)
        for byte in [0, 3, 9]:
            p.ed.move_to(Pos(0, byte), False)
            p.preedit = String(held)
            var sc = Scene(800, 600, 1.0)
            var bx = Boxes()
            p.draw(sc, bx, 10, 66, 780, 580, 1, "", rgba(255, 255, 255), 14)
            for i in range(2):
                assert_true(p.mark_origin(i)[2], "a mark keeps its word")
            for y in range(70, 200, 12):
                for x in range(0, 780, 9):
                    var at = p.hit(Float64(x), Float64(y))[0]
                    whole(String(p.ed.paras[at.para][byte = : at.byte]))
            p.vertical(1, False)
            p.line_edge(True, False)
            whole(String(p.ed.paras[p.ed.caret.para][byte = : p.ed.caret.byte]))


def ink() raises:
    """Words change into others that share bytes of a letter with them: the marks stay on whole letters."""
    var pairs = [("це чого", "Їого"), ("é", "è"), ("aéb", "aèb"), ("日本", "日末"), ("😀x", "😁x"), ("жé", "é"), ("é", "")]
    for ref pair in pairs:
        var k = PageInk()
        k.follow(pair[0])
        var from_ = 0
        for letter in pair[0].codepoint_slices():  # (a mark on each letter)
            k.add("red", [0, 0, 1, 1], from_, from_ + letter.byte_length(), 0, 0)
            from_ += letter.byte_length()
        k.follow(pair[1])
        for ref m in k.marks:
            if m.pos >= 0:
                whole(String(pair[1][byte = m.pos :]))
                whole(String(pair[1][byte = : m.end]))


def formula() raises:
    """A letter the engine's formula reader can't take: a message in the box, and the formula after it works (D-12629)."""
    var path = folder("formula") + "/p.csv"
    with open(path, "w") as f:
        f.write("price,Öldruck\n2,3\n4,5\n")
    var s = Sheet(read_csv(path).table, False)
    for text in ["total = price × 2", "total = Öldruck + 1", "total = price * 2 é", "total = price - ２", "total = 😀"]:
        var said = String("")
        try:
            _ = s.formula(text)
        except e:
            said = String(e)
        assert_true(said != "", "no message for " + String(text))
        whole(said)
    _ = s.formula("größe = price * 2")
    assert_equal(s.plain_text(s.index("größe"), 1), "8")


def bag() raises:
    """A recording's message types, cut short or with other letters."""
    for text in ["float64[é data", "float64[日本] data", "é[3] data", "float64[3 data", "float64[] é", "é"]:
        try:
            _ = MsgTypes("pkg/msg/A", text)
        except e:
            whole(String(e))


def fleet() raises:
    """A run's reasons in another language, whole or cut."""
    var path = folder("fleet") + "/runs.csv"
    with open(path, "w") as f:
        f.write('run,skipped\na,"/imu (読めない); /gps (é); rest"\nb,/imu (読) め\nc,/é\nd,\n')
    var got = not_read(Sheet(read_csv(path).table, False))
    assert_true(len(got) >= 2)
    for ref t in got:
        whole(t.topic + t.reason)


def agent() raises:
    """An agent's surface: a date written in Japanese, and a text that is one quote."""
    for value in ["2026年12月31日", "2026-12-31T10:00", "日", ""]:
        var a = A2ui(40_000, 3000)
        assert_equal(a.apply('{"version":"1.0","createSurface":{"surfaceId":"s","catalogId":"' + BASIC_CATALOG + '","dataModel":{"d":"' + String(value)
                             + '"},"components":[{"id":"root","component":"DateTimeInput","label":"é","enableDate":true,"value":{"@path":"/d"}}]}}'), "")
        for k in range(len(a.surfaces)):
            whole(a.view(k).nodes[0].text)
        # picking a day keeps the time behind a date, and nothing of what isn't one
        assert_true(a.surfaces[0].edit(0, '"2027-01-05"'))
        assert_equal(a.surfaces[0].at("/d"), '"2027-01-05T10:00"' if String(value).startswith("2026-12") else '"2027-01-05"', String(value))
    for lone in ["'", '\\"', "'é", "é'"]:
        var a = A2ui(40_000, 3000)
        _ = a.apply('{"version":"1.0","createSurface":{"surfaceId":"s","catalogId":"' + BASIC_CATALOG
                    + '","components":[{"id":"root","component":"Text","text":{"@call":"formatString","args":{"value":"${formatNumber(value: ' + String(lone)
                    + ')}"}}}]}}')
        for k in range(len(a.surfaces)):
            _ = a.view(k)


def files() raises:
    """A file name that isn't UTF-8 (Linux allows any bytes): the folder is still read, and the file is said."""
    var dir = folder("files")
    with open(dir + "/日記.txt", "w") as f:
        f.write("a")
    var raw = List[UInt8]((dir + "/a").as_bytes())
    for b in [0xE9, 0x2E, 0x74, 0x78, 0x74, 0]:
        raw.append(UInt8(b))
    var fd = libc._sym("creat")
    assert_true(fd != 0)
    from mojoui.watch import _c
    _ = libc.close(_c[Int]("creat", Int(raw.unsafe_ptr()), 0o644))
    _ = len(raw)
    var got = list_dir(dir)
    assert_equal(len(got), 2)
    var set = read_folder(dir)
    assert_equal(len(set), 1)
    assert_equal(len(set.skipped), 1)
    whole(set.skipped[0])


def database() raises:
    """Bytes in a text column that aren't text."""
    var db = Database(folder("database") + "/a.db")
    var st = db.prepare("SELECT CAST(X'41C3' AS TEXT), 'é', CAST(X'80' AS TEXT)")
    assert_true(st.step())
    assert_equal(st.text(0), "A\uFFFD")
    assert_equal(st.text(1), "é")
    whole(st.text(2))


def edits() raises:
    """An agent's edit counts the places of a word it replaces."""
    assert_equal(_count("ééé", "é"), 3)
    assert_equal(_count("日本日本", "日本"), 2)
    assert_equal(_count("aaa", "aa"), 2)
    assert_equal(_count("é", ""), 0)


def migrations() raises:
    """A file in the migrations folder whose number isn't one."""
    var dir = folder("migrations")
    with open(dir + "/00é_first.sql", "w") as f:
        f.write("CREATE TABLE a(b)")
    try:
        _ = Migrations.from_dir(dir)
    except e:
        whole(String(e))


def run(part: String) raises:
    print("letters:", part, flush=True)
    if part == "labels":
        labels()
    elif part == "names":
        names()
    elif part == "links":
        links()
    elif part == "speech":
        speech()
    elif part == "caret":
        caret()
    elif part == "composing":
        composing()
    elif part == "ink":
        ink()
    elif part == "formula":
        formula()
    elif part == "bag":
        bag()
    elif part == "fleet":
        fleet()
    elif part == "agent":
        agent()
    elif part == "files":
        files()
    elif part == "database":
        database()
    elif part == "edits":
        edits()
    elif part == "migrations":
        migrations()
    else:
        raise Error("no part called " + part)


def main() raises:
    if len(argv()) > 1:
        run(String(argv()[1]))
    else:
        for part in materialize[PARTS]():
            run(String(part))
    print("letters: ok")
