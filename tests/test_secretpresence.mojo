# mojoui.secrets.SecretPresence (goal 84, the goal 82 review): a screen asks whether a key is saved and never waits for
# the keyring, even when the keyring hangs (an unlock prompt nobody answers). Linux: fake `secret-tool`s on PATH (slow,
# empty, hanging) and then the real Secret Service under a test service; macOS: the real keychain (a keychain file of the
# test's own, $SECRETS_TEST_KEYCHAIN), since /usr/bin/security can't be faked.
# The bar: every ask()/poll() returns in under 20 ms, and a 10 ms "frame" loop never misses by more than 50 ms while the
# store is slow or stuck.
from std.os import getenv, setenv, makedirs
from std.testing import assert_equal, assert_true, assert_false
from std.sys import CompilationTarget
from mojoui.secrets import SecretStore, SecretPresence, KEY_UNKNOWN, KEY_SAVED, KEY_NONE, KEY_FAILED
from mojoui.shared import put_shared
from mojoui.wake import SLOT_WAKE_WRITE
from mojoui.clock import now_ns
from mojoui import libc

comptime ASK_MS = 20.0
comptime FRAME_GAP_MS = 50.0


def _ms(t0: Int) -> Float64:
    return Float64(now_ns() - t0) / 1e6


def _fake(dir: String, body: String) raises:
    var path = dir + "/secret-tool"
    with open(path, "w") as f:
        f.write("#!/bin/sh\necho run >> " + dir + "/runs\n" + body + "\n")
    _ = libc.chmod(path, 0o755)


def _runs(dir: String) -> Int:
    try:
        return len(open(dir + "/runs", "r").read().splitlines())
    except:
        return 0


def _frames_until(mut p: SecretPresence, store: SecretStore, limit_s: Float64, mut worst: Float64) -> Int:
    """A UI loop: ask + poll every 10 ms until an answer lands (or limit_s); the worst ask/poll time and frame gap kept."""
    var t0 = now_ns()
    var last = now_ns()
    while _ms(t0) < limit_s * 1000:
        var a = now_ns()
        _ = p.ask(store, "api-key")
        _ = p.poll()
        worst = max(worst, _ms(a))
        _ = libc.usleep(10_000)
        var gap = _ms(last)
        last = now_ns()
        worst = max(worst, gap - 10.0)
        if p.state != KEY_UNKNOWN:
            break
    return p.state


