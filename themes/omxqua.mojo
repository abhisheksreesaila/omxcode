# omxqua as a mojoui theme (goal 33 M3, D-330): the owner's design language as the original console wears it
# (~/Projects/mxstudio/mxconsole/console/omxqua/src/tokens.css: `oq-root oq-family-dev oq-light|oq-night`, the
# Developer family, "Graphite"). Material texture: opaque tonal surfaces, one soft shadow, no glass, blur or
# gradients; Liquid motion: a press shrinks to 0.96 and springs back. Geist for words, Geist Mono for figures, one ink
# accent. Every value below is a token from tokens.css (named beside it); the Look carries them to every host.
#
#   def theme(self) -> Theme: return omxqua()            (omxqua(True) at night; follow App.appearance like the console)

from mojoui.canvas import rgba
from mojoui.text import REGULAR, MEDIUM
from mojoui.theme import (
    Palette, Theme, hx, mix, hex_of, contrast_ratio,
    theme_cache_get, theme_cache_copy, theme_cache_put,
    THEME_OMXQUA_LIGHT, THEME_OMXQUA_DARK, THEME_COUNTER_LIGHT, THEME_COUNTER_DARK,
)
from mojoui.accents import accent_values, accent_colour, swatch_role, SWATCH_ROLE, SWATCH_SIDE
from mojoui.theme import Look, Surface, Shadow, TypeScale, Controls, Segments, Motion, solid, band, words, chip, slot
from mojoui.look import css_color, surface_rule, px, fpx, line_px
from themes.skins import skin_css, SKIN_WEB
from mojoui.markdown import markdown_roles
from mojoui.timeline import timeline_roles
from mojoui.logview import logpane_roles
from themes.omxqua_kit import kit_roles
from mojoui.stagetv import TVLook

# ---- tokens.css, the root (both modes) and the Developer family ----
comptime FONT = "Geist"  # --oq-font
comptime FONT_MONO = "Geist Mono"  # --oq-font-mono
comptime TEXT = 14.0  # the console's body (blades.css: body 14px; --oq-text 13.5 is the family's, the console sets 14)
comptime TITLE = 28.0  # --oq-title
comptime LINE = 1.45  # the console's body line height (blades.css: body 14px/1.45)
comptime RADIUS_XS = 4  # --oq-radius-xs: badges and tags
comptime RADIUS_IN = 10  # --oq-radius-in: inputs
comptime RADIUS_CARD = 12  # --oq-radius-card (.oq-family-dev)
comptime RADIUS_FULL = 999  # --oq-radius-full: pills = tappable
comptime TARGET = 34  # --oq-target (.oq-family-dev)
comptime PRESS_SCALE = 0.96  # --oq-press-scale
comptime SPRING_FAST_MS = 300  # --oq-spring-fast-dur
comptime SPRING_FAST = "linear(0, 0.02, 0.071, 0.142, 0.226, 0.316, 0.407, 0.494, 0.577, 0.653, 0.72, 0.78, 0.831, 0.875, 0.911, 0.94, 0.964, 0.983, 0.997, 1.007, 1.014, 1.019, 1.021, 1.023, 1.023, 1.022, 1.02, 1.018, 1.017, 1.014, 1.012, 1.01, 1.009, 1.007, 1.006, 1.004, 1.003, 1.002, 1.002, 1.001, 1)"  # --oq-spring-fast (k380 c30)
comptime EASE_IN = "cubic-bezier(0.2, 0, 0, 1)"  # --oq-ease-in (decelerate: arriving): GTK's stand-in for the spring


def alpha(a: Float64) -> Int:
    """A token's alpha (.045) as the byte a colour carries."""
    return Int(a * 255 + 0.5)


def state(dark: Bool, a: Float64) -> UInt32:
    """omxqua's state layer: rgb(var(--oq-state) / a) (.08 hover, .12 press, .16 selected)."""
    return rgba(237, 237, 239, alpha(a)) if dark else rgba(11, 11, 13, alpha(a))


def omxqua_palette(dark: Bool = False) -> Palette:
    """The Developer family's colours (.oq-family-dev.oq-light / .oq-night). omxqua's inks: ink, ink-2 (the quiet text) and
    ink-faint (ink3: the console's --faint, its faintest words: group heads, counts, hints); line-2 is the quiet hairline (gridlines, row rules), line the strong one (fields, badges, headers)."""
    var p: Palette
    if dark:
        p = Palette(True, hx("#0b0b0d"), hx("#151518"), hx("#1d1d21"), hx("#ededef"), hx("#a9a9b1"), hx("#3a3a40"),
                    hx("#202025"), hx("#2a2a30"), hx("#ededef"), hx("#0b0b0d"), mix(hx("#151518"), hx("#ededef"), 0.40), mix(hx("#151518"), hx("#ededef"), 0.08),
                    hx("#8b7bff"), hx("#3ccf6e"), hx("#f2555a"), hx("#f5a524"), REGULAR, MEDIUM,
                    [hx("#8b7bff"), hx("#3aa0ff"), hx("#2bc3ad"), hx("#ff8a3d"), hx("#f2555a"), hx("#e0b400")], hx("#0b0b0d"), hx("#ededef"), hx("#202025"))
    else:
        p = Palette(False, hx("#eeeef1"), hx("#ffffff"), hx("#ffffff"), hx("#0b0b0d"), hx("#5b5b63"), hx("#c9c9cf"),
                    hx("#efeff2"), hx("#e3e3e8"), hx("#0b0b0d"), hx("#ffffff"), mix(hx("#ffffff"), hx("#0b0b0d"), 0.40), mix(hx("#ffffff"), hx("#0b0b0d"), 0.08),
                    hx("#6d5cf0"), hx("#137036"), hx("#c01f25"), hx("#8f5400"), REGULAR, MEDIUM,
                    [hx("#6d5cf0"), hx("#0a7fe0"), hx("#0f9483"), hx("#e0661a"), hx("#d42a2f"), hx("#a88400")], hx("#eeeef1"), hx("#0b0b0d"), hx("#efeff2"))
    return p^


def surface_2(p: Palette) -> UInt32:
    """--oq-surface-2: islands, the chosen segment, a tonal button (the palette's raised)."""
    return p.raised


def shadow_1(dark: Bool) -> List[Shadow]:
    """--oq-shadow-1: the one soft shadow every card and pill wears."""
    if dark:
        return [Shadow(1, 0, 0, rgba(255, 255, 255, alpha(0.035)), True), Shadow(1, 2, 0, rgba(0, 0, 0, alpha(0.5)), False)]
    return [Shadow(1, 2, 0, rgba(20, 16, 10, alpha(0.06)), False), Shadow(0, 0, 1, rgba(20, 16, 10, alpha(0.045)), False)]


def shadow_2(dark: Bool) -> List[Shadow]:
    """--oq-shadow-2: the same scale one step up (a filled button under the pointer, an open menu)."""
    if dark:
        return [Shadow(1, 0, 0, rgba(255, 255, 255, alpha(0.04)), True), Shadow(6, 18, 0, rgba(0, 0, 0, alpha(0.45)), False)]
    return [Shadow(6, 18, 0, rgba(20, 16, 10, alpha(0.10)), False), Shadow(0, 0, 1, rgba(20, 16, 10, alpha(0.05)), False)]


def shadow_3(dark: Bool) -> List[Shadow]:
    """--oq-shadow-3: what floats (menus, popovers, dialogs, toasts)."""
    if dark:
        return [Shadow(1, 0, 0, rgba(255, 255, 255, alpha(0.05)), True), Shadow(18, 48, 0, rgba(0, 0, 0, alpha(0.6)), False)]
    return [Shadow(18, 48, 0, rgba(20, 16, 10, alpha(0.18)), False), Shadow(0, 0, 1, rgba(20, 16, 10, alpha(0.06)), False)]


def shadow_css(shadows: List[Shadow]) -> String:
    """A shadow list as CSS (the same writing mojoui.look uses: GTK and the web read it alike)."""
    var out = String("")
    for sh in shadows:
        out += (", " if out != "" else "") + ("inset " if sh.inset else "") + "0 " + px(sh.y) + " " + px(sh.blur) + (" " + px(sh.spread) if sh.spread != 0 else "") + " " + css_color(sh.color)
    return out if out != "" else String("none")


def card(var s: Surface, fill: UInt32, dark: Bool) -> Surface:
    """A solid() surface as an omxqua card: opaque `fill`, card corners, shadow-1 (.card)."""
    s.fill = fill
    s.radius_top, s.radius_bottom = RADIUS_CARD, RADIUS_CARD
    s.shadows = shadow_1(dark)
    return s^


def card_box(p: Palette) -> Surface:
    """A Card()'s own box (no role: every Card, the console's blades): the framework's writer turns it into a rule."""
    var name = String("card")
    return card(solid(name, RADIUS_CARD, -1, -1, -1), p.card, p.dark)


def box(role: String, fill: UInt32, radius: Int, pad_v: Int, pad_h: Int) -> Surface:
    """A plain box for a role: a fill (0: none), corners (-1: the component's), padding (-1: the component's)."""
    return Surface(role, fill, radius, radius, -1, -1, -1, pad_v, pad_h, pad_v, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)


def tint(c: UInt32, a: Float64) -> UInt32:
    """`c` at alpha `a` (color-mix(in srgb, c a%, transparent))."""
    return (c & 0xFFFFFF) | (UInt32(alpha(a)) << 24)


comptime CODE = 0xFF0D0B0B  # --code: #0b0b0d in every mode (blades.css: the dark pane stays dark, like a terminal)
comptime CODE_TEXT = 0xFFE7E4E4  # --code-text: #e4e4e7


