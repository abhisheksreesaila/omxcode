# phonecheck: every phone foundation in one small app (goal 84 M3), the same file on Linux (GTK), the web, Mac, iPhone, the
# iOS Simulator and Android. Four tabs on a TabBar:
#   Hold     a sealed card revealed only while a finger holds it (mojoui.hold), sealed again on release
#   Confirm  hold 0.6 s to confirm: a quick tap is refused, a touch the system takes (CANCEL) does nothing
#   Net      a GET to PHONECHECK_URL (mojoui.http: NSURLSession on Apple, sockets elsewhere) and an App.every clock
#   Files    a PNG drawn here and written with mojoui.devicefile, then shared (SystemAsks.share) with a haptic
# Each tab's body is an unfilled VStack in a Scroll (no .fill()): the web once gave it 0 px (D-9006). What happens is
# printed as `PHONECHECK: …` lines, which docs/goals/84-check.py reads on every host.
# Env: PHONECHECK_URL (default https://example.com/), PHONECHECK_OUT (default $TMPDIR/phonecheck: the app's own container
# on iPhone).

from mojoui import App, Event, View, VStack, HStack, Text, Button, Canvas, Scroll, TITLE, HEADLINE, CAPTION, PROMINENT
from mojoui.view import NO_MSG, START
from mojoui.canvas import Surface, rgba
from mojoui.draw import rect
from mojoui.text import Font, MEDIUM, MONO_BOLD, CENTRE
from mojoui.http import Http, Request
from mojoui.effects import Every
from mojoui.systemask import SystemAsks, SystemAsk
from mojoui.clock import now_ns
from mojoui.shared import environment
from mojoui.devicefile import ensure_dir, write_file
from mojoui.png import encode_png
from mojoui.hold import Hold, HOLD_NONE, HOLD_BEGAN, HOLD_ENDED, HOLD_CANCELLED
from mojoui.tabbar import TabBar

comptime TAB_BASE = 100  # + 0…3
comptime G_REVEAL = 10
comptime G_CONFIRM = 11
comptime FRAME = 12
comptime TICK = 13
comptime GOT = 14
comptime FETCH = 15
comptime WRITE = 16
comptime SHARE = 17
comptime SHARED = 18
comptime BUZZ = 19
comptime C_REVEAL = 0
comptime C_CONFIRM = 1
comptime C_PICTURE = 2
comptime CONFIRM_MS = 600
comptime TAB_NAMES: List[String] = ["Hold", "Confirm", "Net", "Files"]


def say(text: String):
    print("PHONECHECK: " + text, flush=True)


def out_dir() -> String:
    var given = environment("PHONECHECK_OUT", "")
    if given != "":
        return given
    var tmp = environment("TMPDIR", "/tmp")
    return (String(tmp[byte=0:tmp.byte_length() - 1]) if tmp.endswith("/") else tmp) + "/phonecheck"


