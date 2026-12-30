# mojoui.actions (goal 101): one registry of an app's actions for every transport. The schema each action publishes, the
# checks every call passes before the app sees it (in words), the results, the inbox and the desk (mojoui.actiondesk) that
# routes an answer back the way its call came.
#   pixi run mojo run -I . -I vendor tests/test_actions.mojo
from std.testing import assert_equal, assert_true, assert_false
from mojoui.actions import (Actions, Action, ActionCall, ActionResult, post_action, take_actions, action_reply, good_name,
    P_STRING, P_INTEGER, R_JSON, R_TEXT)
from mojoui.actiondesk import take_calls, answer, T_INBOX
from mojoui.json import Json, J_OBJECT, J_ARRAY


def reg() raises -> Actions:
    var a = Actions("Notes")
    a.add(Action("add_note", "Add note", "Adds a page note.").text("title", "Title", "Its title").text("text", "Text", required=False)
          .changes_data().say("Add a note in {app}").symbol("note.text"))
    a.add(Action("search_notes", "Search notes", "Finds notes.").text("query", "Words").integer("limit", "Limit", required=False).returns_json())
    a.add(Action("set_skin", "Set skin", "Changes the look.").text("skin", "Skin", choices=["paper", "ledger"]).boolean("now", "Now", required=False))
    a.add(Action("new_note", "New note", "Opens a new note.").opens_app().in_dock())
    a.add(Action("open_note", "Open note", "Opens a note.").integer("id", "Id", required=False).text("title", "Title", required=False).opens_app())
    a.selection = "add_note"
    a.selection_param = "text"
    a.opener = "open_note"
    a.opener_param = "id"
    return a^


def refused(a: Actions, name: String, args: String, words: String) raises:
    try:
        _ = a.call(name, args, "Test")
    except e:
        assert_true(words in String(e), "'" + String(e) + "' says " + words)
        return
    raise Error(name + " " + args + " should have been refused")


