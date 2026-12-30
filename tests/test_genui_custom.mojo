# Goal 106 M1: an app's own components in the agent's catalog (mojoui.genui.Catalog, D-10601), both kinds:
#   composed: a template of catalog components with "${prop}" slots (no drawing code), here PriceTag and Offer;
#   drawn:    a Mojo type the app writes (mojoui.genui.Drawn: its Spec, its view, its canvas drawing), here Gauge.
# The schema, the validator, the streaming preview (partial_ui) and the renderer (GenUi) all read the app's catalog.
#   scripts/mxbuild.sh tests/test_genui_custom.mojo -o build/g106/tests/test_genui_custom && build/g106/tests/test_genui_custom
from std.math import cos, sin, pi
from std.testing import assert_equal, assert_true, assert_false
from mojoui.json import Json
from mojoui.jsonpatch import JDoc
from mojoui.genui import (
    GenUi, Catalog, Drawn, Props, Spec, Prop, text, number, kids, action, schema, validate, partial_ui, OWN_TAG, ACT_ACTION,
)
from mojoui.genui import describe, checked, numbers, MAX_DESCRIBE
from mojoui.clock import now_ns
from mojoui.agentui import Screens
from mojoui.view import View, Text, Canvas, VStack, HStack, Spacer, TEXT, BUTTON, CAPTION, HEADLINE, SPACE_XS, START
from mojoui.app import Event
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.text import Font
from mojoui.draw import line, circle
from themes.omxqua import omxqua


struct Gauge(Drawn):
    """A dial from 0 to 100: the app's own drawing."""

    @staticmethod
    def spec() -> Spec:
        return Spec("Gauge", "a dial showing how full something is, 0 to 100", [
            text("label", 60, True), number("value", 0, 100, True, "0 to 100"), text("unit", 12)])

    @staticmethod
    def view(props: Props, canvas: Int, version: Int) -> View:
        var figure = String(Int(props.number("value"))) + props.text("unit")
        return VStack(HStack(Text(props.text("label"), style=CAPTION), Spacer(), Text(figure, style=HEADLINE)).fill(),
                      Canvas(canvas, version).fill().height(110), spacing=SPACE_XS).align(START).fill()

    @staticmethod
    def draw(props: Props, mut surface: Surface, palette: Palette, font: Font):
        surface.fill(palette.card)
        var w = Float64(surface.width)
        var h = Float64(surface.height)
        var cx = w / 2
        var cy = h - 10 * surface.scale
        var r = min(w / 2, h) - 14 * surface.scale
        var thick = 12 * surface.scale
        var share = props.number("value") / 100.0
        for i in range(60):  # the track, then the value over it, as short strokes round the top half
            var a0 = pi + pi * Float64(i) / 60.0
            var a1 = pi + pi * Float64(i + 1) / 60.0
            var c = palette.data(0) if Float64(i) < share * 60.0 else palette.line
            line(surface, cx + r * cos(a0), cy + r * sin(a0), cx + r * cos(a1), cy + r * sin(a1), thick, c)
        var a = pi + pi * share
        line(surface, cx, cy, cx + (r - thick) * cos(a), cy + (r - thick) * sin(a), 3 * surface.scale, palette.ink)
        circle(surface, cx, cy, 5 * surface.scale, palette.ink)


def kit() raises -> Catalog:
    var k = Catalog()
    k.compose("PriceTag", "a product with its price as a tag, and an optional note", [
        text("name", 60, True), text("price", 20, True, "with its currency, e.g. €6.40"), text("note", 120)],
        '{"component":"Card","title":"${name}","children":[{"component":"HStack","children":['
        + '{"component":"Chip","text":"${price}","hue":2},{"component":"Text","text":"${note}","style":"caption"}]}]}')
    k.compose("Offer", "an offer the person takes with one button; the components inside describe it", [
        text("title", 80, True), text("cta", 30, True, "the button's label"), action(True), kids()],
        '{"component":"Card","title":"Offer: ${title}","children":["${children}",{"component":"Button","label":"${cta}","action":"${action}","style":"prominent"}]}')
    k.add[Gauge]()
    return k^


def tagged(v: View, tag: String) -> Int:
    var n = 0
    for ref x in v.nodes:
        if x.name == tag:
            n += 1
    return n


def says(v: View, word: String) -> Bool:
    for ref n in v.nodes:
        if (n.kind == TEXT or n.kind == BUTTON) and n.text.find(word).or_else(-1) >= 0:
            return True
    return False


