# uirace: ui-toy-benchmark (github.com/webprofusion/ui-toy-benchmark) as an omxcode app: the same 1000×700 window, the
# same four modes and the same sums as its Rust (Rune, GPUI Kit) and C# apps, printing the same BENCH_RESULT line.
#
#   uirace --mode=idle|grid|meters|stress [--warmup=S] [--duration=S]
#
# The window is one GPU canvas (Canvas(…).gpu()), as Personal Note's page is, and the app places its boxes itself: omxcode
# has no layout engine for a canvas, where the others run flexbox. Every one of the 200 cards is issued every frame, as
# theirs are; the renderer drops what the clip hides. "build" is draw_scene: placing and issuing the whole window.
from std.ffi import external_call, c_int
from std.sys import CompilationTarget

from mojoui import App, Event, View, Canvas, VStack, NO_MSG, TAP, WHEEL
from mojoui.canvas import rgba, Surface
from mojoui.clock import now_ns
from mojoui.effects import Wake
from mojoui.fonttext import TextStyle, measure, ALIGN_LEFT, ALIGN_RIGHT, ALIGN_CENTER
from mojoui.maths import sin, cos, log
from mojoui.scene import Scene, Painter, SurfacePainter
from mojoui.shared import arguments, exit_with

comptime FRAME = 1
comptime GESTURE = 2
comptime BEGIN = 3
comptime END = 4
comptime IDLE = 0
comptime METERS = 1
comptime GRID = 2
comptime STRESS = 3
comptime W = 1000.0
comptime H = 700.0
comptime FACE = "system-ui"


