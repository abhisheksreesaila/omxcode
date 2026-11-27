# Swift demo (goal 83): an omxcode app borrowing Apple's Swift-only frameworks through mojoui.swiftbridge. Each card is
# one bridge module; each says why when it can't run (Linux, an older Mac, Apple Intelligence off, a permission not given).
#   Bridge      a plain Swift call, and an async Swift job streamed back part by part. Every update after Stream comes
#               from Swift waking the host (App.jobs_message), counted in "wakes" (no timer runs for it).
#   On-device   Apple's language model (mojoui.applellm): Ask streams its answer into the card. No key, no network.
#   Listen      Apple's speech analyser (mojoui.applespeech2): the microphone captured in Swift, partial words as you
#               speak, the final text when you stop; Play clip feeds a recording ($SWIFTDEMO_CLIP) as a microphone would.
# Build: scripts/build.sh swiftdemo mac (on a Mac: examples/swiftdemo/swift lists the modules the library carries).

from std.os import getenv
from mojoui import App, Event, View, VStack, HStack, Text, Button, TextField, Card, TITLE, CAPTION, PROMINENT
from mojoui.effects import Every
from mojoui.swiftbridge import swift_why, swift_text1, swift_call, SwiftStream, EV_PART, EV_FINAL, EV_ERROR, EV_END
from mojoui.applellm import AppleLlmCall, apple_llm_why, ASK_RUNNING, ASK_DONE, ASK_FAILED
from mojoui.applespeech2 import analyzer_begin, analyzer_listen, analyzer_feed, analyzer_end, analyzer_poll, analyzer_free, analyzer_why
from mojoui.speech import PARTIAL, FINAL
from mojoui.audio import load_wav, RATE
from mojoui.clock import now_ns

comptime STREAM = 1
comptime ASK = 2
comptime PROMPT = 3
comptime STOP_ASK = 4
comptime LISTEN = 5
comptime STOP_LISTEN = 6
comptime PLAY_CLIP = 7
comptime CLIP_TICK = 8
comptime WOKE = 90  # App.jobs_message: Swift queued an event