def console_surfaces(p: Palette) -> List[Surface]:
    """The console's pieces (goal 33 M4), from the original's CSS: omxqua's .tbl, .tag chips with a hue, .badge and
    .acc, the .count pill, .ox-code with its copy button, the Logs pane, the breadcrumb trail, an armed Confirm, .skel."""
    var dark = p.dark
    var out = List[Surface]()
    # .tbl th: 500 11px mono, ink-2, uppercase (the component writes capitals), .06em, 8px 16px, a line under
    var head = box("table-head", 0, -1, 8, 16)
    head.line_bottom, head.font, head.font_size, head.font_weight, head.ink, head.tracking = p.line_strong, FONT_MONO, 11, 500, p.ink2, 0.66
    head.line_height = -1
    out.append(head^)
    # .tbl td: 10px 16px, a line-2 rule under each row, .92em of the body
    var cell = box("table-cell", 0, -1, 10, 16)
    cell.line_bottom, cell.font_size = p.line, 12.88
    var picked = cell.copy()  # (.cx-tbl tr.sel td: the accent at 7 %)
    picked.role, picked.fill = "table-selected", mix(p.card, p.accent, 0.07)
    out.append(cell^)
    out.append(picked^)
    var dense_head = box("table-dense-head", 0, -1, 8, 10)  # (a dense table, the console's model list: .b-home .tbl th 8px 10px, td 12px 10px)
    dense_head.line_bottom = p.line_strong
    out.append(dense_head^)
    var dense_cell = box("table-dense-cell", 0, -1, 12, 10)
    dense_cell.line_bottom = p.line
    out.append(dense_cell^)
    var cut = box("table-cut", 0, -1, -1, -1)  # (.b-home .tbl td: max-width 260; .cx-tbl td.nm 220)
    cut.width = 260
    out.append(cut.copy())
    cut.role, cut.width = "table-cut-name", 220
    out.append(cut.copy())
    cut.role, cut.width = "table-cut-compact", 260  # (≤ 760: the name 190)
    out.append(cut.copy())
    cut.role, cut.width = "table-cut-name-compact", 140  # (library.css ≤ 760: .b-home .cx-tbl td.nm 140)
    out.append(cut.copy())
    cut.role, cut.width = "table-tick", 30  # (.cx-tbl .ck: 30, 46 on a phone; its box wins when wider)
    out.append(cut.copy())
    cut.role, cut.width = "table-tick-compact", 46
    out.append(cut^)
    # a tick box with no words, as the web draws it (label.toggle.check input: 18, 5 corners, a 1.5 ink-2 ring; in a
    # table library.css .cb: 22, 7 corners, a 1.5 line; ticked: the accent); hosts that draw their own read these (D-510)
    var tick_box = box("tick-box", 0, 5, -1, -1)
    tick_box.width, tick_box.height, tick_box.outline, tick_box.outline_w = 18, 18, p.ink2, 1
    out.append(tick_box^)
    var table_tick_box = box("tick-box-table", 0, 7, -1, -1)
    table_tick_box.width, table_tick_box.height, table_tick_box.outline, table_tick_box.outline_w = 22, 22, p.line_strong, 1
    out.append(table_tick_box.copy())
    table_tick_box.role, table_tick_box.width, table_tick_box.height = "tick-box-table-compact", 26, 26
    out.append(table_tick_box^)
    var snug = box("table-dense-snug", 0, -1, 8, 10)  # (.b-home .tbl td.nm: 8px 10px)
    snug.line_bottom = p.line
    out.append(snug^)
    var ch = box("table-dense-compact-head", 0, -1, 8, 6)  # (≤ 760 .b-home .tbl th, td: 6px at the sides)
    ch.line_bottom = p.line_strong
    out.append(ch^)
    var cc = box("table-dense-compact-cell", 0, -1, 12, 6)
    cc.line_bottom = p.line
    out.append(cc^)
    var cs = box("table-dense-compact-snug", 0, -1, 8, 6)
    cs.line_bottom = p.line
    out.append(cs^)
    var num = words("table-num", 0, 0, 0)  # (.tbl .num: figures in the mono)
    num.font = FONT_MONO
    out.append(num^)
    # .tag: a quiet pill (500 11.5px, 3px 9px, the state layer at .06, ink-2); .tag.k: its hue on a 13 % tint of it
    var quiet = chip("chip", state(dark, 0.06), 0, 11.5, p.ink2, RADIUS_FULL, 3, 9)
    quiet.font_weight, quiet.line_height = 500, -1
    out.append(quiet^)
    var hues: List[String] = ["chip-1", "chip-2", "chip-3", "chip-4", "chip-5", "chip-6", "chip-8"]
    var chip_inks: List[UInt32] = [p.data(0), p.data(1), p.data(2), p.data(3), p.data(4), p.data(5), p.warn]
    for k in range(7):
        var c = chip(hues[k], tint(chip_inks[k], 0.13), 0, 11.5, chip_inks[k], RADIUS_FULL, 3, 9)
        c.font_weight, c.line_height = 500, -1
        out.append(c^)
    # .badge / .acc: 500 11px/1 mono, 4px 6px inside a 1px line (drawn inside: 5px 7px), radius-xs, surface-1, a tone
    var tones: List[String] = ["badge", "badge-ok", "badge-warn", "badge-bad"]
    var inks: List[UInt32] = [p.ink2, p.good, p.warn, p.bad]
    var dots: List[String] = ["dot", "dot-ok", "dot-warn", "dot-bad"]
    for k in range(4):
        var b = chip(tones[k], p.card, p.line_strong, 11, inks[k], RADIUS_XS, 5, 7)
        b.font, b.font_weight, b.line_height, b.one_line = FONT_MONO, 500, 11, True  # (.badge: nowrap)
        out.append(b^)
        out.append(box(dots[k], inks[k], 3, -1, -1))  # (.badge i: a 6px dot in the badge's colour)
    # .bh .count: 500 11px mono, ink-2, the state layer at .05, a pill, 2px 8px
    var pill = chip("pill", state(dark, 0.05), 0, 11, p.ink2, RADIUS_FULL, 2, 8)
    pill.font, pill.font_weight, pill.line_height, pill.tracking = FONT_MONO, 500, -1, -0.34  # (it sits in .bh .t: the title's -.02em of 17px)
    out.append(pill^)
    # .ox-code: --code, 12 corners, 14px 16px, 12px/1.65 mono in --code-text; its button white at .1, a small pill
    var code = box("code-block", CODE, 12, 14, 16)
    code.font, code.font_size, code.line_height, code.ink = FONT_MONO, 12, 19.8, CODE_TEXT
    out.append(code^)
    var copy = box("code-copy", rgba(255, 255, 255, alpha(0.1)), RADIUS_FULL, 0, 12)
    copy.font_size, copy.font_weight, copy.ink = 12.32, 550, CODE_TEXT
    out.append(copy^)
    # .lg-pane: --code, 11.5px/1.6 mono in --code-text, 10px 16px, the card's corners on top
    var log = box("log", CODE, -1, 10, 16)
    log.radius_top, log.radius_bottom = RADIUS_CARD, 0
    log.font, log.font_size, log.line_height, log.ink = FONT_MONO, 11.5, 18.4, CODE_TEXT
    out.append(log^)
    # .crumbs a: 550 13.5px ink-2, 4px 6px, 6 corners; .here: 600 13.5px ink (.mono: 13px Geist Mono)
    var crumb = box("crumb", 0, 6, 4, 6)
    crumb.font_size, crumb.font_weight, crumb.ink, crumb.line_height = 13.5, 550, p.ink2, -1
    out.append(crumb^)
    var here = box("crumb-here", 0, -1, 4, 6)
    here.font_size, here.font_weight, here.ink, here.line_height = 13.5, 600, p.ink, -1
    var here_mono = here.copy()
    here_mono.role, here_mono.font, here_mono.font_size = "crumb-here-mono", FONT_MONO, 13
    var here_c = here.copy()  # (≤ 760: the here alone, 15px)
    here_c.role, here_c.font_size = "crumb-here-compact", 15
    var here_cm = here_mono.copy()
    here_cm.role, here_cm.font_size = "crumb-here-compact-mono", 13  # (.crumbs .here.mono wins over the phone's 15)
    out.append(here^)
    out.append(here_mono^)
    out.append(here_c^)
    out.append(here_cm^)
    # .btn.danger.armed: the bad colour at 14 % behind it, 650, its ring kept
    var armed = chip("confirm-armed", mix(p.card, p.bad, 0.14), mix(p.card, p.bad, 0.40), 0, p.bad, RADIUS_FULL, -1, -1)
    armed.font_weight = 650
    out.append(armed^)
    # .skel: 12 high (the component's), 6 corners, line-2 (its shimmer is the sheets' own: keyframes)
    out.append(box("skeleton", p.line, 6, -1, -1))
    return out^


