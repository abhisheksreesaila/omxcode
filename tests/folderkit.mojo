# For the tests of folders that hold names which aren't UTF-8 (test_folders, test_folder_readers, test_vault_names): a folder of
# the test's own, and files in it under any bytes.
from std.os import getenv, makedirs

from mojoui import libc
from mojoui.process import output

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
    _ = output(["sh", "-c", 'f="$1/$(printf "$2")"; mkdir -p "$(dirname "$f")"; printf -- "$3" > "$f"', "put", dir, name, text])


def whole(text: String) raises:
    """Every byte of `text` belongs to a character."""
    _ = String(from_utf8=text.as_bytes())
