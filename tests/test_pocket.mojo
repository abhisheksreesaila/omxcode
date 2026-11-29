# mojoui.pocket (goal 90 M1K): run by docs/goals/90-check.py, `mojo run -I . tests/test_pocket.mojo`. Each part is a
# plain view tree wearing a pocket-* role (no host needed): its role, its words, its messages.

from mojoui.pocket import (PocketCard, FocusCard, KindTag, PillRow, StatusPill, PassCard, KeyValue, Callout, CheckRow, ProgressSummary,
                           SectionLabel, PocketButton, CtaButton, ActionRow)
from mojoui.view import View, Text, TEXT, BUTTON, HSTACK, VSTACK, PROGRESS, ICON


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def has(v: View, kind: Int, text: String, tag: String) -> Bool:
    for n in v.nodes:
        if n.kind == kind and (text == "" or n.text == text) and (tag == "" or n.name == tag):
            return True
    return False


def count(v: View, kind: Int) -> Int:
    var c = 0
    for n in v.nodes:
        if n.kind == kind:
            c += 1
    return c


def main() raises:
    var ok = True
    var card = PocketCard([Text("a"), Text("b")])
    ok = check("a card wears pocket-card and holds its rows", card.nodes[0].name == "pocket-card" and card.nodes[0].kind == VSTACK and count(card, TEXT) == 2) and ok
    ok = check("the focal card wears pocket-focus", FocusCard([Text("Up next")]).nodes[0].name == "pocket-focus") and ok
    var tag = KindTag("See", "see")
    ok = check("a kind tag: its words wear pocket-kind-see, in a row of their own", tag.nodes[0].kind == HSTACK and has(tag, TEXT, "See", "pocket-kind-see")) and ok
    var pills = PillRow(["Day 1 · Fri", "Day 2 · Sat", "Day 3 · Sun"], 1, 400)
    var on = 0
    var msgs = List[Int]()
    for n in pills.nodes:
        if n.kind == BUTTON:
            msgs.append(n.msg)
            if n.name == "pocket-pill-on":
                on += 1
    ok = check("pills: one chosen (pocket-pill-on), messages first + k", on == 1 and has(pills, BUTTON, "Day 2 · Sat", "pocket-pill-on") and len(msgs) == 3
               and msgs[0] == 400 and msgs[2] == 402) and ok
    var st = StatusPill("map-pin", "Near Alfama · 140 m to next stop")
    ok = check("a status pill: its icon and words in pocket-status", has(st, TEXT, "Near Alfama · 140 m to next stop", "") and count(st, ICON) == 1
               and has(st, HSTACK, "", "pocket-status")) and ok
    var p = PassCard("plane", "Flight", "Booked · offline", "TP 1325 · Paris → Lisbon", ["Fri 4 Dec · lands 07:40", "Seat 14C"], "Booking", "K7Q2XM")
    ok = check("a pass: pocket-pass, its kind in capitals, the code in pocket-pass-code", p.nodes[0].name == "pocket-pass" and has(p, TEXT, "FLIGHT", "pocket-pass-kind")
               and has(p, TEXT, "K7Q2XM", "pocket-pass-code") and has(p, TEXT, "● Booked · offline", "pocket-pass-good")
               and has(p, TEXT, "Seat 14C", "pocket-pass-sub") and has(p, TEXT, "BOOKING", "pocket-pass-key")) and ok
    var kv = KeyValue("Walk", "370 m · 6 min")
    ok = check("a fact: the key in small capitals (pocket-key), the value (pocket-value)", has(kv, TEXT, "WALK", "pocket-key") and has(kv, TEXT, "370 m · 6 min", "pocket-value")) and ok
    ok = check("a callout on its tone", Callout("umbrella", "Rain from 14:00", "rain").nodes[0].name == "pocket-callout-rain") and ok
    var row = CheckRow("Passport", True, 207)
    ok = check("a ticked row: a button with a tick (pocket-check-on), its message", row.nodes[0].kind == BUTTON and row.nodes[0].name == "pocket-check-on"
               and row.nodes[0].hint == "check" and row.nodes[0].msg == 207) and ok
    ok = check("an unticked row shows a circle (pocket-check)", CheckRow("Camera", False, 1).nodes[0].hint == "circle" and CheckRow("Camera", False, 1).nodes[0].name == "pocket-check") and ok
    var ps = ProgressSummary(3, 8, "packed")
    var pct = -1
    for n in ps.nodes:
        if n.kind == PROGRESS:
            pct = n.value
    ok = check("a summary: \"3 of 8 packed\" over a 37 % bar", has(ps, TEXT, "3 of 8 packed", "pocket-headline") and pct == 37, String(pct)) and ok
    ok = check("a section label in capitals", SectionLabel("Passes · offline").nodes[0].text == "PASSES · OFFLINE") and ok
    var acts = ActionRow([PocketButton("−15m", 1), PocketButton("+15m", 2), CtaButton("Stamp visited", 3)])
    var grow = 0
    for n in acts.nodes:
        if n.kind == BUTTON and n.grows:
            grow += 1
    ok = check("an action row: its buttons share the row; the main one pocket-cta", grow == 3 and has(acts, BUTTON, "Stamp visited", "pocket-cta") and has(acts, BUTTON, "+15m", "pocket-btn")) and ok
    print("POCKET TESTS PASS" if ok else "POCKET TESTS FAIL")
    if not ok:
        raise Error("pocket tests failed")
