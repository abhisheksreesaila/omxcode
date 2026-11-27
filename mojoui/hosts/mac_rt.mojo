# (Soak Mission × omxcode) Stand-ins for the Modular runtime functions a Mac build linked on Linux (ld64.lld against
# apple/sdk/macos/*.tbd, no Modular libraries bundled) still names since the AppKit host grew Metal 2D (goal 75) and
# its hang watch: the GPU device context (MAX), the process's arguments, the core count and Tracy's profiling hooks.
# Upstream's native Mac builds bundle Modular's real runtime instead (scripts/build.sh's bundle_runtime); its README's
# "build on Linux, copy the zip" path stopped linking for any app with a canvas. Linked into those Linux-made Mac builds
# only, beside mojoui/hosts/no_gpu_rt.mojo (which owns AsyncRT_DeviceContext_release and AsyncRT_DeviceBuffer_release, as on
# Android: one export per name, so `mojo precompile mojoui` builds the whole package, D-9002).
#
# UNOFFICIAL, as mojo_rt.mojo: signatures read from compiled Mojo 1.2 call sites (arm64). The GPU ones are only reached
# by Canvas(…).gpu() scenes, which this build can't run: they stop the app with a message instead of misbehaving.

from std.ffi import external_call, c_int
from std.memory import Pointer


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
