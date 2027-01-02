# consoled: the line of MAX's log that says why a model's server ended (D-12650), and a reply given for a proxy that will never
# get one. Build with -I examples/consoled.
#   scripts/mojo_flare.sh build -I examples/consoled tests/test_consoled_reason.mojo -o build/test_consoled_reason
from std.testing import assert_equal, assert_true, assert_false
from supervisor import why_in
from mojoui.serve import Pipe
from mojoui.process import file_tail


def main() raises:
    # the real log of MAX 26.8 on an NVIDIA T4 (1 January 2027)
    var t4 = String("06:16:51.437 INFO: Still compiling model (58.1s elapsed)\nLLVM ERROR: Cannot select: intrinsic %llvm.nvvm.ldmatrix.sync.aligned.m8n8.x4.b16\n"
                    "06:17:34.331 ERROR: Worker crashed (Aborted), shutting down...\n06:17:34.340 ERROR: Exception in ASGI application\n    await fut\nasyncio.exceptions.CancelledError\n")
    assert_equal(why_in(t4), "LLVM ERROR: Cannot select: intrinsic %llvm.nvvm.ldmatrix.sync.aligned.m8n8.x4.b16.")
    assert_equal(why_in("06:17:34.331 ERROR: Worker crashed (Killed), shutting down...\n  x\n"), "Worker crashed (Killed), shutting down...")
    assert_equal(why_in('  raise ValueError("no")\nValueError: no such encoding\n'), "ValueError: no such encoding.")
    assert_equal(why_in("starting\nboom\n\n"), "boom.")
    assert_equal(why_in(""), "")
    # the real log of a third model on a full RTX 3090 (2 January 2027)
    var full = String('ValueError: Model setup failed, not ready for execution.  Modular internal detail: An error occurred in kernel entry point named "__primitive_100_async":\n'
                      "At max/gpu/host/device_context.mojo:3767:41: Memory manager cannot satisfy allocation (unaccounted): cuda[0]; direct device allocation also failed: CUDA call failed: CUDA_ERROR_OUT_OF_MEMORY (out of memory)\n02:37:02.679 ERROR: Worker crashed (1), shutting down...\n")
    assert_equal(why_in(full), "the graphics card has too little free memory for it. Stop another model, or pick a smaller one.")
    var long = why_in("Error: " + String("é") * 400)
    assert_true(long.byte_length() <= 300 and long.endswith("é…"))

    # a second start's log: its first line counts, the first start's doesn't, and no line at all is no reason
    var path = String("/tmp/omx-test-reason.log")
    with open(path, "w") as f:
        f.write("Error: old")
    assert_equal(why_in(file_tail(path, 32_000, 10)), "")
    with open(path, "w") as f:
        f.write("Error: oldError: new\nlast\n")
    assert_equal(why_in(file_tail(path, 32_000, 10)), "Error: new.")
    assert_equal(file_tail(path, 8, 10), "last\n")
    with open(path, "w") as f:
        f.write("日本語 Error: x\n")
    assert_true(file_tail(path, 32_000, 1).find("Error: x").or_else(-1) >= 0)  # (from the middle of a letter)
    assert_equal(why_in("Error: refused, Authorization: Bearer abcdef123456\n").find("abcdef").or_else(-1), -1)

    var p = Pipe()
    assert_true(p.answer(503, "application/json", "{}"))
    assert_equal(p.status(), 503)
    assert_true(p.closed())
    assert_false(p.answer(500, "text/plain", "late"))
    p.set_head(200, "text/plain")  # (the upstream answered after all: too late)
    p.write("more")
    p.close()
    assert_equal(p.status(), 503)
    assert_equal(p.content_type(), "application/json")
    assert_equal(p.total(), 2)
    p.release()
    var q = Pipe()
    q.set_head(200, "text/plain")  # (the upstream's own reply has begun: it stays)
    assert_false(q.answer(503, "application/json", "{}"))
    assert_equal(q.status(), 200)
    q.release()
    print("consoled reason: ok")
