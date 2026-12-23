# mojoui.effects: what an app asks for besides a new screen (goal 33): HTTP requests, sent on worker threads, and timers.
# The Runtime (mojoui.app) takes them after every update and hands their answers back to update() as Events when a host
# polls it (Runtime.poll); hosts ask Runtime.wake_in when to poll next (GTK: a GLib timeout; the web: the server's clock
# thread). Nothing here blocks the caller.
#
# The transport is chosen at build time (D-321): `Backend` below. Adding flare (TLS, HTTP/2–3) is a FlareTransport in its
# own file and one more branch here (-D MOJOUI_FLARE); no app changes (docs/http.md). Apple builds (-D MOJOUI_APPLE_HTTP)
# use NSURLSession (mojoui/http_apple.mojo) for everything; Android builds (-D MOJOUI_ANDROID) send https:// through the OS's
# HttpURLConnection (mojoui/http_android.mojo, goal 89) and http:// on sockets.

from std.atomic import Atomic
from std.ffi import external_call, c_int
from std.memory import Pointer, stack_allocation
from std.memory.alloc import unsafe_alloc
from mojoui.http import Request, Response, Transport, Sink, Piece, new_node, S_CANCEL, S_HEAD, S_READY
from mojoui.http_socket import SocketTransport
from mojoui.wake import FxWaker, fd_io
from mojoui.shared import get_shared, cas_shared
from mojoui import libc

from std.sys import is_defined, CompilationTarget
from std.os import getenv


struct AutoTransport(Transport):
    """With Flare built in (-D MOJOUI_FLARE): https:// goes through Flare, http:// through the socket transport (or Flare
    too when MOJOUI_HTTP_TRANSPORT=flare; =socket keeps everything on sockets, https then refused as before)."""

    @staticmethod
    def flare(req: Request) -> Bool:
        var choice = getenv("MOJOUI_HTTP_TRANSPORT")
        if choice == "socket":
            return False
        return choice == "flare" or req.url.startswith("https://")

    @staticmethod
    def send(req: Request) -> Response:
        comptime if is_defined["MOJOUI_APPLE_HTTP"]():  # (iPhone and Mac: NSURLSession for http and https; the socket
            from mojoui.http_apple import AppleTransport  # transport doesn't compile for iOS: get_errno, Soak Mission × omxcode)
            return AppleTransport.send(req)
        elif is_defined["MOJOUI_ANDROID"]():  # (Android: https through the OS's HttpURLConnection, http on sockets; goal 89)
            from mojoui.http_android import AndroidTransport
            return AndroidTransport.send(req)
        else:
            comptime if is_defined["MOJOUI_FLARE"]():
                from mojoui.http_flare import FlareTransport
                if AutoTransport.flare(req):
                    return FlareTransport.send(req)
            return SocketTransport.send(req)

    @staticmethod
    def stream(req: Request, mut sink: Sink) -> Response:
        comptime if is_defined["MOJOUI_APPLE_HTTP"]():
            from mojoui.http_apple import AppleTransport
            return AppleTransport.stream(req, sink)
        elif is_defined["MOJOUI_ANDROID"]():
            from mojoui.http_android import AndroidTransport
            return AndroidTransport.stream(req, sink)
        else:
            comptime if is_defined["MOJOUI_FLARE"]():
                from mojoui.http_flare import FlareTransport
                if AutoTransport.flare(req):
                    return FlareTransport.stream(req, sink)
            return SocketTransport.stream(req, sink)


comptime Backend = AutoTransport  # (sockets everywhere; Flare for https:// where it's built in, D-4785)
comptime POLL_US = 4_000  # how often a host without a wake channel polls for finished requests (µs)
comptime POLL_FALLBACK_US = 50_000  # slow safety-net poll when event-driven UIWaker is active (µs)

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
comptime W_STATE = 0  # 0: running, 1: answered
comptime W_REFS = 1  # owners: the handle and the worker; the last one frees
comptime W_SLOT = 2  # the slot's address (the worker's one argument is the words)
comptime W_WAKE_FD = 6  # wake pipe write fd (-1: none)
comptime W_WAKE_TARGET = 7  # Apple main delegate target (0: none)
comptime W_SESSION_ID = 8  # web session id (0: broadcast / desktop)
comptime W_WORDS = 9  # [state, refs, slot, cancel (S_CANCEL), head (S_HEAD), ready (S_READY), wake_fd, wake_target, session_id]


