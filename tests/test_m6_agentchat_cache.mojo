# M6 AgentChat finalized-message View cache behavioral tests.
#   pixi run mojo run -I . -I vendor tests/test_m6_agentchat_cache.mojo
from std.os import remove
from std.testing import assert_true, assert_equal
from mojoui import *
from mojoui.view import Node, VSTACK, HSTACK, TABLE, _container_take, _scroll_take, TableGrid
from mojoui.agentchat import AgentChat, C_COPY, C_THOUGHT, C_PIECE
from mojoui.agentthreads import SavedThread, save_thread, MAX_THREAD_BYTES
from mojoui.agui import Message, ToolCall
from mojoui.clock import now_ns


def views_identical(a: View, b: View) -> Bool:
    if len(a.nodes) != len(b.nodes):
        return False
    for i in range(len(a.nodes)):
        if a.nodes[i] != b.nodes[i]:
            return False
    return True


def view_has_text(v: View, needle: String) -> Bool:
    for ref n in v.nodes:
        if n.text.find(needle).or_else(-1) >= 0:
            return True
        for ref o in n.options:
            if o.find(needle).or_else(-1) >= 0:
                return True
    return False


def _seed(mut chat: AgentChat):
    for k in range(4):
        chat.agent.messages.append(Message("u" + String(k), "user", "Question " + String(k), List[ToolCall](), ""))
        chat.agent.messages.append(Message("r" + String(k), "reasoning", "Thinking **step** " + String(k), List[ToolCall](), ""))
        var body = (
            "### Turn " + String(k) + "\n\n"
            + "Text with **bold**, *em*, `code`, [link](https://example.com).\n\n"
            + "| A | B |\n| - | - |\n| 1 | " + String(k) + " |\n\n"
            + "```mojo\nvar x = " + String(k) + "\n```\n"
        )
        chat.agent.messages.append(Message("a" + String(k), "assistant", body, List[ToolCall](), ""))


def test_cached_equals_uncached() raises:
    var fresh = AgentChat("http://127.0.0.1:1/agent")
    var cached = AgentChat("http://127.0.0.1:1/agent")
    _seed(fresh)
    _seed(cached)
    cached.sync_msg_cache()

    assert_equal(len(cached._msg_cache), len(cached.agent.messages))
    assert_true(len(cached._msg_cache[2].views) > 0, "assistant message must be cached")
    assert_true(len(cached._msg_cache[1].views) > 0, "reasoning message must be cached")

    var vf = fresh.view()
    var vc = cached.view()
    assert_true(views_identical(vf, vc), "cached AgentChat.view() must equal uncached node-for-node")

    # Actions like Copy / unfolding Thought still match uncached
    _ = fresh.update(Event(fresh.base + C_COPY + 2, "", 0))
    _ = cached.update(Event(cached.base + C_COPY + 2, "", 0))
    _ = fresh.update(Event(fresh.base + C_THOUGHT + 1, "", 0))
    _ = cached.update(Event(cached.base + C_THOUGHT + 1, "", 0))
    assert_true(views_identical(fresh.view(), cached.view()), "copied/unfolded view must stay identical")

    # Prove cache hits are actually taken (not silently re-parsing Markdown):
    # inject marker Views into cached assistant[2] and unfolded reasoning[1].
    var saved_r = cached._msg_cache[1].views.copy()
    var saved_a = cached._msg_cache[2].views.copy()
    cached._msg_cache[1].views = [Text("__REASON_CACHE_HIT__")]
    cached._msg_cache[2].views = [Text("__REPLY_CACHE_HIT__")]
    var marked = cached.view()
    assert_true(view_has_text(marked, "__REASON_CACHE_HIT__"), "unfolded reasoning must hit _msg_cache")
    assert_true(view_has_text(marked, "__REPLY_CACHE_HIT__"), "assistant reply must hit _msg_cache")
    cached._msg_cache[1].views = saved_r^
    cached._msg_cache[2].views = saved_a^

    # Same-length in-place content mutation must miss digest and render fresh words
    var orig = cached.agent.messages[2].content
    var mutated = orig.replace("Turn 0", "Turn 9")
    assert_equal(orig.byte_length(), mutated.byte_length())
    cached.agent.messages[2].content = mutated
    fresh.agent.messages[2].content = mutated
    assert_true(views_identical(fresh.view(), cached.view()), "same-length mutation must invalidate digest")

    # Same content moved to a new index (prepend a user message) must not serve stale slot
    cached.agent.messages.insert(0, Message("u_pre", "user", "Inserted first", List[ToolCall](), ""))
    fresh.agent.messages.insert(0, Message("u_pre", "user", "Inserted first", List[ToolCall](), ""))
    assert_true(views_identical(fresh.view(), cached.view()), "shifted message index must not hit wrong cache entry")
    cached.sync_msg_cache()
    assert_true(views_identical(fresh.view(), cached.view()), "re-synced shifted messages must match uncached")


