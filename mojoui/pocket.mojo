# mojoui.pocket: a phone companion's parts (goal 90 M1K): the pieces a pocket app's screens are made of, touch first,
# one glance each. They carry no sizes or colours: each wears a `pocket-*` role its theme shapes (themes/gitaway_v2.mojo
# gives GitAway's V2 Stage look; a theme without them shows plain stacks), so the same screens read right on GTK, the web,
# UIKit, AppKit and Android.
#
#   PocketCard(items) · FocusCard(items)                 a card; the one focal card a screen ("Up next")
#   KindTag("See", "see")                                 a pill naming a kind in its colour (pocket-kind-<kind>)
#   PillRow(["Day 1 · Fri", …], selected, FIRST)         pills to pick one (a day): the chosen one solid (pocket-pill-on)
#   StatusPill("map-pin", "Near Alfama · 140 m to next stop")
#   PassCard("plane", "Flight", "Booked · offline", "TP 1325 · Paris → Lisbon", lines, "Booking", "K7Q2XM")
#   KeyValue("Walk", "370 m · 6 min")                     a fact: its name in small capitals, its value
#   Callout("umbrella", "Rain from 14:00: take the jacket", "rain")    a heads-up on a tint (rain, warn, good, info)
#   CheckRow("Passport", on, TICK)                        a big row to tick (a packing list)
#   ProgressSummary(3, 8, "packed")                       "3 of 8 packed" over a bar
#   SectionLabel("Passes · offline")                      a quiet heading in small capitals
#   ActionRow(buttons)                                    pill buttons sharing a row (pocket-btn; pocket-cta the main one)
#   PocketButton("−15m", MSG) · CtaButton("Directions", MSG) · IconButton("Locate me", MSG, "map-pin")

from mojoui.view import View, Text, Button, VStack, HStack, Icon, Spacer, ProgressBar, PLAIN, ICON_ONLY, START, CENTER, END
from mojoui.table import capitals


def PocketCard(items: List[View], spacing: Int = 12, tag: String = "pocket-card") -> View:
    """A card: its children top to bottom from the leading edge (role pocket-card: the theme's fill, corners, ring)."""
    return VStack(items, spacing=spacing).align(START).fill().tag(tag)


def FocusCard(items: List[View], spacing: Int = 12) -> View:
    """The one focal card a screen has (what's next): the card ringed in the action ink (role pocket-focus)."""
    return PocketCard(items, spacing, "pocket-focus")


def KindTag(text: String, kind: String) -> View:
    """A small pill naming a kind ("See", "Food", "Flight"): role pocket-kind-<kind>, the kind's tint and ink. In a row of
    its own, so a stack doesn't stretch it."""
    return HStack(Text(text).tag("pocket-kind-" + kind), spacing=0)


def PillRow(titles: List[String], selected: Int, first_msg: Int, tag: String = "pocket-pills") -> View:
    """Pills to pick one (a day, a filter): tapping pill k sends first_msg + k; the chosen one is solid (pocket-pill-on),
    the others quiet (pocket-pill)."""
    var items = List[View]()
    for k in range(len(titles)):
        items.append(Button(titles[k], on_tap=first_msg + k, style=PLAIN).tag("pocket-pill-on" if k == selected else "pocket-pill"))
    return HStack(items, spacing=8).align(CENTER).tag(tag)


def StatusPill(icon: String, text: String) -> View:
    """A status in a pill (where you are, offline): its icon and its words (role pocket-status)."""
    var items = List[View]()
    if icon != "":
        items.append(Icon(icon, 16))
    items.append(Text(text))
    return HStack(HStack(items, spacing=6).align(CENTER).tag("pocket-status"), spacing=0)


def PassCard(icon: String, kind: String, status: String, title: String, lines: List[String], code_label: String, code: String) -> View:
    """A booked thing as a pass (a flight, a stay): dark in both modes, kept on the phone (role pocket-pass): its kind and
    status, what it is, its details, and the code you show at the desk in large figures."""
    var head = List[View]()
    head.append(Icon(icon, 18))
    head.append(Text(capitals(kind)).tag("pocket-pass-kind"))
    head.append(Spacer())
    head.append(Text("● " + status).tag("pocket-pass-good"))
    var items = List[View]()
    items.append(HStack(head, spacing=8).align(CENTER).fill())
    items.append(Text(title).align(START).fill().tag("pocket-pass-title"))
    for l in lines:
        items.append(Text(l).align(START).fill().tag("pocket-pass-sub"))
    items.append(VStack(Text(capitals(code_label)).align(START).tag("pocket-pass-key"), Text(code).align(START).tag("pocket-pass-code"), spacing=2).align(START))
    return VStack(items, spacing=6).align(START).fill().tag("pocket-pass")


def KeyValue(key: String, value: String) -> View:
    """A fact: its name in small capitals (a fixed column), its value (roles pocket-key, pocket-value)."""
    return HStack(Text(capitals(key)).align(START).width(76).tag("pocket-key"), Text(value).align(START).grow().tag("pocket-value"),
                  spacing=8).align(CENTER).fill()


def Callout(icon: String, text: String, tone: String) -> View:
    """A heads-up on a tint (role pocket-callout-<tone>: rain, warn, good, info): its icon and one line."""
    var items = List[View]()
    if icon != "":
        items.append(Icon(icon, 18))
    items.append(Text(text).align(START).grow())
    return HStack(items, spacing=10).align(CENTER).fill().tag("pocket-callout-" + tone)


def CheckRow(title: String, on: Bool, on_tap: Int) -> View:
    """A row to tick, a thumb's height (roles pocket-check, pocket-check-on): a circle, or a tick when it's done."""
    return Button(title, on_tap=on_tap, style=PLAIN, icon="check" if on else "circle").align(START).fill().tag("pocket-check-on" if on else "pocket-check")


def ProgressSummary(done: Int, total: Int, noun: String) -> View:
    """"3 of 8 packed" over a bar (roles pocket-headline)."""
    var pct = (done * 100) // total if total > 0 else 0
    return VStack(Text(String(done) + " of " + String(total) + " " + noun).align(START).fill().tag("pocket-headline"),
                  ProgressBar(pct).fill().tag("pocket-progress"), spacing=10).align(START).fill()


def SectionLabel(text: String) -> View:
    """A quiet heading over a group, in small capitals (role pocket-section)."""
    return Text(capitals(text)).align(START).fill().tag("pocket-section")


def PocketButton(title: String, on_tap: Int, icon: String = "") -> View:
    """A pill button (role pocket-btn): a quiet action."""
    return Button(title, on_tap=on_tap, style=PLAIN, icon=icon).tag("pocket-btn")


def CtaButton(title: String, on_tap: Int, icon: String = "") -> View:
    """The main action, solid in the action ink (role pocket-cta)."""
    return Button(title, on_tap=on_tap, style=PLAIN, icon=icon).tag("pocket-cta")


def IconButton(title: String, on_tap: Int, icon: String) -> View:
    """A round icon button, a thumb's size (role pocket-icon); `title` is its accessible name and tooltip."""
    return Button(title, on_tap=on_tap, style=ICON_ONLY, icon=icon).tag("pocket-icon")


def ActionRow(var buttons: List[View]) -> View:
    """Pill buttons sharing a row equally."""
    var items = List[View]()
    for b in buttons:
        items.append(b.copy().grow())
    return HStack(items, spacing=8).align(CENTER).fill()
