# mojoui.secrets: one small secret (an API key, a token) kept in the system's own secret store, never in a plain file
# (goal 82 M6). Linux: the Secret Service (GNOME Keyring, KWallet) through libsecret's own `secret-tool`; macOS: the login
# keychain through `security`. The value goes to the tool on its stdin and comes back on its stdout, both through pipes
# (mojoui.process.exchange): never on a command line (where `ps` would show it), never in a file, never in an error
# message or a log line.
#
#   var store = SecretStore("Personal Note AI")
#   store.save("api-key", key)            # raises with a reason (no keyring running, the keychain locked), never the key
#   var key = store.load("api-key")       # "" when nothing is saved
#   store.has("api-key"); store.forget("api-key")
#
# Every call above waits for the store's tool (up to 10 s: an unlock prompt). A window must never wait (goal 84, the goal
# 82 review: Settings → AI asked `has` on each rebuild, on the UI thread). For a screen, ask through SecretPresence: the
# lookup runs on a thread of its own, the answer is kept, and the host is woken when it lands (App.jobs_message):
#
#   var key = SecretPresence()                     # one per screen, kept in the app's state
#   key.ask(store, "api-key")                      # never waits: KEY_SAVED, KEY_NONE, KEY_FAILED, or KEY_UNKNOWN (asking)
#   on App.jobs_message:  if key.poll(): rebuild   # the answer landed
#   after a save or a removal the app knows:  key.set(True / False)
#
# Why the tools and not the C APIs: libsecret's store/lookup calls are C varargs (attribute pairs ending in NULL), which
# Mojo's FFI can't call, and the keychain's SecItem calls take CFDictionaries of framework constants; both tools are
# shipped with the store itself (libsecret's package; macOS), so the trusted code that talks to the store is the store's
# own (D-8701). Windows, Android, iPhone, the web: not built (save raises "no secret store on this host").

from mojoui.process import exchange, Exchanged
from std.sys import CompilationTarget
from std.atomic import Atomic
from std.memory import Pointer
from std.memory.alloc import unsafe_alloc
from mojoui.wake import UIWaker
from mojoui import libc

comptime KEY_UNKNOWN = 0  # not known yet (a lookup is out, or none was asked for)
comptime KEY_SAVED = 1
comptime KEY_NONE = 2
comptime KEY_FAILED = 3  # the store didn't answer (no tool, no keyring running, a prompt left unanswered for 10 s)

comptime _MAX = 4096  # a key, a token: never a document


def _printable(value: String) -> Bool:
    for b in value.as_bytes():
        if b < 0x20 or b == 0x7F:
            return False
    return True


def _mac_quoted(value: String) raises -> String:
    """A word for `security -i`'s own command reader: double-quoted; a value with a quote or a backslash in it is refused
    (keys and tokens never have one) rather than escaped in a way the reader might read differently."""
    for b in value.as_bytes():
        if b == UInt8(ord('"')) or b == UInt8(ord("\\")):
            raise Error("the value has a quote or a backslash, which this store can't take")
    return '"' + value + '"'


