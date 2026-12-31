# mojoui.http_apple (Soak Mission × omxcode): mojoui.http's Transport on Apple's own networking, NSURLSession, driven
# from Mojo through the Objective-C runtime (mojoui/hosts/objc.mojo): no C, no Swift, no OpenSSL. TLS 1.2/1.3, the
# system's certificate store, HTTP/2, proxies and App Transport Security all come from the OS, on iPhone and Mac alike.
#
# Why it exists: upstream's socket transport (mojoui/http_socket.mojo) doesn't compile for iOS at all (it reads errno
# through the standard library's get_errno, which Mojo 1.2 refuses on the iOS target), and it has no TLS anywhere. On an
# Apple build (-D MOJOUI_APPLE_HTTP) mojoui.effects sends every request, http:// and https://, through this file.
#
# How: Transport.send already runs on a worker thread (mojoui.effects), so it may block. It builds an NSMutableURLRequest,
# starts a data task on the process's one NSURLSession and waits on a dispatch semaphore that the session's delegate
# signals when the task completes (goal 84 M2, D-9005):
# - one session per process, made the first time it's needed under objc_sync_enter (the runtime's lock on an object), and
#   kept: ephemeral (no disk cache, no shared cookie jar: the app sets its own Cookie header, as on the other hosts), its
#   connections and TLS sessions reused from one request to the next, as Apple asks of apps;
# - its delegate is one MojoURLTask (an Objective-C class registered once, two methods written in Mojo), and each task
#   carries its reply's address as an associated object, which goes with the task.
# Nothing outlives a request. The acid test's first version made a session per request and handed it a completion block
# from objc.data_block, which lives forever (~135 bytes a request, beside each session's own ~26 KB that macOS frees
# seconds later): tests/http_apple_probe.mojo measures both on the Mac.
#
# stream() hands each server-sent event (or body piece) to the sink as it arrives, like the socket transport (goal 106,
# Mac race): the delegate's didReceiveData: appends the piece under the task's lock (objc_sync_enter) and signals a second
# semaphore; stream(), on the worker, wakes for it (or every 50 ms, to see a cancel), takes the new bytes and feeds them on.
# The status and headers are read from the task's response with the first piece. Its timeout is the longest silence, its
# stream_max_ms and stream_max_bytes bound the whole stream, and a cancel cancels the task.
#
# Limits (run on the iOS Simulator and the Mac by goal 84's check; see docs/goals/84-report.md):
# - send()'s timeout bounds the whole exchange (a timed wait, then the task is cancelled), as before; the socket and Flare
#   transports bound the longest silence instead (stream() does too).

from std.ffi import external_call
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from mojoui.http import Request, Response, Transport, Sink, Piece, SseReader, Url, request_problem, utf8_whole, utf8_lossy
from mojoui.clock import now_ns
from mojoui.hosts.objc import cls, sel, msg, ns_string, ns_number, from_ns, pool_push, new_class, add_method, register_class
from mojoui.hosts.apple_canvas import cfunc

comptime RELOAD_IGNORING_CACHE = 1  # NSURLRequestReloadIgnoringLocalCacheData
comptime COOKIES_NEVER = 1  # NSHTTPCookieAcceptPolicyNever
comptime FOREVER = 0xFFFFFFFFFFFFFFFF  # DISPATCH_TIME_FOREVER
comptime RETAIN_NONATOMIC = 1  # OBJC_ASSOCIATION_RETAIN_NONATOMIC
comptime DELEGATE = "MojoURLTask"


struct _Reply(Movable):
    """What the delegate writes (on the session's delegate queue, under the task's lock) and send() reads after the
    semaphore, or stream() takes piece by piece."""

    var status: Int
    var names: List[String]
    var values: List[String]
    var body: List[UInt8]  # (stream(): the bytes not yet taken)
    var error: String
    var sem: Int  # signalled once, the completion's last act
    var wake: Int  # stream(): signalled for each piece and at the end (0: send(), nobody waits for pieces)
    var head: Bool  # the status and headers are read
    var done: Bool  # the task completed

    def __init__(out self, sem: Int, wake: Int = 0):
        self.status = 0
        self.names = List[String]()
        self.values = List[String]()
        self.body = List[UInt8]()
        self.error = ""
        self.sem = sem
        self.wake = wake
        self.head = False
        self.done = False


def _reply_of(task: Int) -> Int:
    """The address of the reply a task carries (objc_getAssociatedObject(task, @selector(mojo_reply)): an NSNumber of it),
    0 when it has none: looked at before a Pointer is made of it, which Mojo 1.3 stops at for 0. The key is a selector:
    a unique, permanent address."""
    var n = cfunc("objc_getAssociatedObject", task, sel("mojo_reply"))
    return msg(n, "longLongValue") if n != 0 else 0


