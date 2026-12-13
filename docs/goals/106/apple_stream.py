"""Goal 106: proof that mojoui.http_apple's stream() hands a slow SSE stream on piece by piece (the Mac race's fix).

  pixi run python docs/goals/106/apple_stream.py          # from this box: copies the tree to the Mac, builds and runs there
  pixi run python docs/goals/106/apple_stream.py --local  # (on the Mac) the server, the probe build and its run

The server sends EVENTS server-sent events GAP_MS apart (no Content-Length: the body ends when it closes). The probe
(tests/http_apple_stream.mojo, -D MOJOUI_APPLE_HTTP) streams it through AppleTransport into a Sink and prints when each
piece arrived. Pass: every event arrives as its own piece, the first within one gap of the start (not at the end), the
pieces spread over the stream's length, and a cancel after the second piece returns within 200 ms.
Writes docs/goals/106/apple-stream.json (source_hash, rerun) and the probe's output beside it.
"""
import http.server
import json
import os
import re
import socketserver
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / "docs" / "goals" / "106"
EVENTS = 8
GAP_MS = 300
PORT = 8771
FILES = ["pixi.toml", "pixi.lock", "mojoui", "vendor", "tests/http_apple_stream.mojo", "docs/goals/106/apple_stream.py"]


class Slow(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"  # (the body ends when the connection closes, as a proxy-less SSE server's may)

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        for k in range(1, EVENTS + 1):
            try:
                self.wfile.write(f"data: event {k}\n\n".encode())
                self.wfile.flush()
            except OSError:
                return  # (the cancel run hangs up)
            time.sleep(GAP_MS / 1000)

    def log_message(self, *a):
        pass


def local():
    srv = socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Slow)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    exe = ROOT / "build" / "http_apple_stream"
    b = subprocess.run(["pixi", "run", "mojo", "build", "-I", ".", "-I", "vendor", "tests/http_apple_stream.mojo", "-D", "MOJOUI_APPLE_HTTP",
                        "-Xlinker", "-lobjc", "-Xlinker", "-framework", "-Xlinker", "Foundation", "-o", str(exe)],
                       cwd=ROOT, capture_output=True, text=True, timeout=1200)
    if b.returncode != 0:
        print("BUILD FAILED\n" + (b.stdout + b.stderr)[-3000:])
        sys.exit(1)
    r = subprocess.run([str(exe)], cwd=ROOT, capture_output=True, text=True, timeout=120,
                       env=dict(os.environ, STREAM_URL=f"http://127.0.0.1:{PORT}/"))
    srv.shutdown()
    print(r.stdout + r.stderr)


def source_hash():
    r = subprocess.run(["pixi", "run", "python", "docs/goals/106-check.py", "--hash"], cwd=ROOT, capture_output=True, text=True)
    return r.stdout.strip().splitlines()[-1] if r.returncode == 0 else "unknown"


def remote():
    host = os.environ.get("MAC_SSH", "bhoomijaprasad@10.0.0.74")
    key = os.path.expanduser(os.environ.get("MAC_SSH_KEY", "~/.ssh/edx_mac"))
    rdir = os.environ.get("MAC_SSH_DIR", "omxcode-g106")
    ssh = ["ssh", "-i", key, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host]
    lock = ["flock", "-w", "5400", os.path.expanduser("~/.cache/omx-mac.lock")]
    subprocess.run(["ping", "-c", "2", "-W", "3", host.split("@")[-1]], capture_output=True)
    subprocess.run(ssh + ["nohup caffeinate -is -t 21600 >/dev/null 2>&1 &"], check=True, timeout=60)
    tar = ROOT / "build" / "apple-stream-src.tar.gz"
    tar.parent.mkdir(exist_ok=True)
    subprocess.run(["tar", "-czf", str(tar), "--exclude=__pycache__"] + FILES, cwd=ROOT, check=True)
    subprocess.run(lock + ["scp", "-q", "-i", key, str(tar), f"{host}:{rdir}/data/apple-stream-src.tar.gz"], check=True)
    script = f"""set -euo pipefail
cd ~/{rdir} && tar -xzf data/apple-stream-src.tar.gz
export PATH=$HOME/.pixi/bin:$PWD/.pixi/envs/default/bin:$PATH
pixi run python docs/goals/106/apple_stream.py --local
"""
    r = subprocess.run(lock + ssh + ["bash", "-s"], input=script, text=True, capture_output=True, timeout=3600)
    text = r.stdout + r.stderr
    (OUT / "apple-stream.txt").write_text(text)
    facts = {m[0]: int(m[1]) for m in re.findall(r"^FACT (\S+) (-?\d+)", text, re.M)}
    pieces = [(int(m[0]), int(m[1]), m[2]) for m in re.findall(r"^PIECE full (\d+) (\d+) (.*)$", text, re.M)]
    gaps = [b[1] - a[1] for a, b in zip(pieces, pieces[1:])]
    checks = {
        "every_event_its_own_piece": facts.get("full_pieces") == EVENTS and [p[2] for p in pieces] == [f"event {k}" for k in range(1, EVENTS + 1)],
        "first_within_one_gap": 0 <= facts.get("full_first_ms", -1) < GAP_MS,
        "spread_over_the_stream": facts.get("full_last_ms", 0) - facts.get("full_first_ms", 0) >= (EVENTS - 1) * GAP_MS * 0.8,
        "status_200": facts.get("full_status") == 200,
        "cancel_returns_soon": 0 <= facts.get("cancel_after_ms", -1) < 200 and facts.get("cancel_pieces", 99) <= 3,
    }
    ok = r.returncode == 0 and all(checks.values())
    ev = {"status": "PASS" if ok else "FAIL", "checks": checks, "events": EVENTS, "gap_ms": GAP_MS, "facts": facts,
          "arrivals_ms": [p[1] for p in pieces], "gaps_ms": gaps, "machine": "the owner's M4 Mac (MAC_SSH)",
          "probe": "tests/http_apple_stream.mojo", "output": "docs/goals/106/apple-stream.txt",
          "written": time.strftime("%Y-%m-%d %H:%M:%S"), "source_hash": source_hash(),
          "rerun": "pixi run python docs/goals/106/apple_stream.py"}
    (OUT / "apple-stream.json").write_text(json.dumps(ev, indent=1) + "\n")
    print(json.dumps(ev, indent=1))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    local() if "--local" in sys.argv else remote()
