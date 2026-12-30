# mojoui.http_socket: the plain HTTP/1.1 transport (D-310, D-320): libc sockets, IPv4, http:// only, one request per
# connection (Connection: close), bodies by Content-Length, chunked, or to the end. Blocking calls with one deadline for
# the whole request (non-blocking socket + poll), made on a worker thread (mojoui.effects), never on the UI thread.
# Linux (glibc, Android's bionic) and Apple (macOS, iOS) differ in a few numbers and struct layouts, kept here.

from std.atomic import Atomic
from std.ffi import external_call, c_int, get_errno, ErrNo
from std.memory import Pointer, stack_allocation
from std.memory.alloc import unsafe_alloc
from std.sys import CompilationTarget, is_defined
from std.os import getenv
from mojoui.http import Request, Response, Transport, Url, TLS_NEEDED, request_problem, has_control, Sink, SseReader, Piece, utf8_whole, utf8_lossy, MAX_STREAM_CHUNK
from mojoui.clock import now_ns
from mojoui.shared import get_shared, cas_shared
from mojoui import libc

comptime APPLE = not (CompilationTarget.is_linux() or is_defined["MOJOUI_ANDROID"]())  # (BSD sockets: sin_len, other constants)
comptime AF_INET = 2
comptime SOCK_STREAM = 1
comptime IPPROTO_TCP = 6
comptime TCP_NODELAY = 1
comptime TCP_QUICKACK = 12  # Linux: ACK immediately instead of waiting 40 ms for delayed-ACK on split header/body keep-alive replies
comptime F_GETFL = 3
comptime F_SETFL = 4
comptime O_NONBLOCK = 4 if APPLE else 2048
comptime SOL_SOCKET = 0xFFFF if APPLE else 1
comptime SO_ERROR = 0x1007 if APPLE else 4
comptime SO_NOSIGPIPE = 0x1022  # (Apple: a write to a closed socket returns EPIPE instead of killing the app)
comptime MSG_NOSIGNAL = 0 if APPLE else 0x4000  # (Linux: the same, per call)
comptime EINTR = 4
comptime EAGAIN = 35 if APPLE else 11
comptime EINPROGRESS = 36 if APPLE else 115
comptime ECONNREFUSED = 61 if APPLE else 111
comptime POLLIN = 1
comptime POLLOUT = 4
comptime POLLERR = 8
comptime POLLHUP = 16
comptime MAX_BODY = 256 * 1024 * 1024
comptime CHUNK = 65536

comptime SLOT_HTTP_POOL = 255  # mojoui.shared slot: HTTP/1.1 keep-alive socket pool
comptime _POOL_CAP = 16
comptime _POOL_IDLE_NS = 30_000_000_000  # 30 s idle expiry
comptime _POOL_WORDS = 1 + _POOL_CAP * 4  # [lock, (addr, port, fd, ts_ns) * _POOL_CAP]
comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]


def _pword(base: Int, k: Int) -> _P:
    return _P(unsafe_from_address=base + 8 * k)


def _conn_pool() -> Int:
    var have = get_shared(SLOT_HTTP_POOL)
    if have != 0:
        return have
    var mem = unsafe_alloc[Int64](_POOL_WORDS)
    var addr = Int(mem)
    _A.store(_pword(addr, 0), 0)
    for i in range(_POOL_CAP):
        _A.store(_pword(addr, 1 + 4 * i), 0)
        _A.store(_pword(addr, 1 + 4 * i + 1), 0)
        _A.store(_pword(addr, 1 + 4 * i + 2), -1)
        _A.store(_pword(addr, 1 + 4 * i + 3), 0)
    if cas_shared(SLOT_HTTP_POOL, 0, addr):
        return addr
    mem.unsafe_free()
    return get_shared(SLOT_HTTP_POOL)


def _pool_lock(base: Int):
    var p = _pword(base, 0)
    var spins = 0
    while True:
        var exp = Int64(0)
        if _A.compare_exchange(p, exp, Int64(1)):
            return
        spins += 1
        if spins >= 64:
            _ = libc.usleep(1)
            spins = 0


def _pool_unlock(base: Int):
    _A.store(_pword(base, 0), 0)