struct SecretStore(Copyable, Movable):
    var service: String  # the app's name for its secrets ("Personal Note AI"): the item's service / attribute
    var keychain: String  # macOS: a keychain file instead of the login keychain ("": the login one); a test's own, unlocked

    def __init__(out self, service: String, keychain: String = ""):
        self.service = service
        self.keychain = keychain

    def where(self) -> String:
        """Where the secrets go, in words for a settings page."""
        comptime if CompilationTarget.is_linux():
            return "the system keyring (Secret Service)"
        elif CompilationTarget.is_macos():
            return ("the keychain " + self.keychain) if self.keychain != "" else "the login keychain"
        else:
            return "nowhere: no secret store on this host"

    def save(self, account: String, value: String) raises:
        if value == "" or value.byte_length() > _MAX or not _printable(value):
            raise Error("that doesn't look like a key (empty, too long, or with a line break in it)")
        var r: Exchanged
        comptime if CompilationTarget.is_linux():
            r = exchange(["secret-tool", "store", "--label=" + self.service + " (" + account + ")", "service", self.service, "account", account], value)
            if r.code != 0:
                raise Error("the keyring didn't take it (is a Secret Service such as GNOME Keyring running and unlocked?)" if r.code > 0 else "secret-tool isn't installed (it comes with libsecret)")
        elif CompilationTarget.is_macos():
            var line = "add-generic-password -U -s " + _mac_quoted(self.service) + " -a " + _mac_quoted(account) + " -w " + _mac_quoted(value) + ((" " + _mac_quoted(self.keychain)) if self.keychain != "" else "") + "\n"
            r = exchange(["/usr/bin/security", "-i"], line)
            if r.code != 0 or not self.has(account):
                raise Error("the login keychain didn't take it (is it locked? unlock it in Keychain Access, or sign in at the Mac)")
        else:
            raise Error("no secret store on this host")

    def load(self, account: String) raises -> String:
        """The saved value, or "" when there is none. Raises only when the store can't be asked."""
        var r: Exchanged
        comptime if CompilationTarget.is_linux():
            r = exchange(["secret-tool", "lookup", "service", self.service, "account", account], "")
            if r.code < 0:
                raise Error("secret-tool isn't installed (it comes with libsecret), or the keyring didn't answer")
        elif CompilationTarget.is_macos():
            var argv: List[String] = ["/usr/bin/security", "find-generic-password", "-s", self.service, "-a", account, "-w"]
            if self.keychain != "":
                argv.append(self.keychain)
            r = exchange(argv, "")
            if r.code < 0:
                raise Error("the keychain didn't answer")
        else:
            raise Error("no secret store on this host")
        if r.code != 0:
            return ""
        var v = r.out
        while v.endswith("\n") or v.endswith("\r"):
            var cut = String(v[byte = 0 : v.byte_length() - 1])
            v = cut^
        return v^

    def has(self, account: String) -> Bool:
        try:
            return self.load(account) != ""
        except:
            return False

    def forget(self, account: String) raises:
        """Removes the saved value (nothing saved: no error)."""
        var r: Exchanged
        comptime if CompilationTarget.is_linux():
            r = exchange(["secret-tool", "clear", "service", self.service, "account", account], "")
        elif CompilationTarget.is_macos():
            var argv: List[String] = ["/usr/bin/security", "delete-generic-password", "-s", self.service, "-a", account]
            if self.keychain != "":
                argv.append(self.keychain)
            r = exchange(argv, "")
        else:
            raise Error("no secret store on this host")
        if r.code < 0:
            raise Error("the secret store didn't answer")
        if self.has(account):
            raise Error("the secret store kept it")


# ---- SecretPresence: is a secret saved, asked without ever waiting (goal 84) ----------------------------------------

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
comptime _W_REFS = 0  # 2 while both the screen and the thread hold the cell; whoever brings it to 0 frees it
comptime _W_STATE = 1  # KEY_UNKNOWN until the thread writes its answer
comptime _W_SERVICE = 2  # NUL-terminated copies the thread reads (the screen's strings may be gone by then)
comptime _W_ACCOUNT = 3
comptime _W_KEYCHAIN = 4
comptime _W_FD = 5  # the UIWaker's values, found on the UI thread
comptime _W_TARGET = 6
comptime _WORDS = 7


def _word(cell: Int, k: Int) -> _P:
    return _P(unsafe_from_address=cell + 8 * k)


def _copy_c(s: String) -> Int:
    var n = s.byte_length()
    var p = unsafe_alloc[UInt8](n + 1)
    var src = s.unsafe_ptr()
    for i in range(n):
        p[i] = src[i]
    p[n] = 0
    return Int(p)


def _from_c(addr: Int) -> String:
    var out = List[UInt8]()
    var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr)
    var k = 0
    while p[k] != 0:
        out.append(p[k])
        k += 1
    return String(unsafe_from_utf8=out)


def _release(cell: Int):
    if cell == 0:
        return
    if _A.fetch_add(_word(cell, _W_REFS), -1) == 1:
        for k in [_W_SERVICE, _W_ACCOUNT, _W_KEYCHAIN]:
            Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(cell, k)))).unsafe_free()
        _P(unsafe_from_address=cell).unsafe_free()


