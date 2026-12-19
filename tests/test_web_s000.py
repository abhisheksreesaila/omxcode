"""S-000 tests: web host per-session open_path, set_allowed_paths, BOOT_JS pathname preservation,
and multi-user sessions in OMX_SERVER=1 mode."""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WEB_PY = ROOT / "mojoui" / "hosts" / "web.py"


def test_boot_js_preserves_pathname():
    src = WEB_PY.read_text()
    assert "const base = location.pathname || '/';" in src
    assert "location.replace(base + '?boot=1' + location.hash)" in src
    assert "history.replaceState(null, '', base + location.hash)" in src
    assert "location.replace('/?boot=1'" not in src
    assert "def busy_page(words, retry_href=\"/\"):" in src


def test_open_path_and_allowed_paths_hooks():
    """Verify mojoui_app exports open_path and set_allowed_paths, opens a real .omx before first view(),
    and refuses paths outside the allowlist."""
    mod_dir = ROOT / "build" / "omxplorer" / "web"
    assert (mod_dir / "mojoui_app.so").exists(), f"missing {mod_dir / 'mojoui_app.so'}"
    # Create a real format-2 .omx file via tests/test_omx_files or pyarrow? Use pyarrow with valid omx format-2 metadata.
    with tempfile.TemporaryDirectory() as td:
        import pyarrow as pa
        import pyarrow.parquet as pq
        omx_path = Path(td) / "demo_inv.omx"
        secret_csv = Path(td) / "secret.csv"
        secret_csv.write_text("secret_col\n9999\n")
        meta = json.dumps({
            "omx": 2,
            "columns": [
                {"name": "region", "format": {"style": 0, "decimals": -1, "thousands": True, "parens": False, "symbol": "$"}, "style": 0},
                {"name": "revenue", "format": {"style": 0, "decimals": -1, "thousands": True, "parens": False, "symbol": "$"}, "style": 0},
            ],
            "formulas": [],
            "cells": [],
            "tabs": ["Sheet 1", "Report"],
            "objects": [],
            "report": {"tiles": [], "filter": {"col": -1, "word": ""}},
        }).encode()
        tbl = pa.table({"region": ["North", "South"], "revenue": [100, 250]})
        tbl = tbl.replace_schema_metadata({b"omx": meta})
        pq.write_table(tbl, omx_path, compression="NONE")
        docs_dir = Path(td) / "docs"
        docs_dir.mkdir()
        code = f"""
import json, sys
sys.path.insert(0, {str(mod_dir)!r})
import mojoui_app as mod
assert hasattr(mod, "open_path"), "missing open_path"
assert hasattr(mod, "set_allowed_paths"), "missing set_allowed_paths"
h = mod.new_session()
mod.hosted(h, {str(docs_dir)!r}, 0)
mod.set_allowed_paths(h, json.dumps([{str(omx_path)!r}]))
# Opening an unlisted file must be refused (stays on Start screen, never opens secret_csv)
mod.open_path(h, {str(secret_csv)!r})
v_denied = mod.view(h)
assert "secret_col" not in v_denied and "secret.csv" not in v_denied and "demo_inv" not in v_denied, f"unlisted file opened: {{v_denied[:400]}}"
# Opening the allowed .omx file must succeed before first view()
mod.open_path(h, {str(omx_path)!r})
v = mod.view(h)
assert "demo_inv" in v.lower() and "2 rows" in v.lower(), f"opened .omx not reflected in view: {{v[:500]}}"
# Even after a sheet is open, attempting to open an unlisted file is refused with the message
mod.open_path(h, {str(secret_csv)!r})
v_after = mod.view(h)
assert "secret_col" not in v_after and "demo_inv" in v_after.lower(), f"unlisted file replaced sheet: {{v_after[:400]}}"
mod.close(h)
print("OK_HOOKS")
"""
        env = dict(os.environ, CUDA_VISIBLE_DEVICES="", OMX_CONFIG=td)
        r = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True, timeout=30)
        assert r.returncode == 0, f"hook check failed:\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}"
        assert "OK_HOOKS" in r.stdout


def test_server_mode_keeps_two_concurrent_sessions():
    """In OMX_SERVER=1 mode, opening a second tab must NOT evict the first tab."""
    mod_dir = ROOT / "build" / "hello" / "web"
    assert (mod_dir / "mojoui_app.so").exists(), f"missing {mod_dir / 'mojoui_app.so'}"
    access_key = "test-server-key-s000-0123456789"
    env = dict(os.environ, CUDA_VISIBLE_DEVICES="", MOJOUI_PUBLIC="0", OMX_SERVER="1",
               OMX_ACCESS_KEY=access_key, HOST="127.0.0.1")
    import socket
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    proc = subprocess.Popen(
        [sys.executable, str(WEB_PY), str(mod_dir), str(port)],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    try:
        import time, http.cookiejar, urllib.parse
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2) as resp:
                    if resp.status == 200:
                        break
            except Exception:
                time.sleep(0.15)
        else:
            raise AssertionError("server did not become healthy")

        jar = http.cookiejar.CookieJar()
        opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
        login_req = urllib.request.Request(
            f"http://127.0.0.1:{port}/login",
            data=urllib.parse.urlencode({"key": access_key}).encode(),
            headers={"Content-Type": "application/x-www-form-urlencoded", "Origin": f"http://127.0.0.1:{port}"},
            method="POST",
        )
        with opener.open(login_req, timeout=5) as resp:
            assert resp.status == 200

        import re
        def open_tab():
            req = urllib.request.Request(
                f"http://127.0.0.1:{port}/",
                headers={"Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document"},
            )
            with opener.open(req, timeout=5) as resp:
                body = resp.read().decode("utf-8", "replace")
            m = re.search(r'data-sid="([0-9a-f]+)"', body)
            assert m, f"no data-sid in response: {body[:400]}"
            return m.group(1)

        sid1 = open_tab()
        sid2 = open_tab()
        assert sid1 != sid2
        with opener.open(f"http://127.0.0.1:{port}/health", timeout=5) as resp:
            health = json.loads(resp.read().decode())
        assert health["sessions"] == 2, f"expected 2 concurrent sessions, got {health}"
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/pending/{sid1}",
            data=b"",
            headers={"Origin": f"http://127.0.0.1:{port}"},
            method="POST",
        )
        with opener.open(req, timeout=5) as resp:
            txt = resp.read().decode()
        assert "gone" not in txt.lower(), f"sid1 was evicted: {txt}"
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == "__main__":
    test_boot_js_preserves_pathname()
    test_open_path_and_allowed_paths_hooks()
    test_server_mode_keeps_two_concurrent_sessions()
    print("ALL S-000 TESTS PASSED")
