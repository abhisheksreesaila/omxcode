# Goal 83 M5 extra: en → hi and hi → en through mojoui.appletranslate on the Mac (the owner's Hindi pack, 2026-11-30).
# Non-Latin output both ways through the bridge's (ptr, len) UTF-8 strings. Run: scripts/mac-swift-test docs/goals/83/probe_translate_hi.mojo translate
from mojoui.appletranslate import Translation, translation_status
from mojoui.applellm import ASK_RUNNING, ASK_DONE
from mojoui.swiftbridge import swift_live, swift_wake, swift_pump
from mojoui.clock import now_ns
from mojoui import libc


def run(src: String, dst: String, text: String) -> String:
    var t0 = now_ns()
    var t = Translation.start(src, dst, text)
    while t.poll() == ASK_RUNNING and Float64(now_ns() - t0) / 1e9 < 30:
        _ = swift_pump(5)
    if t.state != ASK_DONE:
        return "FAIL " + t.error
    print("FACT", src + "_" + dst + "_ms", Int((now_ns() - t0) // 1_000_000))
    return t.answer


def main() raises:
    _ = swift_wake(False)
    print("FACT status_en_hi", translation_status("en", "hi"))
    var hi = run("en", "hi", "Good morning! Thank you for your help, my friend.")
    print("FACT en_hi", hi, "(bytes", hi.byte_length(), ")")
    var back = run("hi", "en", hi)
    print("FACT hi_en", back)
    _ = libc.usleep(50_000)
    print("FACT live_after", swift_live())
