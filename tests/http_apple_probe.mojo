# Goal 84 M2: does mojoui.http_apple keep memory per request? A macOS command-line program (built on Linux for
# arm64-apple-macosx14.0 and linked with ld64.lld, run on the owner's Mac by docs/goals/84-check.py) that sends N GETs
# through AppleTransport (the delegate class, D-9005) and through a copy of the acid test's first version (a completion
# block from objc.data_block, which lives forever), and prints how much malloc'd memory each left behind:
#   FACT new_bytes_per_request <n>   FACT old_bytes_per_request <n>   (malloc_zone_statistics' size_in_use, all zones)
# Then the risky paths (goal 84 review), each with what it kept per request: 100 GETs to PROBE_HANG_URL (a server that
# accepts and never answers: each times out at 300 ms and is cancelled), 400 to PROBE_REFUSED_URL (nothing listening), and a
# burst of 1600 (each after a warm-up of its own kind) on the global concurrent queue (dispatch_apply_f): FACT timeout_ok / refused_ok / burst_ok and *_bytes_per_request.
# Env: PROBE_URL (default http://127.0.0.1:8765/), PROBE_N (200; the check asks 1000), PROBE_WARM (20), PROBE_HANG_URL, PROBE_REFUSED_URL.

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
    for _ in range(10):  # (warm-up, as the GETs above have: one-time growth isn't per request)
        _ = AppleTransport.send(Request.get(0, url).timeout(timeout_ms))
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


def measure(url: String, n: Int, warm: Int, old: Bool, phase: String = "") -> Int:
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
    var name = String("old" if old else "new") + phase  # (new, new_again: each phase its own FACT names)
    print("FACT " + name + "_ok " + String(ok), flush=True)
    print("FACT " + name + "_bytes " + String(after - before), flush=True)
    print("FACT " + name + "_bytes_per_request " + String((after - before) // n), flush=True)
    return (after - before) // n


def _base_done(block: Int, data: Int, response: Int, error: Int) abi("C"):
    """The control's completion: signal the one semaphore (its address in the block's one captured word)."""
    _ = external_call["dispatch_semaphore_signal", Int](Pointer[Int, MutUntrackedOrigin](unsafe_from_address=block_data(block))[])


def base_send(url: String, one: Int, block: Int, sem: Int, timeout_ms: Int = 0) -> Int:
    """The control: the same shared session, one block and one semaphore made once, nothing of ours allocated per request.
    What it keeps per request is Foundation's own (task bookkeeping); the transport is judged by what it keeps beyond this."""
    var pool = pool_push()
    var r = msg(cls("NSURLRequest"), "requestWithURL:", msg(cls("NSURL"), "URLWithString:", ns_string(url)))
    var task = msg(one, "dataTaskWithRequest:completionHandler:", r, block)
    _ = msg(task, "resume")
    if timeout_ms > 0:  # (the same timed wait, cancel and wait again as AppleTransport's timeout)
        var within = external_call["dispatch_time", UInt64](UInt64(0), Int64(timeout_ms) * 1_000_000)
        if external_call["dispatch_semaphore_wait", Int](sem, within) != 0:
            _ = msg(task, "cancel")
            _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(0xFFFFFFFFFFFFFFFF))
    else:
        _ = external_call["dispatch_semaphore_wait", Int](sem, UInt64(0xFFFFFFFFFFFFFFFF))
    external_call["objc_autoreleasePoolPop", NoneType](pool)
    return 200


def base_burst_one(ctx: Int, i: Int) abi("C"):
    """The burst's control: request i through slot i's own block and semaphore (made before the round), its status into
    slot i. ctx: three words, the addresses of the statuses, the blocks and the semaphores."""
    var words = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ctx)
    var statuses = words[]
    var blocks = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ctx + 8)[]
    var sems = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ctx + 16)[]
    var one = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ctx + 24)[]
    var b = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=blocks + 8 * i)[]
    var sm = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=sems + 8 * i)[]
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=statuses + 8 * i)[] = base_send(getenv("PROBE_URL", "http://127.0.0.1:8765/"), one, b, sm)


def median3(a: Int, b: Int, c: Int) -> Int:
    return max(min(a, b), min(max(a, b), c))


