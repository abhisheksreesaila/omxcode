# Swift demo (goal 83): an omxcode app borrowing Apple's Swift-only frameworks through mojoui.swiftbridge. Each card is
# one bridge module; each says why when it can't run (Linux, an older Mac, Apple Intelligence off, a permission not given).
#   Bridge      a plain Swift call, and an async Swift job streamed back part by part. The app has NO timer: every
#               update after Stream comes from Swift waking the host (App.jobs_message), counted in "wakes".
# Build: scripts/build.sh swiftdemo mac (on a Mac: examples/swiftdemo/swift lists the modules the library carries).

from mojoui import App, Event, View, VStack, HStack, Text, Button, TITLE, CAPTION, PROMINENT
from mojoui.swiftbridge import swift_why, swift_text1, swift_call, swift_live, SwiftStream, EV_PART, EV_FINAL, EV_ERROR, EV_END

comptime STREAM = 1
comptime WOKE = 90  # App.jobs_message: Swift queued an event


struct Main(App):
    var hello: String
    var ticks: String
    var ticks_final: String
    var wakes: Int
    var stream: SwiftStream

    def __init__(out self):
        var why = swift_why()
        self.hello = swift_text1("omx_hello", "swiftdemo") if why == "" else "Swift: " + why
        self.ticks = ""
        self.ticks_final = ""
        self.wakes = 0
        self.stream = SwiftStream(0)

    def title(self) -> String:
        return "Swift demo"

    def jobs_message(self) -> Int:
        return WOKE

    def update(mut self, event: Event):
        if event.message == STREAM:
            self.stream.free()
            self.ticks = ""
            self.ticks_final = ""
            self.stream = SwiftStream(swift_call("omx_demo_ticks", 5, 150))
            if self.stream.handle == 0:
                self.ticks_final = "no Swift here"
        elif event.message == WOKE:
            self.wakes += 1
            for e in self.stream.poll():
                if e.kind == EV_PART:
                    self.ticks += e.text
                elif e.kind == EV_FINAL or e.kind == EV_ERROR:
                    self.ticks_final = e.text
                elif e.kind == EV_END:
                    self.stream.free()

    def view(self) -> View:
        return VStack(
            Text("omxcode · Swift bridge", style=CAPTION),
            Text(self.hello, style=TITLE).tag("hello"),
            HStack(Button("Stream", on_tap=STREAM, style=PROMINENT), Text("wakes " + String(self.wakes)).tag("wakes"), spacing=12),
            Text(self.ticks if self.ticks != "" else "–").tag("ticks"),
            Text(self.ticks_final if self.ticks_final != "" else "–").tag("ticks-final"),
            spacing=14,
        )
