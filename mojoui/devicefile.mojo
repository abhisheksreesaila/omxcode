# mojoui.devicefile (Soak Mission × omxcode): write a file and make a folder on every target, iPhone included. Mojo
# 1.2's own file API (std.io open/write) and std.os.mkdir don't compile for iOS: they read errno through get_errno, which
# the standard library refuses on that target. These call libc directly and answer with a Bool instead of raising.
# creat() rather than open(): open's mode is a variadic argument, and arm64 Apple passes variadic arguments on the stack,
# so a non-variadic call would hand it garbage permissions.

from std.ffi import external_call, c_int
from std.memory import Pointer
from mojoui.libc import write_fd, close, _sym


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
    """Makes `path` and its missing parents (0755). True if it exists afterwards (as a folder or anything else)."""
    if path.byte_length() == 0:
        return False
    var parts = path.split("/")
    var at = String("")
    for i in range(len(parts)):
        var piece = String(parts[i])
        if i == 0 and piece == "":
            continue
        at = at + "/" + piece if (i > 0 or path.startswith("/")) else piece
        _ = _path_mode("mkdir", at, 0o755)
    return _path_mode("access", path, 0) == 0  # (access(path, F_OK): int access(const char *, int), the same registers)


def write_file(path: String, data: Span[UInt8, _]) -> Bool:
    """Writes `data` to `path` (created or emptied, 0644). True when every byte was written."""
    var fd = _path_mode("creat", path, 0o644)
    if fd < 0:
        return False
    var done = 0
    var n = len(data)
    var ok = True
    while done < n:
        var w = write_fd(fd, Int(data.unsafe_ptr()) + done, n - done)  # (by dlsym: the standard library declares write itself)
        if w <= 0:
            ok = False
            break
        done += w
    _ = close(fd)
    return ok


def write_text(path: String, text: String) -> Bool:
    return write_file(path, text.as_bytes())
