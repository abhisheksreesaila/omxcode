# GitAway's V2 Stage as a mojoui theme (goal 90 M1T, D-9301): the Pocket Companion wears exactly what gitaway.me wears
# (travelos/assets/css/v2-tokens.css, today.css; read only). A calm Apple-grey stage, white cards, ink as the one action
# colour, colour only from content (each kind of thing has its own: see, food, flight, stay, ticket), the booked pass
# black; at night the slate stage (#161618, not black), #222225 and #2D2D31 cards, white ink, the action white with
# black words. Inter, heavy and tight for headlines, tabular figures. An omxqua companion built the way omxqua_counter
# is: omxqua's look (its controls, the press spring) over this palette, plus the `pocket-*` roles mojoui.pocket wears.
#
#   def theme(self) -> Theme: return self.themes.of(self.dark)       (ThemePair(gitaway_v2(False), gitaway_v2(True)))
#   gitaway_kinds(dark)[KIND_SEE].solid · .tint · .ink               a kind's pin colour, its tag's tint and words
#   gitaway_map(dark) → mojoui.mapview.MapInks                       the schematic map's land, water, road
#   gitaway_journey(dark) → mojoui.journey.JourneyInks               the planner's sky (night, dawn, day), sun, rain
#
# Every value below is a token from v2-tokens.css (named beside it) unless it says it's derived (and why).

from mojoui.canvas import rgba
from mojoui.text import REGULAR, MEDIUM
from mojoui.theme import Palette, Theme, Look, Surface, Shadow, TypeScale, Controls, Segments, Motion, hx, mix, hex_of
from mojoui.look import css_color, px
from mojoui.mapview import MapInks
from mojoui.journey import JourneyInks
from themes.skins import skin_css, SKIN_WEB
from themes.omxqua import omxqua_look, omxqua_gtk, omxqua_web, shadow_css, SPRING_FAST, SPRING_FAST_MS, EASE_IN, PRESS_SCALE

comptime FONT = "Inter"  # --f-display, --f-ui
comptime FONT_MONO = "JetBrains Mono"  # (codes on a pass: GitAway's ui-monospace; the bundled mono)
comptime R_CARD = 24  # .td-card: 1.5rem
comptime R_CALLOUT = 16  # .td-nudge: 1rem
comptime R_PILL = 999  # .td-tag, .td-btn: 99rem
comptime TARGET = 44  # a phone's touch target (--target 3rem on the web; Apple's 44 pt)

comptime KIND_SEE = 0
comptime KIND_FOOD = 1
comptime KIND_FLIGHT = 2
comptime KIND_STAY = 3
comptime KIND_TICKET = 4
comptime KIND_PLAN = 5  # something added on the phone (a coffee break): neutral
comptime KIND_NAMES: List[String] = ["see", "food", "flight", "stay", "ticket", "plan"]


@fieldwise_init
struct V2Kind(Copyable, Movable, ImplicitlyCopyable):
    """A kind's colours: `solid` (a pin, a route stroke, a tile), `tint` (a tag's ground), `ink` (a tag's words on it)."""

    var solid: UInt32
    var tint: UInt32
    var ink: UInt32


