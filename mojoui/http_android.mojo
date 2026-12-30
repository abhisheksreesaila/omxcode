# mojoui.http_android (goal 89): mojoui.http's Transport for https:// on Android, through Android's own HttpURLConnection
# (MojoActivity.http, the framework's one Java file), so TLS 1.2/1.3, the system's certificate store and its updates, HTTP/2
# where the OS has it, and proxies all come from the OS: the Android twin of mojoui/http_apple.mojo (NSURLSession). http://
# stays on the socket transport (as before; no cleartext policy to argue with), D-9201, D-9202.
#
# How: Transport.send already runs on a worker thread (mojoui.effects), never the UI thread, so it may block. The worker
# attaches itself to the Java VM (JNI's AttachCurrentThread), calls the static MojoActivity.http(method, url, headers,
# body, timeoutMs) → byte[], and detaches. The reply comes back to update() through the effects loop like every host's.
# The VM and the MojoActivity class (a global reference: a native thread's FindClass sees only the system's classes) are
# found once, in JNI_OnLoad (remember_vm), and kept in the process's environment as MOJOUI_JNI="<vm>,<class>": Mojo has
# no globals, and the environment is the one store every thread already shares.
#
# The reply's wire format (MojoActivity.http writes it, decode_reply reads it; tests/test_android_wire.mojo):
#   MOJOHTTP 1\n<status, 0: no reply>\n<why not, one line; "" with a reply>\n<name>: <value>\n…\n\n<the body's bytes>
# Header names in lower case, one line each (a repeated header's values joined with ", "), as Response keeps them.
#
# Limits: stream() reads the whole body, then hands its server-sent events to the sink at the end (as http_apple does); the
# request's timeout bounds the whole exchange (MojoActivity disconnects at the deadline).

from std.ffi import external_call, c_int
from std.memory import Pointer
from std.os import getenv, setenv
from mojoui.http import Request, Response, Transport, Sink, Piece, SseReader, Url, request_problem, has_control, shown
from mojoui.http_socket import SocketTransport

comptime MAGIC = "MOJOHTTP 1"
comptime JNI_ENV = "MOJOUI_JNI"
comptime JNI_VERSION = 0x00010006
# JNIInvokeInterface (the JavaVM's table) and JNINativeInterface (the JNIEnv's) slots, from the JDK's include/jni.h
comptime VM_ATTACH = 4
comptime VM_DETACH = 5
comptime VM_GET_ENV = 6
comptime FIND_CLASS = 6
comptime EXCEPTION_DESCRIBE = 16
comptime EXCEPTION_CLEAR = 17
comptime NEW_GLOBAL_REF = 21
comptime DELETE_LOCAL_REF = 23
comptime GET_STATIC_METHOD_ID = 113
comptime CALL_STATIC_OBJECT_METHOD_A = 116
comptime NEW_STRING = 163
comptime GET_ARRAY_LENGTH = 171
comptime NEW_BYTE_ARRAY = 176
comptime GET_BYTE_ARRAY_REGION = 200
comptime SET_BYTE_ARRAY_REGION = 208
comptime EXCEPTION_CHECK = 228
comptime HTTP_SIG = "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;[BI)[B"


def _slot[T: RegisterPassable = Int, *A: AnyType](table_owner: Int, index: Int, *args: *A) -> T:
    """Calls function `index` of a JNI table (a JNIEnv or a JavaVM: a pointer to a table of function pointers) with
    (table_owner, args...), as mojoui.hosts.jni.jcall does."""
    var table = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=table_owner)[]
    var addr = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=table + index * 8)[]
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=addr)
    var f = Pointer(to=raw).unsafe_bitcast[def(e: Int, *a: *A) thin abi("C") -> T]()[]
    return f(table_owner, *args)


def _threw(env: Int) -> Bool:
    if _slot[UInt8](env, EXCEPTION_CHECK) != 0:
        _slot[NoneType](env, EXCEPTION_DESCRIBE)
        _slot[NoneType](env, EXCEPTION_CLEAR)
        return True
    return False