def _read_head(mut r: _Reply, task: Int):
    """The task's status and headers into the reply, once (its response is there from the first piece of the body on)."""
    if r.head:
        return
    var response = msg(task, "response")
    if response != 0 and msg[Int8](response, "isKindOfClass:", cls("NSHTTPURLResponse")) != 0:
        r.head = True
        r.status = msg(response, "statusCode")
        var fields = msg(response, "allHeaderFields")
        var keys = msg(fields, "allKeys")
        for k in range(msg(keys, "count")):
            var key = msg(keys, "objectAtIndex:", k)
            r.names.append(from_ns(key).lower())
            r.values.append(from_ns(msg(fields, "objectForKey:", key)))


def _on_data(delegate: Int, cmd: Int, session: Int, task: Int, data: Int) abi("C"):
    """URLSession:dataTask:didReceiveData: (a piece of the body; there may be several): appended under the task's lock,
    then stream() is woken. Nothing frees the reply before the completion, which comes after the last piece."""
    var reply = _reply_of(task)
    var n = msg(data, "length")
    if n <= 0 or reply == 0:
        return
    var r = Pointer[_Reply, MutUntrackedOrigin](unsafe_from_address=reply)
    _ = cfunc[Int32]("objc_sync_enter", task)
    _read_head(r[], task)
    var at = len(r[].body)
    r[].body.resize(at + n, 0)
    _ = msg(data, "getBytes:length:", Int(r[].body.unsafe_ptr()) + at, n)
    var wake = r[].wake
    _ = cfunc[Int32]("objc_sync_exit", task)
    if wake != 0:
        _ = external_call["dispatch_semaphore_signal", Int](wake)


def _on_complete(delegate: Int, cmd: Int, session: Int, task: Int, error: Int) abi("C"):
    """URLSession:task:didCompleteWithError: (the last call for a task, also after a cancel): the status and headers, or
    why it failed, then the semaphores (wake first, sem last). Nothing touches the reply after sem's signal: send() and
    stream() free it (and the semaphores) once they wake from it."""
    var reply = _reply_of(task)
    if reply == 0:
        return
    var r = Pointer[_Reply, MutUntrackedOrigin](unsafe_from_address=reply)
    _ = cfunc[Int32]("objc_sync_enter", task)
    if error != 0:
        var why = from_ns(msg(error, "localizedDescription"))
        var code = msg(error, "code")
        r[].error = (why if why != "" else String("the request failed")) + " (NSURLError " + String(code) + ")"
    else:
        _read_head(r[], task)
    r[].done = True
    var sem = r[].sem
    var wake = r[].wake
    _ = cfunc[Int32]("objc_sync_exit", task)
    if wake != 0:
        _ = external_call["dispatch_semaphore_signal", Int](wake)
    _ = external_call["dispatch_semaphore_signal", Int](sem)


def _session() -> Int:
    """The process's session, made once: an ephemeral configuration, MojoURLTask as its delegate, its own serial delegate
    queue. Kept as an associated object of the MojoURLTask class (the runtime's own store: Mojo has no globals). Two first
    requests on two workers: the second waits on the lock, then finds it."""
    var key = sel("mojo_session")
    var c = cls(DELEGATE)
    if c != 0:
        var s = cfunc("objc_getAssociatedObject", c, key)
        if s != 0:
            return s
    var lock = cls("NSURLSession")
    _ = cfunc[Int32]("objc_sync_enter", lock)
    c = cls(DELEGATE)
    if c == 0:
        c = new_class(DELEGATE, "NSObject")
        add_method(c, "URLSession:dataTask:didReceiveData:", _on_data, "v@:@@@")
        add_method(c, "URLSession:task:didCompleteWithError:", _on_complete, "v@:@@@")
        register_class(c)
    var session = cfunc("objc_getAssociatedObject", c, key)
    if session == 0:
        var config = msg(cls("NSURLSessionConfiguration"), "ephemeralSessionConfiguration")
        _ = msg(config, "setHTTPCookieAcceptPolicy:", COOKIES_NEVER)
        _ = msg(config, "setHTTPShouldSetCookies:", 0)
        _ = msg(config, "setURLCache:", 0)
        _ = msg(config, "setWaitsForConnectivity:", 0)
        var delegate = msg(msg(c, "alloc"), "init")
        session = msg(cls("NSURLSession"), "sessionWithConfiguration:delegate:delegateQueue:", config, delegate, 0)
        _ = msg(delegate, "release")  # (the session keeps it)
        cfunc[NoneType]("objc_setAssociatedObject", c, key, session, RETAIN_NONATOMIC)
    _ = cfunc[Int32]("objc_sync_exit", lock)
    return session


