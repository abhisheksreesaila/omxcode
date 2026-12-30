# Goal 106 M3: A2UI v1.0 (mojoui.a2ui) through the same catalog as render_ui. Every official sample stream in
# tests/fixtures/a2ui (copied from the A2UI repo: SOURCE.md) renders with no refusal; the data model is bound (an update
# changes a bound text, an input's edit changes the data model); a surface is created, updated and deleted; a button's
# action comes back as the spec's client event; unknown catalogs and components are refused (the spec's errors, no
# fallback); both component-key spellings are read (D-10604); and CopilotKit 2.0's AG-UI activities carry it (D-10605),
# with the action going back in the next RunAgentInput as CopilotKit sends it.
# Prints `G106 {"rendered": {<fixture>: {"components": n, "refused": ""}}}` for docs/goals/106-check.py (m3).
# Goal 106 C7 (docs/goals/106-check.py c7) adds four cases, each printing `<name>: ok`: `checks enforced` (the spec's own
# button_checks and checkable_components cases, tests/fixtures/a2ui/cases: a failing check's message under its input, a
# Button whose checks fail disabled and silent), `vertical divider`, `image url` (off: nothing fetched; on: a PNG from a
# local server this test starts, drawn; past the size cap: refused) and `inline catalog` (the app's own components, one
# composed and one drawn, advertised only when the agent accepts inline catalogs, validated against the official
# catalog_definition.json / renderer_capabilities.json by scripts/a2ui_catalog_check.py, and drawn on their catalogId).
#   scripts/mxbuild.sh tests/test_a2ui.mojo -o build/g106/tests/test_a2ui && build/g106/tests/test_a2ui
from std.os import listdir, makedirs, getenv, setenv
from std.os.path import exists
from std.testing import assert_equal, assert_true, assert_false
from mojoui.json import Json, json_string, J_OBJECT
from mojoui.a2ui import A2ui, BASIC_CATALOG, ACTIVITY_SURFACE, format_date, action_message, fixed_text, number_text, a2ui_regex, RegexCache, image_kind, image_dir
from mojoui.pngread import decode_png
from mojoui.pixelcap import pixels_problem
from mojoui.devicefile import is_file, read_bytes, path_exists
from mojoui.shared import make_dir
from mojoui.clock import now_ns as clock_ns
from mojoui.view import DIVIDER, CANVAS, DIVIDER_VERTICAL, BUTTON_DISABLED, TONE_WARN, Canvas, VStack, CAPTION, START, SPACE_XS
from mojoui.genui import Catalog, Drawn, Props, Spec, text, number, OWN_TAG
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.text import Font
from mojoui.draw import circle
from mojoui.png import encode_png
from mojoui.process import Process
from mojoui import libc
from themes.omxqua import omxqua
from mojoui.agui import LocalAgent, EV_ACTIVITY, Agent
from mojoui.clock import now_ns
from mojoui.agentchat import AgentChat
from mojoui.view import View, Text, TEXT, BUTTON, FIELD, SEGMENTED
from mojoui.app import Event

comptime FIXTURES = "tests/fixtures/a2ui"


def messages(name: String, text: String) raises -> List[String]:
    """A fixture's messages: one per line (.jsonl), or a gallery example's "messages" list."""
    var out = List[String]()
    if name.endswith(".jsonl"):
        for line in text.splitlines():
            if String(line).strip().byte_length() > 0:
                out.append(String(line))
        return out^
    var j = Json.parse(text)
    var m = j.get(0, "messages")
    for i in range(j.size(m)):
        out.append(j.dump(j.at(m, i)))
    return out^


def says(v: View, words: String) -> Bool:
    for ref n in v.nodes:
        if n.text.find(words).or_else(-1) >= 0:
            return True
    return False


def tagged_at(v: View, tag: String) -> Int:
    for i in range(len(v.nodes)):
        if v.nodes[i].name == tag:
            return i
    return -1


def inner(v: View, at: Int, kind: Int) -> Int:
    """The first node of `kind` at or under node `at` (a labelled field: the field inside its column)."""
    if at < 0:
        return -1
    if v.nodes[at].kind == kind:
        return at
    for c in v.nodes[at].children:
        var f = inner(v, c, kind)
        if f >= 0:
            return f
    return -1


def text_of(v: View, tag: String, kind: Int = TEXT) -> String:
    var at = inner(v, tagged_at(v, tag), kind)
    return v.nodes[at].text if at >= 0 else "(no view tagged " + tag + ")"


def msg_of(v: View, tag: String, kind: Int) -> Int:
    var at = inner(v, tagged_at(v, tag), kind)
    return v.nodes[at].msg if at >= 0 else -1


def first_live(a: A2ui) -> Int:
    for k in range(len(a.surfaces)):
        if a.live(k):
            return k
    return -1


def all_views(a: A2ui) -> View:
    var k = first_live(a)
    return a.view(k) if k >= 0 else Text("")


struct Recorder(LocalAgent, Movable):
    """An in-process agent: run 1 sends a surface as CopilotKit 2.0's activities (a snapshot with createSurface, then a
    delta per operation); later runs only keep their input (the action comes back in it)."""

    var inputs: List[String]

    def __init__(out self):
        self.inputs = List[String]()

    def respond(mut self, input: String) -> List[String]:
        self.inputs.append(input)
        var out = List[String]()
        out.append('{"type":"RUN_STARTED","threadId":"t","runId":"r' + String(len(self.inputs)) + '"}')
        if len(self.inputs) == 1:
            var create = '{"version":"1.0","createSurface":{"surfaceId":"plans","catalogId":"' + BASIC_CATALOG + '","sendDataModel":true}}'
            out.append('{"type":"ACTIVITY_SNAPSHOT","messageId":"genui:plans","activityType":"generative-ui-surface","replace":true,"content":{"surfaceId":"plans","target":"chat","catalogId":"'
                       + BASIC_CATALOG + '","operations":[' + create + '],"status":"streaming","rejected":[]}}')
            var comps = ('{"version":"1.0","updateComponents":{"surfaceId":"plans","components":[{"id":"root","component":"Card","child":"col"},'
                         + '{"id":"col","component":"Column","children":["who","go"]},{"id":"who","component":"Text","text":{"@path":"/plan"}},'
                         + '{"id":"go","component":"Button","child":"go_label","variant":"primary","action":{"event":{"name":"choose_plan","context":{"plan":{"@path":"/plan"},"seats":12}}}},'
                         + '{"id":"go_label","component":"Text","text":"Choose"}]}}')
            out.append('{"type":"ACTIVITY_DELTA","messageId":"genui:plans","activityType":"generative-ui-surface","patch":[{"op":"add","path":"/operations/-","value":' + comps + "}]}")
            var data = '{"version":"1.0","updateDataModel":{"surfaceId":"plans","path":"/plan","value":"Team"}}'
            out.append('{"type":"ACTIVITY_DELTA","messageId":"genui:plans","activityType":"generative-ui-surface","patch":[{"op":"add","path":"/operations/-","value":' + data
                       + '},{"op":"replace","path":"/status","value":"ready"}]}')
        out.append('{"type":"RUN_FINISHED","threadId":"t","runId":"r' + String(len(self.inputs)) + '"}')
        return out^