def gitaway_kinds(dark: Bool) -> List[V2Kind]:
    """In KIND_* order. Light: --see #0F766E / --see-t #E3F3EE / --see-i #0B5C55; --food #D41F62 / #FCE4EC / #8C1040;
    flight --k-flight #0071E3 on the calm tint --flight-t #F0F0F3 in --k-flight-i #00439A; stay --tl-stay #17834A on
    --stay-t #F0F0F3 (its words a darker green, derived: #17834A on #F0F0F3 is 4.4:1, under the 4.5 words need);
    ticket --sig #F25500 / --sig-t #FFF1E6 / --sig-ink #B84A00; plan the ink on --card-2. Dark (F-304): --see #45BFA4 /
    #1C332D; --food #FF6B9A / #401528 / #FFD0DF; --k-flight #0071E3 (solid fills keep their light value) / --k-flight-t
    #12243D / --k-flight-i #9CCBFF; stay #17834A on a tint of it (derived) in a light green; --sig #FF7A1A / #3A2210 /
    --sig-ink #FF9A4D; plan #C7C7CC on #2D2D31."""
    if dark:
        return [V2Kind(hx("#45BFA4"), hx("#1C332D"), hx("#45BFA4")), V2Kind(hx("#FF6B9A"), hx("#401528"), hx("#FFD0DF")),
                V2Kind(hx("#0071E3"), hx("#12243D"), hx("#9CCBFF")), V2Kind(hx("#17834A"), hx("#1B3528"), hx("#7FD4A3")),
                V2Kind(hx("#FF7A1A"), hx("#3A2210"), hx("#FF9A4D")), V2Kind(hx("#C7C7CC"), hx("#2D2D31"), hx("#F5F5F7"))]
    return [V2Kind(hx("#0F766E"), hx("#E3F3EE"), hx("#0B5C55")), V2Kind(hx("#D41F62"), hx("#FCE4EC"), hx("#8C1040")),
            V2Kind(hx("#0071E3"), hx("#F0F0F3"), hx("#00439A")), V2Kind(hx("#17834A"), hx("#F0F0F3"), hx("#11663A")),
            V2Kind(hx("#F25500"), hx("#FFF1E6"), hx("#B84A00")), V2Kind(hx("#48484C"), hx("#F0F0F3"), hx("#1D1D1F"))]


def gitaway_kind_solids(dark: Bool) -> List[UInt32]:
    """Each kind's solid colour, in KIND_* order (a JourneyStrip's tones, a pin's tone)."""
    var out = List[UInt32]()
    for k in gitaway_kinds(dark):
        out.append(k.solid)
    return out^


@fieldwise_init
struct V2Weather(Copyable, Movable):
    """The weather in its real colours (--wx-sun, --wx-rain, --wx-cloud)."""

    var sun: UInt32
    var rain: UInt32
    var cloud: UInt32


def gitaway_weather(dark: Bool) -> V2Weather:
    if dark:
        return V2Weather(hx("#FFC530"), hx("#409CFF"), hx("#98989D"))
    return V2Weather(hx("#F5B400"), hx("#0A84FF"), hx("#8E8E93"))


def gitaway_map(dark: Bool) -> MapInks:
    """--v2-map-land, --v2-map-water, --v2-map-road (the rail's schematic map)."""
    if dark:
        return MapInks(hx("#1E2A2B"), hx("#17304A"), hx("#3A4250"))
    return MapInks(hx("#E8EFE3"), hx("#A9D3F0"), hx("#FFFFFF"))


def gitaway_journey(dark: Bool) -> JourneyInks:
    """The planner's sky (journey.md: night, dawn, day and dusk from the place's real sunrise and sunset; derived, the
    brief names no hex): a slate night, a peach dawn, a pale day; the sun --wx-sun, the rain --wx-rain, the road
    --card-3, its ticks the third ink, now the signal orange (--sig)."""
    var wx = gitaway_weather(dark)
    if dark:
        return JourneyInks(hx("#0F1828"), hx("#5E4231"), hx("#22344A"), wx.sun, wx.rain, hx("#3A3A3F"), hx("#A6A6AB"), hx("#FF7A1A"))
    return JourneyInks(hx("#2B3A52"), hx("#F7C89B"), hx("#DCEAF8"), wx.sun, wx.rain, hx("#E8E8ED"), hx("#5F5F64"), hx("#F25500"))


