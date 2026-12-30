# mojoui.pastefile: where a host writes a picture pasted from the clipboard, and how the app lets it go (goal 84, the
# goal 82 review). A pasted picture has no file of its own, so the host (GTK's on_paste_texture, AppKit's pasted_picture)
# writes it as a PNG and hands the path to the app as PASTE_FILE; the app copies what it keeps (pnote's media store) and
# then calls release_paste(path), which deletes it.
#
#   var path = paste_png_path()     # <private folder>/paste-<pid>-<n>.png, or "" when no private folder can be had
#   … the app copies the picture …
#   _ = release_paste(path)         # deletes it; a path that isn't one of ours (a file copied in the file manager, which
#                                   # comes through PASTE_FILE too) is never touched
#
# The private folder: $XDG_RUNTIME_DIR/mojoui-paste (Linux's per-user runtime folder: 0700, on tmpfs, emptied at
# logout), else $TMPDIR/mojoui-paste-<uid> (a Mac's per-user /var/folders/…/T/), else /tmp/mojoui-paste-<uid>; made with
# mode 0700 and refused unless it is a real folder (not a symlink) owned by this user with no access for anyone else:
# another user who made the name first in /tmp gets nothing (the paste says it couldn't be written). Each file is 0600.
# Before: /tmp/mojoui-paste-<pid>-<n>.png, 0644, never deleted (anyone on the machine could read what was pasted).

from std.os import getenv
from std.ffi import c_int, c_uint
from std.sys import CompilationTarget
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.watch import _c  # (libc by address: a program may declare a C function only once, and others declare these)

comptime PASTE_PREFIX = "paste-"


def _uid() -> Int:
    return Int(_c[c_uint]("getuid"))


def owner_and_mode(path: String) -> Tuple[Int, Int]:
    """(uid, st_mode) of the entry itself (a symlink answers as a symlink, never as what it points at); (-1, -1) when it
    can't be read."""
    var p = path
    comptime if CompilationTarget.is_macos():
        var st = List[Int](length=24, fill=0)  # struct stat (64-bit inodes): st_mode u16 at byte 4, st_uid u32 at byte 16
        var rc = Int(_c[c_int]("lstat", Int(p.as_c_string_span().ptr()), Int(st.unsafe_ptr())))
        _ = p.byte_length()
        var out = (Int(st[2] & 0xFFFFFFFF), Int((st[0] >> 32) & 0xFFFF)) if rc == 0 else (-1, -1)
        _ = len(st)
        return out
    var stx = List[Int](length=32, fill=0)  # struct statx: stx_uid u32 at byte 20, stx_mode u16 at byte 28
    var rc = Int(_c[c_int]("statx", c_int(-100), Int(p.as_c_string_span().ptr()), c_int(0x100), c_int(0x7FF), Int(stx.unsafe_ptr())))
    _ = p.byte_length()  # (AT_FDCWD, AT_SYMLINK_NOFOLLOW, STATX_BASIC_STATS)
    var out = (Int((stx[2] >> 32) & 0xFFFFFFFF), Int((stx[3] >> 32) & 0xFFFF)) if rc == 0 else (-1, -1)
    _ = len(stx)
    return out


def private_dir_ok(path: String) -> Bool:
    """A real folder (not a symlink), owned by this user, that nobody else may enter or read."""
    var om = owner_and_mode(path)
    return om[0] == _uid() and (om[1] & 0o170000) == 0o040000 and (om[1] & 0o077) == 0


def paste_dir() -> String:
    """The private folder for pasted pictures (made 0700 on first use); "" when none can be had safely."""
    var base: String
    var name: String
    var run = getenv("XDG_RUNTIME_DIR", "")
    if run != "" and private_dir_ok(run):
        base = run
        name = "mojoui-paste"
    else:
        base = getenv("TMPDIR", "/tmp")
        name = "mojoui-paste-" + String(_uid())
    while base.endswith("/") and base.byte_length() > 1:
        var cut = String(base[byte = 0 : base.byte_length() - 1])
        base = cut^
    var dir = base + "/" + name
    var d = dir
    _ = _c[c_int]("mkdir", Int(d.as_c_string_span().ptr()), c_uint(0o700))  # (mkdir isn't variadic)
    _ = d.byte_length()
    if not private_dir_ok(dir):
        var om = owner_and_mode(dir)
        if om[0] == _uid() and (om[1] & 0o170000) == 0o040000:  # (ours, a real folder, too open: an older umask): close it
            _ = libc.chmod(dir, 0o700)
        if not private_dir_ok(dir):
            return ""
    return dir^


def paste_png_path() -> String:
    """A fresh file name for a pasted picture in the private folder; "" when there is no private folder."""
    var dir = paste_dir()
    if dir == "":
        return ""
    return dir + "/" + PASTE_PREFIX + String(libc.getpid()) + "-" + String(now_ns()) + ".png"


def written_paste(path: String) -> Bool:
    """After the host wrote the file: made 0600 (the platform's writer used the umask). False when it isn't there."""
    return libc.chmod(path, 0o600) == 0


def is_paste_file(path: String) -> Bool:
    """One of ours: a direct child of the private folder named paste-….png (no "/" or ".." after the folder)."""
    var dir = paste_dir()
    if dir == "" or not path.startswith(dir + "/"):
        return False
    var rest = String(path[byte = dir.byte_length() + 1 :])
    return rest.startswith(PASTE_PREFIX) and rest.endswith(".png") and rest.find("/").or_else(-1) < 0 and rest.find("..").or_else(-1) < 0


def release_paste(path: String) -> Bool:
    """The app has copied a pasted picture: its file goes. Any other path (a file the person copied, a dropped one) is left
    alone. True when a file of ours was removed."""
    if not is_paste_file(path):
        return False
    return libc.unlink(path) == 0
