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
# Limits (run on the iOS Simulator and the Mac by goal 84's check; see docs/goals/84-report.md):
# - stream() reads the whole body, then hands its SSE events to the sink at the end (no piece-by-piece delivery yet; the
#   delegate's didReceiveData: is where it would go).
# - the request's timeout bounds the whole exchange (a timed wait, then the task is cancelled), as before; the socket and
#   Flare transports bound the longest silence instead.

from std.ffi import external_call
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from mojoui.http import Request, Response, Transport, Sink, Piece, SseReader, Url, request_problem
from mojoui.hosts.objc import cls, sel, msg, ns_string, ns_number, from_ns, pool_push, new_class, add_method, register_class
from mojoui.hosts.apple_canvas import cfunc

comptime RELOAD_IGNORING_CACHE = 1  # NSURLRequestReloadIgnoringLocalCacheData
comptime COOKIES_NEVER = 1  # NSHTTPCookieAcceptPolicyNever
comptime FOREVER = 0xFFFFFFFFFFFFFFFF  # DISPATCH_TIME_FOREVER
comptime RETAIN_NONATOMIC = 1  # OBJC_ASSOCIATION_RETAIN_NONATOMIC
comptime DELEGATE = "MojoURLTask"


struct _Reply(Movable):
    """What the delegate writes (on the session's delegate queue) and send() reads after the semaphore."""

    var status: Int
    var names: List[String]
    var values: List[String]
    var body: List[UInt8]
    var error: String
    var sem: Int

    def __init__(out self, sem: Int):
        self.status = 0
        self.names = List[String]()
        self.values = List[String]()
        self.body = List[UInt8]()
        self.error = ""
        self.sem = sem


def _reply_of(task: Int) -> Pointer[_Reply, MutUntrackedOrigin]:
    """The reply a task carries (objc_getAssociatedObject(task, @selector(mojo_reply)): an NSNumber of its address). The
    key is a selector: a unique, permanent address."""
    var n = cfunc("objc_getAssociatedObject", task, sel("mojo_reply"))
    return Pointer[_Reply, MutUntrackedOrigin](unsafe_from_address=msg(n, "longLongValue") if n != 0 else 0)


def _on_data(delegate: Int, cmd: Int, session: Int, task: Int, data: Int) abi("C"):
    """URLSession:dataTask:didReceiveData: (a piece of the body; there may be several)."""
    var r = _reply_of(task)
    var n = msg(data, "length")
    if n <= 0 or Int(r) == 0:
        return
    var at = len(r[].body)
    r[].body.resize(at + n, 0)
    _ = msg(data, "getBytes:length:", Int(r[].body.unsafe_ptr()) + at, n)


def _on_complete(delegate: Int, cmd: Int, session: Int, task: Int, error: Int) abi("C"):
    """URLSession:task:didCompleteWithError: (the last call for a task, also after a cancel): the status and headers, or
    why it failed, then the semaphore. Nothing reads the reply after the signal: send() frees it once it wakes."""
    var r = _reply_of(task)
    if Int(r) == 0:
        return
    if error != 0:
        var why = from_ns(msg(error, "localizedDescription"))
        var code = msg(error, "code")
        r[].error = (why if why != "" else String("the request failed")) + " (NSURLError " + String(code) + ")"
    else:
        var response = msg(task, "response")
        if response != 0 and msg[Int8](response, "isKindOfClass:", cls("NSHTTPURLResponse")) != 0:
            r[].status = msg(response, "statusCode")
            var fields = msg(response, "allHeaderFields")
            var keys = msg(fields, "allKeys")
            for k in range(msg(keys, "count")):
                var key = msg(keys, "objectAtIndex:", k)
                r[].names.append(from_ns(key).lower())
                r[].values.append(from_ns(msg(fields, "objectForKey:", key)))
    var sem = r[].sem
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
        var url = msg(cls("NSURL"), "URLWithString:", ns_string(req.url))
        if url == 0:
            external_call["objc_autoreleasePoolPop", NoneType](pool)
            return Response.failed("not a URL Foundation accepts: " + req.url)
        # (Foundation's own timer 5 s past ours: the timed wait below decides, and cancels, so a timeout always reads the
        # same; with equal timers Foundation's, started at resume, fired first: goal 84 review)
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
            external_call["objc_autoreleasePoolPop", NoneType](pool)
            return Response.failed("NSURLSession made no task for " + req.url)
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
            if reply[].status == 0 and (reply[].error == "" or "(NSURLError -999)" in reply[].error):  # (our cancel: say why; a real error that landed first stays)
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
        """The whole reply, then its server-sent events (or the body as one chunk) to the sink (not piece by piece yet)."""
        var resp = AppleTransport.send(req)
        if resp.status < 200 or resp.status >= 300 or sink.cancelled():
            return resp^
        if resp.header("content-type").startswith("text/event-stream"):
            var reader = SseReader()
            for p in reader.feed(Span(resp.body)):
                sink.push(p.copy())
            if reader.error != "":
                resp.error = reader.error
        elif len(resp.body) > 0:
            sink.push(Piece("chunk", resp.text()))
        resp.body = List[UInt8]()
        return resp^
