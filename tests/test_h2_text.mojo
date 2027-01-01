# Header text over cleartext HTTP/2 that isn't UTF-8 (D-12628): one raw byte 0x80 in a cookie, a webhook's signature, a range
# or a path reached a handler as a String that isn't text, and the first cut beside it ended the server for everyone. Each
# is sent here as plain bytes, Huffman-coded, and from the connection's own table; the request is refused (as HTTP/1 refuses
# it), and the server must answer the next one.
#   scripts/mojo_flare.sh build tests/test_h2_text.mojo -o build/test_h2_text && build/test_h2_text
from std.os import getenv, makedirs
from std.testing import assert_equal, assert_true

from mojoui.accounts import cookie
from mojoui.serve import Server, Service, Req, Reply
from mojoui.static import Static
from mojoui.webhooks import stripe_check
from mojoui import libc

comptime GET = UInt8(0x82)  # HPACK's own table: ":method: GET", …
comptime HTTP = UInt8(0x86)  # … and ":scheme: http"


struct Api(Service):
    var files: Static

    def __init__(out self, folder: String) raises:
        self.files = Static(folder, "/static/")

    def tick(mut self):
        pass

    def stop(mut self):
        pass

    def answer(mut self, mut req: Req) -> Reply:
        if req.path == "/who":
            return Reply.text("who=" + cookie(req, "s"))
        if req.path == "/hook":
            return Reply.text("check=" + String(stripe_check(req.header("stripe-signature"), "", "whsec", 0, 300)))
        if req.path.startswith("/static/"):
            var r = self.files.handle(req)
            return Reply.text("file=" + String(r.status))
        return Reply.text("ok")


def text(s: String) -> List[UInt8]:
    return List[UInt8](s.as_bytes())


def add(mut to: List[UInt8], more: List[UInt8]):
    for b in more:
        to.append(b)


def field(name: String, value: List[UInt8], huffman: Bool = False, keep: Bool = False) -> List[UInt8]:
    """A header as HPACK's literal with its name written out; `keep`: the connection's table remembers it."""
    var out: List[UInt8] = [UInt8(0x40) if keep else UInt8(0), UInt8(name.byte_length())]
    add(out, text(name))
    out.append(UInt8(len(value)) | (UInt8(0x80) if huffman else UInt8(0)))
    add(out, value)
    return out^


def request(path: List[UInt8], more: List[UInt8]) -> List[UInt8]:
    """A GET's header block."""
    var out: List[UInt8] = [GET, HTTP, 0x04, UInt8(len(path))]
    add(out, path)
    add(out, [0x01, 1])
    add(out, text("h"))
    add(out, more)
    return out^


def frame(kind: Int, flags: Int, stream: Int, body: List[UInt8]) -> List[UInt8]:
    var n = len(body)
    var out: List[UInt8] = [UInt8(n >> 16), UInt8((n >> 8) & 255), UInt8(n & 255), UInt8(kind), UInt8(flags), 0, 0, 0, UInt8(stream)]
    add(out, body)
    return out^


