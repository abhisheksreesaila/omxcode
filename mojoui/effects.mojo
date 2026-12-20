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
from std.memory.alloc import unsafe_alloc
from mojoui.http import Request, Response, Transport, Sink, Piece, new_node, S_CANCEL, S_HEAD
from mojoui.http_socket import SocketTransport
from mojoui import libc

from std.sys import is_defined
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
comptime POLL_US = 4_000  # how often a host looks for finished requests while any are out (µs)

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
comptime W_STATE = 0  # 0: running, 1: answered
comptime W_REFS = 1  # owners: the handle and the worker; the last one frees
comptime W_SLOT = 2  # the slot's address (the worker's one argument is the words)
comptime W_WORDS = 5  # [state, refs, slot, cancel (S_CANCEL), the reader's last stream node (S_HEAD)]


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
    if p[].req.stream_end >= 0:
        var sink = Sink(words, Int(_A.load(_word(words, S_HEAD))))  # (read before any push: the reader hasn't moved)
        p[].resp = T.stream(p[].req, sink)
    else:
        p[].resp = T.send(p[].req)
    _A.store(_word(words, W_STATE), 1)  # (after the reply is written: the reader sees all of it)
    _release(words, slot)


def _entry[T: Transport](p: libc.ThreadArg) -> libc.ThreadArg:
    var arg = Int(p)
    _work[T](arg, Int(_A.load(_word(arg, W_SLOT))))
    return libc.null_arg()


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

    def cancel(mut self):
        """Tells the worker to stop (it looks every 50 ms while it streams) and marks it for the runtime."""
        _A.store(_word(self.words, S_CANCEL), 1)
        self.cancelled = True

    def take_pieces(mut self) -> List[Piece]:
        """The stream's pieces that arrived since the last call, in order (each once)."""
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


def start[T: Transport](var req: Request) -> InFlight:
    """Sends `req` on a thread of its own (detached; it ends with its request). With no thread to be had, it's sent here."""
    var msg = req.msg
    var id = req.id
    var stream_end = req.stream_end
    var words = unsafe_alloc[Int64](W_WORDS)
    _A.store(_word(Int(words), W_STATE), 0)
    _A.store(_word(Int(words), W_REFS), 2)
    _A.store(_word(Int(words), S_CANCEL), 0)
    _A.store(_word(Int(words), S_HEAD), Int64(new_node(0)))  # (the first node is empty: pieces link after it)
    var slot = unsafe_alloc[_Slot](1)
    slot.unsafe_write(_Slot(req^))
    _A.store(_word(Int(words), W_SLOT), Int64(Int(slot)))
    var tid = List[Int](length=1, fill=0)  # (a buffer: pthread_create writes the thread's id into it)
    var rc = libc.pthread_create[_entry[T]](Int(words), Int(tid.unsafe_ptr()))
    if rc != 0:
        _work[T](Int(words), Int(slot))
    else:
        _ = libc.pthread_detach(tid[0])
    return InFlight(Int(words), Int(slot), msg, id, stream_end)
