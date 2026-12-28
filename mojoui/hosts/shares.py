"""Share & Publish store + isolated two-process worker proxy for omxplorer Server (S-004, Risk: high).

Security architecture:
- Stores SHA-256 hashes of 256-bit URL-safe share tokens in SQLite (raw tokens are returned once on creation).
- Copies each `.omx` to a private temp file FIRST (no TOCTOU), validates it out-of-process under `prlimit`
  with a minimal environment, then atomically seals an immutable `0444` snapshot (`shares/<id>.omx`) and
  manifest (`shares/<id>.meta.json`) inside a `0700` shares directory.
- Team server (`OMX_SERVER=1`) proxies validated `/s/{token}` and `sh_*` session routes to an isolated
  `MOJOUI_PUBLIC=1`, `OMX_SHARE_WORKER=1` loopback worker using:
  - Strict path/segment/method parser (`parse_share_route`) that rejects traversal, encoded slashes, and unknown shapes.
  - Dual 256-bit secrets: `proxy_secret` for visitor routes, separate `admin_secret` for `/_internal/*` (never held by proxy).
  - Strict environment allowlist for the worker (no `OMX_ACCESS_KEY`, no cloud/agent tokens, no team session caps).
  - Streaming request bodies (zero full-body RAM buffering in team process) and `trust_env=False` on all httpx clients.
  - Disconnect & expiry cancellation on proxied streams.
"""

import asyncio
import atexit
import hashlib
import hmac
import json
import math
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

DEFAULT_MAX_OMX_BYTES = 200 << 20  # 200 MB cap for published .omx files
SHARE_UPLOAD_LIMIT_BYTES = int(os.environ.get("OMX_SHARE_UPLOAD_MAX", str(200 << 20)))
MAX_REFS = 2000
MAX_REF_LEN = 1024

_SHARE_ID_RE = re.compile(r"^[0-9a-f]{16}$")
_SHARE_TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
_SHARE_SID_RE = re.compile(r"^sh_[0-9a-f]{32}$")
_DIGITS_RE = re.compile(r"^[0-9]{1,8}$")
_HEX32_RE = re.compile(r"^[0-9a-f]{32}$")

# Exact route allowlist for proxied `sh_*` visitor sessions: route -> (tail_kind, allowed_methods)
# Explicitly excludes ALL `/api/*` and `/_internal/*` routes.
_SHARE_ROUTES = {
    "e": (None, ("POST",)),
    "frame": ("int", ("GET",)),
    "push": (None, ("GET",)),
    "wait": (None, ("GET",)),
    "pending": (None, ("POST",)),
    "save": (None, ("POST",)),
    "download": ("hex32", ("GET",)),
    "upload": (None, ("POST",)),
    "dropfile": (None, ("POST",)),
    "bye": (None, ("POST",)),
    "resize": (None, ("POST",)),
    "appearance": (None, ("POST",)),
    "rects": (None, ("POST",)),
    "describe": (None, ("POST",)),
    "spot": ("int", ("GET",)),
    "img": ("int", ("GET",)),
    "rows": ("int", ("POST",)),
    "w": (None, ("POST",)),
    "reply": (None, ("POST",)),
    "answer": (None, ("POST",)),
    "jslog": (None, ("POST",)),
    "canvas-ws": (None, ("WS",)),
}


def _has_bad_raw_path(raw_path: bytes, path: str) -> bool:
    if raw_path:
        low = raw_path.lower()
        for bad in (b"%2e", b"%2f", b"%5c", b"%00", b"//", b"\\", b"?", b"#"):
            if bad in low:
                return True
        if any(b < 0x20 or b >= 0x7F for b in raw_path):
            return True
    if not path or not path.startswith("/"):
        return True
    for bad_s in ("//", "\\", "?", "#", "\x00"):
        if bad_s in path:
            return True
    if any(ord(c) < 0x20 or ord(c) == 0x7F for c in path):
        return True
    segs = path.split("/")
    if any(seg in (".", "..") for seg in segs):
        return True
    return False


