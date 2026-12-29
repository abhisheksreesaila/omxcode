"""A stand-in for the Hugging Face Hub (robotics round 2, L2): serves folders as datasets at one commit, over http with byte ranges, and
counts what it's asked and what it sends. The files are answered by another "host" after a redirect, as the Hub's are.

    hub = FakeHub({"lab/tiny": Path("…")}); hub.url → MOJOUI_HF_BASE; hub.sent, hub.asked, hub.auth; hub.close()"""
import http.server
import json
import re
import threading
import urllib.parse
from pathlib import Path

SHA = "0123456789abcdef0123456789abcdef01234567"


class _Hub(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def answer(self, code, body=b"", **headers):
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def json(self, what):
        self.answer(200, json.dumps(what).encode(), Content_Type="application/json")

    def do_POST(self):
        form = urllib.parse.parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        self.route(form.get("paths", []))

    def do_GET(self):
        self.route(None)

    do_HEAD = do_GET  # (the same answer without its body)

    def route(self, paths):
        hub = self.server.hub
        url = urllib.parse.urlsplit(self.path)
        path = urllib.parse.unquote(url.path)
        with hub.lock:
            hub.asked.append(path)
            hub.auth.append((path, self.headers.get("Authorization")))
        if hub.refuse and hub.refuse[0] in path:
            return self.answer(hub.refuse[1], b"no")
        if hub.once and hub.once[0] in path:
            code, hub.once = hub.once[1], None
            return self.answer(code, b"later")
        if hub.chunked and hub.chunked[0] in path:  # (as many bytes as it likes, and no length said)
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            try:
                for i in range(0, len(hub.chunked[1]), 65536):
                    piece = hub.chunked[1][i : i + 65536]
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(piece), piece))
                self.wfile.write(b"0\r\n\r\n")
            except OSError:
                self.close_connection = True
            return
        if m := re.fullmatch(r"/cdn/([^/]+/[^/]+)/(.+)", path):
            return self.file(hub.folders[m[1]] / m[2])
        m = re.fullmatch(r"/(?:api/)?datasets/([^/]+/[^/]+)/(revision|tree|paths-info|resolve)/([^/]+)(?:/(.*))?", path)
        if not m or m[1] not in hub.folders:
            return self.answer(401, b'{"error":"Repository not found"}')
        root, what, rev, rest = hub.folders[m[1]], m[2], m[3], m[4]
        if rev not in ("main", SHA):
            return self.answer(404)
        if what == "revision":
            return self.json({"id": m[1], "sha": SHA})
        assert rev == SHA, "asked for main, not the commit"
        if what == "resolve":
            return self.answer(302, b"to the other host", Location=f"http://localhost:{self.server.server_port}/cdn/{m[1]}/{urllib.parse.quote(rest)}")
        found = [root / p for p in paths] if what == "paths-info" else sorted((root / rest).rglob("*"))
        self.json(hub.listing or [{"type": "file" if p.is_file() else "directory", "path": str(p.relative_to(root)), "size": hub.claims.get(p.name, p.stat().st_size) if p.is_file() else 0} for p in found if p.exists()])

    def file(self, f):
        hub = self.server.hub
        if not f.is_file():
            return self.answer(404)
        size = f.stat().st_size
        gap = hub.claims.get(f.name, size) - size  # (a file that says it's longer: its own bytes at the start, and again at the end)
        if gap > 0 and "Range" in self.headers and self.command == "GET":
            a, b = (int(x) for x in self.headers["Range"].removeprefix("bytes=").split("-"))
            whole = f.read_bytes()
            body = bytearray(b - a + 1)
            for at in (0, gap):
                lo, hi = max(a, at), min(b + 1, at + size)
                if lo < hi:
                    body[lo - a : hi - a] = whole[lo - at : hi - at]
            return self.answer(206, bytes(body), Content_Range=f"bytes {a}-{b}/{size + gap}")
        a, b = 0, size - 1
        ranged = "Range" in self.headers and not hub.no_ranges
        if ranged:
            x, y = self.headers["Range"].removeprefix("bytes=").split("-")
            a, b = int(x), min(int(y), size - 1) if y else size - 1
        self.send_response(206 if ranged else 200)
        if ranged:
            self.send_header("Content-Range", f"bytes {a}-{b}/{size}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(b - a + 1))
        self.end_headers()
        if self.command == "HEAD":
            return
        with open(f, "rb") as h:
            h.seek(a)
            left = b - a + 1
            while left > 0:
                piece = h.read(min(left, 65536))
                hub.slow.wait(hub.delay) if hub.delay else None
                try:
                    self.wfile.write(piece)
                except OSError:
                    self.close_connection = True
                    return
                with hub.lock:
                    hub.sent += len(piece)
                left -= len(piece)


class _Web(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass  # (a client that stopped half way: that's what some tests do)


class FakeHub:
    def __init__(self, folders):
        self.folders = {k: Path(v) for k, v in folders.items()}
        self.lock = threading.Lock()
        self.slow = threading.Event()
        self.delay = 0.0  # seconds before each 64 KB
        self.refuse = None  # (part of a path, code)
        self.no_ranges = False
        self.listing = None  # what tree says, whatever is there
        self.claims = {}  # a file's name → the size said of it
        self.once = None  # (part of a path, code): that answer, one time
        self.chunked = None  # (part of a path, body): that body in chunks, whatever was asked for
        self.web = _Web(("127.0.0.1", 0), _Hub)
        self.web.hub = self
        self.url = f"http://127.0.0.1:{self.web.server_port}"
        self.reset()
        threading.Thread(target=self.web.serve_forever, daemon=True).start()

    def reset(self):
        self.sent, self.asked, self.auth = 0, [], []

    def close(self):
        self.web.shutdown()
        self.web.server_close()
