# mojoui.devicefile (Soak Mission × omxcode): write and read a file and make a folder on every target, iPhone included. Mojo
# 1.2's own file API (std.io open/write) and std.os.mkdir don't compile for iOS: they read errno through get_errno, which
# the standard library refuses on that target. These call libc directly and answer with a Bool instead of raising.
# Writing uses creat() rather than open(): open's mode is a variadic argument, and arm64 Apple passes variadic arguments
# on the stack, so a non-variadic call would hand it garbage permissions. Reading may call open(path, O_RDONLY) through
# the same non-variadic pointer: both are fixed arguments (registers on every target) and O_RDONLY reads no mode.

from std.ffi import external_call, c_int
from std.memory import Pointer
from mojoui.libc import write_fd, read_fd, close, _sym, _darwin, errno, EINTR, file_mode
from mojoui.shared import environment


def _path_mode(name: String, path: String, mode: Int) -> Int:
    """int name(const char *, mode_t) through dlsym: mkdir and creat are declared elsewhere with other types (mode_t is
    16 bits on Darwin, 32 on Linux; a 32-bit register carries either)."""
    var f = _sym(name)
    if f == 0:
        return -1
    var p = path
    var rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, UInt32) thin abi("C") -> c_int]()[](Int(p.as_c_string_span().unsafe_ptr()), UInt32(mode)))
    _ = p  # (keep-alive: its bytes were read by address)
    return rc


def ensure_dir(path: String) -> Bool:
    """Makes `path` and its missing parents (0777 less the umask). True if it exists afterwards (as a folder or anything else)."""
    if path.byte_length() == 0:
        return False
    var parts = path.split("/")
    var at = String("")
    for i in range(len(parts)):
        var piece = String(parts[i])
        if i == 0 and piece == "":
            continue
        at = at + "/" + piece if (i > 0 or path.startswith("/")) else piece
        _ = _path_mode("mkdir", at, 0o777)  # (the umask takes its bits off, as std.os.makedirs)
    return _path_mode("access", path, 0) == 0  # (access(path, F_OK): int access(const char *, int), the same registers)


def path_exists(path: String) -> Bool:
    """Whether anything is at `path`: access(path, F_OK). std.os.path's exists and isfile call glibc's __xstat on Linux-like
    targets, which Android's libc doesn't have (the library then fails to load: goal 106 C3)."""
    return path.byte_length() > 0 and _path_mode("access", path, 0) == 0


def is_file(path: String) -> Bool:
    """Whether a regular file is at `path` (stat's mode: S_ISREG; a folder, a FIFO or a device is not), through
    mojoui.libc.file_mode rather than std (see path_exists)."""
    var mode = file_mode(path)
    return mode >= 0 and (mode & 0o170000) == 0o100000


def write_file(path: String, data: Span[UInt8, _]) -> Bool:
    """Writes `data` to `path` (created or emptied, 0644). True when every byte was written: a short write carries on
    from where it stopped, an interrupted one (EINTR) is tried again, any other failure gives False."""
    var fd = _path_mode("creat", path, 0o644)
    if fd < 0:
        return False
    var done = 0
    var n = len(data)
    var ok = True
    while done < n:
        var w = write_fd(fd, Int(data.unsafe_ptr()) + done, n - done)  # (by dlsym: the standard library declares write itself)
        if w < 0 and errno() == EINTR:
            continue
        if w <= 0:
            ok = False
            break
        done += w
    if close(fd) != 0:
        ok = False
    return ok


def write_text(path: String, text: String) -> Bool:
    return write_file(path, text.as_bytes())


def write_text_atomic(path: String, text: String) -> Bool:
    """write_text, all or nothing (goal 90): the text goes to `path`.tmp, then rename() puts it in place, so a phone that
    kills the app mid-write keeps the whole old file, never half a new one."""
    var tmp = path + ".tmp"
    if not write_text(tmp, text):
        return False
    var f = _sym("rename")
    if f == 0:
        return False
    var a = tmp
    var b = path
    var rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](Int(a.as_c_string_span().unsafe_ptr()), Int(b.as_c_string_span().unsafe_ptr())))
    _ = a  # (keep-alive: read by address)
    _ = b
    return rc == 0


def read_bytes(path: String) -> List[UInt8]:
    """The file's bytes; empty when it's missing or unreadable, or when a read fails part way (never a partial file:
    an interrupted read (EINTR) is tried again) (goal 88: a saved checklist read back on the phone).
    open(path, O_RDONLY): the mode is the variadic argument and O_RDONLY needs none, so the two fixed arguments travel
    in registers on every target."""
    var out = List[UInt8]()
    var fd = _path_mode("open", path, 0)  # (O_RDONLY is 0 on Linux, bionic and Darwin)
    if fd < 0:
        return out^
    var chunk = List[UInt8](length=16384, fill=0)
    while True:
        var n = read_fd(fd, Int(chunk.unsafe_ptr()), len(chunk))
        if n < 0 and errno() == EINTR:
            continue
        if n < 0:
            out.clear()  # (a read error part way: nothing, not the bytes before it)
            break
        if n == 0:
            break
        for i in range(n):
            out.append(chunk[i])
    _ = close(fd)
    return out^


def read_text(path: String) -> String:
    """The file as text (invalid UTF-8 replaced); "" when it's missing or empty."""
    var b = read_bytes(path)
    if len(b) == 0:
        return ""
    return String(from_utf8_lossy=Span(b))


def data_dir(app: String) -> String:
    """Where an app keeps its own files (goal 88): `$HOME/Library/Application Support/<app>` on the Mac and the iPhone
    (on the iPhone $HOME is the app's container, so this is kept across launches and backed up, unlike tmp/);
    `$XDG_DATA_HOME/<app>` or `$HOME/.local/share/<app>` on Linux and the web's server; `$TMPDIR/<app>` when there is no
    HOME (Android's app processes). Not made: call ensure_dir before writing."""
    var home = environment("HOME", "")
    if _darwin() and home != "":
        return home + "/Library/Application Support/" + app
    var xdg = environment("XDG_DATA_HOME", "")
    if xdg != "":
        return xdg + "/" + app
    if home != "" and home != "/":
        return home + "/.local/share/" + app
    var tmp = environment("TMPDIR", "/tmp")
    return (String(tmp[byte=0:tmp.byte_length() - 1]) if tmp.endswith("/") else tmp) + "/" + app


def read_checks(path: String, names: List[String]) -> List[Bool]:
    """A checklist kept on the device (goal 90; goal 88's packing.txt): one `name=1` or `name=0` line per item; the items
    named in `names` come back ticked or not (missing or unreadable: none ticked)."""
    var ticks = List[Bool](length=len(names), fill=False)
    for line in read_text(path).split("\n"):
        for k in range(len(names)):
            if String(line) == names[k] + "=1":
                ticks[k] = True
    return ticks^


def write_checks(path: String, names: List[String], ticks: List[Bool]) -> Bool:
    """read_checks' file: one `name=1|0` line per item, its folder made first."""
    var text = String("")
    for k in range(min(len(names), len(ticks))):
        text += names[k] + ("=1\n" if ticks[k] else "=0\n")
    var cut = path.rfind("/")
    return (cut <= 0 or ensure_dir(String(path[byte=0:cut]))) and write_text_atomic(path, text)


def count_ticked(ticks: List[Bool]) -> Int:
    var n = 0
    for t in ticks:
        if t:
            n += 1
    return n


def ticked(ticks: List[Bool]) -> String:
    """How many are ticked, "3/8"."""
    return String(count_ticked(ticks)) + "/" + String(len(ticks))