struct Every(Copyable, Movable):
    """A timer an app wants (App.every): a `msg` event every `ms` milliseconds, while the app keeps listing it."""

    var ms: Int
    var msg: Int

    def __init__(out self, ms: Int, msg: Int):
        self.ms = max(ms, 1)
        self.msg = msg


@fieldwise_init
struct Wake(Copyable, Movable):
    """(goal 101 review 4) A deadline an app wants (App.wakes): `msg` once, when mojoui.clock.now_ns() reaches `at_ns`. Matched
    by msg alone: listing a later (or earlier) deadline moves it, listing the same one again does nothing, and one that was
    delivered isn't delivered again for the same deadline. Nothing is polled until it is due: a deadline that moves with
    every key doesn't wake the host on every key (Every with a changing interval did: a new Timer is polled at once)."""

    var at_ns: Int
    var msg: Int


struct Timer(Copyable, Movable):
    var ms: Int
    var msg: Int
    var start_us: Int  # -1 until the host's next poll starts it
    var count: Int  # ticks delivered

    def __init__(out self, ms: Int, msg: Int):
        self.ms = ms
        self.msg = msg
        self.start_us = -1
        self.count = 0

    def due_us(self) -> Int:
        """When the next tick is due: ticks keep to the start's grid (start + k × ms), so they don't drift."""
        return self.start_us + (self.count + 1) * self.ms * 1000


struct _Slot(Movable):
    var req: Request
    var resp: Response

    def __init__(out self, var req: Request):
        self.req = req^
        self.resp = Response()


def _word(words: Int, k: Int) -> _P:
    return _P(unsafe_from_address=words + 8 * k)


def _free_nodes(words: Int):
    """Every stream node from the reader's last one on, and the pieces nobody read."""
    var node = Int(_A.load(_word(words, S_HEAD)))
    while node != 0:
        var nxt = Int(_A.load(_word(node, 0)))
        var piece = Int(_A.load(_word(node, 1)))
        if piece != 0:
            var pp = Pointer[Piece, MutUntrackedOrigin](unsafe_from_address=piece)
            _ = pp.unsafe_take_pointee()
            pp.unsafe_free()
        _P(unsafe_from_address=node).unsafe_free()
        node = nxt


def _release(words: Int, slot: Int):
    if _A.fetch_add(_word(words, W_REFS), -1) == 1:
        _free_nodes(words)
        var p = Pointer[_Slot, MutUntrackedOrigin](unsafe_from_address=slot)
        _ = p.unsafe_take_pointee()
        p.unsafe_free()
        _P(unsafe_from_address=words).unsafe_free()


def _work[T: Transport](words: Int, slot: Int):
    var p = Pointer[_Slot, MutUntrackedOrigin](unsafe_from_address=slot)
    var wfd = Int(_A.load(_word(words, W_WAKE_FD)))
    var wtgt = Int(_A.load(_word(words, W_WAKE_TARGET)))
    var sid = Int(_A.load(_word(words, W_SESSION_ID)))
    if p[].req.stream_end >= 0:
        var sink = Sink(words, Int(_A.load(_word(words, S_HEAD))), wfd, wtgt, sid)  # (read before any push: the reader hasn't moved)
        p[].resp = T.stream(p[].req, sink)
    else:
        p[].resp = T.send(p[].req)
    _A.store(_word(words, W_STATE), 1)  # (after the reply is written: the reader sees all of it)
    _A.store(_word(words, S_READY), 1)
    FxWaker(wfd, wtgt).wake(sid)
    _release(words, slot)


def _entry[T: Transport](p: libc.ThreadArg) -> libc.ThreadArg:
    var arg = Int(p)
    _work[T](arg, Int(_A.load(_word(arg, W_SLOT))))
    return libc.null_arg()


