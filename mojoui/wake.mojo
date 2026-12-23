# mojoui.wake: process-wide event-driven wake channels without omxcore.
#
# Two separate channels keep job/native wakes and HTTP/SSE effect wakes cleanly isolated:
# 1. Job wake channel (SLOT_WAKE_WRITE/READ, AppKit `jobsEnded:`): background jobs (mojoui.uijobs),
#    folder watchers, framefeeds, C++ LLM shims, and Mac actions. Raw pipe writers never collide with FX.
# 2. FX wake channel (SLOT_FX_WAKE_WRITE/READ, AppKit `fxReady:`): HTTP replies and SSE chunks (mojoui.effects).
#    Runs at GTK idle priority (D-323: yields to redraws), coalesces on AppKit, and routes per-session on web.

from std.atomic import Atomic
from std.ffi import external_call, c_int
from std.sys import CompilationTarget, is_defined
from std.memory import Pointer, stack_allocation
from std.memory.alloc import unsafe_alloc
from mojoui.shared import get_shared, put_shared, cas_shared
from mojoui import libc
from mojoui.hosts.objc import msg, cls, sel, fn_address

comptime SLOT_WAKE_WRITE = 90     # mojoui.shared slots: job-wake pipe ends + 1 (0: none yet)
comptime SLOT_WAKE_READ = 91
comptime SLOT_WAKE_HUB = 253      # FX per-session wake hub (spinlock, broadcast flag, up to 64 session ids)
comptime SLOT_WAKE_WRITE_FN = 257 # cached libc write() address (avoid dlsym per wake)
comptime SLOT_WAKE_READ_FN = 258  # cached libc read() address
comptime SLOT_WAKE_DISPATCH = 259 # cached Apple dispatch_async_f address
comptime SLOT_WAKE_MAIN_Q = 260   # cached Apple _dispatch_main_q address
comptime SLOT_FX_WAKE_WRITE = 261 # FX-wake pipe ends + 1 (0: none yet)
comptime SLOT_FX_WAKE_READ = 262
comptime SLOT_FX_PENDING = 263    # Apple FX dispatch coalescing flag (0: idle, 1: queued on main queue)

# Apple's wake (jobsEnded: / fxReady: on the main dispatch queue). Android's triple isn't Linux to CompilationTarget
# either, but it has no Objective-C: there no waker is needed (the host's effects poll finds an ended job).
comptime APPLE_WAKE = not CompilationTarget.is_linux() and not is_defined["MOJOUI_ANDROID"]()

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
# FX Hub layout (68 Int64 words):
#   [0] lock (0 free, 1 held)
#   [1] broadcast (1 if any FX wake had session_id <= 0 or queue overflowed)
#   [2] count (0..64 targeted session_ids starting at [3])
comptime _HUB_CAP = 64
comptime _HUB_WORDS = 3 + _HUB_CAP


def _hub_word(base: Int, k: Int) -> _P:
    return _P(unsafe_from_address=base + 8 * k)


def _hub() -> Int:
    """Process-wide FX wake hub, allocated once lazily via atomic compare-exchange on SLOT_WAKE_HUB."""
    var have = get_shared(SLOT_WAKE_HUB)
    if have != 0:
        return have
    var mem = unsafe_alloc[Int64](_HUB_WORDS)
    var addr = Int(mem)
    for i in range(_HUB_WORDS):
        _A.store(_hub_word(addr, i), 0)
    if cas_shared(SLOT_WAKE_HUB, 0, addr):
        return addr
    mem.unsafe_free()
    return get_shared(SLOT_WAKE_HUB)


def ensure_wake_hub():
    """Pre-initializes the FX hub and cached libc I/O symbols on the main thread before workers start."""
    _ = _hub()
    comptime if CompilationTarget.is_linux():
        if get_shared(SLOT_WAKE_WRITE_FN) == 0:
            var w = libc_fn("write")
            if w != 0:
                put_shared(SLOT_WAKE_WRITE_FN, w)
        if get_shared(SLOT_WAKE_READ_FN) == 0:
            var r = libc_fn("read")
            if r != 0:
                put_shared(SLOT_WAKE_READ_FN, r)


def _hub_lock(base: Int):
    var p = _hub_word(base, 0)
    var spins = 0
    while True:
        var exp = Int64(0)
        if _A.compare_exchange(p, exp, Int64(1)):
            return
        spins += 1
        if spins >= 64:
            _ = libc.usleep(1)
            spins = 0


def _hub_unlock(base: Int):
    _A.store(_hub_word(base, 0), 0)


def fx_wake_record(session_id: Int = 0):
    """Records a pending HTTP/SSE effect wake for `session_id` (0 = broadcast / desktop)."""
    var base = _hub()
    _hub_lock(base)
    if session_id <= 0:
        _A.store(_hub_word(base, 1), 1)
    else:
        var n = Int(_A.load(_hub_word(base, 2)))
        var dup = False
        for i in range(n):
            if Int(_A.load(_hub_word(base, 3 + i))) == session_id:
                dup = True
                break
        if not dup:
            if n < _HUB_CAP:
                _A.store(_hub_word(base, 3 + n), Int64(session_id))
                _A.store(_hub_word(base, 2), Int64(n + 1))
            else:
                _A.store(_hub_word(base, 1), 1)
    _hub_unlock(base)


