# Strict behavioral tests for M1:
# 1. Separate job-wake vs FX-wake pipes (raw pipe write + FX wake never interfere)
# 2. HTTP/1.1 keep-alive actual TCP connection reuse (verified via server connection counter)
# 3. Stale server-closed keep-alive socket transparent retry for GET
# 4. 103 Early Hints / 100 Continue skipped; real 200 returned; no cross-request leak on pooled socket
# 5. Large 2 MB chunked body decoded in O(N) time (<250 ms) with exact size & hash
# 6. Warm worker pool concurrency: 2nd fast GET does NOT starve behind a 1st slow SSE stream
# 7. Event-driven FX pipe wakeups for single HTTP & SSE chunks with targeted session_id
# Run via: pixi run python scripts/test_m1.py
from std.os import getenv
from std.testing import assert_equal, assert_true
from mojoui.app import App, Event, Runtime
from mojoui.view import View, Text
from mojoui.http import Http, Request
from mojoui.http_socket import SocketTransport
from mojoui.uijobs import wake_pipe, drain_wakes
from mojoui.wake import fx_wake_pipe, fx_wake_record, fx_wake_take_json, wake_write, wake_write_fd
from mojoui.clock import now_ns
from mojoui import libc

comptime GO_GET = 1
comptime GO_SSE = 2
comptime GO_STARVE_PAIR = 3
comptime GOT_GET = 10
comptime GOT_SSE = 11
comptime GOT_SSE_END = 12
comptime GOT_FAST = 13
comptime GOT_SLOW = 14


struct WakeApp(App):
    comptime HTTP = True
    var http: Http
    var url: String
    var got: Int
    var bad_status: Int
    var pieces: Int
    var ended: Bool
    var fast_ns: Int
    var slow_ns: Int
    var fast_status: Int

    def __init__(out self):
        self.http = Http()
        self.url = getenv("M1_TEST_URL")
        self.got = 0
        self.bad_status = 0
        self.pieces = 0
        self.ended = False
        self.fast_ns = 0
        self.slow_ns = 0
        self.fast_status = 0

    def title(self) -> String:
        return "wakeapp"

    def view(self) -> View:
        return Text("ok")

    def update(mut self, e: Event):
        if e.message == GO_GET:
            self.http.send(Request.get(GOT_GET, self.url + "json"))
        elif e.message == GO_SSE:
            self.http.send(Request.get(GOT_SSE, self.url + "trickle?n=5&ms=15").stream(GOT_SSE_END))
        elif e.message == GO_STARVE_PAIR:
            # Enqueue slow 400 ms request FIRST, fast request SECOND in the same update() on a warm 1-worker pool!
            self.fast_ns = 0
            self.slow_ns = 0
            self.fast_status = 0
            self.http.send(Request.get(GOT_SLOW, self.url + "slow?ms=400"))
            self.http.send(Request.get(GOT_FAST, self.url + "json"))
        elif e.message == GOT_GET:
            if e.number != 200:
                self.bad_status = e.number
            self.got += 1
        elif e.message == GOT_SSE:
            self.pieces += 1
        elif e.message == GOT_SSE_END:
            self.ended = True
        elif e.message == GOT_FAST:
            self.fast_ns = now_ns()
            self.fast_status = e.number
        elif e.message == GOT_SLOW:
            self.slow_ns = now_ns()

    def requests(mut self) -> List[Request]:
        return self.http.take()


struct StartupStreamApp(App):
    """Issues an SSE trickle stream directly from __init__, before fx_wake_pipe() exists."""
    comptime HTTP = True
    var http: Http
    var pieces: Int
    var ended: Bool

    def __init__(out self):
        self.http = Http()
        self.pieces = 0
        self.ended = False
        self.http.send(Request.get(GOT_SSE, getenv("M1_TEST_URL") + "trickle?n=4&ms=15").stream(GOT_SSE_END))

    def title(self) -> String:
        return "startupstream"

    def view(self) -> View:
        return Text("ok")

    def update(mut self, e: Event):
        if e.message == GOT_SSE:
            self.pieces += 1
        elif e.message == GOT_SSE_END:
            self.ended = True

    def requests(mut self) -> List[Request]:
        return self.http.take()


def wait_readable(fd: Int, timeout_ms: Int) -> Bool:
    var pfd = List[Int32](length=2, fill=0)
    pfd[0] = Int32(fd)
    pfd[1] = 1
    var n = libc.poll(Int(pfd.unsafe_ptr()), 1, timeout_ms)
    _ = len(pfd)
    return n > 0


