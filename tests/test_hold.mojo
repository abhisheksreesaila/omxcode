# mojoui.hold over the gesture orders the hosts really send (run by check.py: mojo run -I build/_src tests/test_hold.mojo).
# Each case feeds (kind, ms) pairs to a fresh Hold and compares what it answers.

from mojoui.view import PRESS, RELEASE, TAP, PAN
from mojoui.hold import Hold, HOLD_NONE, HOLD_BEGAN, HOLD_ENDED, HOLD_CANCELLED, CANCEL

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
    print("HOLD TESTS " + ("PASS" if ok else "FAIL"))
    if not ok:
        raise Error("mojoui.hold: a host's gesture order read wrong")
