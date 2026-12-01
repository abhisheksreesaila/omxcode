# Personal Note's actions with no window (goal 102 M2, examples/pnote/pnservice.mojo): every headless tool on a scratch notes
# file, through the registry's own schema check, as MCP and `pnote do` call them. Secure notes stay the app's alone; page
# writes are agent edits; a stale revision is refused, never overwritten.
#   pixi run mojo run -I . -I vendor -I examples/pnote tests/test_pnservice.mojo <scratch-dir>
from std.testing import assert_equal, assert_true, assert_false
from std.sys import argv
from std.os import remove
from std.os.path import exists
from mojoui.actions import Actions, ActionResult
from mojoui.json import Json, J_OBJECT, J_ARRAY
from pnactions import pnote_actions
from pnservice import PnService, shell_word


def do(mut s: PnService, a: Actions, name: String, args: String) raises -> ActionResult:
    return s.perform(a.call(name, args, "Test"))


def ok(mut s: PnService, a: Actions, name: String, args: String) raises -> ActionResult:
    var r = do(s, a, name, args)
    assert_true(r.ok, name + " " + args + " failed: " + r.text)
    return r^


def no(mut s: PnService, a: Actions, name: String, args: String, words: String) raises:
    var r = do(s, a, name, args)
    assert_false(r.ok, name + " " + args + " should have been refused, said: " + r.text)
    assert_true(words in r.text, "'" + r.text + "' says " + words)


