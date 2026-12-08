# Goal 106 M3: A2UI v1.0 (mojoui.a2ui) through the same catalog as render_ui. Every official sample stream in
# tests/fixtures/a2ui (copied from the A2UI repo: SOURCE.md) renders with no refusal; the data model is bound (an update
# changes a bound text, an input's edit changes the data model); a surface is created, updated and deleted; a button's
# action comes back as the spec's client event; unknown catalogs and components are refused (the spec's errors, no
# fallback); both component-key spellings are read (D-10604); and CopilotKit 2.0's AG-UI activities carry it (D-10605),
# with the action going back in the next RunAgentInput as CopilotKit sends it.
# Prints `G106 {"rendered": {<fixture>: {"components": n, "refused": ""}}}` for docs/goals/106-check.py (m3).
#   scripts/mxbuild.sh tests/test_a2ui.mojo -o build/g106/tests/test_a2ui && build/g106/tests/test_a2ui
from std.os import listdir
from std.testing import assert_equal, assert_true, assert_false
from mojoui.json import Json, json_string, J_OBJECT
from mojoui.a2ui import A2ui, BASIC_CATALOG, ACTIVITY_SURFACE, format_date, action_message, fixed_text, number_text
from mojoui.agui import LocalAgent, EV_ACTIVITY, Agent
from mojoui.clock import now_ns
from mojoui.agentchat import AgentChat
from mojoui.view import View, Text, TEXT, BUTTON, FIELD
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
        if n.text.find(words) >= 0:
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


def refused(mut a: A2ui, msg: String, words: String) raises:
    var why = a.apply(msg)
    assert_true(why.find(words) >= 0, "refused with '" + words + "': got '" + why + "'")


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
    assert_true(c.errors[len(c.errors) - 1].find('"VALIDATION_FAILED"') >= 0, "the agent hears VALIDATION_FAILED: " + c.errors[len(c.errors) - 1])
    assert_equal(c.count(), 0, "no surface for an unknown catalog")
    assert_equal(c.apply('{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"' + BASIC_CATALOG + '"}}'), "", "the basic catalog")
    refused(c, '{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"' + BASIC_CATALOG + '"}}', "exists")
    assert_true(c.errors[len(c.errors) - 1].find("INTEGRITY_ERROR") >= 0, "a second createSurface: INTEGRITY_ERROR")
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
    assert_true(c.surfaces[first_live(c)].problem.find("inside itself") >= 0, "a cycle is refused: " + c.surfaces[first_live(c)].problem)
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
    assert_true(vz.errors[len(vz.errors) - 1].find('"/version"') >= 0, "VALIDATION_FAILED at /version")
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
    print('G106 {"rendered": {' + rendered + "}}")
    print("all passed")
