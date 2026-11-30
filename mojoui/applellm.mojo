# mojoui.applellm: Apple's on-device language model (Foundation Models, macOS 26+, Apple Intelligence on) as one more
# brain for an app's AI features (goal 83 M2). No key, no network, nothing leaves the Mac. Shaped like goal 82's
# mojoui.aisettings.BrainCall (start → poll from the app's timer or update() → answer / error, cancel), with the same
# ASK_* numbers, so an app adds "Apple on-device" as one more provider (APPLE_PROVIDER) without changing anything else.
#
#   var why = apple_llm_why()                          # "" when the model is ready; else why not, with what to turn on
#   var call = AppleLlmCall.start(system, user)        # returns at once: a Swift Task does the asking
#   while call.poll() == ASK_RUNNING: call.partial …   # the words so far (stream them into the window)
#   call.answer / call.error                           # ASK_DONE / ASK_FAILED
#   call.cancel()                                      # stops the model; state ASK_FAILED, error "stopped"
#   AppleLlmCall.start(system, user, schema='{"type":"object",…}')   # guided: the answer is JSON that fits the schema
#
# Updates: every event wakes an AppKit host (App.jobs_message → update(): call poll() there), or poll from a timer.
# The schema is a JSON Schema: object, string (enum → one of), integer, number, boolean, array (minItems/maxItems),
# nested objects; `required` names what must be there (all when absent); properties keep their written order.
# Linux and Macs without the bridge: start() is ASK_FAILED at once with apple_llm_why()'s words.

from mojoui.swiftbridge import swift_why, swift_call, swift_has, swift_text_n, SwiftStream, EV_PART, EV_SNAP, EV_FINAL, EV_ERROR, EV_END
from mojoui.clock import now_ns

comptime ASK_RUNNING = 1  # (mojoui.aisettings' numbers: goal 83's checker compares them with goal 82's)
comptime ASK_DONE = 2
comptime ASK_FAILED = 3

comptime APPLE_PROVIDER = "apple"  # the provider's name in an app's AI settings
comptime APPLE_LABEL = "Apple on-device"  # its name in a settings row


def apple_llm_status() -> Int:
    """0 ready, 1 device not eligible, 2 Apple Intelligence off, 3 model not ready, 4 macOS older than 26, 5 unknown,
    -1 no bridge (Linux, or a build without the llm module)."""
    if not swift_has("omx_llm_status"):
        return -1
    return swift_call("omx_llm_status")


def apple_llm_why() -> String:
    """"" when Apple's on-device model can answer now; else why not, in words a settings row can show."""
    var bridge = swift_why()
    if bridge != "":
        return "Apple's on-device model: " + bridge
    var st = apple_llm_status()
    if st < 0:
        return "this build's Swift bridge has no on-device model module (add `llm` to examples/<app>/swift)"
    if st == 0:
        return ""
    return swift_text_n("omx_llm_why", st)


struct AppleLlmCall(Movable):
    var state: Int
    var answer: String
    var error: String
    var started_ns: Int
    var kind: String  # "apple" (as BrainCall's claude-code | http | replay)
    var partial: String  # the words so far while ASK_RUNNING (the JSON so far with a schema)
    var parts: Int  # stream events seen (a check: it streamed)
    var first_ns: Int  # when the first words arrived (0: not yet)
    var _stream: SwiftStream

    def __init__(out self):
        self.state = ASK_FAILED
        self.answer = ""
        self.error = ""
        self.started_ns = now_ns()
        self.kind = APPLE_PROVIDER
        self.partial = ""
        self.parts = 0
        self.first_ns = 0
        self._stream = SwiftStream(0)

    @staticmethod
    def start(system: String, user: String, schema: String = "", temperature: Float64 = -1.0, max_tokens: Int = 0) -> AppleLlmCall:
        """Asks the on-device model (returns at once). Can't start (no bridge, Apple Intelligence off, …): ASK_FAILED
        with the reason in `error`. temperature < 0 and max_tokens 0: the model's defaults."""
        var c = AppleLlmCall()
        var why = apple_llm_why()
        if why != "":
            c.error = why
            return c^
        var sys = system
        var usr = user
        var sch = schema
        var milli = Int(temperature * 1000) if temperature >= 0 else -1
        var h = swift_call("omx_llm_start", Int(sys.unsafe_ptr()), sys.byte_length(), Int(usr.unsafe_ptr()), usr.byte_length(),
                           Int(sch.unsafe_ptr()), sch.byte_length(), milli, max_tokens)
        _ = sys.byte_length()  # (alive across the call: Swift copies them before it returns)
        _ = usr.byte_length()
        _ = sch.byte_length()
        if h <= 0:
            c.error = "Apple's on-device model didn't start."
            return c^
        c._stream = SwiftStream(h)
        c.state = ASK_RUNNING
        return c^

    def seconds(self) -> Float64:
        return Float64(now_ns() - self.started_ns) / 1e9

    def poll(mut self) -> Int:
        if self.state != ASK_RUNNING:
            return self.state
        for e in self._stream.poll():
            if e.kind == EV_PART or e.kind == EV_SNAP:
                if self.first_ns == 0:
                    self.first_ns = now_ns()
                self.parts += 1
                if e.kind == EV_PART:
                    self.partial += e.text
                else:
                    self.partial = e.text
            elif e.kind == EV_FINAL:
                self.answer = e.text
                self.state = ASK_DONE
            elif e.kind == EV_ERROR:
                self.error = e.text
                self.state = ASK_FAILED
            elif e.kind == EV_END:
                if self.state == ASK_RUNNING:
                    self.state = ASK_FAILED
                    self.error = "Apple's on-device model ended without an answer."
        if self.state != ASK_RUNNING or self._stream.ended:
            self._stream.free()
            if self.state == ASK_RUNNING:
                self.state = ASK_FAILED
                self.error = "Apple's on-device model ended without an answer."
        return self.state

    def cancel(mut self):
        if self.state == ASK_RUNNING:
            self._stream.free()
        self.state = ASK_FAILED
        self.error = "stopped"