def main() raises:
    var dir = String(argv()[1]) if len(argv()) > 1 else String("/tmp")
    var path = dir + "/test_pnservice.db"
    for suffix in ["", "-wal", "-shm"]:
        if exists(path + String(suffix)):
            remove(path + String(suffix))
    var a = pnote_actions()
    var headless = 0
    for ref x in a.list:
        if x.headless():
            headless += 1
    assert_equal(headless, 13, "every tool but open_note, new_note and translate_text works with no window")
    var s = PnService(path, "Claude Code via MCP")

    # an empty file: made, with no notes
    var st = ok(s, a, "status", "{}")
    var j = Json.parse(st.json)
    assert_equal(j.number(j.get(0, "notes")), 0)
    var books0 = j.number(j.get(0, "notebooks"))  # (a new notes file comes with its own first notebook)

    # notebooks
    _ = ok(s, a, "create_notebook", '{"name":"Launch plan"}')
    _ = ok(s, a, "create_notebook", '{"name":"Health","section":"areas"}')
    var nb = Json.parse(ok(s, a, "list_notebooks", "{}").json)
    assert_equal(nb.size(nb.get(0, "notebooks")), books0 + 2)
    var launch = 0
    for k in range(nb.size(nb.get(0, "notebooks"))):
        var b = nb.at(nb.get(0, "notebooks"), k)
        if nb.text(nb.get(b, "name")) == "Launch plan":
            launch = nb.number(nb.get(b, "id"))
            assert_equal(nb.text(nb.get(b, "section")), "projects")
    assert_true(launch > 0)

    # add, read, append, write
    var added = ok(s, a, "add_note", '{"title":"Pricing review","text":"Three tiers.\\n\\nAnnual first."}')
    assert_true("Pricing review" in added.text)
    _ = ok(s, a, "add_note_from_text", '{"text":"# Groceries\\nmilk"}')
    var ls = Json.parse(ok(s, a, "list_notes", "{}").json)
    assert_equal(ls.size(ls.get(0, "notes")), 2)
    var first = ls.at(ls.get(0, "notes"), 0)
    assert_equal(ls.text(ls.get(first, "title")), "Groceries", "newest first")
    var rd = ok(s, a, "read_note", '{"note":"pricing"}')
    assert_equal(rd.text, "Three tiers.\n\nAnnual first.")
    var rj = Json.parse(rd.json)
    var id = rj.number(rj.get(0, "id"))
    var rev = rj.number(rj.get(0, "revision"))
    assert_equal(rj.text(rj.get(0, "kind")), "page")
    _ = ok(s, a, "append_to_note", '{"note":"Pricing review","text":"Ask Sam."}')
    assert_equal(ok(s, a, "read_note", '{"id":' + String(id) + "}").text, "Three tiers.\n\nAnnual first.\n\nAsk Sam.")
    no(s, a, "write_note", '{"id":' + String(id) + ',"text":"overwritten","revision":' + String(rev) + "}", "changed since revision")
    no(s, a, "write_note", '{"id":' + String(id) + ',"text":"overwritten","revision":-1}', "needs the revision")  # (review: -1 was "no check")
    var missing = False
    try:
        _ = a.call("write_note", '{"id":' + String(id) + ',"text":"overwritten"}', "Test")
    except:
        missing = True
    assert_true(missing, "write_note without a revision is refused by its schema")
    rj = Json.parse(ok(s, a, "read_note", '{"id":' + String(id) + "}").json)
    rev = rj.number(rj.get(0, "revision"))
    _ = ok(s, a, "write_note", '{"id":' + String(id) + ',"text":"# Pricing\\nTwo tiers.","revision":' + String(rev) + "}")
    assert_equal(ok(s, a, "read_note", '{"id":' + String(id) + "}").text, "# Pricing\nTwo tiers.")
    var edits = s.db.count("SELECT COUNT(*) FROM agent_edits WHERE note_id = " + String(id) + " AND agent = 'Test'")
    assert_equal(edits, 3, "add's text, the append and the write are agent edits the app can undo")

    # search: title and words
    var se = Json.parse(ok(s, a, "search_notes", '{"query":"tiers"}').json)
    assert_equal(se.kind(se.get(0, "items")), J_ARRAY)
    assert_equal(se.size(se.get(0, "items")), 1)
    assert_true("Two tiers" in se.text(se.get(se.at(se.get(0, "items"), 0), "snippet")))
    se = Json.parse(ok(s, a, "search_notes", '{"query":"groceries"}').json)
    assert_equal(se.size(se.get(0, "items")), 1)
    var none = ok(s, a, "search_notes", '{"query":"zebra"}')
    assert_true("No note holds" in none.text)

    # rename, icon, move
    _ = ok(s, a, "update_note", '{"id":' + String(id) + ',"title":"Pricing (Dec)","icon":"💸"}')
    rj = Json.parse(ok(s, a, "read_note", '{"id":' + String(id) + "}").json)
    assert_equal(rj.text(rj.get(0, "title")), "Pricing (Dec)")
    assert_equal(s.db.one_text("SELECT icon FROM notes WHERE id = " + String(id)), "💸")
    assert_equal(s.db.one_text("SELECT title FROM note_search WHERE note_id = " + String(id)), "Pricing (Dec)")
    no(s, a, "update_note", '{"id":' + String(id) + "}", "Nothing to change")
    _ = ok(s, a, "move_note", '{"id":' + String(id) + ',"notebook":' + String(launch) + "}")
    ls = Json.parse(ok(s, a, "list_notes", '{"notebook":' + String(launch) + "}").json)
    assert_equal(ls.size(ls.get(0, "notes")), 1)
    no(s, a, "move_note", '{"id":' + String(id) + ',"notebook":999}', "no notebook number 999")
    _ = ok(s, a, "move_note", '{"id":' + String(id) + "}")
    assert_equal(s.db.count("SELECT COUNT(*) FROM notes WHERE notebook_id IS NULL"), 2)

    # secure notes: titles only
    _ = ok(s, a, "add_note", '{"title":"Bank PIN","text":"1234"}')
    var sid = s.db.count("SELECT id FROM notes WHERE title = 'Bank PIN'")
    _ = s.db.run("UPDATE notes SET secure = 1 WHERE id = ?", [String(sid)])
    no(s, a, "read_note", '{"id":' + String(sid) + "}", "secure note")
    no(s, a, "write_note", '{"id":' + String(sid) + ',"text":"x","revision":0}', "secure note")
    no(s, a, "append_to_note", '{"note":"Bank PIN","text":"x"}', "secure note")
    no(s, a, "update_note", '{"id":' + String(sid) + ',"title":"x"}', "secure note")
    no(s, a, "delete_note", '{"id":' + String(sid) + ',"title":"Bank PIN"}', "secure note")
    se = Json.parse(ok(s, a, "search_notes", '{"query":"1234"}').json)
    assert_equal(se.size(se.get(0, "items")), 0, "a secure note's words are never searched")

    # MCP resources: note:///<id>, newest first, secure notes left out, pages of 50 (review)
    var canvas = s.db.count("SELECT id FROM notes WHERE note_type = 'canvas' LIMIT 1")
    if canvas == 0:
        _ = s.db.run("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES ('res_t102c', 'canvas', 'Board', '{}', 'json-canvas')")
        canvas = s.db.count("SELECT id FROM notes WHERE title = 'Board'")
        _ = s.db.run("INSERT INTO note_search (note_id, title, body) VALUES (?, 'Board', 'sticky words here')", [String(canvas)])
    var page1 = s.list_resources("")
    var lj = Json.parse(page1[0])
    assert_equal(lj.kind(0), J_ARRAY)
    var listed = String("")
    for k in range(lj.size(0)):
        listed += lj.text(lj.get(lj.at(0, k), "uri")) + " "
    assert_true("note:///" + String(id) + " " in listed, "a page is listed: " + listed)
    assert_false("note:///" + String(sid) + " " in listed, "a secure note is never listed")
    assert_equal(page1[1], "", "one page when there are few")
    var rr = s.read_resource("note:///" + String(id), "Claude Code via MCP")
    assert_equal(rr.mime, "text/markdown")
    assert_equal(rr.text, "# Pricing\nTwo tiers.")
    assert_equal(s.db.one_text("SELECT note_id FROM agent_activity WHERE agent = 'Claude Code via MCP'"), String(id), "the reader is named")
    var rc = s.read_resource("note:///" + String(canvas), "Test")
    assert_equal(rc.mime, "text/plain")
    for bad in ["note:///" + String(sid), "note:///999999", "note:///abc", "file:///etc/passwd"]:
        var refused = False
        try:
            _ = s.read_resource(bad, "Test")
        except e:
            refused = True
            if bad == "note:///" + String(sid):
                assert_true("secure note" in String(e), String(e))
        assert_true(refused, bad + " should be refused")
    for k in range(60):
        _ = ok(s, a, "add_note", '{"title":"Bulk ' + String(k) + '","text":"x"}')
    var p1 = s.list_resources("")
    assert_equal(Json.parse(p1[0]).size(0), 50)
    assert_equal(p1[1], "50")
    var p2 = s.list_resources(p1[1])
    assert_true(Json.parse(p2[0]).size(0) > 10)
    assert_equal(p2[1], "")

    # delete: the exact title as a check
    no(s, a, "delete_note", '{"id":' + String(id) + ',"title":"Pricing"}', "nothing was deleted")
    _ = ok(s, a, "delete_note", '{"id":' + String(id) + ',"title":"Pricing (Dec)"}')
    no(s, a, "read_note", '{"id":' + String(id) + "}", "no such note")

    # the window's tools aren't performed here
    no(s, a, "translate_text", '{"text":"hi","to":"es"}', "without its window")
    # the window sees every change: the workspace's sequence moved on with each write
    assert_true(s.db.count("SELECT sequence FROM workspace_state WHERE id = 1") >= 10)
    # the copied setup's command, quoted for a shell (a Mac app's path has a space)
    assert_equal(shell_word("/usr/local/bin/pnote"), "/usr/local/bin/pnote")
    assert_equal(shell_word("/Applications/Personal Note.app/Contents/MacOS/PnoteMojo"), "'/Applications/Personal Note.app/Contents/MacOS/PnoteMojo'")
    assert_equal(shell_word("it's"), "'it'\\''s'")
    print("test_pnservice: PASS")