def remember_vm(vm: Int) -> Bool:
    """JNI_OnLoad's part (hosts/android_main.mojo): the VM and a global reference to MojoActivity into MOJOUI_JNI, for
    workers. Here the app's class loader is the caller's, so FindClass finds the framework's class."""
    var out = List[Int](length=1, fill=0)  # (JNI writes the env here: a buffer, never a local's address)
    var rc = _slot[c_int](vm, VM_GET_ENV, Int(out.unsafe_ptr()), c_int(JNI_VERSION))
    var env = out[0]
    if rc != 0 or env == 0:
        return False
    var name = String("dev/mojoui/MojoActivity")
    var local = _slot(env, FIND_CLASS, name.as_c_string_span())
    if _threw(env) or local == 0:
        return False
    var g = _slot(env, NEW_GLOBAL_REF, local)
    _slot[NoneType](env, DELETE_LOCAL_REF, local)
    return setenv(JNI_ENV, String(vm) + "," + String(g), True)


def _jni_handles() -> Tuple[Int, Int]:
    var v = getenv(JNI_ENV, "")
    var comma = v.find(",").or_else(-1)
    if comma <= 0:
        return (0, 0)
    try:
        return (atol(String(v[byte = : comma])), atol(String(v[byte = comma + 1 :])))
    except:
        return (0, 0)


def _jstring(env: Int, text: String) -> Int:
    """A java.lang.String from UTF-16 (JNI's "UTF" calls take modified UTF-8, which differs for emoji)."""
    var units = List[UInt16]()
    for c in text.codepoints():
        var v = Int(c.to_u32())
        if v >= 0x10000:
            v -= 0x10000
            units.append(UInt16(0xD800 + (v >> 10)))
            units.append(UInt16(0xDC00 + (v & 0x3FF)))
        else:
            units.append(UInt16(v))
    var s = _slot(env, NEW_STRING, Int(units.unsafe_ptr()), Int32(len(units)))
    _ = len(units)  # (keep-alive: read by address above)
    return s


def header_block(req: Request) -> String:
    """The request's headers as MojoActivity.http reads them: "name\\nvalue\\n" pairs (values hold no line breaks:
    request_problem refuses control characters; an environment header's value is checked here, where it's read)."""
    var out = String("")
    for i in range(len(req.names)):
        out += req.names[i] + "\n" + req.values[i] + "\n"
    for i in range(len(req.env_names)):
        var v = getenv(req.env_vars[i])
        if v != "" and not has_control(v):
            out += req.env_names[i] + "\n" + v + "\n"
    return out^


def _line(b: List[UInt8], mut at: Int) -> Tuple[Bool, String]:
    """The line from `at` to the next LF (False: no LF before the end); `at` moves past it."""
    var i = at
    while i < len(b) and b[i] != 10:
        i += 1
    if i >= len(b):
        return (False, String(""))
    var s = String(from_utf8_lossy=Span(b)[at:i])
    at = i + 1
    return (True, s^)


def decode_reply(b: List[UInt8]) -> Response:
    """MojoActivity.http's byte[] → a Response (see the wire format above); anything malformed is an error, never a
    reply."""
    var at = 0
    var magic = _line(b, at)
    if not magic[0] or magic[1] != MAGIC:
        return Response.failed("Android's HTTP answered in a form this build doesn't read")
    var status_line = _line(b, at)
    var why = _line(b, at)
    if not status_line[0] or not why[0]:
        return Response.failed("Android's HTTP reply was cut short")
    var status: Int
    try:
        status = atol(status_line[1])
    except:
        return Response.failed("Android's HTTP reply had no status: " + shown(status_line[1]))
    if status == 0:
        return Response.failed(why[1] if why[1] != "" else String("Android's HTTP gave no reply"))
    var r = Response()
    r.status = status
    while True:
        var h = _line(b, at)
        if not h[0]:
            return Response.failed("Android's HTTP reply was cut short (in its headers)")
        if h[1] == "":
            break
        var colon = h[1].find(": ").or_else(-1)
        if colon > 0:
            r.names.append(String(h[1][byte = : colon]).lower())
            r.values.append(String(h[1][byte = colon + 2 :]))
    for i in range(at, len(b)):
        r.body.append(b[i])
    return r^


