# (Soak Mission × omxcode) Stand-ins for the Modular runtime functions a Mac build linked on Linux (ld64.lld against
# apple/sdk/macos/*.tbd, no Modular libraries bundled) still names since the AppKit host grew Metal 2D (goal 75) and
# its hang watch: the GPU device context (MAX), the process's arguments, the core count and Tracy's profiling hooks.
# Upstream's native Mac builds bundle Modular's real runtime instead (scripts/build.sh's bundle_runtime); its README's
# "build on Linux, copy the zip" path stopped linking for any app with a canvas. Linked into those Linux-made Mac builds
# only, beside mojoui/hosts/no_gpu_rt.mojo (which owns AsyncRT_DeviceContext_release and AsyncRT_DeviceBuffer_release, as on
# Android: one export per name, so `mojo precompile mojoui` builds the whole package, D-9002).
#
# UNOFFICIAL, as mojo_rt.mojo: signatures read from compiled Mojo 1.2 call sites (arm64); the globals' and Python's from Mojo 1.3's own source. The GPU ones are only reached
# by Canvas(…).gpu() scenes, which this build can't run: they stop the app with a message instead of misbehaving.

from std.ffi import external_call, c_int
from std.memory import Pointer
from std.memory.alloc import alloc, Layout
from mojoui.shared import get_shared, cas_shared


def _stop(what: String):
    print("omxcode: " + what + " needs Modular's GPU runtime, which a Mac build linked on Linux doesn't carry (build on the Mac with MAC_GPU)", flush=True)
    external_call["abort", NoneType]()


@export("AsyncRT_DeviceContext_create")
def dc_create(a: Int, b: Int, c: Int, d: Int) abi("C") -> Int:
    _stop("a GPU device context")
    return 0


@export("AsyncRT_DeviceContext_deviceApi")
def dc_api(a: Int) abi("C") -> Int:
    _stop("a GPU device context")
    return 0


@export("AsyncRT_DeviceContext_enqueueHostFunctionRange")
def dc_enqueue(a: Int, b: Int, c: Int, d: Int, e: Int) abi("C") -> Int:
    _stop("a GPU device context")
    return 0


@export("AsyncRT_DeviceContext_synchronize")
def dc_sync(a: Int) abi("C") -> Int:
    _stop("a GPU device context")
    return 0


@export("AsyncRT_DeviceContext_strfree")
def dc_strfree(a: Int) abi("C"):
    pass


@export("KGEN_CompilerRT_GetArgV")
def get_argv(dest: Int) abi("C"):
    """Fills the caller's {argv, argc} (two words at `dest`) from Darwin's own _NSGetArgv / _NSGetArgc."""
    var argv = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=external_call["_NSGetArgv", Int]())[]
    var argc = Int(Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=external_call["_NSGetArgc", Int]())[])
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=dest)[] = argv
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=dest + 8)[] = argc


@export("KGEN_CompilerRT_NumLogicalCores")
def num_cores() abi("C") -> Int:
    return 1  # (this build runs its engine's jobs serially: -D MXFRAME_SERIAL)


@export("KGEN_CompilerRT_TracyIsEnabled")
def tracy_enabled() abi("C") -> Int:
    return 0


@export("KGEN_CompilerRT_TracyZoneBegin")
def tracy_begin(a: Int, b: Int, c: Int, d: Int, e: Int, f: Int) abi("C") -> Int:
    return 0


@export("KGEN_CompilerRT_TracyZoneEnd")
def tracy_end(a: Int) abi("C"):
    pass


# The process's globals (Mojo 1.3's lib/CompilerRT/Globals.cpp), kept in mojoui.shared's slots: this object is built with
# -D MXFRAME_SERIAL, as the app's is, so both find the same table. Never destroyed: the process ends with them.
comptime SLOT_RT_INDEXED = 380  # three slots: the standard library's numbered globals (0: its Python)
comptime RT_INDEXED = 3
comptime SLOT_RT_NAMED = 383  # four slots: a _Named each, for the ones with a name (std.tempfile's)
comptime RT_NAMED = 4
comptime _Make = def() thin abi("C") -> Int
comptime _Drop = def(Int) thin abi("C") -> None


def _make(f: Int) -> Int:
    var at = f
    return Pointer(to=at).unsafe_bitcast[_Make]()[]()


def _drop(f: Int, value: Int):
    """What a thread made for nothing: another one was first."""
    if f != 0:
        var at = f
        Pointer(to=at).unsafe_bitcast[_Drop]()[](value)


@export("KGEN_CompilerRT_GetOrCreateGlobalIndexed")
def global_indexed(index: Int, init: Int, destroy: Int) abi("C") -> Int:
    if index < 0 or index >= RT_INDEXED:  # (the slots after these are the named ones: never another global's value)
        print("omxcode: numbered global", index, "is beyond the", RT_INDEXED, "mojoui/hosts/mac_rt.mojo keeps", flush=True)
        external_call["abort", NoneType]()
    var have = get_shared(SLOT_RT_INDEXED + index)
    if have != 0:
        return have
    var value = _make(init)
    if cas_shared(SLOT_RT_INDEXED + index, 0, value):
        return value
    _drop(destroy, value)
    return get_shared(SLOT_RT_INDEXED + index)


def _same(a: Int, b: Int, n: Int) -> Bool:
    for i in range(n):
        if Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=a + i)[] != Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=b + i)[]:
            return False
    return True


@fieldwise_init
struct _Named(Copyable, Movable):
    var name: Int
    var length: Int
    var value: Int


@export("KGEN_CompilerRT_GetOrCreateGlobal")
def global_named(name: Int, length: Int, init: Int, destroy: Int) abi("C") -> Int:
    for k in range(RT_NAMED):
        var record = get_shared(SLOT_RT_NAMED + k)
        if record == 0:
            if init == 0:
                return 0
            var made = alloc(Layout[_Named].single()).unsafe_leak()  # (kept as long as the process)
            made.unsafe_write(_Named(name, length, _make(init)))
            record = Int(made)
            if cas_shared(SLOT_RT_NAMED + k, 0, record):
                return made[].value
            _drop(destroy, made[].value)
            made.unsafe_free()  # (three words, nothing to destroy)
            record = get_shared(SLOT_RT_NAMED + k)
        ref r = Pointer[_Named, MutUntrackedOrigin](unsafe_from_address=record)[]
        if r.length == length and _same(r.name, name, length):
            return r.value
    print("omxcode: more named globals than mojoui/hosts/mac_rt.mojo keeps (" + String(RT_NAMED) + ")", flush=True)
    external_call["abort", NoneType]()
    return 0


@export("KGEN_CompilerRT_Python_SetPythonPath")
def python_path() abi("C") -> Int:
    """The real one runs python3 to find its library. Here MOJO_PYTHON_LIBRARY names it ("": no error), or Python isn't found."""
    var name = "MOJO_PYTHON_LIBRARY\0"
    var named = external_call["getenv", Int](name.unsafe_ptr())
    _ = name
    if named != 0:
        return Int(StaticString("\0").unsafe_ptr())
    return Int(StaticString("this Mac build, linked on Linux, doesn't look for Python: set MOJO_PYTHON_LIBRARY\0").unsafe_ptr())