def gitaway_palette(dark: Bool) -> Palette:
    """Light: --stage #F5F5F7, --card-solid #FFFFFF, --card-2 #F5F5F7, --ink #1D1D1F, --ink-2 #48484C, --ink-3 #5F5F64,
    --line rgb(0 0 0 / .08) and --line-2 .16 made opaque on a card (a drawn view's gridlines), the action ink --cta-bg
    #1D1D1F / --cta-fg #FFFFFF, --good #0F766E, --sig-ink #B84A00 the warning. Dark (F-304): --stage #161618, --card-solid
    #222225, --card-2 #2D2D31, --ink #F5F5F7, --ink-2 #C7C7CC, --ink-3 #A6A6AB, --line rgb(255 255 255 / .10), the
    action --cta-bg #F5F5F7 with --cta-fg #1D1D1F, --good #45BFA4, --sig-ink #FF9A4D. The error red isn't a v2 token
    (GitAway has no error colour on these pages): omxqua's bad. Series: the kinds' solids."""
    var p: Palette
    if dark:
        var card = hx("#222225")
        p = Palette(True, hx("#161618"), card, hx("#2D2D31"), hx("#F5F5F7"), hx("#C7C7CC"), hx("#A6A6AB"),
                    mix(card, hx("#FFFFFF"), 0.10), mix(card, hx("#FFFFFF"), 0.18), hx("#F5F5F7"), hx("#1D1D1F"),
                    mix(card, hx("#F5F5F7"), 0.40), mix(card, hx("#F5F5F7"), 0.10), hx("#409CFF"), hx("#45BFA4"), hx("#FF6B70"),
                    hx("#FF9A4D"), REGULAR, MEDIUM, gitaway_kind_solids(True), hx("#161618"), hx("#F5F5F7"), mix(hx("#161618"), hx("#FFFFFF"), 0.10))
    else:
        var card = hx("#FFFFFF")
        p = Palette(False, hx("#F5F5F7"), card, hx("#F5F5F7"), hx("#1D1D1F"), hx("#48484C"), hx("#5F5F64"),
                    mix(card, hx("#000000"), 0.08), mix(card, hx("#000000"), 0.16), hx("#1D1D1F"), hx("#FFFFFF"),
                    mix(card, hx("#1D1D1F"), 0.40), mix(card, hx("#1D1D1F"), 0.08), hx("#0071E3"), hx("#0F766E"), hx("#C01F25"),
                    hx("#B84A00"), REGULAR, MEDIUM, gitaway_kind_solids(False), hx("#F5F5F7"), hx("#1D1D1F"), mix(hx("#F5F5F7"), hx("#000000"), 0.08))
    return p^


# ---- the pass, the action, the lines: the tokens the roles below are made of ----

def pass_fill(dark: Bool) -> UInt32:
    """--pass-bg: #1D1D1F by day, #2D2D31 at night (a pass is dark in both)."""
    return hx("#2D2D31") if dark else hx("#1D1D1F")


def pass_good() -> UInt32:
    """--pass-good #45BFA4 (both modes): booked, confirmed."""
    return hx("#45BFA4")


def pass_quiet(dark: Bool) -> UInt32:
    """A pass's second line: --band-ink-2 (#A1A1A6; #AEAEB2 at night)."""
    return hx("#AEAEB2") if dark else hx("#A1A1A6")


def line_a(dark: Bool, a: Float64) -> UInt32:
    """--line (.08 / .10) and --line-2 (.16 / .18): black by day, white at night, at alpha `a`."""
    var c = rgba(255, 255, 255) if dark else rgba(0, 0, 0)
    return (c & 0xFFFFFF) | (UInt32(Int(a * 255 + 0.5)) << 24)


def sh1(dark: Bool) -> List[Shadow]:
    """--sh1 with the card's ring (.td-card: var(--sh1), 0 0 0 1px var(--line)). Night: rings only (F-304)."""
    if dark:
        return [Shadow(0, 0, 1, line_a(True, 0.10), False)]
    return [Shadow(1, 2, 0, rgba(0, 0, 0, 13), False), Shadow(0, 0, 1, line_a(False, 0.08), False)]


