"""Who may use the web host from another device (goal 72 M5, docs/web-audio.md).

The web host binds this machine's loopback, so on its own only this machine can reach it. A tablet reaches it through a
reverse proxy on the same machine (`tailscale serve`: https://<machine>.<tailnet>.ts.net:<port> -> http://127.0.0.1:<port>),
which makes every caller look local. So a request from anything but "this machine's loopback, with no proxy in between" must
carry the pairing key, and every request, local or not, must name an allowed host and come from the page's own origin:

  * Host: one of this machine's names (localhost, 127.0.0.1, [::1], its host name, its addresses) or one added with
    $MOJOUI_EXTRA_HOSTS (comma separated: the tailnet name). Anything else is refused (DNS rebinding, a stray proxy).
  * Origin (when the browser sends one): the same as Host. A page on another site can't use the host from a visitor's browser.
  * Key: the first visit is https://<name>/?k=<key>; the host sets a cookie (HttpOnly, SameSite=Strict, Secure over https) and
    redirects to the same address without the key, so it isn't left in the address bar. Pages, events and the audio socket
    all carry the cookie.

The key is made once and kept in the user's state folder with mode 0600 ($MOJOUI_PAIR_KEY_FILE, else
$XDG_STATE_HOME/mojoui/pair-key); `python web.py --pair-key` prints it (scripts/tablet.sh does). Not used by the public copy
(MOJOUI_PUBLIC=1), which has its own rules.
"""

import hashlib
import hmac
import ipaddress
import json
import os
import secrets
import socket
import subprocess
import threading
import time
from pathlib import Path
from urllib.parse import parse_qsl, urlencode, urlsplit

COOKIE = "mojoui_pair"
SERVER_COOKIE = "omx_session"
LOOPBACK_PEERS = {"127.0.0.1", "::1"}
PROXY_HEADERS = (b"x-forwarded-for", b"x-forwarded-host", b"x-forwarded-proto", b"x-forwarded-port", b"forwarded", b"x-real-ip",
                 b"x-original-host", b"tailscale-user-login", b"tailscale-user-name")
SESSION_PREFIXES = (
    "/e/", "/frame/", "/push/", "/wait/", "/pending/", "/save/", "/download/",
    "/upload/", "/dropfile/", "/bye/", "/resize/", "/appearance/", "/rects/",
    "/describe/", "/spot/", "/img/", "/rows/", "/w/", "/reply/", "/answer/",
    "/jslog/", "/api/open/", "/canvas-ws/",
)
# Routes reachable by an active, validated anonymous share session (`sh_*`) proxied to the isolated MOJOUI_PUBLIC=1 worker.
# Explicitly excludes all `/api/*` routes.
SHARE_SESSION_PREFIXES = (
    "/e/", "/frame/", "/push/", "/wait/", "/pending/", "/save/", "/download/",
    "/upload/", "/dropfile/", "/bye/", "/resize/", "/appearance/", "/rects/",
    "/describe/", "/spot/", "/img/", "/rows/", "/w/", "/reply/", "/answer/",
    "/jslog/", "/canvas-ws/",
)


def key_file():
    override = os.environ.get("MOJOUI_PAIR_KEY_FILE")
    if override:
        return Path(override)
    state = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return Path(state) / "mojoui" / "pair-key"


def pair_key():
    """The pairing key: made once (url-safe, 24 characters), kept at mode 0600."""
    path = key_file()
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)  # (never readable by anyone else, not even for a moment)
        try:
            os.write(fd, secrets.token_urlsafe(18).encode())
        finally:
            os.close(fd)
    return path.read_text().strip()


def allowed_hosts():
    """The names a browser may use to reach this host (re-read now and then: an address can change)."""
    me = socket.gethostname().lower()
    names = {"localhost", "127.0.0.1", "[::1]", "0.0.0.0", me, f"{me}.local"}
    try:
        out = subprocess.run(["ip", "-o", "addr", "show", "up"], capture_output=True, text=True, timeout=2).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) > 3 and parts[2] in ("inet", "inet6"):
                addr = parts[3].split("/")[0].lower()
                names.add(f"[{addr}]" if parts[2] == "inet6" else addr)
    except (OSError, subprocess.SubprocessError):
        pass
    extra = {h.strip().lower() for h in os.environ.get("MOJOUI_EXTRA_HOSTS", "").split(",") if h.strip()}
    space_host = os.environ.get("SPACE_HOST", "").strip().lower()
    if space_host:
        extra.add(space_host)
    return names | extra