def _socket_clean(fd: Int) -> Bool:
    """True when an idle keep-alive socket has no pending EOF, error, hangup, or unexpected bytes."""
    var pfd = stack_allocation[8, UInt8]()
    Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=Int(pfd))[] = c_int(fd)
    Pointer[Int16, MutUntrackedOrigin](unsafe_from_address=Int(pfd) + 4)[] = Int16(POLLIN | POLLERR | POLLHUP)
    Pointer[Int16, MutUntrackedOrigin](unsafe_from_address=Int(pfd) + 6)[] = Int16(0)
    var n = libc.poll(Int(pfd), 1, 0)
    return n == 0


def _pool_take(addr: UInt32, port: Int) -> Int:
    """Checks out a live keep-alive socket for (addr, port), or -1 if none is available."""
    var base = _conn_pool()
    while True:
        var now = now_ns()
        var stale = List[Int]()
        var found = -1
        _pool_lock(base)
        for i in range(_POOL_CAP):
            var off = 1 + 4 * i
            var fd = Int(_A.load(_pword(base, off + 2)))
            if fd < 0:
                continue
            var ts = Int(_A.load(_pword(base, off + 3)))
            if now - ts > _POOL_IDLE_NS:
                _A.store(_pword(base, off + 2), -1)
                stale.append(fd)
                continue
            if found < 0 and Int(_A.load(_pword(base, off))) == Int(addr) and Int(_A.load(_pword(base, off + 1))) == port:
                _A.store(_pword(base, off + 2), -1)
                found = fd
        _pool_unlock(base)
        for sfd in stale:
            _ = libc.close(sfd)
        if found < 0:
            return -1
        if _socket_clean(found):
            return found
        _ = libc.close(found)


def _pool_put(addr: UInt32, port: Int, fd: Int):
    """Returns a clean keep-alive socket to the pool (evicting the oldest if full)."""
    if not _socket_clean(fd):
        _ = libc.close(fd)
        return
    var base = _conn_pool()
    var now = now_ns()
    var evict_fd = -1
    _pool_lock(base)
    var slot = -1
    var oldest_i = 0
    var oldest_ts = Int(0x7FFFFFFFFFFFFFFF)
    for i in range(_POOL_CAP):
        var off = 1 + 4 * i
        var cur = Int(_A.load(_pword(base, off + 2)))
        if cur < 0:
            slot = i
            break
        var ts = Int(_A.load(_pword(base, off + 3)))
        if ts < oldest_ts:
            oldest_ts = ts
            oldest_i = i
    if slot < 0:
        slot = oldest_i
        evict_fd = Int(_A.load(_pword(base, 1 + 4 * slot + 2)))
    var off = 1 + 4 * slot
    _A.store(_pword(base, off), Int64(addr))
    _A.store(_pword(base, off + 1), Int64(port))
    _A.store(_pword(base, off + 2), Int64(fd))
    _A.store(_pword(base, off + 3), Int64(now))
    _pool_unlock(base)
    if evict_fd >= 0:
        _ = libc.close(evict_fd)


def errno() -> Int:
    """The calling thread's errno. Mojo 1.2's get_errno() refuses to compile for iOS and Android ("does not support
    operation: get_errno"), which kept mojoui.http (and every app with HTTP = True) off both phones; there it's read
    through the thread's errno address: bionic's __errno(), Darwin's __error() (Soak Mission × omxcode)."""
    comptime if CompilationTarget.is_linux() and not is_defined["MOJOUI_ANDROID"]():
        return Int(get_errno().value)  # (the standard library's: __errno_location)
    else:
        var f = libc._sym("__errno" if is_defined["MOJOUI_ANDROID"]() else "__error")
        if f == 0:
            return 0
        var at = Pointer(to=f).unsafe_bitcast[def() thin abi("C") -> Int]()[]()
        return Int(Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=at)[])


def why(e: Int) -> String:
    """errno as words (strerror's)."""
    return String(ErrNo(e)).lower()