def sh2_ring(dark: Bool, ring: UInt32) -> List[Shadow]:
    """.td-card.is-next: var(--sh2), 0 0 0 .125rem var(--cta-bg): the focal card ringed 2 pt in the action ink."""
    if dark:
        return [Shadow(0, 0, 2, ring, False)]
    return [Shadow(8, 24, -10, rgba(0, 0, 0, 31), False), Shadow(0, 0, 2, ring, False)]


def cta_shadow(dark: Bool) -> List[Shadow]:
    """--cta-sh: 0 .625rem 1.5rem -.75rem rgb(0 0 0 / .5); night a ring (F-304)."""
    if dark:
        return [Shadow(0, 0, 1, line_a(True, 0.06), False)]
    return [Shadow(10, 24, -12, rgba(0, 0, 0, 128), False)]


def role(name: String, fill: UInt32, radius: Int, pad_v: Int, pad_h: Int, var shadows: List[Shadow] = []) -> Surface:
    """A box role: its fill (0: none), corners (-1: none of its own), padding (-1: none of its own), shadows."""
    return Surface(name, fill, radius, radius, -1, -1, -1, pad_v, pad_h, pad_v, shadows^, 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)


def words_of(name: String, size: Float64, weight: Int, ink: UInt32, tracking: Float64 = 0, font: String = "") -> Surface:
    """A role whose look is its words only."""
    var s = Surface(name, 0, -1, -1, -1, -1, -1, -1, -1, -1, [], 0, 0, 0, -1, font, size, ink, weight, tracking, 0, 0, 0, False)
    return s^


def styled(var s: Surface, size: Float64, weight: Int, ink: UInt32, tracking: Float64 = 0) -> Surface:
    s.font_size, s.font_weight, s.ink, s.tracking = size, weight, ink, tracking
    return s^


