# mojoui.hold: press-and-hold on any host, from a Canvas's gestures. The hosts don't agree on what a finger sends:
#   GTK:   PRESS on contact; a lift without moving sends TAP (no RELEASE); a lift after moving sends RELEASE.
#   Web:   PRESS on pointerdown; TAP or RELEASE on pointerup (as GTK).
#   UIKit: upstream sent TAP only (no PRESS until a pan began); the Soak Mission overlay adds PRESS on touchesBegan and
#          RELEASE on touchesEnded, so a tap there is PRESS, TAP, RELEASE (in either order).
#   Android: the same overlay adds PRESS on ACTION_DOWN (upstream: TAP only).
# A touch the system takes away (a scroll view starting to scroll, a phone call; UIKit's touchesCancelled, Android's
# ACTION_CANCEL) comes as CANCEL, then RELEASE (for apps that only know RELEASE).
# Hold reads all of them the same way: PRESS starts the hold, the first RELEASE or TAP ends it, CANCEL drops it (nothing
# should act on it), an end that comes after the hold already ended (UIKit's other half, within 250 ms) is ignored, and a
# TAP with no PRESS before it is a hold of 0 ms. The app keeps one Hold per control and asks it on every gesture:
#
#   var h = Hold()
#   if e.message == GESTURE:
#       var r = h.gesture(e.number, now_ns())
#       if r == HOLD_BEGAN: ...                  (show the pressed state)
#       elif r == HOLD_ENDED: act(h.held_ms)     (decide by how long it was held)
#       elif r == HOLD_CANCELLED: ...             (the system took the touch: act on nothing)
#
# A canvas that draws progress while held asks for frames (Canvas(on_frame=…) while h.down) and reads h.ms(now_ns()).

from mojoui.view import PRESS, RELEASE, TAP
from mojoui.canvas import Surface
from mojoui.draw import rect, line, with_alpha
from mojoui.text import Font, MEDIUM, CENTRE
from mojoui.theme import Palette, mix

comptime HOLD_NONE = 0  # nothing changed (a stray end, a pan)
comptime HOLD_BEGAN = 1
comptime HOLD_ENDED = 2  # held_ms says how long
comptime HOLD_CANCELLED = 3  # the system took the touch: don't act on it
comptime CANCEL = 20  # a gesture kind (beside mojoui.view's PAN … PASTE_FILE): the system took the touch away
comptime LATE_END_NS = 250_000_000  # an end this soon after the last one is the same touch's other half


struct Hold(Copyable, Movable):
    var down: Bool
    var since_ns: Int
    var held_ms: Int  # the last hold's length
    var fired: Bool  # the app acted while it was still held (a hold that completes on its own at a threshold)
    var ended_ns: Int  # when the last hold ended (or was cancelled)

    def __init__(out self):
        self.down = False
        self.since_ns = 0
        self.held_ms = 0
        self.fired = False
        self.ended_ns = -LATE_END_NS

    def gesture(mut self, kind: Int, now_ns: Int) -> Int:
        if kind == PRESS:
            if self.down:  # (a second PRESS for the same contact: UIKit's pan beginning after touchesBegan)
                return HOLD_NONE
            self.down = True
            self.since_ns = now_ns
            self.fired = False
            return HOLD_BEGAN
        if kind == CANCEL:
            if self.down:
                self.down = False
                self.ended_ns = now_ns
                return HOLD_CANCELLED
            return HOLD_NONE
        if kind == RELEASE or kind == TAP:
            if self.down:
                self.down = False
                self.ended_ns = now_ns
                self.held_ms = (now_ns - self.since_ns) // 1_000_000
                return HOLD_ENDED
            if now_ns - self.ended_ns < LATE_END_NS:  # (the same touch's other end: UIKit's TAP after its RELEASE)
                return HOLD_NONE
            if kind == TAP:  # a tap whose PRESS never came (an older host): a hold of 0 ms
                self.held_ms = 0
                self.fired = False
                self.ended_ns = now_ns
                return HOLD_ENDED
        return HOLD_NONE

    def ms(self, now_ns: Int) -> Int:
        """How long the current hold has lasted (0 when not held)."""
        return (now_ns - self.since_ns) // 1_000_000 if self.down else 0

    def progress(self, now_ns: Int, full_ms: Int) -> Float64:
        """0…1 of `full_ms` held so far."""
        if not self.down or full_ms <= 0:
            return 0.0
        return min(Float64(self.ms(now_ns)) / Float64(full_ms), 1.0)

    def cancel(mut self):
        self.down = False
        self.fired = False


# ---- HoldStamp: press and hold to stamp something done (goal 90 M1H) ----
# A pill that fills under the thumb: a press starts it (the app buzzes light), at `full_ms` with the finger still down it
# stamps once (the app buzzes success), a shorter tap is refused (nothing done: no stamp from a pocket's brush), and a
# touch the system takes does nothing. The app keeps one per control, asks for display frames while it's held, and draws
# it with draw():
#
#   var stamp = HoldStamp(500)
#   on_gesture:  var r = self.stamp.gesture(e.number, now_ns())   STAMP_BEGAN → haptic light · STAMP_DONE → stamp it,
#                haptic success · STAMP_REFUSED → "hold a little longer"
#   on_frame:    if self.stamp.frame(now_ns()) == STAMP_DONE: …   (the threshold crossed while held)
#   view:        Canvas(C, v, on_gesture=G, on_frame=F if self.stamp.holding() else NO_MSG)
#   draw():      self.stamp.draw(surface, font, palette, "Hold to stamp visited", "Visited", done, now_ns())


