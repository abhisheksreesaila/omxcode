# Goal 83 M3's comparison: goal 82-c's SFSpeechRecognizer engine (mojoui/applespeech.mojo on that branch, read and staged
# as applespeech_82c.mojo by docs/goals/83-check.py, never edited) on the same clips, the same way tests/test_applespeech2
# plays them (as a microphone, then all at once). Mac only. FACT sf* lines; "sfspeech: BLOCKED why" without permission.
from std.os import getenv
from applespeech_82c import apple_begin, apple_feed, apple_end, apple_poll, apple_free, apple_status
from mojoui.speech import SpeechEvent, PARTIAL, FINAL
from mojoui.audio import load_wav, RATE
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
    print("sfspeech authorization status", apple_status())
    var folder = getenv("SPEECH2_FOLDER", "docs/goals/43/clips")
    var clips = getenv("SPEECH2_CLIPS", "1284-1180-0000,2094-142345-0001,2300-131720-0000,1089-134686-0000").split(",")
    var locale = getenv("SPEECH2_LOCALE", "en-US")
    var errors = 0
    var words = 0
    var first_sum = 0.0
    var final_sum = 0.0
    var audio_s = 0.0
    var burst_s = 0.0
    for c in clips:
        var clip = String(c)
        var samples = load_wav(folder + "/" + clip + ".wav")
        var reference = String(open(folder + "/" + clip + ".txt", "r").read())
        var seconds = Float64(len(samples)) / RATE
        var onset = onset_s(samples)
        var a = apple_begin(locale)
        if a[0] == 0:
            print("sfspeech: BLOCKED", a[1])
            return
        var t0 = now_ns()
        var fed = 0
        var ended = False
        var end_ns = 0
        var first = -1.0
        var text = String("")
        var done = False
        while not done:
            var t = Float64(now_ns() - t0) / 1e9
            var due = min(len(samples), Int(t * RATE))
            if due > fed:
                apple_feed(a[0], List[Float32](samples[fed:due]))
                fed = due
            if fed >= len(samples) and not ended and t > seconds + 0.4:
                apple_end(a[0])
                ended = True
                end_ns = now_ns()
            var got = apple_poll(a[0])
            if got[1] != "":
                print("sfspeech: BLOCKED", got[1])
                return
            for e in got[0]:
                if e.kind == PARTIAL and e.text != "" and first < 0:
                    first = t - onset
                elif e.kind == FINAL:
                    text = e.text
                    done = True
            if t > seconds + 30:
                print("sfspeech: FAIL no final for", clip)
                return
            _ = libc.usleep(30_000)
        var final_ms = Float64(now_ns() - end_ns) / 1e6
        apple_free(a[0])
        var e = word_errors(reference, text)
        errors += e[0]
        words += e[1]
        first_sum += first
        final_sum += final_ms
        audio_s += seconds
        print("sf clip", clip, "WER", e[0], "/", e[1], "first words", Int(first * 1000), "ms, final", Int(final_ms), "ms after end:", text)
        var b = apple_begin(locale)
        var tb = now_ns()
        apple_feed(b[0], samples)
        apple_end(b[0])
        var bdone = False
        while not bdone and Float64(now_ns() - tb) / 1e9 < 60:
            for ev in apple_poll(b[0])[0]:
                if ev.kind == FINAL:
                    bdone = True
            _ = libc.usleep(2000)
        burst_s += Float64(now_ns() - tb) / 1e9
        apple_free(b[0])
    var n = len(clips)
    print("FACT sfwer", errors, words)
    print("FACT sf_first_ms", Int(first_sum / Float64(n) * 1000))
    print("FACT sf_final_ms", Int(final_sum / Float64(n)))
    print("FACT sf_rtf", burst_s / audio_s)
    print("sfspeech: ok")
