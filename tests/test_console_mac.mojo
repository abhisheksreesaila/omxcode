# What the console needs on a Mac, tested anywhere (goal 108): a Mac's own answers parsed, the PATH a Finder-opened app gets,
# the folder "Install MAX" fills, and the Chat tab's translation between AG-UI and OpenAI.
#   scripts/mojo_flare.sh build -I examples/consoled -I examples/console tests/test_console_mac.mojo -o build/test_console_mac
from std.testing import assert_equal, assert_true, assert_false
from std.os import makedirs
from std.sys import CompilationTarget
from mac import parse_vm_stat, graphics_mb, longer_path, mac_memory
from supervisor import mac_fraction, mac_too_full
from maxinstall import own_max, manifest, last_line, MaxInstall
from chat import chat_body, delta_of, ModelChat, finished
from mojoui.agentchat import C_PIECE, C_ENDED, C_TYPED, C_SEND
from mojoui.app import Event
from mojoui.clock import now_ns
from api import Api

comptime VM = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                   391674.
Pages active:                                 147190.
Pages inactive:                               137600.
Pages speculative:                             35204.
Pages throttled:                                   0.
Pages wired down:                             183907.
"""


def main() raises:
    assert_equal(parse_vm_stat(VM), (391674 + 137600 + 35204) * 16384)
    assert_equal(parse_vm_stat(""), -1)
    assert_equal(parse_vm_stat("command not found"), -1)
    assert_equal(graphics_mb(17179869184), 12124)  # (MAX on that Mac says 12713115648 bytes: 12124 MB)
    if not CompilationTarget.is_macos():
        assert_equal(mac_memory()[0], "")

    # a model's share of a Mac's free memory: its weights and half the rest, never more than 4 GB of it, never over 0.9
    var gb = 1024 * 1024 * 1024
    assert_equal(mac_fraction(1 * gb, 7 * 1024), "0.57")
    assert_equal(mac_fraction(3 * gb, 24 * 1024), "0.29")
    assert_equal(mac_fraction(20 * gb, 21 * 1024), "0.9")
    assert_equal(mac_fraction(0, 0), "0.35")
    assert_equal(mac_too_full(1 * gb, 7 * 1024), "")
    assert_true("6.0 GB" in mac_too_full(4 * gb, 3 * 1024) and "3.0 GB is free" in mac_too_full(4 * gb, 3 * 1024))

    # the Finder's PATH, made longer once
    var p = longer_path("/usr/bin:/bin", "/Users/a", True)
    assert_true(p.startswith("/usr/bin:/bin:/Users/a/.pixi/bin:"))
    assert_true(p.endswith(":/opt/homebrew/bin:/usr/local/bin"))
    assert_equal(longer_path(p, "/Users/a", True), p)
    assert_false("/opt/homebrew" in longer_path("/usr/bin", "/home/a", False))
    assert_true(longer_path("", "/home/a", False).startswith("/usr/bin:/bin"))

    # an install counts only once it finished
    var home = "/tmp/test_console_mac-" + String(now_ns())
    makedirs(home + "/max/.pixi/envs/default/bin", exist_ok=True)
    with open(home + "/max/.pixi/envs/default/bin/max", "w") as f:
        f.write("#!/bin/sh\n")
    assert_equal(own_max(home), "")
    with open(home + "/max/ready", "w") as f:
        f.write("26.7.0")
    assert_equal(own_max(home), "")  # (an older console's MAX: installed again, not used)
    with open(home + "/max/ready", "w") as f:
        f.write("26.8.0")
    assert_equal(own_max(home), home + "/max/.pixi/envs/default/bin/max")
    assert_true('max-serve = "==26.8.0"' in manifest("osx-arm64") and '"osx-arm64"' in manifest("osx-arm64"))
    assert_equal(last_line("one\n two \n\n"), "two")
    var idle = MaxInstall(home)
    assert_false(idle.done())
    assert_true('"installing": false' in idle.json())

    # the Chat tab: what is asked …
    assert_equal(chat_body("m", ["user", "reasoning", "assistant", "assistant"], ["hi", "hm", "hello", ""]),
                 '{"model": "m", "stream": true, "messages": [{"role": "user", "content": "hi"}, {"role": "assistant", "content": "hello"}]}')
    # … and what comes back
    var d = delta_of('{"choices": [{"delta": {"content": "Hel"}}]}')
    assert_equal(d[0], "Hel")
    d = delta_of('{"choices": [{"delta": {"content": null, "reasoning_content": "so"}}]}')
    assert_equal(d[0], "")
    assert_equal(d[1], "so")
    d = delta_of('{"error": {"message": "out of memory"}}')
    assert_equal(d[2], "out of memory")
    for other in ["[DONE]", "", '{"choices": []}', '{"usage": {}}']:
        d = delta_of(other)
        assert_equal(d[0] + d[1] + d[2], "")

    var api = Api()
    var c = ModelChat("m")
    _ = c.update(Event(c.chat.base + C_TYPED, "hi", 0))
    _ = c.update(Event(c.chat.base + C_SEND, "", 0))
    var sent = c.requests(api)
    assert_equal(len(sent), 1)
    assert_true(sent[0].url.endswith("/admin/try/chat"))
    assert_true('"content": "hi"' in sent[0].body)
    for piece in ['{"choices":[{"delta":{"role":"assistant","reasoning":"well"}}]}', '{"choices":[{"delta":{"content":"Hel"}}]}', '{"choices":[{"delta":{"content":"lo"}}]}', "[DONE]"]:
        _ = c.update(Event(c.chat.base + C_PIECE, piece, 0))
    _ = c.update(Event(c.chat.base + C_ENDED, "", 200))
    assert_equal(c.chat.agent.last_text(), "Hello")
    assert_false(c.chat.agent.running)
    assert_false(c.chat.errored())
    # a second turn carries the first
    c.chat.send("more")
    sent = c.requests(api)
    assert_true('"content": "Hello"' in sent[0].body and '"content": "more"' in sent[0].body and not ("well" in sent[0].body))
    # the daemon's no is the reason shown
    _ = c.update(Event(c.chat.base + C_ENDED, '{"error": {"message": "Model `m` failed to start: no room"}}', 503))
    assert_true(c.chat.errored())
    assert_true("no room" in c.chat.agent.ended and "{" not in c.chat.agent.ended and "503" not in c.chat.agent.ended)  # (words, not the raw reply)
    assert_true("no room" in c.chat.agent.ended)
    # an error inside a stream that then ends well stays an error
    c.chat.send("again")
    _ = c.requests(api)
    _ = c.update(Event(c.chat.base + C_PIECE, '{"error": {"message": "out of memory"}}', 0))
    _ = c.update(Event(c.chat.base + C_ENDED, "", 200))
    assert_true(c.chat.errored() and "out of memory" in c.chat.agent.ended)
    # so does a stream that just stops
    c.chat.send("and again")
    _ = c.requests(api)
    _ = c.update(Event(c.chat.base + C_PIECE, '{"choices":[{"delta":{"content":"Hal"}}]}', 0))
    _ = c.update(Event(c.chat.base + C_ENDED, "", 200))
    assert_true(c.chat.errored() and "before it finished" in c.chat.agent.ended)
    assert_true(finished('{"choices":[{"delta":{},"finish_reason":"length"}]}') and not finished('{"choices":[{"delta":{},"finish_reason":null}]}'))
    # another model's tab: another conversation; a reply still coming is stopped, and nothing of it lands in the new one
    c.enter("m")
    assert_true(len(c.chat.agent.messages) > 0)
    c.chat.send("a long one")
    _ = c.requests(api)
    var old = c.chat.base
    c.enter("n")
    assert_equal(len(c.chat.agent.messages), 0)
    sent = c.requests(api)
    assert_equal(len(sent), 1)
    assert_true(sent[0].cancels)
    assert_false(c.update(Event(old + C_PIECE, '{"choices":[{"delta":{"content":"late"}}]}', 0)))
    _ = c.update(Event(c.chat.base + C_TYPED, "hi", 0))
    _ = c.update(Event(c.chat.base + C_SEND, "", 0))
    assert_equal(len(c.requests(api)), 1)
    assert_false(c.update(Event(old + C_ENDED, "", 200)))
    assert_true(c.chat.agent.running)
    print("console on a Mac: ok")
