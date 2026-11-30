# The Swift bridge's line between the languages (mojoui.swiftbridge, goal 83 M1): a plain Swift call, an async Swift job
# streamed back, and who owns what. Linux (and a Mac build without the bridge): every call says why not, nothing crashes.
# Mac: OMX_SWIFT_LIB=<libomxswift.dylib> (scripts/swift_bridge.sh builds it); the ownership rules:
#   * strings to Swift are copied before the call returns (the echo's text is freed by Mojo before its Task runs);
#   * text from Swift lands in Mojo's buffer (a 200 KB event grows it: EV_TOO_SMALL, then the whole of it);
#   * a stream is a handle: free() ends it, a freed or made-up handle answers EV_UNKNOWN; after 300 streams started,
#     some cancelled mid-way, some freed before they ended, Swift holds 0 streams and 0 bytes.
#   pixi run mojo run -I . tests/test_swiftbridge.mojo
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from mojoui.swiftbridge import (swift_why, swift_call, swift_text1, swift_live, swift_pending_bytes, swift_os_version,
    swift_version, swift_wake, SwiftStream, SwiftEvent, EV_PART, EV_FINAL, EV_END, EV_ERROR, EV_UNKNOWN)
from mojoui.clock import now_ns
from mojoui import libc


def drain(mut s: SwiftStream, limit_s: Float64 = 10) -> List[SwiftEvent]:
    var out = List[SwiftEvent]()
    var t0 = now_ns()
    while not s.ended and Float64(now_ns() - t0) / 1e9 < limit_s:
        for e in s.poll():
            out.append(e.copy())
        _ = libc.usleep(2000)
    return out^


def main() raises:
    var why = swift_why()
    comptime if not CompilationTarget.is_macos():
        assert_true(why != "", "Linux says why there is no Swift")
        assert_equal(swift_call("omx_bridge_version"), -1)
        assert_equal(swift_text1("omx_hello", "x"), "")
        var none = SwiftStream(swift_call("omx_demo_ticks", 3, 1))
        assert_equal(len(none.poll()), 0)
        none.free()
        print("swift bridge: unavailable here (" + why + "): ok")
        return
    if why != "":
        print("swift bridge: BLOCKED", why)
        return
    assert_equal(swift_version(), 1)
    var os = swift_os_version()
    assert_true(os >= 140000, "macOS 14 or later")
    _ = swift_wake(False)  # (a test has no AppKit app to wake: it polls)

    # M1a: a plain call, a string each way
    var hello = swift_text1("omx_hello", "Mojo ✓")
    print("swift hello:", hello)
    assert_true(hello.startswith("Hello, Mojo ✓, from Swift"), hello)

    # M1b: an async job streamed back, part by part, in order
    var t0 = now_ns()
    var s = SwiftStream(swift_call("omx_demo_ticks", 5, 40))
    assert_true(s.handle > 0)
    var start_ms = Float64(now_ns() - t0) / 1e6
    var text = String("")
    var parts = 0
    var first_ms = -1.0
    var final = String("")
    for e in drain(s):
        if e.kind == EV_PART:
            if first_ms < 0:
                first_ms = Float64(now_ns() - t0) / 1e6
            text += e.text
            parts += 1
        elif e.kind == EV_FINAL:
            final = e.text
    s.free()
    assert_equal(parts, 5, "five parts")
    assert_equal(text, "tick 1 tick 2 tick 3 tick 4 tick 5")
    assert_equal(final, "done: 5 ticks")
    assert_true(start_ms < 50, "the call returns at once (the work runs in a Swift Task)")
    print("swift stream: 5 parts, first after", Int(first_ms), "ms, the call returned in", Int(start_ms * 1000), "us: ok")

    # ownership 1: a string handed to Swift is Swift's copy (Mojo's is gone before the Task runs)
    var e1: SwiftStream
    if True:
        var word = String("ab✓")
        e1 = SwiftStream(swift_call("omx_demo_echo", Int(word.unsafe_ptr()), word.byte_length(), 3))
        _ = word.byte_length()
    var got = drain(e1)
    e1.free()
    assert_equal(got[0].text, "ab✓ab✓ab✓")

    # ownership 2: a big event grows Mojo's buffer (Swift copies only when it fits)
    var w = String("0123456789")
    var big = SwiftStream(swift_call("omx_demo_echo", Int(w.unsafe_ptr()), w.byte_length(), 20000))
    _ = w.byte_length()
    var b = drain(big)
    big.free()
    assert_equal(b[0].kind, EV_FINAL)
    assert_equal(b[0].text.byte_length(), 200000, "200 KB in one event")

    # ownership 3: handles, not addresses: a freed or made-up one answers EV_UNKNOWN
    var len_cell = List[Int](length=1, fill=0)
    var buf = List[UInt8](length=16, fill=0)
    var dead = SwiftStream(swift_call("omx_demo_ticks", 1, 1))
    var dead_handle = dead.handle
    dead.free()
    assert_equal(swift_call("omx_next", dead_handle, Int(buf.unsafe_ptr()), 16, Int(len_cell.unsafe_ptr())), EV_UNKNOWN)
    assert_equal(swift_call("omx_next", 987654321, Int(buf.unsafe_ptr()), 16, Int(len_cell.unsafe_ptr())), EV_UNKNOWN)
    assert_equal(swift_call("omx_free", 987654321), -1)
    _ = len(buf)
    _ = len(len_cell)

    # ownership 4: 300 streams: a third run to the end, a third cancelled mid-way, a third freed before they end
    var many = List[SwiftStream]()
    for k in range(300):
        many.append(SwiftStream(swift_call("omx_demo_ticks", 4, 5)))
    _ = libc.usleep(8000)
    for k in range(300):
        if k % 3 == 1:
            many[k].cancel()
        elif k % 3 == 2:
            many[k].free()
    for k in range(300):
        if k % 3 == 0:
            _ = drain(many[k])
        many[k].free()
    _ = libc.usleep(100_000)  # (cancelled Tasks wind down)
    var live = swift_live()
    var held = swift_pending_bytes()
    print("swift ownership: 300 streams freed → live", live, "pending bytes", held)
    assert_equal(live, 0, "every stream freed")
    assert_equal(held, 0, "no events left behind")
    print("swift bridge: ok")
