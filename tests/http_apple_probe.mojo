# Goal 84 M2: does mojoui.http_apple keep memory per request? A macOS command-line program (built on Linux for
# arm64-apple-macosx14.0 and linked with ld64.lld, run on the owner's Mac by docs/goals/84-check.py) that sends N GETs
# through AppleTransport (the delegate class, D-9005) and through a copy of the acid test's first version (a completion
# block from objc.data_block, which lives forever), and prints how much malloc'd memory each left behind:
#   FACT new_bytes_per_request <n>   FACT old_bytes_per_request <n>   (malloc_zone_statistics' size_in_use, all zones)
# Then the risky paths (goal 84 review), each with what it kept per request: 50 GETs to PROBE_HANG_URL (a server that
# accepts and never answers: each times out at 300 ms and is cancelled), 50 to PROBE_REFUSED_URL (nothing listening), and a
# burst of 200 on the global concurrent queue (dispatch_apply_f): FACT timeout_ok / refused_ok / burst_ok and *_bytes_per_request.
# Env: PROBE_URL (default http://127.0.0.1:8765/), PROBE_N (200), PROBE_WARM (20), PROBE_HANG_URL, PROBE_REFUSED_URL.

from std.ffi import external_call, c_int
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from mojoui.http import Request, Response
from mojoui.http_apple import AppleTransport
from mojoui.hosts.objc import cls, msg, ns_string, from_ns, data_block, block_data, pool_push, fn_address
from mojoui.hosts.apple_canvas import cfunc


def in_use() -> Int:
    """malloc_zone_statistics(NULL, &stats).size_in_use: bytes malloc'd and not freed, every zone."""
    var buf = List[Int](length=4, fill=0)
    cfunc[NoneType]("malloc_zone_statistics", 0, Int(buf.unsafe_ptr()))
    var n = buf[1]
    _ = len(buf)
    return n


struct _Old(Movable):
    var status: Int
    var sem: Int

    def __init__(out self, sem: Int):
        self.status = 0
        self.sem = sem


def _old_done(block: Int, data: Int, response: Int, error: Int) abi("C"):
    var r = Pointer[_Old, MutUntrackedOrigin](unsafe_from_address=block_data(block))
    if error == 0 and response != 0:
        r[].status = msg(response, "statusCode")
    var sem = r[].sem
    _ = external_call["dispatch_semaphore_signal", Int](sem)


def old_send(url: String, shared: Int = 0) -> Int:
    """The acid test's way (its http_apple.mojo before goal 84): a completion block per request from objc.data_block."""
    var pool = pool_push()
    var u = msg(cls("NSURL"), "URLWithString:", ns_string(url))
    var r = msg(cls("NSMutableURLRequest"), "requestWithURL:cachePolicy:timeoutInterval:", u, 1, Float64(10))
    var sem = external_call["dispatch_semaphore_create", Int](0)
    var reply = unsafe_alloc[_Old](1)
    reply.unsafe_write(_Old(sem))
    var block = data_block(_old_done, "v32@?0@8@16@24", Int(reply))
    var config = msg(cls("NSURLSessionConfiguration"), "ephemeralSessionConfiguration")
    _ = msg(config, "setURLCache:", 0)
    var session = shared if shared != 0 else msg(cls("NSURLSession"), "sessionWithConfiguration:", config)
    var task = msg(session, "dataTaskWithRequest:completionHandler:", r, block)
    _ = msg(task, "resume")
    _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(0xFFFFFFFFFFFFFFFF))
    if shared == 0:
        _ = msg(session, "finishTasksAndInvalidate")
    external_call["dispatch_release", NoneType](sem)
    var got = reply.unsafe_take_pointee()
    reply.unsafe_free()
    external_call["objc_autoreleasePoolPop", NoneType](pool)
    return got.status


def burst_one(ctx: Int, i: Int) abi("C"):
    """dispatch_apply_f's work: one GET of PROBE_URL, its status into slot i of the caller's buffer (one slot each: no race)."""
    var status = new_send(getenv("PROBE_URL", "http://127.0.0.1:8765/"))
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ctx + 8 * i)[] = status


