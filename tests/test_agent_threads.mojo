# Goal 106 M4: threads that last (mojoui.agentthreads + AgentChat.keep_threads). The store's round trip (two threads:
# messages, state, a surface), the seq guard and the `gone` list, delete, rename, the schema version; then AgentChat on a
# file: two threads made through AG-UI events (one with a render_ui screen and an A2UI surface), the threadId each run
# sends, a fresh chat on the same file (a restarted app) showing the newest thread drawn again, switching, the thread
# list's buttons, delete; then a damaged file, a missing folder, a folder that can't be written and a newer schema, none
# of which may crash the chat.
from std.testing import assert_equal, assert_true
from std.os import getenv, listdir
from mojoui.app import Event
from mojoui.view import View, TEXT, BUTTON
from mojoui.json import json_string
from mojoui.libc import unlink, getpid
from mojoui.files import file_exists, private_write
from mojoui.sqlite import Database
from mojoui.agentchat import AgentChat, C_PIECE, C_ENDED, C_THREADS, C_NEW_THREAD, C_OPEN_THREAD, C_DELETE_THREAD
from mojoui.agentthreads import (
    ThreadStore, SavedThread, save_thread, thread_op, OP_DELETE, OP_RENAME, THREADS_SCHEMA, MAX_THREAD_BYTES, title_of,
)

comptime B = 20_000
comptime BASIC = "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"


def texts(v: View) -> List[String]:
    var out = List[String]()
    for ref n in v.nodes:
        if n.kind == TEXT or n.kind == BUTTON:
            out.append(n.text)
    return out^


def has(v: View, word: String) -> Bool:
    """Any view's words (a Text, a Button, Markdown's paragraphs) say `word`."""
    for ref n in v.nodes:
        if n.text.find(word).or_else(-1) >= 0:
            return True
    return False


def tagged(v: View, prefix: String) -> List[String]:
    var out = List[String]()
    for ref n in v.nodes:
        if n.name.startswith(prefix):
            out.append(String(n.name[byte = prefix.byte_length() :]))
    return out^


def button(v: View, title: String) -> Int:
    for ref n in v.nodes:
        if n.kind == BUTTON and n.text == title:
            return n.msg
    return -1


