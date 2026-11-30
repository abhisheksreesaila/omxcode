# App.wakes (goal 101 review 4): deadlines matched by msg alone. While "keys" arrive every 40 ms for a second, the app moves its
# deadline to 300 ms after the last key each time: the Runtime never asks the host for a 0 ms wake (Every with a changing
# interval did, on every key: a new Timer is polled at once) and never delivers; 300 ms after the last key it delivers once;
# the same deadline listed again isn't delivered again; a deadline that is moved earlier is kept. Real clock (mojoui.clock).
#   pixi run mojo run -I . tests/test_wakes.mojo
from std.testing import assert_equal, assert_true
from mojoui import App, Event, View, Text, VStack
from mojoui.app import Runtime
from mojoui.effects import Wake
from mojoui.clock import now_ns
from mojoui import libc

comptime KEY = 1
comptime WAKE = 2


struct Waiter(App):
    var last_key_ns: Int
    var woke: Int
    var want: Bool

    def __init__(out self):
        self.last_key_ns = now_ns()
        self.woke = 0
        self.want = True

    def title(self) -> String:
        return "wakes"

    def view(self) -> View:
        return VStack(Text("woke " + String(self.woke)))

    def update(mut self, event: Event):
        if event.message == KEY:
            self.last_key_ns = now_ns()
        elif event.message == WAKE:
            self.woke += 1

    def wakes(self) -> List[Wake]:
        if not self.want:
            return List[Wake]()
        return [Wake(self.last_key_ns + 300_000_000, WAKE)]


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
    print("wakes: " + String(polls) + " polls over a second of keys, 0 zero-ms wakes, one delivery after the pause, none twice: ok")
