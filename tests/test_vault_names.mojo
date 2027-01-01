# Personal Note's import of a vault whose notes all lie under a name that isn't UTF-8: it says so, not only that there are none;
# the same for a note whose text can't be read.
#   scripts/mxbuild.sh tests/test_vault_names.mojo -I examples/pnote -o build/test_vault_names && build/test_vault_names
from std.testing import assert_true

from mojoui.archive import read_folder
from mojoui.files import remove_tree
from mojoui.sqlite import Database

from folderkit import UEB, folder, put, whole
from pnport import import_vault


def main() raises:
    var dir = folder("vault")
    put(dir, String(UEB) + "/one.md")
    put(dir, String(UEB) + "/two.md")
    var db = Database(":memory:")
    var said = String("")
    try:
        _ = import_vault(db, dir, read_folder(dir))
    except e:
        said = String(e)
    whole(said)
    assert_true("2 skipped" in said and "rename it" in said, said)
    remove_tree(dir)
    for note in [(String("a.md"), String("caf\\351"), String("a.md: its text isn't UTF-8")), (String("x.canvas"), String("not JSON"), String("x.canvas: not a JSON Canvas"))]:  # (a note that is there, and can't be read)
        dir = folder("vault")
        put(dir, note[0], note[1])
        said = String("")
        try:
            _ = import_vault(db, dir, read_folder(dir))
        except e:
            said = String(e)
        whole(said)
        assert_true("1 skipped" in said and note[2] in said and "No .canvas" not in said, said)
        remove_tree(dir)
    print("vault names: ok")