def test_streaming_and_lifecycle() raises:
    var chat = AgentChat("http://127.0.0.1:1/agent")
    chat.feed([
        '{"type":"RUN_STARTED","threadId":"t1","runId":"r1"}',
        '{"type":"TEXT_MESSAGE_START","messageId":"m1","role":"assistant"}',
        '{"type":"TEXT_MESSAGE_CONTENT","messageId":"m1","delta":"Hello **world**"}',
        '{"type":"TEXT_MESSAGE_END","messageId":"m1"}',
        '{"type":"RUN_FINISHED","threadId":"t1","runId":"r1"}',
    ])
    assert_equal(len(chat.agent.messages), 1)
    assert_equal(len(chat._msg_cache), 1)
    assert_true(len(chat._msg_cache[0].views) > 0, "completed streamed message must be cached")

    # Active streaming assistant message at tail must NOT be cached prematurely
    chat.agent.messages.append(Message("u2", "user", "Next", List[ToolCall](), ""))
    chat.agent.messages.append(Message("m2", "assistant", "streaming", List[ToolCall](), ""))
    chat.agent.running = True
    chat.sync_msg_cache()
    assert_equal(len(chat._msg_cache), 3)
    assert_equal(len(chat._msg_cache[2].views), 0, "active streaming assistant tail must not be cached")
    assert_true(len(chat._msg_cache[0].views) > 0, "prior message stays cached")

    # Active streaming reasoning message must NOT be cached prematurely, and view matches uncached
    chat.agent.running = False
    _ = chat.update(Event(chat.base + C_PIECE, '{"type":"RUN_STARTED","threadId":"t1","runId":"r2"}', 0))
    _ = chat.update(Event(chat.base + C_PIECE, '{"type":"REASONING_MESSAGE_START","messageId":"r2","role":"reasoning"}', 0))
    _ = chat.update(Event(chat.base + C_PIECE, '{"type":"REASONING_MESSAGE_CONTENT","messageId":"r2","delta":"thinking **live**"}', 0))
    var r_idx = len(chat.agent.messages) - 1
    assert_equal(chat.agent.reasoning_open, "r2")
    assert_equal(len(chat._msg_cache[r_idx].views), 0, "active streaming reasoning must not be cached")
    var fresh_r = AgentChat("http://127.0.0.1:1/agent")
    for ref m in chat.agent.messages:
        fresh_r.agent.messages.append(m.copy())
    fresh_r.agent.running = True
    fresh_r.agent.reasoning_open = "r2"
    assert_true(views_identical(fresh_r.view(), chat.view()), "streaming reasoning view must match uncached")
    _ = chat.update(Event(chat.base + C_PIECE, '{"type":"REASONING_MESSAGE_END","messageId":"r2"}', 0))
    _ = chat.update(Event(chat.base + C_PIECE, '{"type":"RUN_FINISHED","threadId":"t1","runId":"r2"}', 0))
    assert_true(len(chat._msg_cache[r_idx].views) > 0, "finished reasoning must be cached")

    # regenerate() drops trailing messages after last user message and shrinks _msg_cache cleanly
    chat.agent.running = False
    chat.regenerate()
    assert_equal(len(chat.agent.messages), 2)
    assert_equal(len(chat._msg_cache), 2)
    chat.agent.running = False

    # Switching threads via load_thread() resets and repopulates _msg_cache for the target thread
    var db = "/tmp/test_m6_threads_" + String(now_ns()) + ".sqlite"
    chat.keep_threads("m6test", db)
    var t1 = String("t-alpha")
    var t2 = String("t-beta")
    chat.agent.messages = [
        Message("u_a", "user", "Alpha question", List[ToolCall](), ""),
        Message("a_a", "assistant", "Alpha **reply**", List[ToolCall](), ""),
    ]
    var m1 = chat.agent.saved_messages(MAX_THREAD_BYTES)
    save_thread(db, SavedThread(t1, "Alpha", m1[0], "{}", "", 1, 1, 2, 1000))
    chat.agent.messages = [
        Message("u_b", "user", "Beta question", List[ToolCall](), ""),
        Message("a_b", "assistant", "Beta **reply**", List[ToolCall](), ""),
    ]
    var m2 = chat.agent.saved_messages(MAX_THREAD_BYTES)
    save_thread(db, SavedThread(t2, "Beta", m2[0], "{}", "", 1, 1, 2, 2000))
    assert_true(chat.load_thread(t1))
    assert_equal(len(chat._msg_cache), 2)
    assert_true(len(chat._msg_cache[1].views) > 0)
    assert_true(view_has_text(chat.view(), "Alpha "))
    assert_true(chat.load_thread(t2))
    assert_equal(len(chat._msg_cache), 2)
    assert_true(len(chat._msg_cache[1].views) > 0)
    assert_true(view_has_text(chat.view(), "Beta "))
    try:
        remove(db)
    except:
        pass
    try:
        remove(db + "-wal")
    except:
        pass
    try:
        remove(db + "-shm")
    except:
        pass

    # new_thread clears cache cleanly
    chat.agent.running = False
    assert_true(chat.new_thread())
    assert_equal(len(chat._msg_cache), 0)


