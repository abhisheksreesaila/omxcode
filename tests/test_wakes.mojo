# App.wakes (goal 101 review 4): deadlines matched by msg alone. While "keys" arrive every 40 ms for a second, the app moves its
# deadline to 300 ms after the last key each time: the Runtime never asks the host for a 0 ms wake (Every with a changing
# interval did, on every key: a new Timer is polled at once) and never delivers; 300 ms after the last key it delivers once;
# the same deadline listed again isn't delivered again; a deadline that is moved earlier is kept. Real clock (mojoui.clock).
#   pixi run mojo run -I . tests/test_wakes.mojo
from std.testing import assert_equal, assert_true
from mojoui import App, Event, View, Text, VStack
from mojoui.app import Runtime
from mojoui.effects import Wake, Every
from mojoui.clock import now_ns
from mojoui import libc

comptime KEY = 1
comptime WAKE = 2


comptime TICK = 3


struct Waiter(App):
    var last_key_ns: Int
    var woke: Int
    var want: Bool
    var at: Int  # a fixed deadline (-1: 300 ms after the last key)
    var tick_every: Int  # an Every alongside (0: none)
    var tick_cancels: Bool  # its tick withdraws the wake (review 5: a stale wake in the same poll)
    var ticks: Int

    def __init__(out self):
        self.last_key_ns = now_ns()
        self.woke = 0
        self.want = True
        self.at = -1
        self.tick_every = 0
        self.tick_cancels = False
        self.ticks = 0

    def title(self) -> String:
        return "wakes"

    def view(self) -> View:
        return VStack(Text("woke " + String(self.woke)))

    def update(mut self, event: Event):
        if event.message == KEY:
            self.last_key_ns = now_ns()
        elif event.message == WAKE:
            self.woke += 1
        elif event.message == TICK:
            self.ticks += 1
            if self.tick_cancels:
                self.want = False

    def wakes(self) -> List[Wake]:
        if not self.want:
            return List[Wake]()
        return [Wake(self.at if self.at >= 0 else self.last_key_ns + 300_000_000, WAKE)]

    def every(self) -> List[Every]:
        if self.tick_every > 0:
            return [Every(self.tick_every, TICK)]
        return List[Every]()


def us() -> Int:
    return now_ns() // 1000


def main() raises:
    var rt = Runtime[Waiter](Waiter())
    rt.take_effects()
    var zero_waits = 0
    var polls = 0
    var t0 = now_ns()
    while now_ns() - t0 < 1_000_000_000:  # (a second of typing: a key every 40 ms)
        _ = rt.dispatch(KEY)
        var w = rt.wake_in(us())
        if w == 0:
            zero_waits += 1
        assert_true(w >= 250_000, "the wake waits for the pause, not the key (" + String(w) + " us)")
        _ = rt.poll(us())
        polls += 1
        _ = libc.usleep(40_000)
    assert_equal(zero_waits, 0, "no 0 ms wake during typing")
    assert_equal(rt.app.woke, 0, "nothing delivered while keys kept coming")
    var w = rt.wake_in(us())
    _ = libc.usleep(w + 5_000)
    _ = rt.poll(us())
    assert_equal(rt.app.woke, 1, "delivered once after the pause")
    _ = libc.usleep(50_000)
    _ = rt.poll(us())
    rt.take_effects()
    assert_equal(rt.app.woke, 1, "the same deadline isn't delivered again")
    assert_equal(rt.wake_in(us()), -1, "nothing armed for a deadline already delivered")
    rt.app.want = False
    rt.take_effects()
    assert_true(not rt.busy(), "no wake when the app lists none")
    # (review 5, D-8992) the same deadline listed again after the app stopped listing it: it fires (no input moved it)
    rt.app.want = True
    rt.take_effects()
    assert_true(rt.wake_in(us()) >= 0, "re-armed at the same time once it was unlisted")
    _ = rt.poll(us())
    assert_equal(rt.app.woke, 2, "the same deadline, unlisted then listed again, fires again")
    # a deadline moved earlier fires at the earlier time
    var r2 = Runtime[Waiter](Waiter())
    r2.app.at = now_ns() + 2_000_000_000
    r2.take_effects()
    r2.app.at = now_ns() + 100_000_000
    r2.take_effects()
    var w2 = r2.wake_in(us())
    assert_true(w2 <= 100_000, "moved earlier: the wait follows it (" + String(w2) + " us)")
    _ = libc.usleep(w2 + 5_000)
    _ = r2.poll(us())
    assert_equal(r2.app.woke, 1, "delivered at the earlier time")
    # (review 5, D-8994) an Every whose tick, in the same poll, withdraws a Wake that is also due: the Wake isn't delivered
    var r3 = Runtime[Waiter](Waiter())
    r3.app.at = now_ns() + 50_000_000
    r3.app.tick_every = 30
    r3.app.tick_cancels = True
    r3.take_effects()
    _ = r3.poll(us())  # (starts the Every)
    _ = libc.usleep(80_000)  # (both due now)
    _ = r3.poll(us())
    assert_true(r3.app.ticks >= 1, "the tick came")
    assert_equal(r3.app.woke, 0, "the wake its tick withdrew isn't delivered")
    # a deadline 500 ns away rounds up to 1 µs, never 0 (an early poll)
    var r4 = Runtime[Waiter](Waiter())
    var t4 = now_ns()
    r4.app.at = t4 + 1_000_000_000
    r4.take_effects()
    assert_equal(r4.wake_wait_us(t4 + 1_000_000_000 - 500), 1, "rounded up")
    var both = r4.wake_and_timer_in(us())
    assert_equal(both[0], both[1], "one clock reading: the next wake is the timer's (GTK's priority)")
    print("wakes: " + String(polls) + " polls over a second of keys, 0 zero-ms wakes, one delivery after the pause, none twice; re-armed at the same time after unlisting, moved earlier, a stale wake withdrawn in the same poll, rounding: ok")