def _run_entry[T: Transport](words: Int):
    _work[T](words, Int(_A.load(_word(words, W_SLOT))))


# ---- reusable HTTP worker pool (eliminates per-request pthread_create + stack mmap) ----

comptime SLOT_FX_POOL = 256  # mojoui.shared slot: reusable HTTP worker pool
comptime _FX_APPLE = not (CompilationTarget.is_linux() or is_defined["MOJOUI_ANDROID"]())
comptime _FX_O_NONBLOCK = 4 if _FX_APPLE else 2048
comptime _FX_MAX_WORKERS = 8
comptime _FX_Q_CAP = 64  # power of two
comptime _FX_IDLE_MS = 30_000  # idle pool workers exit cleanly after 30 s
# Layout: [0]=lock, [1]=pipe_r, [2]=pipe_w, [3]=idle, [4]=total, [5]=head, [6]=tail, [7..7+2*CAP)=ring(fn, words)
comptime _FX_POOL_WORDS = 7 + 2 * _FX_Q_CAP


def _fx_pool() -> Int:
    var have = get_shared(SLOT_FX_POOL)
    if have != 0:
        return have
    var fds = List[Int32](length=2, fill=-1)
    if libc.pipe(Int(fds.unsafe_ptr())) != 0:
        return 0
    var r = Int(fds[0])
    var w = Int(fds[1])
    _ = len(fds)
    _ = libc.fcntl(r, 4, _FX_O_NONBLOCK)  # F_SETFL, O_NONBLOCK
    _ = libc.fcntl(w, 4, _FX_O_NONBLOCK)
    _ = libc.fcntl(r, 2, 1)  # F_SETFD, FD_CLOEXEC
    _ = libc.fcntl(w, 2, 1)
    var mem = unsafe_alloc[Int64](_FX_POOL_WORDS)
    var base = Int(mem)
    for i in range(_FX_POOL_WORDS):
        _A.store(_word(base, i), 0)
    _A.store(_word(base, 1), Int64(r))
    _A.store(_word(base, 2), Int64(w))
    if cas_shared(SLOT_FX_POOL, 0, base):
        return base
    _ = libc.close(r)
    _ = libc.close(w)
    mem.unsafe_free()
    return get_shared(SLOT_FX_POOL)


def _fx_lock(base: Int):
    var p = _word(base, 0)
    var spins = 0
    while True:
        var exp = Int64(0)
        if _A.compare_exchange(p, exp, Int64(1)):
            return
        spins += 1
        if spins >= 64:
            _ = libc.usleep(1)
            spins = 0


def _fx_unlock(base: Int):
    _A.store(_word(base, 0), 0)


def _pool_worker(p: libc.ThreadArg) -> libc.ThreadArg:
    var base = Int(p)
    var pipe_r = Int(_A.load(_word(base, 1)))
    var pipe_w = Int(_A.load(_word(base, 2)))
    var pfd = stack_allocation[8, UInt8]()
    var one = stack_allocation[1, UInt8]()
    while True:
        _fx_lock(base)
        var head = Int(_A.load(_word(base, 5)))
        var tail = Int(_A.load(_word(base, 6)))
        if head != tail:
            var slot = head & (_FX_Q_CAP - 1)
            var fn_addr = Int(_A.load(_word(base, 7 + 2 * slot)))
            var words = Int(_A.load(_word(base, 7 + 2 * slot + 1)))
            _A.store(_word(base, 5), Int64(head + 1))
            var wake_more = (head + 1 != tail) and Int(_A.load(_word(base, 3))) > 0
            _fx_unlock(base)
            if wake_more:
                one[] = 1
                _ = fd_io("write", pipe_w, Int(one), 1)
            var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=fn_addr)
            var call = Pointer(to=raw).unsafe_bitcast[def(Int) thin -> None]()[]
            call(words)
            continue
        _A.store(_word(base, 3), _A.load(_word(base, 3)) + 1)  # idle += 1
        _fx_unlock(base)
        Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=Int(pfd))[] = c_int(pipe_r)
        Pointer[Int16, MutUntrackedOrigin](unsafe_from_address=Int(pfd) + 4)[] = Int16(1)  # POLLIN
        Pointer[Int16, MutUntrackedOrigin](unsafe_from_address=Int(pfd) + 6)[] = Int16(0)
        var n = libc.poll(Int(pfd), 1, _FX_IDLE_MS)
        if n > 0:
            # Read exactly 1 byte: poll confirmed data is present (never blocks even if O_NONBLOCK isn't set on Apple
            # arm64) and never swallows another idle worker's wake byte.
            _ = fd_io("read", pipe_r, Int(one), 1)
        _fx_lock(base)
        _A.store(_word(base, 3), _A.load(_word(base, 3)) - 1)  # idle -= 1
        var h2 = Int(_A.load(_word(base, 5)))
        var t2 = Int(_A.load(_word(base, 6)))
        if h2 == t2 and n == 0:
            _A.store(_word(base, 4), _A.load(_word(base, 4)) - 1)  # total -= 1
            _fx_unlock(base)
            return libc.null_arg()
        _fx_unlock(base)