def picture(w: Int, h: Int) -> List[UInt32]:
    """The PNG this app writes: a blue-to-orange band with a white square (no font needed)."""
    var px = List[UInt32](length=w * h, fill=0)
    for y in range(h):
        for x in range(w):
            var t = x * 255 // max(w - 1, 1)
            var inside = abs(x - w // 2) < w // 6 and abs(y - h // 2) < h // 6
            px[y * w + x] = rgba(255, 255, 255) if inside else rgba(t, 120, 255 - t)
    return px^


struct Main(App):
    comptime HTTP = True
    var http: Http
    var sys: SystemAsks
    var tab: Int
    var holds: List[Hold]
    var vers: List[Int]
    var font: Font
    var ticks: Int
    var status: String
    var confirmed: Int
    var note: String
    var png: String
    var url: String

    def __init__(out self):
        self.http = Http()
        self.sys = SystemAsks()
        self.tab = 0
        self.holds = List[Hold](length=2, fill=Hold())
        self.vers = List[Int](length=3, fill=0)
        self.font = Font()
        self.ticks = 0
        self.status = "GET pending"
        self.confirmed = 0
        self.note = "Hold the card"
        self.png = ""
        self.url = environment("PHONECHECK_URL", "https://example.com/")
        self.fetch()

    def title(self) -> String:
        return "Phone check"

    def window_size(self) -> Tuple[Int, Int]:
        return (390, 844)

    def requests(mut self) -> List[Request]:
        return self.http.take()

    def asks(mut self) -> List[SystemAsk]:
        return self.sys.take()

    def every(self) -> List[Every]:
        var out = List[Every]()
        out.append(Every(1000, TICK))
        return out^

    def fetch(mut self):
        self.http.send(Request.get(GOT, self.url).timeout(15_000))
        say("GET " + self.url)

    def update(mut self, event: Event):
        var m = event.message
        if m >= TAB_BASE and m < TAB_BASE + 4:
            self.tab = m - TAB_BASE
            say("tab " + materialize[TAB_NAMES]()[self.tab])
        elif m == G_REVEAL or m == G_CONFIRM:
            self.gesture(m - G_REVEAL, event.number)
        elif m == FRAME:
            self.frame()
        elif m == TICK:
            self.ticks += 1
            say("tick " + String(self.ticks))
        elif m == GOT:
            if event.error != "":
                self.status = "GET failed: " + event.error
            else:
                self.status = "HTTP " + String(event.number) + " · " + String(event.text.byte_length()) + " bytes"
            say("http " + String(event.number) + " " + String(event.text.byte_length()) + " bytes" + (" error " + event.error if event.error != "" else ""))
        elif m == FETCH:
            self.status = "GET pending"
            self.fetch()
        elif m == WRITE:
            self.write_png()
        elif m == SHARE:
            if self.png != "":
                self.sys.share(SHARED, self.png, "Share the picture")
                self.note = "Sharing…"  # (the answer must land after this: the host applies the tap's change first)
                say("share " + self.png)
        elif m == SHARED:
            self.note = "Share: " + event.text
            say("shared " + event.text)
        elif m == BUZZ:
            self.sys.haptic("medium")
            say("haptic medium")

    def gesture(mut self, c: Int, kind: Int):
        var r = self.holds[c].gesture(kind, now_ns())
        if r == HOLD_NONE:
            return
        self.vers[c] += 1
        if r == HOLD_BEGAN:
            self.sys.haptic("light")
            say("revealed while held" if c == C_REVEAL else "confirm pressed")
            return
        if r == HOLD_CANCELLED:
            self.note = "Cancelled: nothing happened"
            say(("reveal" if c == C_REVEAL else "confirm") + " cancelled")
            return
        var ms = self.holds[c].held_ms
        if c == C_REVEAL:
            self.note = "Sealed again"
            say("sealed after " + String(ms) + " ms")
        elif not self.holds[c].fired:
            if ms >= CONFIRM_MS:
                self.confirm(ms)
            else:
                self.note = "Hold 0.6 s to confirm"
                say("refused a " + String(ms) + " ms tap")

    def frame(mut self):
        """A display frame while the confirm control is held: its ring fills, and at 0.6 s it confirms, finger still down."""
        var h = self.holds[C_CONFIRM].copy()
        self.vers[C_CONFIRM] += 1
        if h.down and not h.fired and h.ms(now_ns()) >= CONFIRM_MS:
            self.holds[C_CONFIRM].fired = True
            self.confirm(h.ms(now_ns()))

    def confirm(mut self, ms: Int):
        self.confirmed += 1
        self.note = "Confirmed (" + String(self.confirmed) + ")"
        self.sys.haptic("success")
        say("confirmed after " + String(ms) + " ms")

    def write_png(mut self):
        var w = 120
        var h = 80
        var bytes = encode_png(picture(w, h), w, h)
        var path = out_dir() + "/phonecheck.png"
        if ensure_dir(out_dir()) and write_file(path, Span(bytes)):
            self.png = path
            self.note = "Wrote " + String(len(bytes)) + " bytes"
            say("png " + path + " " + String(len(bytes)) + " bytes")
        else:
            self.note = "Couldn't write " + path
            say("png failed " + path)
        self.sys.haptic("light")

    def draw(mut self, canvas: Int, mut surface: Surface):
        var s = surface.scale
        var w = Float64(surface.width)
        var h = Float64(surface.height)
        surface.fill(rgba(24, 28, 40))
        if canvas == C_REVEAL:
            var held = self.holds[C_REVEAL].down
            rect(surface, 0, 0, w, h, rgba(20, 60, 140) if held else rgba(36, 40, 56), 16 * s)
            if held:
                self.font.draw(surface, "SECRET CODE 4217", w / 2, h / 2, 20 * s, rgba(255, 255, 255), MEDIUM, CENTRE)
            else:
                for k in range(3):
                    rect(surface, 24 * s, (40 + 30 * Float64(k)) * s, w - 48 * s, 16 * s, rgba(10, 10, 14), 4 * s)
                self.font.draw(surface, "HOLD TO REVEAL", w / 2, h - 18 * s, 12 * s, rgba(255, 160, 60), MONO_BOLD, CENTRE)
        elif canvas == C_CONFIRM:
            var p = self.holds[C_CONFIRM].progress(now_ns(), CONFIRM_MS)
            rect(surface, 0, 0, w, h, rgba(36, 40, 56), 16 * s)
            rect(surface, 0, 0, w * p, h, rgba(255, 140, 40), 16 * s)
            self.font.draw(surface, "HOLD 0.6 S TO CONFIRM", w / 2, h / 2 + 6 * s, 16 * s, rgba(255, 255, 255), MEDIUM, CENTRE)
        else:
            var px = picture(surface.width, surface.height)
            for y in range(surface.height):
                for x in range(surface.width):
                    surface.set(x, y, px[y * surface.width + x])

    def canvas(self, c: Int, msg: Int, height: Int, label: String, tag: String) -> View:
        var frames = FRAME if c == C_CONFIRM and self.holds[c].down else NO_MSG
        return Canvas(c, self.vers[c], on_gesture=msg, on_frame=frames).fill().height(height).label(label).tag(tag)

    def body(self) -> View:
        var items = List[View]()
        if self.tab == 0:
            items.append(Text("Hold to reveal", style=HEADLINE))
            items.append(self.canvas(C_REVEAL, G_REVEAL, 180, "Sealed card. Hold to reveal.", "reveal"))
        elif self.tab == 1:
            items.append(Text("Hold to confirm", style=HEADLINE))
            items.append(self.canvas(C_CONFIRM, G_CONFIRM, 120, "Hold 0.6 seconds to confirm.", "confirm"))
            items.append(Text("Confirmed " + String(self.confirmed) + " times").tag("confirmed"))
        elif self.tab == 2:
            items.append(Text("Network and timers", style=HEADLINE))
            items.append(Text(self.status).tag("http"))
            items.append(Text(self.url, style=CAPTION))
            items.append(Text("Tick " + String(self.ticks)).tag("clock"))
            items.append(Button("GET again", on_tap=FETCH))
        else:
            items.append(Text("Files, share, haptics", style=HEADLINE))
            items.append(Canvas(C_PICTURE, 0).fill().height(80).label("The picture it writes.").tag("picture"))
            items.append(HStack(Button("Write PNG", on_tap=WRITE, style=PROMINENT), Button("Share", on_tap=SHARE), Button("Buzz", on_tap=BUZZ), spacing=8))
            items.append(Text(self.png if self.png != "" else "Nothing written yet", style=CAPTION).tag("png"))
        items.append(Text(self.note, style=CAPTION).align(START).tag("note"))
        return VStack(items, spacing=14)  # (unfilled on purpose: D-9006)

    def view(self) -> View:
        var tabs = TabBar(materialize[TAB_NAMES](), ["lock", "check", "cloud", "image"], self.tab, TAB_BASE)
        return VStack(Text("Phone check", style=TITLE).padding(12, 16), Scroll(self.body().padding(12, 16), height=0).grow(),
                      tabs, spacing=0).fill().grow()