def pocket_roles(p: Palette) -> List[Surface]:
    """mojoui.pocket's roles in GitAway's V2 measures (today.css, v2-tokens.css): cards 24 pt round with a hairline ring,
    the focal card ringed in the action ink, the dark pass, pills, kind tags, callouts, rows to tick, type."""
    var dark = p.dark
    var cta = p.accent
    var on_cta = p.accent_ink
    var card2 = p.raised
    var out = List[Surface]()
    var card = role("pocket-card", p.card, R_CARD, 18, 20, sh1(dark))  # (.td-card: 1.125rem 1.25rem)
    out.append(card.copy())
    var plain = card.copy()  # (Card(): the same card on hosts that paint roles, UIKit; GTK and the web: the rules below)
    plain.role = "card"
    out.append(plain^)
    out.append(role("pocket-focus", p.card, R_CARD, 18, 20, sh2_ring(dark, cta)))
    var pas = role("pocket-pass", pass_fill(dark), R_CARD, 18, 20, [Shadow(10, 28, -14, rgba(0, 0, 0, 102), False)] if not dark else sh1(True))
    pas.ink = hx("#FFFFFF") if not dark else hx("#F5F5F7")
    out.append(pas^)
    out.append(words_of("pocket-pass-kind", 12.5, 600, pass_quiet(dark), 0.8))
    out.append(words_of("pocket-pass-good", 13.5, 600, pass_good()))
    out.append(words_of("pocket-pass-title", 19, 600, hx("#FFFFFF") if not dark else hx("#F5F5F7"), -0.3))
    out.append(words_of("pocket-pass-sub", 14.5, 400, pass_quiet(dark)))
    out.append(words_of("pocket-pass-key", 11.5, 600, pass_quiet(dark), 0.8))
    out.append(words_of("pocket-pass-code", 20, 700, hx("#FFFFFF") if not dark else hx("#F5F5F7"), 0.6, FONT_MONO))  # (.td-code: 1.25rem 700 .06em)
    var kinds = gitaway_kinds(dark)
    var names = materialize[KIND_NAMES]()
    for k in range(len(kinds)):  # (.td-tag in a kind's colours: a pill, 0 .75rem, 700 .8125rem)
        out.append(styled(role("pocket-kind-" + names[k], kinds[k].tint, R_PILL, 3, 10), 12.5, 600, kinds[k].ink))
    var pill = role("pocket-pill", p.card, R_PILL, 0, 14, [Shadow(0, 0, 1, line_a(dark, 0.16 if not dark else 0.18), False)])
    pill.min_height = TARGET
    out.append(styled(pill^, 14.5, 600, p.ink))
    var pill_on = role("pocket-pill-on", cta, R_PILL, 0, 14)
    pill_on.min_height = TARGET
    out.append(styled(pill_on^, 14.5, 600, on_cta))
    out.append(styled(role("pocket-status", p.card, R_PILL, 7, 12, [Shadow(0, 0, 1, line_a(dark, 0.08 if not dark else 0.10), False)]), 14, 600, p.ink))
    var btn = role("pocket-btn", card2, R_PILL, 0, 14, [Shadow(0, 0, 1, line_a(dark, 0.16 if not dark else 0.18), False)])  # (.td-btn)
    btn.min_height = TARGET
    out.append(styled(btn^, 15, 600, p.ink))
    var go = role("pocket-cta", cta, R_PILL, 0, 18, cta_shadow(dark))  # (.td-open)
    go.min_height = 48
    out.append(styled(go^, 16, 600, on_cta))
    out.append(words_of("pocket-key", 12, 600, p.ink2, 0.6))  # (.td-k)
    out.append(words_of("pocket-value", 16, 500, p.ink))  # (.td-v)
    var wx = gitaway_weather(dark)
    out.append(styled(role("pocket-callout-rain", mix(p.card, wx.rain, 0.12 if not dark else 0.22), R_CALLOUT, 10, 14), 15, 600,
                      hx("#0A4E9B") if not dark else hx("#A9D3FF")))  # (.td-nudge in the rain's colour: derived, ≥ 4.5:1)
    out.append(styled(role("pocket-callout-warn", hx("#3A2210") if dark else hx("#FFF1E6"), R_CALLOUT, 10, 14), 15, 600,
                      hx("#FF9A4D") if dark else hx("#B84A00")))  # (--sig-t, --sig-ink: Heads up)
    out.append(styled(role("pocket-callout-good", hx("#1C332D") if dark else hx("#E3F3EE"), R_CALLOUT, 10, 14), 15, 600,
                      hx("#45BFA4") if dark else hx("#0B5C55")))  # (--good-t, --good-i)
    out.append(styled(role("pocket-callout-info", card2, R_CALLOUT, 10, 14), 15, 600, p.ink))
    var check = role("pocket-check", 0, 14, 0, 4)
    check.min_height = TARGET + 4
    check.icon_ink = p.ink3
    out.append(styled(check^, 16, 500, p.ink))
    var done = role("pocket-check-on", 0, 14, 0, 4)
    done.min_height = TARGET + 4
    done.icon_ink = p.good
    out.append(styled(done^, 16, 500, p.ink2))
    out.append(words_of("pocket-section", 12.5, 600, p.ink2, 0.8))
    out.append(words_of("pocket-title", 32, 600, p.ink, -1.0))  # (.td-h1: display 700, -.03em; Inter SemiBold is the heaviest bundled)
    out.append(words_of("pocket-lede", 16, 400, p.ink2))  # (.td-lede)
    out.append(words_of("pocket-headline", 21, 600, p.ink, -0.4))  # (.td-card h2, the focal card's a step up)
    out.append(words_of("pocket-sub", 15, 400, p.ink2))  # (.td-sub)
    out.append(words_of("pocket-time", 15, 600, p.ink))
    out.append(words_of("pocket-time-quiet", 14, 500, p.ink2))
    out.append(words_of("pocket-row-title", 16, 500, p.ink))
    var icon = role("pocket-icon", p.card, R_PILL, 0, 12, [Shadow(0, 0, 1, line_a(dark, 0.16 if not dark else 0.18), False)])  # (a round icon button)
    icon.min_height = TARGET
    out.append(styled(icon^, 15, 600, p.ink))
    out.append(styled(role("pocket-kind-next", cta, R_PILL, 3, 10), 12.5, 600, on_cta))  # (.td-tag.is-next: the action ink; KindTag("Up next", "next"))
    var link = role("pocket-link", 0, 0, 0, 0)  # (a row's title you tap: words only, a thumb's height)
    link.min_height = TARGET
    out.append(styled(link^, 16, 500, p.ink))
    out.append(role("pocket-row", 0, 14, 4, 8))
    out.append(role("pocket-row-on", card2, 14, 4, 8))  # (the chosen row: the card's quiet step)
    out.append(words_of("pocket-wx-sun", 0, 0, wx.sun))  # (a weather icon in the weather's real colour)
    out.append(words_of("pocket-wx-rain", 0, 0, wx.rain))
    out.append(words_of("pocket-wx-cloud", 0, 0, wx.cloud))
    out.append(words_of("pocket-lock", 13, 600, p.ink2))
    var tabs = role("tabbar", p.page, -1, -1, -1)  # (the phone's bar: the stage's own colour under a hairline, so it runs into the home indicator's strip)
    tabs.line_top = p.line
    out.append(tabs^)
    return out^