def omxqua_look(p: Palette) -> Look:
    """omxqua's shapes as values: Geist on the console's scale, 34 pt pill controls, 10 pt fields, 12 pt cards with
    shadow-1, mono labels, the seg2 segmented control and the press spring."""
    var dark = p.dark
    var status = band("status-bar", p.page, p.line, 0)  # (.src: a mono source line over a line-2 rule)
    status.font, status.font_size, status.ink = FONT_MONO, 11.5, p.ink2
    var bar = band("menubar", p.page, 0, 0)  # (.bar: the top bar sits on the canvas, 60 high, 14 in from the sides)
    bar.min_height, bar.pad_top, bar.pad_x, bar.pad_bottom = 60, 0, 14, 0
    var section = words("section-title", 11, 500, p.ink2, 0.66)  # (.tbl th, .menu .lab: 500 11px mono, .06em)
    section.font = FONT_MONO
    var value = words("kpi-value", 25.9, 600, p.ink, -0.91)  # (.stats b: 1.85em of 14, 600, -.035em, line-height 1.15)
    value.line_height = 29.8
    var fact = words("kpi-fact", 11.5, 0, p.ink2)  # (.stats span: 11.5px mono)
    fact.font = FONT_MONO
    var note = chip("kpi-note", p.card, p.line_strong, 11, p.ink2, RADIUS_XS, 4, 6)  # (.badge: 500 11px mono, 4px 6px, radius-xs, a line)
    note.font, note.font_weight = FONT_MONO, 500
    var surfaces: List[Surface] = [card(solid("tile", RADIUS_CARD, -1, -1, -1), p.card, dark), card(solid("table", RADIUS_CARD, -1, -1, -1), p.card, dark),
                                   card(solid("stat-card", RADIUS_CARD, -1, -1, -1), p.card, dark), card(solid("inspector", RADIUS_CARD, -1, -1, -1), p.card, dark),
                                   card(solid("toolbar", RADIUS_CARD, -1, -1, -1), surface_2(p), dark), status^, bar^, section^, value^, fact^,
                                   note^, slot("add-tile", p.line_strong, RADIUS_CARD, 120, p.ink2)]
    surfaces += kit_roles(p, FONT_MONO, shadow_1(dark), hx("#3ccf6e"))  # (mojoui's page components in the console's measures:
    # themes/omxqua_kit.mojo; first, so a leaf role inside a container has the last word; --oq-beacon-accent)
    surfaces += console_surfaces(p)
    surfaces += markdown_roles(p, FONT_MONO)  # (a notebook's markdown: blade-notebook.css's .nb-md)
    surfaces += timeline_roles(p, FONT_MONO)  # (Add a model's stages: blade-add.css's .stg)
    surfaces += logpane_roles(p, FONT_MONO, CODE, CODE_TEXT, RADIUS_CARD)  # (Add a model's live log: blade-add.css .sr)
    return Look(TypeScale(FONT, FONT_MONO, TEXT, 12.5, 14.28, TITLE, 11, False, LINE, 1.1, 1.3, 1.4, 1, 2),
                Controls(0, 0, 0, 11, 0, 0, 0, 12, TARGET, RADIUS_FULL, 16, RADIUS_FULL, RADIUS_IN, TARGET, 16, 12, TEXT * 0.95, 550, -1, -1, 0), surfaces^,  # (a Divider: no room on any host, as omxqua's web hr { margin: 0 }, D-490)
                Segments(p.page, RADIUS_FULL, 3, p.line_strong, TARGET - 8, 14, RADIUS_FULL, 12.6, 500, p.ink2, surface_2(p), p.ink, 500, True),  # (.seg2)
                Motion(PRESS_SCALE, SPRING_FAST_MS, String(SPRING_FAST), String(EASE_IN)), [2, 4, 8, 12, 16, 20, 24])  # (the spacing scale: SPACE_XXS … SPACE_XXL, --oq-space on the console's compact steps)


def fonts_web() -> String:
    """The app's own Geist and Geist Mono (SIL OFL, mojoui/hosts/static/fonts, D-155), one variable file each."""
    return ("@font-face { font-family: \"Geist\"; font-weight: 100 900; font-display: block; src: url(/static/fonts/Geist-Variable.ttf) format(\"truetype\"); }\n"
            + "@font-face { font-family: \"Geist Mono\"; font-weight: 100 900; font-display: block; src: url(/static/fonts/GeistMono-Variable.ttf) format(\"truetype\"); }\n")