struct Dot(Drawn):
    """An app's drawn component for the inline catalog case: a filled dot in the first data colour."""

    @staticmethod
    def spec() -> Spec:
        return Spec("Dot", "a filled dot with a label", [text("label", 40, True), number("size", 8, 60)])

    @staticmethod
    def view(props: Props, canvas: Int, version: Int) -> View:
        return VStack(Text(props.text("label"), style=CAPTION), Canvas(canvas, version).fill().height(60), spacing=SPACE_XS).align(START).fill()

    @staticmethod
    def draw(props: Props, mut surface: Surface, palette: Palette, font: Font):
        surface.fill(palette.card)
        circle(surface, Float64(surface.width) / 2, Float64(surface.height) / 2, 20 * surface.scale, palette.data(0))


def node_at(v: View, tag: String, kind: Int) -> Int:
    return inner(v, tagged_at(v, tag), kind)


def kinds_with(v: View, kind: Int, value: Int) -> Int:
    var n = 0
    for ref x in v.nodes:
        if x.kind == kind and x.value == value:
            n += 1
    return n


def wait_images(mut a: A2ui, seconds: Int = 20) -> Bool:
    """Polls until no image is on its way (True) or the time is up."""
    for _ in range(seconds * 50):
        _ = a.poll()
        if not a.fetching():
            return True
        _ = libc.poll(0, 0, 20)
    return False


def refused(mut a: A2ui, msg: String, words: String) raises:
    var why = a.apply(msg)
    assert_true(why.find(words).or_else(-1) >= 0, "refused with '" + words + "': got '" + why + "'")


