# Apple's new speech analyser through the Swift bridge (mojoui.applespeech2, goal 83 M3). Linux: begin says why not.
# Mac (OMX_SWIFT_LIB with the speech module; scripts/mac-swift-test): LibriSpeech clips played as a microphone would
# (30 ms of samples every 30 ms, then end), partial results while they play, the final text after end; the word errors
# over all clips, then the same clips fed at once (how fast the analyser itself is). FACT lines for the checker.
#   SPEECH2_FOLDER (default docs/goals/43/clips), SPEECH2_CLIPS (comma-separated names), SPEECH2_LOCALE (default en-US)
#   pixi run mojo run -I . tests/test_applespeech2.mojo
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from std.os import getenv
from mojoui.applespeech2 import (analyzer_begin, analyzer_feed, analyzer_end, analyzer_poll, analyzer_free, analyzer_why,
    is_analyzer_engine, analyzer_locale, ANALYZER_ENGINE)
from mojoui.speech import SpeechEvent, PARTIAL, FINAL
from mojoui.audio import load_wav, RATE
from mojoui.swiftbridge import swift_live, swift_wake
from mojoui.clock import now_ns
from mojoui import libc


def words_of(text: String) -> List[String]:
    var out = List[String]()
    var cur = String("")
    for b in text.as_bytes():
        var c = Int(b)
        if c >= 65 and c <= 90:
            c += 32
        if (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 39:
            cur += chr(c)
        elif cur != "":
            out.append(cur)
            cur = ""
    if cur != "":
        out.append(cur)
    return out^


def word_errors(reference: String, heard: String) -> Tuple[Int, Int]:
    var r = words_of(reference)
    var h = words_of(heard)
    var prev = List[Int]()
    for j in range(len(h) + 1):
        prev.append(j)
    for i in range(1, len(r) + 1):
        var cur = List[Int]()
        cur.append(i)
        for j in range(1, len(h) + 1):
            cur.append(min(prev[j - 1] + (0 if r[i - 1] == h[j - 1] else 1), min(prev[j] + 1, cur[j - 1] + 1)))
        prev = cur^
    return (prev[len(h)], len(r))


def onset_s(samples: List[Float32]) -> Float64:
    for k in range(0, len(samples) - 320, 320):
        var sq = Float64(0)
        for i in range(k, k + 320):
            sq += Float64(samples[i]) * Float64(samples[i])
        if sq / 320 > 0.015 * 0.015:
            return Float64(k) / RATE
    return 0.0


def main() raises:
    assert_true(is_analyzer_engine("analyzer") and is_analyzer_engine("analyzer:en-GB") and not is_analyzer_engine("en-US"))
    assert_equal(analyzer_locale("analyzer:en-GB"), "en-GB")
    assert_equal(analyzer_locale(ANALYZER_ENGINE), "")
    comptime if not CompilationTarget.is_macos():
        var a = analyzer_begin("en-US")
        assert_equal(a[0], 0)
        assert_true("macOS" in a[1], a[1])
        var p = analyzer_poll(0)
        assert_equal(len(p[0]), 0)
        print("applespeech2: unavailable here (" + a[1] + ")")
        return
    var why = analyzer_why()
    if why != "":
        print("applespeech2: BLOCKED", why)
        return
    _ = swift_wake(False)
    var folder = getenv("SPEECH2_FOLDER", "docs/goals/43/clips")
    var clips = getenv("SPEECH2_CLIPS", "1284-1180-0000,2094-142345-0001,2300-131720-0000,1089-134686-0000").split(",")
    var locale = getenv("SPEECH2_LOCALE", "en-US")
    var errors = 0
    var words = 0
    var partials = 0
    var first_sum = 0.0
    var final_sum = 0.0
    var audio_s = 0.0
    var burst_s = 0.0
    var min_partials = 1 << 30
    for c in clips:
        var clip = String(c)
        var samples = load_wav(folder + "/" + clip + ".wav")
        var reference = String(open(folder + "/" + clip + ".txt", "r").read())
        var seconds = Float64(len(samples)) / RATE
        var onset = onset_s(samples)
        # 1) as a microphone: 30 ms every 30 ms, then end
        var a = analyzer_begin(locale)
        if a[0] == 0:
            print("applespeech2: BLOCKED", a[1])
            return
        var t0 = now_ns()
        var fed = 0
        var ended = False
        var end_ns = 0
        var first = -1.0
        var text = String("")
        var done = False
        var clip_partials = 0
        while not done:
            var t = Float64(now_ns() - t0) / 1e9
            var due = min(len(samples), Int(t * RATE))
            if due > fed:
                analyzer_feed(a[0], List[Float32](samples[fed:due]))
                fed = due
            if fed >= len(samples) and not ended and t > seconds + 0.4:
                analyzer_end(a[0])
                ended = True
                end_ns = now_ns()
            var got = analyzer_poll(a[0])
            if got[1] != "":  # (a language model missing is the Mac's state: BLOCKED; anything else stopping it is a failure)
                print(("applespeech2: BLOCKED " if "isn't on this Mac yet" in got[1] or "has no model for" in got[1] else "applespeech2: FAIL ") + got[1])
                analyzer_free(a[0])
                return
            for e in got[0]:
                if e.kind == PARTIAL and e.text != "":
                    clip_partials += 1
                    if first < 0:
                        first = t - onset
                elif e.kind == FINAL:
                    text = e.text
                    done = True
            if t > seconds + 30:
                print("applespeech2: FAIL no final for", clip)
                analyzer_free(a[0])
                return
            _ = libc.usleep(30_000)
        var final_ms = Float64(now_ns() - end_ns) / 1e6
        analyzer_free(a[0])
        var e = word_errors(reference, text)
        errors += e[0]
        words += e[1]
        partials += clip_partials
        min_partials = min(min_partials, clip_partials)
        if first < 0:
            print("applespeech2: FAIL no partial words before the final for", clip)
            return
        first_sum += first
        final_sum += final_ms
        audio_s += seconds
        print("clip", clip, "WER", e[0], "/", e[1], "partials", clip_partials, "first words", Int(first * 1000), "ms after the voice, final",
              Int(final_ms), "ms after end:", text)
        # 2) all at once: how long the analyser itself takes for the clip
        var b = analyzer_begin(locale)
        var tb = now_ns()
        analyzer_feed(b[0], samples)
        analyzer_end(b[0])
        var bdone = False
        while not bdone and Float64(now_ns() - tb) / 1e9 < 60:
            for ev in analyzer_poll(b[0])[0]:
                if ev.kind == FINAL:
                    bdone = True
            _ = libc.usleep(2000)
        burst_s += Float64(now_ns() - tb) / 1e9
        analyzer_free(b[0])
    var n = len(clips)
    print("FACT analyzer_wer", errors, words)
    print("FACT analyzer_partials", partials)
    print("FACT analyzer_min_clip_partials", min_partials)
    print("FACT analyzer_first_ms", Int(first_sum / Float64(n) * 1000))
    print("FACT analyzer_final_ms", Int(final_sum / Float64(n)))
    print("FACT analyzer_rtf", burst_s / audio_s)
    _ = libc.usleep(100_000)
    print("FACT analyzer_live_after", swift_live())
    print("applespeech2: ok")