def ipv4(host: String) raises -> UInt32:
    """The host's IPv4 address, in network order as it sits in memory: a dotted address as is, `localhost` as
    127.0.0.1, any other name through getaddrinfo (on the worker: it may take a while)."""
    var name = String("127.0.0.1") if host == "localhost" else host
    var dst = List[UInt8](length=4, fill=0)
    var c = name.copy()
    if libc.inet_pton(AF_INET, c.copy(), Int(dst.unsafe_ptr())) == 1:
        return UInt32(dst[0]) | (UInt32(dst[1]) << 8) | (UInt32(dst[2]) << 16) | (UInt32(dst[3]) << 24)
    var hints = List[UInt8](length=64, fill=0)  # struct addrinfo, zeroed: ai_family at 4, ai_socktype at 8
    hints[4] = AF_INET
    hints[8] = SOCK_STREAM
    var out = List[Int](length=1, fill=0)  # (a buffer: getaddrinfo writes the list's address into it)
    var rc = libc.getaddrinfo(c.copy(), Int(hints.unsafe_ptr()), Int(out.unsafe_ptr()))
    _ = len(hints)
    var res = out[0]
    if rc != 0 or res == 0:
        raise Error("can't find the host " + host)
    comptime ADDR_AT = 32 if APPLE else 24  # (ai_addr and ai_canonname swap places between Linux and Apple)
    var sa = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=res + ADDR_AT)[]
    var a = Pointer[UInt32, MutUntrackedOrigin](unsafe_from_address=sa + 4)[]
    libc.freeaddrinfo(res)
    return a


def left_ms(deadline: Int) -> Int:
    return max((deadline - now_ns()) // 1_000_000, 0)


def wait_for(fd: c_int, events: Int, deadline: Int) -> Bool:
    """Until the socket is ready for `events` (POLLIN / POLLOUT), or the deadline passes (False)."""
    var pfd = List[UInt8](length=8, fill=0)  # struct pollfd { int fd; short events; short revents; }
    var p = Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=Int(pfd.unsafe_ptr()))
    p[] = fd
    pfd[4] = UInt8(events)
    while True:
        var ms = left_ms(deadline)
        pfd[6] = 0
        pfd[7] = 0
        var n = libc.poll(Int(pfd.unsafe_ptr()), 1, min(ms, 1_000_000))
        if n > 0:
            _ = len(pfd)
            return True
        if n == 0 and ms <= 0:
            return False
        if n < 0 and errno() != EINTR:
            return True  # (the next call reports the error)


def find(buf: List[UInt8], what: String, start: Int = 0) -> Int:
    var w = what.as_bytes()
    var n = len(w)
    for i in range(start, len(buf) - n + 1):
        var ok = True
        for k in range(n):
            if buf[i + k] != w[k]:
                ok = False
                break
        if ok:
            return i
    return -1


def text_of(buf: List[UInt8], a: Int, b: Int) -> String:
    var out = List[UInt8](capacity=max(b - a, 0))
    for i in range(a, b):
        out.append(buf[i])
    try:
        return String(from_utf8=Span(out))
    except:
        return String("")


def dechunk_step(buf: List[UInt8], mut pos: Int, mut body: List[UInt8]) -> Int:
    """Incremental O(N) HTTP/1.1 chunked decoder: parses complete chunks starting at `pos` into `body`, advancing `pos`.
    Returns: 1 = finished (pos is right after the terminating CRLF/trailers), 0 = need more bytes, -1 = bad chunk."""
    while True:
        var eol = find(buf, "\r\n", pos)
        if eol < 0:
            return 0
        var size = 0
        var digits = 0
        for k in range(pos, eol):
            var c = Int(buf[k])
            var d = c - 48 if c >= 48 and c <= 57 else (c - 87 if c >= 97 and c <= 102 else (c - 55 if c >= 65 and c <= 70 else -1))
            if d < 0:
                break  # (a chunk extension: ";name=value")
            size = size * 16 + d
            digits += 1
            if size > MAX_BODY or digits > 8:
                return -1
        if digits == 0:
            return -1
        var data_start = eol + 2
        if size == 0:
            if data_start + 2 <= len(buf) and buf[data_start] == 13 and buf[data_start + 1] == 10:
                pos = data_start + 2
                return 1
            var end_trailers = find(buf, "\r\n\r\n", data_start)
            if end_trailers >= 0:
                pos = end_trailers + 4
                return 1
            return 0
        if data_start + size + 2 > len(buf):
            return 0
        if len(body) + size > MAX_BODY:
            return -1
        body.extend(Span(buf)[data_start : data_start + size])
        pos = data_start + size + 2