def main() raises:
    # ---- every official sample renders ----
    var names = listdir(FIXTURES)
    sort(names)
    var rendered = String("")
    var count = 0
    for name in names:
        if not (name.endswith(".json") or name.endswith(".jsonl")):
            continue
        var text: String
        with open(String(FIXTURES) + "/" + name, "r") as f:
            text = f.read()
        var a = A2ui(40_000, 3000)
        var first = String("")
        for ref m in messages(name, text):
            var why = a.apply(m)
            if why != "" and first == "":
                first = why
            for k in range(len(a.surfaces)):  # (every surface on screen after every message: views build, nothing refused)
                if a.live(k):
                    _ = a.view(k)
                    if a.surfaces[k].problem != "" and first == "":
                        first = a.surfaces[k].problem
        var most = 0
        for ref s in a.surfaces:
            most = max(most, s.most)
        print(name + ": " + String(most) + " components" + ((" REFUSED " + first) if first != "" else String("")))
        rendered += ("," if count > 0 else "") + json_string(name) + ':{"components":' + String(most) + ',"refused":' + json_string(first) + "}"
        count += 1
    assert_true(count >= 3, "at least three fixtures")

    # ---- the contact form: created, updated, data bound both ways, a click's event, deleted ----
    var text: String
    with open(String(FIXTURES) + "/contact_form_example.jsonl", "r") as f:
        text = f.read()
    var lines = messages("contact_form_example.jsonl", text)
    var a = A2ui(40_000, 3000)
    assert_equal(a.apply(lines[0]), "", "createSurface")
    assert_equal(a.count(), 1, "one surface")
    assert_equal(a.apply(lines[1]), "", "updateComponents")
    var v = all_views(a)
    assert_true(says(v, "Contact Us"), "the heading shows")
    assert_true(says(v, "Send Message"), "the button's words show")
    assert_equal(a.apply(lines[2]), "", "updateDataModel")
    v = all_views(a)
    assert_equal(text_of(v, "a2ui:contact_form_1:first_name_field", FIELD), "John", "the first-name field shows /contact/firstName")
    # an edit on screen goes into the data model
    var field = msg_of(v, "a2ui:contact_form_1:last_name_field", FIELD)
    assert_true(field >= 0, "the last-name field has a message")
    assert_equal(a.handle(Event(field, "Smith", 0)), "", "an edit is no action")
    assert_equal(a.surfaces[0].data.text_at("/contact/lastName"), "Smith", "the edit reached the data model")
    # the button's action, clicked
    v = all_views(a)
    var button = msg_of(v, "a2ui:contact_form_1:submit_button", BUTTON)
    var ev = a.handle(Event(button, "", 0))
    print("CLICK: " + ev)
    var j = Json.parse(ev)
    assert_equal(j.text(j.get(0, "version")), "1.0", "the event's version")
    var act = j.get(0, "action")
    assert_equal(j.text(j.get(act, "name")), "submitContactForm", "the action's name")
    assert_equal(j.text(j.get(act, "surfaceId")), "contact_form_1", "its surface")
    assert_equal(j.text(j.get(act, "sourceComponentId")), "submit_button", "its component")
    assert_true(j.text(j.get(act, "timestamp")).endswith("Z") and j.text(j.get(act, "timestamp")).byte_length() == 24, "an ISO 8601 UTC timestamp")
    var ctx = j.get(act, "context")
    assert_equal(j.text(j.get(ctx, "formId")), "contact_form_1", "a literal in the context")
    assert_true(j.flag(j.get(ctx, "isNewsletterSubscribed")), "a bound value in the context")
    assert_equal(j.text(j.get(ctx, "clientTime")), "Mon Feb 2, 2026 3:17 PM", "a function in the context (formatDate)")
    assert_equal(a.apply(lines[3]), "", "deleteSurface")
    assert_equal(a.count(), 0, "the surface is gone")
    refused(a, '{"version":"1.0","updateDataModel":{"surfaceId":"contact_form_1","path":"/x","value":1}}', "no surface")

    # ---- a data-model update changes a bound text; templates repeat over a list ----
    with open(String(FIXTURES) + "/child-list-template.json", "r") as f:
        text = f.read()
    var b = A2ui(40_000, 3000)
    for ref m in messages("child-list-template.json", text):
        assert_equal(b.apply(m), "", "child-list-template applies")
    v = all_views(b)
    assert_equal(text_of(v, "a2ui:gallery-child-list-template:item_name:1"), "Banana", "item 1's bound name")
    assert_equal(text_of(v, "a2ui:gallery-child-list-template:item_qty:2"), "20", "item 2's bound number")
    assert_equal(b.apply('{"version":"1.0","updateDataModel":{"surfaceId":"gallery-child-list-template","path":"/items/1/name","value":"Blueberry"}}'), "", "a data update")
    v = all_views(b)
    assert_equal(text_of(v, "a2ui:gallery-child-list-template:item_name:1"), "Blueberry", "the bound text changed with the data model")
    assert_false(says(v, "Banana"), "the old value is gone")
    assert_equal(b.apply('{"version":"1.0","updateDataModel":{"surfaceId":"gallery-child-list-template","path":"/items/-","value":{"name":"Date","quantity":1}}}'), "", "an item appended")
    assert_true(says(all_views(b), "Date"), "the template grew with the list")
    assert_equal(b.apply('{"version":"1.0","updateDataModel":{"surfaceId":"gallery-child-list-template","path":"/items/0"}}'), "", "no value removes")
    assert_false(says(all_views(b), "Apple"), "the removed item is gone")

    # ---- refusals: the spec's errors, no fallback ----
    var c = A2ui(40_000, 3000)
    refused(c, '{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"https://example.com/other/catalog.json"}}', "isn't supported")
    assert_true(c.errors[len(c.errors) - 1].find('"VALIDATION_FAILED"').or_else(-1) >= 0, "the agent hears VALIDATION_FAILED: " + c.errors[len(c.errors) - 1])
    assert_equal(c.count(), 0, "no surface for an unknown catalog")
    assert_equal(c.apply('{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"' + BASIC_CATALOG + '"}}'), "", "the basic catalog")
    refused(c, '{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"' + BASIC_CATALOG + '"}}', "exists")
    assert_true(c.errors[len(c.errors) - 1].find("INTEGRITY_ERROR").or_else(-1) >= 0, "a second createSurface: INTEGRITY_ERROR")
    refused(c, '{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Carousel"}]}}', "unknown component")
    refused(c, '{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Text","text":"x","@catalogId":"acme/x@1"}]}}', "isn't supported")
    refused(c, '{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Text","text":"x","catalogId":"acme/x@1"}]}}', "isn't supported")
    refused(c, '{"version":"0.9","updateComponents":{"surfaceId":"s1","components":[]}}', "1.0 only")
    # both spellings of the envelope keys (D-10604)
    assert_equal(c.apply('{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Column","children":["a","b"]},'
                         + '{"id":"a","component":"Text","text":"old keys","accessibility":{"label":"A"},"checks":[],"catalogId":"' + BASIC_CATALOG + '"},'
                         + '{"id":"b","component":"Text","text":"new keys","@accessibility":{"label":"B"},"@checks":[],"@catalogId":"' + BASIC_CATALOG + '"}]}}'), "", "both key spellings")
    v = all_views(c)
    assert_true(says(v, "old keys") and says(v, "new keys"), "both show")
    # a cycle refused, not hung
    _ = c.apply('{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Card","child":"loop"},{"id":"loop","component":"Card","child":"root"}]}}')
    assert_true(c.surfaces[first_live(c)].problem.find("inside itself").or_else(-1) >= 0, "a cycle is refused: " + c.surfaces[first_live(c)].problem)
    assert_equal(format_date("2026-01-16T14:30:00Z", "EEEE, d MMMM 'at' HH:mm"), "Friday, 16 January at 14:30", "formatDate")
    assert_equal(action_message('{"version":"1.0","action":{"name":"choose_plan","surfaceId":"s","sourceComponentId":"b","timestamp":"t","context":{"seats":12}}}', ""),
                 "Choose plan\n\nseats: 12", "CopilotKit's words for an action")

    # ---- review round 1 ----
    # 1. a template that names itself: formatString → ${/x} → the same template, bounded (no stack overflow)
    var r = A2ui(40_000, 3000)
    var loop = "${formatString(value: ${/x})}"
    assert_equal(r.apply('{"version":"1.0","createSurface":{"surfaceId":"loop","catalogId":"' + BASIC_CATALOG + '","dataModel":{"x":' + json_string(loop) + "}}}"), "")
    var t0 = now_ns()
    _ = r.apply('{"version":"1.0","updateComponents":{"surfaceId":"loop","components":[{"id":"root","component":"Text","text":{"@call":"formatString","args":{"value":{"@path":"/x"}}}}]}}')
    _ = all_views(r)
    var fanout = String("")  # (eight self-references a level: the step budget, not 8^8 evaluations)
    for _ in range(8):
        fanout += loop
    _ = r.apply('{"version":"1.0","updateDataModel":{"surfaceId":"loop","path":"/x","value":' + json_string(fanout) + "}}")
    _ = all_views(r)
    var deep = String("")  # (${${${…/x…}}}: expression() inside expression(), 5,000 deep)
    for _ in range(5000):
        deep += "${"
    deep += "/x"
    for _ in range(5000):
        deep += "}"
    _ = r.apply('{"version":"1.0","updateComponents":{"surfaceId":"loop","components":[{"id":"root","component":"Text","text":{"@call":"formatString","args":{"value":' + json_string(deep) + "}}}]}}")
    _ = all_views(r)
    var loop_ms = Float64(now_ns() - t0) / 1e6
    assert_true(loop_ms < 2000.0, "self-referring templates end quickly: " + String(loop_ms) + " ms")
    assert_equal(r.count(), 1, "the surface is still there")
    print("recursion bounded: " + String(loop_ms) + " ms")
    # review round 2: the depth bound itself holds (a local counter once shadowed it): a chain of templates, each naming
    # the next path, reaches its end when short and stops (null, so not "end") when longer than MAX_EVAL_DEPTH allows
    for levels in [2, 12]:
        var chain = A2ui(40_000, 3000)
        var model = String("{")
        for k in range(1, levels):
            model += '"a' + String(k) + '":' + json_string("${formatString(value: ${/a" + String(k + 1) + "})}") + ","
        model += '"a' + String(levels) + '":"end"}'
        assert_equal(chain.apply('{"version":"1.0","createSurface":{"surfaceId":"c","catalogId":"' + BASIC_CATALOG + '","dataModel":' + model
                                 + ',"components":[{"id":"root","component":"Text","text":{"@call":"formatString","args":{"value":{"@path":"/a1"}}}}]}}'), "")
        if levels == 2:
            assert_true(says(all_views(chain), "end"), "a short chain reaches its end")
        else:
            assert_true(not says(all_views(chain), "end"), "12 nested templates stop at the depth bound")
    print("depth bound: ok")
    # review round 2: formatNumber's defaults never strip an exponent's zeros; an agent's huge or NaN decimals are clamped
    var fx = A2ui(40_000, 3000)
    assert_equal(fx.apply('{"version":"1.0","createSurface":{"surfaceId":"f","catalogId":"' + BASIC_CATALOG + '","dataModel":{"v":1.5e20},"components":[{"id":"root","component":"Column","children":["a","b"]},'
                          + '{"id":"a","component":"Text","text":{"@call":"formatNumber","args":{"value":{"@path":"/v"}}}},'
                          + '{"id":"b","component":"Text","text":{"@call":"formatNumber","args":{"value":12.5,"decimals":1e300}}}]}}'), "")
    var fv = all_views(fx)
    assert_true(says(fv, number_text(1.5e20)) or says(fv, "150,000,000,000,000,000,000"), "1.5e20 keeps its size")
    assert_true(says(fv, "12.5000000000"), "decimals 1e300 clamped to 10 places (an overflowed Int would fall back to 12.5)")
    print("format numbers: ok")
    # 3. a createSurface refused for its components leaves nothing: the same id can be sent again
    var z = A2ui(40_000, 3000)
    refused(z, '{"version":"1.0","createSurface":{"surfaceId":"z1","catalogId":"' + BASIC_CATALOG + '","components":[{"id":"root","component":"Carousel"}]}}', "unknown component")
    assert_equal(z.count(), 0, "no half-made surface")
    assert_equal(z.apply('{"version":"1.0","createSurface":{"surfaceId":"z1","catalogId":"' + BASIC_CATALOG + '","components":[{"id":"root","component":"Text","text":"second try"}]}}'), "",
                 "the same surfaceId again: no INTEGRITY_ERROR")
    assert_true(says(all_views(z), "second try"))
    # 10. formatNumber past an Int64's reach: written as a number, not overflowed
    assert_equal(fixed_text(1234.5, 2, True), "1,234.50")
    assert_equal(fixed_text(1e300, 2, True), number_text(1e300), "1e300 with 2 places")
    assert_equal(fixed_text(-9.3e16, 2, False), number_text(-9.3e16), "past 2^63 once scaled")
    assert_equal(fixed_text(9.2e16, 1, False), "92000000000000000.0", "just inside")
    var big_n = A2ui(40_000, 3000)
    assert_equal(big_n.apply('{"version":"1.0","createSurface":{"surfaceId":"n","catalogId":"' + BASIC_CATALOG + '","dataModel":{"v":1e300},"components":[{"id":"root","component":"Text","text":{"@call":"formatCurrency","args":{"value":{"@path":"/v"}}}}]}}'), "")
    assert_true(says(all_views(big_n), "$" + number_text(1e300)), "formatCurrency of 1e300")
    # 11. the version is required; createSurface has no theme (agent_to_renderer.json: additionalProperties false)
    var vz = A2ui(40_000, 3000)
    refused(vz, '{"createSurface":{"surfaceId":"v1","catalogId":"' + BASIC_CATALOG + '"}}', "needs")
    assert_true(vz.errors[len(vz.errors) - 1].find('"/version"').or_else(-1) >= 0, "VALIDATION_FAILED at /version")
    refused(vz, '{"version":1.0,"createSurface":{"surfaceId":"v1","catalogId":"' + BASIC_CATALOG + '"}}', "1.0 only")
    refused(vz, '{"version":"1.0","createSurface":{"surfaceId":"v1","catalogId":"' + BASIC_CATALOG + '","theme":{"primaryColor":"#00f"}}}', "removed in A2UI v1.0")
    assert_equal(vz.count(), 0)
    # 11. an ACTIVITY_DELTA's add at an explicit index: the end is an append, inside is refused
    var dd = A2ui(40_000, 3000)
    assert_equal(dd.activity(ACTIVITY_SURFACE, "genui:d1", '{"operations":[{"version":"1.0","createSurface":{"surfaceId":"d1","catalogId":"' + BASIC_CATALOG + '"}}]}', 0), 0)
    assert_equal(dd.delta(ACTIVITY_SURFACE, "genui:d1", '[{"op":"add","path":"/operations/1","value":{"version":"1.0","updateComponents":{"surfaceId":"d1","components":[{"id":"root","component":"Text","text":"by index"}]}}}]', 0),
                 0, "an add at /operations/1 after one operation is the next one")
    assert_true(says(all_views(dd), "by index"))
    assert_equal(dd.delta(ACTIVITY_SURFACE, "genui:d1", '[{"op":"add","path":"/operations/0","value":{"version":"1.0","updateComponents":{"surfaceId":"d1","components":[{"id":"root","component":"Text","text":"inserted"}]}}}]', 0),
                 1, "an insertion before what was applied is refused")
    assert_false(says(all_views(dd), "inserted"))
    assert_equal(dd.delta(ACTIVITY_SURFACE, "genui:d1", '[{"op":"add","path":"/operations/-","value":{"version":"1.0","updateDataModel":{"surfaceId":"d1","path":"/a","value":1}}}]', 0), 0, "- still appends")
    # 11. Agent.clear: a new thread doesn't carry the last thread's activity
    var ag = Agent("http://unused/", 1, 2)
    ag.activity_type = ACTIVITY_SURFACE
    ag.activity_id = "genui:x"
    ag.activity_json = "{}"
    ag.activity_delta = True
    ag.clear("t2")
    assert_true(ag.activity_type == "" and ag.activity_id == "" and ag.activity_json == "" and not ag.activity_delta, "clear resets the activity")
    print("review round 1: ok")

    # ---- over AG-UI as CopilotKit 2.0 sends it, and the action back the same way ----
    var chat = AgentChat[]("http://unused/", base=20_000, canvas_base=2000)
    chat.speak_a2ui()
    var agent = Recorder()
    chat.agent.say("Pick a plan")
    chat.run_local(agent)
    assert_equal(chat.a2ui.count(), 1, "the activity made a surface")
    var cv = chat.view()
    assert_equal(text_of(cv, "a2ui:plans:who"), "Team", "the surface shows in the chat, bound to its data model")
    var first_in = Json.parse(agent.inputs[0])
    var ui = first_in.get(first_in.get(first_in.get(0, "forwardedProps"), "copilotkit"), "ui")
    assert_equal(first_in.text(first_in.at(first_in.get(first_in.get(ui, "1.0"), "supportedCatalogIds"), 0)), BASIC_CATALOG, "every run names the basic catalog")
    _ = chat.update(Event(msg_of(cv, "a2ui:plans:go", BUTTON), "", 0))  # (the click: the chat posts the next run over HTTP)
    var reqs = chat.requests()
    assert_equal(len(reqs), 1, "the click started a run")
    print("RUN AFTER CLICK: " + reqs[0].body)
    var sent = Json.parse(reqs[0].body)
    var msgs = sent.get(0, "messages")
    var said = sent.at(msgs, sent.size(msgs) - 1)
    assert_equal(sent.text(sent.get(said, "role")), "user", "a visible user message")
    assert_equal(sent.text(sent.get(said, "content")), "Choose\n\nplan: Team\nseats: 12", "CopilotKit's words: the button's, then the context")
    var ext = sent.get(sent.get(sent.get(sent.get(sent.get(0, "forwardedProps"), "copilotkit"), "ui"), "metadata"), "extensions")
    var ca = sent.get(sent.get(ext, "copilotkit_action"), "action")
    assert_equal(sent.text(sent.get(ca, "name")), "choose_plan", "copilotkit_action carries the A2UI action")
    assert_equal(sent.text(sent.get(sent.get(ca, "context"), "plan")), "Team", "with its bound context")
    var dm = sent.get(sent.get(sent.get(sent.get(0, "forwardedProps"), "a2uiRendererDataModel"), "surfaces"), "plans")
    assert_equal(sent.text(sent.get(dm, "plan")), "Team", "sendDataModel: the data model goes with it")
    print("A2UI over AG-UI: surface shown, action sent")
    c7_checks()
    c7_divider()
    c7_images()
    c7_inline()
    c7_segmented_none()
    review_checks()
    print('G106 {"rendered": {' + rendered + "}}")
    print("all passed")


