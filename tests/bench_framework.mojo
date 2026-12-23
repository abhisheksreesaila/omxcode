# M0 foundational framework benchmark: measures core View/Diff, job-wake latency,
# HTTP keep-alive/pool throughput, and HTTP/SSE wakeup latency.
# Run via: pixi run python scripts/bench_framework.py
from std.os import getenv
from std.sys import size_of
from mojoui.view import View, Node, VStack, HStack, Card, Text, Button, Icon, Spacer, BODY, CAPTION, TITLE, SUBTLE, PROMINENT, SPACE_S, SPACE_M, START, CENTER
from mojoui.diff import diff
from mojoui.look import resolve_layout
from mojoui.app import App, Event, Runtime
from mojoui.http import Http, Request
from mojoui.http_socket import SocketTransport
from mojoui.uijobs import wake_pipe, drain_wakes, start_ui_job
from mojoui.wake import fx_wake_pipe
from mojoui.clock import now_ns
from mojoui import libc
from omxcore import JobBody, JobCtl, JOB_RUNNING
from mojoui.agentchat import AgentChat
from mojoui.agui import Message, ToolCall
from themes.liquid import liquid

comptime GO_ONE = 1
comptime GO_SSE = 2
comptime GOT_ONE = 10
comptime GOT_PIECE = 11
comptime GOT_END = 12


struct TinyJob(JobBody):
    comptime Out = Int
    var work_ns: Int

    def __init__(out self, work_ns: Int):
        self.work_ns = work_ns

    def run(mut self, ctl: JobCtl) raises -> Int:
        var t0 = now_ns()
        while now_ns() - t0 < self.work_ns:
            pass
        return now_ns()


struct HttpBenchApp(App):
    comptime HTTP = True
    var http: Http
    var url: String
    var got_one_ns: Int
    var piece_ns: List[Int]
    var ended: Bool

    def __init__(out self):
        self.http = Http()
        self.url = getenv("HTTP_TEST_URL")
        self.got_one_ns = 0
        self.piece_ns = List[Int]()
        self.ended = False

    def title(self) -> String:
        return "bench"

    def view(self) -> View:
        return Text("bench")

    def update(mut self, e: Event):
        if e.message == GO_ONE:
            self.got_one_ns = 0
            self.http.send(Request.get(GOT_ONE, self.url + "json"))
        elif e.message == GO_SSE:
            self.piece_ns.clear()
            self.ended = False
            self.http.send(Request.get(GOT_PIECE, self.url + "trickle?n=8&ms=15").stream(GOT_END))
        elif e.message == GOT_ONE:
            self.got_one_ns = now_ns()
        elif e.message == GOT_PIECE:
            self.piece_ns.append(now_ns())
        elif e.message == GOT_END:
            self.ended = True

    def requests(mut self) -> List[Request]:
        return self.http.take()


def build_screen(cards: Int, tick: Int) -> View:
    var toolbar = HStack(
        Icon("table", 16),
        Text("Om Explorer", style=TITLE).tag("brand"),
        Spacer(),
        Button("Run", 1, style=PROMINENT, icon="play").tag("run-btn"),
        Button("Export", 2, style=SUBTLE, icon="export").tag("export-btn"),
        Button("Settings", 3, style=SUBTLE, icon="gear").tag("settings-btn"),
        spacing=SPACE_S,
    ).padding(SPACE_S, SPACE_M).align(CENTER).tag("toolbar")
    var rows = List[View]()
    for i in range(cards):
        var label = "Metric #" + String(i) + (": " + String(tick) if i == 0 else ": 12,458.32")
        var card = Card(
            HStack(
                Text("Card " + String(i), style=CAPTION).tag("card-title"),
                Spacer(),
                Button("Edit", 100 + i, style=SUBTLE, icon="rename").tag("card-edit"),
                spacing=SPACE_S,
            ).align(CENTER).fill(),
            HStack(
                Icon("chart-bar", 16),
                Text(label, style=BODY).tag("card-val"),
                Spacer(),
                Text("+4.2%", style=CAPTION).tag("card-delta"),
                spacing=SPACE_S,
            ).align(CENTER).fill(),
            HStack(
                Button("Inspect", 200 + i, style=SUBTLE),
                Button("Pin", 300 + i, style=SUBTLE),
                spacing=SPACE_S,
            ),
            spacing=SPACE_S,
        ).tag("card-" + String(i))
        rows.append(card^)
    var body = VStack(rows, spacing=SPACE_M).padding(SPACE_M).grow().fill()
    var status = HStack(
        Text("Ready · " + String(tick), style=CAPTION).tag("status-text"),
        Spacer(),
        Text("63,344 rows", style=CAPTION).tag("status-rows"),
        spacing=SPACE_S,
    ).padding(SPACE_S, SPACE_M).tag("status-bar")
    return VStack(toolbar, body, status, spacing=0).grow().fill()