def host_name(host):
    """A Host header without its port."""
    host = host.lower()
    return host.split("]")[0] + "]" if host.startswith("[") else host.rsplit(":", 1)[0] if ":" in host else host


def admit(origin, host, peer, key_given, key, hosts, forwarded=False):
    """Whether this request may go on. `hosts`: the allowed names; `forwarded`: a proxy's headers are on it, so the peer is
    the proxy, not the caller."""
    if host_name(host) not in hosts:
        return False
    if origin and (origin == "null" or urlsplit(origin).netloc.lower() != host.lower()):
        return False  # ("null" is a sandboxed iframe or a file:// page: a foreign page, never ours)
    local = peer in LOOPBACK_PEERS and not forwarded
    if local:
        return True
    return bool(key_given) and hmac.compare_digest(key_given.encode(), key.encode())


def _cookies(raw):
    out = {}
    for part in raw.split(";"):
        name, _, value = part.strip().partition("=")
        if name:
            out[name] = value
    return out


class Pairing:
    """ASGI middleware: refuses (403, or a closed socket) what admit() refuses; a first visit with ?k= sets the cookie and
    redirects to the address without it."""

    def __init__(self, app, hosts=allowed_hosts, key=None):
        self.app = app
        self.hosts = hosts
        self.key = key or pair_key()
        self._cache = (0.0, set())

    def _hosts(self):
        t, names = self._cache
        if time.monotonic() - t > 5:
            names = self.hosts()
            self._cache = (time.monotonic(), names)
        return names

    async def __call__(self, scope, receive, send):
        if scope["type"] not in ("http", "websocket"):
            return await self.app(scope, receive, send)
        headers = {k: v for k, v in scope["headers"]}
        host = headers.get(b"host", b"").decode("latin-1")
        origin = headers.get(b"origin", b"").decode("latin-1")
        peer = (scope.get("client") or ("", 0))[0]
        forwarded = any(h in headers for h in PROXY_HEADERS) or os.environ.get("MOJOUI_BEHIND_PROXY") == "1"
        query = dict(parse_qsl(scope.get("query_string", b"").decode("latin-1")))
        given = query.get("k") or _cookies(headers.get(b"cookie", b"").decode("latin-1")).get(COOKIE, "")
        if not admit(origin, host, peer, given, self.key, self._hosts(), forwarded):
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            body = b"pair this device: open the address with its ?k= key"
            await send({"type": "http.response.start", "status": 403, "headers": [(b"content-type", b"text/plain"), (b"cache-control", b"no-store")]})
            return await send({"type": "http.response.body", "body": body})
        if scope["type"] == "http" and scope["method"] == "GET" and query.get("k") and hmac.compare_digest(query["k"].encode(), self.key.encode()):
            https = headers.get(b"x-forwarded-proto", b"").decode() == "https" or scope.get("scheme") == "https"
            rest = urlencode([(k, v) for k, v in parse_qsl(scope.get("query_string", b"").decode("latin-1")) if k != "k"])
            where = "/" + scope["path"].lstrip("//\\") + ("?" + rest if rest else "")
            cookie = f"{COOKIE}={self.key}; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000" + ("; Secure" if https else "")
            await send({"type": "http.response.start", "status": 303,
                        "headers": [(b"location", where.encode()), (b"set-cookie", cookie.encode()), (b"cache-control", b"no-store")]})
            return await send({"type": "http.response.body", "body": b""})
        await self.app(scope, receive, send)


# ------------------------------------------------ Server Mode Auth (S-003, Risk: high)


