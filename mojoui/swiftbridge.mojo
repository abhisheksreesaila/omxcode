# mojoui.swiftbridge: Apple's Swift-only frameworks from Mojo (goal 83). A small Swift layer (bridge/swift/*.swift,
# built on a Mac into libomxswift.dylib by scripts/swift_bridge.sh) exposes plain C functions (@_cdecl); this module
# opens that library at run time and calls them through Mojo's C FFI. Modules on top: mojoui.applellm (Foundation
# Models), mojoui.applespeech2 (SpeechAnalyzer), mojoui.appleintents, mojoui.appletranslate.
#
#   var why = swift_why()                   # "" when the bridge is here; else why not ("macOS only", "not in this build")
#   var s = SwiftStream(swift_call("omx_demo_ticks", 3, 100))   # an async Swift job: a handle at once
#   for e in s.poll(): …                   # from update() (App.jobs_message: Swift wakes the host per event) or a timer
#   s.free()                                # always: ends the Swift Task, drops what it still holds
#
# The line between the two languages (D-8801):
#   * Int only: numbers, addresses, lengths; a string goes over as (address, byte length) and Swift copies it before the
#     call returns (keep it alive across the call: `_ = s.byte_length()` after). Never a struct by value.
#   * Text comes back by copying into a buffer Mojo owns: Swift returns the bytes it needs and copies only when they fit
#     (swift_text grows the buffer and asks again). Swift never hands Mojo memory to free, nor Mojo Swift memory to keep.
#   * Async work is a stream (a handle, not an address: a stale or wrong one answers EV_UNKNOWN, never crashes): a Swift
#     Task queues events, poll() pops them on the UI thread, free() ends it. swift_live() / swift_pending_bytes() count
#     what is left (tests/test_swiftbridge.mojo proves both return to 0).
# Where the library is looked for: $OMX_SWIFT_LIB, then the app's Contents/Frameworks/libomxswift.dylib, then beside the
# program. Linux and other hosts: every call answers "" / 0 / EV_UNKNOWN and swift_why() says why.

from std.ffi import external_call
from std.memory import Pointer
from std.os import getenv
from std.os.path import isfile
from std.sys import CompilationTarget
from mojoui.shared import get_shared, put_shared
from mojoui import libc

comptime EV_NONE = 0  # nothing yet
comptime EV_PART = 1  # more text: append it
comptime EV_FINAL = 2  # the finished text (whole)
comptime EV_ERROR = 3  # why it stopped, in words
comptime EV_END = 4  # finished and drained: free it
comptime EV_SNAP = 5  # the text so far (whole): replace what you had
comptime EV_TOO_SMALL = -2
comptime EV_UNKNOWN = -1

comptime LIB_NAME = "libomxswift.dylib"
comptime SLOT_SWIFT_LIB = 201  # mojoui.shared: the dlopen handle + 1 (0: not tried); -1: tried, not found
comptime _RTLD_NOW = 2
comptime _RTLD_GLOBAL = 8


def _dl(name: String) -> Int:
    """A function of the process (dlopen, dlsym, dlerror) by name."""
    var n = name
    var anywhere = -2 if CompilationTarget.is_macos() else 0
    return external_call["dlsym", Int](anywhere, n.as_c_string_span())


def _addr_call[T: RegisterPassable = Int, *A: AnyType](addr: Int, *args: *A) -> T:
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=addr)
    var f = Pointer(to=raw).unsafe_bitcast[def(*a: *A) thin abi("C") -> T]()[]
    return f(*args)


def _c_str_of(addr: Int) -> String:
    if addr == 0:
        return ""
    var n = 0
    while Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr + n)[] != 0 and n < 4096:
        n += 1
    var bytes = List[UInt8](capacity=n)
    for i in range(n):
        bytes.append(Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr + i)[])
    return String(unsafe_from_utf8=bytes)


def swift_lib_paths() -> List[String]:
    var out = List[String]()
    var env = getenv("OMX_SWIFT_LIB", "")
    if env == "off":  # (goal 84: no bridge at all, as on an older Mac: the fallbacks are tried)
        return out^
    if env != "":
        out.append(env)
    var here = libc.exe_dir()
    out.append(here + "/../Frameworks/" + LIB_NAME)
    out.append(here + "/" + LIB_NAME)
    return out^