def _fx_submit[T: Transport](words: Int, slot: Int):
    """Dispatches `_run_entry[T](words)` on a warm pooled worker, spawning a new worker up to _FX_MAX_WORKERS whenever
    queued items exceed idle workers, or a detached overflow thread when all pool workers are busy (so long-lived SSE
    streams never starve concurrent requests)."""
    var base = _fx_pool()
    if base != 0:
        var runner = _run_entry[T]
        var fn_addr = Pointer(to=runner).unsafe_bitcast[Int]()[]
        var need_wake = False
        var need_spawn = False
        var queued = False
        var pipe_w = 0
        _fx_lock(base)
        var head = Int(_A.load(_word(base, 5)))
        var tail = Int(_A.load(_word(base, 6)))
        var pending = tail - head
        var idle = Int(_A.load(_word(base, 3)))
        var total = Int(_A.load(_word(base, 4)))
        if pending < _FX_Q_CAP and (idle > pending or total < _FX_MAX_WORKERS):
            var pos = tail & (_FX_Q_CAP - 1)
            _A.store(_word(base, 7 + 2 * pos), Int64(fn_addr))
            _A.store(_word(base, 7 + 2 * pos + 1), Int64(words))
            _A.store(_word(base, 6), Int64(tail + 1))
            queued = True
            if idle > pending:
                need_wake = True
                pipe_w = Int(_A.load(_word(base, 2)))
            else:
                _A.store(_word(base, 4), Int64(total + 1))
                need_spawn = True
        _fx_unlock(base)
        if queued:
            if need_wake:
                var b = stack_allocation[1, UInt8]()
                b[] = 1
                _ = fd_io("write", pipe_w, Int(b), 1)
            elif need_spawn:
                var tid = List[Int](length=1, fill=0)
                var rc = libc.pthread_create[_pool_worker](base, Int(tid.unsafe_ptr()))
                if rc == 0:
                    _ = libc.pthread_detach(tid[0])
                else:
                    # Failed to spawn pool worker: only run inline if zero workers remain alive (otherwise an existing
                    # live worker will pick up the queued item when it finishes, without blocking the UI thread).
                    var run_inline = False
                    var inline_fn = 0
                    var inline_words = 0
                    _fx_lock(base)
                    var remaining = Int(_A.load(_word(base, 4))) - 1
                    _A.store(_word(base, 4), Int64(remaining))
                    if remaining == 0:
                        var h = Int(_A.load(_word(base, 5)))
                        var t = Int(_A.load(_word(base, 6)))
                        if h != t:
                            var s_idx = h & (_FX_Q_CAP - 1)
                            inline_fn = Int(_A.load(_word(base, 7 + 2 * s_idx)))
                            inline_words = Int(_A.load(_word(base, 7 + 2 * s_idx + 1)))
                            _A.store(_word(base, 5), Int64(h + 1))
                            run_inline = True
                    _fx_unlock(base)
                    if run_inline:
                        var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=inline_fn)
                        var call = Pointer(to=raw).unsafe_bitcast[def(Int) thin -> None]()[]
                        call(inline_words)
            return
    var tid = List[Int](length=1, fill=0)
    var rc = libc.pthread_create[_entry[T]](words, Int(tid.unsafe_ptr()))
    if rc != 0:
        _work[T](words, slot)
    else:
        _ = libc.pthread_detach(tid[0])