def linux_fakes() raises:
    var dir = getenv("SECRETS_FAKE_DIR", "")
    assert_true(dir != "", "SECRETS_FAKE_DIR names a scratch folder")
    makedirs(dir, exist_ok=True)
    _ = setenv("PATH", dir + ":" + getenv("PATH", ""))
    var store = SecretStore("omxcode presence test")
    # a wake pipe, as a host has: the answer must wake it
    var fds = List[Int32](length=2, fill=-1)
    assert_equal(libc.pipe(Int(fds.unsafe_ptr())), 0, "a pipe")
    put_shared(SLOT_WAKE_WRITE, Int(fds[1]) + 1)

    # 1. a slow store (2 s), answering "saved"
    _fake(dir, "sleep 2\nprintf 'sk-fake'")
    var p = SecretPresence()
    var t = now_ns()
    assert_equal(p.ask(store, "api-key"), KEY_UNKNOWN, "not known at once")
    assert_true(_ms(t) < ASK_MS, "ask() didn't wait: " + String(_ms(t)) + " ms")
    assert_true(p.asking(), "a lookup is out")
    var worst = 0.0
    assert_equal(_frames_until(p, store, 6, worst), KEY_SAVED, "the slow store's answer lands")
    assert_true(worst < FRAME_GAP_MS, "frames kept their pace while it was slow (worst " + String(worst) + " ms)")
    assert_equal(_runs(dir), 1, "asked once, not on every frame")
    var pfd = List[Int32](length=2, fill=0)
    pfd[0] = fds[0]
    pfd[1] = 1  # POLLIN
    var ready = libc.poll(Int(pfd.unsafe_ptr()), 1, 1000)
    _ = len(pfd)  # (alive through the call: Mojo frees a value after its last use)
    assert_equal(ready, 1, "the answer woke the host's pipe")
    assert_equal(p.ask(store, "api-key"), KEY_SAVED, "kept: the next rebuild asks nobody")
    assert_equal(_runs(dir), 1, "still once")

    # 2. nothing saved
    _fake(dir, "exit 1")
    p.forget_answer()
    worst = 0.0
    assert_equal(_frames_until(p, store, 5, worst), KEY_NONE, "nothing saved")

    # 3. a store that hangs (an unlock prompt nobody answers): the frames never wait; after its 10 s the answer is FAILED
    _fake(dir, "sleep 30")
    p.forget_answer()
    worst = 0.0
    t = now_ns()
    var st = _frames_until(p, store, 14, worst)
    assert_equal(st, KEY_FAILED, "a stuck store ends as FAILED (after mojoui.process.exchange's 10 s)")
    assert_true(worst < FRAME_GAP_MS, "the frames never waited for the stuck store (worst " + String(worst) + " ms over " + String(Int(_ms(t))) + " ms)")
    var stuck_worst = worst
    var stuck_ms = Int(_ms(t))

    # 4. the app knows better (it just saved): a late answer from an older lookup doesn't overwrite it
    _fake(dir, "sleep 1\nexit 1")
    p.forget_answer()
    _ = p.ask(store, "api-key")
    p.set(True)
    _ = libc.usleep(1_600_000)
    _ = p.poll()
    assert_equal(p.ask(store, "api-key"), KEY_SAVED, "set() wins over a lookup that was out")

    # 5. another item is another question
    _fake(dir, "exit 1")
    worst = 0.0
    var other = SecretStore("omxcode presence test 2")
    var q = 0
    var t5 = now_ns()
    while _ms(t5) < 5000:
        q = p.ask(other, "api-key")
        _ = p.poll()
        if q != KEY_UNKNOWN:
            break
        _ = libc.usleep(10_000)
    assert_equal(q, KEY_NONE, "asked again for another service")

    # 6. a screen closed while its lookup is out: the thread finishes alone (no crash, nothing left behind)
    _fake(dir, "sleep 1\nprintf 'sk-late'")
    for _ in range(20):
        var gone = SecretPresence()
        _ = gone.ask(store, "api-key")
    _ = libc.usleep(2_500_000)
    print("presence fakes: slow ok | none ok | stuck ok (" + String(stuck_ms) + " ms stuck, frames late by " + String(stuck_worst) + " ms at worst) | set wins ok | per item ok | dropped ok")


def real_store() raises:
    var store = SecretStore(getenv("SECRETS_TEST_SERVICE", "omxcode presence " + String(libc.getpid())), getenv("SECRETS_TEST_KEYCHAIN", ""))
    var p = SecretPresence()
    var worst = 0.0
    assert_equal(_frames_until(p, store, 15, worst), KEY_NONE, "nothing saved under a fresh service")
    store.save("api-key", "sk-presence-" + String(now_ns()))
    p.forget_answer()
    assert_equal(_frames_until(p, store, 15, worst), KEY_SAVED, "saved")
    store.forget("api-key")
    p.set(False)
    assert_equal(p.ask(store, "api-key"), KEY_NONE, "removed")
    assert_true(worst < FRAME_GAP_MS, "frames kept their pace (worst " + String(worst) + " ms)")
    print("presence real store:", store.where(), "| none, saved, removed ok | frames worst", worst, "ms")


def main() raises:
    comptime if CompilationTarget.is_linux():
        if getenv("SECRETS_FAKE_DIR", "") != "":
            linux_fakes()
    if getenv("SECRETS_REAL", "1") == "1":
        real_store()
    print("test_secretpresence: all passed")
