"""The Mac build's stand-in for Modular's runtime (mojoui/hosts/mac_rt.mojo), asked on Linux as a library of its own: a
global is made once, what a thread that came second made for nothing is given back, and a number or a fifth name it has no
room for stops the program instead of taking another global's place.
    pixi run python tests/test_mac_rt.py [mac_rt.mojo]
"""
import ctypes
import os
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAKE = ctypes.CFUNCTYPE(ctypes.c_int64)
DROP = ctypes.CFUNCTYPE(None, ctypes.c_int64)
made, dropped, inner, names = [], [], [], {}


@MAKE
def make():
    made.append(1000 + len(made))
    return made[-1]


@DROP
def drop(value):
    dropped.append(value)


def at(f):
    return ctypes.cast(f, ctypes.c_void_p).value


def main():
    lib = str(ROOT / "build/test_mac_rt.so")
    source = sys.argv[1] if len(sys.argv) > 1 else "mojoui/hosts/mac_rt.mojo"
    subprocess.run(["pixi", "run", "mojo", "build", "--disable-warnings", "-I", ".", "-D", "MXFRAME_SERIAL", "--emit", "shared-lib", source, "-o", lib], cwd=ROOT, check=True)
    mac = str(ROOT / "build/test_mac_rt_names.so")  # (Darwin's own two names the file also asks for: nothing here calls them)
    subprocess.run(["cc", "-shared", "-x", "c", "-", "-o", mac], input=b"int *_NSGetArgc(void) { return 0; } char ***_NSGetArgv(void) { return 0; }", check=True)
    ctypes.CDLL(mac, ctypes.RTLD_GLOBAL)
    rt = ctypes.CDLL(lib)
    indexed, named_ = rt.KGEN_CompilerRT_GetOrCreateGlobalIndexed, rt.KGEN_CompilerRT_GetOrCreateGlobal
    indexed.argtypes, named_.argtypes = [ctypes.c_int64] * 3, [ctypes.c_int64] * 4
    indexed.restype = named_.restype = ctypes.c_int64

    def numbered(k, init):
        return indexed(k, at(init), at(drop))

    def named(name, init):
        text = names.setdefault(name, ctypes.create_string_buffer(name.encode()))
        return named_(ctypes.addressof(text), len(name), at(init), at(drop))

    def stops(ask):
        pid = os.fork()
        if pid == 0:
            ask()
            os._exit(0)
        return os.waitpid(pid, 0)[1] & 127 == signal.SIGABRT

    @MAKE
    def late():  # (while this thread makes it, another one is done: theirs is the one)
        inner.append(named("late", make))
        return 77

    @MAKE
    def late_number():
        inner.append(numbered(1, make))
        return 78

    bad = []

    def check(what, got, want):
        print(f"{what}: " + ("ok" if got == want else f"WRONG {got}, not {want}"), flush=True)
        if got != want:
            bad.append(what)

    check("a number is made once", numbered(0, make), numbered(0, make))
    check("a name is made once", named("one", make), named("one", make))
    check("nothing given back yet", dropped, [])
    check("a number made twice: the first thread's", numbered(1, late_number), inner[-1])
    check("... the second's is given back", dropped, [78])
    check("a name made twice: the first thread's", named("late", late), inner[-1])
    check("... the second's is given back too", dropped, [78, 77])
    check("a fourth number stops", stops(lambda: numbered(3, make)), True)
    check("a number below 0 stops", stops(lambda: numbered(-1, make)), True)
    check("a fifth name stops", stops(lambda: [named(n, make) for n in "abcde"]), True)
    if bad:
        raise SystemExit(f"mac runtime: {len(bad)} wrong")
    print("mac runtime: ok")


if __name__ == "__main__":
    main()