def gitaway_look(p: Palette) -> Look:
    """omxqua's look (its controls and the press spring: GTK's and the web's control rules come from it) in Inter on a
    phone's scale (body 16, caption 13.5, headline 18, title 30: DESIGN.md's phone sizes a step tighter), 44 pt pill
    controls, 14 pt fields, then the pocket roles."""
    var look = omxqua_look(p)
    look.type = TypeScale(FONT, FONT_MONO, 16, 13.5, 18, 30, 12, True, 1.35, 1.1, 1.25, 1.35, 1, 2)
    look.controls.control_h = TARGET
    look.controls.button_radius = R_PILL
    look.controls.field_radius = 14
    look.controls.button_font = 15
    look.controls.button_weight = 600
    look.surfaces += pocket_roles(p)
    return look^


def pocket_gtk(p: Palette, cls: String) -> String:
    """GTK: a Card() as GitAway's card, and the buttons wearing a pocket role over omxqua's own button rules (their
    selectors are stronger than a role's: button.flat, button.image-button)."""
    var w = "window." + cls + " "
    var out = w + ".mui-card { background-color: " + hex_of(p.card) + "; border-radius: " + px(R_CARD) + "; box-shadow: " + shadow_css(sh1(p.dark)) + "; }\n"
    for s in pocket_roles(p):
        if s.role == "pocket-pill" or s.role == "pocket-pill-on" or s.role == "pocket-btn" or s.role == "pocket-cta" or s.role == "pocket-check" or s.role == "pocket-check-on" or s.role == "pocket-link" or s.role == "pocket-icon":
            var sel = w + "button.mui-tag-" + s.role + ", " + w + "button.flat.mui-tag-" + s.role + ", " + w + "button.image-button.mui-tag-" + s.role + ", " + w + "button.text-button.mui-tag-" + s.role
            out += (sel + " { background: " + (css_color(s.fill) if s.fill != 0 else String("transparent")) + "; border-radius: " + px(min(s.radius_top, 999)) + "; min-height: "
                    + px(s.min_height) + "; padding: 0 " + px(s.pad_x) + "; box-shadow: " + shadow_css(s.shadows) + "; }\n")
            if s.role == "pocket-icon":  # (round: as wide as it is high)
                out += sel + " { min-width: " + px(s.min_height) + "; padding: 0; }\n"
            out += w + "button.mui-tag-" + s.role + " label, " + w + "button.mui-tag-" + s.role + " image { color: " + css_color(s.ink) + "; font-size: " + px(Int(s.font_size)) + "; font-weight: " + String(s.font_weight) + "; }\n"
    out += w + "button.mui-tag-pocket-check-on image { color: " + hex_of(p.good) + "; } " + w + "button.mui-tag-pocket-check image { color: " + hex_of(p.ink3) + "; }\n"
    var wx = gitaway_weather(p.dark)
    out += w + ".mui-tag-pocket-wx-sun image { color: " + hex_of(wx.sun) + "; } " + w + ".mui-tag-pocket-wx-rain image { color: " + hex_of(wx.rain) + "; } " + w + ".mui-tag-pocket-wx-cloud image { color: " + hex_of(wx.cloud) + "; }\n"
    out += w + ".mui-tag-pocket-pass image { color: " + hex_of(pass_quiet(p.dark)) + "; }\n"
    return out