def wait_fd_or_timeout(fd: Int, timeout_ms: Int) -> Bool:
    """Wait on wake pipe up to timeout_ms; returns True if pipe woke."""
    var pfd = List[Int32](length=2, fill=0)
    pfd[0] = Int32(fd)
    pfd[1] = 1  # POLLIN
    var n = libc.poll(Int(pfd.unsafe_ptr()), 1, max(timeout_ms, 0))
    _ = len(pfd)
    return n > 0


def median_us(mut vals: List[Float64]) -> Float64:
    sort(vals)
    return vals[len(vals) // 2]


def main() raises:
    var th = liquid(False)
    print("BENCH_NODE_BYTES=" + String(size_of[Node]()))

    # 1. Core View / Diff (338 nodes)
    var sink = 0
    comptime N_VIEW = 300
    var t0 = now_ns()
    for i in range(N_VIEW):
        var v = build_screen(25, i)
        resolve_layout(v, th.look)
        sink += len(v.nodes)
    var view_us = Float64(now_ns() - t0) / Float64(N_VIEW) / 1000.0

    var v1 = build_screen(25, 0)
    var v2 = build_screen(25, 1)
    var v3 = build_screen(26, 1)
    resolve_layout(v1, th.look)
    resolve_layout(v2, th.look)
    resolve_layout(v3, th.look)

    t0 = now_ns()
    for _ in range(N_VIEW):
        var d = diff(v1, v2)
        sink += len(d.patches)
    var diff_patch_us = Float64(now_ns() - t0) / Float64(N_VIEW) / 1000.0

    t0 = now_ns()
    for _ in range(N_VIEW):
        var d = diff(v1, v3)
        sink += len(d.kept)
    var diff_partial_us = Float64(now_ns() - t0) / Float64(N_VIEW) / 1000.0

    print("BENCH_VIEW_338_US=" + String(view_us))
    print("BENCH_DIFF_PATCH_US=" + String(diff_patch_us))
    print("BENCH_DIFF_PARTIAL_US=" + String(diff_partial_us))

    # 2. Job wake pipe latency (end -> wake pipe readable)
    var wake_fd = wake_pipe()
    # Drain any stale bytes
    while wait_fd_or_timeout(wake_fd, 0):
        _ = drain_wakes(wake_fd)
    var job_lat = List[Float64]()
    for _ in range(30):
        var j = start_ui_job(TinyJob(100_000))  # 0.1 ms work
        _ = wait_fd_or_timeout(wake_fd, 1000)
        var woke = now_ns()
        _ = drain_wakes(wake_fd)
        while j.poll() == JOB_RUNNING:
            pass
        var ended = j.result()
        job_lat.append(Float64(max(woke - ended, 0)) / 1000.0)
    print("BENCH_JOB_WAKE_US=" + String(median_us(job_lat)))

    # 3. HTTP sequential throughput & Runtime wakeup latency (requires HTTP_TEST_URL)
    var fx_fd = fx_wake_pipe()
    var url = getenv("HTTP_TEST_URL")
    if url != "":
        # Warmup
        _ = SocketTransport.send(Request.get(0, url + "json"))
        comptime N_HTTP = 100
        t0 = now_ns()
        for _ in range(N_HTTP):
            var r = SocketTransport.send(Request.get(0, url + "json"))
            sink += r.status
        var http_seq_us = Float64(now_ns() - t0) / Float64(N_HTTP) / 1000.0
        print("BENCH_HTTP_SEQ_US=" + String(http_seq_us))

        # Runtime end-to-end single HTTP request (dispatch -> host fx_wake_pipe -> update())
        var rt = Runtime(HttpBenchApp())
        var rt_http_us = List[Float64]()
        var rt_polls = 0
        for _ in range(30):
            while wait_fd_or_timeout(fx_fd, 0):
                _ = drain_wakes(fx_fd)
            var s0 = now_ns()
            _ = rt.dispatch(GO_ONE)
            while rt.app.got_one_ns == 0:
                var w = rt.wake_in(now_ns() // 1000)
                var wait_ms = (w + 999) // 1000 if w >= 0 else 50
                if wait_fd_or_timeout(fx_fd, wait_ms):
                    _ = drain_wakes(fx_fd)
                _ = rt.poll(now_ns() // 1000)
                rt_polls += 1
            rt_http_us.append(Float64(rt.app.got_one_ns - s0) / 1000.0)
        print("BENCH_RT_HTTP_US=" + String(median_us(rt_http_us)))
        print("BENCH_RT_HTTP_POLLS=" + String(rt_polls))

        # Runtime SSE trickle: count spurious idle polls during 8 ticks * 15 ms (~120 ms stream)
        while wait_fd_or_timeout(fx_fd, 0):
            _ = drain_wakes(fx_fd)
        var sse_polls = 0
        var sse_woke_pipe = 0
        _ = rt.dispatch(GO_SSE)
        var sse_start = now_ns()
        while not rt.app.ended and now_ns() - sse_start < 5_000_000_000:
            var w = rt.wake_in(now_ns() // 1000)
            var wait_ms = (w + 999) // 1000 if w >= 0 else 50
            if wait_fd_or_timeout(fx_fd, wait_ms):
                _ = drain_wakes(fx_fd)
                sse_woke_pipe += 1
            _ = rt.poll(now_ns() // 1000)
            sse_polls += 1
        print("BENCH_SSE_PIECES=" + String(len(rt.app.piece_ns)))
        print("BENCH_SSE_POLLS=" + String(sse_polls))
        print("BENCH_SSE_PIPE_WAKES=" + String(sse_woke_pipe))

    # 4. AgentChat 20-message conversation streaming 60 tokens into turn 11
    var chat = AgentChat("http://127.0.0.1:1/agent")
    for k in range(10):
        chat.agent.messages.append(Message("u" + String(k), "user", "Explain the quarterly numbers for region " + String(k), List[ToolCall](), ""))
        var reply = (
            "### Region " + String(k) + " summary\n\n"
            + "Revenue grew **14.2%** to *$4.8M* across `3` active channels; see [report](https://example.com/r" + String(k) + ").\n\n"
            + "- Direct: **+18%** YoY with `0.9%` churn\n"
            + "- Partner: **+11%** YoY across 12 accounts\n"
            + "- Enterprise: **+9%** YoY on annual renewals\n\n"
            + "| Quarter | Revenue | Margin |\n| --- | --- | --- |\n| Q1 | 1.1M | 62% |\n| Q2 | 1.3M | 64% |\n| Q3 | 1.2M | 65% |\n\n"
            + "```mojo\nvar total = rev_q1 + rev_q2 + rev_q3\nprint(total)\n```\n"
        )
        chat.agent.messages.append(Message("a" + String(k), "assistant", reply, List[ToolCall](), ""))
    chat.agent.messages.append(Message("u10", "user", "Summarize all 10 regions.", List[ToolCall](), ""))
    chat.agent.messages.append(Message("a10", "assistant", "", List[ToolCall](), ""))
    chat.agent.running = True
    chat.sync_msg_cache()

    var prev_chat = chat.view()
    comptime N_TOKENS = 60
    var chat_view_ns = 0
    var chat_diff_ns = 0
    for tok in range(N_TOKENS):
        chat.agent.messages[len(chat.agent.messages) - 1].content += " token" + String(tok)
        var ct0 = now_ns()
        var cur = chat.view()
        var ct1 = now_ns()
        var cd = diff(prev_chat, cur)
        var ct2 = now_ns()
        chat_view_ns += ct1 - ct0
        chat_diff_ns += ct2 - ct1
        sink += len(cur.nodes) + len(cd.patches)
        prev_chat = cur^
    print("BENCH_AGENTCHAT_NODES=" + String(len(prev_chat.nodes)))
    print("BENCH_AGENTCHAT_VIEW_US=" + String(Float64(chat_view_ns) / Float64(N_TOKENS) / 1000.0))
    print("BENCH_AGENTCHAT_FRAME_US=" + String(Float64(chat_view_ns + chat_diff_ns) / Float64(N_TOKENS) / 1000.0))

    print("BENCH_SINK=" + String(sink))