def omxqua_web(p: Palette, look: Look, cls: String) -> String:
    """The web's rules beyond the Look's own (on top of the skins' base): the body's type, the controls (.btn, .input,
    .switch, .check, .seg2, .prog, .card), every value from the look and the palette."""
    var b = "body." + cls + " "
    var dark = p.dark
    var s0 = hex_of(p.page)
    var s1 = hex_of(p.card)
    var s2 = hex_of(surface_2(p))
    var ink = hex_of(p.ink)
    var ink2 = hex_of(p.ink2)
    var line = hex_of(p.line_strong)
    var line2 = hex_of(p.line)
    var accent = hex_of(p.accent)
    var on = hex_of(p.accent_ink)
    var sh1 = shadow_css(shadow_1(dark))
    var sh2 = shadow_css(shadow_2(dark))
    var sh3 = shadow_css(shadow_3(dark))
    var hover = css_color(state(dark, 0.08))
    var ring = hex_of(mix(p.card, p.accent, 0.22))
    var t = look.type.copy()
    var c = look.controls.copy()
    var g = look.segments.copy()
    var cardbox = card_box(p)
    return (
        fonts_web()
        + "body." + cls + " { background: " + s0 + "; color: " + ink + "; font: " + fpx(t.body) + "/1.45 \"" + t.family + "\", system-ui, sans-serif; -webkit-font-smoothing: antialiased; }\n"
        + b + ".num, " + b + ".mono, " + b + "[data-tag=formula-bar] input[type=text], " + b + ".mi .mi-key { font-family: \"" + t.mono + "\", ui-monospace, monospace; }\n"
        + b + ".text { color: " + hex_of(t.ink_of(p, False)) + "; }\n"
        + b + ".text.title { font-size: " + fpx(t.title) + "; line-height: " + String(t.title_line) + "; font-weight: 650; letter-spacing: -0.035em; color: " + ink + "; }\n"
        + b + ".text.headline { font-size: " + fpx(t.headline) + "; line-height: " + String(t.headline_line) + "; font-weight: 600; letter-spacing: -0.01em; color: " + ink + "; }\n"
        + b + ".text.caption { font-size: " + fpx(t.caption) + "; line-height: " + String(t.caption_line) + "; color: " + hex_of(t.ink_of(p, True)) + "; }\n"
        + b + ".text.tone-accent { color: " + accent + "; } " + b + ".text.tone-good { color: " + hex_of(p.good) + "; } " + b + ".text.tone-warn { color: " + hex_of(p.warn) + "; }\n"
        + b + ".text.tone-strong { color: " + ink + "; font-weight: 600; }\n"
        # cards: surface-1, card corners, shadow-1 (the framework's writer, from the same Surface the look's roles use)
        + b + ".vstack.card { " + surface_rule(cardbox, True) + "}\n"
        + b + ".vstack.card.warn { background: " + hex_of(mix(p.card, p.warn, 0.08)) + "; } " + b + ".vstack.card.good { background: " + hex_of(mix(p.card, p.good, 0.08)) + "; }\n"
        # buttons (.btn): pills a target high; tonal by default, the accent filled for the loud one, text for the quiet one
        + b + "button { height: " + px(c.control_h) + "; padding: 0 " + px(c.button_pad) + "; font-weight: 400; font-size: 1em; border: 0; color: " + ink + "; background: " + css_color(state(dark, 0.06)) + "; box-shadow: none; }\n"
        + b + "button:hover { filter: none; background-image: linear-gradient(" + hover + ", " + hover + "); }\n"
        + b + "button.with-icon { gap: 8px; } " + b + ".icon svg, " + b + "button svg { stroke-width: 1.6px; }\n"  # (.btn's 8 between icon and word; icons.js draws 1.6 wide)
        + b + "hr { margin: 0; }\n"
        + b + "button:focus-visible, " + b + "input:focus-visible { outline: 2px solid " + accent + "; outline-offset: 2px; }\n"
        + b + "button.prominent { background: " + accent + "; color: " + on + "; box-shadow: none; font-weight: 400; }\n"
        + b + "button.prominent:hover { background: " + accent + "; background-image: none; }\n"
        + b + "button.subtle { background: transparent; box-shadow: none; color: " + ink2 + "; }\n"
        + b + "button.destructive { background: transparent; color: " + hex_of(p.bad) + "; box-shadow: inset 0 0 0 1px " + hex_of(mix(p.card, p.bad, 0.40)) + "; }\n"
        + b + "button.icon-only { width: " + px(c.icon) + "; min-width: " + px(c.icon) + "; padding: 0; justify-content: center; border-radius: " + px(c.icon_radius) + "; }\n"
        + b + "button[disabled] { opacity: 0.45; pointer-events: none; }\n"
        # fields (.input): a line, field corners, the accent and a soft ring on focus
        + b + "input[type=text], " + b + "input[type=date], " + b + "select, " + b + "textarea { border: 1px solid " + line + "; background: " + s1 + "; color: " + ink
        + "; padding: 0 " + px(c.field_pad) + "; font: inherit; transition: box-shadow 150ms, border-color 150ms; }\n"
        + b + "input[type=text], " + b + "input[type=date], " + b + "select { height: " + px(c.control_h) + "; }\n"
        + b + "input[type=text]:focus, " + b + "textarea:focus, " + b + "select:focus { outline: none; border-color: " + accent + "; box-shadow: 0 0 0 3px " + ring + "; }\n"
        + b + "input::placeholder { color: " + ink2 + "; }\n"
        # toggles (.switch, .check): a 40 × 24 track with a white knob; an 18 pt box with 5 pt corners
        + b + "label.toggle { gap: 10px; font-size: 0.92em; }\n"
        + b + "label.toggle:not(.check) input { appearance: none; -webkit-appearance: none; width: 40px; height: 24px; margin: 0; border-radius: 999px; background: " + line
        + "; position: relative; flex: none; transition: background 200ms; cursor: pointer; }\n"
        + b + "label.toggle:not(.check) input::after { content: \"\"; position: absolute; left: 3px; top: 3px; width: 18px; height: 18px; border-radius: 9px; background: #ffffff;"
        + " box-shadow: 0 1px 2px rgba(0,0,0,0.3); transition: transform " + String(look.motion.press_ms) + "ms " + look.motion.spring + "; }\n"
        + b + "label.toggle:not(.check) input:checked { background: " + accent + "; }\n"
        + b + "label.toggle:not(.check) input:checked::after { transform: translateX(16px); background: " + on + "; }\n"
        + b + "label.toggle.check input { appearance: none; -webkit-appearance: none; width: 18px; height: 18px; margin: 0; border-radius: 5px; box-shadow: inset 0 0 0 1.5px " + ink2
        + "; display: inline-grid; place-items: center; flex: none; cursor: pointer; }\n"
        + b + "label.toggle.check input:checked { background: " + accent + "; box-shadow: none; }\n"
        + b + "label.toggle.check input:checked::after { content: \"\"; width: 9px; height: 5px; border-left: 2px solid " + on + "; border-bottom: 2px solid " + on + "; transform: rotate(-45deg) translate(1px, -1px); }\n"
        + b + ".radio input { accent-color: " + accent + "; }\n"
        # a table's tick boxes (library.css .cb): 22 pt, 7 corners, a 1.5 pt line; ticked, the accent
        + b + "table.table label.toggle.check input { width: 22px; height: 22px; border-radius: 7px; box-shadow: none; border: 1.5px solid " + line + "; }\n"
        + b + "[data-tag=beacon] { position: relative; z-index: 5; }\n"
        + b + "[data-tag=link] { text-decoration: underline; text-underline-offset: 2px; } " + "\n"  # (the Beacon's shadow over the page below it: .bar's z-index)
        + b + "table.table label.toggle.check input:checked { background: " + accent + "; box-shadow: none; }\n"
        + b + "table.table.compact label.toggle.check input { width: 26px; height: 26px; }\n"  # (≤ 760 .cb: 26)
        # the segmented control (.seg2): a surface-0 track ringed by a line, the chosen one surface-2 with shadow-1
        + b + ".segmented, " + b + ".tabs { background: " + hex_of(g.track) + "; box-shadow: inset 0 0 0 1px " + hex_of(g.ring) + "; border: 0; border-radius: " + px(g.track_radius)
        + "; padding: " + px(g.track_pad) + "; gap: 0; overflow: visible; }\n"
        + b + ".segmented span, " + b + ".tabs span { min-height: " + px(g.h) + "; padding: 0 " + px(g.pad) + "; border-radius: " + px(g.radius) + "; font-size: " + fpx(g.font_size)
        + "; font-weight: " + String(g.weight) + "; color: " + hex_of(g.ink) + "; transition: color 200ms; }\n"
        + b + ".segmented input:checked + span, " + b + ".tabs input:checked + span { background: " + hex_of(g.on_fill) + "; color: " + hex_of(g.on_ink) + "; font-weight: " + String(g.on_weight)
        + "; box-shadow: " + (sh1 if g.on_shadow else String("none")) + "; }\n"
        # progress (.prog): 8 high, a line track, the accent
        + b + "progress { appearance: none; -webkit-appearance: none; height: 8px; border: 0; border-radius: 4px; background: " + line + "; overflow: hidden; }\n"
        + b + "progress::-webkit-progress-bar { background: " + line + "; border-radius: 4px; } " + b + "progress::-webkit-progress-value { background: " + accent + "; border-radius: 4px; }\n"
        + b + "hr { border-top-color: " + line2 + "; } " + b + ".hstack > hr { border-left-color: " + line2 + "; }\n"
        # what floats: surface-2 (menus) or -3 (dialogs, toasts), shadow-3, menu corners, 8 pt rows
        + b + ".menu > .menu-items, " + b + ".popover { background: " + s2 + "; color: " + ink + "; border-radius: 14px; padding: 6px; box-shadow: " + sh3 + "; }\n"
        + b + ".mi { border-radius: 8px; font-size: 0.93em; color: " + ink + "; } " + b + ".mi:hover:not([disabled]) { background: " + hover + "; }\n"
        + b + ".dialog { background: " + s2 + "; color: " + ink + "; border-radius: " + px(RADIUS_CARD + 4) + "; box-shadow: " + sh3 + "; }\n"
        + b + ".dialog-layer .scrim { background: rgba(0,0,0,0.42); }\n"
        + b + ".toast { background: " + s2 + "; color: " + ink + "; border-radius: 12px; box-shadow: " + sh3 + "; } " + b + ".toast .toast-close { color: " + ink2 + "; }\n"
        + b + ".menubar { background: " + s0 + "; } " + b + ".menu-title { color: " + ink2 + "; border-radius: 10px; }\n"
        + b + ".menu.open > .menu-title, " + b + ".menu-title:hover { background: " + hover + "; color: " + ink + "; }\n"
        + "@media (prefers-reduced-motion: reduce) { " + b + "*, " + b + "*::before, " + b + "*::after { transition-duration: 150ms !important; animation-duration: 150ms !important; } "
        + b + "button:active { transform: none; } }\n"        # the skeleton's shimmer (.skel: line-2 → line → line-2 sliding across in 1.6 s); still when motion is off
        # mojoui.fields.SearchField: the field inside the tonal box loses its own chrome (library.css .psearch input)
        + b + "[data-tag=search-box] input[type=text] { border: 0; background: transparent; box-shadow: none; height: 46px; padding: 1px 2px; font-size: 15px; font-weight: 500; }\n"
        + b + "[data-tag=search-box] input[type=text]:focus { box-shadow: none; } " + b + "[data-tag=search-box] input::placeholder { color: " + hex_of(p.ink3) + "; }\n"
        + b + "[data-tag=search-box] .field { flex: 1; }\n"
        + b + "[data-tag=outlined-field] input[type=text] { border: 0; background: transparent; box-shadow: none; height: 44px; min-height: 0; padding: 0; font-size: " + fpx(t.body) + "; }\n"
        + b + "[data-tag=outlined-field] input[type=text]:focus { box-shadow: none; } " + b + "[data-tag=outlined-field]:focus-within { box-shadow: inset 0 0 0 2px " + accent + "; }\n"
        + b + ".text[data-tag=page-title], " + b + ".text[data-tag=page-sub], " + b + ".text[data-tag=result-meta], " + b + "[data-tag=result-name], "
        + b + ".text[data-tag=crumb-here], " + b + ".text[data-tag=crumb-here-mono], " + b + ".text[data-tag=crumb-here-compact], " + b + ".text[data-tag=crumb-here-compact-mono], "
        + b + ".text[data-tag=sub-header-text] "
        + "{ white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0; max-width: 100%; }\n"  # (one line, cut with an ellipsis: .bh .t, .bh .s, .res .nm, .res .mt)
        + "body." + cls + " > #mojoui-root { min-width: 0; }\n"
        + b + "[data-tag=card-foot] { flex-wrap: nowrap; }\n"  # (.src: one row; its words wrap inside their own column)  # (the page is a grid item: a one-line text's full width mustn't widen it past the window)
        + b + "[data-tag=outlined-field] .field { flex: 1; } " + b + "[data-tag=outlined-field] input::placeholder { color: " + ink2 + "; }\n"
        + "@keyframes oq-skel { from { background-position: 100% 0; } to { background-position: -100% 0; } }\n"
        + b + "[data-tag=skeleton] { background-image: linear-gradient(90deg, " + line2 + ", " + line + ", " + line2 + "); background-size: 200% 100%; animation: oq-skel 1.6s linear infinite; }\n"
        + "@media (prefers-reduced-motion: reduce) { " + b + "[data-tag=skeleton] { animation: none; } }\n"
    )


