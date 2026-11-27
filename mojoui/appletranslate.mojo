# mojoui.appletranslate: on-device translation of a string (Apple's Translation framework, macOS 26+) through the Swift
# bridge (goal 83 M5). Nothing leaves the Mac; only language packs already on it are used (System Settings → General →
# Language & Region → Translation Languages), so a missing pack is a reason in words, never a download or a wait.
#
#   var t = Translation.start("en", "es", "Good morning")   # returns at once
#   while t.poll() == ASK_RUNNING: …                        # from update() (Swift wakes the host) or a timer
#   t.answer / t.error                                       # ASK_DONE / ASK_FAILED
#   translation_status("en", "es")                           # "installed" | "supported" (not downloaded) | "unsupported" | why
# Linux and Macs without the bridge: start() is ASK_FAILED with the reason.

from mojoui.swiftbridge import swift_why, swift_call, swift_has, swift_pump, SwiftStream, EV_FINAL, EV_ERROR, EV_END
from mojoui.applellm import ASK_RUNNING, ASK_DONE, ASK_FAILED
from mojoui.clock import now_ns
from mojoui import libc


def translate_why() -> String:
    var bridge = swift_why()
    if bridge != "":
        return "on-device translation: " + bridge
    if not swift_has("omx_translate"):
        return "this build's Swift bridge has no translation module (add `translate` to examples/<app>/swift)"
    return ""


struct Translation(Movable):
    var state: Int
    var answer: String
    var error: String
    var started_ns: Int
    var _stream: SwiftStream

    def __init__(out self):
        self.state = ASK_FAILED
        self.answer = ""
        self.error = ""
        self.started_ns = now_ns()
        self._stream = SwiftStream(0)

    @staticmethod
    def start(source: String, target: String, text: String) -> Translation:
        """Translates `text` from language `source` to `target` (BCP 47: "en", "es", "fr-CA"); returns at once."""
        var t = Translation()
        var why = translate_why()
        if why != "":
            t.error = why
            return t^
        var a = source
        var b = target
        var c = text
        var h = swift_call("omx_translate", Int(a.unsafe_ptr()), a.byte_length(), Int(b.unsafe_ptr()), b.byte_length(), Int(c.unsafe_ptr()), c.byte_length())
        _ = a.byte_length()
        _ = b.byte_length()
        _ = c.byte_length()
        if h <= 0:
            t.error = "the translation didn't start"
            return t^
        t._stream = SwiftStream(h)
        t.state = ASK_RUNNING
        return t^

    def poll(mut self) -> Int:
        if self.state != ASK_RUNNING:
            return self.state
        for e in self._stream.poll():
            if e.kind == EV_FINAL:
                self.answer = e.text
                self.state = ASK_DONE
            elif e.kind == EV_ERROR:
                self.error = e.text
                self.state = ASK_FAILED
        if self.state != ASK_RUNNING or self._stream.ended:
            self._stream.free()
            if self.state == ASK_RUNNING:
                self.state = ASK_FAILED
                self.error = "the translation ended without an answer"
        return self.state

    def cancel(mut self):
        if self.state == ASK_RUNNING:
            self._stream.free()
        self.state = ASK_FAILED
        self.error = "stopped"


def translation_status(source: String, target: String, wait_s: Float64 = 10) -> String:
    """Whether source → target can be translated here now: "installed", "supported" (the pack isn't downloaded),
    "unsupported", or why not. Waits for the answer (a test's or a settings page's question, not a UI frame's)."""
    var why = translate_why()
    if why != "":
        return why
    var a = source
    var b = target
    var s = SwiftStream(swift_call("omx_translate_status", Int(a.unsafe_ptr()), a.byte_length(), Int(b.unsafe_ptr()), b.byte_length()))
    _ = a.byte_length()
    _ = b.byte_length()
    var t0 = now_ns()
    while not s.ended and Float64(now_ns() - t0) / 1e9 < wait_s:
        for e in s.poll():
            if e.kind == EV_FINAL or e.kind == EV_ERROR:
                s.free()
                return e.text
        if not swift_pump(5):  # (inside an app: it can't wait here; Translation.start's error says the same thing)
            s.free()
            return "translation_status waits for its answer: in an app, start a Translation and read its error"
    s.free()
    return "no answer about " + source + " → " + target