# ---- goal 106 C7 ----------------------------------------------------------------------------------------------------

def spec_case(file: String, description: String) raises -> String:
    """A valid case's message from the spec's own test cases (tests/fixtures/a2ui/cases)."""
    var text: String
    with open(String(FIXTURES) + "/cases/" + file, "r") as f:
        text = f.read()
    var j = Json.parse(text)
    var t = j.get(0, "tests")
    for i in range(j.size(t)):
        var c = j.at(t, i)
        if j.text(j.get(c, "description")) == description:
            assert_true(j.flag(j.get(c, "valid")), description + " is a valid case")
            return j.dump(j.get(c, "data"))
    raise Error("no case " + description + " in " + file)


def c7_checks() raises:
    # every valid case of the spec's button_checks renders; btn1's checks (terms and an email or a phone) decide it
    var text: String
    with open(String(FIXTURES) + "/cases/button_checks.json", "r") as f:
        text = f.read()
    var cj = Json.parse(text)
    var tests_ = cj.get(0, "tests")
    var b = A2ui(40_000, 3000)
    assert_equal(b.apply('{"version":"1.0","createSurface":{"surfaceId":"test_surface","catalogId":"' + BASIC_CATALOG + '","dataModel":{"formData":{}}}}'), "")
    var valid = 0
    for i in range(cj.size(tests_)):
        var tc = cj.at(tests_, i)
        if cj.flag(cj.get(tc, "valid")):
            assert_equal(b.apply(cj.dump(cj.get(tc, "data"))), "", cj.text(cj.get(tc, "description")))
            valid += 1
    assert_equal(valid, 4, "button_checks has four valid cases")
    assert_equal(b.apply('{"version":"1.0","updateComponents":{"surfaceId":"test_surface","components":[{"id":"root","component":"Column","children":["btn1","btn_primary","btn_dn"]}]}}'), "")
    var v = all_views(b)
    var btn = node_at(v, "a2ui:test_surface:btn1", BUTTON)
    assert_true(btn >= 0, "btn1 is on screen")
    assert_equal(v.nodes[btn].value, BUTTON_DISABLED, "its checks fail with no terms: disabled")
    assert_equal(v.nodes[node_at(v, "a2ui:test_surface:btn_primary", BUTTON)].value, 0, "a button with no checks stays enabled")
    assert_equal(b.handle(Event(v.nodes[btn].msg, "", 0)), "", "a press on it sends nothing")
    assert_equal(b.press("test_surface", "btn1"), "", "nor does press()")
    assert_equal(b.apply('{"version":"1.0","updateDataModel":{"surfaceId":"test_surface","path":"/formData","value":{"terms":true,"phone":"5550100"}}}'), "")
    v = all_views(b)
    btn = node_at(v, "a2ui:test_surface:btn1", BUTTON)
    assert_equal(v.nodes[btn].value, 0, "terms and a phone: enabled")
    var ev = b.handle(Event(v.nodes[btn].msg, "", 0))
    assert_true(ev.find('"name":"submit"').or_else(-1) >= 0, "now its press sends the action: " + ev)
    assert_equal(b.apply('{"version":"1.0","updateDataModel":{"surfaceId":"test_surface","path":"/formData/terms"}}'), "")  # (no value: the key is removed; `required` passes false itself)
    assert_equal(all_views(b).nodes[node_at(all_views(b), "a2ui:test_surface:btn1", BUTTON)].value, BUTTON_DISABLED, "terms removed again: disabled again")
    # the older `checks` spelling is enforced too
    assert_equal(b.apply('{"version":"1.0","updateComponents":{"surfaceId":"test_surface","components":[{"id":"root","component":"Column","children":["old"]},'
                         + '{"id":"old","component":"Button","child":"old_t","action":{"event":{"name":"go"}},"checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/nothing"}}},"message":"m"}]},'
                         + '{"id":"old_t","component":"Text","text":"Go"}]}}'), "")
    v = all_views(b)
    assert_equal(v.nodes[node_at(v, "a2ui:test_surface:old", BUTTON)].value, BUTTON_DISABLED, "`checks` (no @) disables too")

    # an input's failing check: its message under it in the warn tone, once it holds something or was edited
    var t = A2ui(40_000, 3000)
    assert_equal(t.apply('{"version":"1.0","createSurface":{"surfaceId":"test_surface","catalogId":"' + BASIC_CATALOG + '","dataModel":{"formData":{}}}}'), "")
    assert_equal(t.apply(spec_case("checkable_components.json", "TextField with valid checks")), "")
    assert_equal(t.apply('{"version":"1.0","updateComponents":{"surfaceId":"test_surface","components":[{"id":"root","component":"Column","children":["tf1"]}]}}'), "")
    v = all_views(t)
    assert_false(says(v, "Email is required"), "an empty, untouched field shows no error")
    assert_equal(t.apply('{"version":"1.0","updateDataModel":{"surfaceId":"test_surface","path":"/formData/email","value":"not-an-email"}}'), "")
    v = all_views(t)
    var note = tagged_at(v, "a2ui:test_surface:tf1:check")
    assert_true(note >= 0, "a bad email: the check's message is on screen")
    assert_equal(v.nodes[note].text, "Must be valid email", "the failing rule's message")
    assert_equal(v.nodes[note].kind, TEXT)
    assert_equal(v.nodes[note].style, CAPTION, "a caption")
    assert_equal(v.nodes[note].value, TONE_WARN, "in the warn tone (the theme's error role here)")
    var field = msg_of(v, "a2ui:test_surface:tf1", FIELD)
    _ = t.handle(Event(field, "", 0))  # (the person clears it: edited, so "required" now speaks)
    v = all_views(t)
    assert_equal(v.nodes[tagged_at(v, "a2ui:test_surface:tf1:check")].text, "Email is required", "cleared after an edit: the first failing rule")
    _ = t.handle(Event(msg_of(v, "a2ui:test_surface:tf1", FIELD), "ada@example.com", 0))
    v = all_views(t)
    assert_true(tagged_at(v, "a2ui:test_surface:tf1:check") < 0, "a good email: no message")
    # the spec's complex AND/OR/NOT case (regex through I-Regexp), and length
    var x = A2ui(40_000, 3000)
    assert_equal(x.apply('{"version":"1.0","createSurface":{"surfaceId":"test_1","catalogId":"' + BASIC_CATALOG + '","dataModel":{"formData":{"code":"9abc","pw":"short"}}}}'), "")
    assert_equal(x.apply(spec_case("checkable_components.json", "TextField with complex logic checks (AND/OR/NOT)")), "")
    assert_equal(x.apply(spec_case("checkable_components.json", "TextField with min/max length validation")), "")
    assert_equal(x.apply('{"version":"1.0","updateComponents":{"surfaceId":"test_1","components":[{"id":"root","component":"Column","children":["tf_complex","tf_len"]}]}}'), "")
    v = all_views(x)
    assert_true(says(v, "Code must start with letter or not start with number"), "9abc starts with a number")
    assert_true(says(v, "Password must be 8-64 characters"), "5 characters")
    assert_equal(x.apply('{"version":"1.0","updateDataModel":{"surfaceId":"test_1","path":"/formData","value":{"code":"Abc","pw":"long enough"}}}'), "")
    v = all_views(x)
    assert_false(says(v, "Code must start") or says(v, "Password must be"), "both pass now")
    assert_true(a2ui_regex("^\\d{10}$", "5550100123") and not a2ui_regex("^\\d{10}$", "555-0100") and a2ui_regex("b+", "abbc"), "A2UI regex anchors")
    # every valid checkable case renders with no refusal
    var ck: String
    with open(String(FIXTURES) + "/cases/checkable_components.json", "r") as f:
        ck = f.read()
    var kj = Json.parse(ck)
    var kt = kj.get(0, "tests")
    var shown = 0
    for i in range(kj.size(kt)):
        var tc = kj.at(kt, i)
        if not kj.flag(kj.get(tc, "valid")):
            continue
        var sid = kj.text(kj.get(kj.get(kj.get(tc, "data"), "updateComponents"), "surfaceId"))
        var one = A2ui(40_000, 3000)
        assert_equal(one.apply('{"version":"1.0","createSurface":{"surfaceId":"' + sid + '","catalogId":"' + BASIC_CATALOG + '"}}'), "")
        assert_equal(one.apply(kj.dump(kj.get(tc, "data"))), "", kj.text(kj.get(tc, "description")))
        var first = kj.text(kj.get(kj.at(kj.get(kj.get(kj.get(tc, "data"), "updateComponents"), "components"), 0), "id"))
        assert_equal(one.apply('{"version":"1.0","updateComponents":{"surfaceId":"' + sid + '","components":[{"id":"root","component":"Column","children":["' + first + '"]}]}}'), "")
        assert_equal(one.surfaces[first_live(one)].problem, "", kj.text(kj.get(tc, "description")) + " renders")
        shown += 1
    assert_equal(shown, 12, "checkable_components has twelve valid cases")
    print("checks enforced: ok")


