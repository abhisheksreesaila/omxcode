# Goal 106 M2: catalogs of any size. 1,000 components the app registers (990 composed, 10 drawn) on top of the built-ins:
#   - the tools a RunAgentInput carries stay ≤ 16 KB (render_ui's schema names the components; describe_components, a
#     frontend tool the chat answers from the catalog in the app, hands out any component's props: D-10606, D-10618);
#   - validating a 200-component UI against the catalog takes ≤ 2 ms (median of 31; a Dict by name, the catalog shared
#     by its copies, D-10619);
#   - a scripted agent in this process (LocalAgent) asks describe_components for one component's props, then renders it
#     with props it read from the answer, through AgentChat's own event handling (run_local: no HTTP).
# Prints `G106 {json}` for docs/goals/106-check.py (m2).
#   scripts/mxbuild.sh tests/test_genui_big.mojo -o build/g106/tests/test_genui_big && build/g106/tests/test_genui_big
from std.testing import assert_equal, assert_true, assert_false
from mojoui.json import Json, json_string, J_OBJECT, J_STRING, J_NUMBER
from mojoui.jsonpatch import JDoc
from mojoui.clock import now_ns
from mojoui.genui import (
    GenUi, Catalog, Drawn, Props, Spec, text, number, choice, schema, ui_schema, compact_schema, describes, describe,
    validate, listed_names, OWN_TAG, DESCRIBE, MAX_NODES,
)
from mojoui.agui import LocalAgent
from mojoui.agentchat import AgentChat
from mojoui.llmagent import render_ui_tool, compact_catalog
from mojoui.view import View, Text, Canvas, VStack, CAPTION, SPACE_XS, START
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.text import Font

comptime OWN = 1000
comptime DRAWN = 10


def first_words() -> List[String]:
    return ["Price", "Trip", "Budget", "Order", "Weather", "Flight", "Hotel", "Invoice", "Ticket", "Route", "Stock",
            "Sales", "Energy", "Battery", "Fitness", "Recipe", "Payroll", "Lesson", "Garden", "Parcel", "Meeting",
            "Expense", "Rental", "Concert", "Clinic", "Repair", "Harvest", "Tenant", "Library", "Fleet", "Vendor",
            "Rainfall"]


def second_words() -> List[String]:
    return ["Tag", "Card", "Badge", "Row", "Summary", "Panel", "Strip", "Tile", "Meter", "Gauge", "Note", "Status",
            "Header", "Footer", "Banner", "Chip", "Line", "Total", "Score", "Alert", "Step", "Detail", "Glance",
            "Ribbon", "Pill", "Marker", "Counter", "Digest", "Notice", "Ledger", "Snapshot", "Stamp"]


struct Dial[N: Int](Drawn):
    """A small drawn dial; ten of them (Dial0 … Dial9) stand for an app's drawn components."""

    @staticmethod
    def spec() -> Spec:
        return Spec("Dial" + String(Self.N), "a small drawn dial, 0 to 100", [text("label", 60, True), number("value", 0, 100, True, "0 to 100")])

    @staticmethod
    def view(props: Props, canvas: Int, version: Int) -> View:
        return VStack(Text(props.text("label"), style=CAPTION), Canvas(canvas, version).fill().height(40), spacing=SPACE_XS).align(START).fill()

    @staticmethod
    def draw(props: Props, mut surface: Surface, palette: Palette, font: Font):
        surface.fill(palette.card)


