# mojoui.http through the runtime, as an app uses it: update() asks for requests, the replies come back as Events
# from Runtime.poll. Needs scripts/http_server.py running (scripts/check.py M1 starts it):
#   HTTP_TEST_URL=http://127.0.0.1:PORT/ HTTP_TEST_DEAD=http://127.0.0.1:PORT2/ HTTP_TEST_SECRET=… build/test_http
# Prints one line per case (scripts/check.py compares them with what the server sent and saw).
from std.testing import assert_equal, assert_true
from std.os import getenv, setenv
from mojoui.app import App, Event, Runtime
from mojoui import View, Text
from mojoui.http import Http, Request, Response, Url, TLS_NEEDED
from mojoui.http_socket import SocketTransport
from mojoui.clock import now_ns

comptime GO = 1
comptime GET_JSON = 10
comptime POST_JSON = 11
comptime HEADER = 12
comptime CHUNKED = 13
comptime BIG = 14
comptime TIMEOUT = 15
comptime REFUSED = 16
comptime FAIL = 17
comptime HTTPS = 18


def name_of(msg: Int) -> String:
    var names: List[String] = ["GET", "POST", "HEADER", "CHUNKED", "BIG", "TIMEOUT", "REFUSED", "FAIL", "HTTPS"]
    return names[msg - GET_JSON]


struct Offline(App):
    """An app that didn't say HTTP = True: its requests come back as errors, nothing is sent."""
    var http: Http
    var got: List[Event]

    def __init__(out self):
        self.http = Http()
        self.got = List[Event]()

    def title(self) -> String:
        return "offline"

    def update(mut self, e: Event):
        if e.message == GO:
            self.http.get(GET_JSON, getenv("HTTP_TEST_URL") + "json")
        else:
            self.got.append(e.copy())

    def view(self) -> View:
        return Text("offline")

    def requests(mut self) -> List[Request]:
        return self.http.take()


struct Probe(App):
    comptime HTTP = True
    var http: Http
    var got: List[Event]
    var base: String

    def __init__(out self):
        self.http = Http()
        self.got = List[Event]()
        self.base = getenv("HTTP_TEST_URL")

    def title(self) -> String:
        return "http probe"

    def update(mut self, e: Event):
        if e.message == GO:
            var b = self.base
            self.http.send(Request.get(GET_JSON, b + "json"))
            self.http.send(Request.post_json(POST_JSON, b + "echo", '{"name": "Ada", "n": 3, "ok": true}'))
            self.http.send(Request.get(HEADER, b + "header?name=X-Test-Key").header_from_env("X-Test-Key", "HTTP_TEST_SECRET"))
            self.http.send(Request.get(CHUNKED, b + "chunked"))
            self.http.send(Request.get(BIG, b + "big").tagged(7))
            self.http.send(Request.get(TIMEOUT, b + "slow?ms=3000").timeout(500))
            self.http.send(Request.get(REFUSED, getenv("HTTP_TEST_DEAD") + "json"))
            self.http.send(Request.get(FAIL, b + "fail"))
            self.http.send(Request.get(HTTPS, "https://127.0.0.1:1/json"))
        else:
            self.got.append(e.copy())

    def view(self) -> View:
        return Text(String(len(self.got)) + " replies")

    def requests(mut self) -> List[Request]:
        return self.http.take()


def fnv1a(s: String) -> String:
    var h = UInt64(0xcbf29ce484222325)
    for b in s.as_bytes():
        h = (h ^ UInt64(b)) * 0x100000001b3
    var hex = String("")
    var digits = "0123456789abcdef"
    for k in range(16):
        var d = Int((h >> UInt64((15 - k) * 4)) & 15)
        hex += String(digits[byte = d : d + 1])
    return hex


