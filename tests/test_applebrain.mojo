# pnote's brain with provider "apple" (goal 84): mojoui.aisettings.BrainCall through Apple's on-device model
# (mojoui.applellm, the Swift bridge). Settings: "apple" is valid, needs no key, counts as local. Linux (and a Mac
# without the bridge): the call fails at once with a sentence, never a crash. A Mac with the bridge and Apple
# Intelligence on: Settings → AI's Test ("ping") answers, and a Jam turn guided by JAM_SCHEMA comes back as edits that
# mojoui.jam's own parser accepts against the map.
# Prints `applebrain test: <seconds> s <answer>`, `applebrain jam: <seconds> s <n> edits <wire>`, `applebrain: ok` (or
# `applebrain: unavailable <why>` and exit 3 when the Mac's model can't answer: Apple Intelligence off, not ready).
from std.testing import assert_equal, assert_true, assert_false
from std.sys import CompilationTarget
from mojoui.aisettings import AiSettings, BrainCall, ASK_RUNNING, ASK_DONE, ASK_FAILED
from mojoui.applellm import APPLE_PROVIDER, APPLE_LABEL, apple_llm_why
from mojoui.swiftbridge import swift_pump
from mojoui.jam import JAM_SYSTEM, JAM_SCHEMA, jam_prompt, parse_jam
from mojoui.json import Json
from mojoui import libc

comptime MAP = '{"version": 1, "title": "Trip to Lisbon", "rootId": "root", "defaultPresentation": "box", "nodes": [{"id": "root", "parentId": null, "text": "Trip to Lisbon", "x": 0, "y": 0}, {"id": "food", "parentId": "root", "text": "Food", "x": 220, "y": -62}, {"id": "sights", "parentId": "root", "text": "Sights", "x": 220, "y": 62}], "jam": true}'


def _wait(mut c: BrainCall, limit_s: Float64) -> Int:
    var st = c.poll()
    while st == ASK_RUNNING and c.seconds() < limit_s:
        _ = swift_pump(20)  # (no app here: the main run loop turns between polls; sleeps on Linux)
        st = c.poll()
    return st


def main() raises:
    var s = AiSettings()
    s.provider = APPLE_PROVIDER
    s.validate()  # (no raise: "apple" is one of the known providers)
    assert_true(s.is_local(), "the on-device model counts as local: nothing leaves, no key")
    assert_equal(s.label(), APPLE_LABEL)
    _ = Json.parse(JAM_SCHEMA)  # (the schema is JSON)
    var why = apple_llm_why()
    comptime if not CompilationTarget.is_macos():
        assert_true(why != "", "Linux says why")
        var c = BrainCall.start(s, "x", "ping")
        assert_equal(c.state, ASK_FAILED, "fails at once")
        assert_true(c.error.find("macOS") >= 0, "with the reason: " + c.error)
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
    var user = jam_prompt(MAP, "we should go to the tram twenty eight and eat pasteis de nata in Belem", List[String]())
    var j = BrainCall.start(s, JAM_SYSTEM, user, JAM_SCHEMA)
    st = _wait(j, 90)
    assert_equal(st, ASK_DONE, "Jam answered: " + j.error)
    var edits = parse_jam(j.answer, MAP)  # (raises with the web's words when an edit breaks a rule)
    assert_true(len(edits.edits) > 0, "at least one edit: " + j.answer)
    print("applebrain jam:", j.seconds(), "s", len(edits.edits), "edits", edits.wire())
    var c = BrainCall.start(s, JAM_SYSTEM, user, JAM_SCHEMA)
    _ = swift_pump(50)
    c.cancel()
    assert_equal(c.state, ASK_FAILED, "a cancelled call is over")
    print("applebrain: ok")


def libc_exit(code: Int):
    from std.ffi import external_call, c_int
    external_call["exit", NoneType](c_int(code))
