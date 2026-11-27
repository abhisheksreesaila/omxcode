# mojoui.http_apple (Soak Mission × omxcode): mojoui.http's Transport on Apple's own networking, NSURLSession, driven
# from Mojo through the Objective-C runtime (mojoui/hosts/objc.mojo): no C, no Swift, no OpenSSL. TLS 1.2/1.3, the
# system's certificate store, HTTP/2, proxies and App Transport Security all come from the OS, on iPhone and Mac alike.
#
# Why it exists: upstream's socket transport (mojoui/http_socket.mojo) doesn't compile for iOS at all (it reads errno
# through the standard library's get_errno, which Mojo 1.2 refuses on the iOS target), and it has no TLS anywhere. On an
# Apple build (-D MOJOUI_APPLE_HTTP) mojoui.effects sends every request, http:// and https://, through this file.
#
# How: Transport.send already runs on a worker thread (mojoui.effects), so it may block. It builds an NSMutableURLRequest,
# starts a data task on an ephemeral NSURLSession (no shared cookie jar: the app sets its own Cookie header, as on the
# other hosts; no cache), and waits on a dispatch semaphore that the completion block signals. The block is built by hand
# (objc.data_block) with the reply's address as its one captured word.
#
# Limits (measured on Linux as compiled, linked and symbol-checked; not yet run on hardware unless the report says so):
# - stream() reads the whole body, then hands its SSE events to the sink at the end (no piece-by-piece delivery yet), and
#   a request's timeout bounds the whole exchange here (other transports: the longest silence).
# - each request leaks its block literal and descriptor (≈100 bytes: objc.data_block makes blocks that live forever).

from std.ffi import external_call
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from mojoui.http import Request, Response, Transport, Sink, Piece, SseReader, Url, request_problem
from mojoui.hosts.objc import cls, msg, ns_string, from_ns, data_block, block_data, pool_push

comptime RELOAD_IGNORING_CACHE = 1  # NSURLRequestReloadIgnoringLocalCacheData
comptime COOKIES_NEVER = 1  # NSHTTPCookieAcceptPolicyNever
comptime FOREVER = 0xFFFFFFFFFFFFFFFF  # DISPATCH_TIME_FOREVER (the request's own timeout ends it)


struct _Reply(Movable):
    """What the completion block writes (on NSURLSession's queue) and send() reads after the semaphore."""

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


def _on_done(block: Int, data: Int, response: Int, error: Int) abi("C"):
    """The data task's completion handler: void (^)(NSData *, NSURLResponse *, NSError *)."""
    var r = Pointer[_Reply, MutUntrackedOrigin](unsafe_from_address=block_data(block))
    if error != 0:
        var why = from_ns(msg(error, "localizedDescription"))
        var code = msg(error, "code")
        r[].error = (why if why != "" else String("the request failed")) + " (NSURLError " + String(code) + ")"
    else:
        if response != 0 and msg[Int8](response, "isKindOfClass:", cls("NSHTTPURLResponse")) != 0:
            r[].status = msg(response, "statusCode")
            var fields = msg(response, "allHeaderFields")
            var keys = msg(fields, "allKeys")
            for k in range(msg(keys, "count")):
                var key = msg(keys, "objectAtIndex:", k)
                r[].names.append(from_ns(key).lower())
                r[].values.append(from_ns(msg(fields, "objectForKey:", key)))
        if data != 0:
            var n = msg(data, "length")
            var p = msg(data, "bytes")
            r[].body = List[UInt8](capacity=n)
            for i in range(n):
                r[].body.append(Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=p + i)[])
    _ = external_call["dispatch_semaphore_signal", Int](r[].sem)


def _session(whole_s: Float64) -> Int:
    """An ephemeral session: no disk cache, no shared cookies (the app's Cookie header is the only one sent). `whole_s`
    bounds the whole request (timeoutIntervalForResource): the request's own timeout is only the longest silence, so a
    server trickling bytes would otherwise hold the worker, and the semaphore below, forever."""
    var config = msg(cls("NSURLSessionConfiguration"), "ephemeralSessionConfiguration")
    _ = msg(config, "setTimeoutIntervalForResource:", whole_s)
    _ = msg(config, "setHTTPCookieAcceptPolicy:", COOKIES_NEVER)
    _ = msg(config, "setHTTPShouldSetCookies:", 0)
    _ = msg(config, "setURLCache:", 0)
    _ = msg(config, "setWaitsForConnectivity:", 0)
    return msg(cls("NSURLSession"), "sessionWithConfiguration:", config)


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
        var r = msg(cls("NSMutableURLRequest"), "requestWithURL:cachePolicy:timeoutInterval:", url, RELOAD_IGNORING_CACHE,
                    Float64(max(req.timeout_ms, 1)) / 1000.0)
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
        var sem = external_call["dispatch_semaphore_create", Int](0)
        var reply = unsafe_alloc[_Reply](1)
        reply.unsafe_write(_Reply(sem))
        var block = data_block(_on_done, "v32@?0@8@16@24", Int(reply))
        var session = _session(Float64(max(req.timeout_ms, 1)) / 1000.0)
        var task = msg(session, "dataTaskWithRequest:completionHandler:", r, block)
        _ = msg(task, "resume")
        _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(FOREVER))
        _ = msg(session, "finishTasksAndInvalidate")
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
