# Folders holding names that aren't UTF-8 (D-12632). Linux takes any bytes as a name, and an old archive leaves some in
# Shift-JIS or Latin-1; a String made of them stops the program at the first cut beside one, and nothing catches that. So every
# reader of a folder gives the names that are text and says which it left out. Without an argument every part runs; with a
# part's name only that one (a stop then names its part by itself).
#   scripts/mxbuild.sh tests/test_folders.mojo -o build/test_folders && CUDA_VISIBLE_DEVICES="" build/test_folders [part]
from std.os import getenv, makedirs, setenv
from std.os.path import isdir
from std.sys import argv
from std.testing import assert_equal, assert_true

from mojoui import libc
from mojoui.archive import read_folder
from mojoui.bag import bag_splits, metadata_files
from mojoui.documentset import documents_in
from mojoui.files import file_name, remove_tree
from mojoui.fleet import bag_folders, read_fleet
from mojoui.folder import names_in, odd_words
from mojoui.migrate import Migrations
from mojoui.plugins import find_plugins
from mojoui.process import output
from mojoui.watch import list_dir, walk_files

comptime PARTS = ["names", "pdfs", "bags", "metadata", "walk", "import", "plugins", "migrations", "environment"]
# (octal, for the shell's printf) Shift-JIS "デー", "走" and "請"; Latin-1 "Üb"
comptime DATA = "\\203f\\201["
comptime RUN = "\\221\\226"
comptime BILL = "\\220\\277"
comptime UEB = "\\334b"


def folder(part: String) raises -> String:
    var dir = getenv("TMPDIR", "/tmp") + "/mojoui-folders-" + String(libc.getpid()) + "-" + part
    makedirs(dir, exist_ok=True)
    return dir


def put(dir: String, name: String, text: String = "x") raises:
    """A file in dir (name's own folders made too); name and text may hold \\ooo bytes."""
    _ = output(["sh", "-c", 'f="$1/$(printf "$2")"; mkdir -p "$(dirname "$f")"; printf "$3" > "$f"', "put", dir, name, text])


def whole(text: String) raises:
    """Every byte of `text` belongs to a character."""
    _ = String(from_utf8=text.as_bytes())


def names() raises:
    var dir = folder("names")
    put(dir, "b.txt")
    put(dir, "a é.txt")
    put(dir, String(DATA) + "/in.txt")
    put(dir, String(RUN) + ".csv")
    var here = names_in(dir)
    assert_equal(len(here.names), 2)
    assert_equal(here.names[0] + ", " + here.names[1], "a é.txt, b.txt")
    assert_equal(len(here.odd), 2)
    assert_equal(len(here.raw), 2)
    for i in range(2):
        whole(here.odd[i])
        assert_true("\uFFFD" in here.odd[i], here.odd[i])
        assert_equal(isdir(dir + "/" + here.raw[i]), not here.odd[i].endswith(".csv"), "raw opens what odd shows")
    assert_equal(odd_words(0), "")
    assert_equal(odd_words(1), "1 file has a name this app can't read: rename it")
    assert_equal(odd_words(2), "2 files have names this app can't read: rename them")
    remove_tree(dir)
    assert_true(not isdir(dir), "a folder goes with whatever it holds")


def pdfs() raises:
    var dir = folder("pdfs")
    put(dir, String(BILL) + ".pdf")
    put(dir, String(BILL) + ".txt")
    var said = String("")
    try:
        _ = documents_in(dir)
    except e:
        said = String(e)
    assert_true(odd_words(1) in said, said)
    put(dir, "INV-1.pdf")
    var left_out = List[String]()
    var files = documents_in(dir, left_out)
    assert_equal(len(files), 1)
    assert_equal(file_name(files[0]), "INV-1.pdf")
    assert_equal(len(left_out), 1, "the PDF, not the text file")
    whole(left_out[0])
    remove_tree(dir)


def bags() raises:
    """A folder of bags: those with such a name are said, and so is one whose file has one; a folder without a bag isn't."""
    var dir = folder("bags")
    put(dir, "walk/walk_0.mcap")
    put(dir, String(DATA) + "/run.mcap")
    put(dir, String(RUN) + ".MCAP")
    put(dir, String(BILL) + "/notes.txt")
    put(dir, "inner/" + String(RUN) + ".db3")
    var left_out = List[String]()
    var found = bag_folders(dir, left_out)
    assert_equal(len(found), 2)
    assert_equal(file_name(found[0]) + ", " + file_name(found[1]), "inner, walk")
    assert_equal(len(left_out), 2)
    for l in left_out:
        whole(l)
        assert_true("rename it" in l, l)
    var said = String("")
    try:  # (none of these is a bag inside: the error lists every one of them)
        _ = read_fleet(dir)
    except e:
        said = String(e)
    whole(said)
    assert_equal(len(said.split("rename it")) - 1, 3, said)
    remove_tree(dir)