struct AndroidTransport(Transport):
    @staticmethod
    def send(req: Request) -> Response:
        if not req.url.startswith("https://"):
            return SocketTransport.send(req)
        var problem = request_problem(req)
        if problem != "":
            return Response.failed(problem)
        try:
            _ = Url.parse(req.url)  # (the same URL rules as every transport)
        except e:
            return Response.failed(String(e))
        var handles = _jni_handles()
        var vm = handles[0]
        var activity_class = handles[1]
        if vm == 0 or activity_class == 0:
            return Response.failed("no Java VM to send https through (MOJOUI_JNI unset: JNI_OnLoad didn't run)")
        # (a thread Java already knows (the UI thread, when an app calls Backend.send directly) keeps its env and is never
        # detached: ART aborts on detaching a thread with Java frames. Only a thread this call attached is detached.)
        var got = List[Int](length=1, fill=0)  # (JNI writes the env here: a buffer, never a local's address)
        var attached = False
        if _slot[c_int](vm, VM_GET_ENV, Int(got.unsafe_ptr()), c_int(JNI_VERSION)) != 0 or got[0] == 0:
            got[0] = 0
            if _slot[c_int](vm, VM_ATTACH, Int(got.unsafe_ptr()), 0) != 0 or got[0] == 0:
                return Response.failed("couldn't attach the request's thread to the Java VM")
            attached = True
        var env = got[0]
        var out = AndroidTransport._call(env, activity_class, req)
        if attached:
            _ = _slot[c_int](vm, VM_DETACH)
        return out^

    @staticmethod
    def _call(env: Int, activity_class: Int, req: Request) -> Response:
        var name = String("http")
        var sig = String(HTTP_SIG)
        var m = _slot(env, GET_STATIC_METHOD_ID, activity_class, name.as_c_string_span(), sig.as_c_string_span())
        if _threw(env) or m == 0:
            return Response.failed("MojoActivity has no http method (an older framework Java file?)")
        var method = _jstring(env, req.method)
        var url = _jstring(env, req.url)
        var headers = _jstring(env, header_block(req))
        var body = 0
        var n = req.body.byte_length()
        var short = _threw(env) or method == 0 or url == 0 or headers == 0
        if n > 0 and not short:
            body = _slot(env, NEW_BYTE_ARRAY, Int32(n))
            short = _threw(env) or body == 0
            if not short:
                _slot[NoneType](env, SET_BYTE_ARRAY_REGION, body, Int32(0), Int32(n), Int(req.body.unsafe_ptr()))
        if short:  # (an allocation failed: no JNI call with an exception pending)
            for local in [method, url, headers, body]:
                if local != 0:
                    _slot[NoneType](env, DELETE_LOCAL_REF, local)
            return Response.failed("Java ran out of memory building the request")
        var args = List[Int]()  # (jvalues: 8 bytes each; the int's in the low half)
        args.append(method)
        args.append(url)
        args.append(headers)
        args.append(body)
        args.append(min(max(req.timeout_ms, 1), 86_400_000))
        var got = _slot(env, CALL_STATIC_OBJECT_METHOD_A, activity_class, m, Int(args.unsafe_ptr()))
        _ = len(args)
        _ = req.body  # (keep-alive: its bytes were read by address)
        var threw = _threw(env)
        var bytes = List[UInt8]()
        if got != 0 and not threw:
            var len_ = Int(_slot[Int32](env, GET_ARRAY_LENGTH, got))
            bytes.resize(len_, 0)
            _slot[NoneType](env, GET_BYTE_ARRAY_REGION, got, Int32(0), Int32(len_), Int(bytes.unsafe_ptr()))
        for local in [method, url, headers, body, got]:
            if local != 0:
                _slot[NoneType](env, DELETE_LOCAL_REF, local)
        if threw or got == 0:
            return Response.failed("Android's HTTP threw (details under the System.err tag in logcat)")
        return decode_reply(bytes)

    @staticmethod
    def stream(req: Request, mut sink: Sink) -> Response:
        """https://: the whole reply, then its server-sent events (or the body as one chunk) to the sink (not piece by
        piece yet, as on Apple); http://: the socket transport's real stream."""
        if not req.url.startswith("https://"):
            return SocketTransport.stream(req, sink)
        var resp = AndroidTransport.send(req)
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
