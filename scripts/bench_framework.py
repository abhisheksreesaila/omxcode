"""M0 foundational benchmark runner: Mojo core + HTTP/SSE + job wake + Web host hot path.

Usage:
    pixi run python scripts/bench_framework.py
"""
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from scripts.http_server import TestServer


def run_mojo_bench():
    bin_path = ROOT / "build" / "bench_framework"
    src_path = ROOT / "tests" / "bench_framework.mojo"
    bin_path.parent.mkdir(parents=True, exist_ok=True)
    need_build = "--rebuild" in sys.argv or not bin_path.exists() or src_path.stat().st_mtime > bin_path.stat().st_mtime
    if need_build:
        cmd = ["bash", "-lc", f"cd {ROOT} && scripts/mxbuild.sh tests/bench_framework.mojo -o build/bench_framework"]
        subprocess.run(cmd, check=True)
    with TestServer() as srv:
        env = dict(os.environ, HTTP_TEST_URL=srv.url)
        out = subprocess.check_output([str(bin_path)], env=env, text=True)
    metrics = {}
    for line in out.splitlines():
        if line.startswith("BENCH_") and "=" in line:
            k, v = line.split("=", 1)
            metrics[k] = v
    return metrics


def run_web_bench():
    """Measures web.py hot-path serialization/FastHTML render AND jobs_ended wake latency with 1 vs 20 tabs."""
    from fasthtml.common import to_xml
    import mojoui.hosts.web as web_mod

    # 1. Measure JSON parse + FastHTML render on a 301-node screen
    nodes = [
        {"kind": 3, "text": "", "msg": 0, "style": 0, "spacing": 0, "value": 0, "hint": "", "msg2": 0, "size": 0,
         "pad_v": 0, "pad_h": 0, "w": 0, "h": 0, "min_w": 0, "max_w": 0, "grows": True, "fills": True,
         "align_items": 0, "justify_items": 0, "name": "root", "tip": "", "a11y_name": "",
         "width_from_parent": False, "height_from_parent": False, "x": 0, "y": 0, "options": [],
         "children": list(range(1, 26))}
    ]
    for c in range(25):
        base = len(nodes)
        kids = list(range(base + 1, base + 12))
        nodes.append(
            {"kind": 3, "text": "", "msg": 0, "style": 1, "spacing": 8, "value": 0, "hint": "", "msg2": 0, "size": 0,
             "pad_v": 16, "pad_h": 16, "w": 0, "h": 0, "min_w": 0, "max_w": 0, "grows": False, "fills": True,
             "align_items": 1, "justify_items": 0, "name": f"card-{c}", "tip": "", "a11y_name": "",
             "width_from_parent": True, "height_from_parent": False, "x": 0, "y": 0, "options": [], "children": kids}
        )
        for k in range(11):
            nodes.append(
                {"kind": 2 if k % 3 == 0 else 1, "text": f"Card {c} item {k} value 12,458.32",
                 "msg": 100 + c if k % 3 == 0 else 0, "style": 3 if k % 3 == 0 else 0, "spacing": 0, "value": 0,
                 "hint": "rename" if k % 3 == 0 else "", "msg2": 0, "size": 0, "pad_v": 0, "pad_h": 0, "w": 0, "h": 0,
                 "min_w": 0, "max_w": 0, "grows": False, "fills": False, "align_items": 0, "justify_items": 0,
                 "name": f"item-{k}", "tip": "", "a11y_name": "", "width_from_parent": False,
                 "height_from_parent": False, "x": 0, "y": 0, "options": [], "children": []}
            )

    raw = json.dumps(nodes)
    t0 = time.perf_counter_ns()
    for _ in range(300):
        _ = json.loads(raw)
    json_loads_us = (time.perf_counter_ns() - t0) / 300 / 1000.0

    class MockMod:
        def row(self, h, lid, i):
            return ""

    class MockS:
        def __init__(self):
            self.nodes = nodes
            self.shape = 1
            self.images = {}
            self.focus = None
            self.list_top = {}
            self.mod = MockMod()
            self.handle = 0
            self.origin = ""

    s = MockS()
    _ = to_xml(web_mod.render(s, 0, "sid1"), indent=False)
    t0 = time.perf_counter_ns()
    for _ in range(100):
        _ = to_xml(web_mod.render(s, 0, "sid1"), indent=False)
    fasthtml_us = (time.perf_counter_ns() - t0) / 100 / 1000.0

    web_wake_ms = measure_web_jobs_wake()
    return {
        "WEB_JSON_LOADS_301_US": f"{json_loads_us:.1f}",
        "WEB_FASTHTML_301_US": f"{fasthtml_us:.1f}",
        **web_wake_ms,
    }


