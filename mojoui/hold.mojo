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