def omxqua_gtk(p: Palette, look: Look, cls: String) -> String:
    """GTK's rules beyond the Look's own (on top of the skins' base): the same values on libadwaita's widgets."""
    var w = "window." + cls + " "
    var dark = p.dark
    var s0 = hex_of(p.page)
    var s1 = hex_of(p.card)
    var s2 = hex_of(surface_2(p))
    var ink = hex_of(p.ink)
    var ink2 = hex_of(p.ink2)
    var line = hex_of(p.line_strong)
    var line2 = hex_of(p.line)
    var accent = hex_of(p.accent)
    var on = hex_of(p.accent_ink)
    var sh1 = shadow_css(shadow_1(dark))
    var sh2 = shadow_css(shadow_2(dark))
    var sh3 = shadow_css(shadow_3(dark))
    var hover = css_color(state(dark, 0.08))
    var t = look.type.copy()
    var c = look.controls.copy()
    var g = look.segments.copy()
    return (
        ":root { --accent-bg-color: " + accent + "; --accent-color: " + accent + "; --accent-fg-color: " + on + "; }\n"
        + w + "{ background-color: " + s0 + "; color: " + ink + "; font-family: '" + t.family + "', sans-serif; font-size: " + fpx(t.body) + "; }\n"
        + w + "label { color: " + hex_of(t.ink_of(p, False)) + "; }\n"
        + w + "label.title-1 { font-size: " + fpx(t.title) + "; line-height: " + line_px(t.title * t.title_line) + "; font-weight: 650; letter-spacing: -0.98px; color: " + ink + "; }\n"
        + w + "label.title-4 { font-size: " + fpx(t.headline) + "; line-height: " + line_px(t.headline * t.headline_line) + "; font-weight: 600; letter-spacing: -0.14px; color: " + ink + "; }\n"
        + w + "label.caption { font-size: " + fpx(t.caption) + "; line-height: " + line_px(t.caption * t.caption_line) + "; color: " + hex_of(t.ink_of(p, True)) + "; }\n"
        + w + "label.mui-tone-accent { color: " + accent + "; } " + w + "label.mui-tone-good { color: " + hex_of(p.good) + "; } " + w + "label.mui-tone-warn { color: " + hex_of(p.warn) + "; }\n"
        + w + ".mui-card { " + surface_rule(card_box(p), False) + "}\n"
        + w + ".mui-card.mui-warn { background: " + hex_of(mix(p.card, p.warn, 0.08)) + "; } " + w + ".mui-card.mui-good { background: " + hex_of(mix(p.card, p.good, 0.08)) + "; }\n"
        + w + ".mui-board { background-color: " + s0 + "; }\n"
        + w + ".mui-tag-formula-bar entry { font-family: '" + t.mono + "', monospace; }\n"
        + w + "button { min-height: " + px(c.control_h) + "; padding: 0 " + px(c.button_pad) + "; font-weight: 550; border-radius: " + px(c.button_radius) + "; background: " + s2 + "; color: " + ink + "; box-shadow: " + sh1 + "; }\n"
        + w + "button:hover { background-image: linear-gradient(" + hover + ", " + hover + "); background-color: " + s2 + "; }\n"
        + w + "button.suggested-action { background: " + accent + "; color: " + on + "; box-shadow: " + sh1 + "; font-weight: 550; }\n"
        + w + "button.suggested-action:hover { background-image: none; background-color: " + accent + "; box-shadow: " + sh2 + "; }\n"
        + w + "button.suggested-action label { color: " + on + "; }\n"
        + w + "button.flat { background: transparent; box-shadow: none; color: " + ink2 + "; } " + w + "button.flat label { color: " + ink2 + "; }\n"
        + w + "button.destructive-action { background: transparent; color: " + hex_of(p.bad) + "; box-shadow: inset 0 0 0 1px " + hex_of(mix(p.card, p.bad, 0.40)) + "; }\n"
        + w + "button.image-button { min-width: " + px(c.icon) + "; padding: 0; border-radius: " + px(c.icon_radius) + "; }\n"
        + w + "entry, " + w + "textview, " + w + "dropdown > button { min-height: " + px(c.control_h) + "; border-radius: " + px(c.field_radius) + "; background: " + s1 + "; color: " + ink
        + "; box-shadow: inset 0 0 0 1px " + line + "; padding: 0 " + px(c.field_pad) + "; font-weight: 400; background-image: none; }\n"
        + w + "entry:focus-within { box-shadow: inset 0 0 0 1px " + accent + ", 0 0 0 3px " + hex_of(mix(p.card, p.accent, 0.22)) + "; outline: none; }\n"
        + w + "switch { min-width: 40px; min-height: 24px; border-radius: 999px; background: " + line + "; padding: 0; border: 0; }\n"
        + w + "switch:checked { background: " + accent + "; } " + w + "switch slider { min-width: 18px; min-height: 18px; margin: 3px; border-radius: 9px; background: #ffffff; box-shadow: 0 1px 2px rgba(0,0,0,0.3); }\n"
        + w + "switch:checked slider { background: " + on + "; }\n"
        + w + "checkbutton check { min-width: 18px; min-height: 18px; padding: 0; border-radius: 5px; border: 0; background: transparent; box-shadow: inset 0 0 0 1.5px " + ink2 + "; }\n"
        + w + "checkbutton check:checked { background: " + accent + "; box-shadow: none; color: " + on + "; }\n"
        # a table's tick boxes, as the web's (library.css .cb): 22 pt, 7 corners, a 1.5 pt line, the box alone (no padding:
        # Adwaita's checkbutton and check have 3 px each; the web's input is its 18 or 22 px alone)
        + w + "grid.mui-table checkbutton { padding: 0; min-height: 0; } " + w + "grid.mui-table checkbutton check { min-width: 22px; min-height: 22px; margin: 0; border-radius: 7px; box-shadow: inset 0 0 0 1.5px " + line + "; }\n"
        + w + "grid.mui-table checkbutton check:checked { box-shadow: none; } " + w + "grid.mui-table-compact checkbutton check { min-width: 26px; min-height: 26px; }\n"
        + w + "toggle-group { background: " + hex_of(g.track) + "; box-shadow: inset 0 0 0 1px " + hex_of(g.ring) + "; border-radius: " + px(g.track_radius) + "; padding: " + px(g.track_pad) + "; }\n"
        + w + "toggle-group > toggle { min-height: " + px(g.h) + "; padding: 0 " + px(g.pad) + "; border-radius: " + px(g.radius) + "; font-size: " + fpx(g.font_size) + "; font-weight: " + String(g.weight)
        + "; color: " + hex_of(g.ink) + "; background: transparent; box-shadow: none; }\n"
        + w + "toggle-group > toggle:checked { background: " + hex_of(g.on_fill) + "; color: " + hex_of(g.on_ink) + "; font-weight: " + String(g.on_weight) + "; box-shadow: " + sh1 + "; }\n"
        + w + "progressbar trough { min-height: 8px; border-radius: 4px; background: " + line + "; } " + w + "progressbar progress { min-height: 8px; border-radius: 4px; background: " + accent + "; }\n"
        + w + "progressbar.mui-tag-share-bar trough, " + w + "progressbar.mui-tag-share-bar progress, " + w + "progressbar.mui-tag-share-bar-mine trough, " + w + "progressbar.mui-tag-share-bar-mine progress { min-height: 12px; }\n"  # (a chart's bar, its role's 12)
        + w + "separator { background: " + line2 + "; }\n"
        + w + "popover > contents, " + w + "popover.menu > contents { background: " + s2 + "; color: " + ink + "; border-radius: 14px; box-shadow: " + sh3 + "; }\n"
        + "popover.mui-menu-popover button.mui-menu-item { border-radius: 8px; } popover.mui-menu-popover button.mui-menu-item:hover { background: " + hover + "; }\n"
        + w + ".mui-tag-search-box entry { background: transparent; box-shadow: none; min-height: 46px; padding: 0; font-size: 15px; }\n"
        + w + ".mui-tag-outlined-field entry { background: transparent; box-shadow: none; min-height: 44px; padding: 0; }\n"
        + "toast { background: " + s2 + "; color: " + ink + "; border-radius: 12px; font-family: '" + t.family + "', sans-serif; }\n"
        + "toast label, toast button { color: " + ink + "; }\n"        + "@keyframes mui-skel { from { background-position: 100% 0; } to { background-position: -100% 0; } }\n"
        + w + ".mui-tag-skeleton { background-image: linear-gradient(90deg, " + line2 + ", " + line + ", " + line2 + "); background-size: 200% 100%; animation: mui-skel 1.6s linear infinite; }\n"
    )


def omxqua(dark: Bool = False) -> Theme:
    """omxqua's Developer family, light or night. The id differs by mode (the web re-sends a style sheet only when its
    id or length changes); both carry the class `omxqua`."""
    var which = THEME_OMXQUA_DARK if dark else THEME_OMXQUA_LIGHT
    var cached = theme_cache_get(which)
    if cached != 0:
        return theme_cache_copy(cached)
    var pal = omxqua_palette(dark)
    var look = omxqua_look(pal)
    look.surfaces += swatch_roles(pal)  # (mojoui.personalize's accent swatches, in any omxqua app)
    var id = String("omxqua-dark") if dark else String("omxqua")
    var classes = "skin omxqua" + (" omxqua-dark" if dark else "")
    return theme_cache_put(
        which,
        Theme(id, classes, pal.copy(), skin_css(pal, id) + omxqua_gtk(pal, look, id) + swatch_gtk(pal, id), String(SKIN_WEB) + omxqua_web(pal, look, id) + swatch_web(pal, id),
              pal.ink2, pal.accent_ink, True, look^),
    )


# ---- the Counter family (goal 77 M7a, D-7784): a kitchen counter or a tablet, touch first, read from across the room ----
# ~/Projects/omxqua/src/tokens.css .oq-family-counter (LANGUAGE.md, "Counter family"): the owner's gitaway "Stage" look
# (assets/css/cover.css .cv3) in omxqua's terms: white cards on an Apple-grey stage, #1C1C1E cards on black at night, one
# soft shadow family (sh1–sh3), ink as the accent, roomy targets and type for reading at a distance. The room behind the
# stage is a step darker than it (light) or lighter than it (night), and the side columns recede under a soft shade.
#
#   def theme(self) -> Theme: return omxqua_counter(self.dark)          (mojoui.stage's roles: stage-*)

comptime COUNTER_TEXT = 15.0  # --oq-text (.oq-family-counter)
comptime COUNTER_RADIUS_CARD = 22  # --oq-radius-card: tiles; side cards 18, the stage 30, the chat bar a pill
comptime COUNTER_GROUND_LIGHT = "#f5f5f7"  # --oq-counter-ground: the stage (gitaway's ground)
comptime COUNTER_GROUND_NIGHT = "#000000"
# A person's accent (mojoui.personalize; the theme's own ink when they picked none, and then nothing below changes) shows on
# a few structural surfaces, never on the tiles' kinds (stage-kind-1 … 6 keep their meaning): the stage's ground a hint of
# it, their chat bubbles in it, the active person's ring in it (owner, 2026-11-26: "make my counter gold" must be seen).
comptime COUNTER_TINT_LIGHT = 0.06  # the accent in the stage's ground by day (#f5f5f7 → #f0eee8 for gold)
comptime COUNTER_TINT_NIGHT = 0.07  # at night (#000 → #100d00)
comptime COUNTER_YOU_INK = 0.25  # their bubbles: the accent a quarter of the way to the ink (its words ≥ 5:1 on every accent)
comptime AVATAR_ON_TINT = 0.30  # the active person's own colour, a step over the others' 18 %


