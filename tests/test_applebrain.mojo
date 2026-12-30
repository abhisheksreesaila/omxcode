# pnote's brain with provider "apple" (goal 84): mojoui.aisettings.BrainCall through Apple's on-device model
# (mojoui.applellm, the Swift bridge). Settings: "apple" is valid, needs no key, counts as local. Linux (and a Mac
# without the bridge): the call fails at once with a sentence, never a crash. A Mac with the bridge and Apple
# Intelligence on: Settings → AI's Test ("ping") answers, and a Jam turn guided by jam_schema(map) comes back as edits that
# mojoui.jam's own parser accepts against the map.
# Prints `applebrain test: <seconds> s <answer>`, `applebrain jam: <seconds> s <n> edits <wire>`, `applebrain: ok` (or
# `applebrain: unavailable <why>` and exit 3 when the Mac's model can't answer: Apple Intelligence off, not ready).
from std.testing import assert_equal, assert_true, assert_false
from std.sys import CompilationTarget
from mojoui.aisettings import AiSettings, BrainCall, ASK_RUNNING, ASK_DONE, ASK_FAILED
from mojoui.applellm import APPLE_PROVIDER, APPLE_LABEL, apple_llm_why
from mojoui.swiftbridge import swift_pump
from mojoui.jam import JAM_SYSTEM, JAM_SCHEMA, jam_schema, jam_prompt, parse_jam
from mojoui.json import Json
from mojoui import libc

comptime MAP = '{"version": 1, "title": "Trip to Lisbon", "rootId": "root", "defaultPresentation": "box", "nodes": [{"id": "root", "parentId": null, "text": "Trip to Lisbon", "x": 0, "y": 0}, {"id": "food", "parentId": "root", "text": "Food", "x": 220, "y": -62}, {"id": "sights", "parentId": "root", "text": "Sights", "x": 220, "y": 62}], "jam": true}'


def _wait(mut c: BrainCall, limit_s: Float64) -> Int:
    var st = c.poll()
    while st == ASK_RUNNING and c.seconds() < limit_s:
        _ = swift_pump(20)  # (no app here: the main run loop turns between polls; sleeps on Linux)
        st = c.poll()
    return st


def _enum(j: Json, field: Int) raises -> List[String]:
    """A schema field's "enum" list, as text (raises when the field or its enum is missing)."""
    if field < 0:
        raise Error("the field is missing")
    var e = j.get(field, "enum")
    if e < 0:
        raise Error("the field has no enum")
    var out = List[String]()
    for k in range(j.size(e)):
        out.append(j.text(j.at(e, k)))
    return out^


def _joined(xs: List[String]) -> String:
    var out = String("")
    for i in range(len(xs)):
        out += ("," if i > 0 else "") + xs[i]
    return out


def main() raises:
    var s = AiSettings()
    s.provider = APPLE_PROVIDER
    s.validate()  # (no raise: "apple" is one of the known providers)
    assert_true(s.is_local(), "the on-device model counts as local: nothing leaves, no key")
    assert_equal(s.label(), APPLE_LABEL)
    _ = Json.parse(JAM_SCHEMA)  # (the schemas are JSON)
    var schema = jam_schema(MAP)
    var sj = Json.parse(schema)
    var props = sj.get(sj.get(sj.get(sj.get(0, "properties"), "edits"), "items"), "properties")
    var fresh = List[String]()
    for k in range(1, 13):
        fresh.append("n" + String(k))
    var anchors: List[String] = ["root", "food", "sights"]
    for f in fresh:
        anchors.append(f)
    # (review of goal 84: the right list on the right field, by value, not by finding a word somewhere in the text)
    assert_equal(_joined(_enum(sj, sj.get(props, "parent_id"))), _joined(anchors), "parent_id: the map's own ids, then n1…n12")
    assert_equal(_joined(_enum(sj, sj.get(props, "node_id"))), _joined(anchors), "node_id: the map's own ids, then n1…n12")
    assert_equal(_joined(_enum(sj, sj.get(props, "id"))), _joined(fresh), "id: only the new ids n1…n12, never one of the map's")
    assert_equal(jam_schema("not json"), String(JAM_SCHEMA), "an unreadable map: the open schema")
    _ = sj.kind(0)
    var why = apple_llm_why()
    comptime if not CompilationTarget.is_macos():
        assert_true(why != "", "Linux says why")
        var c = BrainCall.start(s, "x", "ping")
        assert_equal(c.state, ASK_FAILED, "fails at once")
        assert_true(c.error.find("macOS").or_else(-1) >= 0, "with the reason: " + c.error)
        print("applebrain linux: refused at once:", c.error)
        print("applebrain: ok")
        return
    if why != "":
        var c = BrainCall.start(s, "x", "ping")
        assert_equal(c.state, ASK_FAILED, "fails at once when the model can't answer")
        print("applebrain: unavailable", why)
        libc_exit(3)
    var t = BrainCall.start(s, 'You are a connection check. Answer with JSON only: {"ok": true}', "ping")
    var st = _wait(t, 60)
    assert_equal(st, ASK_DONE, "Test answered: " + t.error)
    print("applebrain test:", t.seconds(), "s", t.answer.strip())
    var said: List[String] = [
        "we should go to the tram twenty eight and eat pasteis de nata in Belem",
        "I want a day trip to Sintra and the Pena palace, maybe Cascais beach too",
        "for food grilled sardines and a fado dinner in Alfama",
        "the Gulbenkian museum and the tile museum sound good",
        "we need a hotel near Baixa and a Lisboa card for transport",
    ]
    var accepted = 0
    var worst = 0.0
    for k in range(len(said)):  # (five turns: a model's answer varies, so one lucky answer proves little)
        var user = jam_prompt(MAP, said[k], List[String]())
        var j = BrainCall.start(s, JAM_SYSTEM, user, schema)
        st = _wait(j, 90)
        assert_equal(st, ASK_DONE, "Jam answered: " + j.error)
        worst = max(worst, j.seconds())
        try:
            var edits = parse_jam(j.answer, MAP)  # (raises with the web's words when an edit breaks a rule)
            if len(edits.edits) > 0:
                accepted += 1
            print("applebrain jam:", j.seconds(), "s", len(edits.edits), "edits", edits.wire())
        except e:
            print("applebrain jam refused:", j.seconds(), "s", String(e), "|", j.answer)
    print("applebrain jam turns:", accepted, "/", len(said), "accepted, slowest", worst, "s")
    assert_equal(accepted, len(said), "every guided Jam turn passes mojoui.jam's rules")
    var user = jam_prompt(MAP, said[0], List[String]())
    var c = BrainCall.start(s, JAM_SYSTEM, user, schema)
    _ = swift_pump(50)
    c.cancel()
    assert_equal(c.state, ASK_FAILED, "a cancelled call is over")
    print("applebrain: ok")


def libc_exit(code: Int):
    from std.ffi import external_call, c_int
    external_call["exit", NoneType](c_int(code))