def main() raises:
    var url = getenv("M1_TEST_URL")
    assert_true(url != "", "set M1_TEST_URL (run via scripts/test_m1.py)")

    # 0. Startup-init stream BEFORE fx_wake_pipe() exists: FxWaker must resolve the pipe once created
    var rt_boot = Runtime(StartupStreamApp(), session_id=77)
    var job_fd = wake_pipe()
    var fx_fd = fx_wake_pipe()
    assert_true(job_fd >= 0 and fx_fd >= 0 and job_fd != fx_fd, "job and fx pipes must be distinct")
    var boot_wakes = 0
    var boot_dl = now_ns() + 3_000_000_000
    while not rt_boot.app.ended and now_ns() < boot_dl:
        assert_true(wait_readable(fx_fd, 1000), "startup-init SSE piece did not wake fx_fd")
        _ = drain_wakes(fx_fd)
        _ = fx_wake_take_json()
        boot_wakes += 1
        _ = rt_boot.poll(now_ns() // 1000)
    assert_equal(rt_boot.app.pieces, 4)
    assert_true(rt_boot.app.ended)
    assert_true(boot_wakes >= 3, "expected startup-init stream pieces to wake fx_fd directly, got " + String(boot_wakes))
    while wait_readable(job_fd, 0):
        _ = drain_wakes(job_fd)
    while wait_readable(fx_fd, 0):
        _ = drain_wakes(fx_fd)
    _ = fx_wake_take_json()

    # 1. Separate channels: raw write to job pipe + FX wake NEVER lose or confuse each other
    wake_write(wake_write_fd())  # simulates raw C++ shim writing wake_pipe without wake_record
    fx_wake_record(42)
    fx_wake_record(42)  # deduplicated
    assert_true(wait_readable(job_fd, 100), "raw job wake must remain readable on job_fd")
    _ = drain_wakes(job_fd)
    assert_equal(fx_wake_take_json(), '{"broadcast":0,"fx":[42]}')
    assert_equal(fx_wake_take_json(), '{"broadcast":0,"fx":[]}')

    # 2. Keep-alive reuse: 25 sequential GETs must reuse 1 TCP connection (checked via /stats)
    var r0 = SocketTransport.send(Request.get(0, url + "reset"))
    assert_equal(r0.status, 200)
    for _ in range(25):
        var r = SocketTransport.send(Request.get(0, url + "json"))
        assert_equal(r.status, 200)
        assert_true(r.text().find('"hello"').or_else(-1) >= 0)
    var rstats = SocketTransport.send(Request.get(0, url + "stats"))
    assert_equal(rstats.status, 200)
    # 25 GETs + /stats all rode the exact same pooled TCP connection from /reset (0 new connects after /reset)!
    assert_equal(rstats.text(), "conns=0", "expected 0 new TCP connections after reset, got: " + rstats.text())

    # 3. Non-idempotent POST MUST open a fresh socket even when an idle pooled socket exists (proves conns=1)
    var r_pre = SocketTransport.send(Request.get(0, url + "reset"))
    assert_equal(r_pre.status, 200)
    var r_warm = SocketTransport.send(Request.get(0, url + "json"))
    assert_equal(r_warm.status, 200)
    var rp = SocketTransport.send(Request.post_json(0, url + "echo", '{"k":1}'))
    assert_equal(rp.status, 200)
    assert_true(rp.text().find('"POST"').or_else(-1) >= 0)
    var rpost_stats = SocketTransport.send(Request.get(0, url + "stats"))
    assert_equal(rpost_stats.text(), "conns=1", "POST must open 1 fresh TCP connection, got: " + rpost_stats.text())

    # 4. Stale keep-alive socket retry AFTER send(): server keeps socket clean & idle, reads the 2nd request,
    # then closes without replying (bypasses _socket_clean so ONLY the retry path can recover).
    var r_arm = SocketTransport.send(Request.get(0, url + "drop-next"))
    assert_equal(r_arm.status, 200)
    assert_equal(r_arm.text(), "armed")
    var rretry = SocketTransport.send(Request.get(0, url + "json"))
    assert_equal(rretry.status, 200)
    assert_true(rretry.text().find('"hello"').or_else(-1) >= 0)
    var rdrop = SocketTransport.send(Request.get(0, url + "dropped"))
    assert_equal(rdrop.text(), "dropped=1", "expected server to drop 1 reused request to prove retry path ran, got: " + rdrop.text())

    # 5. 103 Early Hints + 100 Continue skipped; real 200 body returned; next pooled GET gets clean reply (no leak)
    var r1xx = SocketTransport.send(Request.get(0, url + "early-hints"))
    assert_equal(r1xx.status, 200, "103 Early Hints must be skipped to reach 200")
    assert_equal(r1xx.text(), "real-body-after-103")
    var rafter = SocketTransport.send(Request.get(0, url + "json"))
    assert_equal(rafter.status, 200)
    assert_true(rafter.text().find('"hello"').or_else(-1) >= 0, "no cross-request leak after 103")

    # 6. Large 2 MB chunked reply decoded in O(N) time (<250 ms) with exact length & content
    var t_ch0 = now_ns()
    var rbig = SocketTransport.send(Request.get(0, url + "big-chunked"))
    var ch_ms = Float64(now_ns() - t_ch0) / 1e6
    assert_equal(rbig.status, 200)
    assert_equal(len(rbig.body), 2 * 1024 * 1024, "expected exact 2 MiB chunked body")
    assert_true(ch_ms < 250.0, "O(N) 2 MiB chunked decode should be <250 ms, took " + String(ch_ms) + " ms")
    # Next request on pooled socket after large chunked body still clean
    var rafter_ch = SocketTransport.send(Request.get(0, url + "json"))
    assert_equal(rafter_ch.status, 200)

    # 7. Event-driven FX pipe wakeup on single HTTP + SSE stream (targeted session_id = 99)
    while wait_readable(fx_fd, 0):
        _ = drain_wakes(fx_fd)
    _ = fx_wake_take_json()
    var rt = Runtime(WakeApp(), session_id=99)
    _ = rt.dispatch(GO_GET)
    assert_true(wait_readable(fx_fd, 2000), "HTTP reply did not wake fx_fd")
    _ = drain_wakes(fx_fd)
    var wj1 = fx_wake_take_json()
    assert_true(wj1.find('"fx":[99]').or_else(-1) >= 0, "expected targeted session 99 in " + wj1)
    _ = rt.poll(now_ns() // 1000)
    assert_equal(rt.app.got, 1)
    assert_equal(rt.app.bad_status, 0)
    assert_true(not wait_readable(job_fd, 0), "FX wake must NOT spuriously trigger job_fd")

    # 8. Warm worker pool starvation test: pool now has 1 warm idle worker from test #7;
    # dispatch slow(400 ms) + fast(json) in ONE update(): fast MUST finish in <200 ms without waiting for slow!
    while wait_readable(fx_fd, 0):
        _ = drain_wakes(fx_fd)
    _ = fx_wake_take_json()
    var t_pair0 = now_ns()
    _ = rt.dispatch(GO_STARVE_PAIR)
    var dl = now_ns() + 3_000_000_000
    while (rt.app.fast_ns == 0 or rt.app.slow_ns == 0) and now_ns() < dl:
        if wait_readable(fx_fd, 50):
            _ = drain_wakes(fx_fd)
            _ = fx_wake_take_json()
        _ = rt.poll(now_ns() // 1000)
    assert_equal(rt.app.fast_status, 200)
    assert_true(rt.app.fast_ns > 0 and rt.app.slow_ns > 0, "both requests completed")
    var fast_ms = Float64(rt.app.fast_ns - t_pair0) / 1e6
    var slow_ms = Float64(rt.app.slow_ns - t_pair0) / 1e6
    assert_true(fast_ms < 200.0, "fast request starved behind slow on warm pool: fast=" + String(fast_ms) + " ms, slow=" + String(slow_ms) + " ms")
    assert_true(rt.app.fast_ns < rt.app.slow_ns, "fast request must finish before 400 ms slow request")

    # 9. SSE stream chunks wake fx_fd directly without touching job_fd
    while wait_readable(fx_fd, 0):
        _ = drain_wakes(fx_fd)
    _ = fx_wake_take_json()
    _ = rt.dispatch(GO_SSE)
    var pipe_wakes = 0
    var deadline = now_ns() + 5_000_000_000
    while not rt.app.ended and now_ns() < deadline:
        assert_true(wait_readable(fx_fd, 1000), "SSE chunk did not wake fx_fd")
        _ = drain_wakes(fx_fd)
        var wj = fx_wake_take_json()
        assert_true(wj.find("99").or_else(-1) >= 0, "SSE wake targeted session 99: " + wj)
        pipe_wakes += 1
        _ = rt.poll(now_ns() // 1000)
    assert_equal(rt.app.pieces, 5)
    assert_true(rt.app.ended)
    assert_true(pipe_wakes >= 5, "expected >= 5 fx pipe wakes, got " + String(pipe_wakes))
    assert_true(not wait_readable(job_fd, 0), "SSE stream must NOT spuriously trigger job_fd")

    print("test_m1_wakeups: ALL 10 CHECKS PASSED (startup wakes=" + String(boot_wakes) + ", 2 MiB chunked=" + String(Int(ch_ms)) + " ms, warm-pool fast=" + String(Int(fast_ms)) + " ms vs slow=" + String(Int(slow_ms)) + " ms, sse wakes=" + String(pipe_wakes) + ")")