struct InFlight(Movable):
    """A request out on its worker thread. Dropping it before the answer leaves the worker to free what it holds."""

    var words: Int
    var slot: Int
    var msg: Int
    var id: Int
    var stream_end: Int  # -1: one reply; else a stream, and its end's message
    var pieces: Int  # stream pieces handed over so far
    var cancelled: Bool  # the app cancelled it: the runtime ends it at its next look

    def __init__(out self, words: Int, slot: Int, msg: Int, id: Int, stream_end: Int = -1):
        self.words = words
        self.slot = slot
        self.msg = msg
        self.id = id
        self.stream_end = stream_end
        self.pieces = 0
        self.cancelled = False

    def ready(self) -> Bool:
        return _A.load(_word(self.words, W_STATE)) == 1

    def has_ready(self) -> Bool:
        """True when a response, stream piece, or cancellation is waiting for poll() right now."""
        return self.cancelled or _A.load(_word(self.words, W_STATE)) == 1 or _A.load(_word(self.words, S_READY)) != 0

    def cancel(mut self):
        """Tells the worker to stop (it looks every 50 ms while it streams) and marks it for the runtime."""
        _A.store(_word(self.words, S_CANCEL), 1)
        self.cancelled = True

    def take_pieces(mut self) -> List[Piece]:
        """The stream's pieces that arrived since the last call, in order (each once)."""
        _A.store(_word(self.words, S_READY), 0)  # (cleared before drain: a concurrent push sets it back to 1)
        var out = List[Piece]()
        var head = Int(_A.load(_word(self.words, S_HEAD)))
        while True:
            var nxt = Int(_A.load(_word(head, 0)))
            if nxt == 0:
                break
            var piece = Int(_A.load(_word(nxt, 1)))
            var pp = Pointer[Piece, MutUntrackedOrigin](unsafe_from_address=piece)
            out.append(pp.unsafe_take_pointee())
            pp.unsafe_free()
            _A.store(_word(nxt, 1), 0)
            _P(unsafe_from_address=head).unsafe_free()
            head = nxt
            _A.store(_word(self.words, S_HEAD), Int64(head))
        self.pieces += len(out)
        return out^

    def response(self) -> Response:
        """The answer (only once ready())."""
        return Pointer[_Slot, MutUntrackedOrigin](unsafe_from_address=self.slot)[].resp.copy()

    def __deinit__(deinit self):
        _release(self.words, self.slot)


def start[T: Transport](var req: Request, session_id: Int = 0) -> InFlight:
    """Sends `req` on a pooled worker thread (or detached overflow thread). With no thread to be had, runs inline."""
    var msg = req.msg
    var id = req.id
    var stream_end = req.stream_end
    var waker = FxWaker()
    var words = unsafe_alloc[Int64](W_WORDS)
    _A.store(_word(Int(words), W_STATE), 0)
    _A.store(_word(Int(words), W_REFS), 2)
    _A.store(_word(Int(words), S_CANCEL), 0)
    _A.store(_word(Int(words), S_HEAD), Int64(new_node(0)))  # (the first node is empty: pieces link after it)
    _A.store(_word(Int(words), S_READY), 0)
    _A.store(_word(Int(words), W_WAKE_FD), Int64(waker.fd))
    _A.store(_word(Int(words), W_WAKE_TARGET), Int64(waker.target))
    _A.store(_word(Int(words), W_SESSION_ID), Int64(session_id))
    var slot = unsafe_alloc[_Slot](1)
    slot.unsafe_write(_Slot(req^))
    _A.store(_word(Int(words), W_SLOT), Int64(Int(slot)))
    _fx_submit[T](Int(words), Int(slot))
    return InFlight(Int(words), Int(slot), msg, id, stream_end)