def server_key_file():
    override = os.environ.get("OMX_ACCESS_KEY_FILE")
    if override:
        return Path(override)
    state = os.environ.get("OMX_STATE_DIR") or (os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state"))
    return Path(state) / "mojoui" / "server-access-key"


def server_key():
    """Return (access_key, created_now). Uses OMX_ACCESS_KEY env var if set (min 24 chars); else generates a 256-bit
    key at mode 0600 (and refuses any existing key file readable by group/other)."""
    env_key = os.environ.get("OMX_ACCESS_KEY", "").strip()
    if env_key:
        if len(env_key) < 24:
            raise SystemExit("omxplorer server: OMX_ACCESS_KEY must be at least 24 characters long")
        return env_key, False
    path = server_key_file()
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        key = secrets.token_urlsafe(32)
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            pass
        else:
            try:
                os.write(fd, (key + "\n").encode())
            finally:
                os.close(fd)
            return key, True
    st = path.stat()
    if st.st_mode & 0o077:
        raise SystemExit(f"omxplorer server: key file {path} is readable by group/other (mode {oct(st.st_mode & 0o777)}); run chmod 600")
    key = path.read_text().strip()
    if len(key) < 24:
        raise SystemExit(f"omxplorer server: key in {path} is shorter than 24 characters")
    return key, False


def _extract_sid(path):
    for prefix in SESSION_PREFIXES:
        if path.startswith(prefix):
            rest = path[len(prefix):]
            return rest.split("/", 1)[0]
    return ""


def _extract_share_sid(path):
    for prefix in SHARE_SESSION_PREFIXES:
        if path.startswith(prefix):
            rest = path[len(prefix):]
            return rest.split("/", 1)[0]
    return ""


class LoginRateLimiter:
    """Fixed-window per-IP failure counter for login and Bearer auth attempts."""

    def __init__(self, max_fails=10, window_s=60.0):
        self.max_fails = max_fails
        self.window_s = window_s
        self._lock = threading.Lock()
        self._buckets = {}  # ip -> (window_start, fail_count)

    def blocked(self, ip):
        now = time.monotonic()
        with self._lock:
            entry = self._buckets.get(ip)
            if not entry:
                return 0
            start, count = entry
            if now - start >= self.window_s:
                del self._buckets[ip]
                return 0
            if count >= self.max_fails:
                return max(1, int(self.window_s - (now - start)) + 1)
            return 0

    def attempt(self, ip, ok):
        """Atomic check-and-record under lock: returns retry_after (>0) if blocked, 0 if allowed (recording failure if not ok)."""
        now = time.monotonic()
        with self._lock:
            entry = self._buckets.get(ip)
            if entry:
                start, count = entry
                if now - start >= self.window_s:
                    del self._buckets[ip]
                    entry = None
                elif count >= self.max_fails:
                    return max(1, int(self.window_s - (now - start)) + 1)
            if not ok:
                if len(self._buckets) > 4096:
                    cutoff = now - self.window_s
                    self._buckets = {k: v for k, v in self._buckets.items() if v[0] >= cutoff}
                if not entry:
                    self._buckets[ip] = (now, 1)
                else:
                    self._buckets[ip] = (entry[0], entry[1] + 1)
            return 0


class SessionStore:
    """Server-side opaque session token store for authenticated team members."""

    def __init__(self, ttl_s=86400.0, max_sessions=4096):
        self.ttl_s = ttl_s
        self.max_sessions = max_sessions
        self._lock = threading.Lock()
        self._tokens = {}  # token -> (auth_id, expires_at)

    def create(self):
        now = time.monotonic()
        token = secrets.token_urlsafe(32)
        auth_id = hashlib.sha256(token.encode()).hexdigest()[:16]
        with self._lock:
            if len(self._tokens) >= self.max_sessions:
                self._tokens = {k: v for k, v in self._tokens.items() if v[1] > now}
            if len(self._tokens) >= self.max_sessions:
                oldest = next(iter(self._tokens))
                del self._tokens[oldest]
            self._tokens[token] = (auth_id, now + self.ttl_s)
        return token, auth_id

    def validate(self, token):
        if not token:
            return None
        now = time.monotonic()
        with self._lock:
            entry = self._tokens.get(token)
            if not entry:
                return None
            auth_id, exp = entry
            if now >= exp:
                del self._tokens[token]
                return None
            return auth_id

    def revoke(self, token):
        if not token:
            return None
        with self._lock:
            entry = self._tokens.pop(token, None)
            return entry[0] if entry else None


LOGIN_HTML = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>omxplorer Server — Sign in</title>
<style>
  body{margin:0;min-height:100vh;display:grid;place-items:center;background:#111113;color:#f4f4f5;font:14px/1.5 system-ui,-apple-system,sans-serif}
  .card{width:min(380px,90vw);padding:28px;border-radius:14px;background:#1a1a1f;border:1px solid #2b2b33;box-shadow:0 12px 32px rgba(0,0,0,.4)}
  h1{margin:0 0 6px;font-size:19px;font-weight:600}
  p{margin:0 0 18px;color:#a1a1aa;font-size:13px}
  label{display:block;font-size:12px;color:#d4d4d8;margin-bottom:6px}
  input{width:100%;box-sizing:border-box;padding:10px 12px;border-radius:8px;border:1px solid #3f3f46;background:#111113;color:#f4f4f5;font-size:14px}
  input:focus{outline:2px solid #f59e0b;border-color:#f59e0b}
  button{margin-top:14px;width:100%;padding:10px 14px;border:0;border-radius:8px;background:#f59e0b;color:#111113;font-weight:600;font-size:14px;cursor:pointer}
  button:hover{filter:brightness(1.06)}
  .err{margin:0 0 12px;padding:8px 10px;border-radius:8px;background:#3b1a1a;color:#fca5a5;font-size:13px}
</style></head><body><div class="card">
<h1>omxplorer Server</h1>
<p>Enter your team access key to open investigations and data on this server.</p>
__ERR__
<form method="post" action="/login">
  <label for="key">Access key</label>
  <input id="key" name="key" type="password" autocomplete="current-password" required autofocus>
  <button type="submit">Sign in</button>
</form></div></body></html>"""


def _render_login(error=""):
    err_html = f'<div class="err">{error}</div>' if error else ""
    return LOGIN_HTML.replace("__ERR__", err_html).encode("utf-8")


class ServerAuth:
    """ASGI middleware for OMX_SERVER=1 team mode:
    - No loopback exemption (every team caller must authenticate via opaque session cookie or Bearer access key)
    - Never accepts keys in URL query strings
    - Fixed-window per-IP rate limiting on auth failures
    - Host and Origin/CSRF validation on HTTP and WebSocket routes
    - Binds every team session `sid` to its authenticated `auth_id`; `/logout` revokes & evicts live tabs
    """

    def __init__(self, app, hosts=allowed_hosts, key=None, owner_of=None, on_logout=None,
                 valid_share_token=None, valid_share_sid=None):
        self.app = app
        self.hosts = hosts
        if key is not None:
            self.key = key
        else:
            self.key, _ = server_key()
        self.owner_of = owner_of  # callable(sid) -> auth_id or None
        self.on_logout = on_logout  # callable(auth_id) -> None
        self.valid_share_token = valid_share_token  # callable(token) -> share dict or None
        self.valid_share_sid = valid_share_sid  # callable(sid) -> bool
        self.sessions = SessionStore()
        self.limiter = LoginRateLimiter(
            max_fails=int(os.environ.get("OMX_LOGIN_MAX_FAILS", "10")),
            window_s=float(os.environ.get("OMX_LOGIN_WINDOW_S", "60")),
        )
        self.share_limiter = LoginRateLimiter(
            max_fails=int(os.environ.get("OMX_SHARE_MAX_FAILS", "30")),
            window_s=float(os.environ.get("OMX_SHARE_WINDOW_S", "60")),
        )
        self._cache = (0.0, set())

    def _hosts(self):
        t, names = self._cache
        if time.monotonic() - t > 5:
            names = self.hosts()
            self._cache = (time.monotonic(), names)
        return names

    def _client_ip(self, scope, headers):
        peer = (scope.get("client") or ("", 0))[0]
        if os.environ.get("MOJOUI_BEHIND_PROXY") == "1":
            rip = headers.get(b"x-real-ip", b"").decode("latin-1").strip()
            if rip:
                try:
                    return str(ipaddress.ip_address(rip))
                except ValueError:
                    return peer
        return peer

    def _is_https(self, scope, headers):
        if scope.get("scheme") == "https":
            return True
        if os.environ.get("MOJOUI_BEHIND_PROXY") == "1":
            return headers.get(b"x-forwarded-proto", b"").decode("latin-1").lower() == "https"
        return False

    def _host_origin_ok(self, host, origin, method, sec_fetch_site, scope_type):
        if os.environ.get("MOJOUI_ALLOW_ANY_HOST") != "1":
            if not host or host_name(host) not in self._hosts():
                return False
        if origin:
            if origin == "null" or urlsplit(origin).netloc.lower() != host.lower():
                return False
        if scope_type == "websocket" or method in ("POST", "PUT", "PATCH", "DELETE"):
            if sec_fetch_site == "cross-site":
                return False
        return True

    async def _send_html(self, send, status, body, extra_headers=()):
        hdrs = [
            (b"content-type", b"text/html; charset=utf-8"),
            (b"cache-control", b"no-store"),
            (b"content-security-policy", b"default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'"),
            (b"x-content-type-options", b"nosniff"),
            (b"x-frame-options", b"DENY"),
        ] + list(extra_headers)
        await send({"type": "http.response.start", "status": status, "headers": hdrs})
        await send({"type": "http.response.body", "body": body})

    async def _send_json(self, send, status, obj, extra_headers=()):
        body = json.dumps(obj).encode("utf-8")
        hdrs = [
            (b"content-type", b"application/json"),
            (b"cache-control", b"no-store"),
            (b"x-content-type-options", b"nosniff"),
        ] + list(extra_headers)
        await send({"type": "http.response.start", "status": status, "headers": hdrs})
        await send({"type": "http.response.body", "body": body})

    async def _read_body(self, receive, limit=8192, timeout_s=5.0):
        import anyio
        buf = bytearray()
        try:
            with anyio.fail_after(timeout_s):
                while True:
                    msg = await receive()
                    if msg["type"] == "http.request":
                        chunk = msg.get("body", b"")
                        if len(buf) + len(chunk) > limit:
                            return None
                        buf.extend(chunk)
                        if not msg.get("more_body"):
                            break
                    elif msg["type"] == "http.disconnect":
                        break
        except TimeoutError:
            return None
        return bytes(buf)

    async def __call__(self, scope, receive, send):
        if scope["type"] not in ("http", "websocket"):
            return await self.app(scope, receive, send)
        headers = {k.lower(): v for k, v in scope.get("headers", [])}
        host = headers.get(b"host", b"").decode("latin-1")
        origin = headers.get(b"origin", b"").decode("latin-1")
        sec_fetch_site = headers.get(b"sec-fetch-site", b"").decode("latin-1").lower()
        method = scope.get("method", "GET")
        path = scope.get("path", "/")

        if not self._host_origin_ok(host, origin, method, sec_fetch_site, scope["type"]):
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            return await self._send_json(send, 403, {"error": "forbidden host or origin"})

        # Static assets & favicon are public; /health passes through with omx_authenticated flag
        sid = _extract_sid(path)
        if path == "/favicon.ico" or path.startswith("/static/"):
            return await self.app(scope, receive, send)

        ip = self._client_ip(scope, headers)
        https = self._is_https(scope, headers)
        cookies = _cookies(headers.get(b"cookie", b"").decode("latin-1"))
        cookie_tok = cookies.get(SERVER_COOKIE, "")

        if path == "/health":
            authed = bool(self.sessions.validate(cookie_tok))
            if not authed:
                auth_hdr = headers.get(b"authorization", b"").decode("latin-1").strip()
                if auth_hdr.lower().startswith("bearer "):
                    bval = auth_hdr[7:].strip()
                    authed = bool(bval) and hmac.compare_digest(bval.encode("utf-8", "replace"), self.key.encode("utf-8"))
            scope["omx_authenticated"] = authed
            return await self.app(scope, receive, send)

        # Anonymous share routes (/s/{token} and active sh_* sessions): strictly parsed before reaching app or worker
        if self.valid_share_token is not None or self.valid_share_sid is not None:
            import shares as _shares
            skind, sident, _ = _shares.parse_share_route(scope)
            if skind == "invalid":
                if scope["type"] == "websocket":
                    return await send({"type": "websocket.close", "code": 1008})
                if path.startswith("/s/"):
                    retry = self.share_limiter.attempt(ip, False)
                    if retry:
                        return await self._send_json(send, 429, {"error": "too many requests"}, [(b"retry-after", str(retry).encode())])
                if sident == "method_not_allowed":
                    return await self._send_json(send, 405, {"error": "method not allowed"})
                return await self._send_json(send, 404, {"error": "not found"})
            if skind == "token" and self.valid_share_token is not None:
                retry = self.share_limiter.blocked(ip)
                if retry:
                    return await self._send_json(send, 429, {"error": "too many requests"}, [(b"retry-after", str(retry).encode())])
                share = self.valid_share_token(sident)
                if share is None:
                    retry = self.share_limiter.attempt(ip, False)
                    if retry:
                        return await self._send_json(send, 429, {"error": "too many requests"}, [(b"retry-after", str(retry).encode())])
                    return await self._send_json(send, 404, {"error": "share not found"})
                self.share_limiter.attempt(ip, True)
                scope["omx_share"] = share
                scope["omx_share_id"] = share["id"]
                scope["omx_share_expires"] = share.get("expires_at")
                scope["omx_client_ip"] = ip
                return await self.app(scope, receive, send)
            if skind == "session" and self.valid_share_sid is not None:
                info = self.valid_share_sid(sident)
                if not info:
                    if scope["type"] == "websocket":
                        return await send({"type": "websocket.close", "code": 1008})
                    if path.startswith("/wait/"):
                        await send({"type": "http.response.start", "status": 404, "headers": [
                            (b"content-type", b"text/plain"), (b"cache-control", b"no-store"), (b"x-mojoui-wait", b"gone"),
                        ]})
                        return await send({"type": "http.response.body", "body": b"gone This share link has ended or was revoked."})
                    return await self._send_json(send, 404, {"error": "share session not found"}, [(b"x-mojoui-gone", b"1")])
                share_id, exp = info if isinstance(info, tuple) else (str(info), None)
                scope["omx_share_sid"] = sident
                scope["omx_share_id"] = share_id
                scope["omx_share_expires"] = exp
                scope["omx_client_ip"] = ip
                return await self.app(scope, receive, send)

        # Handle /login (atomic post-read rate limit prevents concurrent brute-force bypass)
        if scope["type"] == "http" and path == "/login":
            if method == "GET":
                return await self._send_html(send, 200, _render_login())
            if method == "POST":
                retry = self.limiter.blocked(ip)
                if retry:
                    return await self._send_html(
                        send, 429, _render_login(f"Too many attempts. Try again in {retry} s."),
                        [(b"retry-after", str(retry).encode())],
                    )
                raw = await self._read_body(receive)
                if raw is None:
                    return await self._send_json(send, 413, {"error": "request too large or timed out"})
                ctype = headers.get(b"content-type", b"").decode("latin-1").lower()
                wants_json = "application/json" in ctype or "application/json" in headers.get(b"accept", b"").decode("latin-1").lower()
                given = ""
                if "application/json" in ctype:
                    try:
                        parsed = json.loads(raw.decode("utf-8"))
                        if not isinstance(parsed, dict):
                            return await self._send_json(send, 400, {"error": "expected json object"})
                        val = parsed.get("key", "")
                        if not isinstance(val, str):
                            return await self._send_json(send, 400, {"error": "invalid key"})
                        given = val.strip()
                    except Exception:
                        return await self._send_json(send, 400, {"error": "invalid json"})
                else:
                    given = dict(parse_qsl(raw.decode("latin-1"))).get("key", "").strip()
                try:
                    given_bytes = given.encode("utf-8")
                except UnicodeEncodeError:
                    return await self._send_json(send, 400, {"error": "invalid encoding"})
                ok = bool(given) and hmac.compare_digest(given_bytes, self.key.encode("utf-8"))
                retry = self.limiter.attempt(ip, ok)
                if retry:
                    if wants_json:
                        return await self._send_json(send, 429, {"error": "too many failed attempts"}, [(b"retry-after", str(retry).encode())])
                    return await self._send_html(
                        send, 429, _render_login(f"Too many attempts. Try again in {retry} s."),
                        [(b"retry-after", str(retry).encode())],
                    )
                if not ok:
                    if wants_json:
                        return await self._send_json(send, 401, {"error": "invalid access key"})
                    return await self._send_html(send, 401, _render_login("Invalid access key."))
                tok, auth_id = self.sessions.create()
                cookie = f"{SERVER_COOKIE}={tok}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400" + ("; Secure" if https else "")
                if wants_json:
                    return await self._send_json(send, 200, {"ok": True, "auth_id": auth_id}, [(b"set-cookie", cookie.encode())])
                await send({"type": "http.response.start", "status": 303, "headers": [
                    (b"location", b"/"),
                    (b"set-cookie", cookie.encode()),
                    (b"cache-control", b"no-store"),
                ]})
                return await send({"type": "http.response.body", "body": b""})
            return await self._send_json(send, 405, {"error": "method not allowed"})

        # Authenticate via cookie or Authorization: Bearer
        auth_id = self.sessions.validate(cookie_tok)
        via_bearer = False
        if not auth_id:
            auth_hdr = headers.get(b"authorization", b"").decode("latin-1").strip()
            if auth_hdr.lower().startswith("bearer "):
                bearer = auth_hdr[7:].strip()
                try:
                    b_bytes = bearer.encode("utf-8")
                except UnicodeEncodeError:
                    return await self._send_json(send, 400, {"error": "invalid encoding"})
                ok = bool(bearer) and hmac.compare_digest(b_bytes, self.key.encode("utf-8"))
                retry = self.limiter.attempt(ip, ok)
                if retry:
                    return await self._send_json(send, 429, {"error": "too many failed attempts"}, [(b"retry-after", str(retry).encode())])
                if ok:
                    auth_id = "bearer:" + hashlib.sha256(self.key.encode("utf-8")).hexdigest()[:12]
                    via_bearer = True
                else:
                    return await self._send_json(send, 401, {"error": "invalid access key"})

        if not auth_id:
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            accept = headers.get(b"accept", b"").decode("latin-1").lower()
            is_nav = method == "GET" and path == "/" and ("text/html" in accept or headers.get(b"sec-fetch-mode", b"").decode("latin-1") == "navigate")
            if is_nav:
                await send({"type": "http.response.start", "status": 303, "headers": [(b"location", b"/login"), (b"cache-control", b"no-store")]})
                return await send({"type": "http.response.body", "body": b""})
            return await self._send_json(send, 401, {"error": "authentication required"})

        # CSRF defense for cookie-authenticated mutating requests: require matching Origin OR Sec-Fetch-Site: same-origin
        if not via_bearer and scope["type"] == "http" and method in ("POST", "PUT", "PATCH", "DELETE"):
            if not origin and sec_fetch_site != "same-origin":
                return await self._send_json(send, 403, {"error": "missing origin header"})

        # Handle /logout (cookie sessions revoke & evict their own tabs; stateless Bearer logout is a no-op)
        if scope["type"] == "http" and path == "/logout" and method == "POST":
            if not via_bearer:
                revoked_id = self.sessions.revoke(cookie_tok) or auth_id
                if self.on_logout and revoked_id:
                    self.on_logout(revoked_id)
            clear_cookie = f"{SERVER_COOKIE}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0" + ("; Secure" if https else "")
            if "application/json" in headers.get(b"accept", b"").decode("latin-1").lower():
                return await self._send_json(send, 200, {"ok": True}, [(b"set-cookie", clear_cookie.encode())])
            await send({"type": "http.response.start", "status": 303, "headers": [
                (b"location", b"/login"),
                (b"set-cookie", clear_cookie.encode()),
                (b"cache-control", b"no-store"),
            ]})
            return await send({"type": "http.response.body", "body": b""})

        # Enforce sid ownership (fail closed: an existing session with empty or mismatched auth_id is refused)
        if sid and self.owner_of is not None:
            owner = self.owner_of(sid)
            if owner is not None and (not owner or not hmac.compare_digest(owner.encode("utf-8"), auth_id.encode("utf-8"))):
                if scope["type"] == "websocket":
                    return await send({"type": "websocket.close", "code": 1008})
                return await self._send_json(send, 403, {"error": "session belongs to another login"})

        scope["omx_auth_id"] = auth_id
        scope["omx_authenticated"] = True
        await self.app(scope, receive, send)