def repeat(text: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += text
    return out^


def gone(path: String):
    for suffix in ["", "-wal", "-shm"]:
        _ = unlink(path + suffix)


def ev(mut chat: AgentChat, json: String):
    _ = chat.update(Event(B + C_PIECE, json, 0))


def finish(mut chat: AgentChat):
    _ = chat.update(Event(B + C_ENDED, "", 200))


def say(mut chat: AgentChat, words: String):
    chat.draft = words
    chat.send(words)


def plain_reply(mut chat: AgentChat, id: String, words: String):
    ev(chat, '{"type":"RUN_STARTED","threadId":"x","runId":"r"}')
    ev(chat, '{"type":"TEXT_MESSAGE_START","messageId":"' + id + '","role":"assistant"}')
    ev(chat, '{"type":"TEXT_MESSAGE_CONTENT","messageId":"' + id + '","delta":' + json_string(words) + "}")
    ev(chat, '{"type":"TEXT_MESSAGE_END","messageId":"' + id + '"}')
    ev(chat, '{"type":"RUN_FINISHED","threadId":"x","runId":"r"}')
    finish(chat)


def screen_reply(mut chat: AgentChat):
    """A reply with words, a state snapshot, a render_ui screen and an A2UI surface whose text is bound to its data."""
    var ui = '{"ui":{"component":"Card","title":"Lisbon, three days","children":[{"component":"Text","text":"Tram pass 6.40 a day"}]}}'
    var surface = ('{"surfaceId":"s1","catalogId":"' + BASIC + '","operations":['
                   + '{"version":"1.0","createSurface":{"surfaceId":"s1","catalogId":"' + BASIC + '","dataModel":{"greeting":"Ola from A2UI"}}},'
                   + '{"version":"1.0","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Column","children":["t1"]},'
                   + '{"id":"t1","component":"Text","text":{"@path":"/greeting"}}]}}]}')
    ev(chat, '{"type":"RUN_STARTED","threadId":"x","runId":"r"}')
    ev(chat, '{"type":"STATE_SNAPSHOT","snapshot":{"budget":{"days":3,"city":"Lisbon"}}}')
    ev(chat, '{"type":"TEXT_MESSAGE_START","messageId":"a2","role":"assistant"}')
    ev(chat, '{"type":"TEXT_MESSAGE_CONTENT","messageId":"a2","delta":"Here is your budget."}')
    ev(chat, '{"type":"TEXT_MESSAGE_END","messageId":"a2"}')
    ev(chat, '{"type":"TOOL_CALL_START","toolCallId":"c1","toolCallName":"render_ui","parentMessageId":"a2"}')
    ev(chat, '{"type":"TOOL_CALL_ARGS","toolCallId":"c1","delta":' + json_string(ui) + "}")
    ev(chat, '{"type":"TOOL_CALL_END","toolCallId":"c1"}')
    ev(chat, '{"type":"ACTIVITY_SNAPSHOT","messageId":"genui:s1","activityType":"generative-ui-surface","replace":true,"content":' + surface + "}")
    ev(chat, '{"type":"RUN_FINISHED","threadId":"x","runId":"r"}')
    finish(chat)


def main() raises:
    var dir = getenv("TMPDIR", "/tmp") + "/test_agent_threads-" + String(getpid())
    var path = dir + "/threads.db"

    # ---- the store on its own ----
    gone(path)
    var store = ThreadStore(path)
    assert_true(store.ok(), "a store in a folder that wasn't there: " + store.problem)
    assert_true(file_exists(path), "the file is made")
    var db = Database(path)
    assert_equal(db.count("PRAGMA user_version"), THREADS_SCHEMA, "the schema is versioned")
    var one = SavedThread("t1", "Hello there", '[{"id":"u1","role":"user","content":"Hello there"}]', '{"n":1}', "", 1, 1, 1, 1000)
    var two = SavedThread("t2", "Budget", '[{"id":"u1","role":"user","content":"Budget"}]', '{"days":3}', '{"surfaces":[],"activities":{}}', 2, 1, 1, 2000)
    save_thread(path, one)
    save_thread(path, two)
    var listed = store.list()
    assert_equal(len(listed), 2)
    assert_equal(listed[0].id, "t2", "the newest first")
    var got = store.load("t2")
    assert_true(Bool(got) and got.value().messages == two.messages and got.value().state == two.state and got.value().surfaces == two.surfaces
                and got.value().runs == 2, "a thread's row reads back as written")
    var older = SavedThread("t2", "Budget", '[]', '{}', "", 0, 0, 0, 0)
    save_thread(path, older)
    var still = store.load("t2")
    assert_equal(still.value().state, '{"days":3}', "an older save (a lower seq) never overwrites a newer one")
    thread_op(path, OP_RENAME, "t1", "Greeting")
    one.seq = 2
    save_thread(path, one)
    var named = store.load("t1")
    assert_equal(named.value().title, "Greeting", "a name given by rename stays through later saves")
    thread_op(path, OP_DELETE, "t1")
    assert_true(not store.load("t1"), "deleted")
    one.seq = 3
    save_thread(path, one)
    assert_true(not store.load("t1"), "a save that lands after the delete doesn't bring the thread back")
    assert_equal(len(store.list()), 1)
    assert_equal(title_of("  a\nb  "), "a b")
    # a rename on a thread whose first save hasn't landed (review round 1): the rename's UPDATE finds no row, the first
    # save inserts the first message's title, then the save rename_thread sends again (named, a newer seq) puts the name
    thread_op(path, OP_RENAME, "t3", "Trip")
    var first3 = SavedThread("t3", "Hello", '[]', '{}', "", 1, 1, 1, 3000)
    save_thread(path, first3)
    assert_equal(store.load("t3").value().title, "Hello", "(the race as it was: the rename lost)")
    save_thread(path, SavedThread("t3", "Trip", '[]', '{}', "", 1, 2, 1, 3000, True))
    assert_equal(store.load("t3").value().title, "Trip", "the named save puts the name")
    assert_true(store.load("t3").value().named, "and marks it given")
    first3.seq = 3
    save_thread(path, first3)
    assert_equal(store.load("t3").value().title, "Trip", "a later save without the name keeps it")
    save_thread(path, SavedThread("t4", "Trip 2", '[]', '{}', "", 1, 2, 1, 3000, True))
    save_thread(path, SavedThread("t4", "Hi", '[]', '{}', "", 1, 1, 1, 3000))
    assert_equal(store.load("t4").value().title, "Trip 2", "the other order: the older unnamed save is turned away")
    thread_op(path, OP_DELETE, "t3")
    thread_op(path, OP_DELETE, "t4")
    print("store: ok (round trip, newest first, seq guard, rename, delete, gone)")

    # ---- AgentChat keeps its threads ----
    path = dir + "/chat.db"
    gone(path)
    var chat = AgentChat("http://unused/", base=B, canvas_base=2000)
    chat.keep_threads("test", path)
    assert_true(chat.store.ok(), chat.store.problem)
    var first_id = chat.thread_id()
    assert_true(first_id.startswith("t") and first_id != "thread-1", "a fresh thread id")
    say(chat, "Hello there")
    var reqs = chat.requests()
    assert_equal(len(reqs), 1)
    assert_true(reqs[0].body.find('"threadId":' + json_string(first_id)).or_else(-1) >= 0, "the thread id rides in the RunAgentInput")
    plain_reply(chat, "a1", "Hello! Ask me for a budget.")
    _ = chat.update(Event(B + C_NEW_THREAD, "", 0))
    var second_id = chat.thread_id()
    assert_true(second_id != first_id and len(chat.agent.messages) == 0, "New chat: another id, nothing said yet")
    say(chat, "Budget for three days in Lisbon")
    reqs = chat.requests()
    assert_true(reqs[0].body.find('"threadId":' + json_string(second_id)).or_else(-1) >= 0, "the new thread's id in its run")
    screen_reply(chat)
    assert_equal(len(chat.screens.uis), 1, "the screen is shown")
    assert_equal(chat.a2ui.count(), 1, "the surface is shown")
    var before = chat.agent.messages_json()
    var state_before = chat.agent.state.dump()
    chat.flush()
    assert_equal(chat.store_error, "", "saves landed")
    assert_equal(len(chat.threads), 2)
    assert_equal(chat.threads[0].id, second_id, "the list: the newest first")
    assert_equal(chat.threads[1].title, "Hello there", "a thread is called by its first message")

    # a restarted app: a fresh chat on the same file
    var again = AgentChat("http://unused/", base=B, canvas_base=2000)
    again.keep_threads("test", path)
    assert_equal(again.thread_id(), second_id, "the newest thread opens")
    assert_equal(again.agent.messages_json(), before, "its messages come back")
    assert_equal(again.agent.state.dump(), state_before, "its shared state comes back")
    assert_equal(len(again.screens.uis), 1, "its render_ui screen is made again")
    assert_equal(again.screens.uis[0].problem, "")
    assert_equal(again.a2ui.count(), 1, "its A2UI surface is made again")
    var v = again.view()
    assert_true(has(v, "Tram pass 6.40 a day") and has(v, "Lisbon, three days"), "the screen is drawn, not just text")
    assert_true(has(v, "Ola from A2UI"), "the surface is drawn with its bound data")
    assert_true(has(v, "Budget for three days in Lisbon") and has(v, "Here is your budget."), "the words")
    _ = again.update(Event(B + C_THREADS, "", 0))
    v = again.view()
    var ids = tagged(v, "thread:")
    assert_equal(len(ids), 2, "the list shows both threads")
    assert_true((ids[0] == second_id and ids[1] == first_id), "by id, newest first")
    _ = again.update(Event(button(v, "Hello there"), "", 0))
    assert_equal(again.thread_id(), first_id, "a row opens its thread")
    assert_equal(len(again.screens.uis), 0, "no screens in that one")
    assert_equal(again.a2ui.count(), 0)
    assert_true(has(again.view(), "Hello! Ask me for a budget."))
    say(again, "And a second question")
    reqs = again.requests()
    assert_true(reqs[0].body.find('"threadId":' + json_string(first_id)).or_else(-1) >= 0 and reqs[0].body.find("Hello! Ask me").or_else(-1) >= 0,
                "a reopened thread runs on with its id and its history")
    assert_true(reqs[0].body.find('"runId":' + json_string(first_id + "-run2")).or_else(-1) >= 0, "run ids go on from the saved count")
    plain_reply(again, "a9", "Second answer.")
    assert_true(again.open_thread(second_id), "switch back")
    assert_equal(len(again.screens.uis), 1)
    assert_true(again.open_thread(first_id))
    assert_equal(len(again.agent.messages), 4, "a switch reads the save still under way, or the file")
    again.flush()
    print("chat: ok (two threads, threadId, restart, list, switch)")

    # delete through the list, then another restart
    _ = again.update(Event(B + C_THREADS, "", 0))
    v = again.view()
    var del_msg = -1
    for ref n in v.nodes:
        if n.name == "thread-delete:" + first_id:
            del_msg = n.msg
    assert_true(del_msg == B + C_DELETE_THREAD + 0, "the open thread's Delete")
    _ = again.update(Event(del_msg, "", 0))
    assert_equal(again.thread_id(), second_id, "deleting the open thread opens the newest other")
    assert_equal(len(again.threads), 1)
    again.flush()
    var third = AgentChat("http://unused/", base=B, canvas_base=2000)
    third.keep_threads("test", path)
    assert_equal(len(third.threads), 1, "the delete lasts")
    assert_equal(third.threads[0].id, second_id)
    print("delete: ok")

    # a thread past the cap keeps its newest messages
    var big = AgentChat("http://unused/", base=B, canvas_base=2000)
    gone(dir + "/big.db")
    big.keep_threads("test", dir + "/big.db")
    var line = repeat("x", 100_000)
    for i in range(30):
        big.agent.say("question " + String(i) + " " + line)
    big.save()
    big.flush()
    var big2 = AgentChat("http://unused/", base=B, canvas_base=2000)
    big2.keep_threads("test", dir + "/big.db")
    var kept = len(big2.agent.messages)
    assert_true(kept > 0 and kept < 30, "the oldest left out: kept " + String(kept))
    assert_true(big2.agent.messages[kept - 1].content.startswith("question 29"), "the newest kept")
    big2.agent.say("next")
    var newest = big2.agent.messages[len(big2.agent.messages) - 1].id.copy()
    var same = 0
    for ref m in big2.agent.messages:
        if m.id == newest:
            same += 1
    assert_equal(same, 1, "a message said after reopening gets an id no kept message has")
    print("cap: ok (" + String(kept) + " of 30 messages kept)")

    # a rename while the thread's first save is under way (review round 1): the name lasts, whichever write lands first
    var rn = AgentChat("http://unused/", base=B, canvas_base=2000)
    gone(dir + "/rename.db")
    rn.keep_threads("test", dir + "/rename.db")
    say(rn, "Hello there")
    assert_true(rn.rename_thread(rn.thread_id(), "Lisbon trip"), "renamed at once")
    rn.flush()
    var rn2 = AgentChat("http://unused/", base=B, canvas_base=2000)
    rn2.keep_threads("test", dir + "/rename.db")
    assert_equal(len(rn2.threads), 1)
    assert_equal(rn2.threads[0].title, "Lisbon trip", "the name given before the first save landed")
    plain_reply(rn, "a1", "Hi!")
    rn.flush()
    var rn3 = AgentChat("http://unused/", base=B, canvas_base=2000)
    rn3.keep_threads("test", dir + "/rename.db")
    assert_equal(rn3.threads[0].title, "Lisbon trip", "and through the saves after it")
    # an A2UI action is kept as soon as it's sent, as a typed message is (act saves, review round 1)
    rn.act('{"version":"1.0","action":{"name":"choose_plan","surfaceId":"s","sourceComponentId":"b","timestamp":"t","context":{"seats":12}}}')
    rn.flush()
    var rn4 = AgentChat("http://unused/", base=B, canvas_base=2000)
    rn4.keep_threads("test", dir + "/rename.db")
    var last = rn4.agent.messages[len(rn4.agent.messages) - 1].content.copy()
    assert_true(last.startswith("Choose plan"), "the action's message is in the file before its run ends: " + last)
    print("rename: ok")

    # ---- files that can't be used ----
    var bad = dir + "/damaged.db"
    gone(bad)
    assert_true(private_write(bad, repeat("this is not a database, just words ", 200)), "a damaged file written")
    var c4 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c4.keep_threads("test", bad)
    assert_true(c4.store.ok(), "a damaged file is moved aside and a new one made: " + c4.store.problem)
    assert_true(c4.store.problem.find("moved aside").or_else(-1) >= 0, c4.store.problem)
    say(c4, "still works")
    plain_reply(c4, "a1", "yes")
    c4.flush()
    assert_equal(c4.store_error, "")
    var c5 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c5.keep_threads("test", "/proc/no-such-place/threads.db")
    assert_true(not c5.store.ok() and c5.store.problem != "", "a folder that can't be written: the store is off")
    say(c5, "works without a file")
    plain_reply(c5, "a1", "it does")
    c5.flush()
    assert_equal(len(c5.agent.messages), 2, "the chat goes on in memory")
    var newer = dir + "/newer.db"
    gone(newer)
    var nd = Database(newer)
    nd.exec("PRAGMA user_version = 99; CREATE TABLE theirs(x)")
    var c6 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c6.keep_threads("test", newer)
    assert_true(not c6.store.ok() and c6.store.problem.find("newer version").or_else(-1) >= 0, "a newer schema is left alone: " + c6.store.problem)
    assert_equal(nd.count("SELECT count(*) FROM sqlite_master WHERE name = 'threads'"), 0, "and not written to")
    var empty_file = dir + "/empty.db"
    gone(empty_file)
    assert_true(private_write(empty_file, ""), "an empty file")
    var c7 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c7.keep_threads("test", empty_file)
    assert_true(c7.store.ok(), "an empty file is a fresh store: " + c7.store.problem)
    # a file another connection holds (a second instance of the app writing): busy, not damaged: left where it is
    var held = dir + "/held.db"
    gone(held)
    var holder = Database(held)
    holder.exec("CREATE TABLE theirs(x); INSERT INTO theirs VALUES (1)")
    holder.exec("BEGIN EXCLUSIVE")  # (rollback-journal mode: nobody else may even read until it ends)
    var c8 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c8.keep_threads("test", held)
    assert_true(not c8.store.ok() and c8.store.problem.find("locked").or_else(-1) >= 0, "a held file turns the store off: " + c8.store.problem)
    assert_true(c8.store.problem.find("moved aside").or_else(-1) < 0, "and isn't called damaged: " + c8.store.problem)
    for name in listdir(dir):
        assert_true(not name.startswith("held.db.damaged"), "a held file is never moved aside: " + name)
    holder.exec("COMMIT")
    assert_equal(holder.count("SELECT count(*) FROM theirs"), 1, "its data is where it was")
    say(c8, "works without the file")
    plain_reply(c8, "a1", "in memory")
    c8.flush()
    assert_equal(len(c8.agent.messages), 2, "the chat goes on in memory")
    var c9 = AgentChat("http://unused/", base=B, canvas_base=2000)
    c9.keep_threads("test", held)
    assert_true(c9.store.ok(), "once it's free, the same file is used: " + c9.store.problem)
    print("files: ok (damaged moved aside, unwritable off, newer schema left alone, empty file, a held file left alone)")
    print("test_agent_threads: all passed")