def pocket_web(p: Palette, cls: String) -> String:
    """The web: the same as GTK's (a Card(), buttons wearing pocket roles over the skins' button rules)."""
    var b = "body." + cls + " "
    var out = b + ".card { background: " + hex_of(p.card) + "; border-radius: " + px(R_CARD) + "; box-shadow: " + shadow_css(sh1(p.dark)) + "; border: 0; }\n"
    for s in pocket_roles(p):
        if s.role == "pocket-pill" or s.role == "pocket-pill-on" or s.role == "pocket-btn" or s.role == "pocket-cta" or s.role == "pocket-check" or s.role == "pocket-check-on" or s.role == "pocket-link" or s.role == "pocket-icon":
            var sel = b + "button[data-tag=" + s.role + "], " + b + "button.subtle[data-tag=" + s.role + "], " + b + "button.prominent[data-tag=" + s.role + "]"
            out += (sel + " { background: " + (css_color(s.fill) if s.fill != 0 else String("transparent")) + "; border-radius: " + px(min(s.radius_top, 999)) + "; min-height: "
                    + px(s.min_height) + "; padding: 0 " + px(s.pad_x) + "; box-shadow: " + shadow_css(s.shadows) + "; border: 0; color: " + css_color(s.ink)
                    + "; font-size: " + px(Int(s.font_size)) + "; font-weight: " + String(s.font_weight) + "; }\n")
    out += b + "button[data-tag=pocket-check], " + b + "button[data-tag=pocket-check-on] { justify-content: flex-start; }\n"
    out += b + "button[data-tag=pocket-icon] { width: 44px; min-width: 44px; padding: 0; justify-content: center; }\n"
    out += b + "button[data-tag=pocket-check-on] svg { color: " + hex_of(p.good) + "; } " + b + "button[data-tag=pocket-check] svg { color: " + hex_of(p.ink3) + "; }\n"
    out += b + "button[data-tag=pocket-link] { justify-content: flex-start; text-align: left; }\n"
    var wx = gitaway_weather(p.dark)
    out += b + "[data-tag=pocket-wx-sun] svg { color: " + hex_of(wx.sun) + "; } " + b + "[data-tag=pocket-wx-rain] svg { color: " + hex_of(wx.rain) + "; } " + b + "[data-tag=pocket-wx-cloud] svg { color: " + hex_of(wx.cloud) + "; }\n"
    out += b + "[data-tag=pocket-pass] .icon, " + b + "[data-tag=pocket-pass] svg { color: " + hex_of(pass_quiet(p.dark)) + "; }\n"
    return out


def gitaway_v2(dark: Bool = False) -> Theme:
    """GitAway's V2 Stage, light or slate night. Ids gitaway-v2 / gitaway-v2-dark (a style sheet is re-sent when its id
    changes); both carry the classes `skin omxqua gitaway-v2`."""
    var pal = gitaway_palette(dark)
    var look = gitaway_look(pal)
    var id = String("gitaway-v2-dark") if dark else String("gitaway-v2")
    var classes = "skin omxqua gitaway-v2" + (" gitaway-v2-dark" if dark else "")
    return Theme(id, classes, pal.copy(), skin_css(pal, id) + omxqua_gtk(pal, look, id) + pocket_gtk(pal, id),
                 String(SKIN_WEB) + omxqua_web(pal, look, id) + pocket_web(pal, id), pal.ink2, pal.accent_ink, True, look^)