def own_name(k: Int) -> String:
    var first = first_words()
    var second = second_words()
    return first[k // len(second)] + second[k % len(second)]


def template(k: Int) -> String:
    """Composed component k's template: three kinds of one node, and a card of three (k % 4 == 3)."""
    if k % 4 == 0:
        return '{"component":"Chip","text":"${title}","hue":2}'
    if k % 4 == 1:
        return '{"component":"Meter","label":"${title}","value":"${value}","figure":"${note}"}'
    if k % 4 == 2:
        return '{"component":"Text","text":"${title}: ${value} ${note}","tone":"${tone}"}'
    return ('{"component":"Card","title":"${title}","tone":"${tone}","children":[{"component":"ProgressBar","value":"${value}","label":"${note}"},'
            + '{"component":"Text","text":"${note}","style":"caption"}]}')


def big_catalog() raises -> Catalog:
    var kit = Catalog()
    for k in range(OWN - DRAWN):
        var name = own_name(k)
        var kind = String("tag") if k % 4 == 0 else (String("meter") if k % 4 == 1 else (String("line") if k % 4 == 2 else String("card")))
        var about = "a " + kind + " for a " + first_words()[k // 32].lower() + " item: its title, a value from 0 to 100, a tone and a note"
        kit.compose(name, about, [
            text("title", 60, True, "what it is"), number("value", 0, 100, True, "0 to 100"),
            choice("tone", ["plain", "good", "warn"], "warn asks for attention"), text("note", 120, False, "a short note under it")], template(k))
    comptime for i in range(DRAWN):
        kit.add[Dial[i]]()
    return kit^


def big_ui() -> String:
    """200 components: a Card holding 4 VStacks of 48 and one of 2 (leaves: the app's one-node composed components and
    its drawn dials, a few built-ins), each with its props."""
    var out = String('{"ui":{"component":"Card","title":"Everything","children":[')
    var leaf = 0
    for col in range(5):
        var n = 48 if col < 4 else 2
        out += ("," if col > 0 else "") + '{"component":"VStack","gap":"s","children":['
        for i in range(n):
            var node: String
            if leaf % 25 == 24:
                node = '{"component":"Dial' + String(leaf % DRAWN) + '","label":"Dial ' + String(leaf) + '","value":' + String(leaf % 100) + "}"
            elif leaf % 40 == 39:
                node = '{"component":"Chip","text":"built-in ' + String(leaf) + '"}'
            else:
                var k = (leaf * 7) % (OWN - DRAWN)
                if k % 4 == 3:
                    k -= 1  # (one-node templates: a 200-component UI stays 200 components once filled in)
                node = ('{"component":"' + own_name(k) + '","title":"Item ' + String(leaf) + '","value":' + String(leaf % 100)
                        + ',"tone":"good","note":"n' + String(leaf) + '"}')
            out += ("," if i > 0 else "") + node
            leaf += 1
        out += "]}"
    return out + "]}}"


def median(var xs: List[Float64]) -> Float64:
    for i in range(1, len(xs)):
        var j = i
        while j > 0 and xs[j - 1] > xs[j]:
            var t = xs[j]
            xs[j] = xs[j - 1]
            xs[j - 1] = t
            j -= 1
    return xs[len(xs) // 2]


def ms(t0: Int) -> Float64:
    return Float64(now_ns() - t0) / 1e6


def tagged(v: View, tag: String) -> Int:
    var n = 0
    for ref x in v.nodes:
        if x.name == tag:
            n += 1
    return n


def ev(kind: String, rest: String) -> String:
    return '{"type":"' + kind + '"' + rest + "}"


struct Describer(LocalAgent, Movable):
    """A scripted agent in this process: run 1 asks describe_components for `target`'s props; run 2 reads them from the
    tool result in its input and renders `target` with every required prop filled in from its schema."""

    var target: String
    var runs: Int
    var inputs: List[String]
    var props_seen: List[String]  # the target's props, as the describe answer listed them
    var problem: String

    def __init__(out self, target: String):
        self.target = target
        self.runs = 0
        self.inputs = List[String]()
        self.props_seen = List[String]()
        self.problem = ""

    def respond(mut self, input: String) -> List[String]:
        self.runs += 1
        self.inputs.append(input)
        var out = List[String]()
        var run = ',"threadId":"agentchat","runId":"run' + String(self.runs) + '"'
        out.append(ev("RUN_STARTED", run))
        try:
            var j = Json.parse(input)
            var answer = String("")
            var ms_ = j.get(0, "messages")
            for i in range(j.size(ms_)):
                var m = j.at(ms_, i)
                if j.text(j.get(m, "role")) == "tool" and j.text(j.get(m, "toolCallId")) == "d1":
                    answer = j.text(j.get(m, "content"))
            if answer == "":
                var offered = False
                var ts = j.get(0, "tools")
                for i in range(j.size(ts)):
                    if j.text(j.get(j.at(ts, i), "name")) == DESCRIBE:
                        offered = True
                if not offered:
                    self.problem = "describe_components isn't offered"
                else:
                    out.append(ev("TEXT_MESSAGE_START", ',"messageId":"m1","role":"assistant"'))
                    out.append(ev("TOOL_CALL_START", ',"toolCallId":"d1","toolCallName":"' + String(DESCRIBE) + '","parentMessageId":"m1"'))
                    out.append(ev("TOOL_CALL_ARGS", ',"toolCallId":"d1","delta":' + json_string('{"names":["' + self.target + '"]}')))
                    out.append(ev("TOOL_CALL_END", ',"toolCallId":"d1"'))
            else:  # (the props, read from the app's answer: required ones filled in by their kind)
                var a = Json.parse(answer)
                var c = a.get(a.get(0, "components"), self.target)
                var props = a.get(c, "properties")
                var req = a.get(c, "required")
                var args = String('{"ui":{"component":') + json_string(self.target)
                for i in range(a.size(props)):
                    self.props_seen.append(a.key(props, i))
                for i in range(a.size(req)):
                    var name = a.text(a.at(req, i))
                    if name == "component":
                        continue
                    var p = a.get(props, name)
                    var value: String
                    if a.get(p, "enum") >= 0:
                        value = json_string(a.text(a.at(a.get(p, "enum"), 0)))
                    elif a.text(a.get(p, "type")) == "number":
                        value = String(Int((a.real(a.get(p, "minimum")) + a.real(a.get(p, "maximum"))) / 2))
                    else:
                        value = json_string("Lisbon " + name)
                    args += "," + json_string(name) + ":" + value
                args += "}}"
                out.append(ev("TEXT_MESSAGE_START", ',"messageId":"m2","role":"assistant"'))
                out.append(ev("TOOL_CALL_START", ',"toolCallId":"r1","toolCallName":"render_ui","parentMessageId":"m2"'))
                out.append(ev("TOOL_CALL_ARGS", ',"toolCallId":"r1","delta":' + json_string(args)))
                out.append(ev("TOOL_CALL_END", ',"toolCallId":"r1"'))
        except e:
            self.problem = "the scripted agent couldn't read its input: " + String(e)
        out.append(ev("RUN_FINISHED", run))
        return out^


def main() raises:
    var t0 = now_ns()
    var kit = big_catalog()
    var register_ms = ms(t0)
    assert_equal(kit.own_count(), OWN)
    assert_equal(kit.count(), OWN + len(Catalog().specs()))
    print("registered " + String(kit.own_count()) + " components in " + String(register_ms) + " ms")

    # --- copies share the catalog (every screen holds one), and changing a copy leaves the others as they were ---
    t0 = now_ns()
    for _ in range(1000):
        var c = kit.copy()
        assert_equal(c.own_count(), OWN)
    var copy_us = ms(t0)  # (1,000 copies, in ms: µs per copy)
    var mine = kit.copy()
    mine.compose("ExtraPill", "one more", [text("t", 10, True)], '{"component":"Chip","text":"${t}"}')
    assert_equal(mine.own_count(), OWN + 1)
    assert_equal(kit.own_count(), OWN, "a copy changed: the original stays")
    assert_true(kit.at("ExtraPill") < 0 and mine.at("ExtraPill") >= 0)
    print("copies: " + String(copy_us) + " µs each; copy-on-write ok")

    # --- the tools: the whole schema is far too big, so render_ui names the components and describe_components is offered ---
    var full = schema(kit)
    assert_true(describes(kit), "a 1,000-component catalog goes compact")
    assert_false(describes(Catalog()), "the built-ins alone still go whole (unchanged)")
    assert_equal(ui_schema(Catalog()), schema(), "the built-in schema is unchanged")
    var compact = ui_schema(kit)
    assert_equal(compact, compact_schema(kit))
    var cj = Json.parse(compact)
    assert_true(cj.kind(0) == J_OBJECT and cj.get(cj.get(0, "$defs"), "node") >= 0, "the compact schema is a JSON Schema")
    var listed = listed_names(kit)
    print("schema: whole " + String(full.byte_length()) + " bytes; compact " + String(compact.byte_length()) + " bytes naming " + String(listed) + " of " + String(kit.count()))

    var chat = AgentChat[]("http://127.0.0.1:9/", base=20_000, canvas_base=2000)
    chat.set_catalog(kit.copy())
    var tools = chat.agent.tools_json()
    var tool_bytes = tools.byte_length()
    var tj = Json.parse(tools)
    var names = List[String]()
    for i in range(tj.size(0)):
        names.append(tj.text(tj.get(tj.at(0, i), "name")))
    assert_equal(len(names), 2, "render_ui and describe_components")
    assert_true(names[0] == "render_ui" and names[1] == DESCRIBE)
    assert_true(tool_bytes <= 16_384, "the tools are " + String(tool_bytes) + " bytes")
    var small = AgentChat[]("http://127.0.0.1:9/", base=20_000, canvas_base=2000)
    var two = Catalog()
    two.compose("PriceTag", "a price as a tag", [text("price", 20, True)], '{"component":"Chip","text":"${price}"}')
    small.set_catalog(two^)
    assert_false(small.agent.offered(DESCRIBE), "a small catalog is sent whole, with no describe tool")
    assert_true(small.agent.tools_json().find('"PriceTag":{"type":"object"').or_else(-1) >= 0, "… its props inline")
    small.set_catalog(kit.copy())
    assert_true(small.agent.offered(DESCRIBE))
    var back = Catalog()
    small.set_catalog(back^)
    assert_false(small.agent.offered(DESCRIBE), "withdrawn when the catalog is small again")
    print("tools: " + String(tool_bytes) + " bytes (" + names[0] + ", " + names[1] + ")")

    # --- describe_components: any component's props, unknown names said, a query finds by words ---
    var target = own_name(517)  # (k % 4 == 1: a Meter with a title, a value, a tone and a note)
    var d = Json.parse(describe('{"names":["' + target + '","Dial3","Card","NoSuchThing"]}', kit))
    var comps = d.get(0, "components")
    assert_equal(d.size(comps), 3)
    var tp = d.get(d.get(comps, target), "properties")
    for p in ["title", "value", "tone", "note"]:
        assert_true(d.get(tp, p) >= 0, target + "'s " + p + " isn't described")
    assert_equal(d.real(d.get(d.get(tp, "value"), "maximum")), 100.0)
    assert_true(d.get(comps, "Dial3") >= 0 and d.get(comps, "Card") >= 0)
    assert_equal(d.text(d.at(d.get(0, "unknown"), 0)), "NoSuchThing")
    var q = Json.parse(describe('{"query":"fleet gauge"}', kit))
    var found = q.get(0, "found")
    assert_true(q.size(found) >= 1 and q.text(q.get(q.at(found, 0), "name")) == "FleetGauge", describe('{"query":"fleet gauge"}', kit))
    var unlisted = own_name(OWN - DRAWN - 1)
    var q2 = Json.parse(describe('{"query":"' + unlisted.lower() + '"}', kit))
    assert_equal(q2.text(q2.get(q2.at(q2.get(0, "found"), 0), "name")), unlisted, "the last name is found by a query")
    # (goal 106 C4: a model's query is words, not a name: short words rank nothing, a plural finds its singular)
    var q3 = Json.parse(describe('{"query":"a gauge of the fleets"}', kit))
    assert_equal(q3.text(q3.get(q3.at(q3.get(0, "found"), 0), "name")), "FleetGauge", describe('{"query":"a gauge of the fleets"}', kit))
    assert_true(describe("not json", kit).startswith('{"error"') and describe("{}", kit).startswith('{"error"'))
    print("describe: ok")

    # --- validation: a 200-component UI against the 1,000, median of 31 ---
    var ui = big_ui()
    assert_equal(validate(ui, kit), "")
    var times = List[Float64]()
    for _ in range(31):
        t0 = now_ns()
        var why = validate(ui, kit)
        times.append(ms(t0))
        assert_equal(why, "")
    var validate_ms = median(times^)
    t0 = now_ns()
    var screen = GenUi(ui, 10_000, 100, kit=kit)
    var genui_ms = ms(t0)
    assert_equal(screen.problem, "")
    var blank = JDoc.parse("{}")
    var v = screen.view(blank, 0)
    assert_true(tagged(v, OWN_TAG + own_name(14)) >= 1 and tagged(v, OWN_TAG + "Dial4") >= 1, "own components on screen")
    var bad = ui.replace('"value":55,', '"value":555,')
    var why_bad = validate(bad, kit)
    assert_true(why_bad.find("value").or_else(-1) >= 0 and why_bad.find("100").or_else(-1) >= 0, why_bad)
    var unknown = validate('{"ui":{"component":"Nope"}}', kit)
    assert_true(unknown.find("unknown component").or_else(-1) >= 0 and unknown.byte_length() < 1200, unknown)
    print("validate: " + String(validate_ms) + " ms median (200 components, " + String(ui.byte_length()) + " bytes); GenUi " + String(genui_ms) + " ms")
    print("refused: " + why_bad)

    # --- a scripted run: describe, then render, answered by AgentChat itself ---
    var script = Describer(target)
    chat.agent.say("Show me the " + target)
    chat.run_local(script)
    assert_equal(script.problem, "")
    assert_equal(script.runs, 2, "the chat answered describe_components and ran again (in this process)")
    for ref inp in script.inputs:
        assert_true(inp.find(tools).or_else(-1) >= 0, "each run carries the same tools")
    var described = len(script.props_seen) >= 5  # component, title, value, tone, note
    assert_equal(len(chat.screens.uis), 1, "one screen")
    assert_equal(chat.screens.uis[0].problem, "")
    var sv = chat.screens.view(0, chat.agent.state, 0)
    var shown = tagged(sv, OWN_TAG + target) == 1
    assert_true(shown, "the described component is on screen")
    assert_equal(len(chat.agent.pending()), 1, "only the render_ui call waits for the person (no describe left unanswered)")
    var describe_ok = described and shown and script.runs == 2
    print("scripted: describe then render ok (" + chat.screens.uis[0].summary() + ")")

    # --- the in-process LlmAgent describes the app's catalog the same way (names; describe_components answered in its run) ---
    var r = render_ui_tool(kit)
    assert_true(r.description.find(String(DESCRIBE)).or_else(-1) >= 0 and r.description.find(own_name(3)).or_else(-1) >= 0, "the model hears the names")
    assert_true(r.description.byte_length() < 24_000, "its render_ui stays small: " + String(r.description.byte_length()))
    assert_equal(compact_catalog(Catalog()), compact_catalog(), "the built-in lines are unchanged")
    # (goal 106 C4: the app's own components come first, said to be made for its data; the general ones after them)
    var own_at = r.description.find("The app's own components, made for its data").or_else(-1)
    var general_at = r.description.find("General components:\nCard(").or_else(-1)
    assert_true(own_at >= 0 and general_at > own_at and r.description.find(own_name(3)).or_else(-1) < general_at, "the app's names lead")
    print("llmagent: render_ui " + String(r.description.byte_length()) + " bytes")

    print('G106 {"components": ' + String(kit.own_count()) + ', "catalog": ' + String(kit.count()) + ', "tool_bytes": ' + String(tool_bytes)
          + ', "full_schema_bytes": ' + String(full.byte_length()) + ', "names_listed": ' + String(listed)
          + ', "validate_ms": ' + String(validate_ms) + ', "genui_ms": ' + String(genui_ms) + ', "copy_us": ' + String(copy_us)
          + ', "describe_ok": ' + ("true" if describe_ok else "false") + "}")
    assert_true(validate_ms <= 2.0, "validation " + String(validate_ms) + " ms")
    assert_true(describe_ok)
    print("TEST_GENUI_BIG: PASS")
