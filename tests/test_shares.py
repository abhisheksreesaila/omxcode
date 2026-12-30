"""End-to-end & security verification for S-004 (Two-Process Share & Publish Links, Risk: high).

Proves:
1. ShareStore unit behavior: SHA-256 hashed tokens (raw token absent from SQLite), immutable 0444 snapshots,
   out-of-process .omx validation, unsafe/symlink ref detection, expiry, and revoke.
2. Two-process isolation: team server (OMX_SERVER=1) proxies validated /s/{token} and sh_* sessions to an
   isolated loopback worker (MOJOUI_PUBLIC=1, OMX_SHARE_WORKER=1); worker rejects direct calls without
   X-Omx-Internal-Secret (403) and does not inherit OMX_ACCESS_KEY.
3. Full visitor lifecycle: create share -> overwrite working .omx (snapshot untouched) -> anonymous visitor
   opens /s/{token} -> explores & runs safe SQL -> Save Copy downloads clean .omx -> revoke immediately kills
   both /s/{token} and live sh_* session -> expiry kills link.
4. scripts/omx-publish CLI: pre-publish check lists missing refs and stops unless --yes; publishes valid .omx.
5. Hostile visitor tests: anonymous /api/* (401), team sid without cookie (401), forged X-Omx-* headers
   stripped, file-control path injection refused, COPY TO refused, invalid token rate-limited without hurting team.
"""

import json
import os
import re
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import httpx
from html.parser import HTMLParser
import pyarrow as pa
import pyarrow.parquet as pq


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


def find_btn_node(html_str: str, label: str):
    p = _BtnFinder()
    p.feed(html_str)
    for b in p.buttons:
        if b["id"].startswith("n") and b["id"][1:].isdigit():
            if b["title"] == label or label in b["text"]:
                return int(b["id"][1:])
    return None


def _get_v(html_str: str, fallback: int = 0) -> int:
    m = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', html_str)
    return int(m.group(1) or m.group(2)) if m else fallback

ROOT = Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "build" / "omxplorer" / "web"
sys.path.insert(0, str(ROOT / "mojoui" / "hosts"))
import shares  # noqa: E402


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def write_format3_omx(path: Path, source_ref: str = "runs.csv", extra_media_ref: str = "", rows: int = 3,
                      ref_only: bool = False, source_abs: str = ""):
    if ref_only:
        tbl = pa.table({
            "episode": pa.array(["placeholder"], type=pa.string()),
            "score": pa.array([0.0], type=pa.float64()),
        })
    else:
        tbl = pa.table({
            "episode": pa.array([f"ep_{i:03d}" for i in range(1, rows + 1)], type=pa.string()),
            "score": pa.array([float(i * 10) for i in range(1, rows + 1)], type=pa.float64()),
        })
    media = [{"source_ref": extra_media_ref, "title": "clip", "time": 1.0}] if extra_media_ref else []
    inv_obj = {
        "source_ref": source_ref,
        "ref_only": bool(ref_only),
        "tables": [],
        "media": media,
        "docs": [],
        "tracks": [],
        "links": [],
    }
    if source_abs:
        inv_obj["source_abs"] = source_abs
    meta = {
        "omx": 3,
        "tabs": ["Shared Runs"],
        "columns": [
            {"name": "episode", "kind": 1},
            {"name": "score", "kind": 3},
        ],
        "investigation": inv_obj,
    }
    schema = tbl.schema.with_metadata({b"omx": json.dumps(meta).encode("utf-8")})
    pq.write_table(tbl.cast(schema), path)


