"""Publish over plain http, counted where it arrives: nothing before the person agreed; Check sends names, never the file; an
answer that isn't a share's path makes no link (security audit of robotics round 1: M4, M5, L5). The server is a stand-in on
this machine's own network address, so nothing leaves the machine.

    pixi run mojo run … tests/test_publish.mojo built as BIN; pixi run python tests/test_publish_plain.py BIN
"""
import http.server
import json
import socket
import subprocess
import shutil
import sys
import tempfile
import threading
from pathlib import Path

got = []


class Server(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        got.append((self.path, self.headers["Content-Type"], body))
        answer = {"ok": True, "matched_refs": ["runs.csv", "clips"], "matched_dirs": ["clips"], "missing_refs": []} if self.path.endswith("/check") else {"url": "/s/../api/shares"}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(answer).encode())

    def do_GET(self):
        self.send_response(204)
        self.end_headers()

    def log_message(self, *a):
        pass


with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
    s.connect(("192.0.2.1", 9))  # (asks the routes which address is ours; a datagram socket sends nothing)
    here = s.getsockname()[0]
srv = http.server.ThreadingHTTPServer((here, 0), Server)
threading.Thread(target=srv.serve_forever, daemon=True).start()
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_shares import write_format3_omx  # noqa: E402
omx = Path(tempfile.mkdtemp(dir=Path(sys.argv[1]).parent)) / "one.omx"
write_format3_omx(omx, source_ref="runs.csv", extra_media_ref="clips/a b.mp4")
p = subprocess.Popen([sys.argv[1], f"http://{here}:{srv.server_port}", omx], stdout=subprocess.PIPE, text=True)
asked = False
for line in p.stdout:
    if line.strip() == "ASKED":
        asked = True
        assert got == [], f"sent before the person agreed: {got}"
assert p.wait(60) == 0 and asked
assert [g[0].split("?")[0] for g in got] == ["/api/publish/check"] * 3 + ["/api/publish"], [g[0] for g in got]
assert got[0][1] == "application/json" and json.loads(got[0][2]) == {"refs": ["runs.csv", "clips/a b.mp4"]}, got[0]
assert got[3][2].startswith(b"PAR1")
shutil.rmtree(omx.parent)
print("publish-plain: ok")