def fixed(x: Float64, places: Int) -> String:
    var scale = 10 ** places
    var v = Int(abs(x) * Float64(scale) + 0.5)
    var s = String(v // scale)
    if places > 0:
        var frac = String(v % scale)
        while frac.byte_length() < places:
            var frac_new = "0" + frac
            frac = frac_new^
        s += "." + frac
    return "-" + s if x < 0 and v != 0 else s


def padded(n: Int, width: Int) -> String:
    var s = String(n)
    while s.byte_length() < width:
        var s_new = "0" + s
        s = s_new^
    return s


def hexed(c: Int) -> UInt32:
    return rgba((c >> 16) & 255, (c >> 8) & 255, c & 255)


def level(v: Float64) -> UInt32:
    return hexed(0xEF4444 if v >= 0.90 else (0xF59E0B if v >= 0.70 else 0x22C55E))


def decibels(v: Float64) -> Float64:
    return 20.0 * log(max(v, 0.001)) / 2.302585092994046


def clamp(v: Float64, lo: Float64, hi: Float64) -> Float64:
    return min(max(v, lo), hi)


def usage() -> Tuple[Float64, Float64, Float64]:
    """(user s, system s, peak MB) of this process: getrusage(RUSAGE_SELF)."""
    var ru = List[Int](length=24, fill=0)
    _ = external_call["getrusage", c_int](c_int(0), Int(ru.unsafe_ptr()))
    var us = Float64(ru[0]) + Float64(ru[1] & 0xFFFFFFFF) * 1e-6
    var sy = Float64(ru[2]) + Float64(ru[3] & 0xFFFFFFFF) * 1e-6
    return (us, sy, Float64(ru[4]) / (1048576.0 if CompilationTarget.is_macos() else 1024.0))  # (bytes on a Mac, KB on Linux)


def at(sorted_vals: List[Float64], p: Float64) -> Float64:
    return sorted_vals[Int(Float64(len(sorted_vals) - 1) * p + 0.5)] if len(sorted_vals) > 0 else 0.0


def card_level(i: Int) -> Float64:
    return clamp(sin(Float64(i) * 0.37) * 0.5 + 0.5, 0.05, 0.98)


struct Main(App):
    comptime GPU_2D = True
    var mode: Int
    var warmup: Float64
    var duration: Float64
    var counter: Int
    var selected: Int
    var scroll: Float64
    var frame: Int
    var version: Int
    var meters: List[Float64]
    var peaks: List[Float64]
    var cards: List[Float64]
    var names: List[String]
    var hits: List[SIMD[DType.float64, 4]]  # the header's buttons as drawn: x, width, and what they do
    # measuring
    var t0: Int
    var first_build: Float64
    var first_frame: Float64
    var began: Int
    var last: Int
    var start: Tuple[Float64, Float64, Float64]
    var gaps: List[Float64]
    var builds: List[Float64]
    var draws: Int
    var seen: Int

    def __init__(out self):
        self.t0 = now_ns()
        self.mode = METERS
        self.warmup = 1.0
        self.duration = 0
        for a in arguments():
            try:
                if a.startswith("--mode="):
                    var m = String(a.replace("--mode=", ""))
                    self.mode = IDLE if m == "idle" else (GRID if m == "grid" else (STRESS if m == "stress" else METERS))
                elif a.startswith("--warmup="):
                    self.warmup = atof(a.replace("--warmup=", ""))
                elif a.startswith("--duration="):
                    self.duration = atof(a.replace("--duration=", ""))
            except:
                pass
        self.counter = 0
        self.selected = 0
        self.scroll = 0
        self.frame = 0
        self.version = 0
        self.meters = List[Float64](length=32, fill=0.35)
        self.peaks = List[Float64](length=32, fill=0.35)
        self.cards = List[Float64]()
        self.names = List[String]()
        for i in range(200):
            self.cards.append(card_level(i))
            self.names.append("Strip #" + padded(i + 1, 3))
        self.hits = List[SIMD[DType.float64, 4]]()
        self.first_build = 0
        self.first_frame = 0
        self.began = 0
        self.last = 0
        self.start = (0.0, 0.0, 0.0)
        self.gaps = List[Float64](capacity=4096)
        self.builds = List[Float64](capacity=4096)
        self.draws = 0
        self.seen = 0

    def title(self) -> String:
        return "BenchApp — omxcode"

    def window_size(self) -> Tuple[Int, Int]:
        return (1000, 700)

    def animated(self) -> Bool:
        return self.mode == METERS or self.mode == STRESS

    def wakes(self) -> List[Wake]:
        """The still modes wake twice, at the start and the end of what is measured, as the others do."""
        var out = List[Wake]()
        if self.duration > 0 and not self.animated():
            var begin = self.t0 + Int(self.warmup * 1e9)
            out.append(Wake(begin, BEGIN))
            out.append(Wake(begin + Int(self.duration * 1e9), END))
        return out^

    def view(self) -> View:
        var ticking = self.animated() or self.first_frame == 0
        return VStack(
            Canvas(0, self.version, on_gesture=GESTURE, on_frame=FRAME if ticking else NO_MSG, scroll_pans=True).gpu().grow().fill(),
            spacing=0,
        ).grow().fill()

    # ---------- measuring ----------

    def begin(mut self, now: Int):
        self.began = now
        self.last = now
        self.start = usage()

    def record(mut self, now: Int):
        """One drawn frame has been handed over and the next display frame is here."""
        if self.first_frame == 0:
            self.first_frame = Float64(now - self.t0) / 1e6
            print("READY first_build_ms=" + fixed(self.first_build, 3) + " first_frame_ms=" + fixed(self.first_frame, 3), flush=True)
        if not self.animated() or Float64(now - self.t0) / 1e9 < self.warmup:
            return
        if self.began == 0:
            self.begin(now)
            return
        self.gaps.append(Float64(now - self.last) / 1e6)
        self.last = now
        if self.duration > 0 and Float64(now - self.began) / 1e9 >= self.duration:
            self.report(now)

    def report(mut self, now: Int):
        var secs = Float64(now - self.began) / 1e9
        var e = usage()
        var us = e[0] - self.start[0]
        var sy = e[1] - self.start[1]
        var frames = len(self.gaps)
        var total = 0.0
        for g in self.gaps:
            total += g
        var spent = 0.0
        for b in self.builds:
            spent += b
        sort(self.gaps)
        sort(self.builds)
        var names: List[String] = ["idle", "meters", "grid", "stress"]
        print(
            'BENCH_RESULT={"framework":"omxcode","mode":"' + names[self.mode] + '","first_build_ms":' + fixed(self.first_build, 3)
            + ',"first_frame_ms":' + fixed(self.first_frame, 3) + ',"frames":' + String(frames) + ',"elapsed_s":' + fixed(secs, 3)
            + ',"fps":' + fixed(Float64(frames) / secs, 2) + ',"frame_ms_avg":' + fixed(total / Float64(max(frames, 1)), 3)
            + ',"frame_ms_p50":' + fixed(at(self.gaps, 0.5), 3) + ',"frame_ms_p95":' + fixed(at(self.gaps, 0.95), 3)
            + ',"frame_ms_p99":' + fixed(at(self.gaps, 0.99), 3) + ',"build_us_avg":' + fixed(spent / Float64(max(len(self.builds), 1)), 2)
            + ',"build_us_p50":' + fixed(at(self.builds, 0.5), 2) + ',"build_us_p95":' + fixed(at(self.builds, 0.95), 2)
            + ',"cpu_user_s":' + fixed(us, 4) + ',"cpu_sys_s":' + fixed(sy, 4) + ',"cpu_pct":' + fixed(100.0 * (us + sy) / secs, 2)
            + ',"max_rss_mb":' + fixed(e[2], 2) + "}", flush=True)
        exit_with(0)

    # ---------- the app ----------

    def step(mut self, now: Int):
        var t = Float64(now - self.t0) / 1e9
        if self.mode == METERS:
            for i in range(32):
                var k = Float64(i)
                var v = clamp(0.5 + 0.45 * sin(t * 2.3 + k * 0.41) * abs(cos(t * 0.7 + k * 0.19)), 0.02, 0.99)
                self.meters[i] = v
                self.peaks[i] = max(self.peaks[i] - 0.004, v)
        else:
            for i in range(200):
                self.cards[i] = clamp(0.5 + 0.48 * sin(t * 2.1 + Float64(i) * 0.23), 0.02, 0.99)
        self.frame += 1

    def update(mut self, event: Event):
        if event.message == FRAME:
            if self.draws == self.seen:
                return  # (nothing drawn since the last display frame: no frame to count)
            self.seen = self.draws
            var now = now_ns()
            self.record(now)
            if self.animated():
                self.step(now)
                self.version += 1
        elif event.message == BEGIN:
            self.begin(now_ns())
        elif event.message == END:
            self.report(now_ns())
        elif event.message == GESTURE and event.number == WHEEL:
            self.scroll = clamp(self.scroll + event.dy, 0, 50.0 * 84 - 8 - (H - 92))
            self.version += 1
        elif event.message == GESTURE and event.number == TAP:
            self.tap(event.x, event.y)
            self.version += 1

    def tap(mut self, x: Float64, y: Float64):
        if y < 76:
            for b in self.hits:
                if x >= b[0] and x < b[0] + b[1]:
                    var what = Int(b[2])
                    if what < 4:
                        self.mode = what
                    else:
                        self.counter = 0 if what == 6 else self.counter + (1 if what == 5 else -1)
        elif self.mode == GRID or self.mode == STRESS:
            var row = Int((y - 76 + self.scroll) / 84)
            var column = Int((x - 16) / 244)
            if row >= 0 and row < 50 and column >= 0 and column < 4:
                self.selected = row * 4 + column

    # ---------- drawing ----------

    def framed[P: Painter](self, mut p: P, x: Float64, y: Float64, w: Float64, h: Float64, fill: Int, edge: Int, radius: Float64):
        p.rect(x, y, w, h, hexed(edge), radius)
        p.rect(x + 1, y + 1, w - 2, h - 2, hexed(fill), radius - 1)

    def words[P: Painter](self, mut p: P, s: String, x: Float64, base: Float64, size: Float64, weight: Int, color: Int, align: Int = ALIGN_LEFT):
        p.run(TextStyle(FACE, weight, False, size), s, x, base, hexed(color), align)

    def pill[P: Painter](mut self, mut p: P, label: String, x: Float64, what: Int, on: Bool) -> Float64:
        var w = measure(TextStyle(FACE, 600, False, 12), label) + 20
        self.framed(p, x, 26, w, 28, 0x3B82F6 if on else 0x242A36, 0x60A5FA if on else 0x333C4D, 6)
        self.words(p, label, x + 10, 44.3, 12, 600, 0xF1F5F9)
        self.hits.append(SIMD[DType.float64, 4](x, w, Float64(what), 0))
        return w

    def header[P: Painter](mut self, mut p: P, w: Float64):
        self.hits.clear()
        self.framed(p, 16, 16, w - 32, 48, 0x1A1E26, 0x2A3140, 8)
        self.words(p, "BenchApp — omxcode", 30, 45, 14, 700, 0xF8FAFC)
        var x = 30 + measure(TextStyle(FACE, 700, False, 14), "BenchApp — omxcode") + 32
        x += self.pill(p, "-", x, 4, False) + 10
        var count = "Count: " + String(self.counter)
        self.words(p, count, x, 44.3, 12, 600, 0xE2E8F0)
        x += measure(TextStyle(FACE, 600, False, 12), count) + 10
        x += self.pill(p, "+", x, 5, False) + 10
        _ = self.pill(p, "Reset", x, 6, False)
        self.words(p, "Frame #" + String(self.frame), w - 30, 44.3, 12, 500, 0x94A3B8, ALIGN_RIGHT)
        var labels: List[String] = ["Stress (200)", "Grid (200)", "Meters (32)", "Idle"]
        var modes: List[Int] = [STRESS, GRID, METERS, IDLE]
        var right = w - 30 - 82 - 28
        for i in range(4):
            right -= measure(TextStyle(FACE, 600, False, 12), labels[i]) + 20
            _ = self.pill(p, labels[i], right, modes[i], self.mode == modes[i])
            right -= 10

    def card[P: Painter](self, mut p: P, i: Int, x: Float64, y: Float64, w: Float64):
        var v = self.cards[i]
        var on = self.selected == i
        var active = v > 0.35 if self.mode == STRESS else i % 3 != 0
        var tag = String("DSP" if i % 4 == 0 else ("EQ" if i % 4 == 1 else ("DYN" if i % 4 == 2 else "MOD")))
        self.framed(p, x, y, w, 76, 0x1E293B if on else 0x1A1E26, 0x3B82F6 if on else 0x2A3140, 6)
        p.circle(x + 14, y + 18, 4, hexed(0x22C55E if active else 0x475569))
        self.words(p, self.names[i], x + 24, y + 22.3, 12, 600, 0xF1F5F9)
        var tw = measure(TextStyle(FACE, 700, False, 9), tag) + 10
        p.rect(x + w - 10 - tw, y + 11, tw, 14, hexed(0x242A36), 3)
        self.words(p, tag, x + w - 5 - tw, y + 21.2, 9, 700, 0x93C5FD)
        p.rect(x + 10, y + 34, w - 20, 6, hexed(0x0D1015), 3)
        p.rect(x + 10, y + 34, max(4.0, v * 195), 6, level(v), 3)
        var db = decibels(v)
        self.words(p, ("  " if v < 0.0995 else " ") + fixed(v * 100, 1) + "%   " + (" " if db > -9.95 else "") + fixed(db, 1) + " dB",
                   x + 10, y + 57, 10, 500, 0x94A3B8)

    def body_cards[P: Painter](self, mut p: P, w: Float64, h: Float64):
        var cw = (w - 32 - 24) / 4
        p.push_clip(16, 76, w - 32, h - 92)
        for i in range(200):
            self.card(p, i, 16 + Float64(i % 4) * (cw + 8), 76 + Float64(i // 4) * 84 - self.scroll, cw)
        p.pop_clip()

    def body_meters[P: Painter](self, mut p: P, w: Float64, h: Float64):
        var total = 0.0
        var peak = 0.0
        for v in self.meters:
            total += v
            peak = max(peak, v)
        var titles: List[String] = ["Average Level", "Peak Level", "Channels", "Counter"]
        var vals: List[String] = [fixed(total / 32 * 100, 1) + "%", fixed(peak * 100, 1) + "%", "32 Active", String(self.counter)]
        var tw = (w - 32 - 36) / 4
        for i in range(4):
            var x = 16 + Float64(i) * (tw + 12)
            self.framed(p, x, 76, tw, 74, 0x1A1E26, 0x2A3140, 8)
            self.words(p, titles[i], x + 12, 100, 11, 500, 0x94A3B8)
            self.words(p, vals[i], x + 12, 127, 18, 700, 0xF8FAFC)
        self.framed(p, 16, 162, w - 32, h - 178, 0x1A1E26, 0x2A3140, 8)
        var gap = (w - 64 - 24) / 31
        var top = 162 + (h - 178 - 380) / 2
        for i in range(32):
            var x = 32 + Float64(i) * gap
            var v = self.meters[i]
            var bar = max(2.0, v * 338)
            var db = decibels(v)
            self.words(p, ("+" if db >= 0.5 else "") + fixed(db, 0), x + 12, top + 10, 9, 500, 0x94A3B8, ALIGN_CENTER)
            self.framed(p, x + 2, top + 18, 20, 340, 0x0D1015, 0x1F2633, 4)
            p.rect(x + 3, top + 19 + 338 - bar, 18, bar, level(v), 3)
            p.rect(x + 3, top + 19 + clamp((1 - self.peaks[i]) * 334, 0, 334), 18, 3, hexed(0xF8FAFC), 0)
            self.words(p, padded(i + 1, 2), x + 12, top + 374, 10, 600, 0x64748B, ALIGN_CENTER)

    def body_idle[P: Painter](self, mut p: P, w: Float64, h: Float64):
        var titles: List[String] = ["Sample Rate", "Buffer Size", "DSP Load", "Active Preset", "Input Gain", "Noise Gate", "Cab IR A", "Cab IR B", "Output Peak", "MIDI Clock", "Counter Val", "Selected Card"]
        var vals: List[String] = ["48.0 kHz", "128 smp", "14.2%", "Studio Clean", "-0.5 dB", "-58.0 dB", "4x12 V30", "2x12 Green", "-4.2 dBFS", "120.0 BPM", String(self.counter), "#" + padded(self.selected + 1, 3)]
        var subs: List[String] = ["CoreAudio / Metal", "2.67 ms roundtrip", "6 active nodes", "Bank A • Slot 04", "Auto-level armed", "Threshold locked", "48kHz 24-bit WAV", "Phase aligned", "Limiter idle", "Internal sync", "Use +/- in header", "Click any card"]
        var badges: List[String] = ["OK", "LOW", "OK", "SAVED", "IN", "OPEN", "IR", "IR", "SAFE", "SYNC", "UI", "SEL"]
        var cw = (w - 32 - 36) / 4
        var ch = (h - 92 - 24) / 3
        for i in range(12):
            var x = 16 + Float64(i % 4) * (cw + 12)
            var y = 76 + Float64(i // 4) * (ch + 12)
            self.framed(p, x, y, cw, ch, 0x1A1E26, 0x2A3140, 8)
            self.words(p, titles[i], x + 14, y + 27, 12, 500, 0x94A3B8)
            var bw = measure(TextStyle(FACE, 700, False, 10), badges[i]) + 12
            p.rect(x + cw - 14 - bw, y + 14, bw, 16, hexed(0x1E293B), 4)
            self.words(p, badges[i], x + cw - 8 - bw, y + 25.6, 10, 700, 0x60A5FA)
            self.words(p, vals[i], x + 14, y + 60, 22, 700, 0xF8FAFC)
            self.words(p, subs[i], x + 14, y + 83, 11, 400, 0x64748B)

    def paint[P: Painter](mut self, mut p: P, w: Float64, h: Float64):
        var t = now_ns()
        p.fill(hexed(0x111318))
        self.header(p, w)
        if self.mode == METERS:
            self.body_meters(p, w, h)
        elif self.mode == IDLE:
            self.body_idle(p, w, h)
        else:
            self.body_cards(p, w, h)
        var end = now_ns()
        if self.first_build == 0:
            self.first_build = Float64(end - self.t0) / 1e6
        if self.began != 0:
            self.builds.append(Float64(end - t) / 1e3)
        self.draws += 1

    def draw_scene(mut self, canvas: Int, mut scene: Scene) -> Bool:
        var k = scene.scale()
        self.paint(scene, Float64(scene.width()) / k, Float64(scene.height()) / k)
        return True

    def draw(mut self, canvas: Int, mut surface: Surface):
        var sp = SurfacePainter(Surface(surface.address, surface.width, surface.height, surface.scale))
        self.paint(sp, Float64(surface.width) / surface.scale, Float64(surface.height) / surface.scale)