def c7_divider() raises:
    var d = A2ui(40_000, 3000)
    assert_equal(d.apply('{"version":"1.0","createSurface":{"surfaceId":"dv","catalogId":"' + BASIC_CATALOG + '","components":['
                         + '{"id":"root","component":"Column","children":["row","flat","up"]},'
                         + '{"id":"row","component":"Row","children":["a","mid","b"]},{"id":"a","component":"Text","text":"left"},'
                         + '{"id":"mid","component":"Divider","axis":"vertical"},{"id":"b","component":"Text","text":"right"},'
                         + '{"id":"flat","component":"Divider"},{"id":"up","component":"Divider","axis":"vertical"}]}}'), "")
    var v = all_views(d)
    assert_equal(v.nodes[node_at(v, "a2ui:dv:mid", DIVIDER)].value, DIVIDER_VERTICAL, "axis vertical in a row: upright")
    assert_equal(v.nodes[node_at(v, "a2ui:dv:up", DIVIDER)].value, DIVIDER_VERTICAL, "axis vertical in a column: upright too")
    assert_equal(v.nodes[node_at(v, "a2ui:dv:flat", DIVIDER)].value, 0, "no axis: flat")
    print("vertical divider: ok")


def c7_images() raises:
    var dir = "build/g106/a2ui-images-test"
    makedirs(dir + "/www", exist_ok=True)
    makedirs(dir + "/cache", exist_ok=True)
    var px = List[UInt32](length=48 * 32, fill=UInt32(0xFF2040E0))  # (R E0, G 40, B 20: a red the theme never draws)
    with open(dir + "/www/red.png", "w") as f:
        f.write_bytes(Span(encode_png(px, 48, 32)))
    var port = 41000 + libc.getpid() % 9000
    var server = Process.start(["python3", "-m", "http.server", "--bind", "127.0.0.1", String(port), "--directory", dir + "/www"], dir + "/server.log")
    assert_true(server.wait_healthy("http://127.0.0.1:" + String(port) + "/red.png", 20_000), "the local image server answers: " + server.log_tail())
    var url = "http://127.0.0.1:" + String(port) + "/red.png?" + String(libc.getpid())  # (a URL this run alone uses: never a cached copy)
    var surface = ('{"version":"1.0","createSurface":{"surfaceId":"im","catalogId":"' + BASIC_CATALOG + '","components":['
                   + '{"id":"root","component":"Column","children":["pic"]},'
                   + '{"id":"pic","component":"Image","url":"' + url + '","description":"A red square","variant":"smallFeature"}]}}')
    # off (the default): nothing is fetched; the caption shows as before
    var off = A2ui(40_000, 3000)
    assert_equal(off.apply(surface), "")
    assert_false(off.fetching(), "off: nothing on its way")
    var ov = all_views(off)
    assert_true(says(ov, "A red square") and kinds_with(ov, CANVAS, 0) + kinds_with(ov, CANVAS, 1) == 0 and len(off.img_urls) == 0, "off: the caption, no picture, no fetch")
    # on: fetched off the UI thread, decoded, drawn as a Picture
    var on = A2ui(40_000, 3000)
    on.allow_images(1_000_000, dir + "/cache")
    assert_equal(on.apply(surface), "")
    assert_true(on.fetching(), "on: the image is on its way")
    assert_true(wait_images(on), "the image landed within 20 s")
    assert_equal(on.image_problem(url), "", "no problem")
    assert_true(on.img_files[0].endswith(".png") and path_exists(on.img_files[0]), "decoded from a copy named for its bytes (review M2): " + on.img_files[0])
    var v = all_views(on)
    var c = node_at(v, "a2ui:im:pic", CANVAS)
    assert_true(c >= 0, "on: a picture canvas where the Image is")
    var w = 200
    var h = 120
    var buf = List[UInt32](length=w * h, fill=0)
    var s = Surface(Int(buf.unsafe_ptr()), w, h, 1.0)
    var pal = omxqua(False).palette.copy()
    on.draw(v.nodes[c].style, s, pal)
    var mid = s.get(w // 2, h // 2)
    assert_true((mid & 0xFF) > 0xC0 and ((mid >> 8) & 0xFF) < 0x70 and ((mid >> 16) & 0xFF) < 0x50, "the picture is drawn: " + hex(mid))
    _ = len(buf)
    # past the cap: refused, the caption stays
    var small = A2ui(40_000, 3000)
    small.allow_images(64, dir + "/cache")
    assert_equal(small.apply(surface.replace("red.png?", "red.png?cap")), "")
    assert_true(wait_images(small), "the capped fetch ended")
    assert_true(small.image_problem(url.replace("red.png?", "red.png?cap")).find("larger than 64").or_else(-1) >= 0, "refused past the cap: " + small.image_problem(url.replace("red.png?", "red.png?cap")))
    assert_true(says(all_views(small), "A red square") and node_at(all_views(small), "a2ui:im:pic", CANVAS) < 0, "capped: the caption, no picture")
    # file:// and other schemes are never fetched
    var local = A2ui(40_000, 3000)
    local.allow_images(1_000_000, dir + "/cache")
    assert_equal(local.apply(surface.replace(url, "file:///etc/hostname")), "")
    assert_false(local.fetching(), "a file:// URL isn't fetched")
    # not a picture (its bytes say so, whatever the URL says): refused, and nothing of it stays in the cache
    with open(dir + "/www/notpic.png", "w") as f:
        f.write("hello, not a picture")
    var nurl = "http://127.0.0.1:" + String(port) + "/notpic.png?" + String(libc.getpid())
    var np = A2ui(40_000, 3000)
    np.allow_images(1_000_000, dir + "/cache")
    assert_equal(np.apply(surface.replace(url, nurl)), "")
    assert_true(wait_images(np), "the non-picture's fetch ended")
    assert_true(np.image_problem(nurl).find("not a picture").or_else(-1) >= 0, "refused by its bytes: " + np.image_problem(nurl))
    assert_false(path_exists(np.img_paths[0]), "its cache file is gone (review S5)")
    # a pixel bomb (a small PNG that declares 65535 × 65535): refused before anything that size is allocated
    with open(dir + "/www/bomb.png", "w") as f:
        f.write_bytes(Span(bomb_png()))
    var burl = "http://127.0.0.1:" + String(port) + "/bomb.png?" + String(libc.getpid())
    var bp = A2ui(40_000, 3000)
    bp.allow_images(1_000_000, dir + "/cache")
    assert_equal(bp.apply(surface.replace(url, burl)), "")
    assert_true(wait_images(bp), "the bomb's fetch and probe ended")
    print("PIXEL BOMB: " + bp.image_problem(burl))
    assert_true(bp.image_problem(burl).byte_length() > 0, "the bomb didn't decode")
    assert_true(says(all_views(bp), "A red square") and node_at(all_views(bp), "a2ui:im:pic", CANVAS) < 0, "bomb: the caption, no picture")
    assert_false(path_exists(bp.img_paths[0]) or path_exists(bp.img_files[0]), "the bomb's files are gone (review S5)")
    _ = server.stop(2000)
    print("image url: ok")


def c7_inline() raises:
    var kit = Catalog()
    kit.compose("Tag", "a name with a price beside it", [text("name", 60, True), text("price", 20, True)],
                '{"component":"HStack","children":[{"component":"Text","text":"${name}"},{"component":"Chip","text":"${price}"}]}')
    kit.add[Dot]()
    var a = A2ui(40_000, 3000)
    a.set_catalog(kit, "omxcode/test@1")
    var caps = Json.parse(a.capabilities())
    assert_true(caps.get(caps.get(0, "1.0"), "inlineCatalogs") < 0, "no inline catalog until the agent accepts one")
    var on_own = ('{"version":"1.0","createSurface":{"surfaceId":"own","catalogId":"omxcode/test@1","dataModel":{"price":"€6.40"},"components":['
                  + '{"id":"root","component":"Column","@catalogId":"' + BASIC_CATALOG + '","children":["tag","dot"]},'
                  + '{"id":"tag","component":"Tag","name":"Tram pass","price":{"@path":"/price"}},'
                  + '{"id":"dot","component":"Dot","label":"Status"}]}}')
    assert_true(a.apply(on_own).find("isn't supported").or_else(-1) >= 0, "its catalogId is refused while it isn't offered")
    assert_equal(a.agent_capabilities('{"1.0":{"supportedCatalogIds":["' + BASIC_CATALOG + '"],"acceptsInlineCatalogs":true}}'), "")
    var written = a.capabilities()
    caps = Json.parse(written)
    var v1 = caps.get(0, "1.0")
    var inl = caps.get(v1, "inlineCatalogs")
    assert_equal(caps.size(inl), 1, "one inline catalog once the agent accepts them")
    var comps = caps.get(caps.at(inl, 0), "components")
    assert_true(caps.get(comps, "Tag") >= 0 and caps.get(comps, "Dot") >= 0 and caps.size(comps) == 2, "both of the app's components, nothing else")
    assert_equal(caps.text(caps.get(caps.at(inl, 0), "catalogId")), "omxcode/test@1")
    # validated against the official schemas (catalog_definition.json, renderer_capabilities.json: tests/fixtures/a2ui/schema)
    makedirs("build/g106", exist_ok=True)
    with open("build/g106/a2ui-inline-capabilities.json", "w") as f:
        f.write(written)
    var check = Process.start(["pixi", "run", "python", "scripts/a2ui_catalog_check.py", "build/g106/a2ui-inline-capabilities.json"], "build/g106/a2ui-inline-check.log")
    while check.running():
        _ = libc.poll(0, 0, 50)
    var said = check.log_tail()
    assert_equal(check.exit_code(), 0, "the inline catalog validates: " + said)
    assert_true(said.find("OK 1 inline catalog(s), 2 components").or_else(-1) >= 0, said)
    print("INLINE CATALOG CHECK: " + String(said.strip()))
    # a surface on that catalog renders through the app's components (a basic Column mixed in by its @catalogId)
    assert_equal(a.apply(on_own), "", "on the inline catalog")
    var v = all_views(a)
    assert_equal(a.surfaces[first_live(a)].problem, "")
    assert_true(tagged_at(v, OWN_TAG + "Tag") >= 0 and tagged_at(v, OWN_TAG + "Dot") >= 0, "both drawn by the app's catalog")
    assert_true(says(v, "Tram pass") and says(v, "€6.40") and says(v, "Status"), "their props, the bound one too")
    var c = inner(v, tagged_at(v, OWN_TAG + "Dot"), CANVAS)
    var buf = List[UInt32](length=120 * 60, fill=0)
    var s = Surface(Int(buf.unsafe_ptr()), 120, 60, 1.0)
    var pal = omxqua(False).palette.copy()
    a.draw(v.nodes[c].style, s, pal)
    assert_true(s.get(60, 30) == pal.data(0) and s.get(2, 2) == pal.card, "the drawn component draws")
    _ = len(buf)
    # no fallback: a basic component with no @catalogId on that surface is refused; an unknown own one too
    refused(a, '{"version":"1.0","updateComponents":{"surfaceId":"own","components":[{"id":"x","component":"Text","text":"hi"}]}}', "not in the catalog omxcode/test@1")
    refused(a, '{"version":"1.0","updateComponents":{"surfaceId":"own","components":[{"id":"x","component":"Gauge","value":1}]}}', "not in the catalog omxcode/test@1")
    # AgentChat: the envelope carries it once the agent accepts inline catalogs
    var chat = AgentChat[]("http://unused/", base=20_000, canvas_base=2000)
    chat.speak_a2ui()
    chat.set_catalog(kit^)
    assert_true(chat.envelope().find("inlineCatalogs").or_else(-1) < 0, "the chat: not before the agent accepts")
    assert_equal(chat.a2ui_agent('{"1.0":{"acceptsInlineCatalogs":true}}'), "")
    var env = Json.parse(chat.envelope())
    var ui = env.get(env.get(env.get(0, "copilotkit"), "ui"), "1.0")
    assert_true(env.get(env.at(env.get(ui, "inlineCatalogs"), 0), "components") >= 0, "the chat's envelope carries the inline catalog")
    print("inline catalog: ok")


def c7_segmented_none() raises:
    # a chips ChoicePicker with no value: a Segmented with no segment chosen (-1), not the first one lit
    var a = A2ui(40_000, 3000)
    assert_equal(a.apply('{"version":"1.0","createSurface":{"surfaceId":"pk","catalogId":"' + BASIC_CATALOG + '","components":['
                         + '{"id":"root","component":"Column","children":["pick","go"]},'
                         + '{"id":"pick","component":"ChoicePicker","displayStyle":"chips","value":{"@path":"/from"},'
                         + '"options":[{"label":"Checking","value":"checking"},{"label":"Savings","value":"savings"}]},'
                         + '{"id":"go","component":"Button","child":"go_t","action":{"event":{"name":"use"}},'
                         + '"@checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/from"}}},"message":"Pick one"}]},'
                         + '{"id":"go_t","component":"Text","text":"Use"}]}}'), "")
    var v = all_views(a)
    var seg = node_at(v, "a2ui:pk:pick", SEGMENTED)
    assert_true(seg >= 0, "chips: a segmented control")
    assert_equal(v.nodes[seg].value, -1, "no value: no segment chosen")
    assert_equal(v.nodes[node_at(v, "a2ui:pk:go", BUTTON)].value, BUTTON_DISABLED, "and the checked button agrees: disabled")
    _ = a.handle(Event(v.nodes[seg].msg, "Savings", 1))  # (the person picks Savings)
    v = all_views(a)
    seg = node_at(v, "a2ui:pk:pick", SEGMENTED)
    assert_equal(v.nodes[seg].value, 1, "Savings picked")
    assert_equal(v.nodes[node_at(v, "a2ui:pk:go", BUTTON)].value, 0, "now the button is enabled")
    # the agent clears it again: none chosen again
    assert_equal(a.apply('{"version":"1.0","updateDataModel":{"surfaceId":"pk","path":"/from"}}'), "")
    v = all_views(a)
    assert_equal(v.nodes[node_at(v, "a2ui:pk:pick", SEGMENTED)].value, -1, "cleared: none chosen")
    # a value already there: that segment
    assert_equal(a.apply('{"version":"1.0","updateDataModel":{"surfaceId":"pk","path":"/from","value":["checking"]}}'), "")
    v = all_views(a)
    assert_equal(v.nodes[node_at(v, "a2ui:pk:pick", SEGMENTED)].value, 0, "checking: the first")
    print("segmented none: ok")


# ---- goal 106 C7 review (Neon, 74f5faaa) ----------------------------------------------------------------------------

def crc32(data: List[UInt8]) -> UInt32:
    var c: UInt32 = 0xFFFFFFFF
    for b in data:
        c ^= UInt32(b)
        for _ in range(8):
            c = (c >> 1) ^ (UInt32(0xEDB88320) if (c & 1) != 0 else UInt32(0))
    return c ^ 0xFFFFFFFF


def _chunk(mut out: List[UInt8], kind: String, data: List[UInt8]):
    var n = len(data)
    for sh in [24, 16, 8, 0]:
        out.append(UInt8((n >> sh) & 0xFF))
    var body = List[UInt8]()
    for b in kind.as_bytes():
        body.append(b)
    for b in data:
        body.append(b)
    for b in body:
        out.append(b)
    var c = crc32(body)
    for sh in [24, 16, 8, 0]:
        out.append(UInt8((c >> UInt32(sh)) & 0xFF))


def bomb_png(w: Int = 65535, h: Int = 65535) -> List[UInt8]:
    """A valid 70-byte PNG that declares w × h RGBA pixels (65535²: 17 GB decoded), with an empty zlib stream."""
    var out: List[UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    _chunk(out, "IHDR", [UInt8(w >> 24), UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF),
                         UInt8(h >> 24), UInt8((h >> 16) & 0xFF), UInt8((h >> 8) & 0xFF), UInt8(h & 0xFF), 8, 6, 0, 0, 0])
    _chunk(out, "IDAT", [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])
    _chunk(out, "IEND", List[UInt8]())
    return out^


def review_checks() raises:
    # regex: anchors per top-level alternative, escaped dollars counted, blow-ups refused fast, compiled once
    assert_true(a2ui_regex("^a|b$", "axx") and a2ui_regex("^a|b$", "xxb") and not a2ui_regex("^a|b$", "xbx"), "^a|b$ is (^a)|(b$)")
    assert_true(a2ui_regex("^foo\\\\$", "foo\\") and not a2ui_regex("^foo\\\\$", "foo\\x"), "^foo\\\\$: an escaped backslash, then the end")
    assert_true(a2ui_regex("^cost\\$", "cost$5") and not a2ui_regex("^cost\\$", "cost"), "^cost\\$: a dollar sign, not the end")
    assert_true(a2ui_regex("x|^y", "y1") and a2ui_regex("x|^y", "1x1") and not a2ui_regex("x|^y", "1y"), "anchors in one alternative only")
    var long = String("a") * 10_000
    for bad in ["(a{100}){400}", "(a?){999}", "(a{1000}){100}"]:
        var t0 = clock_ns()
        var refused = False
        try:
            _ = a2ui_regex(bad, long)
        except:
            refused = True
        var ms = Float64(clock_ns() - t0) / 1e6
        print("REGEX BOMB " + bad + ": refused=" + String(refused) + " in " + String(ms) + " ms")
        assert_true(refused and ms < 500, bad + " is refused quickly")
    # a class's ranges are work too (review C2): many ranges in one class, repeated, stay under 2,000 instructions
    var ranged = String("[")
    for k in range(60):
        ranged += chr(0x4E00 + 4 * k) + "-" + chr(0x4E00 + 4 * k + 1)
    ranged += "]{40}"
    var ranged_refused = False
    try:
        _ = a2ui_regex(ranged, long)
    except:
        ranged_refused = True
    assert_true(ranged_refused, "60 ranges × 40 repeats is refused by weight, not let through by its instruction count")
    assert_true(a2ui_regex("^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,24}$", "ana@example.org"), "an ordinary email pattern still runs")
    var cache = RegexCache()
    for _ in range(50):
        _ = a2ui_regex("^\\d{3}-\\d{4}$", "555-0100", cache)
        try:
            _ = a2ui_regex("(a{100}){400}", "aaa", cache)
        except:
            pass
    assert_equal(cache.compiles, 2, "each pattern compiled once over 50 checks (the refused one too)")
    assert_true(a2ui_regex("^\\d{3}-\\d{4}$", "555-0100", cache) and not a2ui_regex("^\\d{3}-\\d{4}$", "555-01000", cache))
    print("regex bounded: ok")

    # pictures: named by their bytes; a declared size past the cap is refused before allocating
    var px = List[UInt32](length=4, fill=UInt32(0xFF0000FF))
    assert_equal(image_kind(Span(encode_png(px, 2, 2))), "png")
    var jpg: List[UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]
    var gif: List[UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]
    var txt: List[UInt8] = [0x68, 0x69, 0x21, 0x21, 0x21, 0x21, 0x21, 0x21, 0x21, 0x21, 0x21, 0x21]
    assert_true(image_kind(Span(jpg)) == "jpg" and image_kind(Span(gif)) == "gif" and image_kind(Span(txt)) == "", "jpeg, gif, text")
    var refused = String("")
    try:
        _ = decode_png(bomb_png(16384, 16384))  # (each side within decode_png's old 16,384 check; 268M pixels in all)
    except e:
        refused = String(e)
    assert_true(refused.find("too many pixels").or_else(-1) >= 0, "decode_png refuses 16384 × 16384 before allocating: " + refused)
    assert_true(pixels_problem(16384, 1024) == "" and pixels_problem(16385, 1) != "" and pixels_problem(5000, 5000) != "", "the limits")
    print("pixel cap: ok")

    # libc file calls: a regular file only, no partial reads, folders made
    var d = "build/g106/review-files"
    make_dir(d + "/a/b")
    with open(d + "/a/f.txt", "w") as f:
        f.write("x")
    assert_true(is_file(d + "/a/f.txt") and not is_file(d + "/a/b") and not is_file("/dev/null") and not is_file(d + "/none"), "is_file: S_ISREG only")
    assert_equal(len(read_bytes(d + "/a/b")), 0, "reading a folder fails: nothing, not part of something")
    assert_equal(len(read_bytes(d + "/a/f.txt")), 1)
    print("device files: ok")

    # the image folder: XDG_CACHE_HOME, HOME, TMPDIR, else fetching stays off with a reason
    var keep_x = getenv("XDG_CACHE_HOME")
    var keep_h = getenv("HOME")
    var keep_t = getenv("TMPDIR")
    _ = setenv("XDG_CACHE_HOME", "", True)
    _ = setenv("HOME", "", True)
    _ = setenv("TMPDIR", "/data/local/tmp/", True)
    var droid = image_dir()
    _ = setenv("TMPDIR", "", True)
    var none = image_dir()
    var off = A2ui(40_000, 3000)
    off.allow_images()
    _ = setenv("XDG_CACHE_HOME", keep_x, True)
    _ = setenv("HOME", keep_h, True)
    _ = setenv("TMPDIR", keep_t, True)
    assert_equal(droid, "/data/local/tmp/omxcode/a2ui-images", "no HOME (Android): TMPDIR")
    assert_equal(none, "", "none of them: no folder")
    assert_true(not off.fetch_images and off.images_off.find("no folder").or_else(-1) >= 0, "then fetching stays off, with the reason")
    print("image folder: ok")