def main() raises:
    var a = reg()
    # declared once: names, schema, manifest
    assert_equal(len(a.list), 5)
    assert_equal(a.find("search_notes").or_else(-1), 1)
    assert_equal(a.find("nope").or_else(-1), -1)
    assert_equal(a.list[0].input_schema(),
        '{"type":"object","properties":{"title":{"type":"string","title":"Title","description":"Its title"},"text":{"type":"string","title":"Text"}},"required":["title"],"additionalProperties":false}')
    var m = Json.parse(a.manifest())
    assert_equal(m.kind(0), J_ARRAY)
    assert_equal(m.size(0), 5)
    assert_equal(m.text(m.get(m.at(0, 0), "name")), "add_note")
    assert_true(m.flag(m.get(m.at(0, 0), "writes")))
    assert_false(m.flag(m.get(m.at(0, 1), "writes")))
    assert_equal(m.text(m.get(m.at(0, 1), "result")), "json")
    assert_equal(m.kind(m.get(m.at(0, 2), "inputSchema")), J_OBJECT)
    assert_equal(a.phrase_of(0), "Add a note in Notes")
    assert_equal(len(a.dock_items()), 1)
    # registration refuses unstable names and impossible declarations
    for bad in ["", "Add", "add-note", "9x", "add note"]:
        assert_false(good_name(String(bad)), String(bad))
    assert_true(good_name("add_note2"))
    var b = reg()
    try:
        b.add(Action("add_note", "Again", "Twice."))
        raise Error("a taken name was accepted")
    except e:
        assert_true("Two actions" in String(e), String(e))
    try:
        b.add(Action("dock_ask", "Ask", "Needs words.").text("w", "Words").in_dock())
        raise Error("a Dock item with a required parameter was accepted")
    except e:
        assert_true("Dock" in String(e), String(e))
    try:
        b.add(Action("twice", "T", "T.").text("x", "X").integer("x", "X"))
        raise Error("a parameter named twice was accepted")
    except e:
        assert_true("two parameters" in String(e), String(e))
    # every call is checked before the app sees it, in words
    var c = a.call("add_note", '{"title": "Milk", "text": "oat, 2 l"}', "Shortcuts")
    assert_equal(c.text("title"), "Milk")
    assert_equal(c.text("text"), "oat, 2 l")
    assert_true(c.has("text"))
    assert_false(c.has("nothing"))
    assert_equal(a.call("search_notes", '{"query":"x","limit":5}', "T").integer("limit"), 5)
    assert_equal(a.call("search_notes", '{"query":"x"}', "T").integer("limit", 30), 30)
    assert_true(a.call("set_skin", '{"skin":"ledger","now":true}', "T").flag("now"))
    assert_equal(a.call("new_note", "", "Dock").args, "{}")
    _ = a.call("add_note", '{"title":"t","text":null}', "T")  # (null for an optional: not given)
    refused(a, "nope", "{}", "no action 'nope'")
    refused(a, "add_note", "{}", "needs title")
    refused(a, "add_note", '{"title": null}', "needs title")
    refused(a, "add_note", '{"title": 3}', "'title' must be a string")
    refused(a, "add_note", '{"title": "x", "colour": "red"}', "has no 'colour'")
    refused(a, "add_note", "[1]", "must be a JSON object")
    refused(a, "add_note", "{title", "aren't JSON")
    refused(a, "search_notes", '{"query":"x","limit":2.5}', "'limit' must be an integer")
    refused(a, "search_notes", '{"query":"x","limit":"5"}', "must be an integer")
    refused(a, "set_skin", '{"skin":"neon"}', "one of paper, ledger")
    refused(a, "set_skin", '{"skin":"paper","now":1}', "must be a boolean")
    # the opener and the selection: a host's item id and selected text as arguments
    assert_equal(a.open_args("42"), '{"id":42}')
    assert_equal(a.open_args("note-x"), '{"id":"note-x"}')  # (not a number: then the call is refused as a wrong type)
    refused(a, "open_note", a.open_args("note-x"), "must be an integer")
    assert_equal(a.call("open_note", a.open_args("42"), "Spotlight").integer("id"), 42)
    assert_equal(a.call("add_note", '{"title":"t",' + String(a.selection_args("line \"one\"\nline two"))[byte=1:], "Services").text("text"), 'line "one"\nline two')
    # results
    assert_equal(ActionResult.done("Added").wire(), '{"ok":true,"text":"Added","json":null}')
    assert_equal(ActionResult.data("2 notes", '[{"id":1}]').wire(), '{"ok":true,"text":"2 notes","json":[{"id":1}]}')
    assert_equal(ActionResult.failed("No note").wire(), '{"ok":false,"text":"No note","json":null}')
    # the inbox and the desk: a bad call answered at once, a good one reaches the app, its answer kept for the asker
    var good = post_action("add_note", '{"title":"Milk"}', "Services")
    var bad = post_action("add_note", '{"title":1}', "Services")
    var calls = take_calls(a)
    assert_equal(len(calls), 1)
    assert_equal(calls[0].id, good)
    assert_equal(calls[0].transport, T_INBOX)
    assert_equal(calls[0].source, "Services")
    assert_true(action_reply(bad), "the refused call has its answer already")
    assert_false(action_reply(bad).value().ok)
    assert_false(action_reply(good), "no answer before the app gives one")
    answer(calls[0], ActionResult.done("Added “Milk”"))
    assert_equal(action_reply(good).value().text, "Added “Milk”")
    assert_equal(len(take_actions()), 0)
    for i in range(100):
        _ = post_action("new_note", "", "Dock")
    var many = take_calls(a)
    assert_equal(len(many), 100)
    for ref k in many:
        answer(k, ActionResult.done("ok"))
    assert_false(action_reply(good), "only the last 64 answers are kept")
    print("actions: registry, schema, checks, inbox, desk: ok")