def round_of(kind: Int, url: String, n: Int, one: Int, slots: Int, block: Int = 0, sem: Int = 0) -> Tuple[Int, Int]:
    """One round of a case, after the run loop settles: (requests that went as they should, bytes kept per request).
    kind: 0 GETs through AppleTransport, 1 the acid test's block on one shared session, 2 timeouts (cancelled), 3 refused,
    4 a burst on the global concurrent queue."""
    settle()
    var before = in_use()
    var ok = 0
    if kind == 4 or kind == 8:
        if kind == 4:
            cfunc[NoneType]("dispatch_apply_f", n, cfunc("dispatch_get_global_queue", 0, 0), slots, fn_address(burst_one))
        else:
            cfunc[NoneType]("dispatch_apply_f", n, cfunc("dispatch_get_global_queue", 0, 0), block, fn_address(base_burst_one))
        var statuses = slots if kind == 4 else Pointer[Int, MutUntrackedOrigin](unsafe_from_address=block)[]
        for i in range(n):
            if Pointer[Int, MutUntrackedOrigin](unsafe_from_address=statuses + 8 * i)[] == 200:
                ok += 1
    else:
        for _ in range(n):
            if kind == 0:
                ok += 1 if new_send(url) == 200 else 0
            elif kind == 1:
                ok += 1 if old_send(url, one) == 200 else 0
            elif kind == 5:
                ok += base_send(url, one, block, sem) // 200
            elif kind == 6 or kind == 7:
                ok += base_send(url, one, block, sem, 300 if kind == 6 else 0) // 200
            else:
                var resp = AppleTransport.send(Request.get(0, url).timeout(300 if kind == 2 else 5000))
                if resp.status == 0 and (("timed out" in resp.error) if kind == 2 else ("NSURLError" in resp.error)):
                    ok += 1
    settle()
    return (ok, (in_use() - before) // n)


def run_case(name: String, kind: Int, url: String, n: Int, one: Int, slots: Int, block: Int = 0, sem: Int = 0):
    """Three rounds after a warm-up of the same kind; the median of the rounds is what a request keeps (a real leak shows in
    every round, noise flips sign: goal 84 review)."""
    _ = round_of(kind, url, max(n // 10, 5), one, slots, block, sem)  # (warm-up: one-time growth isn't per request)
    var r1 = round_of(kind, url, n, one, slots, block, sem)
    var r2 = round_of(kind, url, n, one, slots, block, sem)
    var r3 = round_of(kind, url, n, one, slots, block, sem)
    print("FACT " + name + "_ok " + String(r1[0] + r2[0] + r3[0]), flush=True)
    print("FACT " + name + "_rounds " + String(r1[1]) + "," + String(r2[1]) + "," + String(r3[1]), flush=True)
    print("FACT " + name + "_bytes_per_request " + String(median3(r1[1], r2[1], r3[1])), flush=True)


@export("mojo_entry")
def entry(argc: c_int, argv: Int) abi("C") -> c_int:
    var url = getenv("PROBE_URL", "http://127.0.0.1:8765/")
    var n = 200
    try:
        n = Int(getenv("PROBE_N", "200"))
    except:
        pass
    print("PROBE: " + String(n) + " GETs a round of " + url, flush=True)
    var config = msg(cls("NSURLSessionConfiguration"), "ephemeralSessionConfiguration")
    var one = msg(msg(cls("NSURLSession"), "sessionWithConfiguration:", config), "retain")
    var slots = List[Int](length=max(n, 1600), fill=0)
    var at = Int(slots.unsafe_ptr())
    var sem = external_call["dispatch_semaphore_create", Int](0)
    var cell = unsafe_alloc[Int](1)  # (made once, kept: the control allocates nothing per request)
    cell.unsafe_write(sem)
    var block = data_block(_base_done, "v32@?0@8@16@24", Int(cell))
    run_case("base", 5, url, n, one, at, block, sem)
    run_case("new", 0, url, n, one, at)
    run_case("old_block", 1, url, n, one, at)
    _ = measure(url, n, 20, True)  # (the acid test's whole way, a session and a block per request: one round, for scale)
    var hang = getenv("PROBE_HANG_URL", "")
    if hang != "":
        run_case("timeout", 2, hang, 100, one, at)
    var refused = getenv("PROBE_REFUSED_URL", "")
    if refused != "":
        run_case("refused", 3, refused, 400, one, at)
    run_case("burst", 4, url, 1600, one, at)
    # the controls for the three risky paths: the same requests with nothing of ours allocated per request
    if hang != "":
        run_case("base_timeout", 6, hang, 100, one, at, block, sem)
    if refused != "":
        run_case("base_refused", 7, refused, 400, one, at, block, sem)
    var statuses = List[Int](length=1600, fill=0)
    var blocks = List[Int](length=1600, fill=0)
    var sems = List[Int](length=1600, fill=0)
    for i in range(1600):  # (made once, before every round: a block and a semaphore per slot)
        sems[i] = external_call["dispatch_semaphore_create", Int](0)
        var c = unsafe_alloc[Int](1)
        c.unsafe_write(sems[i])
        blocks[i] = data_block(_base_done, "v32@?0@8@16@24", Int(c))
    var ctx = List[Int](length=4, fill=0)
    ctx[0] = Int(statuses.unsafe_ptr())
    ctx[1] = Int(blocks.unsafe_ptr())
    ctx[2] = Int(sems.unsafe_ptr())
    ctx[3] = one
    run_case("base_burst", 8, url, 1600, one, at, Int(ctx.unsafe_ptr()), 0)
    _ = len(statuses)
    _ = len(blocks)
    _ = len(sems)
    _ = len(ctx)
    _ = len(slots)
    print("http_apple_probe: ok", flush=True)
    return 0