comptime STAMP_NONE = 0
comptime STAMP_BEGAN = 1  # a press started it
comptime STAMP_DONE = 2  # held long enough: stamped (once per hold)
comptime STAMP_REFUSED = 3  # let go too soon
comptime STAMP_CANCELLED = 4  # the system took the touch


struct HoldStamp(Copyable, Movable):
    var hold: Hold
    var full_ms: Int
    var orphan: Bool  # a stamp just finished its hold early: the finger's own lift may still come, without its press

    def __init__(out self, full_ms: Int = 500):
        self.hold = Hold()
        self.full_ms = full_ms
        self.orphan = False

    def gesture(mut self, kind: Int, now_ns: Int) -> Int:
        if kind == PRESS:
            self.orphan = False
        var r = self.hold.gesture(kind, now_ns)
        if r == HOLD_BEGAN:
            return STAMP_BEGAN
        if r == HOLD_CANCELLED:
            return STAMP_CANCELLED
        if r == HOLD_ENDED:
            if self.orphan and self.hold.held_ms == 0:  # (the stamped hold's lift, arriving after it ended: GTK's TAP)
                self.orphan = False
                return STAMP_NONE
            if self.hold.fired:  # (stamped while held: the lift only ends it)
                return STAMP_NONE
            if self.hold.held_ms >= self.full_ms:  # (a host whose frames didn't come in time: the lift decides)
                self.hold.fired = True
                return STAMP_DONE
            return STAMP_REFUSED
        return STAMP_NONE

    def frame(mut self, now_ns: Int) -> Int:
        """A display frame while held: STAMP_DONE the first time the hold reaches full_ms (the finger still down). The hold
        ends there (goal 90): a stamp usually changes the screen under the finger, so its lift may never reach this control
        (a rebuilt view, a stale node); the next press always starts a new hold, and the old lift, if it comes, does nothing."""
        if self.hold.down and not self.hold.fired and self.hold.ms(now_ns) >= self.full_ms:
            self.hold.fired = True
            self.hold.down = False
            self.hold.ended_ns = now_ns
            self.hold.held_ms = self.hold_ms_at(now_ns)
            self.orphan = True
            return STAMP_DONE
        return STAMP_NONE

    def hold_ms_at(self, now_ns: Int) -> Int:
        return (now_ns - self.hold.since_ns) // 1_000_000

    def holding(self) -> Bool:
        """Held and not yet stamped: the control wants display frames."""
        return self.hold.down and not self.hold.fired

    def progress(self, now_ns: Int) -> Float64:
        if self.hold.down and self.hold.fired:
            return 1.0
        return self.hold.progress(now_ns, self.full_ms)

    def cancel(mut self):
        self.hold.cancel()

    def draw(self, mut s: Surface, font: Font, pal: Palette, label: String, done_label: String, done: Bool, now_ns: Int,
             fill: UInt32 = 0, done_fill: UInt32 = 0):
        """The control: a pill track (the card's quiet step), filled left to right in `fill` (the accent: the action ink)
        as it's held, its words over it (the fill's own ink where it's filled); stamped (`done`), the whole pill in
        `done_fill` (the palette's good) with a tick and `done_label`."""
        var k = s.scale
        var w = Float64(s.width)
        var h = Float64(s.height)
        var r = h / 2
        var ink_fill = fill if fill != 0 else pal.accent
        var on_fill = pal.accent_ink if fill == 0 else UInt32(0xFFFFFFFF)
        s.fill(pal.card)
        if done:
            var g = done_fill if done_fill != 0 else pal.good
            rect(s, 0, 0, w, h, g, r)
            var tw = font.measure(done_label, 16 * k, MEDIUM)
            var cx = w / 2 - tw / 2 - 10 * k
            var cy = h / 2
            line(s, cx - 6 * k, cy, cx - 2 * k, cy + 4 * k, 2.4 * k, UInt32(0xFFFFFFFF))
            line(s, cx - 2 * k, cy + 4 * k, cx + 5 * k, cy - 4.5 * k, 2.4 * k, UInt32(0xFFFFFFFF))
            font.draw(s, done_label, w / 2 + 8 * k, h / 2 + 5.8 * k, 16 * k, UInt32(0xFFFFFFFF), MEDIUM, CENTRE)
            return
        var track = mix(pal.card, pal.ink, 0.07)
        rect(s, 0, 0, w, h, track, r)
        var p = self.progress(now_ns)
        var fw = max(w * p, h if p > 0 else 0.0)
        if fw > 0:
            rect(s, 0, 0, fw, h, ink_fill, r)
        font.draw(s, label, w / 2, h / 2 + 5.8 * k, 16 * k, pal.ink, MEDIUM, CENTRE)
        if fw > 0:  # (the words over the filled part in the fill's own ink: drawn again, held to the filled width)
            var keep = s.clip_x1
            s.clip_x1 = min(Int(fw), s.width)
            rect(s, 0, 0, fw, h, ink_fill, r)
            font.draw(s, label, w / 2, h / 2 + 5.8 * k, 16 * k, on_fill, MEDIUM, CENTRE)
            s.clip_x1 = keep