struct Line(Movable):
    """One HTTP/2 connection, opened by its preface."""

    var fd: Int
    var got: List[UInt8]

    def __init__(out self, port: Int) raises:
        var to: List[UInt8] = [2, 0, UInt8(port >> 8), UInt8(port & 255), 127, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0]
        self.fd = Int(libc.socket(2, 1, 0))
        self.got = List[UInt8]()
        var ok = libc.connect(self.fd, Int(to.unsafe_ptr()), 16)
        _ = len(to)
        if self.fd < 0 or ok != 0:
            raise Error("no connection")
        var hello = text("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
        add(hello, frame(4, 0, 0, List[UInt8]()))
        self.send(hello)

    def send(self, bytes: List[UInt8]):
        _ = libc.send(self.fd, Int(bytes.unsafe_ptr()), len(bytes), 0)
        _ = len(bytes)

    def ask(mut self, stream: Int, block: List[UInt8]) raises -> String:
        """The body of the answer to a request on `stream`, or "refused"; raises when the server closes or says nothing for 10 s."""
        self.send(frame(1, 5, stream, block))
        var body = List[UInt8]()
        var buf = List[UInt8](length=4096, fill=0)
        while True:
            while len(self.got) >= 9:
                var n = (Int(self.got[0]) << 16) | (Int(self.got[1]) << 8) | Int(self.got[2])
                if len(self.got) < 9 + n:
                    break
                var kind = Int(self.got[3])
                var ends = Int(self.got[4]) & 1 == 1
                var mine = Int(self.got[8]) == stream
                if kind == 0 and mine:
                    for k in range(n):
                        body.append(self.got[9 + k])
                var refused = kind == 3 and mine
                if kind == 7:
                    raise Error("the server ended the connection")
                var left = List[UInt8]()
                for k in range(9 + n, len(self.got)):
                    left.append(self.got[k])
                self.got = left^
                if refused:
                    return "refused"
                if mine and ends and kind < 2:
                    return String(from_utf8=body)
            var wait: List[Int32] = [Int32(self.fd), 1]  # (struct pollfd: the socket, and "something to read")
            var ready = libc.poll(Int(wait.unsafe_ptr()), 1, 10_000)
            _ = len(wait)
            if ready <= 0:
                raise Error("no answer in 10 s")
            var n = Int(libc.recv(self.fd, Int(buf.unsafe_ptr()), len(buf), 0))
            if n <= 0:
                raise Error("the server closed the connection")
            for k in range(n):
                self.got.append(buf[k])

    def close(self):
        _ = libc.close(self.fd)


def answered(port: Int, what: String, block: List[UInt8], want: String) raises:
    """`want` comes back, and another connection is answered after it."""
    print("h2 text:", what)
    var l = Line(port)
    assert_equal(l.ask(1, block), want, what)
    l.close()
    var next = Line(port)
    assert_equal(next.ask(1, request(text("/who"), field("cookie", text("s=abc")))), "who=abc", "the request after " + what)
    next.close()


def main() raises:
    var folder = getenv("TMPDIR", "/tmp") + "/mojoui-h2-text-" + String(libc.getpid())
    makedirs(folder, exist_ok=True)
    with open(folder + "/a.txt", "w") as f:
        f.write("a file")
    var server = Server.start(Api(folder), workers=2)
    var port = server.port
    var none = List[UInt8]()
    var who = text("/who")
    # text stays as it came, in any alphabet
    answered(port, "a cookie in Japanese", request(who, field("cookie", text("s=日本語 😀"))), "who=日本語 😀")
    answered(port, "a signature", request(text("/hook"), field("stripe-signature", text("t=0,v1=é"))), "check=401")
    answered(port, "a file", request(text("/static/a.txt"), none), "file=200")
    # bytes that aren't text
    answered(port, "a cookie with a raw byte", request(who, field("cookie", [0x73, 0x3D, 0x80])), "refused")
    answered(port, "the same, Huffman-coded", request(who, field("cookie", [0x44, 0x1F, 0xFF, 0xCD], huffman=True)), "refused")
    answered(port, "a character cut short", request(who, field("cookie", [0x73, 0x3D, 0xE6, 0x97])), "refused")
    answered(port, "a signature with a raw byte", request(text("/hook"), field("stripe-signature", [0x74, 0x3D, 0x30, 0x2C, 0x76, 0x31, 0x3D, 0x80])), "refused")
    answered(port, "a signature's time with a raw byte", request(text("/hook"), field("stripe-signature", [0x74, 0x3D, 0x80])), "refused")
    var range_ = text("bytes=")
    range_.append(0xA9)
    answered(port, "a range with a raw byte", request(text("/static/a.txt"), field("range", range_)), "refused")
    var path = text("/static/")
    path.append(0xA9)
    answered(port, "a path with a raw byte", request(path, none), "refused")
    # a field the connection's table keeps is the same field when it is named by its number, and the table stays in step
    print("h2 text: a raw byte kept in the connection's table")
    var l = Line(port)
    assert_equal(l.ask(1, request(who, field("cookie", [0x73, 0x3D, 0x80], keep=True))), "refused")
    var more = field("x-other", text("1"), keep=True)
    more.append(0x80 | 63)  # (62 is the newest entry, 63 the cookie before it)
    assert_equal(l.ask(3, request(who, more)), "refused")
    assert_equal(l.ask(5, request(who, field("cookie", text("s=abc")))), "who=abc", "the same connection goes on")
    l.close()
    server.stop()
    print("h2 text: ok")
