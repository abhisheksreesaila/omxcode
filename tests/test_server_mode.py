"""S-003 tests: omxplorer Server Mode — access key auth, no loopback bypass, cookie flags,
concurrent rate-limit safety (M1), weak-key refusal (M2), Bearer logout isolation (M3),
CSRF/Origin check (Low #1), bad-input 400s (Low #3), sid-to-login binding & logout eviction,
two concurrent team users over plain HTTP LAN IP, realpath symlink/traversal refusal,
H1 (/e/{sid} arbitrary file-read refusal), H2 (no recent.txt leak across logins),
H3 (concurrent /api/open + /bye crash safety), H4 (no anonymous sh_ passthrough),
real Save into OMX_INVESTIGATIONS_DIR, Data Folder drawer markup, and launcher script."""

import concurrent.futures
import http.cookiejar
import json
import os
import re
import socket
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WEB_PY = ROOT / "mojoui" / "hosts" / "web.py"
MOD_DIR = ROOT / "build" / "omxplorer" / "web"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _free_port(host="127.0.0.1"):
    with socket.socket() as s:
        s.bind((host, 0))
        return s.getsockname()[1]


def _lan_ipv4():
    """Find a non-loopback local IPv4 address on this host if present."""
    try:
        out = subprocess.run(["ip", "-o", "-4", "addr", "show", "up"], capture_output=True, text=True, timeout=2).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) > 3:
                ip = parts[3].split("/")[0]
                if not ip.startswith("127."):
                    return ip
    except Exception:
        pass
    return None


