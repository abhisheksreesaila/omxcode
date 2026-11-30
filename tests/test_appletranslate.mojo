# On-device translation through the Swift bridge (mojoui.appletranslate, goal 83 M5). Linux: start() says why not.
# Mac (OMX_SWIFT_LIB with the translate module): en → es of a fixed sentence; BLOCKED with the language pack to download.
#   pixi run mojo run -I . tests/test_appletranslate.mojo
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from mojoui.appletranslate import Translation, translation_status, translate_why
from mojoui.applellm import ASK_RUNNING, ASK_DONE, ASK_FAILED
from mojoui.swiftbridge import swift_live, swift_wake, swift_pump
from mojoui.clock import now_ns
from mojoui import libc


def main() raises:
    comptime if not CompilationTarget.is_macos():
        var t = Translation.start("en", "es", "Good morning")
        assert_equal(t.state, ASK_FAILED)
        assert_true("macOS" in t.error, t.error)
        print("appletranslate: unavailable here (" + t.error + ")")
        return
    var why = translate_why()
    if why != "":
        print("appletranslate: BLOCKED", why)
        return
    _ = swift_wake(False)
    var st = translation_status("en", "es")
    print("FACT status_en_es", st)
    for other in ["fr", "de", "it", "pt", "ja", "zh", "ko", "hi", "ar", "ru"]:  # (which packs this Mac has: reported only)
        print("FACT status_en_" + String(other), translation_status("en", String(other)))
    if st != "installed":
        print("appletranslate: BLOCKED the English → Spanish pack is", st, "(System Settings → General → Language & Region → Translation Languages → Spanish: download)")
        return
    var t0 = now_ns()
    var t = Translation.start("en", "es", "Good morning! Thank you for your help, my friend.")
    while t.poll() == ASK_RUNNING and Float64(now_ns() - t0) / 1e9 < 30:
        swift_pump(5)
    if t.state != ASK_DONE:
        print("appletranslate: FAIL", t.error)
        return
    print("FACT translated", t.answer)
    print("FACT translate_ms", Int((now_ns() - t0) // 1_000_000))
    _ = libc.usleep(50_000)
    print("FACT live_after", swift_live())
    print("appletranslate: ok")