def parse_share_route(scope):
    """Strictly parse a visitor share route from an ASGI scope.
    Returns:
      ("token", token, "/s/<token>") for valid GET /s/{token}
      ("session", sid, "/<route>/<sid>[/<tail>]") for valid sh_* session route
      ("invalid", reason, "") if it targets /s/ or a share-session prefix with traversal/bad syntax/bad method
      (None, "", "") if the request is NOT a share route at all (hand to normal team auth).
    """
    stype = scope.get("type", "")
    method = "WS" if stype == "websocket" else scope.get("method", "GET")
    path = scope.get("path", "")
    raw_path = scope.get("raw_path") or b""

    # Check if this request is attempting /s/...
    if path.startswith("/s/") or path == "/s" or raw_path.startswith(b"/s/"):
        if _has_bad_raw_path(raw_path, path):
            return ("invalid", "bad_path", "")
        if stype != "http":
            return ("invalid", "bad_type", "")
        if method != "GET":
            return ("invalid", "method_not_allowed", "")
        parts = path.lstrip("/").split("/")
        if len(parts) != 2 or parts[0] != "s" or not _SHARE_TOKEN_RE.match(parts[1]):
            return ("invalid", "bad_token", "")
        return ("token", parts[1], f"/s/{parts[1]}")

    # Check if this request targets a share-session route with an `sh_` sid
    parts = path.lstrip("/").split("/") if path.startswith("/") else []
    if len(parts) >= 2 and parts[0] in _SHARE_ROUTES and parts[1].startswith("sh_"):
        if _has_bad_raw_path(raw_path, path):
            return ("invalid", "bad_path", "")
        route, sid = parts[0], parts[1]
        if not _SHARE_SID_RE.match(sid):
            return ("invalid", "bad_sid", "")
        tail_kind, methods = _SHARE_ROUTES[route]
        if method not in methods:
            return ("invalid", "method_not_allowed", "")
        if tail_kind is None:
            if len(parts) != 2:
                return ("invalid", "bad_tail", "")
            return ("session", sid, f"/{route}/{sid}")
        if len(parts) != 3:
            return ("invalid", "bad_tail", "")
        tail = parts[2]
        if tail_kind == "int" and not _DIGITS_RE.match(tail):
            return ("invalid", "bad_tail", "")
        if tail_kind == "hex32" and not _HEX32_RE.match(tail):
            return ("invalid", "bad_tail", "")
        return ("session", sid, f"/{route}/{sid}/{tail}")

    # Catch encoded traversal tricks on share routes (e.g. /wait/sh_xxx%2f..%2f_internal/health)
    if raw_path:
        raw_parts = raw_path.lstrip(b"/").split(b"/")
        if len(raw_parts) >= 2:
            r0 = raw_parts[0].decode("latin-1", "replace")
            if r0 in _SHARE_ROUTES and raw_parts[1].startswith(b"sh_"):
                return ("invalid", "bad_path", "")

    return (None, "", "")


def _has_dotdot_segment(rel: str) -> bool:
    return rel in (".", "..") or rel.startswith("../") or rel.endswith("/..") or "/../" in rel


def safe_resolve_under(base_dir, rel: str):
    """Resolve relative path `rel` strictly inside `base_dir` via realpath (blocks traversal & symlink escapes)."""
    if not base_dir or not rel or "\x00" in rel or "\\" in rel or len(rel) > MAX_REF_LEN:
        return None
    try:
        rel.encode("utf-8")
    except UnicodeEncodeError:
        return None
    rel = rel.strip()
    if not rel or rel.startswith("/") or _has_dotdot_segment(rel):
        return None
    try:
        real_base = os.path.realpath(str(base_dir))
        real_target = os.path.realpath(os.path.join(real_base, rel))
        if os.path.commonpath([real_base, real_target]) != real_base or real_target == real_base:
            return None
        return Path(real_target)
    except (ValueError, OSError):
        return None


