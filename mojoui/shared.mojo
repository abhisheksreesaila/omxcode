# mojoui.shared: a process-wide registry for data built once by App.init_shared() and read by every
# session (web tabs, windows). Mojo has no global variables, so one atomic Int64 slot table's address
# lives in the process environment (MOJOUI_SHARED_<pid>): every host seeds it once before threads start
# (ensure_shared), and later get_shared / put_shared / count_add / count_of touch only that atomic table.
#
#   @staticmethod
#   def init_shared():
#       if get_shared(0) == 0:
#           put_shared(0, share(generate_columns(20_000_000)))   # mojoui.frame.share → an address
#   def __init__(out self):
#       self.frame = Frame(get_shared(0))

from std.math import floor
from std.os import getenv, setenv
from std.sys import argv, exit, is_defined
from std.ffi import external_call, c_int, _Global
from std.memory import Pointer, stack_allocation
from std.memory.alloc import alloc, unsafe_alloc, Layout
from std.atomic import Atomic
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.utf8 import whole_text


comptime _SLOTS = 512
comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]


def _word(base: Int, k: Int) -> _P:
    return _P(unsafe_from_address=base + 8 * k)


def _table_env() -> Int:
    """Finds or creates the process's shared slot table via MOJOUI_SHARED_<pid> (zero heap alloc on hit)."""
    var pid = libc.getpid()
    var buf = stack_allocation[32, UInt8]()
    var pref = "MOJOUI_SHARED_".as_bytes()
    for i in range(14):
        buf.unsafe_offset(i)[] = pref[i]
    var tmp = stack_allocation[16, UInt8]()
    var n = 0
    var x = pid
    if x == 0:
        tmp.unsafe_offset(0)[] = 48
        n = 1
    else:
        while x > 0:
            tmp.unsafe_offset(n)[] = UInt8(48 + (x % 10))
            x //= 10
            n += 1
    for i in range(n):
        buf.unsafe_offset(14 + i)[] = tmp.unsafe_offset(n - 1 - i)[]
    buf.unsafe_offset(14 + n)[] = 0
    var got_ptr = external_call["getenv", Int](buf)
    if got_ptr != 0:
        var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=got_ptr)
        var val = 0
        var k = 0
        while True:
            var ch = Int(p.unsafe_offset(k)[])
            if ch < 48 or ch > 57:
                break
            val = val * 10 + (ch - 48)
            k += 1
        if k > 0 and val != 0:
            return val
    var k = "MOJOUI_SHARED_" + String(pid)
    var words = unsafe_alloc[Int64](2 * _SLOTS)
    var base = Int(words)
    for i in range(2 * _SLOTS):
        _A.store(_word(base, i), 0)
    _ = setenv(k, String(base), False)
    var got = getenv(k, "")
    var addr = base
    try:
        addr = Int(got)
    except:
        pass
    if addr != base:
        words.unsafe_free()
    return addr


comptime _TABLE_GLOBAL = _Global["mojoui_shared_table_ptr", _table_env]


def _table() -> Int:
    """The process's shared slot table (2 * _SLOTS Int64 words: values then counts), published in the environment once
    per pid so later get_shared/put_shared/count_add never call setenv beside another thread's getenv or popen.
    Uses Modular's process-wide _Global (~8 ns vs ~618 ns getenv) when the full runtime is linked (exec-based child
    processes get a fresh address space; bare fork() without exec() is not used here), falling back to zero-alloc
    stack-buffer getenv on -D MXFRAME_SERIAL mobile builds (no extra KGEN_CompilerRT_* symbols)."""
    comptime if not is_defined["MXFRAME_SERIAL"]():
        try:
            var p = _TABLE_GLOBAL.get_or_create_ptr()
            if p[] != 0:
                return p[]
        except:
            pass
    return _table_env()


def ensure_shared():
    """Seeds the process's shared slot table on the main thread before any worker thread or child process starts."""
    _ = _table()


def key(slot: Int) -> String:
    """MOJOUI_SHARED_<pid>_<slot>: fallback key for slots outside 0 .. _SLOTS - 1."""
    return "MOJOUI_SHARED_" + String(libc.getpid()) + "_" + String(slot)