def metadata() raises:
    """metadata.yaml names its files in bytes that aren't UTF-8: as a list, on one line, in quotes, and right after the key."""
    var name = String(DATA) + ".mcap"
    for lines in ["relative_file_paths:\\n  - " + name + "\\n", "relative_file_paths: [" + name + "]\\n",
                  'relative_file_paths:\\n  - "' + name + '"\\n', "relative_file_paths:" + name + "\\n  - " + name + "\\n"]:
        var dir = folder("metadata")
        put(dir, "f.mcap")
        put(dir, "metadata.yaml", lines)
        var problems = List[String]()
        var said = String("")
        try:
            _ = bag_splits(dir, problems)
        except e:
            said = String(e)
        whole(said)
        assert_true("rename the file" in said, lines + ": " + said)
        remove_tree(dir)
    var dir = folder("metadata")
    put(dir, "f.mcap")
    put(dir, String(RUN) + ".mcap")
    var problems = List[String]()
    assert_equal(len(bag_splits(dir, problems)), 1)
    assert_equal(len(problems), 1)
    assert_true("rename it" in problems[0], problems[0])
    remove_tree(dir)
    assert_equal(len(metadata_files("relative_file_paths:\n  - é_0.mcap\n")), 1)


def walk() raises:
    """What a first scan finds: a file under such a folder is counted, never handed over as text."""
    var dir = folder("walk")
    put(dir, "a.md")
    put(dir, String(UEB) + "/one.md")
    put(dir, "sub/" + String(UEB) + ".md")
    put(dir, String(UEB) + "/pic.png")
    var left_out = List[String]()
    var found = walk_files(dir, [".md"], left_out)
    assert_equal(len(found), 1)
    assert_equal(len(left_out), 2)
    for l in left_out:
        whole(l)
    var deep = 0
    for ref e in list_dir(dir):  # (a listing keeps the bytes, so a watcher reaches what is inside)
        if e[1]:
            deep += len(list_dir(dir + "/" + e[0]))
    assert_equal(deep, 3)
    remove_tree(dir)


def vault() raises:
    """A vault folder imported: the notes that couldn't come along are counted one by one."""
    var dir = folder("import")
    put(dir, "a.md")
    for n in ["one", "two", "three"]:
        put(dir, String(UEB) + "/" + String(n) + ".md")
    var set = read_folder(dir)
    assert_equal(len(set), 1)
    assert_equal(len(set.skipped), 3)
    for s in set.skipped:
        whole(s)
        assert_true("rename it" in s, s)
    remove_tree(dir)


def plugins() raises:
    var dir = folder("plugins")
    put(dir, String(DATA) + "/plugin.json", "{}")
    var found = find_plugins([dir])
    assert_equal(len(found), 1)
    whole(found[0].name + found[0].dir)
    assert_true("rename the folder" in found[0].problem, found[0].problem)
    remove_tree(dir)


def migrations() raises:
    var dir = folder("migrations")
    put(dir, "001_first.sql", "CREATE TABLE a(b);")
    assert_equal(len(Migrations.from_dir(dir).list), 1)
    put(dir, "002_" + String(UEB) + ".sql", "CREATE TABLE c(d);")
    var said = String("")
    try:
        _ = Migrations.from_dir(dir)
    except e:
        said = String(e)
    assert_true("rename it" in said, said)
    remove_tree(dir)


def environment() raises:
    """A program the app starts gets each value's own bytes: a HOME made readable would be another folder."""
    var odd = List[UInt8]("/home/a".as_bytes())
    odd.append(0xE9)
    _ = setenv("FOLDERS_HOME", String(unsafe_from_utf8=odd))
    var said = output(["sh", "-c", 'printf %s "$FOLDERS_HOME" | od -An -tx1 | tr -d " \\n"'])
    assert_equal(said, "2f686f6d652f61e9")


def run(part: String) raises:
    print("folders:", part, flush=True)
    if part == "names":
        names()
    elif part == "pdfs":
        pdfs()
    elif part == "bags":
        bags()
    elif part == "metadata":
        metadata()
    elif part == "walk":
        walk()
    elif part == "import":
        vault()
    elif part == "plugins":
        plugins()
    elif part == "migrations":
        migrations()
    elif part == "environment":
        environment()
    else:
        raise Error("no part called " + part)


def main() raises:
    if len(argv()) > 1:
        run(String(argv()[1]))
    else:
        for part in materialize[PARTS]():
            run(String(part))
    print("folders: ok")