def _make_task(req: Request, mut why: String) -> Int:
    """The request's data task on the process's session, not yet resumed (0, and `why`, when there's none). Its objects
    are autoreleased: the caller's pool holds them (and the session keeps a running task)."""
    var url = msg(cls("NSURL"), "URLWithString:", ns_string(req.url))
    if url == 0:
        why = "not a URL Foundation accepts: " + req.url
        return 0
    # (Foundation's own timer 5 s past ours: send()'s timed wait and stream()'s silence check decide, and cancel, so a
    # timeout always reads the same; with equal timers Foundation's, started at resume, fired first: goal 84 review)
    var r = msg(cls("NSMutableURLRequest"), "requestWithURL:cachePolicy:timeoutInterval:", url, RELOAD_IGNORING_CACHE,
                Float64(min(max(req.timeout_ms, 1), 86_400_000) + 5000) / 1000.0)
    _ = msg(r, "setHTTPMethod:", ns_string(req.method))
    _ = msg(r, "setHTTPShouldHandleCookies:", 0)
    for i in range(len(req.names)):
        _ = msg(r, "setValue:forHTTPHeaderField:", ns_string(req.values[i]), ns_string(req.names[i]))
    for i in range(len(req.env_names)):  # (read here, on the worker, as the socket transport does)
        var v = getenv(req.env_vars[i])
        if v != "":
            _ = msg(r, "setValue:forHTTPHeaderField:", ns_string(v), ns_string(req.env_names[i]))
    if req.body.byte_length() > 0:
        _ = msg(r, "setHTTPBody:", msg(cls("NSData"), "dataWithBytes:length:", Int(req.body.unsafe_ptr()), req.body.byte_length()))
    var session = _session()
    var task = msg(session, "dataTaskWithRequest:", r) if session != 0 else 0
    if task == 0:  # (no session or no task: nothing will ever signal, so fail now rather than wait out the timeout)
        why = "NSURLSession made no task for " + req.url
    _ = req.body  # (keep-alive: its bytes were copied by address above)
    return task