def _open() -> Int:
    """The library's dlopen handle (0: none, with the reason kept for swift_why)."""
    comptime if not CompilationTarget.is_macos():
        return 0
    else:
        var got = get_shared(SLOT_SWIFT_LIB)
        if got > 0:
            return got - 1
        if got < 0:
            return 0
        var dlopen = _dl("dlopen")
        for p in swift_lib_paths():
            if not isfile(p):
                continue
            var path = p
            var h = _addr_call(dlopen, Int(path.as_c_string_span().unsafe_ptr()), Int32(_RTLD_NOW | _RTLD_GLOBAL))
            _ = path.byte_length()
            if h != 0:
                put_shared(SLOT_SWIFT_LIB, h + 1)
                return h
            put_shared(SLOT_SWIFT_LIB, -1)
            return 0
        put_shared(SLOT_SWIFT_LIB, -1)
        return 0


def swift_why() -> String:
    """"" when the Swift bridge is loaded; else why it isn't, in words."""
    comptime if not CompilationTarget.is_macos():
        return "Apple's Swift frameworks are macOS only"
    else:
        if _open() != 0:
            return ""
        for p in swift_lib_paths():
            if isfile(p):
                var path = p
                var dlopen = _dl("dlopen")
                _ = _addr_call(dlopen, Int(path.as_c_string_span().unsafe_ptr()), Int32(_RTLD_NOW | _RTLD_GLOBAL))
                _ = path.byte_length()
                return "the Swift bridge didn't load: " + _c_str_of(_addr_call(_dl("dlerror")))
        if getenv("OMX_SWIFT_LIB", "") == "off":
            return "the Swift bridge is turned off (OMX_SWIFT_LIB=off)"
        return "this build has no Swift bridge (" + LIB_NAME + "; build the app on a Mac with examples/<app>/swift)"


def swift_fn(name: String) -> Int:
    """A bridge function's address (0: no bridge, or no such function in it)."""
    comptime if not CompilationTarget.is_macos():
        return 0
    else:
        var h = _open()
        if h == 0:
            return 0
        var n = name
        var f = _addr_call(_dl("dlsym"), h, Int(n.as_c_string_span().unsafe_ptr()))
        _ = n.byte_length()
        return f


def swift_call[*A: AnyType](name: String, *args: *A) -> Int:
    """Calls bridge function `name` with Int arguments; -1 when there is no such function (no bridge)."""
    var f = swift_fn(name)
    if f == 0:
        return -1
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=f)
    var call = Pointer(to=raw).unsafe_bitcast[def(*a: *A) thin abi("C") -> Int]()[]
    return call(*args)


def swift_has(name: String) -> Bool:
    return swift_fn(name) != 0


def swift_text1(name: String, a: String) -> String:
    """A bridge function of shape f(a_ptr, a_len, out, cap) -> needed: its text, the buffer grown as it asks."""
    var cap = 256
    for _ in range(4):
        var buf = List[UInt8](length=cap, fill=0)
        var arg = a
        var need = swift_call(name, Int(arg.unsafe_ptr()), arg.byte_length(), Int(buf.unsafe_ptr()), cap)
        _ = arg.byte_length()
        if need < 0:
            return ""
        if need <= cap:
            buf.resize(need, 0)
            return String(unsafe_from_utf8=buf)
        cap = need
    return ""


def swift_text_n(name: String, n: Int) -> String:
    """A bridge function of shape f(n, out, cap) -> needed: its text."""
    var cap = 256
    for _ in range(4):
        var buf = List[UInt8](length=cap, fill=0)
        var need = swift_call(name, n, Int(buf.unsafe_ptr()), cap)
        if need < 0:
            return ""
        if need <= cap:
            buf.resize(need, 0)
            return String(unsafe_from_utf8=buf)
        cap = need
    return ""


def swift_version() -> Int:
    return swift_call("omx_bridge_version")


