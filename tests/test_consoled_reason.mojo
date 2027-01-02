# consoled: the line of MAX's log that says why a model's server ended (D-12650), and a reply given for a proxy that will never
# get one. Build with -I examples/consoled.
#   scripts/mojo_flare.sh build -I examples/consoled tests/test_consoled_reason.mojo -o build/test_consoled_reason
from std.testing import assert_equal, assert_true, assert_false
from supervisor import why_in
from mojoui.serve import Pipe


def main() raises:
    # the real log of MAX 26.8 on an NVIDIA T4 (1 January 2027)
    var t4 = String("06:16:51.437 INFO: Still compiling model (58.1s elapsed)\nLLVM ERROR: Cannot select: intrinsic %llvm.nvvm.ldmatrix.sync.aligned.m8n8.x4.b16\n"
                    "06:17:34.331 ERROR: Worker crashed (Aborted), shutting down...\n06:17:34.340 ERROR: Exception in ASGI application\n    await fut\nasyncio.exceptions.CancelledError\n")
    assert_equal(why_in(t4), "LLVM ERROR: Cannot select: intrinsic %llvm.nvvm.ldmatrix.sync.aligned.m8n8.x4.b16.")
    assert_equal(why_in("06:17:34.331 ERROR: Worker crashed (Killed), shutting down...\n  x\n"), "Worker crashed (Killed), shutting down...")
    assert_equal(why_in('  raise ValueError("no")\nValueError: no such encoding\n'), "ValueError: no such encoding.")
    assert_equal(why_in("starting\nboom\n\n"), "boom.")
    assert_equal(why_in(""), "")
    var long = why_in("Error: " + String("é") * 400)
    assert_true(long.byte_length() <= 300 and long.endswith("é…"))

    var p = Pipe()
    assert_true(p.answer(503, "application/json", "{}"))
    assert_equal(p.status(), 503)
    assert_true(p.closed())
    assert_false(p.answer(500, "text/plain", "late"))
    assert_equal(p.status(), 503)
    p.release()
    var q = Pipe()
    q.set_head(200, "text/plain")  # (the upstream's own reply has begun: it stays)
    assert_false(q.answer(503, "application/json", "{}"))
    assert_equal(q.status(), 200)
    q.release()
    print("consoled reason: ok")
