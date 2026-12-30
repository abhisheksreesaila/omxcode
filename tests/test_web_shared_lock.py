"""On a GPU machine the web host serializes every session on one lock (SHARED_LOCK, on wherever /dev/nvidia0 exists).
That lock must not also re-run the app's init_shared on each new tab: omxplorer's reads its starter folder into
process-wide lists, so a second call grows them and races the other tabs (Neon, review of 066d4277). An app that counted
shared loads at start (workbook, analytics) still reports them per session ("SHARED: 1 load, 2 sessions", goal 9)."""
import os
import sys
import tempfile
from pathlib import Path

from starlette.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_web_mid_rebuild_click as base  # noqa: E402  (its FakeMod: a minimal web-host module)

web = base.web


class SharedMod(base.FakeMod):
    def __init__(self, loads):
        super().__init__()
        self.loads = loads
        self.init_calls = 0

    def init_shared(self):
        self.init_calls += 1
        return self.loads


def run(loads, tabs=3):
    web.PUBLIC = True
    web.SHARED_LOCK = True  # (as on a machine with /dev/nvidia0)
    web.MAX_SESSIONS, web.NEW_PER_S, web.IP_PER_S, web.PER_IP = 12, 1000.0, 1000.0, 6
    mod = SharedMod(loads)
    sys.modules["mojoui_app"] = mod
    try:
        with tempfile.TemporaryDirectory() as td:
            app = web.make_app(td)
            with TestClient(app) as client:
                for i in range(tabs):
                    r = client.get("/?boot=1", headers={"X-Real-IP": f"10.9.1.{i + 1}"})
                    assert r.status_code == 200, r.status_code
    finally:
        os.close(mod.wfd)
    return mod.init_calls


def main():
    calls = run(loads=0)
    assert calls == 1, f"an app with no counted loads: init_shared ran {calls} times for 3 tabs (once, at start)"
    calls = run(loads=1)
    assert calls == 4, f"an app that counts loads: init_shared ran {calls} times (start + one report per tab)"
    print("web-shared-lock: ok (no per-tab init_shared under the GPU lock; counted loads still reported)")


if __name__ == "__main__":
    main()
