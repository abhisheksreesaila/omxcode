# mojoui.publish without a server: what a typed address becomes, and that nothing publishes before its own check
# (tests/test_publish.py: the whole way, the GTK app against an omxplorer Server).
from std.time import sleep
from std.testing import assert_equal, assert_true, assert_false
from mojoui.app import Event
from mojoui.publish import PublishPanel, server_address


def refused(typed: String) -> Bool:
    try:
        _ = server_address(typed)
        return False
    except:
        return True


def main() raises:
    assert_equal(server_address(" 10.0.0.5:8080 "), "http://10.0.0.5:8080", "http:// when no scheme is named")
    assert_equal(server_address("http://box:8080//"), "http://box:8080", "no trailing slash")
    assert_equal(server_address("https://omx.example"), "https://omx.example", "https stays https")
    assert_true(refused(""), "nothing typed")
    assert_true(refused("http://box/api"), "a path isn't an address")
    assert_true(refused("http://someone@box"), "nor is a sign-in")
    print("address: ok")
    var p = PublishPanel(100)
    assert_false(p.event(Event(99, "", 0)), "another panel's message")
    assert_false(p.event(Event(108, "", 0)), "past the panel's own")
    p.begin("/tmp/none.omx", "none")
    p.checked = ""
    assert_true(p.event(Event(103, "", 0)), "Publish is the panel's own")
    assert_false(p.busy(), "Publish before a check does nothing")
    p.checked = "http://box"
    _ = p.event(Event(100, "http://other", 0))
    assert_equal(p.checked, "", "another address has to be checked again")
    p.checked = "http://box"
    _ = p.event(Event(101, "k", 0))
    assert_equal(p.checked, "", "another key too")
    _ = p.event(Event(105, "", 0))
    assert_true(not p.open and p.key == "", "closing forgets the typed key")
    # an answer that lands: about an address nobody listens at, then one about an address changed meanwhile
    p.begin("tests/fixtures/format1.omx", "one")
    _ = p.event(Event(100, "127.0.0.1:1", 0))
    _ = p.event(Event(101, "a-key", 0))
    _ = p.event(Event(102, "", 0))
    assert_true(p.busy(), "Check asks in a job")
    while not p.poll():
        sleep(0.01)
    assert_true(p.answer.error.startswith("No answer from http://127.0.0.1:1"), p.answer.error)
    assert_equal(p.checked, "", "no answer is no check")
    _ = p.event(Event(102, "", 0))
    _ = p.event(Event(100, "http://other", 0))
    while not p.poll():
        sleep(0.01)
    assert_true(p.checked == "" and p.answer.error == "", "an answer about another address says nothing about this one")
    p.checked = "http://127.0.0.1:1"
    _ = p.event(Event(103, "", 0))
    while not p.poll():
        sleep(0.01)
    assert_true(p.checked == "http://127.0.0.1:1" and p.answer.error != "", "a failed publish keeps its check, to try again")
    _ = p.view()
    print("panel: ok")
