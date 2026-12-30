# mojoui.publish without a server: what a typed address becomes, and that nothing publishes before its own check
# (tests/test_publish.py: the whole way, the GTK app against an omxplorer Server).
from std.sys import argv
from std.time import sleep
from std.testing import assert_equal, assert_true, assert_false
from mojoui.app import Event
from mojoui.http import Request, Url
from mojoui.http_socket import SocketTransport, ipv4
from mojoui.publish import PublishPanel, server_address, key_travels, is_share_path, ENCRYPTED, LOCAL_PLAIN, PUBLIC_PLAIN, _file, _hash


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
    for a in ["https://omx.example", "http://localhost:8080", "http://127.0.0.1:8080"]:
        assert_equal(key_travels(a), ENCRYPTED, a)
    for a in ["http://10.0.0.5:8080", "http://192.168.1.4", "http://172.16.0.1", "http://172.31.9.9", "http://169.254.1.1", "http://100.100.1.1"]:
        assert_equal(key_travels(a), LOCAL_PLAIN, a)
    for a in ["http://8.8.8.8", "http://172.32.0.1", "http://192.169.0.1", "http://100.128.0.1", "http://11.0.0.1"]:
        assert_equal(key_travels(a), PUBLIC_PLAIN, a)
    var token = String("0123456789abcdefghijklmnopqrstuvwxyzABC-_XY")
    assert_true(is_share_path("/s/" + token), "a share's path")
    for bad in ["/s/", "/s/../api/data", "/s/" + token + "x", "/s/" + String(token[byte=1:]), "/s/" + String(token[byte=1:]) + "/", "/s/" + String(token[byte=1:]) + "\n", "//s/" + String(token[byte=1:]), "/x/" + token]:
        assert_false(is_share_path(bad), bad)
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
    var omx = String(argv()[2]) if len(argv()) > 2 else String("tests/fixtures/zero-columns.omx")
    p.begin(omx, "one")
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
    p.answer.hash = _hash(_file(omx))
    _ = p.event(Event(103, "", 0))
    while not p.poll():
        sleep(0.01)
    assert_true(p.checked == "http://127.0.0.1:1" and p.answer.error != "", "a failed publish keeps its check, to try again")
    _ = p.view()
    # a check still running when the dialog is closed and opened for another file: its answer says nothing about that one
    p.begin(omx, "one")
    _ = p.event(Event(100, "127.0.0.1:1", 0))
    _ = p.event(Event(102, "", 0))
    assert_true(p.busy(), "asking about one")
    _ = p.event(Event(105, "", 0))
    p.begin(omx, "two")
    while not p.poll():
        sleep(0.01)
    assert_true(p.checked == "" and p.answer.error == "", "the first file's answer is the second's: " + p.answer.error)
    _ = p.event(Event(101, "a-key", 0))
    # over plain http: a public address is refused, a private one asks first (nothing is sent before: test_publish_plain.py counts)
    p.begin(omx, "one")
    _ = p.event(Event(100, "http://8.8.8.8", 0))
    _ = p.event(Event(101, "a-key", 0))
    _ = p.event(Event(102, "", 0))
    while not p.poll():
        sleep(0.01)
    assert_true(p.answer.error.find("unencrypted").or_else(-1) > 0 and p.answer.ask == "" and p.checked == "", p.answer.error)
    _ = p.event(Event(106, "", 0))
    assert_false(p.busy(), "nothing to agree to")
    var near = String(argv()[1]) if len(argv()) > 1 else String("http://10.0.0.5:8080")
    _ = p.event(Event(100, near, 0))
    _ = p.event(Event(102, "", 0))
    while not p.poll():
        sleep(0.01)
    assert_true(p.answer.ask.find("unencrypted").or_else(-1) > 0 and p.answer.error == "" and p.checked == "", "asks: " + p.answer.error)
    _ = p.view()
    if len(argv()) > 1:
        print("ASKED", flush=True)
        sleep(0.5)
        _ = p.event(Event(106, "", 0))
        while not p.poll():
            sleep(0.01)
        assert_equal(p.checked, near, "checked once the person agreed: " + p.answer.error)
        assert_equal(len(p.answer.matched), 2, "a folder counts once")
        assert_equal(p.answer.folders[0], "clips")
        var said = String("")
        for n in p.view().nodes:
            said += n.text + "\n"
        assert_true(said.find("every file it points at (2)").or_else(-1) > 0 and said.find("can read everything in this folder: clips").or_else(-1) > 0, said)
        # (the file is another one by the time Publish is pressed: an agent, a second window. Nothing goes; checked again first)
        var was: List[UInt8]
        with open(omx, "r") as f:
            was = f.read_bytes()
        with open(omx, "w") as f:
            f.write_bytes(Span(was)[: len(was) - 4])
            f.write("PAR1 and more")
        _ = p.event(Event(103, "", 0))
        while not p.poll():
            sleep(0.01)
        assert_true(p.checked == "" and p.answer.link == "" and p.answer.error.find("changed after it was checked").or_else(-1) > 0, "published what nobody checked: " + p.answer.error)
        with open(omx, "w") as f:
            f.write_bytes(Span(was))
        # (a name that answers otherwise the second time: the address that was judged is the one connected to)
        var here = Url.parse(near)
        var r = SocketTransport.send(Request.get(0, "http://nowhere.invalid:" + String(here.port) + "/pinned").at(ipv4(here.host)))
        assert_true(r.status > 0, "not the address it was given: " + r.error)
        # (Check, Cancel, the dialog open for another file: a good answer to the first lets nothing be published for the second)
        _ = p.event(Event(102, "", 0))
        assert_true(p.busy(), "asking again")
        p.begin(omx, "two")
        while not p.poll():
            sleep(0.01)
        assert_equal(p.checked, "", "the first file's check is the second's")
        _ = p.event(Event(102, "", 0))  # (asks about the network again; agreed; checked)
        while not p.poll():
            sleep(0.01)
        _ = p.event(Event(106, "", 0))
        while not p.poll():
            sleep(0.01)
        _ = p.event(Event(103, "", 0))
        while not p.poll():
            sleep(0.01)
        assert_true(p.answer.link == "" and p.answer.error.find("sent no link").or_else(-1) > 0, "a link that isn't a share's: " + p.answer.link)
        p.begin(omx, "one")
        _ = p.event(Event(101, "a-key", 0))
        _ = p.event(Event(102, "", 0))
        while not p.poll():
            sleep(0.01)
        assert_true(p.answer.ask != "", "asked again the next time")
    print("panel: ok")