def swift_os_version() -> Int:
    """macOS's version as major * 10000 + minor * 100 + patch (0: not a Mac with the bridge)."""
    var v = swift_call("omx_os_version")
    return v if v > 0 else 0


def swift_live() -> Int:
    """Streams the Swift side still holds (0 when every one was freed; -1 without a bridge)."""
    return swift_call("omx_live")


def swift_pending_bytes() -> Int:
    return swift_call("omx_pending_bytes")


def swift_pump(ms: Int) -> Bool:
    """In a program with no app (a test): runs the main run loop for `ms` (frameworks that finish work on the main queue
    need it), else sleeps. Inside an app it does nothing and returns False (a nested run loop would re-enter update()
    through jobsEnded:): an app polls from update() instead."""
    var r = swift_call("omx_pump", ms)
    if r == -2:
        return False
    if r != 0:
        _ = libc.usleep(ms * 1000)
    return True


def swift_wake(on: Bool) -> Int:
    """Whether events wake the AppKit host (on by default); returns how many wakes were sent so far."""
    return swift_call("omx_set_wake", 1 if on else 0)


@fieldwise_init
struct SwiftEvent(Copyable, Movable):
    var kind: Int  # EV_PART, EV_SNAP, EV_FINAL, EV_ERROR, EV_END
    var text: String


comptime _GONE = "the Swift job is gone"


def swift_gone(e: SwiftEvent) -> Bool:
    """The event swift_events gives for a handle Swift no longer knows (freed, or never made)."""
    return e.kind == EV_ERROR and e.text == _GONE


def swift_events(handle: Int, mut buf: List[UInt8]) -> List[SwiftEvent]:
    """Pops every event stream `handle` has queued, in order, through `buf` (grown when an event needs more room). A
    handle Swift doesn't know (freed, never made) gives one EV_ERROR saying so; EV_END is the last of a finished one."""
    var out = List[SwiftEvent]()
    if handle <= 0:
        return out^
    if len(buf) == 0:
        buf = List[UInt8](length=1024, fill=0)
    var len_cell = List[Int](length=1, fill=0)
    while True:
        var kind = swift_call("omx_next", handle, Int(buf.unsafe_ptr()), len(buf), Int(len_cell.unsafe_ptr()))
        if kind == EV_TOO_SMALL:
            buf = List[UInt8](length=len_cell[0] + 256, fill=0)
            continue
        if kind == EV_NONE:
            break
        if kind == EV_UNKNOWN or kind < 0:
            out.append(SwiftEvent(EV_ERROR, _GONE))
            break
        var n = len_cell[0]
        var bytes = List[UInt8](capacity=n)
        for i in range(n):
            bytes.append(buf[i])
        out.append(SwiftEvent(kind, String(unsafe_from_utf8=bytes)))
        if kind == EV_END:
            break
    _ = len(len_cell)
    return out^


struct SwiftStream(Movable):
    """An async Swift job's events. Free it (free()) when done: Swift holds its Task and events until then."""
    var handle: Int  # 0: none (couldn't start)
    var ended: Bool
    var _buf: List[UInt8]

    def __init__(out self, handle: Int):
        self.handle = handle if handle > 0 else 0
        self.ended = self.handle == 0
        self._buf = List[UInt8](length=1024, fill=0)

    def poll(mut self) -> List[SwiftEvent]:
        """Every event queued since the last poll, in order (the last one EV_END when the job is finished)."""
        if self.handle == 0 or self.ended:
            return List[SwiftEvent]()
        var out = swift_events(self.handle, self._buf)
        if len(out) > 0 and (out[len(out) - 1].kind == EV_END or out[len(out) - 1].text == _GONE):
            self.ended = True
        return out^

    def __deinit__(deinit self):
        """Dropped without free(): the Swift side lets go too (its Task cancelled, its events dropped)."""
        if self.handle != 0:
            _ = swift_call("omx_free", self.handle)

    def cancel(mut self):
        if self.handle != 0:
            _ = swift_call("omx_cancel", self.handle)

    def free(mut self):
        if self.handle != 0:
            _ = swift_call("omx_free", self.handle)
            self.handle = 0
            self.ended = True
