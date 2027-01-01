# mojoui.folder: what a folder holds, by names that are text.
#
#   var here = names_in("/home/me/bags")      # raises when it can't be read
#   for n in here.names: ...                   # sorted; each one can be shown, cut and opened
#   if len(here.odd) > 0: say(odd_words(len(here.odd)))   # "2 files have names this app can't read: rename them"
#
# Linux takes any bytes as a name, and an old archive leaves some that aren't UTF-8. The standard library's listdir hands them
# over as they are, and a String made of them stops the program at the first cut beside one (file_name() is such a cut), where
# no `try` helps. So a folder that isn't the app's own is listed here (D-12632): a name that isn't text stays out of `names`
# and is in `odd`, and whoever lists says so on the screen. What only deletes, compares or adds up (a cache, a folder to
# remove) needs every entry by its own bytes: std's listdir, with `# (raw: why)` on its line, which scripts/char_cuts.py asks for.

from std.os import listdir
from mojoui.utf8 import is_text, whole_text


struct Names(Copyable, Movable):
    var names: List[String]  # the names that are text, sorted
    var odd: List[String]  # the others as they read, with U+FFFD: to show, they open nothing
    var raw: List[String]  # those others' own bytes, in odd's order: for the system alone (isdir, names_in), never shown or cut

    def __init__(out self):
        self.names = List[String]()
        self.odd = List[String]()
        self.raw = List[String]()


def names_in(folder: String) raises -> Names:
    """A folder's entries, hidden ones too, without . and .."""
    var out = Names()
    var all = listdir(folder)  # (raw: sorted into the two kinds here)
    sort(all)
    for n in all:
        if is_text(n):
            out.names.append(n)
        else:
            out.odd.append(whole_text(n.as_bytes()))
            out.raw.append(n)
    return out^


def odd_words(n: Int) -> String:
    """What the screen says about n files left out for their names ("" for none)."""
    if n <= 0:
        return String("")
    if n == 1:
        return String("1 file has a name this app can't read: rename it")
    return String(n) + " files have names this app can't read: rename them"


def odd_path(path: String) -> String:
    """One of them, in a list of what wasn't read."""
    return path + ": its name isn't UTF-8 text, so it wasn't read: rename it"


def shut_path(path: String) -> String:
    """A folder that couldn't be listed, in the same list: what it holds isn't known, and that is said."""
    return path + ": couldn't be opened"


def left_words(reasons: List[String]) -> String:
    """What was left out and why, for one message: the first three, then how many more ("" for none)."""
    var out = String("")
    for i in range(min(len(reasons), 3)):
        out += ("; " if i > 0 else "") + reasons[i]
    if len(reasons) > 3:
        out += "; and " + String(len(reasons) - 3) + " more"
    return out