def fx_wake_take_json() -> String:
    """Reads and clears pending FX wake targets for web.py: {"broadcast":0|1,"fx":[...]}."""
    var base = get_shared(SLOT_WAKE_HUB)
    if base == 0:
        return '{"broadcast":0,"fx":[]}'
    var fx = List[Int]()
    _hub_lock(base)
    var bcast = Int(_A.load(_hub_word(base, 1)))
    var n = Int(_A.load(_hub_word(base, 2)))
    for i in range(n):
        fx.append(Int(_A.load(_hub_word(base, 3 + i))))
    _A.store(_hub_word(base, 1), 0)
    _A.store(_hub_word(base, 2), 0)
    _hub_unlock(base)
    var out = String('{"broadcast":') + String(bcast) + ',"fx":['
    for i in range(len(fx)):
        if i > 0:
            out += ","
        out += String(fx[i])
    return out + "]}"


def fx_wake_pipe() -> Int:
    """The read end of the process's FX-wake pipe (made on first call; -1 on non-Linux): hosts watch it for HTTP/SSE
    completions without mixing with raw job-wake pipe writers."""
    comptime if not CompilationTarget.is_linux():
        return -1
    var have = get_shared(SLOT_FX_WAKE_READ)
    if have > 0:
        return have - 1
    var fds = List[Int32](length=2, fill=-1)
    var ok = libc.pipe(Int(fds.unsafe_ptr()))
    var r = Int(fds[0])
    var w = Int(fds[1])
    _ = len(fds)
    if Int(ok) != 0 or r < 0 or w < 0:
        return -1
    _ = libc.fcntl(w, 4, 2048)  # F_SETFL, O_NONBLOCK (Linux)
    _ = libc.fcntl(w, 2, 1)  # F_SETFD, FD_CLOEXEC
    _ = libc.fcntl(r, 2, 1)
    if cas_shared(SLOT_FX_WAKE_READ, 0, r + 1):
        put_shared(SLOT_FX_WAKE_WRITE, w + 1)
        ensure_wake_hub()
        return r
    _ = libc.close(r)
    _ = libc.close(w)
    return get_shared(SLOT_FX_WAKE_READ) - 1


def fx_wake_write_fd() -> Int:
    """The FX-wake pipe's write end, if a host made one (-1: none)."""
    return get_shared(SLOT_FX_WAKE_WRITE) - 1


def fx_wake_active() -> Bool:
    """True when an event-driven FX wake channel is active (fx_wake_pipe on Linux, or AppKit NSApp on macOS)."""
    comptime if CompilationTarget.is_linux():
        return fx_wake_write_fd() >= 0
    elif APPLE_WAKE:
        return _app_running()
    return False


def fx_clear_pending():
    """Clears the Apple FX coalescing flag before draining Runtime.poll on the main thread."""
    put_shared(SLOT_FX_PENDING, 0)


def libc_fn(name: String) -> Int:
    """A libc function's address (looked up: the standard library declares read() and write() its own way)."""
    var n = name
    var anywhere = -2 if CompilationTarget.is_macos() else 0  # RTLD_DEFAULT
    return external_call["dlsym", Int](anywhere, n.as_c_string_span())


def _io_fn(is_write: Bool) -> Int:
    if is_write:
        var f = get_shared(SLOT_WAKE_WRITE_FN)
        if f == 0:
            f = libc_fn("write")
            if f != 0:
                put_shared(SLOT_WAKE_WRITE_FN, f)
        return f
    var f = get_shared(SLOT_WAKE_READ_FN)
    if f == 0:
        f = libc_fn("read")
        if f != 0:
            put_shared(SLOT_WAKE_READ_FN, f)
    return f


def fd_io(name: String, fd: Int, addr: Int, n: Int) -> Int:
    """libc's read or write (by name) on fd: n bytes at addr; what it returns (-1: an error, or no libc)."""
    var f = _io_fn(True) if name == "write" else (_io_fn(False) if name == "read" else libc_fn(name))
    if f == 0:
        return -1
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=f)
    var call = Pointer(to=raw).unsafe_bitcast[def(c_int, Int, Int) thin abi("C") -> Int]()[]
    return call(c_int(fd), addr, n)


def wake_write_fd() -> Int:
    """The job-wake pipe's write end, if a host made one (-1: none). Look it up on the UI thread; write from any thread."""
    return get_shared(SLOT_WAKE_WRITE) - 1


def wake_write(fd: Int):
    """One byte down a wake pipe's write end `fd`; nothing when fd < 0. Never waits: the write end is non-blocking."""
    if fd >= 0:
        var b = stack_allocation[1, UInt8]()
        b[] = 1
        _ = fd_io("write", fd, Int(b), 1)


def _wake_on_main(target: Int) abi("C"):
    """On the main queue (dispatch_async_f): the host's jobsEnded:, as a background job's end sends it."""
    _ = msg(target, "jobsEnded:", 0)


