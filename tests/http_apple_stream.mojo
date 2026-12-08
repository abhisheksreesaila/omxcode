# Goal 106 (Mac race): does mojoui.http_apple's stream() hand a slow server-sent-event stream on piece by piece, as the
# socket transport does? A macOS command-line program (built on the Mac with -D MOJOUI_APPLE_HTTP, run there by
# docs/goals/106/apple_stream.py against a Python server that sends one event every STREAM_GAP ms). A worker thread
# streams the URL into a Sink (mojoui.effects' own list); the main thread watches that list and prints when each piece
# arrived, from the request's start:
#   PIECE <run> <k> <ms> <data>      FACT <run>_pieces <n>  FACT <run>_first_ms  FACT <run>_last_ms  FACT <run>_end_ms
#   FACT <run>_status  ERROR <run> <why>
# Run "full" reads the whole stream; run "cancel" sets the app's cancel flag after its second piece (FACT cancel_after_ms:
# how long stream() took to return after it, its 50 ms slices).
# Env: STREAM_URL (default http://127.0.0.1:8771/).

from std.atomic import Atomic
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from mojoui.http import Request, Response, Sink, Piece, new_node, S_CANCEL, S_HEAD
from mojoui.http_apple import AppleTransport
from mojoui.clock import now_ns
from mojoui import libc

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
comptime W_DONE = 5  # (the probe's own words, after mojoui.http's S_CANCEL and S_HEAD)
comptime W_STATUS = 6
comptime WORDS = 8


def _word(words: Int, k: Int) -> _P:
    return _P(unsafe_from_address=words + 8 * k)


def _work(p: libc.ThreadArg) -> libc.ThreadArg:
    var words = Int(p)
    var url = getenv("STREAM_URL", "http://127.0.0.1:8771/")
    var sink = Sink(words, Int(_A.load(_word(words, S_HEAD))))
    var r = AppleTransport.stream(Request.get(0, url), sink)
    if r.error != "":
        print("ERROR", "stream", r.error)
    _A.store(_word(words, W_STATUS), Int64(r.status))
    _A.store(_word(words, W_DONE), 1)
    return libc.null_arg()


def run(name: String, cancel_after: Int):
    var words = Int(unsafe_alloc[Int64](WORDS))
    for k in range(WORDS):
        _A.store(_word(words, k), 0)
    var head = new_node(0)
    _A.store(_word(words, S_HEAD), Int64(head))
    var t0 = now_ns()
    var tid = List[Int](length=1, fill=0)
    _ = libc.pthread_create[_work](words, Int(tid.unsafe_ptr()))
    var node = head
    var n = 0
    var first = -1.0
    var last = -1.0
    var cancelled_at = -1
    while True:
        var done = _A.load(_word(words, W_DONE)) != 0  # (read before the list: a piece linked before done is seen below)
        var nxt = Int(_A.load(_word(node, 0)))
        while nxt != 0:
            node = nxt
            n += 1
            var ms = Float64(now_ns() - t0) / 1e6
            if first < 0:
                first = ms
            last = ms
            var pp = Pointer[Piece, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(node, 1))))
            print("PIECE", name, n, String(Int(ms)), pp[].data)
            if cancel_after > 0 and n == cancel_after and cancelled_at < 0:
                _A.store(_word(words, S_CANCEL), 1)
                cancelled_at = now_ns()
            nxt = Int(_A.load(_word(node, 0)))
        if done:
            break
        _ = libc.usleep(1000)
    var end = now_ns()
    _ = libc.pthread_join(tid[0])
    _ = len(tid)
    print("FACT", name + "_pieces", n)
    print("FACT", name + "_first_ms", Int(first))
    print("FACT", name + "_last_ms", Int(last))
    print("FACT", name + "_end_ms", Int(Float64(end - t0) / 1e6))
    print("FACT", name + "_status", Int(_A.load(_word(words, W_STATUS))))
    if cancelled_at > 0:
        print("FACT", "cancel_after_ms", Int(Float64(end - cancelled_at) / 1e6))
    # (the probe exits next: its nodes and pieces go with the process)


def main():
    run("full", 0)
    run("cancel", 2)
