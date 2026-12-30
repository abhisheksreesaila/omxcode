# mojoui.dictation's engines (goal 84): which one an app starts with and which one listens. Linux: Parakeet. macOS with
# the Swift bridge's speech module: Apple's speech analyser by default (no Speech Recognition permission for fed audio),
# and a recording ($ENGINES_CLIP, LibriSpeech with its .txt beside) transcribed through Dictation as pnote does (no
# load_wav in this process: D-8813). $ENGINES_EXPECT=fallback (a Mac run with OMX_SWIFT_LIB naming no file): no analyser,
# so the default is Apple's recogniser and an "analyzer" engine falls back to it at start().
# Prints `engines default: <name>`, `engines used: <name>`, `engines wer: <errors> / <words>`, `engines: ok`.
from std.os import getenv
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from mojoui.dictation import Dictation, default_engine, recogniser_locale, word_errors, PARAKEET, RECOGNISER
from mojoui.applespeech2 import ANALYZER_ENGINE, analyzer_why
from mojoui.speech import FINAL
from mojoui import libc


def main() raises:
    assert_equal(recogniser_locale(RECOGNISER), "", "the recogniser's default name is the Mac's own language")
    assert_equal(recogniser_locale(PARAKEET), "", "so is Linux's model name, from a shared setting")
    assert_equal(recogniser_locale("en-GB"), "en-GB", "a locale stays a locale")
    var d = default_engine()
    print("engines default:", d)
    comptime if not CompilationTarget.is_macos():
        assert_equal(d, PARAKEET, "Linux keeps Parakeet")
        assert_equal(Dictation().engine, PARAKEET)
        print("engines: ok")
        return
    var fallback = getenv("ENGINES_EXPECT", "") == "fallback"
    if fallback:
        assert_true(analyzer_why() != "", "no bridge: the analyser says why")
        assert_equal(d, RECOGNISER, "without the analyser the recogniser is the default")
        var ears = Dictation("file:" + getenv("ENGINES_CLIP", ""), ANALYZER_ENGINE)
        var ok = ears.start()
        print("engines used:", ears.engine_used(), "| started", ok, "|", ears.why)
        assert_equal(ears.engine_used(), RECOGNISER, "an analyser engine falls back to the recogniser")
        assert_true(ok or ears.why.find("speech recognition").or_else(-1) >= 0, "it started, or says the recogniser's permission is missing: " + ears.why)
        ears.cancel()
        print("engines: ok")
        return
    assert_equal(analyzer_why(), "", "the analyser is here")
    assert_equal(d, ANALYZER_ENGINE, "the analyser is the Mac's default")
    var clip = getenv("ENGINES_CLIP", "")
    var ears = Dictation("file:" + clip)  # (the default argument, PARAKEET, means the Mac's own default)
    assert_equal(ears.engine, ANALYZER_ENGINE, "Dictation() on a Mac starts with the analyser")
    assert_true(ears.start(), "it starts: " + ears.why)
    print("engines used:", ears.engine_used())
    assert_equal(ears.engine_used(), ANALYZER_ENGINE)
    var heard = String("")
    var stop_at = Int(getenv("ENGINES_SECONDS", "10")) * 1000 // 30
    for k in range(stop_at + 300):
        _ = libc.usleep(30_000)
        if k == stop_at:
            ears.stop()
        for e in ears.tick():
            if e.kind == FINAL and e.text != "":
                heard += " " + e.text
        if k > stop_at and not ears.busy():
            break
    assert_true(ears.why == "", "no complaint: " + ears.why)
    var want = String(open(String(clip[byte = 0 : clip.byte_length() - 4]) + ".txt", "r").read())
    var e = word_errors(want, heard)
    print("engines hyp:", heard.strip())
    print("engines wer:", e[0], "/", e[1])
    assert_true(Float64(e[0]) / Float64(max(e[1], 1)) <= 0.10, "word errors within 10 %")
    print("engines: ok")
