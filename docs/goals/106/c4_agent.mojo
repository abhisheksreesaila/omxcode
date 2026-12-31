# Goal 106 C4: a real model drives a 1,000-component catalog through omxcode's own agent path. Run by docs/goals/106/c4.py.
#
#   c4_agent <catalog.json> <tasks.json> big|baseline <chat API base URL> [task id]
#
# The catalog: genui's built-ins plus the app components in c4-catalog.json, each registered with Catalog.compose() (so it
# renders on every host). "big" registers all of them (1,000 components: genui.describes() is True, so render_ui goes to the
# model as names only and describe_components is offered and answered in the run); "baseline" registers only the tasks'
# intended app components (the small catalog: every prop inline). Each task is one fresh LlmAgent (mojoui.llmagent,
# unchanged) on mojoui.llm.Llm, whose engine is the chat API shim (MOJOUI_LLM_LIB=build/llm/libmojoui_llm_http.so,
# bridge/llm_http_shim.cpp): the RunAgentInput offers render_ui with ui_schema(kit), exactly as AgentChat does, and
# agent.respond() runs the whole turn: the model's steps, describe_components answered from the catalog, render_ui validated
# with the refusal's reason sent back. What the model said and called is read from the agent's own history afterwards.
# Prints `C4INFO {json}` once (the catalog, the tools the model was sent) and `C4TASK {json}` per task.
from std.sys import argv
from mojoui.json import Json, json_string, J_OBJECT, J_ARRAY, J_STRING
from mojoui.genui import (
    Catalog, Prop, Field, ui_schema, describes, validate, DESCRIBE,
    P_TEXT, P_ENUM, P_NUMBER, P_TEXTS, P_NUMBERS, P_ROWS, P_POINTER, P_WORD, P_BOOL, P_POINTS, P_ITEMS,
)
from mojoui.llmagent import LlmAgent
from mojoui.llm import Llm
from mojoui.clock import now_ns

comptime SYSTEM = (
    "You are the assistant inside an app. When the person asks to see something, show it on screen with render_ui, filling "
    "in their details (invent plausible ones when they give none), then say one short sentence about it. Never describe a "
    "screen in words instead of showing it."
)
comptime MAX_STEPS = 6  # (query, names, render, a refusal's retry, the closing words, and one spare)
comptime MAX_TOKENS = 2000
comptime N_CTX = 16384  # the server's context per slot (its /props)


def kind_of(word: String) raises -> Int:
    if word == "text":
        return P_TEXT
    if word == "choice":
        return P_ENUM
    if word == "number":
        return P_NUMBER
    if word == "flag":
        return P_BOOL
    if word == "texts":
        return P_TEXTS
    if word == "numbers":
        return P_NUMBERS
    if word == "rows":
        return P_ROWS
    if word == "items":
        return P_ITEMS
    if word == "bind":
        return P_POINTER
    if word == "action":
        return P_WORD
    if word == "points":
        return P_POINTS
    raise Error("unknown prop kind " + word)


def strings(j: Json, n: Int) -> List[String]:
    var out = List[String]()
    for i in range(j.size(n)):
        out.append(j.text(j.at(n, i)))
    return out^


def prop_of(j: Json, p: Int) raises -> Prop:
    var kind = kind_of(j.text(j.get(p, "kind")))
    var about = j.text(j.get(p, "about"))
    if kind == P_POINTER and about == "":
        about = "a JSON pointer into the shared state (\"/form/name\"): the value shown, and where edits go"
    if kind == P_WORD and about == "":
        about = "a word reported back to the agent (the render_ui tool's result) when used"
    var fields = List[Field]()
    var fs = j.get(p, "fields")
    for i in range(j.size(fs)):
        var f = j.at(fs, i)
        fields.append(Field(j.text(j.get(f, "name")), kind_of(j.text(j.get(f, "kind"))), j.flag(j.get(f, "required")),
                            j.number(j.get(f, "limit")), j.number(j.get(f, "low")), strings(j, j.get(f, "choices"))))
    return Prop(j.text(j.get(p, "name")), kind, j.flag(j.get(p, "required")), j.number(j.get(p, "limit")), j.number(j.get(p, "low")),
                strings(j, j.get(p, "choices")), about, fields^)


def read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def build(cat: Json, keep: List[String], all: Bool) raises -> Catalog:
    """genui's built-ins plus the app components (all of them, or only those named in `keep`), in the file's order."""
    var kit = Catalog()
    var comps = cat.get(0, "components")
    for i in range(cat.size(comps)):
        var c = cat.at(comps, i)
        var name = cat.text(cat.get(c, "name"))
        var wanted = all
        for ref k in keep:
            if k == name:
                wanted = True
        if not wanted:
            continue
        var props = List[Prop]()
        var ps = cat.get(c, "props")
        for k in range(cat.size(ps)):
            props.append(prop_of(cat, cat.at(ps, k)))
        kit.compose(name, cat.text(cat.get(c, "about")), props^, cat.text(cat.get(c, "template")))
    return kit^


def collect(j: Json, n: Int, mut out: List[String]):
    """Every component name in a render_ui argument tree, once each, in order."""
    var k = j.kind(n)
    if k == J_OBJECT:
        var c = j.get(n, "component")
        if c >= 0 and j.kind(c) == J_STRING:
            var name = j.text(c)
            var seen = False
            for ref o in out:
                if o == name:
                    seen = True
            if not seen:
                out.append(name)
    if k == J_OBJECT or k == J_ARRAY:
        for i in range(j.size(n)):
            collect(j, j.at(n, i), out)


