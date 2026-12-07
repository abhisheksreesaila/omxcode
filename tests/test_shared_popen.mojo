# mojoui.shared beside concurrent popen (F-004): put_shared / get_shared / count_add / count_of use one per-pid atomic
# table instead of calling setenv on worker threads (which reallocates C environ beside vfork/execve in popen -> EFAULT).
from std.atomic import Atomic
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.testing import assert_equal, assert_true
from std.time import sleep
from mojoui import libc
from mojoui.serve import spawn
from mojoui.shared import ensure_shared, get_shared, put_shared, count_add, count_of
from mojoui.video import _run_text

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]


def mutator(addr: Int):
    var state = _P(unsafe_from_address=addr)
    for round in range(400):
        for s in range(300, 480):
            put_shared(s, round * 1000 + s)
            _ = get_shared(s)
            _ = count_add(s, 1)
    _ = _A.fetch_add(state, 1)


def popener(addr: Int):
    var state = _P(unsafe_from_address=addr)
    var bad = _P(unsafe_from_address=addr + 8)
    for _ in range(30):
        var out = _run_text("printf ok")
        if out != "ok":
            _ = _A.fetch_add(bad, 1)
    _ = _A.fetch_add(state, 1)


def main() raises:
    # Seed the shared table once on the main thread, as every host's ensure_shared() does.
    ensure_shared()
    put_shared(300, 42)
    assert_equal(get_shared(300), 42)
    var env_before = libc.environ()

    var words = unsafe_alloc[Int64](2)
    var base = Int(words)
    _A.store(_P(unsafe_from_address=base), 0)
    _A.store(_P(unsafe_from_address=base + 8), 0)

    for _ in range(4):
        _ = spawn[mutator](base)
    for _ in range(2):
        _ = spawn[popener](base)

    while Int(_A.load(_P(unsafe_from_address=base))) < 6:
        sleep(0.005)

    var bad_popens = Int(_A.load(_P(unsafe_from_address=base + 8)))
    words.unsafe_free()

    assert_equal(bad_popens, 0, "every concurrent popen succeeded without EFAULT")
    assert_equal(libc.environ(), env_before, "C environ pointer never reallocated after init")
    assert_equal(count_of(300), 1600, "4 mutator threads * 400 rounds counted atomically")
    assert_equal(get_shared(479), 399 * 1000 + 479)
    print("test_shared_popen: PASS")