def failing(url: String, n: Int, timeout_ms: Int, want: String) -> Int:
    """n GETs that must fail with `want` in their error; the count that did, and FACT lines for what they kept."""
    var ok = 0
    settle()
    var before = in_use()
    for _ in range(n):
        var resp = AppleTransport.send(Request.get(0, url).timeout(timeout_ms))
        if resp.status == 0 and want in resp.error:
            ok += 1
    settle()
    print("FACT " + want.replace(" ", "_") + "_bytes_per_request " + String((in_use() - before) // n), flush=True)
    return ok


def new_send(url: String) -> Int:
    var resp = AppleTransport.send(Request.get(0, url))
    if resp.error != "":
        print("ERROR:", resp.error, flush=True)
    return resp.status


def settle():
    """The main run loop turns for PROBE_SETTLE_S seconds (8), as an app's does: a session's memory goes back seconds after
    it's invalidated, so only what's still held after that counts as kept."""
    var pool = pool_push()  # (the main run loop turns, as an app's does: work a session queued for it runs)
    var secs = 8.0
    try:
        secs = Float64(Int(getenv("PROBE_SETTLE_S", "8")))
    except:
        pass
    var until = msg(cls("NSDate"), "dateWithTimeIntervalSinceNow:", secs)
    _ = msg(msg(cls("NSRunLoop"), "mainRunLoop"), "runUntilDate:", until)
    external_call["objc_autoreleasePoolPop", NoneType](pool)


def measure(url: String, n: Int, warm: Int, old: Bool) -> Int:
    var ok = 0
    for _ in range(warm):
        _ = old_send(url) if old else new_send(url)
    settle()
    var before = in_use()
    for _ in range(n):
        var status = old_send(url) if old else new_send(url)
        if status == 200:
            ok += 1
    settle()
    var after = in_use()
    var name = "old" if old else "new"
    print("FACT " + name + "_ok " + String(ok), flush=True)
    print("FACT " + name + "_bytes " + String(after - before), flush=True)
    print("FACT " + name + "_bytes_per_request " + String((after - before) // n), flush=True)
    return (after - before) // n


@export("mojo_entry")
def entry(argc: c_int, argv: Int) abi("C") -> c_int:
    var url = getenv("PROBE_URL", "http://127.0.0.1:8765/")
    var n = 200
    var warm = 20
    try:
        n = Int(getenv("PROBE_N", "200"))
        warm = Int(getenv("PROBE_WARM", "20"))
    except:
        pass
    print("PROBE: " + String(n) + " GETs of " + url, flush=True)
    var fresh = measure(url, n, warm, False)
    var old = measure(url, n, warm, True)
    var again = measure(url, n, 0, False)  # (the new way after the old: its growth is its own)
    print("FACT new_again_bytes_per_request " + String(again), flush=True)
    var config = msg(cls("NSURLSessionConfiguration"), "ephemeralSessionConfiguration")
    var one = msg(msg(cls("NSURLSession"), "sessionWithConfiguration:", config), "retain")
    for _ in range(warm):
        _ = old_send(url, one)
    settle()
    var b0 = in_use()
    for _ in range(n):
        _ = old_send(url, one)
    settle()
    print("FACT old_block_bytes_per_request " + String((in_use() - b0) // n), flush=True)
    var hang = getenv("PROBE_HANG_URL", "")
    if hang != "":
        print("FACT timeout_ok " + String(failing(hang, 50, 300, "timed out")), flush=True)
    var refused = getenv("PROBE_REFUSED_URL", "")
    if refused != "":
        print("FACT refused_ok " + String(failing(refused, 50, 5000, "NSURLError")), flush=True)
    var slots = List[Int](length=200, fill=0)
    settle()
    var b1 = in_use()
    var queue = cfunc("dispatch_get_global_queue", 0, 0)
    cfunc[NoneType]("dispatch_apply_f", 200, queue, Int(slots.unsafe_ptr()), fn_address(burst_one))
    settle()
    var burst_ok = 0
    for i in range(200):
        if slots[i] == 200:
            burst_ok += 1
    _ = len(slots)
    print("FACT burst_ok " + String(burst_ok), flush=True)
    print("FACT burst_bytes_per_request " + String((in_use() - b1) // 200), flush=True)
    _ = fresh + old
    print("http_apple_probe: ok", flush=True)
    return 0
