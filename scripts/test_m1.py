"""Test runner for tests/test_m1_wakeups.mojo: starts an HTTP/1.1 test server that counts accepted TCP connections,
emits 103 Early Hints, serves 2 MiB chunked replies, tests stale keep-alive close recovery, slow/fast concurrency,
and SSE trickle streaming.

Usage:
    pixi run python scripts/test_m1.py
"""
import json
import os
import socket
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

ROOT = Path(__file__).resolve().parent.parent


class CountingHTTPServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, addr, handler):
        super().__init__(addr, handler)
        self.conns = 0
        self.dropped = 0
        self.lock = threading.Lock()

    def get_request(self):
        sock, addr = super().get_request()
        with self.lock:
            self.conns += 1
        return sock, addr


class M1Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def handle_one_request(self):
        if getattr(self, "_drop_next", False):
            # Wait for the client to actually send the next request on the reused keep-alive socket,
            # then close WITHOUT replying — this bypasses _socket_clean and forces the client's retry path!
            line = self.rfile.readline(65537)
            if line:
                while True:
                    hdr = self.rfile.readline(65537)
                    if not hdr or hdr in (b"\r\n", b"\n"):
                        break
                with self.server.lock:
                    self.server.dropped += 1
            self.close_connection = True
            return
        return super().handle_one_request()

    def _reply(self, status, body, ctype="text/plain; charset=utf-8", close=False):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        if close:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        q = parse_qs(url.query)
        if url.path == "/reset":
            with self.server.lock:
                self.server.conns = 0
                self.server.dropped = 0
            self._reply(200, b"ok")
        elif url.path == "/stats":
            with self.server.lock:
                c = self.server.conns
            self._reply(200, f"conns={c}".encode())
        elif url.path == "/dropped":
            with self.server.lock:
                d = self.server.dropped
            self._reply(200, f"dropped={d}".encode())
        elif url.path == "/json":
            self._reply(200, json.dumps({"hello": "world"}).encode(), "application/json")
        elif url.path == "/drop-next":
            # Reply keep-alive (socket stays clean & idle in pool), then drop the NEXT request after reading it.
            self._reply(200, b"armed")
            self._drop_next = True
        elif url.path == "/early-hints":
            # Send 103 Early Hints + 100 Continue followed by the real 200 OK on the same keep-alive connection!
            body = b"real-body-after-103"
            raw = (
                b"HTTP/1.1 103 Early Hints\r\nLink: </app.css>; rel=preload\r\n\r\n"
                b"HTTP/1.1 100 Continue\r\n\r\n"
                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: "
                + str(len(body)).encode()
                + b"\r\n\r\n"
                + body
            )
            self.wfile.write(raw)
        elif url.path == "/big-chunked":
            # 2 MiB in 128 x 16 KiB chunks (O(N^2) decoder would copy ~128 MiB+ and take seconds)
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            block = b"A" * 16384
            hdr = f"{len(block):X}\r\n".encode()
            for _ in range(128):
                self.wfile.write(hdr + block + b"\r\n")
            self.wfile.write(b"0\r\n\r\n")
        elif url.path == "/slow":
            ms = int(q.get("ms", ["400"])[0])
            time.sleep(ms / 1000.0)
            self._reply(200, f"slept {ms}".encode())
        elif url.path == "/trickle":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            n = int(q.get("n", ["5"])[0])
            ms = int(q.get("ms", ["15"])[0])
            for k in range(n):
                b = f"data: tick {k}\n\n".encode()
                self.wfile.write(f"{len(b):X}\r\n".encode() + b + b"\r\n")
                self.wfile.flush()
                time.sleep(ms / 1000.0)
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        else:
            self._reply(404, b"not found")

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(n)
        out = json.dumps({"method": "POST", "body": json.loads(body)}).encode()
        self._reply(200, out, "application/json")


def _needs_build(bin_path: Path) -> bool:
    if "--rebuild" in os.sys.argv or not bin_path.exists():
        return True
    bin_m = bin_path.stat().st_mtime
    sources = [ROOT / "tests/test_m1_wakeups.mojo"]
    sources.extend((ROOT / "mojoui").glob("*.mojo"))
    return any(p.stat().st_mtime > bin_m for p in sources)


def main():
    bin_path = ROOT / "build" / "test_m1_wakeups"
    bin_path.parent.mkdir(parents=True, exist_ok=True)
    if _needs_build(bin_path):
        subprocess.run(
            ["pixi", "run", "mojo", "build", "-I", str(ROOT), "-I", str(ROOT / "vendor"),
             str(ROOT / "tests/test_m1_wakeups.mojo"), "-o", str(bin_path)],
            check=True,
        )
    srv = CountingHTTPServer(("127.0.0.1", 0), M1Handler)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        env = dict(os.environ, M1_TEST_URL=f"http://127.0.0.1:{port}/")
        subprocess.run([str(bin_path)], env=env, check=True)
    finally:
        srv.shutdown()
        srv.server_close()


if __name__ == "__main__":
    main()
