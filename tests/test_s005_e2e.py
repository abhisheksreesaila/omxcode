"""S-005 End-to-End Verification: omxplorer Server + Two-Process Shares + Multi-Viewport + Plain HTTP LAN Fallback.

Proves simultaneously on a single OMX_SERVER=1 instance:
1. Team User A (Desktop 1440x900, localhost): logs in via form, opens Data Folder drawer, opens runs.csv,
   creates a share from a format-3 investigation.
2. Team User B (Phone 390x844, plain HTTP LAN IP when available): logs in concurrently, opens a real mp4 clip,
   and proves automatic binary WebSocket WebP fallback over plain HTTP LAN (non-secure context where WebCodecs
   VideoDecoder is unavailable).
3. Anonymous Visitor C (Desktop 1440x900 + Phone 390x844, incognito zero cookies): opens /s/{token} concurrently
   with Team A & B active, renders shared data without team server bar, and loses access immediately on revoke.
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import httpx
import pyarrow as pa
import pyarrow.parquet as pq
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "build" / "omxplorer" / "web"


def _lan_ipv4() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            if ip and not ip.startswith("127."):
                return ip
    except Exception:
        pass
    return ""


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("0.0.0.0", 0))
        return s.getsockname()[1]


def _wait_ready(url: str, timeout: float = 20.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            r = httpx.get(f"{url}/health", timeout=1.0)
            if r.status_code == 200:
                return
        except Exception:
            pass
        time.sleep(0.15)
    raise RuntimeError(f"server at {url} never became ready")


def _write_omx(path: Path):
    tbl = pa.table({
        "episode": pa.array(["ep_001", "ep_002", "ep_003"], type=pa.string()),
        "score": pa.array([95.0, 88.0, 79.0], type=pa.float64()),
    })
    meta = {
        "omx": 3,
        "tabs": ["Fleet Summary"],
        "columns": [{"name": "episode", "kind": 1}, {"name": "score", "kind": 3}],
        "investigation": {"source_ref": "runs.csv", "ref_only": False, "tables": [], "media": [], "docs": [], "tracks": [], "links": []},
    }
    pq.write_table(tbl.cast(tbl.schema.with_metadata({b"omx": json.dumps(meta).encode()})), path)


def test_s005_simultaneous_e2e():
    lan_ip = _lan_ipv4()
    port = _free_port()
    local_base = f"http://127.0.0.1:{port}"
    lan_base = f"http://{lan_ip}:{port}" if lan_ip else local_base
    key = "s005-e2e-verification-key-0123456789"

    with tempfile.TemporaryDirectory(prefix="omx-s005-e2e-") as tmp:
        tp = Path(tmp)
        data_dir, inv_dir, state_dir = tp / "data", tp / "inv", tp / "state"
        for d in (data_dir, inv_dir, state_dir):
            d.mkdir()
        (data_dir / "runs.csv").write_text("episode,score\nep_001,95\nep_002,88\nep_003,79\n")
        _write_omx(inv_dir / "fleet.omx")
        clip = data_dir / "robot_run.mp4"
        subprocess.run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=400x224:rate=25:duration=4",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", str(clip),
        ], check=True, timeout=15)

        env = dict(os.environ)
        env.update({
            "OMX_SERVER": "1",
            "MOJOUI_PUBLIC": "0",
            "HOST": "0.0.0.0" if lan_ip else "127.0.0.1",
            "OMX_ACCESS_KEY": key,
            "OMX_DATA_DIR": str(data_dir),
            "OMX_INVESTIGATIONS_DIR": str(inv_dir),
            "OMX_DOCUMENTS": str(inv_dir),
            "OMX_STATE_DIR": str(state_dir),
            "OMX_CONFIG": str(tp / "config"),
            "OMXCODE_UPLOADS": str(tp / "uploads"),
            "OMX_SHARE_PER_IP": "8",
            "OMX_SHARE_MAX_SESSIONS": "10",
            "MOJOUI_PUSH": "1",
            "MOJOUI_WS_CANVAS": "1",
            "CUDA_VISIBLE_DEVICES": "",
        })
        proc = subprocess.Popen(
            [sys.executable, str(ROOT / "mojoui" / "hosts" / "web.py"), str(MOD_DIR), str(port)],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        try:
            _wait_ready(local_base)
            bearer = {"Authorization": f"Bearer {key}"}
            r_sh = httpx.post(f"{local_base}/api/shares", json={"path": "fleet.omx", "title": "S-005 Live Share"}, headers=bearer, timeout=15.0)
            assert r_sh.status_code == 200, r_sh.text
            share_id = r_sh.json()["id"]
            share_url = r_sh.json()["url"]

            with sync_playwright() as pw:
                browser = pw.chromium.launch(headless=True)

                # Team User A (Desktop 1440x900, localhost): logs in & opens runs.csv via Data Folder drawer
                ctx_a = browser.new_context(viewport={"width": 1440, "height": 900})
                page_a = ctx_a.new_page()
                errs_a = []
                page_a.on("pageerror", lambda e: errs_a.append(str(e)))
                page_a.goto(f"{local_base}/login", wait_until="domcontentloaded", timeout=15000)
                page_a.fill("#key", key)
                page_a.click("button[type=submit]")
                page_a.wait_for_selector("#mojoui-root[data-sid]", timeout=15000)
                page_a.click("#mojoui-server-toggle")
                page_a.wait_for_selector("#mojoui-server-list button:has-text('runs.csv')", timeout=10000)
                page_a.click("#mojoui-server-list button:has-text('runs.csv')")
                time.sleep(0.6)

                # Team User B (Phone 390x844, plain HTTP LAN IP if available): logs in & plays robot_run.mp4
                ctx_b = browser.new_context(viewport={"width": 390, "height": 844})
                page_b = ctx_b.new_page()
                errs_b = []
                page_b.on("pageerror", lambda e: errs_b.append(str(e)))
                page_b.goto(f"{lan_base}/login", wait_until="domcontentloaded", timeout=15000)
                page_b.fill("#key", key)
                page_b.click("button[type=submit]")
                page_b.wait_for_selector("#mojoui-root[data-sid]", timeout=15000)
                is_sec_b = page_b.evaluate("() => window.isSecureContext")
                page_b.evaluate("""async () => {
                    const sid = document.getElementById('mojoui-root').dataset.sid;
                    await fetch(`/api/open/${sid}`, {
                        method: 'POST', credentials: 'same-origin',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ scope: 'data', path: 'robot_run.mp4' }),
                    });
                }""")
                page_b.wait_for_selector("canvas", timeout=15000)
                time.sleep(1.2)
                stats_b = page_b.evaluate("() => window.mojouiStreamStats || {}")
                if lan_ip:
                    assert is_sec_b is False, "expected plain HTTP LAN to be non-secure context"
                    assert stats_b.get("transport") == "ws" and stats_b.get("codec") == "webp", f"plain HTTP LAN must auto-select WS WebP: {stats_b}"
                    assert stats_b.get("webpFrames", 0) >= 2, f"expected live WS WebP frames on plain HTTP LAN: {stats_b}"
                    print(f"   Plain HTTP LAN ({lan_ip}, phone 390x844) auto-selected WS WebP: {stats_b}")
                else:
                    print(f"   Team User B (phone 390x844, localhost fallback): {stats_b}")

                # Anonymous Visitor C (Desktop 1440x900 + Phone 390x844, incognito zero cookies) concurrently!
                for vp_name, vp in (("desktop", {"width": 1440, "height": 900}), ("phone", {"width": 390, "height": 844})):
                    ctx_c = browser.new_context(viewport=vp)
                    page_c = ctx_c.new_page()
                    errs_c = []
                    page_c.on("pageerror", lambda e: errs_c.append(str(e)))
                    page_c.goto(f"{lan_base}{share_url}", wait_until="domcontentloaded", timeout=20000)
                    page_c.wait_for_selector("#mojoui-root[data-sid^='sh_']", timeout=15000)
                    txt_c = page_c.inner_text("body")
                    assert "ep_001" in txt_c or "Fleet Summary" in txt_c or "episode" in txt_c, f"{vp_name} share empty: {txt_c[:200]}"
                    assert page_c.locator("#mojoui-server-bar").count() == 0
                    assert not errs_c, f"visitor {vp_name} JS errors: {errs_c}"
                    print(f"   Anonymous Visitor ({vp_name} {vp['width']}x{vp['height']} on {lan_base}): rendered cleanly, 0 JS errors")
                    ctx_c.close()

                assert not errs_a, f"Team User A JS errors: {errs_a}"
                assert not errs_b, f"Team User B JS errors: {errs_b}"
                ctx_a.close()
                ctx_b.close()
                browser.close()

            # Revoke share and confirm immediate 404
            r_rev = httpx.post(f"{local_base}/api/shares/{share_id}/revoke", headers=bearer, timeout=10.0)
            assert r_rev.status_code == 200
            assert httpx.get(f"{local_base}{share_url}?boot=1", timeout=5.0).status_code == 404
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
    print("ALL S-005 END-TO-END TESTS PASSED!")


if __name__ == "__main__":
    test_s005_simultaneous_e2e()
