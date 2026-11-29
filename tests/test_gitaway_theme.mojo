# themes/gitaway_v2.mojo (goal 90 M1T): run by docs/goals/90-check.py, `mojo run -I . tests/test_gitaway_theme.mojo`.
# Every token against travelos/assets/css/v2-tokens.css (read 2026-11-29), and WCAG 2 contrast for words (≥ 4.5:1).

from themes.gitaway_v2 import (gitaway_v2, gitaway_palette, gitaway_kinds, gitaway_map, gitaway_weather, gitaway_journey, pass_fill, pass_good,
                               pass_quiet, KIND_SEE, KIND_FOOD, KIND_FLIGHT, KIND_STAY, KIND_TICKET, KIND_PLAN)
from mojoui.theme import hx, contrast_ratio, hex_of


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def same(a: UInt32, b: StringLiteral) -> Bool:
    return (a & 0xFFFFFF) == (hx(b) & 0xFFFFFF)


def main() raises:
    var ok = True
    var l = gitaway_palette(False)
    var d = gitaway_palette(True)
    ok = check("light stage, card, inks (--stage, --card-solid, --ink, --ink-2, --ink-3)", same(l.page, "#F5F5F7") and same(l.card, "#FFFFFF")
               and same(l.ink, "#1D1D1F") and same(l.ink2, "#48484C") and same(l.ink3, "#5F5F64") and same(l.raised, "#F5F5F7")) and ok
    ok = check("light action: ink with white words (--cta-bg, --cta-fg)", same(l.accent, "#1D1D1F") and same(l.accent_ink, "#FFFFFF")) and ok
    ok = check("slate night: stage, cards, inks (F-304)", same(d.page, "#161618") and same(d.card, "#222225") and same(d.raised, "#2D2D31")
               and same(d.ink, "#F5F5F7") and same(d.ink2, "#C7C7CC") and same(d.ink3, "#A6A6AB") and d.dark) and ok
    ok = check("night action: white with black words", same(d.accent, "#F5F5F7") and same(d.accent_ink, "#1D1D1F")) and ok
    ok = check("good news: #0F766E by day, #45BFA4 at night (--good)", same(l.good, "#0F766E") and same(d.good, "#45BFA4")) and ok
    ok = check("the pass: #1D1D1F / #2D2D31, good #45BFA4 (--pass-bg, --pass-good)", same(pass_fill(False), "#1D1D1F") and same(pass_fill(True), "#2D2D31")
               and same(pass_good(), "#45BFA4")) and ok
    var kl = gitaway_kinds(False)
    var kd = gitaway_kinds(True)
    ok = check("kinds by day: see, food, flight, stay, ticket solids", same(kl[KIND_SEE].solid, "#0F766E") and same(kl[KIND_FOOD].solid, "#D41F62")
               and same(kl[KIND_FLIGHT].solid, "#0071E3") and same(kl[KIND_STAY].solid, "#17834A") and same(kl[KIND_TICKET].solid, "#F25500")) and ok
    ok = check("kinds' tints by day (--see-t, --food-t, --flight-t, --sig-t)", same(kl[KIND_SEE].tint, "#E3F3EE") and same(kl[KIND_FOOD].tint, "#FCE4EC")
               and same(kl[KIND_FLIGHT].tint, "#F0F0F3") and same(kl[KIND_TICKET].tint, "#FFF1E6")) and ok
    ok = check("kinds at night: see #45BFA4 on #1C332D, food on #401528, flight on #12243D, ticket on #3A2210",
               same(kd[KIND_SEE].solid, "#45BFA4") and same(kd[KIND_SEE].tint, "#1C332D") and same(kd[KIND_FOOD].tint, "#401528")
               and same(kd[KIND_FLIGHT].tint, "#12243D") and same(kd[KIND_TICKET].tint, "#3A2210") and same(kd[KIND_TICKET].ink, "#FF9A4D")) and ok
    var w = gitaway_weather(False)
    ok = check("the weather's colours (--wx-sun, --wx-rain, --wx-cloud)", same(w.sun, "#F5B400") and same(w.rain, "#0A84FF") and same(w.cloud, "#8E8E93")) and ok
    var ml = gitaway_map(False)
    var md = gitaway_map(True)
    ok = check("the map by day and night (--v2-map-land, water, road)", same(ml.land, "#E8EFE3") and same(ml.water, "#A9D3F0") and same(ml.road, "#FFFFFF")
               and same(md.land, "#1E2A2B") and same(md.water, "#17304A") and same(md.road, "#3A4250")) and ok
    ok = check("ink on the stage ≥ 4.5 (light 15.5 measured by GitAway)", contrast_ratio(l.ink, l.page) >= 4.5 and contrast_ratio(d.ink, d.page) >= 4.5,
               String(contrast_ratio(l.ink, l.page))) and ok
    ok = check("the second ink on a card ≥ 4.5, light and dark", contrast_ratio(l.ink2, l.card) >= 4.5 and contrast_ratio(d.ink2, d.card) >= 4.5
               and contrast_ratio(l.ink3, l.card) >= 4.5 and contrast_ratio(d.ink3, d.card) >= 4.5) and ok
    ok = check("a pass's words ≥ 4.5 (white, its quiet line, its good badge), light and dark",
               contrast_ratio(hx("#FFFFFF"), pass_fill(False)) >= 4.5 and contrast_ratio(pass_quiet(False), pass_fill(False)) >= 4.5
               and contrast_ratio(pass_good(), pass_fill(False)) >= 4.5 and contrast_ratio(pass_quiet(True), pass_fill(True)) >= 4.5
               and contrast_ratio(pass_good(), pass_fill(True)) >= 4.5) and ok
    var worst = 99.0
    var who = String("")
    for k in range(6):
        for dark in range(2):
            var c = contrast_ratio(kd[k].ink, kd[k].tint) if dark == 1 else contrast_ratio(kl[k].ink, kl[k].tint)
            if c < worst:
                worst = c
                who = String(k) + ("d" if dark == 1 else "l")
    ok = check("each kind tag's words on its tint ≥ 4.5, light and dark", worst >= 4.5, String(worst) + " (" + who + ")") and ok
    ok = check("the action's words on the action ≥ 4.5", contrast_ratio(l.accent_ink, l.accent) >= 4.5 and contrast_ratio(d.accent_ink, d.accent) >= 4.5) and ok
    var t = gitaway_v2(False)
    var tn = gitaway_v2(True)
    var roles = 0
    for s in t.look.surfaces:
        if s.role.startswith("pocket-"):
            roles += 1
    ok = check("the theme: ids, Inter, painted natively, the pocket roles", t.id == "gitaway-v2" and tn.id == "gitaway-v2-dark" and t.paint_native
               and t.look.type.family == "Inter" and roles >= 30 and t.look.surface("pocket-pass") >= 0 and t.look.surface("card") >= 0, String(roles)) and ok
    var j = gitaway_journey(False)
    ok = check("the planner's sky: the night darker than the day", contrast_ratio(j.night, j.day) >= 4.5) and ok
    print("GITAWAY THEME TESTS PASS" if ok else "GITAWAY THEME TESTS FAIL")
    if not ok:
        raise Error("gitaway theme tests failed")