struct AppleTransport(Transport):
    @staticmethod
    def send(req: Request) -> Response:
        var problem = request_problem(req)
        if problem != "":
            return Response.failed(problem)
        try:
            _ = Url.parse(req.url)  # (the same URL rules as every transport: http(s), a host name, an escaped path)
        except e:
            return Response.failed(String(e))
        var pool = pool_push()
        var why = String()
        var task = _make_task(req, why)
        if task == 0:
            external_call["objc_autoreleasePoolPop", NoneType](pool)
            return Response.failed(why)
        var sem = external_call["dispatch_semaphore_create", Int](0)
        var reply = unsafe_alloc[_Reply](1)
        reply.unsafe_write(_Reply(sem))
        cfunc[NoneType]("objc_setAssociatedObject", task, sel("mojo_reply"), ns_number(Int(reply)), RETAIN_NONATOMIC)
        _ = msg(task, "resume")
        # (the whole exchange within the request's timeout: then the task is cancelled, and its completion, which always
        # comes, wakes us again; a reply that landed just after the deadline is kept. At most a day: no overflow)
        var ms = min(max(req.timeout_ms, 1), 86_400_000)
        var within = external_call["dispatch_time", UInt64](UInt64(0), Int64(ms) * 1_000_000)
        if external_call["dispatch_semaphore_wait", Int](sem, within) != 0:
            _ = msg(task, "cancel")
            _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(FOREVER))
            if "(NSURLError -999)" in reply[].error or (reply[].error == "" and reply[].status == 0):  # (our cancel: say why; a real error or a reply that landed first stays; the status may be read before the cancel now)
                reply[].error = "timed out after " + String(req.timeout_ms) + " ms"
        external_call["dispatch_release", NoneType](sem)
        var got = reply.unsafe_take_pointee()
        reply.unsafe_free()
        external_call["objc_autoreleasePoolPop", NoneType](pool)
        _ = req.body  # (keep-alive: its bytes were read by address above)
        if got.error != "":
            return Response.failed(got.error)
        var out = Response()
        out.status = got.status
        out.names = got.names.copy()
        out.values = got.values.copy()
        out.body = got.body.copy()
        return out^

    @staticmethod
    def stream(req: Request, mut sink: Sink) -> Response:
        """Each server-sent event (or body piece) to the sink as it arrives (only for a 2xx status; another status's body
        goes in the Response), returning when the stream ends; stops early when `sink.cancelled()`. The socket
        transport's contract (mojoui/http_socket.mojo read_stream): its timeout is the longest silence, stream_max_ms and
        stream_max_bytes bound the whole stream. Waits in 50 ms slices so a cancel is seen soon."""
        var problem = request_problem(req)
        if problem != "":
            return Response.failed(problem)
        try:
            _ = Url.parse(req.url)
        except e:
            return Response.failed(String(e))
        var pool = pool_push()
        var why = String()
        var task = _make_task(req, why)
        if task == 0:
            external_call["objc_autoreleasePoolPop", NoneType](pool)
            return Response.failed(why)
        var sem = external_call["dispatch_semaphore_create", Int](0)
        var wake = external_call["dispatch_semaphore_create", Int](0)
        var reply = unsafe_alloc[_Reply](1)
        reply.unsafe_write(_Reply(sem, wake))
        cfunc[NoneType]("objc_setAssociatedObject", task, sel("mojo_reply"), ns_number(Int(reply)), RETAIN_NONATOMIC)
        _ = msg(task, "resume")
        var r = Response()
        var head = False
        var decided = False
        var good = False
        var sse = False
        var done = False
        var fail = String()
        var reader = SseReader()
        var data = List[UInt8]()  # (a piece's bytes not yet handed on: a UTF-8 character cut at its end waits)
        var idle = min(max(req.timeout_ms, 1), 86_400_000) * 1_000_000
        var began = now_ns()
        var last = began
        var total = 0
        while True:
            # what came since the last look, under the task's lock (the delegate appends under it)
            _ = cfunc[Int32]("objc_sync_enter", task)
            var part = reply[].body.copy()
            reply[].body.clear()
            done = reply[].done
            if not head and reply[].head:
                head = True
                r.status = reply[].status
                r.names = reply[].names.copy()
                r.values = reply[].values.copy()
            var error = reply[].error.copy() if done else String()
            _ = cfunc[Int32]("objc_sync_exit", task)
            if head and not decided:  # (the status and headers came with the first piece: how to hand the body on)
                decided = True
                good = r.status >= 200 and r.status < 300
                sse = r.header("content-type").lower().startswith("text/event-stream")
            if len(part) > 0:
                last = now_ns()
                total += len(part)
                if total > req.stream_max_bytes:
                    fail = "the stream from " + req.url + " is larger than " + String(req.stream_max_bytes) + " bytes"
                    break
                if not good:
                    for b in part:
                        r.body.append(b)
                elif sse:
                    var events = reader.feed(Span(part))
                    for ref ev in events:
                        sink.push(ev.copy())
                    if reader.error != "":
                        fail = "the stream from " + req.url + " sent " + reader.error
                        break
                else:
                    for b in part:
                        data.append(b)
                    var whole = utf8_whole(data)
                    if whole > 0:
                        var piece = List[UInt8](capacity=whole)
                        for k in range(whole):
                            piece.append(data[k])
                        sink.push(Piece("chunk", utf8_lossy(piece)))
                        var rest = List[UInt8]()
                        for k in range(whole, len(data)):
                            rest.append(data[k])
                        data = rest^
            if done:
                fail = error
                break
            if sink.cancelled():
                fail = "cancelled"
                break
            var now = now_ns()
            if (now - began) // 1_000_000 >= req.stream_max_ms:
                fail = "the stream from " + req.url + " lasted longer than " + String(req.stream_max_ms) + " ms"
                break
            if now - last >= idle:
                fail = "timed out after " + String(req.timeout_ms) + " ms waiting for the stream from " + req.url
                break
            var slice = min(last + idle - now, 50_000_000)
            _ = external_call["dispatch_semaphore_wait", Int](wake, external_call["dispatch_time", UInt64](UInt64(0), Int64(slice)))
        if not done:
            _ = msg(task, "cancel")  # (its completion, which always comes, is the delegate's last touch of the reply)
        _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(FOREVER))
        external_call["dispatch_release", NoneType](wake)
        external_call["dispatch_release", NoneType](sem)
        reply.unsafe_deinit_pointee()
        reply.unsafe_free()
        external_call["objc_autoreleasePoolPop", NoneType](pool)
        _ = req.body  # (keep-alive: its bytes were read by address)
        if fail != "":
            return Response.failed(fail)
        if good and not sse and len(data) > 0:
            sink.push(Piece("chunk", utf8_lossy(data)))
        return r^