def test_move_containers_parity() raises:
    # VStack / HStack: _container_take matches VStack/HStack node-for-node, skipping empty Views and remapping indices
    var v_ref = VStack(HStack(Text("a").fill(), View([]), Text("b").grow(), spacing=6), Card(Text("c")), spacing=10)
    var h_kids = List[View]()
    h_kids.append(Text("a").fill())
    h_kids.append(View([]))
    h_kids.append(Text("b").grow())
    var v_kids = List[View]()
    v_kids.append(_container_take(Node(HSTACK, spacing=6), h_kids^))
    v_kids.append(Card(Text("c")))
    var v_mv = _container_take(Node(VSTACK, spacing=10), v_kids^)
    assert_true(views_identical(v_ref, v_mv), "_container_take must match _container node-for-node")
    assert_equal(v_mv.nodes[0].children, [1, 4])
    assert_equal(v_mv.nodes[1].children, [2, 3])
    assert_equal(v_mv.nodes[4].children, [5])

    # _scroll_take matches Scroll node-for-node (non-empty and empty)
    var sc_ref = Scroll(v_ref.copy(), height=240, pinned=True, keep="chat")
    var sc_mv = _scroll_take(v_mv^, height=240, pinned=True, keep="chat")
    assert_true(views_identical(sc_ref, sc_mv), "_scroll_take must match Scroll node-for-node")
    var sc_empty_ref = Scroll(View([]), height=100)
    var sc_empty_mv = _scroll_take(View([]), height=100)
    assert_true(views_identical(sc_empty_ref, sc_empty_mv), "empty _scroll_take must match Scroll")

    # Positional TABLE preserves empty View placeholder as empty VSTACK
    var cells = List[View]()
    cells.append(Text("H1"))
    cells.append(View([]))
    var tbl = TableGrid(cells^, columns=2)
    assert_equal(len(tbl.nodes), 3)
    assert_equal(tbl.nodes[0].children, [1, 2])
    assert_equal(tbl.nodes[2].kind, VSTACK)


def main() raises:
    test_move_containers_parity()
    test_cached_equals_uncached()
    test_streaming_and_lifecycle()
    print("test_m6_agentchat_cache: OK")
