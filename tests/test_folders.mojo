# Folders holding names that aren't UTF-8 (D-12632). Linux takes any bytes as a name, and an old archive leaves some in
# Shift-JIS or Latin-1; a String made of them stops the program at the first cut beside one, and nothing catches that. So every
# reader of a folder gives the names that are text and says which it left out. Without an argument every part runs; with a
# part's name only that one (a stop then names its part by itself). The readers that say it without a new call of their own (a
# fleet, a bag's metadata, an import, plugins, migrations) are in test_folder_readers.mojo, which the code before also builds.
#   scripts/mxbuild.sh tests/test_folders.mojo -o build/test_folders && CUDA_VISIBLE_DEVICES="" build/test_folders [part]
from std.os.path import isdir
from std.sys import argv
from std.testing import assert_equal, assert_true

from mojoui.documentset import documents_in
from mojoui.files import file_name, remove_tree
from mojoui.fleet import bag_folders
from mojoui.folder import names_in, odd_words, left_words
from mojoui.notes import notes_in
from mojoui.process import output
from mojoui.watch import list_dir, walk_files

from folderkit import BILL, DATA, RUN, UEB, folder, put, whole

comptime PARTS = ["names", "pdfs", "bags", "shut", "walk", "notes"]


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
    remove_tree(dir)


def shut() raises:
    """A folder that can't be opened may hold a bag: it is named, and not taken for one."""
    var dir = folder("shut")
    put(dir, "walk/walk_0.mcap")
    put(dir, "run2/run2_0.mcap")
    _ = output(["chmod", "000", dir + "/run2"])
    var left_out = List[String]()
    var found = bag_folders(dir, left_out)
    _ = output(["chmod", "700", dir + "/run2"])
    assert_equal(len(found), 1)
    assert_equal(", ".join(left_out), dir + "/run2: couldn't be opened")
    assert_equal(left_words(left_out), left_out[0])
    assert_equal(left_words(["a", "b", "c", "d", "e"]), "a; b; c; and 2 more")
    remove_tree(dir)


def notes() raises:
    """A folder of notes: the ones with such a name are counted, a hidden one isn't."""
    var dir = folder("notes")
    put(dir, "a.md")
    put(dir, String(UEB) + ".md")
    put(dir, ".hidden/" + String(UEB) + ".md")
    put(dir, String(UEB) + ".pdf")
    var found = notes_in(dir)
    assert_equal(", ".join(found[0]), "a.md")
    assert_equal(found[1], 1)
    remove_tree(dir)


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


def run(part: String) raises:
    print("folders:", part, flush=True)
    if part == "names":
        names()
    elif part == "pdfs":
        pdfs()
    elif part == "bags":
        bags()
    elif part == "shut":
        shut()
    elif part == "walk":
        walk()
    elif part == "notes":
        notes()
    else:
        raise Error("no part called " + part)


def main() raises:
    if len(argv()) > 1:
        run(String(argv()[1]))
    else:
        for part in materialize[PARTS]():
            run(String(part))
    print("folders: ok")