def measure_web_jobs_wake():
    """Spin up web.py's real make_app() with a mock mojoui_app module and measure wake_pipe -> jobs() latency
    across 1 tab and 20 tabs."""
    import tempfile
    import importlib
    from starlette.testclient import TestClient

    r_fd, w_fd = os.pipe()
    fx_r_fd, fx_w_fd = os.pipe()
    os.set_blocking(w_fd, False)
    os.set_blocking(fx_w_fd, False)

    state = {"jobs_calls": 0, "poll_calls": 0, "target_t": 0, "ev": threading.Event(), "target_h": 1, "fx_sid": 1}

    with tempfile.TemporaryDirectory() as td:
        (Path(td) / "mojoui_app.py").write_text("""
import json, time
_STATE = None
_NEXT = 1
def bind(st, rfd, fxrfd):
    global _STATE, _RFD, _FXRFD
    _STATE = st
    _RFD = rfd
    _FXRFD = fxrfd
def init_shared(): return 1
def new_session():
    global _NEXT
    h = _NEXT; _NEXT += 1
    return h
def title(h): return "mock"
def theme(h): return "\\x1f\\x1f\\x1f\\x1f{}"
def theme_key(h): return ""
def logo(h): return ""
def view(h):
    return '[{"kind":1,"text":"ok","msg":0,"style":0,"spacing":0,"value":0,"hint":"","msg2":0,"size":0,"pad_v":0,"pad_h":0,"w":0,"h":0,"min_w":0,"max_w":0,"grows":false,"fills":false,"align_items":0,"justify_items":0,"name":"","tip":"","a11y_name":"","width_from_parent":false,"height_from_parent":false,"x":0,"y":0,"options":[],"children":[]}]'
def wake_fd(): return _RFD
def fx_wake_fd(): return _FXRFD
def fx_wake_take():
    sid = _STATE["fx_sid"]
    return json.dumps({"broadcast": 1 if sid == 0 else 0, "fx": [sid] if sid > 0 else []})
def session_id(h): return h
def has_jobs(h): return 1 if h == _STATE["target_h"] else 0
def wake_in(h): return -1
def jobs(h):
    _STATE["jobs_calls"] += 1
    if h == _STATE["target_h"] and not _STATE["ev"].is_set():
        _STATE["target_t"] = time.perf_counter_ns()
        _STATE["ev"].set()
    return "{}"
def poll(h):
    _STATE["poll_calls"] += 1
    if h == _STATE["target_h"] and not _STATE["ev"].is_set():
        _STATE["target_t"] = time.perf_counter_ns()
        _STATE["ev"].set()
    return '{"rebuild":false,"patches":[]}'
def close(h): pass
""")
        sys.path.insert(0, td)
        sys.modules.pop("mojoui_app", None)
        import mojoui_app
        mojoui_app.bind(state, r_fd, fx_r_fd)
        import mojoui.hosts.web as web_mod

        app = web_mod.make_app(td)
        client = TestClient(app, base_url="http://127.0.0.1:5001", client=("127.0.0.1", 50000))
        for _ in range(20):
            resp = client.get("/?boot=1")
            assert resp.status_code == 200, f"GET / returned {resp.status_code}: {resp.text[:200]}"

        # Measure 10 isolated job wakes (spaced 15 ms apart so each is an isolated job, not a video burst)
        lat_ms = []
        state["jobs_calls"] = 0
        for _ in range(10):
            time.sleep(0.015)
            state["ev"].clear()
            t0 = time.perf_counter_ns()
            os.write(w_fd, b"\x01")
            assert state["ev"].wait(2.0), "job wake timed out"
            lat_ms.append((state["target_t"] - t0) / 1e6)
        lat_ms.sort()
        jobs_per_wake = state["jobs_calls"] / 10.0

        # Measure 10 targeted FX wakes (HTTP reply for session #1 among 20 tabs, zero sleep)
        fx_lat_ms = []
        state["poll_calls"] = 0
        state["jobs_calls"] = 0
        for _ in range(10):
            state["ev"].clear()
            state["fx_sid"] = 1
            t0 = time.perf_counter_ns()
            os.write(fx_w_fd, b"\x01")
            assert state["ev"].wait(1.0), "fx wake timed out"
            fx_lat_ms.append((state["target_t"] - t0) / 1e6)
        fx_lat_ms.sort()
        fx_calls_per_wake = (state["poll_calls"] + state["jobs_calls"]) / 10.0

        os.close(w_fd)
        os.close(fx_w_fd)
        time.sleep(0.05)
        os.close(r_fd)
        os.close(fx_r_fd)
        sys.path.remove(td)
        sys.modules.pop("mojoui_app", None)

    return {
        "WEB_JOB_WAKE_MEDIAN_MS": f"{lat_ms[len(lat_ms)//2]:.3f}",
        "WEB_JOB_CALLS_PER_WAKE_20TABS": f"{jobs_per_wake:.1f}",
        "WEB_FX_WAKE_MEDIAN_MS": f"{fx_lat_ms[len(fx_lat_ms)//2]:.3f}",
        "WEB_FX_CALLS_PER_WAKE_20TABS": f"{fx_calls_per_wake:.1f}",
    }


def main():
    print("Running Mojo foundational benchmarks...")
    m = run_mojo_bench()
    print("Running Web host benchmarks...")
    w = run_web_bench()
    print("\n=== M0 BENCHMARK RESULTS ===")
    for k, v in list(m.items()) + list(w.items()):
        print(f"  {k:<32s} = {v}")


if __name__ == "__main__":
    main()