def _wait_health(base_url, opener=None, timeout=15.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            r = opener.open(f"{base_url}/health", timeout=2) if opener else urllib.request.urlopen(f"{base_url}/health", timeout=2)
            with r:
                if r.status == 200:
                    return json.loads(r.read().decode())
        except Exception:
            time.sleep(0.15)
    raise AssertionError(f"server at {base_url} did not become healthy")


def test_weak_key_and_bad_server_flag_refused():
    """M2 & Low #8: short OMX_ACCESS_KEY (< 24 chars) and OMX_SERVER=true must refuse startup."""
    env = dict(os.environ, CUDA_VISIBLE_DEVICES="", MOJOUI_PUBLIC="0", OMX_SERVER="1", OMX_ACCESS_KEY="short", HOST="127.0.0.1")
    r = subprocess.run([sys.executable, str(WEB_PY), str(MOD_DIR), str(_free_port())], env=env, capture_output=True, text=True, timeout=10)
    assert r.returncode != 0 and "24 characters" in (r.stdout + r.stderr), f"short key should fail: {r.stdout} {r.stderr}"

    env2 = dict(os.environ, CUDA_VISIBLE_DEVICES="", MOJOUI_PUBLIC="0", OMX_SERVER="true", HOST="127.0.0.1")
    r2 = subprocess.run([sys.executable, str(WEB_PY), str(MOD_DIR), str(_free_port())], env=env2, capture_output=True, text=True, timeout=10)
    assert r2.returncode != 0 and "OMX_SERVER" in (r2.stdout + r2.stderr), f"OMX_SERVER=true should fail: {r2.stdout} {r2.stderr}"


def test_server_mode_end_to_end():
    assert (MOD_DIR / "mojoui_app.so").exists(), f"missing {MOD_DIR / 'mojoui_app.so'}"
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        data_dir = td_path / "data"
        inv_dir = td_path / "investigations"
        state_dir = td_path / "state"
        outside_dir = td_path / "outside"
        for d in (data_dir, data_dir / "robot", inv_dir, state_dir, outside_dir):
            d.mkdir(parents=True, exist_ok=True)

        (data_dir / "robot" / "runs.csv").write_text("episode,score\nR1,10\nR2,25\n")
        (data_dir / ".hidden.csv").write_text("a\n1\n")
        secret_file = outside_dir / "secret.csv"
        secret_file.write_text("secret\n9999\n")
        os.symlink(secret_file, data_dir / "escape.csv")

        # --- Phase 1: Auto-generated 0600 key, unauth refusal, concurrent rate-limit (M1), no sh_ passthrough (H4) ---
        port = _free_port()
        base = f"http://127.0.0.1:{port}"
        env = dict(
            os.environ,
            CUDA_VISIBLE_DEVICES="",
            MOJOUI_PUBLIC="0",
            OMX_SERVER="1",
            OMX_DATA_DIR=str(data_dir),
            OMX_INVESTIGATIONS_DIR=str(inv_dir),
            OMX_STATE_DIR=str(state_dir),
            OMX_CONFIG=str(state_dir / "cfg"),
            OMX_LOGIN_MAX_FAILS="3",
            OMX_LOGIN_WINDOW_S="30",
            HOST="127.0.0.1",
        )
        env.pop("OMX_ACCESS_KEY", None)
        env.pop("OMX_ACCESS_KEY_FILE", None)

        proc = subprocess.Popen([sys.executable, str(WEB_PY), str(MOD_DIR), str(port)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            health = _wait_health(base)
            # Low #10: unauthenticated /health discloses only {"ok": true}
            assert health == {"ok": True}, f"unauthenticated /health leaked details: {health}"

            key_path = state_dir / "mojoui" / "server-access-key"
            assert key_path.exists()
            assert stat.S_IMODE(key_path.stat().st_mode) == 0o600
            access_key = key_path.read_text().strip()
            assert len(access_key) >= 32

            # No loopback bypass
            no_redir = urllib.request.build_opener(NoRedirect())
            try:
                no_redir.open(urllib.request.Request(f"{base}/", headers={"Accept": "text/html"}))
                raise AssertionError("unauthenticated GET / must redirect")
            except urllib.error.HTTPError as e:
                assert e.code == 303 and e.headers.get("Location") == "/login"

            # H4: /api/* must always 401 anonymously; unknown /s/* and /e/sh_* are rejected 404 before reaching app/worker
            for anon_path, expected in (("/api/data", 401), ("/api/open/sh_x", 401), ("/s/foo", 404), ("/e/sh_x", 404)):
                try:
                    urllib.request.urlopen(f"{base}{anon_path}")
                    raise AssertionError(f"anonymous {anon_path} should {expected}")
                except urllib.error.HTTPError as e:
                    assert e.code == expected, f"{anon_path} expected {expected}, got {e.code}"

            # ?k= must never authenticate in server mode
            try:
                urllib.request.urlopen(f"{base}/api/data?k={urllib.parse.quote(access_key)}")
                raise AssertionError("?k= must not work")
            except urllib.error.HTTPError as e:
                assert e.code == 401

            # M1: 20 concurrent wrong logins must trigger 429 and block a subsequent valid login!
            def try_wrong(i):
                req = urllib.request.Request(
                    f"{base}/login",
                    data=json.dumps({"key": f"wrong-key-attempt-{i:04d}-0123456789"}).encode(),
                    headers={"Content-Type": "application/json", "Origin": base},
                    method="POST",
                )
                try:
                    urllib.request.urlopen(req, timeout=5)
                    return 200
                except urllib.error.HTTPError as e:
                    return e.code

            with concurrent.futures.ThreadPoolExecutor(max_workers=20) as ex:
                codes = list(ex.map(try_wrong, range(20)))
            assert codes.count(401) <= 3, f"rate limit bypassed under concurrency: {codes}"
            assert 429 in codes, f"expected 429 in concurrent burst: {codes}"

            req_ok = urllib.request.Request(
                f"{base}/login",
                data=json.dumps({"key": access_key}).encode(),
                headers={"Content-Type": "application/json", "Origin": base},
                method="POST",
            )
            try:
                urllib.request.urlopen(req_ok, timeout=5)
                raise AssertionError("valid key must be blocked after burst")
            except urllib.error.HTTPError as e:
                assert e.code == 429 and e.headers.get("Retry-After")
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()

        # --- Phase 2: Full team flows (2 users on plain HTTP LAN IP if available, H1, H2, H3, M3, real Save, drawer) ---
        lan_ip = _lan_ipv4()
        bind_host = "0.0.0.0" if lan_ip else "127.0.0.1"
        connect_host = lan_ip or "127.0.0.1"
        port = _free_port(bind_host)
        base = f"http://{connect_host}:{port}"
        env["HOST"] = bind_host
        env["OMX_LOGIN_MAX_FAILS"] = "20"

        proc = subprocess.Popen([sys.executable, str(WEB_PY), str(MOD_DIR), str(port)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            _wait_health(base)

            def login_client():
                jar = http.cookiejar.CookieJar()
                opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
                req = urllib.request.Request(
                    f"{base}/login",
                    data=json.dumps({"key": access_key}).encode(),
                    headers={"Content-Type": "application/json", "Origin": base},
                    method="POST",
                )
                with opener.open(req, timeout=5) as r:
                    assert r.status == 200
                    sc = r.headers.get("Set-Cookie", "")
                    assert "HttpOnly" in sc and "SameSite=Lax" in sc and "omx_session=" in sc
                return opener, jar

            user_a, _ = login_client()
            user_b, _ = login_client()

            # Low #1: cookie-authenticated POST with NO Origin and NO Sec-Fetch-Site must be 403
            try:
                user_a.open(urllib.request.Request(f"{base}/logout", data=b"", method="POST"), timeout=5)
                raise AssertionError("cookie POST without Origin must be 403")
            except urllib.error.HTTPError as e:
                assert e.code == 403

            # Cross-origin POST must be 403
            try:
                user_a.open(urllib.request.Request(f"{base}/logout", data=b"", headers={"Origin": "https://evil.example"}, method="POST"), timeout=5)
                raise AssertionError("cross-origin POST must be 403")
            except urllib.error.HTTPError as e:
                assert e.code == 403

            # /api/data lists robot/runs.csv and NEVER leaks symlink escape or dotfiles
            with user_a.open(f"{base}/api/data", timeout=5) as r:
                listing = json.loads(r.read().decode())
            data_paths = [item["path"] for item in listing["data"]]
            assert "robot/runs.csv" in data_paths
            assert "escape.csv" not in data_paths
            assert ".hidden.csv" not in data_paths

            def open_tab(opener):
                req = urllib.request.Request(f"{base}/", headers={"Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document"})
                with opener.open(req, timeout=10) as r:
                    html = r.read().decode("utf-8", "replace")
                m = re.search(r'data-sid="([0-9a-f]+)"', html)
                assert m, f"no sid in page: {html[:300]}"
                return m.group(1), html

            sid_a, html_a = open_tab(user_a)
            sid_b, html_b = open_tab(user_b)
            assert sid_a != sid_b
            # Sonnet #3: lightweight Data Folder drawer & server bar rendered in server mode
            assert 'id="mojoui-server-bar"' in html_a and 'id="mojoui-server-drawer"' in html_a

            # sid-to-login binding: user B cannot touch user A's sid
            try:
                user_b.open(urllib.request.Request(f"{base}/pending/{sid_a}", data=b"", headers={"Origin": base}, method="POST"), timeout=5)
                raise AssertionError("user B must not access user A's sid")
            except urllib.error.HTTPError as e:
                assert e.code == 403

            # H1: sending arbitrary path via /e/{sid} on any file control must be refused!
            # Find any button/picker node in html_a and send second=1&text=/etc/passwd
            pick_m = re.search(r'data-node="(\d+)"[^>]*data-kind="filepicker"|name="n" value="(\d+)"', html_a)
            # Test directly with node 0..20 or known filepicker inputs
            for m_node in re.finditer(r'hx-vals=\'[^\']*"n":\s*(\d+)', html_a):
                nid = int(m_node.group(1))
                form = urllib.parse.urlencode({"n": nid, "v": 0, "second": 1, "text": "/etc/passwd"}).encode()
                req = urllib.request.Request(f"{base}/e/{sid_a}", data=form, headers={"Origin": base}, method="POST")
                with user_a.open(req, timeout=5) as r:
                    resp_txt = r.read().decode("utf-8", "replace")
                assert "root:x:0:0" not in resp_txt, f"H1 exploit succeeded on node {nid}!"

            # Low #3 & #4: bad JSON list, huge path, dotfile, symlink escape, traversal all cleanly refused (400/404, never 500!)
            for payload, expected_codes in (
                (b"[1, 2, 3]", (400,)),
                (json.dumps({"scope": "data", "path": "a" * 5000}).encode(), (400,)),
                (json.dumps({"scope": "data", "path": ".hidden.csv"}).encode(), (404,)),
                (json.dumps({"scope": "data", "path": "../outside/secret.csv"}).encode(), (404,)),
                (json.dumps({"scope": "data", "path": "escape.csv"}).encode(), (404,)),
                (json.dumps({"scope": "data", "path": "/etc/passwd"}).encode(), (404,)),
            ):
                req = urllib.request.Request(f"{base}/api/open/{sid_a}", data=payload,
                                             headers={"Content-Type": "application/json", "Origin": base}, method="POST")
                try:
                    user_a.open(req, timeout=5)
                    raise AssertionError(f"bad /api/open payload succeeded: {payload[:60]}")
                except urllib.error.HTTPError as e:
                    assert e.code in expected_codes, f"payload {payload[:60]} got {e.code}, expected {expected_codes}"

            # Open robot/runs.csv via /api/open/{sid_a}
            with user_a.open(urllib.request.Request(
                f"{base}/api/open/{sid_a}",
                data=json.dumps({"scope": "data", "path": "robot/runs.csv"}).encode(),
                headers={"Content-Type": "application/json", "Origin": base},
                method="POST",
            ), timeout=10) as r:
                assert json.loads(r.read().decode())["ok"] is True

            # Pull pending rebuild HTML for sid_a (now on Import or Sheet screen!)
            # (a server opens a table in a job, once it's measured: the page is told when it has landed, D-12068)
            end = time.monotonic() + 15
            upd_html = ""
            while "Create table" not in upd_html and time.monotonic() < end:
                with user_a.open(urllib.request.Request(f"{base}/pending/{sid_a}", data=b"", headers={"Origin": base}, method="POST"), timeout=5) as r:
                    upd_html = r.read().decode("utf-8", "replace") or upd_html
                time.sleep(0.1)
            assert "runs" in upd_html.lower()

            # Sonnet #1: Click "Create table" (Import → Sheet), then trigger real Save and verify .omx lands in inv_dir!
            from html.parser import HTMLParser
            class _BtnFinder(HTMLParser):
                def __init__(self):
                    super().__init__()
                    self.buttons = []
                    self._cur = None
                def handle_starttag(self, tag, attrs):
                    if tag == "button":
                        d = dict(attrs)
                        self._cur = {"id": d.get("id", ""), "title": d.get("data-title", ""), "text": ""}
                def handle_data(self, data):
                    if self._cur is not None:
                        self._cur["text"] += data
                def handle_endtag(self, tag):
                    if tag == "button" and self._cur is not None:
                        self.buttons.append(self._cur)
                        self._cur = None

            def find_btn_node(html_str, label):
                p = _BtnFinder()
                p.feed(html_str)
                for b in p.buttons:
                    if b["id"].startswith("n") and b["id"][1:].isdigit():
                        if b["title"] == label or label in b["text"]:
                            return int(b["id"][1:])
                return None

            v_match = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', upd_html)
            cur_v = int(v_match.group(1) or v_match.group(2)) if v_match else 0
            open_nid = find_btn_node(upd_html, "Create table")
            assert open_nid is not None, f"Create table button not found on Import screen: {upd_html[:400]}"
            form = urllib.parse.urlencode({"n": open_nid, "v": cur_v, "second": 0, "text": "", "number": 0}).encode()
            with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form, headers={"Origin": base}, method="POST"), timeout=10) as r:
                upd_html = r.read().decode("utf-8", "replace")
            v_match = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', upd_html)
            cur_v = int(v_match.group(1) or v_match.group(2)) if v_match else cur_v + 1

            # Trigger Save menu item!
            save_nid = find_btn_node(upd_html, "Save")
            assert save_nid is not None, f"Save control not found after clicking Create table: {upd_html[:500]}"
            form = urllib.parse.urlencode({"n": save_nid, "v": cur_v, "second": 0, "text": "", "number": 0}).encode()
            with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form, headers={"Origin": base}, method="POST"), timeout=10) as r:
                _ = r.read()

            saved_omx = list(inv_dir.glob("*.omx"))
            assert len(saved_omx) >= 1, f"Save did not write .omx into inv_dir ({inv_dir})"
            with user_a.open(f"{base}/api/data", timeout=5) as r:
                invs = [x["path"] for x in json.loads(r.read().decode())["investigations"]]
            assert any(p.endswith(".omx") for p in invs), f"saved .omx not listed in /api/data: {invs}"

            # Audit round-2 HIGH regression: SQL COPY (...) TO '<outside>/pwned.parquet' MUST be refused and write nothing!
            pwn_target = outside_dir / "pwned.parquet"
            qtab_nid = find_btn_node(upd_html, "Queries")
            assert qtab_nid is not None, "Queries tab button not found for COPY-TO regression test"
            form = urllib.parse.urlencode({"n": qtab_nid, "v": cur_v, "second": 0, "text": "", "number": 0}).encode()
            with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form, headers={"Origin": base}, method="POST"), timeout=10) as r:
                q_html = r.read().decode("utf-8", "replace")
            v_match = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', q_html)
            q_v = int(v_match.group(1) or v_match.group(2)) if v_match else cur_v + 1
            ta_m = re.search(r'<textarea[^>]*id="n(\d+)"', q_html)
            run_nid = find_btn_node(q_html, "Run")
            assert ta_m and run_nid is not None, f"SQL textarea or Run button not found on Queries screen"
            # Audit round-2 & round-3 HIGH regressions: direct COPY TO, multi-statement script COPY TO,
            # and comment-smuggling script COPY TO must ALL be refused and write nothing!
            for idx, sql_str in enumerate((
                f"COPY (SELECT * FROM runs) TO '{outside_dir / 'pwned1.parquet'}'",
                f"x = SELECT 1 AS n; COPY (SELECT * FROM runs) TO '{outside_dir / 'pwned2.parquet'}'",
                f't = SELECT episode AS "a/*b" FROM runs; COPY (SELECT * FROM runs) TO \'{outside_dir / "pwned3.parquet"}\'',
            )):
                form_sql = urllib.parse.urlencode({"n": int(ta_m.group(1)), "v": q_v, "second": 0, "text": sql_str, "number": 0}).encode()
                with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form_sql, headers={"Origin": base}, method="POST"), timeout=10) as r:
                    _r1 = r.read().decode("utf-8", "replace")
                vm = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', _r1)
                if vm:
                    q_v = int(vm.group(1) or vm.group(2))
                form_run = urllib.parse.urlencode({"n": run_nid, "v": q_v, "second": 0, "text": "", "number": 0}).encode()
                with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form_run, headers={"Origin": base}, method="POST"), timeout=10) as r:
                    run_resp = r.read().decode("utf-8", "replace")
                vm = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', run_resp)
                if vm:
                    q_v = int(vm.group(1) or vm.group(2))
                pend_txt = ""
                for _ in range(10):
                    time.sleep(0.1)
                    with user_a.open(urllib.request.Request(f"{base}/pending/{sid_a}", data=b"", headers={"Origin": base}, method="POST"), timeout=5) as r:
                        chunk = r.read().decode("utf-8", "replace")
                    if chunk:
                        pend_txt += chunk
                        vm = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', chunk)
                        if vm:
                            q_v = int(vm.group(1) or vm.group(2))
                    if "read-only" in (run_resp + pend_txt).lower():
                        break
                for p in (outside_dir / "pwned1.parquet", outside_dir / "pwned2.parquet", outside_dir / "pwned3.parquet"):
                    assert not p.exists(), f"HIGH regression ({idx}): COPY TO wrote {p}!"
                combined = (run_resp + pend_txt).lower()
                assert "read-only" in combined, f"case {idx} expected read-only refusal: {combined[:400]}"

            # Harmless column alias like `load` must still work under the boundary guard
            form_sql = urllib.parse.urlencode({"n": int(ta_m.group(1)), "v": q_v, "second": 0, "text": "SELECT episode AS load FROM runs", "number": 0}).encode()
            with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form_sql, headers={"Origin": base}, method="POST"), timeout=10) as r:
                _ = r.read()
            form_run = urllib.parse.urlencode({"n": run_nid, "v": q_v, "second": 0, "text": "", "number": 0}).encode()
            with user_a.open(urllib.request.Request(f"{base}/e/{sid_a}", data=form_run, headers={"Origin": base}, method="POST"), timeout=10) as r:
                ok_resp = r.read().decode("utf-8", "replace")
            assert "read-only" not in ok_resp.lower()

            # H2: User B opening a fresh tab must NOT see User A's file in Recent!
            _, html_b2 = open_tab(user_b)
            assert "runs.csv" not in html_b2 and str(inv_dir) not in html_b2, "H2: user A file/path leaked into user B Start/Recent!"

            # H3: Race /api/open/{sid} against /bye/{sid} (15 rounds) — server must NEVER crash!
            for _ in range(15):
                race_sid, _ = open_tab(user_b)
                def do_open(s=race_sid):
                    try:
                        user_b.open(urllib.request.Request(
                            f"{base}/api/open/{s}",
                            data=json.dumps({"scope": "data", "path": "robot/runs.csv"}).encode(),
                            headers={"Content-Type": "application/json", "Origin": base},
                            method="POST",
                        ), timeout=5)
                    except Exception:
                        pass
                def do_bye(s=race_sid):
                    try:
                        user_b.open(urllib.request.Request(f"{base}/bye/{s}", data=b"", headers={"Origin": base}, method="POST"), timeout=5)
                    except Exception:
                        pass
                with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
                    futs = [ex.submit(do_open), ex.submit(do_open), ex.submit(do_bye), ex.submit(do_open)]
                    for f in futs:
                        f.result()
            assert proc.poll() is None, "H3: server crashed during /api/open + /bye race!"

            # M3: Bearer /logout must NOT disrupt authenticated Bearer or cookie users
            bearer_hdr = {"Authorization": f"Bearer {access_key}"}
            with urllib.request.urlopen(urllib.request.Request(f"{base}/logout", data=b"", headers={**bearer_hdr, "Accept": "application/json"}, method="POST"), timeout=5) as r:
                assert r.status == 200
            with urllib.request.urlopen(urllib.request.Request(f"{base}/api/data", headers=bearer_hdr), timeout=5) as r:
                assert r.status == 200

            # Cookie logout revokes user A & evicts user A's live tab while user B stays alive
            with user_a.open(urllib.request.Request(f"{base}/logout", data=b"", headers={"Accept": "application/json", "Origin": base}, method="POST"), timeout=5) as r:
                assert r.status == 200
            try:
                user_a.open(f"{base}/api/data", timeout=5)
                raise AssertionError("revoked cookie must 401")
            except urllib.error.HTTPError as e:
                assert e.code == 401
            # User B still alive and authenticated /health shows session count
            h_authed = _wait_health(base, opener=user_b)
            assert h_authed["ok"] is True and h_authed["mode"] == "server" and h_authed["sessions"] >= 1
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


def test_omxplorer_server_launcher_script():
    """Verify scripts/omxplorer-server boots cleanly on HOST=0.0.0.0 with --data and --cpu."""
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        data_dir = td_path / "data"
        state_dir = td_path / "state"
        data_dir.mkdir()
        state_dir.mkdir()
        port = _free_port()
        env = dict(os.environ, OMX_ACCESS_KEY="launcher-test-key-0123456789abcdef")
        proc = subprocess.Popen(
            [str(ROOT / "scripts" / "omxplorer-server"), "--data", str(data_dir), "--state", str(state_dir),
             "--host", "0.0.0.0", "--port", str(port), "--cpu"],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            health = _wait_health(f"http://127.0.0.1:{port}", timeout=20.0)
            assert health == {"ok": True}
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


if __name__ == "__main__":
    test_weak_key_and_bad_server_flag_refused()
    test_server_mode_end_to_end()
    test_omxplorer_server_launcher_script()
    print("ALL S-003 SERVER MODE TESTS PASSED")