def refused(args: String, cat: Catalog, *words: String) raises:
    var why = validate(args, cat)
    assert_true(why != "", "accepted: " + args)
    for w in words:
        assert_true(why.find(w).or_else(-1) >= 0, "the refusal doesn't name " + w + ": " + why)
    var ui = GenUi(args, 10_000, 100, kit=cat)
    assert_equal(ui.problem, why)
    print("refused: " + why)


def main() raises:
    var cat = kit()
    # --- the schema: both kinds, with their props, beside the built-ins (and not in the built-in schema) ---
    var s = Json.parse(schema(cat))
    var comps = s.get(s.get(0, "$defs"), "components")
    for name in ["PriceTag", "Gauge", "Offer", "Card", "Chip"]:
        assert_true(comps >= 0 and s.get(comps, name) >= 0, name + " isn't in the schema")
    var pt = s.get(comps, "PriceTag")
    for p in ["name", "price", "note"]:
        assert_true(s.get(s.get(pt, "properties"), p) >= 0, "PriceTag's " + p + " isn't in the schema")
    var req = s.get(pt, "required")
    assert_equal(s.size(req), 3, "PriceTag requires component, name, price")
    var g = s.get(comps, "Gauge")
    assert_equal(s.real(s.get(s.get(s.get(g, "properties"), "value"), "maximum")), 100.0)
    assert_true(s.text(s.get(g, "description")).find("dial").or_else(-1) >= 0)
    var refs = s.get(s.get(s.get(0, "$defs"), "node"), "oneOf")
    var listed = 0
    for i in range(s.size(refs)):
        var r = s.text(s.get(s.at(refs, i), "$ref"))
        if r.endswith("/PriceTag") or r.endswith("/Gauge"):
            listed += 1
    assert_equal(listed, 2, "a node may be either")
    assert_true(schema().find("PriceTag").or_else(-1) < 0 and schema().find("Gauge").or_else(-1) < 0, "the built-in schema is unchanged")
    print("schema: ok " + String(s.size(refs)) + " components")

    # --- good props render, natively, with their tags; the drawn one draws ---
    var good = ('{"ui":{"component":"Card","title":"Your trip","children":['
                + '{"component":"PriceTag","name":"Lisbon tram pass","price":"€6.40","note":"24 hours, every line"},'
                + '{"component":"Gauge","label":"Budget used","value":72,"unit":"%"}]}}')
    assert_equal(validate(good, cat), "")
    var blank = JDoc.parse("{}")
    var ui = GenUi(good, 10_000, 100, kit=cat)
    assert_equal(ui.problem, "")
    var v = ui.view(blank, 0)
    assert_equal(tagged(v, OWN_TAG + "PriceTag"), 1, "the composed component's view is tagged")
    assert_equal(tagged(v, OWN_TAG + "Gauge"), 1, "the drawn component's view is tagged")
    for w in ["Lisbon tram pass", "€6.40", "24 hours, every line", "Budget used", "72%"]:
        assert_true(says(v, w), "not on screen: " + w)
    assert_equal(ui.summary(), "Card(PriceTag,Gauge)")
    assert_true(ui.draws(100), "the Gauge has a canvas")
    var px = List[UInt32](length=300 * 140, fill=0)
    var surface = Surface(Int(px.unsafe_ptr()), 300, 140, 1.0)
    var pal = omxqua(False).palette.copy()
    ui.draw(100, surface, pal, blank, Font())
    var filled = surface.get(61, 41)  # (on the arc at 225°: inside the value's 72 %)
    var empty = surface.get(268, 87)  # (on the arc at 340°: the track)
    assert_true(surface.get(5, 5) == pal.card, "the backdrop")
    assert_true(filled != pal.card and filled != 0 and empty != pal.card and filled != empty, "the dial is drawn: " + String(filled) + " " + String(empty))
    _ = len(px)
    print("render: ok")
    # an optional slot left out: the part that needs it isn't shown (no empty caption)
    var bare = GenUi('{"ui":{"component":"PriceTag","name":"Tram","price":"€3"}}', 10_000, 100, kit=cat)
    assert_equal(bare.problem, "")
    var bv = bare.view(blank, 0)
    assert_true(says(bv, "Tram") and says(bv, "€3"))
    for ref n in bv.nodes:
        assert_false(n.kind == TEXT and n.text == "", "an empty caption where the note would be")
    # a composed component with children and a button: the button reports its action like any catalog button
    var offer = GenUi('{"ui":{"component":"Offer","title":"Day pass","cta":"Buy","action":"buy","children":[{"component":"Gauge","label":"Left today","value":30}]}}',
                      10_000, 100, kit=cat)
    assert_equal(offer.problem, "")
    var ov = offer.view(blank, 0)
    assert_true(says(ov, "Offer: Day pass") and says(ov, "Buy") and says(ov, "Left today"))
    assert_equal(tagged(ov, OWN_TAG + "Offer"), 1)
    assert_equal(tagged(ov, OWN_TAG + "Gauge"), 1, "a drawn component inside a composed one")
    var state = JDoc.parse("{}")
    var act = offer.handle(Event(10_000, "", 0), state)
    assert_equal(act.kind, ACT_ACTION)
    assert_equal(act.action, "buy")
    print("composed: ok")

    # --- bad props refused, with a reason naming the prop ---
    refused('{"ui":{"component":"PriceTag","name":"Tram"}}', cat, "PriceTag", "price")
    refused('{"ui":{"component":"PriceTag","name":"Tram","price":"€3","colour":"red"}}', cat, "PriceTag", "colour")
    refused('{"ui":{"component":"PriceTag","name":"Tram","price":"€3.00 per person per day"}}', cat, "PriceTag", "price", "20")
    refused('{"ui":{"component":"Gauge","label":"Budget","value":150}}', cat, "Gauge", "value", "100")
    refused('{"ui":{"component":"Gauge","label":"Budget","value":"lots"}}', cat, "Gauge", "value")
    refused('{"ui":{"component":"Card","children":[{"component":"Gauge","value":3}]}}', cat, "/ui/children/0", "Gauge", "label")
    refused('{"ui":{"component":"Offer","title":"x","cta":"Go","action":"Not A Word"}}', cat, "Offer", "action")
    refused('{"ui":{"component":"PriceTag","name":"Tram","price":"€3","$own":"Card"}}', cat, "PriceTag", "$own")
    # without the app's catalog they are unknown components (the built-in API is unchanged)
    assert_true(validate(good).find("unknown component").or_else(-1) >= 0 and validate(good).find("PriceTag").or_else(-1) >= 0, validate(good))
    print("validate: ok")

    # --- registering refuses what can't work ---
    var errs = 0
    var k2 = Catalog()
    try:
        k2.compose("Card", "a clash", [text("x", 10)], '{"component":"Text","text":"${x}"}')
    except e:
        assert_true(String(e).find("Card").or_else(-1) >= 0, String(e))
        errs += 1
    try:
        k2.compose("Badge", "a slot with no prop", [text("x", 10)], '{"component":"Text","text":"${y}"}')
    except e:
        assert_true(String(e).find("y").or_else(-1) >= 0, String(e))
        errs += 1
    try:
        k2.compose("Badge", "a template outside the catalog", [text("x", 10)], '{"component":"Script","code":"${x}"}')
    except e:
        assert_true(String(e).find("Script").or_else(-1) >= 0, String(e))
        errs += 1
    try:
        k2.compose("Badge", "a slot of the wrong kind", [text("x", 10)], '{"component":"Chip","text":"hi","hue":"${x}"}')
    except e:
        assert_true(String(e).find("hue").or_else(-1) >= 0, String(e))
        errs += 1
    try:
        k2.compose("badge", "a name that isn't a component name", [text("x", 10)], '{"component":"Text","text":"${x}"}')
    except e:
        errs += 1
    k2.add[Gauge]()
    try:
        k2.add[Gauge]()
    except e:
        assert_true(String(e).find("Gauge").or_else(-1) >= 0, String(e))
        errs += 1
    assert_equal(errs, 6, "each bad registration raises")
    print("register: ok")

    # --- half-streamed arguments previewed (the app's components count as whole once their required props are) ---
    var half = ('{"ui":{"component":"Card","title":"Your trip","children":[{"component":"PriceTag","name":"Lisbon tram pass","price":"€6.40"},'
                + '{"component":"Gauge","label":"Budget us')
    var shown = partial_ui(half, cat)
    assert_true(shown.find('"PriceTag"').or_else(-1) >= 0 and shown.find("Skeleton").or_else(-1) >= 0 and shown.find('"Gauge"').or_else(-1) < 0, shown)
    var pv = GenUi(shown, 10_000, 100, kit=cat)
    assert_equal(pv.problem, "")
    assert_equal(tagged(pv.view(blank, 0), OWN_TAG + "PriceTag"), 1, "the preview shows the composed component")
    assert_true(partial_ui(half).find('"PriceTag"').or_else(-1) < 0, "without the app's catalog it would be a placeholder")
    var more = half + 'ed","value":72,'  # (a number is whole once something follows it)
    var shown2 = partial_ui(more, cat)
    assert_true(shown2.find('"Gauge"').or_else(-1) >= 0 and shown2.find('"value":72').or_else(-1) >= 0, shown2)
    var pv2 = GenUi(shown2, 10_000, 100, kit=cat)
    assert_equal(pv2.problem, "")
    assert_equal(tagged(pv2.view(blank, 0), OWN_TAG + "Gauge"), 1, "the drawn component as soon as its required props are whole")
    var early = partial_ui('{"ui":{"component":"PriceTag","name":"Lis', cat)
    assert_true(early.find("Skeleton").or_else(-1) >= 0 and early.find("PriceTag").or_else(-1) < 0, early)
    print("partial: ok " + shown)

    # --- the chat's bookkeeping (mojoui.agentui.Screens) previews and shows with the app's catalog ---
    var screens = Screens(30_000, 3000)
    screens.kit = cat.copy()
    var p = screens.preview_of(half, 0)
    assert_equal(p.problem, "")
    assert_equal(tagged(p.view(blank, 0), OWN_TAG + "PriceTag"), 1)
    print("screens: ok")

    # ---- review round 1 ----
    # describe_components: arguments past MAX_BYTES refused; unknown names said once each, at most MAX_DESCRIBE of them
    var asked = String('{"names":[')
    for i in range(500):
        asked += ("," if i > 0 else "") + '"Nope' + String(i % 30) + '"'
    asked += "]}"
    var dj = Json.parse(describe(asked, cat))
    assert_equal(dj.size(dj.get(0, "unknown")), MAX_DESCRIBE, "unknown names capped and each once: " + dj.dump(dj.get(0, "unknown")))
    assert_equal(dj.text(dj.at(dj.get(0, "unknown"), 0)), "Nope0")
    var huge = String('{"names":["')
    for _ in range(4000):
        huge += "ABCDEFGHIJ"
    huge += '"]}'
    var dh = describe(huge, cat)
    assert_true(dh.startswith('{"error"') and dh.find("too big").or_else(-1) >= 0, "describe refuses arguments past MAX_BYTES: " + dh)
    # filling in: a template that repeats ${children}, nested by the agent, is refused before it grows (not after)
    var blow = Catalog()
    blow.compose("Twice", "its children eight times", [kids()],
                 '{"component":"VStack","children":["${children}","${children}","${children}","${children}","${children}","${children}","${children}","${children}"]}')
    var leaves = String("")
    for i in range(50):
        leaves += ("," if i > 0 else "") + '{"component":"Text","text":"leaf ' + String(i) + '"}'
    var nest = '{"component":"Twice","children":[' + leaves + "]}"
    for _ in range(3):
        nest = '{"component":"Twice","children":[' + nest + "]}"
    var t0 = now_ns()
    var bw = checked('{"ui":' + nest + "}", blow)
    var blow_ms = Float64(now_ns() - t0) / 1e6
    assert_true(bw[0].startswith("too big"), "an 8^4 blow-up refused: " + bw[0])
    assert_true(blow_ms < 100.0, "and refused early (before the fix: 356 ms, refused only by the walk): " + String(blow_ms) + " ms")
    # a composed component whose template's root is itself composed: one $own (the outer name)
    var two = Catalog()
    two.compose("Inner", "a chip", [text("t", 20, True)], '{"component":"Chip","text":"${t}"}')
    two.compose("Outer", "an inner chip", [text("t", 20, True)], '{"component":"Inner","t":"${t}"}')
    var oc = checked('{"ui":{"component":"Outer","t":"hi"}}', two)
    assert_equal(oc[0], "")
    var first_own = oc[1].find('"$own"').or_else(-1)
    assert_true(first_own >= 0 and oc[1].find('"$own"', first_own + 1).or_else(-1) < 0, "one $own key: " + oc[1])
    assert_true(oc[1].find('"$own":"Outer"').or_else(-1) >= 0, oc[1])
    # (finding 12, rejected: P_NUMBERS has no minimum, so an empty sample list is valid; a numbers slot into Sparkline composes)
    var spark = Catalog()
    spark.compose("Trend", "a trend line", [numbers("values", 50, True)], '{"component":"Sparkline","values":"${values}"}')
    assert_equal(validate('{"ui":{"component":"Trend","values":[1]}}', spark), "", "one value is a valid Sparkline")
    print("review round 1: ok (describe capped, blow-up refused in " + String(blow_ms) + " ms, one $own, numbers slot)")
    print("TEST_GENUI_CUSTOM: PASS")
