# Who reads a folder holding names that aren't UTF-8, or a bag whose metadata.yaml isn't: each says what it left out, and none
# stops the program (D-12632). Only calls that were there before, so the code before builds this too: each part run by itself
# shows that reader's fault there.
#   scripts/mxbuild.sh tests/test_folder_readers.mojo -o build/test_folder_readers && CUDA_VISIBLE_DEVICES="" build/test_folder_readers [part]
from std.os import setenv
from std.sys import argv
from std.testing import assert_equal, assert_true

from mojoui.archive import read_folder
from mojoui.bag import bag_splits, metadata_files
from mojoui.files import remove_tree
from mojoui.fleet import read_fleet
from mojoui.migrate import Migrations
from mojoui.plugins import find_plugins
from mojoui.process import output

from folderkit import BILL, DATA, RUN, UEB, folder, put, whole

comptime PARTS = ["fleet", "metadata", "import", "plugins", "migrations", "environment"]


def fleet() raises:
    """A folder of bags, none of them one inside: the error lists every one, those with such a name too, and a folder that can't
    be opened."""
    var dir = folder("fleet")
    put(dir, "walk/walk_0.mcap")
    put(dir, String(DATA) + "/run.mcap")
    put(dir, String(RUN) + ".MCAP")
    put(dir, String(BILL) + "/notes.txt")
    put(dir, "inner/" + String(RUN) + ".db3")
    put(dir, "shut/shut_0.mcap")
    _ = output(["chmod", "000", dir + "/shut"])
    var said = String("")
    try:  # (it raises: no run is left)
        _ = read_fleet(dir)
    except e:
        said = String(e)
    _ = output(["chmod", "700", dir + "/shut"])
    whole(said)
    assert_equal(len(said.split("rename it")) - 1, 3, said)
    assert_true("/shut: couldn't be opened" in said, said)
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
    put(dir, "shut/four.md")
    _ = output(["chmod", "000", dir + "/shut"])
    set = read_folder(dir)
    _ = output(["chmod", "700", dir + "/shut"])
    assert_equal(len(set), 1)
    assert_equal(len(set.skipped), 4, "the folder that can't be opened is one of them")
    assert_true("shut/: couldn't be opened" in ", ".join(set.skipped), ", ".join(set.skipped))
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
    put(dir, "001_first.sql", "-- up\\nCREATE TABLE a(b);\\n")
    assert_equal(len(Migrations.from_dir(dir).list), 1)
    put(dir, "002_" + String(UEB) + ".sql", "-- up\\nCREATE TABLE c(d);\\n")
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
    print("folder readers:", part, flush=True)
    if part == "fleet":
        fleet()
    elif part == "metadata":
        metadata()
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
    print("folder readers: ok")