def counter_palette(dark: Bool = False) -> Palette:
    """The Counter family's colours (.oq-family-counter.oq-light / .oq-night): the room (page) behind the stage, cards
    #fff / #1c1c1e, inks #1d1d1f and #5c5c61 (gitaway's #6e6e73 two steps darker: omxqua's contrast tests ask 4.5:1 on the
    room, an off chip and the sky) / #f5f5f7 and #a1a1a6,
    ink as the accent; the Developer family's states and data colours (bad lifted at night for 4.5:1 on its surfaces)."""
    var p: Palette
    if dark:
        p = Palette(True, hx("#121316"), hx("#1c1c1e"), hx("#242427"), hx("#f5f5f7"), hx("#a1a1a6"), hx("#3a3a3c"),
                    hx("#2a2a2d"), hx("#333336"), hx("#f5f5f7"), hx("#1c1c1e"), mix(hx("#1c1c1e"), hx("#f5f5f7"), 0.40), mix(hx("#1c1c1e"), hx("#f5f5f7"), 0.08),
                    hx("#8b7bff"), hx("#3ccf6e"), hx("#ff6b70"), hx("#f5a524"), REGULAR, MEDIUM,
                    [hx("#8b7bff"), hx("#3aa0ff"), hx("#2bc3ad"), hx("#ff8a3d"), hx("#f2555a"), hx("#e0b400")], hx("#121316"), hx("#f5f5f7"), hx("#2a2a2d"))
    else:
        p = Palette(False, hx("#e3e5ea"), hx("#ffffff"), hx("#ffffff"), hx("#1d1d1f"), hx("#5c5c61"), hx("#c7c7cc"),
                    hx("#ebebed"), hx("#e0e0e3"), hx("#1d1d1f"), hx("#ffffff"), mix(hx("#ffffff"), hx("#1d1d1f"), 0.40), mix(hx("#ffffff"), hx("#1d1d1f"), 0.08),
                    hx("#6d5cf0"), hx("#137036"), hx("#c01f25"), hx("#8f5400"), REGULAR, MEDIUM,
                    [hx("#6d5cf0"), hx("#0a7fe0"), hx("#0f9483"), hx("#e0661a"), hx("#d42a2f"), hx("#a88400")], hx("#e3e5ea"), hx("#1d1d1f"), hx("#ebebed"))
    return p^


def counter_ground(dark: Bool, accent: UInt32 = 0) -> UInt32:
    """--oq-counter-ground: the stage's own tone (the tiles' ground). `accent`: a person's (0: none, the token itself) mixed
    in a little (COUNTER_TINT_LIGHT / NIGHT): the panel, the tiles' canvas and the TV's well all take the same tone."""
    var g = hx(COUNTER_GROUND_NIGHT) if dark else hx(COUNTER_GROUND_LIGHT)
    if accent == 0:
        return g
    return mix(g, accent, COUNTER_TINT_NIGHT if dark else COUNTER_TINT_LIGHT)


def avatar_ring(p: Palette) -> UInt32:
    """The active avatar's ring colour: the accent (the ink unless a person picked one), pulled toward the ink just as far as it
    takes to read at 3:1 against the room it sits on (WCAG's mark contrast: teal, orange and gold by day are 2.7–3.0 alone)."""
    var c = p.accent
    var t = 0.0
    while contrast_ratio(c, p.page) < 3.0 and t < 1.0:
        t += 0.05
        c = mix(p.accent, p.ink, t)
    return c


def ring_css(colour: UInt32) -> String:
    """A ring round a round control: 2 pt wide, 2 pt out from its edge, in `colour` (the active avatar: the accent; a chosen
    swatch: its own colour). A CSS outline, which GTK and the web draw alike and which follows the corners; what is behind
    (the room, the popover) shows in the gap. (Two spread box-shadows were tried: GTK stacks a list of shadows the other way
    round from CSS, and the gap disappeared under the ring.)"""
    return "outline: 2px solid " + css_color(colour) + "; outline-offset: 2px;"


def counter_shade(dark: Bool) -> UInt32:
    """--oq-counter-shade: what lies over the room behind a side column (rgba(10,12,22,.2) / rgba(0,0,0,.42))."""
    return rgba(0, 0, 0, alpha(0.42)) if dark else rgba(10, 12, 22, alpha(0.2))


def counter_sh1(dark: Bool) -> List[Shadow]:
    """--oq-counter-sh1 (gitaway's sh1): 0 1px 2px rgb(0 0 0/.05); night: a faint top highlight and a short dark drop."""
    if dark:
        return [Shadow(1, 0, 0, rgba(255, 255, 255, alpha(0.05)), True), Shadow(1, 2, 0, rgba(0, 0, 0, alpha(0.5)), False)]
    return [Shadow(1, 2, 0, rgba(0, 0, 0, alpha(0.05)), False)]


def counter_sh2(dark: Bool) -> List[Shadow]:
    """--oq-counter-sh2: 0 2px 4px rgb(0 0 0/.05), 0 14px 32px -16px rgb(0 0 0/.25); night: inset 0 1px 0 rgb(255 255 255/.05), 0 8px 24px rgb(0 0 0/.55)."""
    if dark:
        return [Shadow(1, 0, 0, rgba(255, 255, 255, alpha(0.05)), True), Shadow(8, 24, 0, rgba(0, 0, 0, alpha(0.55)), False)]
    return [Shadow(2, 4, 0, rgba(0, 0, 0, alpha(0.05)), False), Shadow(14, 32, -16, rgba(0, 0, 0, alpha(0.25)), False)]


def counter_sh3(dark: Bool) -> List[Shadow]:
    """--oq-counter-sh3: 0 2px 4px rgb(0 0 0/.04), 0 30px 60px -28px rgb(0 0 0/.28); night as sh2."""
    if dark:
        return counter_sh2(True)
    return [Shadow(2, 4, 0, rgba(0, 0, 0, alpha(0.04)), False), Shadow(30, 60, -28, rgba(0, 0, 0, alpha(0.28)), False)]