def _token_hash(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def _clean_utf8(s: str) -> bool:
    try:
        s.encode("utf-8")
        return True
    except UnicodeEncodeError:
        return False


_VALIDATOR_SNIPPET = r"""
import json, sys
import pyarrow.parquet as pq

MAX_REFS = 2000
MAX_REF_LEN = 1024

path = sys.argv[1]
try:
    pf = pq.ParquetFile(path)
except Exception as e:
    print(json.dumps({"ok": False, "error": f"invalid parquet file: {e}"}))
    sys.exit(0)
if pf.metadata.num_row_groups == 0:
    print(json.dumps({"ok": False, "error": "parquet file has no row groups"}))
    sys.exit(0)

meta = pf.schema_arrow.metadata or {}
raw = meta.get(b"omx")
if not raw:
    print(json.dumps({"ok": False, "error": "file is not an omxplorer document (missing omx metadata)"}))
    sys.exit(0)
if len(raw) > 16 << 20:
    print(json.dumps({"ok": False, "error": "omx metadata exceeds 16 MB limit"}))
    sys.exit(0)
try:
    doc = json.loads(raw.decode("utf-8"))
except Exception as e:
    print(json.dumps({"ok": False, "error": f"invalid omx metadata JSON: {e}"}))
    sys.exit(0)

if not isinstance(doc, dict):
    print(json.dumps({"ok": False, "error": "omx metadata must be an object"}))
    sys.exit(0)

ver = doc.get("omx")
if ver not in (2, 3):
    print(json.dumps({"ok": False, "error": f"unsupported omx format version: {ver}"}))
    sys.exit(0)

cols = doc.get("columns")
if not isinstance(cols, list) or len(cols) != len(pf.schema_arrow.names):
    print(json.dumps({"ok": False, "error": "omx metadata column count does not match stored columns"}))
    sys.exit(0)

for idx, (spec, name) in enumerate(zip(cols, pf.schema_arrow.names)):
    if not isinstance(spec, dict) or spec.get("name") != name:
        print(json.dumps({"ok": False, "error": f"column {idx + 1} name mismatch"}))
        sys.exit(0)

refs = []
unsafe_refs = []
seen = set()
seen_unsafe = set()
total_refs = 0

def add_ref(r):
    global total_refs
    if not isinstance(r, str):
        return True
    try:
        r.encode("utf-8")
    except UnicodeEncodeError:
        return False
    r = r.strip()
    if not r:
        return True
    total_refs += 1
    if total_refs > MAX_REFS:
        return False
    if len(r) > MAX_REF_LEN:
        r_short = r[:64] + "..."
        if r_short not in seen_unsafe:
            seen_unsafe.add(r_short)
            unsafe_refs.append(r_short)
        return True
    if r.startswith("/") or "\\" in r or "\x00" in r or r in (".", "..") or r.startswith("../") or r.endswith("/..") or "/../" in r:
        if r not in seen_unsafe:
            seen_unsafe.add(r)
            unsafe_refs.append(r)
        return True
    if r not in seen:
        seen.add(r)
        refs.append(r)
    return True

inv = doc.get("investigation") if isinstance(doc.get("investigation"), dict) else {}
ok_refs = add_ref(inv.get("source_ref"))
if ok_refs:
    for t in (inv.get("tables") or []):
        if isinstance(t, dict) and not add_ref(t.get("source_ref")):
            ok_refs = False
            break
if ok_refs:
    for m in (inv.get("media") or []):
        if isinstance(m, dict) and not add_ref(m.get("source_ref")):
            ok_refs = False
            break
if ok_refs:
    for d in (inv.get("docs") or []):
        if isinstance(d, dict) and not add_ref(d.get("source_ref")):
            ok_refs = False
            break
if ok_refs:
    for tr in (inv.get("tracks") or []):
        if isinstance(tr, dict):
            if not add_ref(tr.get("source_ref")) or not add_ref(tr.get("video_ref")):
                ok_refs = False
                break

if not ok_refs:
    print(json.dumps({"ok": False, "error": f"invalid or too many referenced files (max {MAX_REFS})"}))
    sys.exit(0)

tabs = doc.get("tabs") if isinstance(doc.get("tabs"), list) else []
title_hint = str(tabs[0]) if tabs and isinstance(tabs[0], str) else ""
try:
    title_hint.encode("utf-8")
except UnicodeEncodeError:
    title_hint = ""
print(json.dumps({
    "ok": True,
    "format": ver,
    "rows": pf.metadata.num_rows,
    "columns": len(cols),
    "title": title_hint[:120],
    "refs": refs,
    "unsafe_refs": unsafe_refs,
    "ref_only": bool(inv.get("ref_only", False)),
}))
"""


def validate_omx_file(path, max_bytes=DEFAULT_MAX_OMX_BYTES, timeout_s=10.0):
    """Out-of-process, resource-bounded footer validation of a `.omx` file."""
    p = Path(path)
    try:
        if not p.is_file():
            return {"ok": False, "error": "file not found", "refs": []}
        size = p.stat().st_size
    except OSError:
        return {"ok": False, "error": "unreadable file", "refs": []}
    if size <= 0 or size > max_bytes:
        return {"ok": False, "error": f"file size ({size} bytes) outside allowed limit", "refs": []}
    cmd = [sys.executable, "-c", _VALIDATOR_SNIPPET, str(p)]
    if shutil.which("prlimit"):
        cmd = ["prlimit", "--as=4294967296", "--cpu=8", "--"] + cmd
    elif os.environ.get("OMX_REQUIRE_PRLIMIT") == "1":
        return {"ok": False, "error": "prlimit not installed (required for .omx validation)", "refs": []}
    else:
        print("WARNING: prlimit not found; running .omx validator without OS memory/CPU rlimits", flush=True)
    val_env = {
        "PATH": os.environ.get("PATH", ""),
        "HOME": os.environ.get("HOME", "/tmp"),
        "OPENBLAS_NUM_THREADS": "1",
        "OMP_NUM_THREADS": "1",
        "MKL_NUM_THREADS": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
    }
    try:
        r = subprocess.run(cmd, env=val_env, capture_output=True, text=True, timeout=timeout_s, check=False)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "validation timed out", "refs": []}
    if r.returncode != 0 or not r.stdout.strip() or len(r.stdout) > (4 << 20):
        return {"ok": False, "error": "validation failed (corrupt or unreadable .omx)", "refs": []}
    try:
        res = json.loads(r.stdout.strip().splitlines()[-1])
        if not isinstance(res, dict):
            return {"ok": False, "error": "unexpected validator output", "refs": []}
        return res
    except Exception:
        return {"ok": False, "error": "could not parse validator output", "refs": []}


def check_refs_against_data_dir(refs, data_dir):
    """Classify each relative ref against `data_dir` using realpath containment.
    Returns (matched_refs, missing_refs, allowed_canonical, matched_dirs)."""
    matched, missing, allowed, matched_dirs = [], [], [], []
    seen_canon = set()
    for ref in refs[:MAX_REFS]:
        resolved = safe_resolve_under(data_dir, ref) if data_dir else None
        try:
            exists = resolved is not None and resolved.exists()
        except OSError:
            exists = False
        if exists:
            matched.append(ref)
            # `resolved` from safe_resolve_under() is ALREADY canonical; never re-call os.path.realpath() (avoids TOCTOU swap)
            canon = str(resolved)
            if resolved.is_dir():
                canon = canon.rstrip("/") + "/"
                matched_dirs.append(ref)
            if canon not in seen_canon:
                seen_canon.add(canon)
                allowed.append(canon)
        else:
            missing.append(ref)
    return matched, missing, allowed, matched_dirs