def put_shared(slot: Int, addr: Int):
    if slot >= 0 and slot < _SLOTS:
        _A.store(_word(_table(), slot), Int64(addr))
        return
    _ = setenv(key(slot), String(addr), True)


def get_shared(slot: Int) -> Int:
    if slot >= 0 and slot < _SLOTS:
        return Int(_A.load(_word(_table(), slot)))
    var text = getenv(key(slot), "")
    if text == "":
        return 0
    try:
        return Int(text)
    except:
        return 0


def cas_shared(slot: Int, expected: Int, desired: Int) -> Bool:
    """Atomically stores `desired` in `slot` if it currently holds `expected` (race-free lazy singleton init)."""
    if slot < 0 or slot >= _SLOTS:
        return False
    var exp = Int64(expected)
    return _A.compare_exchange(_word(_table(), slot), exp, Int64(desired))


def floored(x: Float64) -> Float64:
    """The largest whole number not above x (apps import this rather than std.math, so they stay platform-free)."""
    return floor(x)


def environment(name: String, default: String = "") -> String:
    """An environment variable (apps import this rather than std.os, so they stay platform-free)."""
    var got = getenv(name, default)
    # A buffer of its own: Mojo 1.1's getenv hands its default (and a "" constant) back as static text that says it ends in a
    # NUL and doesn't, so an unset variable given to GTK showed the words next to it in memory (S1; tests/test_environment.mojo).
    var out = String(capacity_bytes=got.byte_length() + 1)
    out += got
    return out^


def away() -> Bool:
    """Other people share this app (the public copy and its share links, or a team's server): what they open isn't the
    owner's own choice, and this machine's folders aren't theirs."""
    return environment("MOJOUI_PUBLIC") == "1" or environment("OMX_SERVER") == "1"


def arguments() -> List[String]:
    """The command line's words, the program's own name first (apps import this rather than std.sys, D-767)."""
    var out = List[String]()
    for a in argv():
        out.append(whole_text(a.as_bytes()))  # (a file's name there may be any bytes)
    return out^


def exit_with(code: Int):
    """Ends the process with `code` (a scripted run's result; apps import this rather than std.sys, D-767)."""
    exit(code)


comptime SLOT_LOADS = 99  # mojoui.shared slot: how many times init_shared() built its data in this process


def shared_loads() -> Int:
    """How many times init_shared() built its data in this process (hosts report it)."""
    return get_shared(SLOT_LOADS)


def count_load():
    put_shared(SLOT_LOADS, shared_loads() + 1)


def keep[T: Movable](var value: T) -> Int:
    """Moves a value to the heap for the life of the process; returns its address (see at[T])."""
    var p = alloc(Layout[T].single()).unsafe_leak()
    p.unsafe_write(value^)
    return Int(p)


def at[T: Movable](addr: Int) -> Pointer[T, MutUntrackedOrigin]:
    return Pointer[T, MutUntrackedOrigin](unsafe_from_address=addr)


def count_at(slot: Int) -> Int:
    """The address of a process-wide count at `slot` (an Int64 every thread changes atomically: count_add, count_of)."""
    if slot >= 0 and slot < _SLOTS:
        return _table() + 8 * (_SLOTS + slot)
    var addr = get_shared(slot)
    if addr != 0:
        return addr
    _ = setenv(key(slot), String(keep(Int64(0))), False)  # (a thread that lost the race leaves its 8 bytes, once)
    return get_shared(slot)


def count_add(slot: Int, n: Int) -> Int:
    """Adds n to the process-wide count at `slot` (count_at); returns the count before."""
    return Int(Atomic[Scalar[DType.int64]].fetch_add(Pointer[Int64, MutUntrackedOrigin](unsafe_from_address=count_at(slot)), Int64(n)))


def count_of(slot: Int) -> Int:
    """The process-wide count at `slot` now (count_at)."""
    return Int(Atomic[Scalar[DType.int64]].load(Pointer[Int64, MutUntrackedOrigin](unsafe_from_address=count_at(slot))))