def counter_roles(p: Palette, accent: UInt32 = 0) -> List[Surface]:
    """mojoui.stage's roles in the Counter family: the shaded bands, the raised stage, the chat bar pill, the clock, the
    side cards and Live rows, the top bar's avatars and pills (values: tokens.css .oq-family-counter, gitaway's .cv3).
    `accent`: a person's accent (0: none): the stage's ground takes a hint of it, their chat bubbles wear it (counter_ground,
    counter_tv_roles); the active avatar's ring is the palette's accent, the ink unless one was picked."""
    var dark = p.dark
    var out = List[Surface]()
    for r in ["stage", "stage-top", "stage-centre", "stage-orb", "stage-list", "stage-input", "stage-side-scroll", "stage-pins", "stage-today",
              "stage-live", "mascot-perch"]:  # (containers: a side's scroller, M7e's sections, the mascot's perch)
        out.append(box(r, 0, -1, -1, -1))
    out.append(words("stage-note", 12.5, 0, p.ink2))  # (an empty list's line: quiet, as a card's sub line)
    out.append(box("stage-drop", mix(p.card, p.ink, 0.10) if not dark else mix(p.card, p.ink, 0.16), 18, -1, -1))  # (Pinned while a tile is dragged over it)
    var unpin = Surface("stage-unpin", 0, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False,
                        icon_size=15, icon_ink=p.ink2)
    out.append(unpin^)
    var glyph = box("stage-glyph", 0, -1, -1, -1)  # (a kind's icon: the ink on the accent, white by day, near-black at night)
    glyph.icon_ink = p.accent_ink
    out.append(glyph^)
    var row = box("stage-list-row", 0, -1, -1, -1)
    row.scrolls_x = True
    out.append(row^)
    var strip = box("stage-phone-bar", p.page, -1, -1, -1)  # (a phone's bar sits on the room, over what scrolls under it)
    out.append(strip^)
    for r in ["stage-left", "stage-right", "stage-clock"]:  # (words straight on the shade: the ink, never ink-2)
        var s = box(r, 0, -1, -1, -1)
        s.ink = p.ink
        out.append(s^)
    var side = Surface("stage-side", counter_shade(dark), 28, 0, -1, -1, -1, -1, -1, -1, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    out.append(side^)
    var panel = Surface("stage-panel", counter_ground(dark, accent), 30, 30, -1, -1, -1, -1, -1, -1, counter_sh1(dark), 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    out.append(panel^)
    var bar = Surface("stage-bar", p.card, 32, 32, -1, -1, -1, -1, -1, -1, counter_sh2(dark), 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    out.append(bar^)
    var mic = Surface("stage-mic", p.ink, 25, 25, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, p.card, 0, 0, 0, 0, 0, False, icon_size=22, icon_ink=p.accent_ink)
    var tool = Surface("stage-tool", p.line, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, p.ink, 0, 0, 0, 0, 0, False,
                       icon_size=20, icon_ink=p.ink)  # (the chat bar's quiet round buttons beside the mic: keyboard, stop)
    out.append(tool^)
    var sub = words("stage-subtitle", 16, 0, p.ink)  # (the chat bar's subtitles: what she is saying, one line)
    sub.one_line = True
    out.append(sub^)
    out.append(mic^)
    var t = words("stage-clock-time", 72, 250, p.ink, -3.6)  # (.st-clock .t: 250, clamp(54px, 5.6vw, 88px), line-height .9, -.05em)
    t.line_height = 65
    out.append(t^)
    var tc = words("stage-clock-time-compact", 54, 250, p.ink, -2.7)
    tc.line_height = 49
    out.append(tc^)
    out.append(words("stage-clock-date", 16, 600, p.ink))
    out.append(words("stage-clock-weather", 14, 0, p.ink))
    var label = words("stage-label", 11.5, 650, p.ink, 0.8)  # (.st-lbl: 650 11.5px, .07em, capitals)
    label.icon_size, label.icon_ink = 14, p.ink
    out.append(label^)
    var label_text = words("stage-label-text", 11.5, 650, p.ink, 0.8)
    label_text.one_line = True  # (a label never wraps: "LIVE · ALSO TODAY" on one line)
    out.append(label_text^)
    var card = Surface("stage-card", p.card, 18, 18, -1, -1, -1, 12, 14, 13, counter_sh1(dark), 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    out.append(card^)
    out.append(words("stage-card-head", 10.5, 600, p.ink2, 0.5))
    out.append(words("stage-card-title", 16.5, 650, p.ink, -0.16))
    out.append(words("stage-card-sub", 12.5, 0, p.ink2))
    var live = Surface("stage-row", p.card, 16, 16, -1, -1, -1, 10, 12, 10, counter_sh1(dark), 0, 0, 0, 48, "", 0, 0, 0, 0, 0, 0, 0, False)
    out.append(live^)
    out.append(words("stage-row-head", 14, 550, p.ink))
    var value = words("stage-row-value", 15, 650, p.ink)  # (a live number: mono and tabular, updated in place)
    value.font = FONT_MONO
    out.append(value^)
    var note = words("stage-row-note", 13.5, 0, p.ink2)  # (a row's value in words: quiet, one line, cut with an ellipsis)
    note.one_line = True
    out.append(note^)
    var kind = Surface("stage-kind", p.ink2, 6, 6, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False, icon_size=12, icon_stroke=2.4, icon_ink=p.accent_ink)
    out.append(kind^)
    for i in range(6):
        var k = Surface("stage-kind-" + String(i + 1), p.series[i], 6, 6, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False, icon_size=12, icon_stroke=2.4, icon_ink=p.accent_ink)
        out.append(k^)
    var everyone = Surface("stage-avatar", p.ink, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, counter_sh1(dark), 0, 0, 0, -1, "", 13, p.card, 650, 0, 0, 0, 0, False)
    var everyone_on = everyone.copy()  # (the active one: ringed in the accent, avatar_ring and ring_css in counter_gtk / counter_web)
    everyone_on.role = "stage-avatar-on"
    out.append(everyone^)
    out.append(everyone_on^)
    for i in range(6):  # (omxqua's avatar: an 18 % tint of the person's colour, initials in it pulled toward the ink, --oq-avatar-mix 55 %)
        var a = Surface("stage-avatar-" + String(i + 1), mix(p.card, p.series[i], 0.18), RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0,
                        counter_sh1(dark), 0, 0, 0, -1, "", 13, mix(p.ink, p.series[i], 0.55), 650, 0, 0, 0, 0, False)
        var on = a.copy()  # (the active person: their colour a step stronger, ringed: ring_css)
        on.role, on.fill = "stage-avatar-" + String(i + 1) + "-on", mix(p.card, p.series[i], AVATAR_ON_TINT)
        out.append(a^)
        out.append(on^)
    var pill = Surface("stage-pill", p.card, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 14, 0, counter_sh1(dark), 0, 0, 0, -1, "", 14, p.ink, 550, 0, 0, 0, 0, False,
                       height=38, icon_size=16, icon_ink=p.ink)
    out.append(pill^)
    var round = Surface("stage-pill-compact", p.card, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, counter_sh1(dark), 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False,
                        icon_size=18, icon_ink=p.ink)
    out.append(round^)
    out += counter_tv_roles(p, accent)
    out += swatch_roles(p)
    return out^


def counter_tv_roles(p: Palette, accent: UInt32 = 0) -> List[Surface]:
    """mojoui.stagetv's roles (goal 77 M7d, the prototype's .st-tv / .tv-* / .cb-msg): the TV's layers (the box is drawn on
    its canvas: counter_tv_look), its head (omx in small caps, the title, a round ×), the card's well on the stage's ground,
    the conversation's bubbles (you: the ink, or a person's accent pulled toward the ink; omx: the ground), the chips."""
    var dark = p.dark
    var ground = counter_ground(dark, accent)
    var you = p.ink if accent == 0 else mix(accent, p.ink, COUNTER_YOU_INK)
    var out = List[Surface]()
    for r in ["stage-side-wrap", "stage-tv-box", "stage-tv-band", "stage-tv-veil", "stage-tv", "stage-tv-head", "stage-tv-thread", "stage-tv-chips"]:
        out.append(box(r, 0, -1, -1, -1))
    var kicker = words("stage-tv-kicker", 11, 650, p.ink2, 0.8)  # (.tv-k: 650 11px, .07em, capitals)
    out.append(kicker^)
    var title = words("stage-tv-title", 18, 650, p.ink, -0.36)  # (.tv-head b: 18px, -.02em)
    title.one_line = True
    out.append(title^)
    var close = Surface("stage-tv-close", p.line, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, [], 0, 0, 0, -1, "", 0, p.ink, 0, 0, 0, 0, 0, False,
                        icon_size=18, icon_ink=p.ink)
    out.append(close^)
    out.append(Surface("stage-tv-card", ground, 22, 22, -1, -1, -1, 14, 16, 14, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False))
    out.append(box("stage-tv-card-compact", 0, -1, 0, 0))  # (a phone's TV: the card without a second frame round it)
    out.append(Surface("stage-msg-you", you, 18, 18, -1, -1, -1, 9, 14, 9, [], 0, 0, 0, -1, "", 0, p.card, 0, 0, 0, 0, 0, False))
    out.append(Surface("stage-msg-omx", ground, 18, 18, -1, -1, -1, 9, 14, 9, [], 0, 0, 0, -1, "", 0, p.ink, 0, 0, 0, 0, 0, False))
    out.append(words("stage-msg-meta", 11, 600, 0))  # (its bubble's ink: .cb-msg small)
    out.append(words("stage-msg-text", 15, 0, 0))
    var chip = Surface("stage-tv-chip", ground, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 14, 0, [], 0, 0, 0, -1, "", 14, p.ink, 550, 0, 0, 0, 0, False,
                       height=38, icon_size=16, icon_ink=p.ink)
    out.append(chip^)
    return out^


def counter_tv_look(dark: Bool, accent: UInt32 = 0) -> TVLook:
    """What mojoui.stagetv draws its box with in the Counter family: the chat bar's card colour, the stage's ground (the
    tiles fade into it; a person's accent tints it as it tints the panel: counter_ground), the room (a phone's page), the
    open box's shadow (gitaway's sh3; night: sh2)."""
    var p = counter_palette(dark)
    return TVLook(p.card, counter_ground(dark, accent), p.page, counter_sh3(dark))


# ---- the accent swatches (mojoui.personalize.accent_swatches): round buttons in the accent's own colour ----


def swatch_colour(p: Palette, value: String) -> UInt32:
    """A swatch's colour: the ink for "default" (the theme's own accent is ink on the Counter; neutral elsewhere), else the
    palette's series colour the accent would be (mojoui.personalize.accent_colour)."""
    return p.ink if value == "default" else accent_colour(p, value)


def readable_on(fill: UInt32) -> UInt32:
    """White or near-black, whichever reads better on `fill` (a swatch's tick: WCAG's contrast, the larger)."""
    var white = hx("#ffffff")
    var black = hx("#1d1d1f")
    return white if contrast_ratio(fill, white) >= contrast_ratio(fill, black) else black


def swatch_roles(p: Palette) -> List[Surface]:
    """Each accent value's swatch role (look-swatch-<value>; -on: chosen): a SWATCH_SIDE round button in its colour, its
    icon (the tick when chosen, an unseen circle when not: look_knobs' buttons need an icon to show only it) in the ink
    that reads on it, the chosen one ringed in its own colour (ring_css, in swatch_gtk / swatch_web). The row and the
    owner's line are plain containers."""
    var out = List[Surface]()
    out.append(box("look-swatches", 0, -1, -1, -1))
    out.append(box("look-knobs", 0, -1, -1, -1))
    var owner = words("look-owner", 17, 650, p.ink, -0.2)
    out.append(owner^)
    for v in accent_values():
        var fill = swatch_colour(p, v)
        for on in [False, True]:
            var s = Surface(swatch_role(v, on), fill, RADIUS_FULL, RADIUS_FULL, -1, -1, -1, 0, 0, 0, List[Shadow](),
                            0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False, width=SWATCH_SIDE, height=SWATCH_SIDE, icon_size=16, icon_stroke=2.6,
                            icon_ink=readable_on(fill) if on else tint(fill, 0.0))
            out.append(s^)
    return out^


def swatch_gtk(p: Palette, cls: String) -> String:
    """GTK: the swatches over omxqua's flat icon button (button.flat / .image-button set no fill, no shadow, the theme's
    icon size), the tick's colour on the image (the role writer gives GTK a role's icon size only)."""
    var w = "window." + cls + " "
    var out = String("")
    for s in swatch_roles(p):
        if not s.role.startswith(SWATCH_ROLE):
            continue
        var sel = w + "button.mui-tag-" + s.role + ", " + w + "button.flat.mui-tag-" + s.role + ", " + w + "button.image-button.mui-tag-" + s.role
        out += (sel + " { min-width: " + px(SWATCH_SIDE) + "; min-height: " + px(SWATCH_SIDE) + "; padding: 0; border-radius: 999px; background: " + css_color(s.fill)
                + "; box-shadow: none;" + (" " + ring_css(s.fill) if s.role.endswith("-on") else String("")) + " }\n")
        out += w + "button.mui-tag-" + s.role + " image { color: " + css_color(s.icon_ink) + "; -gtk-icon-size: " + px(s.icon_size) + "; }\n"
    return out


def swatch_web(p: Palette, cls: String) -> String:
    """The web: the same over the theme's button.subtle.icon-only (its width, corners and tonal hover kept off a swatch's colour)."""
    var b = "body." + cls + " "
    var out = String("")
    for s in swatch_roles(p):
        if not s.role.startswith(SWATCH_ROLE):
            continue
        out += (b + "button[data-tag=" + s.role + "], " + b + "button.subtle.icon-only[data-tag=" + s.role + "] { width: " + px(SWATCH_SIDE) + "; min-width: " + px(SWATCH_SIDE)
                + "; height: " + px(SWATCH_SIDE) + "; min-height: " + px(SWATCH_SIDE) + "; padding: 0; border-radius: 999px; background-color: " + css_color(s.fill)
                + "; box-shadow: none;" + (" " + ring_css(s.fill) if s.role.endswith("-on") else String("")) + " }\n")
        out += b + "button[data-tag=" + s.role + "] svg { width: " + px(s.icon_size) + "; height: " + px(s.icon_size) + "; color: " + css_color(s.icon_ink) + "; stroke-width: 2.6px; }\n"
    return out


def counter_gtk(p: Palette, cls: String, accent: UInt32 = 0) -> String:
    """GTK: where omxqua's own control rules (button, button.flat, button.image-button, entry) would win over a stage
    role, the role again with a stronger selector (the active avatar's ring among them: button.flat sets no shadow)."""
    var w = "window." + cls + " "
    var ink = hex_of(p.ink)
    var card = hex_of(p.card)
    var sh1 = shadow_css(counter_sh1(p.dark))
    var out = (w + ".mui-tag-stage-side:first-child { border-top-left-radius: 0; } " + w + ".mui-tag-stage-side:last-child { border-top-right-radius: 0; }\n"  # (square where a band meets the window's edge)
               + w + ".mui-tag-stage-input entry { background: transparent; box-shadow: none; min-height: 50px; padding: 0 6px; font-size: 17px; color: " + ink + "; }\n"
               + w + "button.mui-tag-stage-mic, " + w + "button.image-button.mui-tag-stage-mic, " + w + "button.flat.mui-tag-stage-mic { min-width: 50px; min-height: 50px; padding: 0; border-radius: 25px; background: " + hex_of(p.accent) + "; box-shadow: none; }\n"
               + w + "button.mui-tag-stage-mic image { color: " + hex_of(p.accent_ink) + "; -gtk-icon-size: 22px; }\n"
               + w + "button.mui-tag-stage-tool, " + w + "button.image-button.mui-tag-stage-tool, " + w + "button.flat.mui-tag-stage-tool { min-width: 40px; min-height: 40px; padding: 0; border-radius: 20px; background: " + css_color(p.line) + "; box-shadow: none; }\n"
               + w + "button.mui-tag-stage-tool image { color: " + ink + "; -gtk-icon-size: 20px; }\n"
               + w + "button.mui-tag-stage-pill, " + w + "button.flat.mui-tag-stage-pill { min-height: 38px; padding: 0 14px; border-radius: 999px; background: " + card + "; box-shadow: " + sh1 + "; }\n"
               + w + "button.flat.mui-tag-stage-pill label, " + w + "button.flat.mui-tag-stage-pill image { color: " + ink + "; }\n")
    var line = css_color(p.line)
    var ground = hex_of(counter_ground(p.dark))
    out += (w + "button.mui-tag-stage-tv-close, " + w + "button.image-button.mui-tag-stage-tv-close, " + w + "button.flat.mui-tag-stage-tv-close { min-width: 36px; min-height: 36px; padding: 0; border-radius: 18px; background: " + line + "; box-shadow: none; }\n"
            + w + "button.mui-tag-stage-tv-close image { color: " + ink + "; -gtk-icon-size: 18px; }\n"
            + w + "button.mui-tag-stage-tv-chip, " + w + "button.flat.mui-tag-stage-tv-chip { min-height: 38px; padding: 0 14px; border-radius: 999px; background: " + ground + "; box-shadow: none; }\n"
            + w + "button.mui-tag-stage-tv-chip label, " + w + "button.mui-tag-stage-tv-chip image { color: " + ink + "; }\n")
    out += w + "button.mui-tag-stage-pill-compact, " + w + "button.image-button.mui-tag-stage-pill-compact, " + w + "button.flat.mui-tag-stage-pill-compact { min-width: 38px; min-height: 38px; padding: 0; border-radius: 999px; background: " + card + "; box-shadow: " + sh1 + "; }\n"
    var fills = counter_roles(p, accent)
    for s in fills:
        if s.role.startswith("stage-avatar"):
            var r = s.role
            out += w + "button.mui-tag-" + r + ", " + w + "button.flat.mui-tag-" + r + " { min-width: 38px; min-height: 38px; padding: 0; border-radius: 999px; }\n"
            out += w + "button.flat.mui-tag-" + r + " { background: " + css_color(s.fill) + ";" + (" " + ring_css(avatar_ring(p)) if r.endswith("-on") else String("")) + " } "
            out += w + "button.flat.mui-tag-" + r + " label { color: " + css_color(s.ink) + "; font-weight: 650; font-size: 13px; }\n"
    out += swatch_gtk(p, cls)
    return out


def counter_web(p: Palette, cls: String, accent: UInt32 = 0) -> String:
    """The web: the text box inside the chat bar's pill without a field's own box, the mic's icon in the card's colour,
    the top bar's pills and avatars over the theme's subtle button (the active one ringed), the accent swatches."""
    var b = "body." + cls + " "
    var ink = hex_of(p.ink)
    var card = hex_of(p.card)
    var sh1 = shadow_css(counter_sh1(p.dark))
    var out = (b + "[data-tag=stage-side]:first-child { border-top-left-radius: 0; } " + b + "[data-tag=stage-side]:last-child { border-top-right-radius: 0; }\n"
               + b + "[data-tag=stage-side-wrap] > [data-tag=stage-side] { border-top-left-radius: 28px; border-top-right-radius: 28px; } "  # (a Stage with a TV: each band under its own 14, D-6712)
               + b + "[data-tag=stage-side-wrap]:first-child > [data-tag=stage-side] { border-top-left-radius: 0; } " + b + "[data-tag=stage-side-wrap]:last-child > [data-tag=stage-side] { border-top-right-radius: 0; }\n"
               + b + "[data-tag=stage-input] input[type=text] { border: 0; background: transparent; box-shadow: none; height: 50px; padding: 0 6px; font-size: 17px; color: " + ink + "; }\n"
               + b + "[data-tag=stage-input] input[type=text]:focus { box-shadow: none; outline: none; } " + b + "[data-tag=stage-input] input::placeholder { color: " + hex_of(p.ink2) + "; }\n"
               + b + "[data-tag=stage-input] .field { flex: 1; }\n"
               + b + "button[data-tag=stage-mic] { width: 50px; height: 50px; min-height: 50px; padding: 0; border-radius: 25px; background: " + hex_of(p.accent) + "; color: " + hex_of(p.accent_ink) + "; box-shadow: none; }\n"
               + b + "button[data-tag=stage-mic] svg { width: 22px; height: 22px; color: " + hex_of(p.accent_ink) + "; }\n"
               + b + "button[data-tag=stage-tool] { width: 40px; height: 40px; min-height: 40px; padding: 0; border-radius: 20px; background: " + css_color(p.line) + "; color: " + ink + "; box-shadow: none; }\n"
               + b + "button[data-tag=stage-tool] svg { width: 20px; height: 20px; }\n"
               + b + "[data-tag=stage-subtitle] { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0; }\n"
               + b + "button[data-tag=stage-pill-compact] { width: 38px; height: 38px; min-height: 38px; padding: 0; border-radius: 999px; background: " + card + "; color: " + ink + "; box-shadow: " + sh1 + "; }\n"
               + b + "button.subtle[data-tag=stage-pill], " + b + "button[data-tag=stage-pill] { height: 38px; min-height: 38px; padding: 0 14px; border-radius: 999px; background: " + card + "; color: " + ink + "; box-shadow: " + sh1 + "; }\n")
    var line = css_color(p.line)
    var ground = hex_of(counter_ground(p.dark))
    out += (b + "button[data-tag=stage-tv-close] { width: 36px; height: 36px; min-height: 36px; padding: 0; border-radius: 18px; background: " + line + "; color: " + ink + "; box-shadow: none; }\n"
            + b + "button[data-tag=stage-tv-close] svg { width: 18px; height: 18px; }\n"
            + b + "button[data-tag=stage-tv-chip] { height: 38px; min-height: 38px; padding: 0 14px; border-radius: 999px; background: " + ground + "; color: " + ink + "; box-shadow: none; }\n")
    for s in counter_roles(p, accent):
        if s.role.startswith("stage-avatar"):
            out += (b + "button.subtle[data-tag=" + s.role + "], " + b + "button[data-tag=" + s.role + "] { width: 38px; height: 38px; min-height: 38px; padding: 0; border-radius: 999px; background: "
                    + css_color(s.fill) + "; color: " + css_color(s.ink) + "; font-weight: 650; font-size: 13px;"
                    + (" " + ring_css(avatar_ring(p)) if s.role.endswith("-on") else String("")) + " }\n")
    out += swatch_web(p, cls)
    return out


def omxqua_counter(dark: Bool = False, accent: UInt32 = 0) -> Theme:
    """omxqua's Counter family, light or night: omxqua's look (Geist, the press spring, its controls) over the Counter
    palette, its type a step up (15 pt body), and mojoui.stage's roles. Ids omxqua-counter / omxqua-counter-dark.
    `accent`: one of the palette's own series colours a person picked (mojoui.personalize.accent_colour; 0: the family's ink):
    the chat bar's mic, the controls' accent, the active avatar's ring, a hint of it in the stage's ground and their chat
    bubbles (D-8419); 0 leaves every role as it was. The key changes with it, so hosts restyle."""
    if accent == 0:
        var which = THEME_COUNTER_DARK if dark else THEME_COUNTER_LIGHT
        var cached = theme_cache_get(which)
        if cached != 0:
            return theme_cache_copy(cached)
    var pal = counter_palette(dark).with_accent(accent)
    var look = omxqua_look(pal)
    look.surfaces += counter_roles(pal, accent)
    look.type.body = COUNTER_TEXT
    var id = String("omxqua-counter-dark") if dark else String("omxqua-counter")
    var classes = "skin omxqua omxqua-counter" + (" omxqua-counter-dark" if dark else "")
    var built = Theme(id, classes, pal.copy(), skin_css(pal, id) + omxqua_gtk(pal, look, id) + counter_gtk(pal, id, accent),
                      String(SKIN_WEB) + omxqua_web(pal, look, id) + counter_web(pal, id, accent), pal.ink2, pal.accent_ink, True, look^)
    if accent == 0:
        return theme_cache_put(THEME_COUNTER_DARK if dark else THEME_COUNTER_LIGHT, built^)
    return built^