def _wake_main_lookup(unused: Int) abi("C"):
    """On the main queue, for a waker made before the host had its delegate (an app's __init__ runs before AppKit's
    setDelegate:): the delegate looked up here, on the main thread, then jobsEnded: as _wake_on_main sends it."""
    var target = msg(msg(cls("NSApplication"), "sharedApplication"), "delegate")
    if target != 0 and msg(target, "respondsToSelector:", sel("jobsEnded:")) != 0:
        _ = msg(target, "jobsEnded:", 0)


def _fx_on_main(target: Int) abi("C"):
    """On the main queue (dispatch_async_f): the host's fxReady:, as an HTTP reply or SSE chunk sends it."""
    _ = msg(target, "fxReady:", 0)


def _fx_main_lookup(unused: Int) abi("C"):
    """On the main queue, for an FX waker made before AppKit set its delegate."""
    var target = msg(msg(cls("NSApplication"), "sharedApplication"), "delegate")
    if target != 0 and msg(target, "respondsToSelector:", sel("fxReady:")) != 0:
        _ = msg(target, "fxReady:", 0)
    else:
        put_shared(SLOT_FX_PENDING, 0)


def _app_running() -> Bool:
    """An AppKit app exists (AppKit's NSApp global is set), so its main queue is drained: read from any thread, where
    asking NSApplication would make one. No AppKit (a test under `mojo run`, a web server, UIKit): nothing to wake."""
    var addr = libc_fn("NSApp")
    return addr != 0 and Pointer[Int, MutUntrackedOrigin](unsafe_from_address=addr)[] != 0


def _dispatch_main(arg: Int, func_addr: Int) -> Bool:
    var dfn = get_shared(SLOT_WAKE_DISPATCH)
    if dfn == 0:
        dfn = libc_fn("dispatch_async_f")
        if dfn != 0:
            put_shared(SLOT_WAKE_DISPATCH, dfn)
    var mq = get_shared(SLOT_WAKE_MAIN_Q)
    if mq == 0:
        mq = libc_fn("_dispatch_main_q")
        if mq != 0:
            put_shared(SLOT_WAKE_MAIN_Q, mq)
    if dfn == 0 or mq == 0:
        return False
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=dfn)
    var call = Pointer(to=raw).unsafe_bitcast[def(Int, Int, Int) thin abi("C") -> NoneType]()[]
    call(mq, arg, func_addr)
    return True


struct UIWaker(Copyable, Movable):
    """Wakes the host's main loop from any thread for background jobs (App.jobs_message): on Linux a byte down the
    job-wake pipe, on a Mac `jobsEnded:` on the main dispatch queue."""
    var fd: Int
    var target: Int  # Apple: the delegate that answers jobsEnded: (0: none)

    def __init__(out self):
        self.fd = wake_write_fd()
        self.target = 0
        comptime if APPLE_WAKE:
            var target = msg(msg(cls("NSApplication"), "sharedApplication"), "delegate")
            if target != 0 and msg(target, "respondsToSelector:", sel("jobsEnded:")) != 0:
                self.target = target

    def __init__(out self, fd: Int, target: Int):
        self.fd = fd
        self.target = target

    def wake(self):
        """From any thread: the host's main loop looks again (App.jobs_message to update())."""
        comptime if APPLE_WAKE:
            if self.target != 0:
                _ = _dispatch_main(self.target, fn_address(_wake_on_main))
            elif _app_running():
                _ = _dispatch_main(0, fn_address(_wake_main_lookup))
            return
        wake_write(self.fd)


struct FxWaker(Copyable, Movable):
    """Wakes the host's main loop from an HTTP/SSE worker (Runtime.poll): dedicated FX pipe on Linux, coalesced
    `fxReady:` on the main dispatch queue on macOS. Never triggers App.jobs_message."""
    var fd: Int
    var target: Int  # Apple: the delegate that answers fxReady: (0: none)

    def __init__(out self):
        self.fd = fx_wake_write_fd()
        self.target = 0
        comptime if APPLE_WAKE:
            var target = msg(msg(cls("NSApplication"), "sharedApplication"), "delegate")
            if target != 0 and msg(target, "respondsToSelector:", sel("fxReady:")) != 0:
                self.target = target

    def __init__(out self, fd: Int, target: Int):
        self.fd = fd
        self.target = target

    def wake(self, session_id: Int = 0):
        """From any thread: records `session_id` and wakes the FX channel (coalesced on Apple)."""
        comptime if APPLE_WAKE:
            if self.target != 0:
                if cas_shared(SLOT_FX_PENDING, 0, 1):
                    if not _dispatch_main(self.target, fn_address(_fx_on_main)):
                        put_shared(SLOT_FX_PENDING, 0)
            elif _app_running():
                if cas_shared(SLOT_FX_PENDING, 0, 1):
                    if not _dispatch_main(0, fn_address(_fx_main_lookup)):
                        put_shared(SLOT_FX_PENDING, 0)
            return
        var fd = self.fd
        if fd < 0:
            fd = fx_wake_write_fd()
        if fd >= 0:
            fx_wake_record(session_id)
            wake_write(fd)