def _copy_capped(src_path, dst_path, max_bytes):
    total = 0
    with open(src_path, "rb") as src, open(dst_path, "wb") as dst:
        while True:
            chunk = src.read(1 << 20)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise ValueError(f"file exceeds size limit ({max_bytes} bytes)")
            dst.write(chunk)
    if total == 0:
        raise ValueError("file is empty")
    return total


class ShareStore:
    """SQLite-backed registry of immutable investigation shares (persistent connection under lock)."""

    def __init__(self, state_dir):
        self.state_dir = Path(state_dir).resolve()
        self.shares_dir = self.state_dir / "shares"
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.shares_dir.mkdir(parents=True, exist_ok=True)
        for d in (self.state_dir, self.shares_dir):
            try:
                os.chmod(d, 0o700)
            except OSError:
                pass
        self.db_path = self.state_dir / "shares.db"
        self._lock = threading.Lock()
        self._active_cache = {}  # share_id -> (checked_mono, active_bool, expires_at)
        self._conn = self._open_db()
        atexit.register(self.close)

    def _open_db(self):
        existed = self.db_path.exists()
        conn = sqlite3.connect(str(self.db_path), timeout=10.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute(
            """CREATE TABLE IF NOT EXISTS shares (
                id TEXT PRIMARY KEY,
                token_hash TEXT UNIQUE NOT NULL,
                title TEXT NOT NULL,
                snapshot_path TEXT NOT NULL,
                allowed_paths_json TEXT NOT NULL,
                missing_refs_json TEXT NOT NULL,
                created_at REAL NOT NULL,
                expires_at REAL,
                revoked_at REAL,
                open_count INTEGER NOT NULL DEFAULT 0
            )"""
        )
        conn.commit()
        if not existed:
            try:
                os.chmod(self.db_path, 0o600)
            except OSError:
                pass
        return conn

    def close(self):
        with self._lock:
            if self._conn is not None:
                try:
                    self._conn.close()
                except Exception:
                    pass
                self._conn = None

    def create_from_file(self, omx_src_path, data_dir=None, title="", expires_hours=None, max_bytes=DEFAULT_MAX_OMX_BYTES):
        """Copy `omx_src_path` to a private temp FIRST (no TOCTOU), validate that copy out-of-process,
        seal immutable 0444 snapshot + manifest in `shares/`, and register its SHA-256 hashed token."""
        if not _clean_utf8(str(title)):
            raise ValueError("invalid title encoding")
        now = time.time()
        expires_at = None
        if expires_hours is not None:
            try:
                hrs = float(expires_hours)
            except (TypeError, ValueError, OverflowError):
                raise ValueError("expires_hours must be a finite number")
            if not math.isfinite(hrs) or not (0 < hrs <= 24 * 365):
                raise ValueError("expires_hours must be between 0 and 8760")
            expires_at = now + hrs * 3600.0

        share_id = secrets.token_hex(8)
        raw_token = secrets.token_urlsafe(32)
        tok_hash = _token_hash(raw_token)
        snap_path = (self.shares_dir / f"{share_id}.omx").resolve()
        meta_path = (self.shares_dir / f"{share_id}.meta.json").resolve()

        # Copy to private 0600 temp FIRST so concurrent edits to the working file can never race validation
        fd, tmp_name = tempfile.mkstemp(prefix=".snap-", suffix=".omx", dir=str(self.shares_dir))
        os.close(fd)
        try:
            os.chmod(tmp_name, 0o600)
            _copy_capped(str(omx_src_path), tmp_name, max_bytes)
            info = validate_omx_file(tmp_name, max_bytes=max_bytes)
            if not info.get("ok"):
                raise ValueError(info.get("error", "invalid .omx file"))
            refs = info.get("refs", [])
            unsafe = info.get("unsafe_refs", [])
            matched, missing, allowed, matched_dirs = check_refs_against_data_dir(refs, data_dir)
            for u in unsafe:
                if u not in missing:
                    missing.append(u)
            os.chmod(tmp_name, 0o444)
            os.replace(tmp_name, snap_path)
            tmp_name = None
        finally:
            if tmp_name is not None:
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass

        real_snap = os.path.realpath(str(snap_path))
        full_allowed = [real_snap] + [a for a in allowed if a != real_snap]
        clean_title = (str(title).strip() or info.get("title") or Path(omx_src_path).stem)[:120]

        # Write atomic 0444 manifest inside shares_dir (worker reads allowlist/expiry from disk, never from headers)
        mfd, mtmp = tempfile.mkstemp(prefix=".meta-", suffix=".json", dir=str(self.shares_dir))
        try:
            manifest = json.dumps({
                "id": share_id,
                "snapshot_path": real_snap,
                "allowed_paths": full_allowed,
                "expires_at": expires_at,
            }).encode("utf-8")
            with os.fdopen(mfd, "wb") as mf:
                mf.write(manifest)
            os.chmod(mtmp, 0o444)
            os.replace(mtmp, meta_path)
            mtmp = None
            with self._lock:
                self._conn.execute(
                    """INSERT INTO shares (id, token_hash, title, snapshot_path, allowed_paths_json, missing_refs_json, created_at, expires_at, revoked_at, open_count)
                       VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 0)""",
                    (share_id, tok_hash, clean_title, real_snap, json.dumps(full_allowed), json.dumps(missing), now, expires_at),
                )
                self._conn.commit()
        except BaseException:
            if mtmp is not None:
                try:
                    os.unlink(mtmp)
                except OSError:
                    pass
            for p in (snap_path, meta_path):
                try:
                    if p.exists():
                        os.chmod(p, 0o600)
                        os.unlink(p)
                except OSError:
                    pass
            raise

        return {
            "id": share_id,
            "token": raw_token,
            "url": f"/s/{raw_token}",
            "title": clean_title,
            "created_at": now,
            "expires_at": expires_at,
            "matched_refs": matched,
            "matched_dirs": matched_dirs,
            "missing_refs": missing,
            "rows": info.get("rows", 0),
            "ref_only": info.get("ref_only", False),
            "warning": "Anyone with this link can explore this snapshot and download a copy (including embedded table rows).",
        }

    def lookup_token(self, raw_token: str, count_open=False):
        """Return active share dict for `raw_token`, or None if invalid/expired/revoked."""
        if not raw_token or not _SHARE_TOKEN_RE.match(raw_token):
            return None
        th = _token_hash(raw_token)
        now = time.time()
        with self._lock:
            row = self._conn.execute("SELECT * FROM shares WHERE token_hash = ?", (th,)).fetchone()
            if row is None or row["revoked_at"] is not None:
                return None
            if row["expires_at"] is not None and now >= row["expires_at"]:
                return None
            if not os.path.isfile(row["snapshot_path"]):
                return None
            if count_open:
                self._conn.execute("UPDATE shares SET open_count = open_count + 1 WHERE id = ?", (row["id"],))
                self._conn.commit()
            return {
                "id": row["id"],
                "title": row["title"],
                "snapshot_path": row["snapshot_path"],
                "allowed_paths": json.loads(row["allowed_paths_json"]),
                "missing_refs": json.loads(row["missing_refs_json"]),
                "created_at": row["created_at"],
                "expires_at": row["expires_at"],
                "open_count": row["open_count"] + (1 if count_open else 0),
            }

    def increment_open(self, share_id: str) -> None:
        if not share_id:
            return
        with self._lock:
            self._conn.execute("UPDATE shares SET open_count = open_count + 1 WHERE id = ?", (share_id,))
            self._conn.commit()

    def active_info(self, share_id: str):
        """Return (is_active: bool, expires_at: float | None) with a short 0.5 s cache (invalidated on revoke)."""
        if not share_id or not _SHARE_ID_RE.match(share_id):
            return False, None
        now_m = time.monotonic()
        now_w = time.time()
        with self._lock:
            cached = self._active_cache.get(share_id)
            if cached is not None and now_m - cached[0] < 0.5:
                ok, exp = cached[1], cached[2]
                if not ok or (exp is not None and now_w >= exp):
                    self._active_cache[share_id] = (now_m, False, exp)
                    return False, exp
                return True, exp
            row = self._conn.execute("SELECT revoked_at, expires_at FROM shares WHERE id = ?", (share_id,)).fetchone()
            if row is None or row["revoked_at"] is not None:
                self._active_cache[share_id] = (now_m, False, None)
                return False, None
            exp = row["expires_at"]
            ok = exp is None or now_w < exp
            self._active_cache[share_id] = (now_m, ok, exp)
            if len(self._active_cache) > 4096:
                self._active_cache.clear()
            return ok, exp

    def is_active(self, share_id: str) -> bool:
        ok, _ = self.active_info(share_id)
        return ok

    def list_shares(self):
        now = time.time()
        with self._lock:
            rows = self._conn.execute(
                "SELECT id, title, created_at, expires_at, revoked_at, open_count, missing_refs_json FROM shares ORDER BY created_at DESC"
            ).fetchall()
        out = []
        for r in rows:
            expired = r["expires_at"] is not None and now >= r["expires_at"]
            out.append({
                "id": r["id"],
                "title": r["title"],
                "created_at": r["created_at"],
                "expires_at": r["expires_at"],
                "revoked_at": r["revoked_at"],
                "expired": expired,
                "active": r["revoked_at"] is None and not expired,
                "open_count": r["open_count"],
                "missing_refs": json.loads(r["missing_refs_json"]),
            })
        return out

    def revoke(self, share_id: str) -> bool:
        now = time.time()
        with self._lock:
            cur = self._conn.execute("UPDATE shares SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ?", (now, share_id))
            self._conn.commit()
            self._active_cache.pop(share_id, None)
            return cur.rowcount > 0


class ShareWorkerAuth:
    """Outermost ASGI middleware on the isolated OMX_SHARE_WORKER=1 process.
    Enforces two separate 256-bit secrets:
    - `/_internal/*` requires `X-Omx-Admin-Secret` (never held or sent by ShareProxyMiddleware).
    - All other routes require `X-Omx-Internal-Secret` (`proxy_secret`)."""

    def __init__(self, app, proxy_secret=None, admin_secret=None, share_owner_of=None):
        self.app = app
        p_raw = proxy_secret if proxy_secret is not None else os.environ.get("OMX_SHARE_PROXY_SECRET", "")
        a_raw = admin_secret if admin_secret is not None else os.environ.get("OMX_SHARE_ADMIN_SECRET", "")
        self.proxy_bytes = p_raw.encode("utf-8") if p_raw else b""
        self.admin_bytes = a_raw.encode("utf-8") if a_raw else b""
        self.share_owner_of = share_owner_of  # callable(sid) -> (share_id, expires_at) or None

    async def _deny(self, scope, send, status=403, msg=b'{"error":"forbidden"}'):
        if scope["type"] == "websocket":
            return await send({"type": "websocket.close", "code": 1008})
        await send({"type": "http.response.start", "status": status, "headers": [
            (b"content-type", b"application/json"), (b"cache-control", b"no-store"),
        ]})
        return await send({"type": "http.response.body", "body": msg})

    async def __call__(self, scope, receive, send):
        if scope["type"] not in ("http", "websocket"):
            return await self.app(scope, receive, send)
        headers = {k.lower(): v for k, v in scope.get("headers", [])}
        path = scope.get("path", "")

        if path.startswith("/_internal/"):
            got_admin = headers.get(b"x-omx-admin-secret", b"")
            if not self.admin_bytes or not hmac.compare_digest(got_admin, self.admin_bytes):
                return await self._deny(scope, send, 403)
            return await self.app(scope, receive, send)

        got_proxy = headers.get(b"x-omx-internal-secret", b"")
        if not self.proxy_bytes or not hmac.compare_digest(got_proxy, self.proxy_bytes):
            return await self._deny(scope, send, 403)

        # Defense in depth: verify any sh_* session belongs to the authorized X-Omx-Share-Id and has not expired
        kind, ident, _ = parse_share_route(scope)
        if kind == "invalid":
            return await self._deny(scope, send, 404, b'{"error":"not found"}')
        if kind == "session" and self.share_owner_of is not None:
            claimed_share = headers.get(b"x-omx-share-id", b"").decode("latin-1").strip()
            info = self.share_owner_of(ident)
            if info is not None:
                owner_share, exp = info
                if not claimed_share or not hmac.compare_digest(owner_share.encode("utf-8"), claimed_share.encode("utf-8")):
                    return await self._deny(scope, send, 403)
                if exp is not None and time.time() >= exp:
                    return await self._deny(scope, send, 404, b'{"error":"share expired"}')

        return await self.app(scope, receive, send)


def _free_loopback_port() -> int:
    import socket
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# Strict allowlist of parent environment variables forwarded to the isolated share worker
_WORKER_ENV_ALLOWLIST = (
    "PATH", "HOME", "LANG", "LC_ALL", "TZ", "LD_LIBRARY_PATH", "TMPDIR",
    "OMXCODE_UPLOADS", "OMX_CONFIG", "MOJOUI_VALIDATE", "OMX_TABLE_MEMORY", "OMX_PRIVATE_DIR", "OMX_JAIL", "OMX_JAIL_PYTHON", "OMX_OPEN_MAX",
    "OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS",
)


class ShareWorkerManager:
    """Supervises the isolated MOJOUI_PUBLIC=1, OMX_SHARE_WORKER=1 loopback worker subprocess."""

    def __init__(self, web_py_path, module_dir, state_dir, shares_dir, data_dir=None):
        self.web_py_path = str(Path(web_py_path).resolve())
        self.module_dir = str(Path(module_dir).resolve())
        self.state_dir = str(Path(state_dir).resolve())
        self.shares_dir = str(Path(shares_dir).resolve())
        self.data_dir = str(Path(data_dir).resolve()) if data_dir else ""
        self.proxy_secret = secrets.token_urlsafe(32)
        self.admin_secret = secrets.token_urlsafe(32)
        self.proc = None
        self.port = 0
        self._ready = False
        self._lock = None
        self._sync_lock = threading.Lock()

    def _alive(self) -> bool:
        return self._ready and self.proc is not None and self.proc.poll() is None and self.port > 0

    def _spawn(self):
        port = _free_loopback_port()
        env = {}
        for k in _WORKER_ENV_ALLOWLIST:
            if k in os.environ:
                env[k] = os.environ[k]
        env.update({
            "MOJOUI_PUBLIC": "1",
            "OMX_SHARE_WORKER": "1",
            "OMX_SERVER": "0",
            "HOST": "127.0.0.1",
            "MOJOUI_BEHIND_PROXY": "1",
            "MOJOUI_ALLOW_ANY_HOST": "1",
            "CUDA_VISIBLE_DEVICES": "",
            "PYTHONDONTWRITEBYTECODE": "1",
            "MOJOUI_MAX_SESSIONS": os.environ.get("OMX_SHARE_MAX_SESSIONS", "6"),
            "MOJOUI_PER_IP": os.environ.get("OMX_SHARE_PER_IP", "2"),
            "OMX_SHARE_PROXY_SECRET": self.proxy_secret,
            "OMX_SHARE_ADMIN_SECRET": self.admin_secret,
            "OMX_STATE_DIR": self.state_dir,
            "OMX_SHARES_DIR": self.shares_dir,
            "OMX_DATA_DIR": self.data_dir,
        })

        def _set_pdeathsig():
            if sys.platform.startswith("linux"):
                try:
                    import ctypes, signal
                    ctypes.CDLL("libc.so.6").prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG = 1
                except Exception:
                    pass

        self._ready = False
        self.proc = subprocess.Popen(
            [sys.executable, self.web_py_path, self.module_dir, str(port)],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=None,
            preexec_fn=_set_pdeathsig if sys.platform.startswith("linux") else None,
        )
        self.port = port
        return port

    async def ensure_running(self) -> int:
        import httpx
        if self._alive():
            return self.port
        if self._lock is None:
            self._lock = asyncio.Lock()
        async with self._lock:
            if self._alive():
                return self.port
            with self._sync_lock:
                port = self._spawn()
            deadline = time.monotonic() + 25.0
            async with httpx.AsyncClient(timeout=2.0, trust_env=False) as client:
                while time.monotonic() < deadline:
                    if self.proc is None or self.proc.poll() is not None:
                        self._ready = False
                        raise RuntimeError("share worker exited early")
                    try:
                        r = await client.get(
                            f"http://127.0.0.1:{port}/_internal/health",
                            headers={"X-Omx-Admin-Secret": self.admin_secret},
                        )
                        if r.status_code == 200:
                            self._ready = True
                            return port
                    except Exception:
                        pass
                    await asyncio.sleep(0.15)
            self.stop()
            raise RuntimeError("share worker failed to become ready in time")

    async def revoke_share(self, share_id: str) -> int:
        if not self._alive():
            return 0
        import httpx
        last_err = None
        for attempt in range(2):
            try:
                async with httpx.AsyncClient(timeout=5.0, trust_env=False) as client:
                    r = await client.post(
                        f"http://127.0.0.1:{self.port}/_internal/revoke/{share_id}",
                        headers={"X-Omx-Admin-Secret": self.admin_secret},
                    )
                    if r.status_code == 200:
                        return int(r.json().get("revoked_sessions", 0))
                    last_err = f"HTTP {r.status_code}"
            except Exception as e:
                last_err = str(e)
            if attempt == 0:
                await asyncio.sleep(0.1)
        print(f"WARNING: share worker revoke for {share_id} failed: {last_err}", flush=True)
        return -1

    def stop(self) -> None:
        with self._sync_lock:
            p = self.proc
            self.proc = None
            self.port = 0
            self._ready = False
        if p is not None and p.poll() is None:
            try:
                p.terminate()
                p.wait(timeout=4)
            except Exception:
                try:
                    p.kill()
                    p.wait(timeout=2)
                except Exception:
                    pass


_HOP_HEADERS = frozenset({
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
    "te", "trailers", "transfer-encoding", "upgrade", "content-encoding",
})
_STRIP_REQ_HEADERS = _HOP_HEADERS | frozenset({
    "cookie", "authorization", "x-real-ip", "x-forwarded-for", "x-forwarded-host",
    "x-forwarded-proto", "x-forwarded-port", "forwarded", "accept-encoding",
})
_STRIP_RESP_HEADERS = _HOP_HEADERS | frozenset({"content-length", "set-cookie"})


class ShareProxyMiddleware:
    """ASGI middleware in OMX_SERVER=1 mode that proxies validated `/s/{token}` and active `sh_*` requests
    strictly to the isolated MOJOUI_PUBLIC=1 share worker:
    - Rebuilds upstream URL from `parse_share_route` (no raw path forwarding).
    - Streams request bodies without buffering them in the team process.
    - Strips all team cookies/auth and spoofable `x-omx-*` headers; uses `proxy_secret` only (never `admin_secret`).
    - Propagates client disconnect and share expiry to cancel upstream long-polls/streams immediately."""

    def __init__(self, app, worker: ShareWorkerManager, on_share_sid=None, on_share_bye=None):
        self.app = app
        self.worker = worker
        self.on_share_sid = on_share_sid  # callable(sh_sid, share_id)
        self.on_share_bye = on_share_bye  # callable(sh_sid)
        self._client = None

    def _get_client(self):
        import httpx
        if self._client is None or self._client.is_closed:
            self._client = httpx.AsyncClient(
                timeout=httpx.Timeout(connect=10.0, read=None, write=60.0, pool=15.0),
                limits=httpx.Limits(max_connections=200, max_keepalive_connections=50),
                follow_redirects=False,
                trust_env=False,
            )
        return self._client

    async def __call__(self, scope, receive, send):
        share = scope.get("omx_share")
        share_sid = scope.get("omx_share_sid")
        if not share and not share_sid:
            return await self.app(scope, receive, send)

        if scope["type"] == "websocket":
            return await send({"type": "websocket.close", "code": 1008})
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        kind, _, clean_path = parse_share_route(scope)
        if kind not in ("token", "session") or not clean_path:
            await send({"type": "http.response.start", "status": 404, "headers": [
                (b"content-type", b"application/json"), (b"cache-control", b"no-store"),
            ]})
            return await send({"type": "http.response.body", "body": b'{"error":"not found"}'})

        try:
            port = await self.worker.ensure_running()
        except Exception:
            await send({"type": "http.response.start", "status": 503, "headers": [
                (b"content-type", b"application/json"), (b"cache-control", b"no-store"),
            ]})
            return await send({"type": "http.response.body", "body": b'{"error":"share worker unavailable"}'})

        qs = scope.get("query_string", b"").decode("latin-1")
        url = f"http://127.0.0.1:{port}{clean_path}" + (f"?{qs}" if qs else "")
        method = scope.get("method", "GET")

        up_headers = {}
        for k_b, v_b in scope.get("headers", []):
            k = k_b.decode("latin-1").lower()
            if k in _STRIP_REQ_HEADERS or k.startswith("x-omx-"):
                continue
            up_headers[k] = v_b.decode("latin-1")
        up_headers["accept-encoding"] = "identity"
        up_headers["x-omx-internal-secret"] = self.worker.proxy_secret
        if scope.get("omx_client_ip"):
            up_headers["x-real-ip"] = scope["omx_client_ip"]
        share_id = share["id"] if share else scope.get("omx_share_id", "")
        if share_id:
            up_headers["x-omx-share-id"] = share_id

        if share_sid and clean_path.startswith("/bye/") and self.on_share_bye:
            self.on_share_bye(share_sid)

        # Stream request body directly to upstream without buffering in the team process!
        body_done = asyncio.Event()
        disconnected = asyncio.Event()

        async def _req_body_gen():
            try:
                while True:
                    msg = await receive()
                    mtype = msg.get("type")
                    if mtype == "http.request":
                        chunk = msg.get("body", b"")
                        if chunk:
                            yield chunk
                        if not msg.get("more_body"):
                            break
                    elif mtype == "http.disconnect":
                        disconnected.set()
                        break
            finally:
                body_done.set()

        req_content = _req_body_gen() if method in ("POST", "PUT", "PATCH") else None
        if req_content is None:
            body_done.set()

        expires_at = share.get("expires_at") if share else scope.get("omx_share_expires")

        async def _watch_disconnect():
            await body_done.wait()
            while not disconnected.is_set():
                try:
                    msg = await receive()
                    if msg.get("type") == "http.disconnect":
                        disconnected.set()
                        return
                except Exception:
                    disconnected.set()
                    return

        client = self._get_client()
        started = False
        disc_task = asyncio.create_task(_watch_disconnect())

        async def _do_proxy():
            nonlocal started
            async with client.stream(method, url, headers=up_headers, content=req_content) as r:
                new_sid = r.headers.get("x-omx-share-sid", "")
                if share and new_sid and _SHARE_SID_RE.match(new_sid) and self.on_share_sid:
                    self.on_share_sid(new_sid, share["id"])
                resp_headers = []
                for k, v in r.headers.multi_items():
                    kl = k.lower()
                    if kl in _STRIP_RESP_HEADERS or kl.startswith("x-omx-"):
                        continue
                    resp_headers.append((kl.encode("latin-1"), v.encode("latin-1")))
                started = True
                await send({"type": "http.response.start", "status": r.status_code, "headers": resp_headers})
                async for chunk in r.aiter_raw():
                    if disconnected.is_set():
                        break
                    if expires_at is not None and time.time() >= expires_at:
                        break
                    if chunk:
                        await send({"type": "http.response.body", "body": chunk, "more_body": True})
                await send({"type": "http.response.body", "body": b"", "more_body": False})

        proxy_task = asyncio.create_task(_do_proxy())
        waiters = {proxy_task, disc_task}
        exp_task = None
        if expires_at is not None:
            rem = max(0.0, expires_at - time.time())
            exp_task = asyncio.create_task(asyncio.sleep(rem))
            waiters.add(exp_task)
        try:
            done, pending = await asyncio.wait(waiters, return_when=asyncio.FIRST_COMPLETED)
            if proxy_task in done:
                exc = proxy_task.exception()
                if exc is not None:
                    raise exc
            else:
                # Client disconnected OR share expired -> cancel upstream stream immediately!
                proxy_task.cancel()
                try:
                    await proxy_task
                except (asyncio.CancelledError, Exception):
                    pass
                if started and not disconnected.is_set():
                    try:
                        await send({"type": "http.response.body", "body": b"", "more_body": False})
                    except Exception:
                        pass
                elif not started and not disconnected.is_set():
                    await send({"type": "http.response.start", "status": 404, "headers": [
                        (b"content-type", b"text/plain"), (b"cache-control", b"no-store"), (b"x-mojoui-wait", b"gone"),
                    ]})
                    await send({"type": "http.response.body", "body": b"gone This share link has expired."})
        except Exception:
            if not started:
                await send({"type": "http.response.start", "status": 502, "headers": [
                    (b"content-type", b"application/json"), (b"cache-control", b"no-store"),
                ]})
                await send({"type": "http.response.body", "body": b'{"error":"share proxy error"}'})
            else:
                try:
                    await send({"type": "http.response.body", "body": b"", "more_body": False})
                except Exception:
                    pass
        finally:
            for t in (disc_task, exp_task, proxy_task):
                if t is not None and not t.done():
                    t.cancel()
                    try:
                        await t
                    except (asyncio.CancelledError, Exception):
                        pass
