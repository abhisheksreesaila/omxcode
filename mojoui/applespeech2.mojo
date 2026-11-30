# mojoui.applespeech2: Apple's new on-device speech analyser (SpeechAnalyzer + SpeechTranscriber, macOS 26+) through the
# Swift bridge (goal 83 M3). Nothing leaves the Mac. The same five calls, with the same signatures and SpeechEvents, as
# goal 82's mojoui.applespeech (SFSpeechRecognizer), so mojoui.dictation switches engines by name (ANALYZER_ENGINE):
#
#   var a = analyzer_begin("en-US")    # (session, "") or (0, why): no bridge, macOS older than 26, no analyser here
#   analyzer_feed(a[0], samples)       # 16 kHz mono floats, any time (copied before it returns)
#   var got = analyzer_poll(a[0])      # (List[SpeechEvent], why): PARTIAL = every word so far (may change), FINAL at the end
#   analyzer_end(a[0])                 # no more audio: the last words are finalised, the FINAL follows
#   analyzer_free(a[0])
#
# Also: analyzer_listen(locale) captures the microphone inside Swift (AVAudioEngine) for an app with no microphone of its
# own (feed nothing; end() stops it). A language whose model isn't on the Mac yet is "why" from the first poll; it is
# downloaded only when the app says yes: $MOJOUI_ANALYZER_DOWNLOAD=1 (or analyzer_begin_with(locale, download=True)).
# Partial words come with the transcriber's fastResults by default (first words ~0.7 s after the voice instead of ~3.6 s,
# the same accuracy on goal 83's clips, D-8805); $MOJOUI_ANALYZER_FAST=0 for its slower, steadier partials.
# Permission: the microphone's (analyzer_listen only: NSMicrophoneUsageDescription, System Settings → Privacy &
# Security → Microphone). Fed audio needs no permission. Updates wake an AppKit host (App.jobs_message), or poll on a timer.
# Linux and Macs without the bridge: begin answers (0, why).

from std.os import getenv
from mojoui.speech import SpeechEvent, PARTIAL, FINAL
from mojoui.swiftbridge import swift_why, swift_call, swift_has, swift_events, swift_gone, SwiftEvent, EV_SNAP, EV_PART, EV_FINAL, EV_ERROR, EV_END
from mojoui.clock import now_ns

comptime ANALYZER_ENGINE = "analyzer"  # mojoui.dictation's engine name for this one ("analyzer" or "analyzer:<locale>")
comptime _DOWNLOAD = 1
comptime _MIC = 2
comptime _FAST = 4


def is_analyzer_engine(engine: String) -> Bool:
    return engine == ANALYZER_ENGINE or engine.startswith(ANALYZER_ENGINE + ":")


def analyzer_locale(engine: String) -> String:
    """"analyzer:en-GB" → "en-GB"; "analyzer" → "" (the Mac's own language)."""
    return String(engine[byte = String(ANALYZER_ENGINE).byte_length() + 1 :]) if engine.startswith(ANALYZER_ENGINE + ":") else String("")


def analyzer_why() -> String:
    """"" when the analyser can start on this Mac; else why not."""
    var bridge = swift_why()
    if bridge != "":
        return "Apple's speech analyser: " + bridge
    if not swift_has("omx_speech2_status"):
        return "this build's Swift bridge has no speech module (add `speech` to examples/<app>/swift)"
    var st = swift_call("omx_speech2_status")
    if st == 4:
        return "Apple's speech analyser needs macOS 26 or later"
    if st != 0:
        return "Apple's speech analyser isn't available on this Mac"
    return ""


def analyzer_begin_with(locale: String, download: Bool = False, mic: Bool = False, fast: Bool = False) -> Tuple[Int, String]:
    var why = analyzer_why()
    if why != "":
        return (0, why)
    var flags = (_DOWNLOAD if download else 0) | (_MIC if mic else 0) | (_FAST if fast else 0)
    var loc = locale
    var h = swift_call("omx_speech2_begin", Int(loc.unsafe_ptr()), loc.byte_length(), flags)
    _ = loc.byte_length()
    if h <= 0:
        return (0, String("Apple's speech analyser didn't start"))
    return (h, String(""))


def analyzer_begin(locale: String) -> Tuple[Int, String]:
    return analyzer_begin_with(locale, getenv("MOJOUI_ANALYZER_DOWNLOAD", "0") == "1", False, getenv("MOJOUI_ANALYZER_FAST", "1") != "0")


def analyzer_listen(locale: String) -> Tuple[Int, String]:
    """A session fed by the microphone, captured in Swift (nothing to feed)."""
    return analyzer_begin_with(locale, getenv("MOJOUI_ANALYZER_DOWNLOAD", "0") == "1", True, getenv("MOJOUI_ANALYZER_FAST", "1") != "0")


def analyzer_feed(slot: Int, samples: List[Float32]):
    if slot <= 0 or len(samples) == 0:
        return
    _ = swift_call("omx_speech2_feed", slot, Int(samples.unsafe_ptr()), len(samples))
    _ = len(samples)  # (alive across the call: Swift copies the samples before it returns)


def analyzer_end(slot: Int):
    if slot > 0:
        _ = swift_call("omx_speech2_end", slot)


def analyzer_poll(slot: Int) -> Tuple[List[SpeechEvent], String]:
    var out = List[SpeechEvent]()
    var why = String("")
    var buf = List[UInt8]()
    var now = now_ns()
    for e in swift_events(slot, buf):
        if e.kind == EV_SNAP or e.kind == EV_PART:
            out.append(SpeechEvent(PARTIAL, e.text, 0.0, 0, now))
        elif e.kind == EV_FINAL:
            out.append(SpeechEvent(FINAL, e.text, 0.0, 0, now))
        elif e.kind == EV_ERROR:
            if swift_gone(e):  # (a session already freed: nothing more to say)
                break
            why = e.text
            out.append(SpeechEvent(FINAL, String(""), 0.0, 0, now))  # (an error ends the session, as apple_poll's does)
    return (out^, why^)


def analyzer_free(slot: Int):
    if slot > 0:
        _ = swift_call("omx_free", slot)
