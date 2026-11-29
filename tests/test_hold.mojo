# mojoui.hold over the gesture orders the hosts really send (goal 84; run by check.py: mojo run -I build/_src tests/test_hold.mojo),
# and HoldStamp, press and hold to stamp something done (goal 90 M1H; docs/goals/90-check.py). Each Hold case feeds (kind, ms)
# pairs to a fresh Hold and compares what it answers; the HoldStamp cases use made-up times, the same on every machine.

from mojoui.view import PRESS, RELEASE, TAP, PAN
from mojoui.hold import Hold, HOLD_NONE, HOLD_BEGAN, HOLD_ENDED, HOLD_CANCELLED, CANCEL
from mojoui.hold import HoldStamp, STAMP_NONE, STAMP_BEGAN, STAMP_DONE, STAMP_REFUSED, STAMP_CANCELLED
from mojoui.theme import Palette
from mojoui.canvas import Surface
from mojoui.text import Font

comptime MS = 1_000_000


def run(name: String, kinds: List[Int], at_ms: List[Int], want: List[Int], want_held: Int) -> Bool:
    var h = Hold()
    var got = List[Int]()
    for i in range(len(kinds)):
        got.append(h.gesture(kinds[i], at_ms[i] * MS + 1_000 * MS))
    var ok = len(got) == len(want)
    for i in range(min(len(got), len(want))):
        if got[i] != want[i]:
            ok = False
    if want_held >= 0 and h.held_ms != want_held:
        ok = False
    var line = String("")
    for g in got:
        line += String(g) + " "
    print(("PASS " if ok else "FAIL ") + name + "  got " + line + "held " + String(h.held_ms))
    return ok


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def main() raises:
    var ok = True
    # GTK and the web: a held finger lifted without moving is PRESS … TAP
    ok = run("gtk/web hold 700 ms", [PRESS, TAP], [0, 700], [HOLD_BEGAN, HOLD_ENDED], 700) and ok
    # UIKit (overlay): PRESS, then TAP and RELEASE in either order: one end, the other ignored
    ok = run("uikit PRESS TAP RELEASE", [PRESS, TAP, RELEASE], [0, 650, 651], [HOLD_BEGAN, HOLD_ENDED, HOLD_NONE], 650) and ok
    ok = run("uikit PRESS RELEASE TAP", [PRESS, RELEASE, TAP], [0, 650, 652], [HOLD_BEGAN, HOLD_ENDED, HOLD_NONE], 650) and ok
    # a drag: PRESS, PANs, RELEASE (and UIKit's pan beginning sends no second hold)
    ok = run("drag", [PRESS, PAN, PRESS, PAN, RELEASE], [0, 50, 60, 100, 400], [HOLD_BEGAN, HOLD_NONE, HOLD_NONE, HOLD_NONE, HOLD_ENDED], 400) and ok
    # the system takes the touch after a long hold: CANCEL, then the RELEASE that follows it is ignored (nothing fires)
    ok = run("cancel after 800 ms", [PRESS, CANCEL, RELEASE], [0, 800, 801], [HOLD_BEGAN, HOLD_CANCELLED, HOLD_NONE], -1) and ok
    # an older host's bare TAP (no PRESS): a 0 ms hold
    ok = run("bare tap", [TAP], [0], [HOLD_ENDED], 0) and ok
    # two real taps 400 ms apart are two holds
    ok = run("two taps", [PRESS, TAP, PRESS, TAP], [0, 80, 400, 470], [HOLD_BEGAN, HOLD_ENDED, HOLD_BEGAN, HOLD_ENDED], 70) and ok
    # a stray end long after anything: a bare TAP again (0 ms), a bare RELEASE nothing
    ok = run("stray release", [RELEASE], [0], [HOLD_NONE], 0) and ok
    # ---- HoldStamp (goal 90)
    var s = HoldStamp(500)
    ok = check("a press starts it (the app buzzes light)", s.gesture(PRESS, 1000 * MS) == STAMP_BEGAN and s.holding()) and ok
    ok = check("a frame before 0.5 s does nothing", s.frame(1300 * MS) == STAMP_NONE and s.holding()) and ok
    ok = check("the progress fills with time", abs(s.progress(1250 * MS) - 0.5) < 1e-9 and s.progress(1600 * MS) == 1.0) and ok
    ok = check("at 0.5 s, finger still down: stamped", s.frame(1500 * MS) == STAMP_DONE and not s.holding() and s.hold.held_ms == 500) and ok
    ok = check("only once per hold", s.frame(1600 * MS) == STAMP_NONE) and ok
    ok = check("the lift after a stamp does nothing more (GTK's TAP, seconds later)", s.gesture(TAP, 3800 * MS) == STAMP_NONE) and ok
    var lost = HoldStamp(500)
    _ = lost.gesture(PRESS, 0)
    _ = lost.frame(600 * MS)
    ok = check("a stamped hold whose lift never came: the next press starts a new hold", lost.gesture(PRESS, 9000 * MS) == STAMP_BEGAN and lost.holding()) and ok
    ok = check("and that new hold is judged on its own (a quick tap refused)", lost.gesture(TAP, 9100 * MS) == STAMP_REFUSED) and ok
    var rel = HoldStamp(500)
    _ = rel.gesture(PRESS, 0)
    _ = rel.frame(510 * MS)
    ok = check("UIKit's RELEASE after a stamped hold does nothing", rel.gesture(RELEASE, 2000 * MS) == STAMP_NONE) and ok
    var t = HoldStamp(500)
    _ = t.gesture(PRESS, 0)
    ok = check("a 100 ms tap is refused", t.gesture(TAP, 100 * MS) == STAMP_REFUSED) and ok
    var u = HoldStamp(500)
    _ = u.gesture(PRESS, 0)
    ok = check("a touch the system takes does nothing", u.gesture(CANCEL, 900 * MS) == STAMP_CANCELLED and u.frame(950 * MS) == STAMP_NONE) and ok
    var v = HoldStamp(500)
    _ = v.gesture(PRESS, 0)
    ok = check("no frames came (a busy host): a 0.7 s lift still stamps", v.gesture(RELEASE, 700 * MS) == STAMP_DONE) and ok
    ok = check("UIKit's other half (a TAP right after the RELEASE) is ignored", v.gesture(TAP, 720 * MS) == STAMP_NONE) and ok
    var w = HoldStamp(500)
    ok = check("a tap with no press (an older host) is refused, not stamped", w.gesture(TAP, 5000 * MS) == STAMP_REFUSED) and ok
    # drawing: half held, the left half is the fill, the right the track; stamped, the good colour
    var px = List[UInt32](length=300 * 56, fill=0)
    var surf = Surface(Int(px.unsafe_ptr()), 300, 56, 1.0)
    var d = HoldStamp(500)
    _ = d.gesture(PRESS, 0)
    var pal = Palette.plain()
    d.draw(surf, Font(), pal, "Hold to stamp visited", "Visited", False, 250 * MS)
    var left = px[28 * 300 + 40]
    var right = px[28 * 300 + 260]
    ok = check("half held: filled on the left, the track on the right", (left & 0xFFFFFF) == (pal.accent & 0xFFFFFF) and (right & 0xFFFFFF) != (pal.accent & 0xFFFFFF),
               String(Int(left)) + " " + String(Int(right))) and ok
    d.draw(surf, Font(), pal, "Hold to stamp visited", "Visited", True, 900 * MS)
    ok = check("stamped: the pill in the good colour", (px[28 * 300 + 20] & 0xFFFFFF) == (pal.good & 0xFFFFFF), String(Int(px[28 * 300 + 20]))) and ok
    _ = px
    print("HOLD TESTS " + ("PASS" if ok else "FAIL"))
    if not ok:
        raise Error("mojoui.hold: a host's gesture order read wrong, or HoldStamp stamped wrong")