struct Main(App):
    var hello: String
    var ticks: String
    var ticks_final: String
    var wakes: Int
    var stream: SwiftStream
    var prompt: String
    var llm: AppleLlmCall
    var llm_state: String
    var speech: Int  # the analyser session (0: none)
    var speech_state: String
    var speech_text: String
    var clip: List[Float32]
    var clip_t0: Int
    var clip_fed: Int
    var clip_on: Bool

    def __init__(out self):
        var why = swift_why()
        self.hello = swift_text1("omx_hello", "swiftdemo") if why == "" else "Swift: " + why
        self.ticks = ""
        self.ticks_final = ""
        self.wakes = 0
        self.stream = SwiftStream(0)
        self.prompt = "In one sentence: why is the sea blue?"
        self.llm = AppleLlmCall()
        var lw = apple_llm_why()
        self.llm_state = "idle" if lw == "" else "unavailable: " + lw
        self.speech = 0
        var sw = analyzer_why()
        self.speech_state = "idle" if sw == "" else "unavailable: " + sw
        self.speech_text = ""
        self.clip = List[Float32]()
        self.clip_t0 = 0
        self.clip_fed = 0
        self.clip_on = False

    def title(self) -> String:
        return "Swift demo"

    def jobs_message(self) -> Int:
        return WOKE

    def every(self) -> List[Every]:
        if self.clip_on:
            return [Every(30, CLIP_TICK)]  # (only while a recording plays: it stands in for a microphone's pace)
        return List[Every]()

    def _poll_all(mut self):
        for e in self.stream.poll():
            if e.kind == EV_PART:
                self.ticks += e.text
            elif e.kind == EV_FINAL or e.kind == EV_ERROR:
                self.ticks_final = e.text
            elif e.kind == EV_END:
                self.stream.free()
        if self.llm.state == ASK_RUNNING:
            var st = self.llm.poll()
            if st == ASK_DONE:
                self.llm_state = "done"
            elif st == ASK_FAILED:
                self.llm_state = "failed: " + self.llm.error
        if self.speech != 0:
            var got = analyzer_poll(self.speech)
            for e in got[0]:
                if e.kind == PARTIAL:
                    self.speech_text = e.text
                    self.speech_state = "hearing"
                elif e.kind == FINAL:
                    if e.text != "":
                        self.speech_text = e.text
                    analyzer_free(self.speech)
                    self.speech = 0
                    self.clip_on = False
                    self.speech_state = "done" if got[1] == "" else "failed: " + got[1]
            if got[1] != "" and self.speech != 0:
                self.speech_state = "failed: " + got[1]

    def update(mut self, event: Event):
        if event.message == STREAM:
            self.stream.free()
            self.ticks = ""
            self.ticks_final = ""
            self.stream = SwiftStream(swift_call("omx_demo_ticks", 5, 150))
            if self.stream.handle == 0:
                self.ticks_final = "no Swift here"
        elif event.message == PROMPT:
            self.prompt = event.text
        elif event.message == ASK:
            self.llm.cancel()
            self.llm = AppleLlmCall.start("You are a friendly guide. Answer briefly.", self.prompt)
            self.llm_state = "running" if self.llm.state == ASK_RUNNING else "unavailable: " + self.llm.error
        elif event.message == STOP_ASK:
            self.llm.cancel()
            self.llm_state = "stopped"
        elif event.message == LISTEN:
            self._stop_speech()
            var a = analyzer_listen("")
            self.speech = a[0]
            self.speech_text = ""
            self.speech_state = "listening" if a[0] != 0 else "unavailable: " + a[1]
        elif event.message == STOP_LISTEN:
            if self.speech != 0:
                analyzer_end(self.speech)
                self.speech_state = "finishing"
            self.clip_on = False
        elif event.message == PLAY_CLIP:
            self._stop_speech()
            var path = getenv("SWIFTDEMO_CLIP", "docs/goals/43/clips/1284-1180-0000.wav")
            try:
                self.clip = load_wav(path)
            except:
                self.speech_state = "no recording at " + path
                return
            var a = analyzer_begin("")
            self.speech = a[0]
            self.speech_text = ""
            if a[0] == 0:
                self.speech_state = "unavailable: " + a[1]
                return
            self.speech_state = "playing a recording"
            self.clip_t0 = now_ns()
            self.clip_fed = 0
            self.clip_on = True
        elif event.message == CLIP_TICK:
            if self.clip_on and self.speech != 0:
                var t = Float64(now_ns() - self.clip_t0) / 1e9
                var due = min(len(self.clip), Int(t * RATE))
                if due > self.clip_fed:
                    analyzer_feed(self.speech, List[Float32](self.clip[self.clip_fed:due]))
                    self.clip_fed = due
                if self.clip_fed >= len(self.clip) and t > Float64(len(self.clip)) / RATE + 0.4:
                    analyzer_end(self.speech)
                    self.clip_on = False
                    self.speech_state = "finishing"
            self._poll_all()
        elif event.message == WOKE:
            self.wakes += 1
            self._poll_all()

    def _stop_speech(mut self):
        if self.speech != 0:
            analyzer_free(self.speech)
            self.speech = 0
        self.clip_on = False

    def view(self) -> View:
        var answer = self.llm.answer if self.llm.state == ASK_DONE else self.llm.partial
        return VStack(
            Text("omxcode · Swift bridge", style=CAPTION),
            Text(self.hello, style=TITLE).tag("hello"),
            Card(
                Text("Bridge", style=CAPTION),
                HStack(Button("Stream", on_tap=STREAM, style=PROMINENT), Text("wakes " + String(self.wakes)).tag("wakes"), spacing=12),
                Text(self.ticks if self.ticks != "" else "–").tag("ticks"),
                Text(self.ticks_final if self.ticks_final != "" else "–").tag("ticks-final"),
            ),
            Card(
                Text("On-device model", style=CAPTION),
                TextField(self.prompt, "Ask Apple's on-device model", on_change=PROMPT, on_submit=ASK),
                HStack(Button("Ask", on_tap=ASK, style=PROMINENT), Button("Stop", on_tap=STOP_ASK), Text(self.llm_state).tag("llm-state"), spacing=12),
                Text(answer if answer != "" else "–").tag("llm-answer"),
            ),
            Card(
                Text("Speech", style=CAPTION),
                HStack(Button("Listen", on_tap=LISTEN, style=PROMINENT), Button("Stop", on_tap=STOP_LISTEN), Button("Play clip", on_tap=PLAY_CLIP),
                       Text(self.speech_state).tag("speech-state"), spacing=12),
                Text(self.speech_text if self.speech_text != "" else "–").tag("speech-text"),
            ),
            spacing=14,
        )
