# Apple's on-device model through the Swift bridge (mojoui.applellm, goal 83 M2). Linux: start() fails at once and says
# why. Mac (OMX_SWIFT_LIB with the llm module; scripts/mac-swift-test): a streamed answer, a system prompt obeyed, a
# cancel, guided JSON. Prints FACT lines that docs/goals/83-check.py judges; BLOCKED when Apple Intelligence can't run.
#   pixi run mojo run -I . tests/test_applellm.mojo
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from mojoui.applellm import AppleLlmCall, apple_llm_why, ASK_RUNNING, ASK_DONE, ASK_FAILED, APPLE_PROVIDER
from mojoui.swiftbridge import swift_live, swift_wake, swift_pump
from mojoui.clock import now_ns
from mojoui import libc


def ms_since(t0: Int) -> Int:
    return Int((now_ns() - t0) // 1_000_000)


def finish(mut c: AppleLlmCall, limit_s: Float64 = 90) -> Int:
    while c.poll() == ASK_RUNNING and c.seconds() < limit_s:
        swift_pump(5)
    return c.state


def one_line(s: String) -> String:
    return s.replace("\n", " ")


def main() raises:
    assert_equal(APPLE_PROVIDER, "apple")
    comptime if not CompilationTarget.is_macos():
        var c = AppleLlmCall.start("system", "hello")
        assert_equal(c.state, ASK_FAILED)
        assert_true("macOS" in c.error, c.error)
        assert_equal(c.poll(), ASK_FAILED)
        print("applellm: unavailable here (" + c.error + ")")
        return
    swift_pump(1500)  # (a program with no app: the framework settles on the main queue, as it would in an app's run loop)
    var why = apple_llm_why()
    if why != "":
        print("applellm: BLOCKED", why)
        return
    _ = swift_wake(False)

    # a streamed answer
    var t0 = now_ns()
    var s = AppleLlmCall.start("You are a concise writer.", "Write three short sentences about the sea.")
    var start_us = Int((now_ns() - t0) // 1000)
    assert_equal(s.state, ASK_RUNNING)
    var st = finish(s)
    if st != ASK_DONE:
        print("applellm: FAIL stream:", s.error)
        return
    print("FACT stream_parts", s.parts)
    print("FACT first_ms", Int((s.first_ns - t0) // 1_000_000))
    print("FACT done_ms", ms_since(t0))
    print("FACT start_us", start_us)
    print("stream answer:", one_line(s.answer))
    assert_true(s.answer == s.partial, "the parts add up to the answer")

    # a system prompt obeyed
    var p = AppleLlmCall.start("Whatever the user writes, answer with exactly one word: PINEAPPLE. Never any other word.", "What is the capital of France?")
    if finish(p) != ASK_DONE:
        print("applellm: FAIL system:", p.error)
        return
    print("FACT system_answer", one_line(p.answer))
    print("FACT system_obeyed", 1 if "pineapple" in p.answer.lower() else 0)

    # cancel a long answer once it has started
    var c = AppleLlmCall.start("", "Write a 600-word story about a lighthouse keeper and a storm.")
    var waited = now_ns()
    while c.poll() == ASK_RUNNING and c.parts == 0 and Float64(now_ns() - waited) / 1e9 < 60:
        swift_pump(5)
    var parts_then = c.parts
    var tc = now_ns()
    c.cancel()
    var live = swift_live()
    while live != 0 and Float64(now_ns() - tc) / 1e9 < 5:
        swift_pump(5)
        live = swift_live()
    print("FACT cancel_s", Float64(now_ns() - tc) / 1e9)
    print("FACT cancel_live", live)
    print("FACT cancel_parts_before", parts_then)
    assert_equal(c.state, ASK_FAILED)
    assert_equal(c.error, "stopped")
    assert_equal(c.poll(), ASK_FAILED, "nothing after a cancel")

    # guided output: JSON that fits a schema
    var schema = String('{"type":"object","properties":{"city":{"type":"string"},"population":{"type":"integer","description":"people living there"},'
                        + '"landmarks":{"type":"array","items":{"type":"string"},"maxItems":3}},"required":["city","population","landmarks"]}')
    var g = AppleLlmCall.start("You answer with facts.", "Tell me about Paris.", schema)
    if finish(g) != ASK_DONE:
        print("applellm: FAIL guided:", g.error)
        return
    print("FACT guided_json", one_line(g.answer))
    print("FACT guided_parts", g.parts)
    _ = libc.usleep(50_000)
    print("FACT live_after", swift_live())
    print("applellm: ok")