def _lookup(p: libc.ThreadArg) -> libc.ThreadArg:
    """The thread: one `has` (it may wait for the store as long as it likes), the answer stored, the host woken."""
    var cell = Int(p)
    var store = SecretStore(_from_c(Int(_A.load(_word(cell, _W_SERVICE)))), _from_c(Int(_A.load(_word(cell, _W_KEYCHAIN)))))
    var account = _from_c(Int(_A.load(_word(cell, _W_ACCOUNT))))
    var answer = KEY_FAILED
    try:
        answer = KEY_SAVED if store.load(account) != "" else KEY_NONE
    except:
        pass
    _A.store(_word(cell, _W_STATE), Int64(answer))
    var waker = UIWaker(Int(_A.load(_word(cell, _W_FD))), Int(_A.load(_word(cell, _W_TARGET))))
    _release(cell)  # (before the wake: the screen may free its half as soon as it looks)
    waker.wake()
    return libc.null_arg()


struct SecretPresence(Movable):
    """Whether a secret is saved, for a screen that draws it on every rebuild: asked on a thread, kept once known."""
    var state: Int  # the last answer (KEY_UNKNOWN until one lands)
    var _cell: Int  # the lookup that's out (0: none)
    var _for: String  # which store and account the answer is about (service, keychain, account)

    def __init__(out self):
        self.state = KEY_UNKNOWN
        self._cell = 0
        self._for = ""

    def __del__(deinit self):
        _release(self._cell)

    def asking(self) -> Bool:
        return self._cell != 0

    def ask(mut self, store: SecretStore, account: String) -> Int:
        """The answer as known now; when none is (or it was about another item), a lookup starts on a thread of its own.
        Never waits for the store."""
        var which = store.service + "\n" + store.keychain + "\n" + account
        if which != self._for:
            self._drop()
            self.state = KEY_UNKNOWN
            self._for = which
        _ = self.poll()
        if self.state != KEY_UNKNOWN or self._cell != 0:
            return self.state
        var cell = Int(unsafe_alloc[Int64](_WORDS))
        var w = UIWaker()
        _A.store(_word(cell, _W_REFS), 2)
        _A.store(_word(cell, _W_STATE), Int64(KEY_UNKNOWN))
        _A.store(_word(cell, _W_SERVICE), Int64(_copy_c(store.service)))
        _A.store(_word(cell, _W_ACCOUNT), Int64(_copy_c(account)))
        _A.store(_word(cell, _W_KEYCHAIN), Int64(_copy_c(store.keychain)))
        _A.store(_word(cell, _W_FD), Int64(w.fd))
        _A.store(_word(cell, _W_TARGET), Int64(w.target))
        var tid = List[Int](length=1, fill=0)
        if libc.pthread_create[_lookup](cell, Int(tid.unsafe_ptr())) != 0:
            _ = _A.fetch_add(_word(cell, _W_REFS), -1)  # (no thread: only the screen holds it)
            _release(cell)
            self.state = KEY_FAILED
            return self.state
        _ = libc.pthread_detach(tid[0])
        self._cell = cell
        return self.state

    def poll(mut self) -> Bool:
        """True when an answer has landed since the last look (the screen redraws)."""
        if self._cell == 0:
            return False
        var got = Int(_A.load(_word(self._cell, _W_STATE)))
        if got == KEY_UNKNOWN:
            return False
        _release(self._cell)
        self._cell = 0
        var changed = got != self.state
        self.state = got
        return changed

    def set(mut self, saved: Bool):
        """The app knows (it just saved or removed the secret): kept, and a lookup still out is ignored."""
        self._drop()
        self.state = KEY_SAVED if saved else KEY_NONE

    def forget_answer(mut self):
        """Ask again next time (something else may have changed the store)."""
        self._drop()
        self.state = KEY_UNKNOWN

    def _drop(mut self):
        _release(self._cell)
        self._cell = 0