def dechunk(buf: List[UInt8], start: Int, mut body: List[UInt8]) -> Bool:
    """A chunked body from `start` into `body`; False while it isn't all there."""
    body.clear()
    var pos = start
    return dechunk_step(buf, pos, body) == 1


struct SocketTransport(Transport):
    @staticmethod
    def send(req: Request) -> Response:
        var url: Url
        try:
            url = Url.parse(req.url)
        except e:
            return Response.failed(String(e))
        if url.scheme == "https":
            return Response.failed(TLS_NEEDED)
        var problem = request_problem(req)
        if problem != "":
            return Response.failed(problem)
        var deadline = now_ns() + max(req.timeout_ms, 1) * 1_000_000
        var where = url.host + ":" + String(url.port)
        var addr: UInt32
        try:
            addr = req.address if req.address != 0 else ipv4(url.host)
        except e:
            return Response.failed(String(e))
        # Only reuse pooled sockets for idempotent methods (safe to retry once if the server silently closed an idle
        # socket mid-flight; non-idempotent POST/PUT/PATCH/DELETE always use a fresh socket so they never fail spuriously).
        var idempotent = req.method == "GET" or req.method == "HEAD" or req.method == "OPTIONS"
        if idempotent:
            var pooled = _pool_take(addr, url.port)
            if pooled >= 0:
                var sent_err = SocketTransport.send_request(c_int(pooled), url, where, req, deadline, True)
                if sent_err == "":
                    var res = SocketTransport.receive_keep(c_int(pooled), where, req, deadline)
                    if res[1]:
                        _pool_put(addr, url.port, pooled)
                        return res[0].copy()
                    _ = libc.close(pooled)
                    if res[0].status == 0 and not res[2] and left_ms(deadline) > 0:
                        pass  # stale keep-alive socket closed before response: fall through to fresh connect
                    else:
                        return res[0].copy()
                else:
                    _ = libc.close(pooled)
                    if left_ms(deadline) <= 0:
                        return Response.failed(sent_err)
        var fd = c_int(libc.socket(AF_INET, SOCK_STREAM, 0))
        if fd < 0:
            return Response.failed("no socket: " + why(errno()))
        var conn_err = SocketTransport.connect_fd(fd, addr, url, where, req, deadline)
        if conn_err != "":
            _ = libc.close(Int(fd))
            return Response.failed(conn_err)
        var send_err = SocketTransport.send_request(fd, url, where, req, deadline, True)
        if send_err != "":
            _ = libc.close(Int(fd))
            return Response.failed(send_err)
        var res = SocketTransport.receive_keep(fd, where, req, deadline)
        if res[1]:
            _pool_put(addr, url.port, Int(fd))
        else:
            _ = libc.close(Int(fd))
        return res[0].copy()

    @staticmethod
    def exchange(fd: c_int, addr: UInt32, url: Url, where: String, req: Request, deadline: Int) -> Response:
        var problem = SocketTransport.open_send(fd, addr, url, where, req, deadline)
        if problem != "":
            return Response.failed(problem)
        return SocketTransport.receive(fd, where, req, deadline)

    @staticmethod
    def connect_fd(fd: c_int, addr: UInt32, url: Url, where: String, req: Request, deadline: Int) -> String:
        """Configures FD_CLOEXEC, non-blocking, and TCP_NODELAY, then connects `fd` to (addr, url.port)."""
        _ = libc.fcntl(Int(fd), 2, 1)  # F_SETFD, FD_CLOEXEC (pooled sockets must not leak to child processes)
        var flags = c_int(libc.fcntl(Int(fd), F_GETFL))
        _ = libc.fcntl(Int(fd), F_SETFL, Int(flags | c_int(O_NONBLOCK)))
        var one = List[c_int](length=1, fill=1)
        _ = libc.setsockopt(Int(fd), IPPROTO_TCP, TCP_NODELAY, Int(one.unsafe_ptr()), 4)
        comptime if APPLE:
            _ = libc.setsockopt(Int(fd), SOL_SOCKET, SO_NOSIGPIPE, Int(one.unsafe_ptr()), 4)
        _ = len(one)
        # connect
        var sa = List[UInt8](length=16, fill=0)  # struct sockaddr_in
        comptime if APPLE:
            sa[0] = 16
            sa[1] = AF_INET
        else:
            sa[0] = AF_INET
        sa[2] = UInt8(url.port >> 8)
        sa[3] = UInt8(url.port & 255)
        Pointer[UInt32, MutUntrackedOrigin](unsafe_from_address=Int(sa.unsafe_ptr()) + 4)[] = addr
        var rc = libc.connect(Int(fd), Int(sa.unsafe_ptr()), 16)
        _ = len(sa)
        if rc != 0:
            var e = errno()
            if e != EINPROGRESS and e != EINTR:
                return SocketTransport.connect_error(e, where)
            if not wait_for(fd, POLLOUT, deadline):
                return "timed out after " + String(req.timeout_ms) + " ms connecting to " + where
            var out = List[c_int](length=2, fill=0)  # SO_ERROR's value, and its size (a buffer: C writes into it)
            out[1] = 4
            _ = libc.getsockopt(Int(fd), SOL_SOCKET, SO_ERROR, Int(out.unsafe_ptr()), Int(out.unsafe_ptr()) + 4)
            var err = Int(out[0])
            if err != 0:
                return SocketTransport.connect_error(err, where)
        return ""

    @staticmethod
    def send_request(fd: c_int, url: Url, where: String, req: Request, deadline: Int, keep_alive: Bool = False) -> String:
        """Formats and sends the HTTP/1.1 request over an already-connected `fd`."""
        var head = req.method + " " + url.target + " HTTP/1.1\r\nHost: " + url.host + ("" if url.port == 80 else ":" + String(url.port))
        head += "\r\nUser-Agent: mojoui\r\nAccept: */*\r\nConnection: " + ("keep-alive\r\n" if keep_alive else "close\r\n")
        for i in range(len(req.names)):
            head += req.names[i] + ": " + req.values[i] + "\r\n"
        for i in range(len(req.env_names)):
            var v = getenv(req.env_vars[i])
            if has_control(v):
                return "$" + req.env_vars[i] + " holds a control character"
            if v.byte_length() > 0:
                head += req.env_names[i] + ": " + v + "\r\n"
        if req.body.byte_length() > 0 or req.method == "POST" or req.method == "PUT" or req.method == "PATCH":
            head += "Content-Length: " + String(req.body.byte_length()) + "\r\n"
        head += "\r\n"
        var out = List[UInt8](capacity=head.byte_length() + req.body.byte_length())
        out.extend(head.as_bytes())
        out.extend(req.body.as_bytes())
        var sent = 0
        while sent < len(out):
            var n = libc.send(Int(fd), Int(out.unsafe_ptr()) + sent, len(out) - sent, MSG_NOSIGNAL)
            if n > 0:
                sent += n
                continue
            var e = errno()
            if n < 0 and (e == EAGAIN or e == EINTR):
                if not wait_for(fd, POLLOUT, deadline):
                    return "timed out after " + String(req.timeout_ms) + " ms sending to " + where
                continue
            return "the connection to " + where + " broke while sending: " + why(e)
        _ = len(out)
        return ""

    @staticmethod
    def open_send(fd: c_int, addr: UInt32, url: Url, where: String, req: Request, deadline: Int) -> String:
        """Connects and sends the request (Connection: close): "" or why not."""
        var err = SocketTransport.connect_fd(fd, addr, url, where, req, deadline)
        if err != "":
            return err
        return SocketTransport.send_request(fd, url, where, req, deadline, False)

    @staticmethod
    def receive(fd: c_int, where: String, req: Request, deadline: Int) -> Response:
        return SocketTransport.receive_keep(fd, where, req, deadline)[0].copy()

    @staticmethod
    def receive_keep(fd: c_int, where: String, req: Request, deadline: Int) -> Tuple[Response, Bool, Bool]:
        """Receives one HTTP response (skipping interim 1xx heads, O(N) incremental chunk decoding).
        Returns (response, socket_reusable, got_any_bytes)."""
        var buf = List[UInt8]()
        var chunk = List[UInt8](length=CHUNK, fill=0)
        var head_start = 0
        var body_at = -1
        var length = -1
        var chunked = False
        var bodyless = req.method == "HEAD"
        var wants_keep = False
        var got_any = False
        var decoded = List[UInt8]()
        var chunk_pos = 0
        var chunk_done = False
        var final_resp = Response()
        while True:
            # Parse any complete header block(s) already in buf (handles 1xx interim heads + pipelined body)
            while body_at < 0:
                var end = find(buf, "\r\n\r\n", head_start)
                if end < 0:
                    break
                var r = Response()
                var http_11: Bool
                try:
                    http_11 = SocketTransport.read_head_ver_from(buf, head_start, end, r)
                except e:
                    return (Response.failed(String(e) + " (from " + where + ")"), False, True)
                var status = r.status
                # RFC 9110 §15.2: skip interim 1xx responses (100 Continue, 103 Early Hints, ...) and read the real
                # final response; never pool after 101 Switching Protocols.
                if status >= 100 and status < 200 and status != 101:
                    head_start = end + 4
                    continue
                body_at = end + 4
                var cl = r.header("content-length")
                chunked = r.header("transfer-encoding").lower().find("chunked").or_else(-1) >= 0
                var conn = r.header("connection").lower()
                wants_keep = (status != 101) and ((http_11 and conn.find("close").or_else(-1) < 0) or (not http_11 and conn.find("keep-alive").or_else(-1) >= 0))
                if cl.byte_length() > 0 and not chunked:
                    try:
                        length = atol(cl.strip())
                    except:
                        return (Response.failed("a bad Content-Length from " + where), False, True)
                if status == 204 or status == 304 or status == 101:
                    bodyless = True
                if chunked:
                    chunk_pos = body_at
                final_resp = r^
                break
            if body_at >= 0:
                if bodyless or (length >= 0 and len(buf) - body_at >= length):
                    break
                if chunked:
                    var st = dechunk_step(buf, chunk_pos, decoded)
                    if st < 0:
                        return (Response.failed("a bad chunked reply from " + where), False, True)
                    if st == 1:
                        chunk_done = True
                        break
            if not wait_for(fd, POLLIN, deadline):
                return (Response.failed("timed out after " + String(req.timeout_ms) + " ms waiting for " + where), False, got_any)
            var n = libc.recv(Int(fd), Int(chunk.unsafe_ptr()), CHUNK, 0)
            comptime if CompilationTarget.is_linux() and not is_defined["MOJOUI_ANDROID"]():
                if n > 0 and body_at < 0:
                    # Only arm TCP_QUICKACK while headers may be split from the body (avoids 40 ms delayed-ACK stall
                    # without a syscall on every body read).
                    var q = stack_allocation[1, c_int]()
                    q[] = 1
                    _ = libc.setsockopt(Int(fd), IPPROTO_TCP, TCP_QUICKACK, Int(q), 4)
            if n < 0:
                var e = errno()
                if e == EAGAIN or e == EINTR:
                    continue
                return (Response.failed("the connection to " + where + " broke: " + why(e)), False, got_any)
            if n == 0:
                break  # the server closed: the end
            got_any = True
            buf.extend(Span(chunk)[:n])
            if len(buf) - head_start > MAX_BODY:
                return (Response.failed("the reply from " + where + " is larger than 256 MB"), False, True)
        _ = len(chunk)
        if body_at < 0:
            return (Response.failed(where + " closed the connection without a reply" if not got_any else "a reply without its headers from " + where), False, got_any)
        if bodyless:
            return (final_resp^, wants_keep and len(buf) == body_at, True)
        if chunked:
            if not chunk_done:
                return (Response.failed("the chunked reply from " + where + " ended early"), False, True)
            final_resp.body = decoded^
            return (final_resp^, wants_keep and chunk_pos == len(buf), True)
        var end = len(buf) if length < 0 else body_at + length
        if end > len(buf):
            return (Response.failed("the reply from " + where + " ended early (" + String(len(buf) - body_at) + " of " + String(length) + " bytes)"), False, True)
        final_resp.body = List[UInt8](capacity=end - body_at)
        final_resp.body.extend(Span(buf)[body_at:end])
        return (final_resp^, wants_keep and length >= 0 and len(buf) == end, True)

    @staticmethod
    def stream(req: Request, mut sink: Sink) -> Response:
        var url: Url
        try:
            url = Url.parse(req.url)
        except e:
            return Response.failed(String(e))
        if url.scheme == "https":
            return Response.failed(TLS_NEEDED)
        var problem = request_problem(req)
        if problem != "":
            return Response.failed(problem)
        var idle = max(req.timeout_ms, 1) * 1_000_000
        var where = url.host + ":" + String(url.port)
        var addr: UInt32
        try:
            addr = req.address if req.address != 0 else ipv4(url.host)
        except e:
            return Response.failed(String(e))
        var fd = c_int(libc.socket(AF_INET, SOCK_STREAM, 0))
        if fd < 0:
            return Response.failed("no socket: " + why(errno()))
        var sent = SocketTransport.open_send(fd, addr, url, where, req, now_ns() + idle)
        var r: Response
        if sent != "":
            r = Response.failed(sent)
        else:
            r = SocketTransport.read_stream(fd, where, req, idle, sink)
        _ = libc.close(Int(fd))
        return r^

    @staticmethod
    def read_stream(fd: c_int, where: String, req: Request, idle: Int, mut sink: Sink) -> Response:
        """Reads the reply as it comes, handing each SSE event (or body piece) to the sink. Waits in 50 ms slices so a
        cancel is seen soon; `idle` is the longest silence allowed."""
        var head = List[UInt8]()
        var raw = List[UInt8]()  # body bytes not yet de-chunked
        var data = List[UInt8]()  # body bytes not yet handed on
        var chunk = List[UInt8](length=CHUNK, fill=0)
        var r = Response()
        var head_done = False
        var chunked = False
        var length = -1
        var got = 0
        var sse = False
        var good = False
        var done = False
        var reader = SseReader()
        var last = now_ns()
        var began = last
        var total = 0  # body bytes so far
        while not done:
            if sink.cancelled():
                return Response.failed("cancelled")
            var now = now_ns()
            if (now - began) // 1_000_000 >= req.stream_max_ms:
                return Response.failed("the stream from " + where + " lasted longer than " + String(req.stream_max_ms) + " ms")
            if now - last >= idle:
                return Response.failed("timed out after " + String(req.timeout_ms) + " ms waiting for the stream from " + where)
            if not wait_for(fd, POLLIN, min(last + idle, now + 50_000_000)):
                continue
            var n = libc.recv(Int(fd), Int(chunk.unsafe_ptr()), CHUNK, 0)
            comptime if CompilationTarget.is_linux() and not is_defined["MOJOUI_ANDROID"]():
                if n > 0 and not head_done:
                    var q = stack_allocation[1, c_int]()
                    q[] = 1
                    _ = libc.setsockopt(Int(fd), IPPROTO_TCP, TCP_QUICKACK, Int(q), 4)
            if n < 0:
                var e = errno()
                if e == EAGAIN or e == EINTR:
                    continue
                return Response.failed("the stream from " + where + " broke: " + why(e))
            if n == 0:
                break  # the server closed
            last = now_ns()
            if head_done:
                total += n
                if total > req.stream_max_bytes:
                    return Response.failed("the stream from " + where + " is larger than " + String(req.stream_max_bytes) + " bytes")
            if not head_done:
                for k in range(n):
                    head.append(chunk[k])
                while True:
                    var end = find(head, "\r\n\r\n", 0)
                    if end < 0:
                        if len(head) > 1 << 20:
                            return Response.failed("a reply head larger than 1 MB from " + where)
                        break
                    r = Response()
                    try:
                        SocketTransport.read_head(head, end, r)
                    except e:
                        return Response.failed(String(e) + " (from " + where + ")")
                    if r.status >= 100 and r.status < 200 and r.status != 101:
                        var rem = List[UInt8](capacity=len(head) - (end + 4))
                        for k in range(end + 4, len(head)):
                            rem.append(head[k])
                        head = rem^
                        continue
                    head_done = True
                    good = r.status >= 200 and r.status < 300
                    chunked = r.header("transfer-encoding").lower().find("chunked").or_else(-1) >= 0
                    sse = r.header("content-type").lower().startswith("text/event-stream")
                    var cl = r.header("content-length")
                    if cl.byte_length() > 0 and not chunked:
                        try:
                            length = atol(cl.strip())
                        except:
                            return Response.failed("a bad Content-Length from " + where)
                    if r.status == 204 or r.status == 304 or r.status == 101 or req.method == "HEAD":
                        return r^
                    for k in range(end + 4, len(head)):
                        raw.append(head[k])
                    break
                if not head_done:
                    continue
            else:
                for k in range(n):
                    raw.append(chunk[k])
            # de-chunk what's whole
            if chunked:
                var i = 0
                while True:
                    var eol = find(raw, "\r\n", i)
                    if eol < 0:
                        break
                    var size = 0
                    var digits = 0
                    for k in range(i, eol):
                        var c = Int(raw[k])
                        var d = c - 48 if c >= 48 and c <= 57 else (c - 87 if c >= 97 and c <= 102 else (c - 55 if c >= 65 and c <= 70 else -1))
                        if d < 0:
                            break
                        digits += 1
                        if digits > 8:  # (no Int overflow, no size that moves backwards)
                            return Response.failed("a bad chunk size (more than 8 hex digits) in the stream from " + where)
                        size = size * 16 + d
                    if digits == 0:
                        return Response.failed("a bad chunk in the stream from " + where)
                    if size > MAX_STREAM_CHUNK:
                        return Response.failed("a chunk larger than " + String(MAX_STREAM_CHUNK) + " bytes in the stream from " + where)
                    if size == 0:
                        done = True
                        i = len(raw)
                        break
                    if eol + 2 + size + 2 > len(raw):
                        break
                    for k in range(eol + 2, eol + 2 + size):
                        data.append(raw[k])
                    i = eol + 2 + size + 2
                var rest = List[UInt8](capacity=len(raw) - i)
                for k in range(i, len(raw)):
                    rest.append(raw[k])
                raw = rest^
            else:
                for b in raw:
                    data.append(b)
                got += len(raw)
                raw.clear()
                if length >= 0 and got >= length:
                    done = True
            # hand on what's whole
            if not good:
                for b in data:
                    r.body.append(b)
                data.clear()
                if len(r.body) > MAX_BODY:
                    return Response.failed("the reply from " + where + " is larger than 256 MB")
            elif sse:
                var events = reader.feed(Span(data))
                data.clear()
                for ref ev in events:
                    sink.push(ev.copy())
                if reader.error != "":
                    return Response.failed("the stream from " + where + " sent " + reader.error)
            else:
                var whole = utf8_whole(data)
                if whole > 0:
                    var part = List[UInt8](capacity=whole)
                    for k in range(whole):
                        part.append(data[k])
                    sink.push(Piece("chunk", utf8_lossy(part)))
                    var rest = List[UInt8]()
                    for k in range(whole, len(data)):
                        rest.append(data[k])
                    data = rest^
        _ = len(chunk)
        if not head_done:
            return Response.failed(where + " closed the connection without a reply" if len(head) == 0 else "a reply without its headers from " + where)
        if not done and (chunked or length >= 0):
            return Response.failed("the stream from " + where + " ended early (the connection dropped)")
        if good and not sse and len(data) > 0:
            sink.push(Piece("chunk", utf8_lossy(data)))
        return r^

    @staticmethod
    def connect_error(e: Int, where: String) -> String:
        if e == ECONNREFUSED:
            return "connection refused (" + where + ")"
        return "can't connect to " + where + ": " + why(e)

    @staticmethod
    def read_head_ver_from(buf: List[UInt8], start: Int, end: Int, mut r: Response) raises -> Bool:
        """The status line and headers in buf[start:end] into `r`; returns True if HTTP/1.1."""
        var head = text_of(buf, start, end)
        var lines = head.split("\r\n")
        var first = String(lines[0])
        if not first.startswith("HTTP/1."):
            raise Error("not an HTTP reply")
        var parts = first.split(" ")
        if len(parts) < 2:
            raise Error("a bad status line")
        r.status = atol(parts[1])
        for i in range(1, len(lines)):
            var line = String(lines[i])
            var colon = line.find(":").or_else(-1)
            if colon <= 0:
                continue
            r.names.append(String(line[byte = : colon]).strip().lower())
            r.values.append(String(String(line[byte = colon + 1 :]).strip()))
        return first.startswith("HTTP/1.1")

    @staticmethod
    def read_head_ver(buf: List[UInt8], end: Int, mut r: Response) raises -> Bool:
        return SocketTransport.read_head_ver_from(buf, 0, end, r)

    @staticmethod
    def read_head(buf: List[UInt8], end: Int, mut r: Response) raises:
        """The status line and the headers (up to `end`, the blank line) into `r`."""
        _ = SocketTransport.read_head_ver(buf, end, r)