def raw_http_status(host: str, port: int, method: str, raw_target: str, body: bytes = b"") -> int:
    """Send an un-normalized HTTP/1.1 request over a raw TCP socket (catches ../ and %2f smuggling)."""
    with socket.create_connection((host, port), timeout=5.0) as s:
        req = (
            f"{method} {raw_target} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            f"Origin: http://{host}:{port}\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("latin-1") + body
        s.sendall(req)
        resp = b""
        while b"\r\n" not in resp:
            chunk = s.recv(4096)
            if not chunk:
                break
            resp += chunk
    first = resp.split(b"\r\n", 1)[0].decode("latin-1", "replace")
    parts = first.split()
    return int(parts[1]) if len(parts) >= 2 and parts[1].isdigit() else 0


def landed(client, base, r):
    """A share's page once its document has come to it (measured and read in a job, audit round 4 M1: the page is there at once):
    (all it was sent since it opened, its latest whole screen, its version). What must not be on it is looked for after this."""
    sid = re.search(r'data-sid="(sh_[0-9a-f]{32})"', r.text).group(1)
    every, page, v = r.text, r.text, _get_v(r.text, 0)
    for _ in range(150):
        if re.search(r"Opened [^<]*rows", every):
            return every, page, v
        time.sleep(0.1)
        rp = client.post(f"/pending/{sid}", data={"v": str(v)}, headers={"Origin": base})
        if rp.text:
            every, page, v = every + rp.text, rp.text if 'id="mojoui-root"' in rp.text else page, _get_v(rp.text, v)
    raise AssertionError(f"the shared document never came: {every[-600:]}")


def wait_ready(url: str, timeout: float = 20.0):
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


def test_share_store_unit():
    print("1. ShareStore & out-of-process validator unit tests...")
    with tempfile.TemporaryDirectory(prefix="omx-s004-unit-") as tmp:
        tmp_p = Path(tmp)
        data_dir = tmp_p / "data"
        state_dir = tmp_p / "state"
        outside = tmp_p / "outside"
        data_dir.mkdir()
        outside.mkdir()
        (data_dir / "runs.csv").write_text("episode,score\nep_001,10\nep_002,20\n")
        secret_file = outside / "secret.csv"
        secret_file.write_text("secret\n42\n")
        os.symlink(secret_file, data_dir / "escape.csv")

        src_omx = tmp_p / "runs.omx"
        write_format3_omx(src_omx, source_ref="runs.csv")
        orig_bytes = src_omx.read_bytes()

        store = shares.ShareStore(state_dir)
        created = store.create_from_file(src_omx, data_dir=data_dir, title="Unit Test Share")
        tok = created["token"]
        sid = created["id"]
        assert len(tok) >= 40
        assert created["matched_refs"] == ["runs.csv"]
        assert created["missing_refs"] == []
        assert "Save Copy" in created["warning"] or "download a copy" in created["warning"]

        # Raw token must NOT appear anywhere in SQLite
        db_bytes = (state_dir / "shares.db").read_bytes()
        assert tok.encode("utf-8") not in db_bytes, "raw token leaked into SQLite DB!"
        with sqlite3.connect(state_dir / "shares.db") as conn:
            row = conn.execute("SELECT token_hash, snapshot_path FROM shares WHERE id = ?", (sid,)).fetchone()
            assert row is not None and row[0] != tok and len(row[0]) == 64
            snap = Path(row[1])
            assert (snap.stat().st_mode & 0o777) == 0o444, f"snapshot not 0444: {oct(snap.stat().st_mode)}"

        # Overwriting source .omx must NOT change the published snapshot
        src_omx.write_bytes(b"corrupted-after-share")
        assert snap.read_bytes() == orig_bytes, "snapshot mutated after source overwrite!"

        # Lookup succeeds before revoke, fails after revoke
        found = store.lookup_token(tok)
        assert found is not None and found["id"] == sid
        assert os.path.realpath(str(data_dir / "runs.csv")) in found["allowed_paths"]
        assert store.revoke(sid) is True
        assert store.lookup_token(tok) is None
        assert store.is_active(sid) is False

        # Corrupt / non-omx file rejected out-of-process
        bad_file = tmp_p / "bad.omx"
        bad_file.write_bytes(b"not a parquet file at all")
        bad_res = shares.validate_omx_file(bad_file)
        assert bad_res["ok"] is False

        # Unsafe traversal ref & symlink escape flagged in missing_refs and excluded from allowed_paths
        tricky = tmp_p / "tricky.omx"
        write_format3_omx(tricky, source_ref="../outside/secret.csv", extra_media_ref="escape.csv")
        created2 = store.create_from_file(tricky, data_dir=data_dir)
        assert "../outside/secret.csv" in created2["missing_refs"]
        assert "escape.csv" in created2["missing_refs"]
        found2 = store.lookup_token(created2["token"])
        assert all("secret.csv" not in p for p in found2["allowed_paths"])
        assert all("escape.csv" not in p for p in found2["allowed_paths"])

        # Short expiry test
        write_format3_omx(src_omx, source_ref="runs.csv")
        exp_share = store.create_from_file(src_omx, data_dir=data_dir, expires_hours=0.0002)  # ~0.72s
        assert store.lookup_token(exp_share["token"]) is not None
        time.sleep(0.95)
        assert store.lookup_token(exp_share["token"]) is None
        assert store.is_active(exp_share["id"]) is False
    # Audit round 5, 2: without prlimit nothing holds the program that reads a stranger's document: it isn't read, and the
    # server doesn't start.
    with tempfile.TemporaryDirectory() as td:
        td = Path(td)
        write_format3_omx(td / "a.omx", source_ref="")
        path = os.environ["PATH"]
        assert shares.validate_omx_file(td / "a.omx")["ok"]
        (td / "bin").mkdir()
        (td / "bin/ldd").symlink_to(shutil.which("ldd"))
        os.environ["PATH"] = str(td / "bin")
        try:
            said = shares.validate_omx_file(td / "a.omx")
            assert not said["ok"] and "prlimit" in said["error"], said
            r = subprocess.run([sys.executable, str(ROOT / "mojoui/hosts/web.py"), str(MOD_DIR), "0"], capture_output=True, text=True, timeout=30, env={
                "PATH": str(td / "bin"), "HOME": str(td), "OMX_SERVER": "1", "OMX_ACCESS_KEY": "k" * 32, "OMX_STATE_DIR": str(td / "state"), "CUDA_VISIBLE_DEVICES": ""})
            assert r.returncode not in (0, None) and "prlimit" in r.stderr + r.stdout, (r.returncode, (r.stdout + r.stderr)[-500:])
        except subprocess.TimeoutExpired:
            raise AssertionError("the server started without prlimit")
        finally:
            os.environ["PATH"] = path
    print("   PASS: ShareStore & validator unit tests")


def _find_child_worker_pids(parent_pid: int):
    out = []
    for p in Path("/proc").iterdir():
        if not p.name.isdigit():
            continue
        try:
            st = (p / "stat").read_text()
            # Format: pid (comm) state ppid ...
            after = st.rsplit(")", 1)[1].split()
            ppid = int(after[1])
            if ppid == parent_pid:
                cmd = (p / "cmdline").read_bytes().decode("utf-8", "replace")
                if "web.py" in cmd:
                    out.append(int(p.name))
        except Exception:
            continue
    return out


def test_two_process_shares_live():
    print("2. Live two-process server + isolated share worker integration & security tests...")
    assert (MOD_DIR / "mojoui_app.so").exists(), f"missing {MOD_DIR / 'mojoui_app.so'}"

    with tempfile.TemporaryDirectory(prefix="omx-s004-live-") as tmp:
        tmp_p = Path(tmp)
        data_dir = tmp_p / "data"
        inv_dir = tmp_p / "investigations"
        state_dir = tmp_p / "state"
        outside_dir = tmp_p / "outside"
        for d in (data_dir, inv_dir, state_dir, outside_dir):
            d.mkdir()
        (data_dir / "runs.csv").write_text("episode,score\nep_001,91\nep_002,84\nep_003,77\n")
        (data_dir / "swap_me.csv").write_text("episode,score\nswap_ok,55\n")
        (outside_dir / "secret.csv").write_text("episode,score\nOUTSIDE_SECRET_999,999\n")
        os.symlink(outside_dir / "secret.csv", data_dir / "escape.csv")

        # Put a format-3 investigation in inv_dir
        inv_file = inv_dir / "fleet_audit.omx"
        write_format3_omx(inv_file, source_ref="runs.csv", rows=3)
        orig_inv_bytes = inv_file.read_bytes()

        port = free_port()
        key = "share-test-secret-key-2026-0123456789"
        base = f"http://127.0.0.1:{port}"
        env = dict(os.environ)
        env.update({
            "OMX_SERVER": "1",
            "MOJOUI_PUBLIC": "0",
            "HOST": "127.0.0.1",
            "OMX_ACCESS_KEY": key,
            "OMX_DATA_DIR": str(data_dir),
            "OMX_INVESTIGATIONS_DIR": str(inv_dir),
            "OMX_DOCUMENTS": str(inv_dir),
            "OMX_STATE_DIR": str(state_dir),
            "OMX_CONFIG": str(tmp_p / "config"),
            "OMXCODE_UPLOADS": str(tmp_p / "uploads"),
            "OMX_SHARE_PER_IP": "12",
            "OMX_SHARE_MAX_SESSIONS": "16",
            # L1 & L5 regression: unrelated secrets & outbound HTTP_PROXY must NOT leak or break internal worker calls!
            "CLAUDE_CODE_MESSAGING_TOKEN": "should-never-enter-worker-env",
            "HTTP_PROXY": "http://127.0.0.1:1",
            "CUDA_VISIBLE_DEVICES": "",
        })
        proc = subprocess.Popen(
            [sys.executable, str(ROOT / "mojoui" / "hosts" / "web.py"), str(MOD_DIR), str(port)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        worker_pids = []
        try:
            wait_ready(base)
            bearer = {"Authorization": f"Bearer {key}"}

            # Team user logs in via cookie & opens a team session
            team = httpx.Client(base_url=base, timeout=15.0)
            r = team.post("/login", data={"key": key}, headers={"Origin": base})
            assert r.status_code in (200, 303), r.text
            r = team.get("/?boot=1")
            assert r.status_code == 200
            m_team = re.search(r'data-sid="([0-9a-f]{32})"', r.text)
            assert m_team, "missing team sid"
            team_sid = m_team.group(1)

            # Team user creates a share from fleet_audit.omx
            r = team.post("/api/shares", json={"path": "fleet_audit.omx", "title": "Fleet Audit Share"}, headers={"Origin": base})
            assert r.status_code == 200, r.text
            share = r.json()
            share_id = share["id"]
            token = share["token"]
            share_url = share["url"]
            assert share_url == f"/s/{token}"
            assert share["matched_refs"] == ["runs.csv"]
            assert share["missing_refs"] == []

            # Overwrite working fleet_audit.omx AFTER sharing — published snapshot must remain immutable!
            inv_file.write_bytes(b"team-overwrote-this-working-file")
            snap_file = state_dir / "shares" / f"{share_id}.omx"
            assert snap_file.read_bytes() == orig_inv_bytes

            # Anonymous visitor (NO cookie, NO auth header) opens share link
            anon = httpx.Client(base_url=base, timeout=25.0)
            # Without Sec-Fetch or ?boot=1 -> lightweight boot shell (does not leak server bar or open session)
            r_shell = anon.get(share_url)
            assert r_shell.status_code == 200, r_shell.text
            assert 'data-boot="1"' in r_shell.text
            assert "mojoui-server-bar" not in r_shell.text
            assert not any(k.lower().startswith("x-omx-") for k in r_shell.headers)
            assert "set-cookie" not in {k.lower() for k in r_shell.headers}

            # Real visitor page load (?boot=1)
            r_open = anon.get(f"{share_url}?boot=1", headers={
                # Hostile client attempts to spoof internal headers — proxy must strip them!
                "X-Omx-Share-File": "/etc/passwd",
                "X-Omx-Internal-Secret": "forged-secret",
            })
            assert r_open.status_code == 200, r_open.text
            assert "mojoui-server-bar" not in r_open.text
            assert not any(k.lower().startswith("x-omx-") for k in r_open.headers)
            m_sh = re.search(r'data-sid="(sh_[0-9a-f]{32})"', r_open.text)
            assert m_sh, f"expected sh_ sid in share page, got: {r_open.text[:400]}"
            sh_sid = m_sh.group(1)
            # Shared investigation content rendered!
            every, page, page_v = landed(anon, base, r_open)
            assert "ep_001" in every, f"shared table not rendered: {page[:500]}"

            # Verify open_count incremented to 1 in GET /api/shares
            r_list = team.get("/api/shares")
            assert r_list.status_code == 200
            listed = [x for x in r_list.json()["shares"] if x["id"] == share_id]
            assert listed and listed[0]["open_count"] == 1 and listed[0]["active"] is True

            # Verify two-process isolation: separate child worker exists & uses strict env allowlist (L5)
            worker_pids = _find_child_worker_pids(proc.pid)
            assert len(worker_pids) == 1, f"expected 1 isolated share worker child, found {worker_pids}"
            wpid = worker_pids[0]
            wenv = (Path(f"/proc/{wpid}/environ").read_bytes()).decode("utf-8", "replace")
            assert "MOJOUI_PUBLIC=1" in wenv
            assert "OMX_SHARE_WORKER=1" in wenv
            assert key not in wenv, "OMX_ACCESS_KEY leaked into share worker environment!"
            assert "CLAUDE_CODE_MESSAGING_TOKEN" not in wenv, "unrelated parent token leaked into worker env (L5)!"
            assert (state_dir / "shares").stat().st_mode & 0o777 == 0o700, "shares/ dir should be 0700"
            # Extract worker port from cmdline and verify direct access without secret is refused (403)
            wcmd = (Path(f"/proc/{wpid}/cmdline").read_bytes()).decode("utf-8", "replace").split("\x00")
            wport = int([c for c in wcmd if c.isdigit()][-1])
            r_direct = httpx.get(f"http://127.0.0.1:{wport}/_internal/health", timeout=3.0)
            assert r_direct.status_code == 403, f"direct worker access should be 403, got {r_direct.status_code}"
            r_direct_root = httpx.get(f"http://127.0.0.1:{wport}/", timeout=3.0)
            assert r_direct_root.status_code == 403

            # H1 regression: raw-socket ../ and %2f path traversal on sh_* routes MUST be rejected with 404!
            for m_raw, t_raw in (
                ("GET", f"/wait/{sh_sid}/../../_internal/health"),
                ("GET", f"/e/{sh_sid}%2f..%2f..%2f_internal%2fhealth"),
                ("POST", f"/e/{sh_sid}/../../_internal/revoke/{share_id}"),
                ("POST", f"/pending/{sh_sid}/../../pending/sh_00000000000000000000000000000000"),
                ("GET", f"/s/{token}/../api/data"),
            ):
                code = raw_http_status("127.0.0.1", port, m_raw, t_raw)
                assert code == 404, f"H1 raw-socket traversal {m_raw} {t_raw} returned {code}, expected 404!"

            # H2 regression: over-limit /api/publish and /upload/sh_* rejected immediately with 413 (no 32 GB cap!)
            with socket.create_connection(("127.0.0.1", port), timeout=5.0) as s_big:
                s_big.sendall(
                    f"POST /api/publish HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nAuthorization: Bearer {key}\r\n"
                    f"Content-Length: 260000000\r\nConnection: close\r\n\r\n".encode("latin-1")
                )
                line_pub = s_big.recv(512).decode("latin-1", "replace").splitlines()[0]
                assert " 413 " in line_pub, f"over-limit /api/publish expected 413, got: {line_pub}"
            with socket.create_connection(("127.0.0.1", port), timeout=5.0) as s_up:
                s_up.sendall(
                    f"POST /upload/{sh_sid} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nOrigin: {base}\r\n"
                    f"Content-Length: 260000000\r\nConnection: close\r\n\r\n".encode("latin-1")
                )
                line_up = s_up.recv(512).decode("latin-1", "replace").splitlines()[0]
                assert " 413 " in line_up, f"over-limit /upload/sh_* expected 413, got: {line_up}"

            # Visitor explores: runs a safe SELECT query via SQL box if present, AND tries hostile COPY TO
            # Open SQL query / find Save button or menu item to trigger Save Copy
            # First test hostile file-path injection on every interactive control in the share page
            m_events = re.findall(r'hx-post="/e/' + re.escape(sh_sid) + r'"[^>]*hx-vals=\'(\{[^}]+\})\'', page)
            for raw_v in m_events[:12]:
                v = json.loads(raw_v)
                r_inj = anon.post(
                    f"/e/{sh_sid}",
                    data={"n": str(v.get("n", 0)), "second": "1", "text": "/etc/passwd"},
                    headers={"Origin": base},
                )
                assert "root:x:0:0" not in r_inj.text, "file path injection leaked /etc/passwd in share session!"

            # Trigger Save Copy deterministically via Save menu item and verify downloaded .omx
            cur_v = _get_v(page, page_v)
            save_node = find_btn_node(page, "Save")
            assert save_node is not None, f"Save control not found in share page: {page[:500]}"
            r_sv = anon.post(
                f"/e/{sh_sid}",
                data={"n": str(save_node), "v": str(cur_v), "second": "0", "text": "", "number": "0"},
                headers={"Origin": base},
            )
            assert r_sv.status_code == 200
            cur_v = _get_v(r_sv.text, cur_v)
            dl_html = r_sv.text
            for _ in range(10):
                if "/download/" in dl_html:
                    break
                time.sleep(0.1)
                rp = anon.post(f"/pending/{sh_sid}", data={"v": str(cur_v)}, headers={"Origin": base})
                if rp.text:
                    dl_html += rp.text
                    cur_v = _get_v(rp.text, cur_v)
            m_dl = re.search(r'data-url="(/download/' + re.escape(sh_sid) + r'/[0-9a-f]+)"', dl_html)
            assert m_dl is not None, f"Save Copy did not produce a /download/sh_... URL: {dl_html[:500]}"
            r_dl = anon.get(m_dl.group(1))
            assert r_dl.status_code == 200
            assert r_dl.content[:4] == b"PAR1", "Save Copy download is not a valid .omx Parquet file"
            assert str(state_dir).encode() not in r_dl.content, "server state path leaked in Save Copy!"
            assert str(data_dir).encode() not in r_dl.content, "server data path leaked in Save Copy!"
            # Snapshot must still be byte-identical after visitor interaction
            assert snap_file.read_bytes() == orig_inv_bytes

            # Visitor explores via Queries: runs a safe SELECT AND tries hostile COPY TO
            qtab_nid = find_btn_node(page, "Queries")
            assert qtab_nid is not None, "Queries tab button not found in share page"
            r_qtab = anon.post(
                f"/e/{sh_sid}",
                data={"n": str(qtab_nid), "v": str(cur_v), "second": "0", "text": "", "number": "0"},
                headers={"Origin": base},
            )
            assert r_qtab.status_code == 200
            q_v = _get_v(r_qtab.text, cur_v + 1)
            ta_m = re.search(r'<textarea[^>]*id="n(\d+)"', r_qtab.text)
            run_nid = find_btn_node(r_qtab.text, "Run")
            assert ta_m and run_nid is not None, "SQL textarea or Run button missing on share Queries view"
            # Safe SELECT works against the shared snapshot table and returns real row count (not "table not found"!)
            tbl_sql_name = ("t" + share_id) if share_id[0].isdigit() else share_id
            r_set_ok = anon.post(
                f"/e/{sh_sid}",
                data={"n": ta_m.group(1), "v": str(q_v), "second": "0", "text": f"SELECT COUNT(*) AS cnt FROM {tbl_sql_name}", "number": "0"},
                headers={"Origin": base},
            )
            q_v = _get_v(r_set_ok.text, q_v)
            r_run_ok = anon.post(
                f"/e/{sh_sid}",
                data={"n": str(run_nid), "v": str(q_v), "second": "0", "text": "", "number": "0"},
                headers={"Origin": base},
            )
            assert r_run_ok.status_code == 200
            q_v = _get_v(r_run_ok.text, q_v)
            q_out = r_run_ok.text
            for _ in range(15):
                if "1 rows" in q_out or "cnt" in q_out:
                    break
                time.sleep(0.1)
                rp = anon.post(f"/pending/{sh_sid}", data={"v": str(q_v)}, headers={"Origin": base})
                if rp.text:
                    q_out += rp.text
                    q_v = _get_v(rp.text, q_v)
            assert "not found" not in q_out.lower(), f"safe SELECT returned table-not-found: {q_out[:400]}"
            assert "1 rows" in q_out or "cnt" in q_out, f"safe SELECT did not produce result: {q_out[:400]}"
            # Hostile COPY TO in share session MUST be refused and write nothing!
            pwn_target = outside_dir / "share_pwn.parquet"
            r_set_bad = anon.post(
                f"/e/{sh_sid}",
                data={"n": ta_m.group(1), "v": str(q_v), "second": "0", "text": f"COPY (SELECT 1 AS a) TO '{pwn_target}'", "number": "0"},
                headers={"Origin": base},
            )
            q_v = _get_v(r_set_bad.text, q_v)
            r_run_bad = anon.post(
                f"/e/{sh_sid}",
                data={"n": str(run_nid), "v": str(q_v), "second": "0", "text": "", "number": "0"},
                headers={"Origin": base},
            )
            time.sleep(0.3)
            _ = anon.post(f"/pending/{sh_sid}", data={"v": str(q_v)}, headers={"Origin": base})
            assert not pwn_target.exists(), "hostile COPY TO in share session wrote a file!"

            # M1 regression: Live HTTP expiry kills BOTH new opens AND a parked /wait stream!
            import concurrent.futures
            inv_file.write_bytes(orig_inv_bytes)
            r_exp = team.post(
                "/api/shares",
                json={"path": "fleet_audit.omx", "title": "Short Expiry", "expires_hours": 0.0007},  # ~2.5s
                headers={"Origin": base},
            )
            assert r_exp.status_code == 200, r_exp.text
            exp_url = r_exp.json()["url"]
            r_exp_ok = anon.get(f"{exp_url}?boot=1")
            assert r_exp_ok.status_code == 200
            m_exp_sid = re.search(r'data-sid="(sh_[0-9a-f]{32})"', r_exp_ok.text)
            assert m_exp_sid
            exp_sh_sid = m_exp_sid.group(1)
            # Drain any initial startup OOB update, then park a /wait stream ACROSS the expiry timestamp!
            for _ in range(3):
                _ = anon.post(f"/pending/{exp_sh_sid}", data={"v": "0"}, headers={"Origin": base})
            t_park = time.monotonic()
            with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                def _park_until_done():
                    for _ in range(5):
                        rr = httpx.get(f"{base}/wait/{exp_sh_sid}?inline=1", timeout=8.0)
                        if "gone" in rr.text or rr.status_code == 404:
                            return rr
                    return rr
                fut_wait = pool.submit(_park_until_done)
                r_parked = fut_wait.result(timeout=8.0)
            elapsed = time.monotonic() - t_park
            assert elapsed >= 1.0, f"/wait returned too fast before expiry ({elapsed:.2f}s)"
            assert "gone" in r_parked.text or r_parked.status_code == 404, f"parked /wait survived expiry: {r_parked.status_code} {r_parked.text[:200]}"
            assert anon.get(f"{exp_url}?boot=1").status_code == 404, "expired share link still opened!"
            assert anon.post(f"/e/{exp_sh_sid}", data={"n": "0"}, headers={"Origin": base}).status_code == 404, "expired sh_sid still accepted!"

            # M2 regression: post-publish symlink swap on a ref_only share MUST NOT read outside secret!
            swap_omx = inv_dir / "swap_ref.omx"
            write_format3_omx(swap_omx, source_ref="swap_me.csv", ref_only=True)
            r_sw = team.post("/api/shares", json={"path": "swap_ref.omx", "title": "Swap Test"}, headers={"Origin": base})
            assert r_sw.status_code == 200, r_sw.text
            swap_url = r_sw.json()["url"]
            # Positive control: BEFORE swap, ref_only share renders real swap_ok data!
            r_sw_before = anon.get(f"{swap_url}?boot=1")
            assert r_sw_before.status_code == 200 and "swap_ok" in landed(anon, base, r_sw_before)[0], "positive control: swap_ok missing before swap!"
            # Swap data/swap_me.csv to a symlink pointing outside data_dir AFTER publishing!
            (data_dir / "swap_me.csv").unlink()
            os.symlink(outside_dir / "secret.csv", data_dir / "swap_me.csv")
            time.sleep(2.1)
            r_sw_open = anon.get(f"{swap_url}?boot=1")
            assert r_sw_open.status_code == 200, f"r_sw_open={r_sw_open.status_code}: {r_sw_open.text[:300]}"
            sw_open = landed(anon, base, r_sw_open)[0]
            assert "OUTSIDE_SECRET_999" not in sw_open, "M2 symlink swap leaked outside secret!"
            assert "swap_ok" not in sw_open, "M2 symlink swap unexpectedly showed old data!"

            # Hostile .omx with source_abs + symlink-escaping source_ref opened live MUST NOT leak outside secret!
            hostile_omx = inv_dir / "hostile_ref.omx"
            write_format3_omx(hostile_omx, source_ref="escape.csv", ref_only=True, source_abs=str(outside_dir / "secret.csv"))
            r_hs = team.post("/api/shares", json={"path": "hostile_ref.omx", "title": "Hostile Ref"}, headers={"Origin": base})
            assert r_hs.status_code == 200, r_hs.text
            assert "escape.csv" in r_hs.json()["missing_refs"]
            r_hs_open = anon.get(f"{r_hs.json()['url']}?boot=1")
            assert r_hs_open.status_code == 200
            assert "OUTSIDE_SECRET_999" not in landed(anon, base, r_hs_open)[0], "hostile ref_only .omx leaked outside secret!"

            # L3 regression: bad inputs return 400/404, NEVER 500
            assert team.post("/api/shares", content=b'{"path":"fleet_audit.omx","expires_hours":1e400}', headers={"Origin": base, "Content-Type": "application/json"}).status_code == 400
            assert team.post("/api/shares", json={"path": ("a" * 300) + ".omx"}, headers={"Origin": base}).status_code in (400, 404)

            # Audit round-2 Medium regression: a proxied share POST whose worker takes > BODY_IDLE_S (15 s)
            # MUST still return 200, NOT 500 from BodyLimit.counted() timing out _watch_disconnect!
            import signal
            os.kill(wpid, signal.SIGSTOP)
            try:
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    fut_slow = pool.submit(
                        lambda: httpx.post(f"{base}/pending/{sh_sid}", data={"v": str(q_v)}, headers={"Origin": base}, timeout=25.0)
                    )
                    time.sleep(16.0)
                    os.kill(wpid, signal.SIGCONT)
                    r_slow = fut_slow.result(timeout=10.0)
                assert r_slow.status_code == 200, f"slow share POST (>15 s) failed with {r_slow.status_code}: {r_slow.text[:200]}"
            finally:
                try:
                    os.kill(wpid, signal.SIGCONT)
                except OSError:
                    pass

            # Real headless Chromium incognito check: opens /s/{token} with zero cookies (allow public per-IP token bucket to refill)
            time.sleep(2.1)
            from playwright.sync_api import sync_playwright
            with sync_playwright() as pw:
                browser = pw.chromium.launch(headless=True)
                ctx = browser.new_context()
                page = ctx.new_page()
                console_errs = []
                page.on("pageerror", lambda e: console_errs.append(str(e)))
                page.goto(f"{base}{share_url}", wait_until="domcontentloaded", timeout=20000)
                page.wait_for_selector("#mojoui-root[data-sid^='sh_']", timeout=15000)
                page.wait_for_function("document.body.innerText.includes('ep_001')", timeout=15000)
                body_txt = page.inner_text("body")
                assert "ep_001" in body_txt or "Shared Runs" in body_txt or "episode" in body_txt, f"browser share view empty: {body_txt[:300]}"
                assert page.locator("#mojoui-server-bar").count() == 0, "team server bar rendered on anonymous share page!"
                assert not console_errs, f"JS page errors on share page: {console_errs}"
                ctx.close()
                browser.close()

            # L2 regression: killing the isolated worker mid-flight + 3 concurrent opens all succeed (zero 502s, real sh_ sids!)
            os.kill(wpid, 9)
            time.sleep(0.2)
            with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                futs = [pool.submit(lambda: httpx.get(f"{base}{share_url}?boot=1", timeout=20.0)) for _ in range(3)]
                resps = [f.result() for f in futs]
            assert all(r.status_code == 200 and 'data-sid="sh_' in r.text for r in resps), (
                f"L2 worker restart race failed: {[(r.status_code, 'sh_' in r.text) for r in resps]}"
            )
            # Refresh worker_pids to the newly respawned worker for clean shutdown verification
            worker_pids = _find_child_worker_pids(proc.pid)
            assert len(worker_pids) == 1

            # Revoke kills BOTH new opens AND live sh_* sessions on the worker (verified BEFORE invalid-token 429 burst!)
            r_rev = team.post(f"/api/shares/{share_id}/revoke", headers={"Origin": base})
            assert r_rev.status_code == 200, r_rev.text
            assert r_rev.json().get("revoked_sessions", 0) >= 1, f"worker did not evict live share sessions: {r_rev.json()}"
            assert anon.get(f"{share_url}?boot=1").status_code == 404, "revoked /s/{token} must return exact 404!"
            r_dead_e = anon.post(f"/e/{sh_sid}", data={"n": "0"}, headers={"Origin": base})
            assert r_dead_e.status_code == 404, f"revoked sh_sid /e expected 404, got {r_dead_e.status_code}"
            r_dead_w = anon.get(f"/wait/{sh_sid}?inline=1")
            assert r_dead_w.status_code == 404 and "gone" in r_dead_w.text

            # Hostile visitor tests
            # 1) Anonymous access to team /api/* routes -> 401
            for path in ("/api/data", "/api/shares", f"/api/open/{sh_sid}", f"/api/open/{team_sid}", "/api/publish"):
                r_h = anon.get(path) if path in ("/api/data", "/api/shares") else anon.post(path, json={}, headers={"Origin": base})
                assert r_h.status_code == 401, f"anon {path} expected 401, got {r_h.status_code}"

            # 2) Anonymous access to team sid -> 401
            r_ts = anon.post(f"/e/{team_sid}", data={"n": "0"}, headers={"Origin": base})
            assert r_ts.status_code == 401, f"anon team sid expected 401, got {r_ts.status_code}"

            # 3) Invalid share tokens & path traversal -> 404 (and burst hits 429 without hurting team user!)
            assert anon.get("/s/nonexistent_token_12345").status_code == 404
            assert anon.get("/s/../api/data").status_code in (401, 404)
            assert anon.post("/e/sh_00000000000000000000000000000000", data={"n": "0"}, headers={"Origin": base}).status_code == 404
            saw_429 = False
            for i in range(35):
                rr = anon.get(f"/s/probe_token_{i}")
                if rr.status_code == 429:
                    saw_429 = True
                    break
            assert saw_429, "expected 429 rate limit on repeated invalid /s/{token} probes"
            # Team user on same loopback IP is completely unaffected!
            assert team.get("/api/data").status_code == 200

            # Test scripts/omx-publish CLI:
            # a) .omx with missing ref stops before publishing (exit code 3)
            missing_omx = tmp_p / "desktop_missing.omx"
            write_format3_omx(missing_omx, source_ref="does_not_exist.csv")
            cp_stop = subprocess.run(
                [sys.executable, str(ROOT / "scripts" / "omx-publish"), str(missing_omx), "--server", base, "--key", key],
                capture_output=True, text=True, timeout=30,
            )
            assert cp_stop.returncode == 3, f"expected exit 3 for missing refs, got {cp_stop.returncode}: {cp_stop.stdout} {cp_stop.stderr}"
            assert "does_not_exist.csv" in cp_stop.stdout

            # b) Valid .omx publishes cleanly via omx-publish CLI
            valid_omx = tmp_p / "desktop_valid.omx"
            write_format3_omx(valid_omx, source_ref="runs.csv")
            cp_ok = subprocess.run(
                [sys.executable, str(ROOT / "scripts" / "omx-publish"), str(valid_omx), "--server", base, "--key", key, "--title", "CLI Published"],
                capture_output=True, text=True, timeout=30,
            )
            assert cp_ok.returncode == 0, f"omx-publish failed: {cp_ok.stdout} {cp_ok.stderr}"
            assert "Published: " in cp_ok.stdout and "/s/" in cp_ok.stdout
            assert "Matched in server data folder" in cp_ok.stdout

            # The names alone (what the desktop's Check sends): the same answer, and what isn't a list of names is refused
            by_name = httpx.post(f"{base}/api/publish/check", json={"refs": ["runs.csv", "nope.csv", "../escape", "/etc/passwd"]}, headers=bearer, timeout=15.0).json()
            assert (by_name["matched_refs"], by_name["missing_refs"]) == (["runs.csv"], ["nope.csv", "../escape", "/etc/passwd"]), by_name
            for bad in ({}, {"refs": "x"}, {"refs": [1]}, {"refs": ["a"] * 2001}, []):
                assert httpx.post(f"{base}/api/publish/check", json=bad, headers=bearer, timeout=15.0).status_code == 400, str(bad)[:60]
            assert httpx.post(f"{base}/api/publish/check", content=b"x" * (5 << 20), headers={**bearer, "Content-Type": "application/json"}, timeout=15.0).status_code == 413
            assert httpx.post(f"{base}/api/publish/check", json={"refs": []}, timeout=15.0).status_code == 401

            # c) Corrupt file rejected by /api/publish/check and /api/publish with 400
            r_bad_chk = httpx.post(f"{base}/api/publish/check", content=b"not parquet", headers=bearer, timeout=15.0)
            assert r_bad_chk.status_code == 400
            r_bad_pub = httpx.post(f"{base}/api/publish", content=b"not parquet", headers=bearer, timeout=15.0)
            assert r_bad_pub.status_code == 400

            team.close()
            anon.close()
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)

        # Verify isolated share worker exited cleanly (no orphan subprocess)
        time.sleep(0.3)
        for wpid in worker_pids:
            assert not Path(f"/proc/{wpid}").exists(), f"orphan share worker PID {wpid} survived server shutdown!"

    print("   PASS: Live two-process shares, isolation, revoke, hostile visitor & omx-publish tests")


if __name__ == "__main__":
    test_share_store_unit()
    test_two_process_shares_live()
    print("\nALL S-004 SHARE & PUBLISH TESTS PASSED!")