def names_json(xs: List[String]) -> String:
    var out = String("[")
    for i in range(len(xs)):
        out += ("," if i > 0 else "") + json_string(xs[i])
    return out + "]"


def run_input(id: String, prompt: String, kit: Catalog) -> String:
    """The RunAgentInput AgentChat sends: one user message, render_ui offered with the catalog's schema (ui_schema: names only
    past 48 KB)."""
    return ('{"threadId":' + json_string("c4-" + id) + ',"runId":"run-1","state":{},"context":[],"forwardedProps":{},'
            + '"messages":[{"id":"u1","role":"user","content":' + json_string(prompt) + "}],"
            + '"tools":[{"name":"render_ui","description":"Show a screen built from the app\'s components.","parameters":' + ui_schema(kit) + "}]}")


def main() raises:
    var args = argv()
    if len(args) < 5:
        raise Error("usage: c4_agent <catalog.json> <tasks.json> big|baseline <chat API base URL> [task id]")
    var cat = Json.parse(read(String(args[1])))
    var tasks = Json.parse(read(String(args[2])))
    var mode = String(args[3])
    var url = String(args[4])
    var only = String(args[5]) if len(args) > 5 else String("")
    var ts = tasks.get(0, "tasks")
    var intended = List[String]()
    for i in range(tasks.size(ts)):
        intended.append(tasks.text(tasks.get(tasks.at(ts, i), "intended")))
    var kit = build(cat, intended, mode == "big")

    # what the model is sent: the tools LlmAgent builds from the RunAgentInput (render_ui as the model sees it, and
    # describe_components when the catalog is big)
    var probe = LlmAgent(Llm(url, gpu=-1, n_ctx=N_CTX, n_seq=1), system=SYSTEM)
    probe.set_catalog(kit)
    var pj = Json.parse(run_input("probe", "hello", kit))
    var tools = probe.build_tools(pj, pj.get(0, "tools"))
    print("C4INFO " + '{"mode":' + json_string(mode) + ',"components":' + String(kit.count()) + ',"own":' + String(kit.own_count())
          + ',"names_only":' + ("true" if describes(kit) else "false") + ',"tools_bytes":' + String(tools.byte_length())
          + ',"render_ui_schema_bytes":' + String(ui_schema(kit).byte_length()) + ',"system":' + json_string(SYSTEM)
          + ',"max_steps":' + String(MAX_STEPS) + ',"max_tokens":' + String(MAX_TOKENS) + ',"temperature":0,"tools":' + tools + "}")

    for i in range(tasks.size(ts)):
        var t = tasks.at(ts, i)
        var id = tasks.text(tasks.get(t, "id"))
        if only != "" and id != only:
            continue
        var prompt = tasks.text(tasks.get(t, "prompt"))
        var want = tasks.text(tasks.get(t, "intended"))
        var agent = LlmAgent(Llm(url, gpu=-1, n_ctx=N_CTX, n_seq=1), system=SYSTEM, think=False, max_steps=MAX_STEPS,
                             max_tokens=MAX_TOKENS, temperature=0.0)
        agent.set_catalog(kit)
        var t0 = now_ns()
        var events = agent.respond(run_input(id, prompt, kit))
        var ms = Float64(now_ns() - t0) / 1e6
        var error = String("")
        for ref e in events:
            if e.find('"RUN_ERROR"').or_else(-1) >= 0:
                error = e
        # the reply: every message of the turn (the model's words and tool calls, each call's result), from the history
        var reply = String("[")
        var last_args = String("")
        var last_result = String("")
        var renders = 0
        var describes_n = 0
        var final_text = String("")
        var pending = String("")  # the last render_ui call's id, until its result is seen
        for k in range(len(agent.history)):
            reply += ("," if k > 0 else "") + agent.history[k]
            var m = Json.parse(agent.history[k])
            var role = m.text(m.get(0, "role"))
            if role == "assistant":
                var calls = m.get(0, "tool_calls")
                if calls < 0 or m.size(calls) == 0:
                    final_text = m.text(m.get(0, "content"))
                for c in range(m.size(calls)):
                    var f = m.get(m.at(calls, c), "function")
                    var name = m.text(m.get(f, "name"))
                    if name == "render_ui":
                        renders += 1
                        last_args = m.text(m.get(f, "arguments"))
                        pending = m.text(m.get(m.at(calls, c), "id"))
                    elif name == DESCRIBE:
                        describes_n += 1
            elif role == "tool" and m.text(m.get(0, "tool_call_id")) == pending:
                last_result = m.text(m.get(0, "content"))
        reply += "]"
        var used = List[String]()
        if last_args != "":
            try:
                var a = Json.parse(last_args)
                collect(a, a.get(0, "ui"), used)
            except:
                pass
        var why = validate(last_args, kit) if last_args != "" else String("no render_ui call")
        var right = False
        for ref u in used:
            if u == want:
                right = True
        print("C4TASK " + '{"id":' + json_string(id) + ',"prompt":' + json_string(prompt) + ',"intended":' + json_string(want)
              + ',"used":' + names_json(used) + ',"valid":' + ("true" if why == "" else "false") + ',"right":' + ("true" if right else "false")
              + ',"refusal":' + json_string(why) + ',"turns":' + String(agent.step) + ',"ms":' + String(Int(ms))
              + ',"render_calls":' + String(renders) + ',"describe_calls":' + String(describes_n) + ',"last_result":' + json_string(last_result)
              + ',"final_text":' + json_string(final_text) + ',"last_step":' + json_string(agent.last_reason) + ',"error":' + json_string(error)
              + ',"reply":' + reply + "}")