def main() raises:
    assert_true(getenv("HTTP_TEST_URL") != "", "set HTTP_TEST_URL (scripts/http_server.py)")
    # URLs
    var u = Url.parse("http://localhost:8123/a/b?c=1")
    assert_equal(u.host, "localhost")
    assert_equal(u.port, 8123)
    assert_equal(u.target, "/a/b?c=1")
    assert_equal(Url.parse("http://example.com").target, "/")
    assert_equal(Url.parse("https://example.com/x").port, 443)
    for bad in ["ftp://x/", "http://", "http://h:0/", "http://h:99999/", "http://h:8x/", "http://[::1]/"]:
        var failed = False
        try:
            _ = Url.parse(bad)
        except:
            failed = True
        assert_true(failed, "refuses " + bad)
    # the transport on its own, and a header that would split the request
    assert_equal(SocketTransport.send(Request.get(0, "https://example.com/")).error, TLS_NEEDED)
    assert_true(SocketTransport.send(Request.get(0, getenv("HTTP_TEST_URL") + "json").header("X-Bad", "a\r\nX-Evil: 1")).error.find("control character").or_else(-1) >= 0)
    # nothing that would split the request line or the headers is sent (reviewer, D-570): a target with a space or a
    # control character, a method or a header name that isn't an HTTP token, a host that isn't a host name. Each comes
    # back as an error and never reaches the server (scripts/check.py M1 reads the server's log: no "evil" arrived).
    var base = getenv("HTTP_TEST_URL")
    for bad in [base + "evil x", base + "evil\r\nX-Evil: 1", base + "evil\tx", base + "evil\x7f", "http://evil\r\nX-Evil/", "http://ev il/"]:
        var failed = False
        try:
            _ = Url.parse(bad)
        except:
            failed = True
        assert_true(failed, "Url.parse refuses a target or host with a space or a control character")
        var r = SocketTransport.send(Request.get(0, bad))
        assert_equal(r.status, 0)
        assert_true(r.error.find("URL").or_else(-1) >= 0, "the transport says why: " + r.error)
    for method in ["GET /evil HTTP/1.1\r\nX-Evil: 1\r\n\r\nGET", "GET /evil", "", "G\nET", "GÉT"]:
        var r = SocketTransport.send(Request(0, method, base + "evil"))
        assert_equal(r.status, 0)
        assert_true(r.error.find("method").or_else(-1) >= 0, "a method that isn't a token: " + r.error)
    for name in ["X-Evil: 1\r\nX-A", "X Evil", "", "X-Evil:", "X-\x01"]:
        var r = SocketTransport.send(Request.get(0, base + "evil").header(name, "1"))
        assert_true(r.status == 0 and r.error.find("header name").or_else(-1) >= 0, "a header name that isn't a token: " + r.error)
        var e = SocketTransport.send(Request.get(0, base + "evil").header_from_env(name, "HTTP_TEST_SECRET"))
        assert_true(e.status == 0 and e.error.find("header name").or_else(-1) >= 0, "an env header's name that isn't a token: " + e.error)
    for value in ["a\x01b", "a\x7fb", "a\rb", "a\nb", "a\x00b"]:
        var r = SocketTransport.send(Request.get(0, base + "evil").header("X-Evil", value))
        assert_true(r.status == 0 and r.error.find("control character").or_else(-1) >= 0, "a header value with a control character: " + r.error)
    # an env header's value is read when the request goes out: one holding a control character is refused there, naming
    # the variable and never its value (it may be a secret); the server may see the connection but never a request
    # (these ask for base + "evil": goal 33's M1 reads the server's log and fails on any "evil" path; reviewer round 2)
    for value in ["a\r\nX-Evil: 1", "a\nX-Evil: 1", "a\x01b", "a\x7fb"]:  # (no NUL: an environment string ends at one)
        _ = setenv("HTTP_TEST_BAD", value)
        var r = SocketTransport.send(Request.get(0, base + "evil").header_from_env("X-Bad", "HTTP_TEST_BAD"))
        assert_true(r.status == 0 and r.error.find("control character").or_else(-1) >= 0, "an env header's value with a control character: " + r.error)
        assert_true(r.error.find("HTTP_TEST_BAD").or_else(-1) >= 0, "the error names the variable: " + r.error)
        assert_true(r.error.find("X-Evil").or_else(-1) < 0 and r.error.find("a\x01").or_else(-1) < 0 and r.error.find("a\x7f").or_else(-1) < 0, "the error never shows the value: " + r.error)
    _ = setenv("HTTP_TEST_BAD", "a\tb c")  # (a tab inside an env value is allowed too)
    var env_tab = SocketTransport.send(Request.get(0, base + "header?name=X-Tab").header_from_env("X-Tab", "HTTP_TEST_BAD"))
    assert_equal(env_tab.status, 200)
    assert_equal(env_tab.text(), "a\tb c")
    var tabbed = SocketTransport.send(Request.get(0, base + "header?name=X-Tab").header("X-Tab", "a\tb c"))  # (a tab inside a value is allowed)
    assert_equal(tabbed.status, 200)
    assert_equal(tabbed.text(), "a\tb c")
    print("SPLITS: ok")
    # through the runtime: one update asks for every case; it returns at once, the replies come later
    var rt = Runtime(Probe())
    assert_equal(rt.wake_in(0), -1)
    var t0 = now_ns()
    _ = rt.dispatch(GO)
    var dispatch_ms = Float64(now_ns() - t0) / 1e6
    assert_equal(len(rt.inflight), 9)
    var sent_at = now_ns()
    var arrived = List[Int](length=20, fill=-1)
    var deadline = now_ns() + 15_000_000_000
    while len(rt.app.got) < 9 and now_ns() < deadline:
        var w = rt.wake_in(now_ns() // 1000)
        assert_true(w >= 0 and w <= 4000, "polls often while requests are out")
        _ = rt.poll(now_ns() // 1000)
        for ref e in rt.app.got:
            if arrived[e.message] < 0:
                arrived[e.message] = (now_ns() - sent_at) // 1_000_000
    assert_equal(len(rt.app.got), 9, "every request answered")
    assert_equal(len(rt.inflight), 0)
    assert_equal(rt.wake_in(0), -1, "nothing left to wait for")
    print("DISPATCH: " + String(dispatch_ms) + " ms")
    for ref e in rt.app.got:
        var name = name_of(e.message)
        if e.message == BIG:
            assert_equal(e.id, 7)
            print("BIG: " + String(e.number) + " " + String(e.text.byte_length()) + " " + fnv1a(e.text))
        elif e.message == TIMEOUT:
            assert_equal(e.number, 0)
            print("TIMEOUT: " + String(arrived[TIMEOUT]) + " " + e.error)
        elif e.message == REFUSED or e.message == HTTPS:
            assert_equal(e.number, 0)
            assert_true(e.error != "")
            print(name + ": " + e.error)
        else:
            assert_equal(e.error, "", name)
            print(name + ": " + String(e.number) + " " + e.text)
    # an app that didn't say HTTP = True gets an error event, not a request
    var off = Runtime(Offline())
    _ = off.dispatch(GO)
    assert_equal(len(off.inflight), 0)
    assert_equal(off.wake_in(0), 0)
    _ = off.poll(0)
    assert_equal(len(off.app.got), 1)
    assert_true(off.app.got[0].error.find("HTTP = True").or_else(-1) >= 0)
    print("test_http: all passed")