comptime SLOT_SERIAL = 239  # (the process's serial numbers, serial())


def serial() -> Int:
    """A number never given before in this process (from 1 on, any thread): what names a document, a kept picture or a
    version of one wherever something is cached by number, so no cache can take one's for another's."""
    return count_add(SLOT_SERIAL, 1) + 1


def new_key(prefix: String) -> String:
    """A document id never given before, here or in an earlier session: the clock's nanoseconds and the process's next
    serial, in hex after `prefix`."""
    var out = prefix
    for v in [Int(now_ns()), serial()]:
        var digits = String("")
        var x = v
        while x > 0:
            var digits_new = String("0123456789abcdef"[byte=x % 16:x % 16 + 1]) + digits
            digits = digits_new^
            x //= 16
        out += digits
    return out^


def make_dir(path: String):
    """Makes a folder (and its parents) if it isn't there: apps keep their settings with it (no std imports in apps).
    Each folder of the path is made with libc's mkdir(path, 0777: the umask applies), on every platform: std.os.makedirs doesn't compile for
    Android or iOS (it reads errno through get_errno, which Mojo refuses on those targets: goal 106 C3, C7)."""
    var f = libc._sym("mkdir")
    if f == 0 or path.byte_length() == 0:
        return
    var parts = path.split("/")
    var at = String("")
    for i in range(len(parts)):
        var piece = String(parts[i])
        if i == 0 and piece == "":
            continue
        at = at + "/" + piece if (i > 0 or path.startswith("/")) else piece
        var p = at
        _ = Pointer(to=f).unsafe_bitcast[def(Int, UInt32) thin abi("C") -> c_int]()[](Int(p.as_c_string_span().ptr()), UInt32(0o777))  # (the umask takes its bits off, as std.os.makedirs)
        _ = p  # (keep-alive: its bytes were read by address)


def memory_free() -> Int:
    """Memory that can still be taken (Linux: MemAvailable, or what the cgroup's limit leaves when that's less); -1 where it
    can't be read."""
    var free = -1
    try:
        with open("/proc/meminfo", "r") as f:
            for line in f.read().split("\n"):
                if line.startswith("MemAvailable:"):
                    free = Int(line.split()[1]) * 1024
        var held = cgroup_free("/sys/fs/cgroup")
        if held >= 0:
            free = min(free, held)
    except:
        pass
    return free


def cgroup_free(folder: String) raises -> Int:
    """What a cgroup's limit leaves (-1: it has none). The files it has read are counted in memory.current, but the system
    takes that memory back when it's asked for: not used."""
    var limit: String
    with open(folder + "/memory.max", "r") as f:
        limit = String(f.read().strip())
    if limit == "max":
        return -1
    var used: Int
    with open(folder + "/memory.current", "r") as f:
        used = Int(f.read().strip())
    with open(folder + "/memory.stat", "r") as f:
        for line in f.read().split("\n"):
            if line.startswith("inactive_file "):
                used -= Int(line.split()[1])
    return max(Int(limit) - max(used, 0), 0)


def memory_bytes() -> Int:
    """The machine's memory (Linux: /proc/meminfo, or the cgroup's memory.max when that's lower: a container's or a
    scope's limit); 8 GB where it can't be read. OMX_MEMORY_BYTES stands in for it
    (checks use it to act as a smaller machine: what streams, what a sort may hold)."""
    var asked = environment("OMX_MEMORY_BYTES")
    if asked != "":
        try:
            return Int(asked)
        except:
            pass
    var total = 8 << 30
    try:
        with open("/proc/meminfo", "r") as f:
            for line in f.read().split("\n"):
                if line.startswith("MemTotal:"):
                    var parts = line.split()
                    total = Int(parts[1]) * 1024
    except:
        pass
    try:  # (in a container, or a systemd scope held to a limit: the limit is the memory there is, goal 62)
        with open("/sys/fs/cgroup/memory.max", "r") as f:
            var limit = String(f.read().strip())
            if limit != "max" and limit != "":
                total = min(total, Int(limit))
    except:
        pass
    return total
