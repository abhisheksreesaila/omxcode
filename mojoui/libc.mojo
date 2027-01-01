# mojoui.libc: the one place mojoui declares the libc functions other Mojo libraries also declare (goal 50 M0, D-4782).
# Mojo allows one signature per external symbol per binary: when mojoui calls `recv` with an Int address and Flare
# (vendor/flare/net/_libc.mojo) calls it with a pointer, a program using both doesn't build ("existing function with
# conflicting signature"). So each function here is declared with the argument types Flare uses (pointers as pointers,
# c_int / c_uint / c_size_t / c_ssize_t, UInt64 thread ids), and takes mojoui's usual Int addresses. Every other mojoui
# file calls these; scripts/libc_lint.py fails when one declares a listed symbol itself. The three the omxcore engine
# declares differently from Flare are looked up at run time instead (_sym), so mojoui builds beside either. The mutex four
# are the engine's form (an Int address), and vendor/patches/flare-0.14-mutex.patch gives Flare the same.

from std.ffi import external_call, c_int, c_uint, c_size_t, c_ssize_t, c_char
from std.sys import CompilationTarget, is_defined
from mojoui.utf8 import whole_text

comptime _Ptr = Pointer[NoneType, MutUntrackedOrigin]


def _linux_libc() -> Bool:
    """glibc or bionic: Linux, or Android (whose triple Mojo 1.2 calls neither Linux nor macOS; its builds say
    -D MOJOUI_ANDROID). Soak Mission × omxcode."""
    return CompilationTarget.is_linux() or is_defined["MOJOUI_ANDROID"]()


def _darwin() -> Bool:
    """macOS or iOS (Soak Mission × omxcode). Mojo 1.2's CompilationTarget.is_macos() is False for arm64-apple-ios (and
    is_linux() is False for aarch64-linux-android: Android builds say -D MOJOUI_ANDROID), and it
    has no is_ios(): every Darwin answer below was the Linux one on an iPhone, and _sym's dlsym(0, …) found nothing there
    (an invalid handle on Darwin), so the first pthread_create through it would have jumped to address 0."""
    return not _linux_libc()


def _sym(name: String) -> Int:
    """A libc function's address, for the few that the omxcore engine and Flare declare with different types
    (pthread_create, pthread_detach, strtod): mojoui calls them through a pointer, declares neither form, and so builds
    beside both (D-4786). dlsym is declared as every other mojoui file declares it."""
    var n = name
    var anywhere = -2 if _darwin() else 0  # RTLD_DEFAULT
    return external_call["dlsym", Int](anywhere, n.as_c_string_span())


@always_inline
def _p(addr: Int) -> _Ptr:
    return _Ptr(unsafe_from_address=addr)


# sockets ------------------------------------------------------------------------------------------------------------

def socket(family: Int, kind: Int, protocol: Int) -> Int:
    return Int(external_call["socket", c_int](c_int(family), c_int(kind), c_int(protocol)))


def close(fd: Int) -> Int:
    return Int(external_call["close", c_int](c_int(fd)))


def bind(fd: Int, addr: Int, addrlen: Int) -> Int:
    return Int(external_call["bind", c_int](c_int(fd), _p(addr), c_uint(addrlen)))


def connect(fd: Int, addr: Int, addrlen: Int) -> Int:
    return Int(external_call["connect", c_int](c_int(fd), _p(addr), c_uint(addrlen)))


def listen(fd: Int, backlog: Int) -> Int:
    return Int(external_call["listen", c_int](c_int(fd), c_int(backlog)))


def accept(fd: Int, addr: Int, addrlen: Int) -> Int:
    """macOS's (Linux: accept4); Flare's form (flare/net/_libc.mojo). addr and addrlen 0: the peer isn't asked for."""
    if addr == 0:
        var peer = List[UInt8](length=128, fill=0)
        var n = List[UInt32](length=1, fill=128)
        var c = accept(fd, Int(peer.unsafe_ptr()), Int(n.unsafe_ptr()))
        _ = len(peer)
        _ = len(n)
        return c
    return Int(external_call["accept", c_int](c_int(fd), _p(addr), Pointer[c_uint, MutUntrackedOrigin](unsafe_from_address=addrlen)))


def accept4(fd: Int, addr: Int, addrlen: Int, flags: Int) -> Int:
    """Linux only (Flare declares it there; Apple has no accept4). addr and addrlen 0: the peer isn't asked for (it goes to
    a buffer nobody reads: the declaration takes pointers, and a Pointer can't be null)."""
    if addr == 0:
        var peer = List[UInt8](length=128, fill=0)
        var n = List[UInt32](length=1, fill=128)
        var c = accept4(fd, Int(peer.unsafe_ptr()), Int(n.unsafe_ptr()), flags)
        _ = len(peer)
        _ = len(n)
        return c
    return Int(external_call["accept4", c_int](c_int(fd), _p(addr), Pointer[c_uint, MutUntrackedOrigin](unsafe_from_address=addrlen), c_int(flags)))


def recv(fd: Int, buf: Int, n: Int, flags: Int) -> Int:
    return Int(external_call["recv", c_ssize_t](c_int(fd), _p(buf), c_size_t(n), c_int(flags)))


def send(fd: Int, buf: Int, n: Int, flags: Int) -> Int:
    return Int(external_call["send", c_ssize_t](c_int(fd), _p(buf), c_size_t(n), c_int(flags)))


def setsockopt(fd: Int, level: Int, name: Int, value: Int, length: Int) -> Int:
    return Int(external_call["setsockopt", c_int](c_int(fd), c_int(level), c_int(name), _p(value), c_uint(length)))


def getsockopt(fd: Int, level: Int, name: Int, value: Int, length: Int) -> Int:
    return Int(external_call["getsockopt", c_int](c_int(fd), c_int(level), c_int(name), _p(value), Pointer[c_uint, MutUntrackedOrigin](unsafe_from_address=length)))


def poll(fds: Int, nfds: Int, timeout_ms: Int) -> Int:
    """`nfds` pollfds at `fds`. poll(0, 0, ms) sleeps: nothing is read at the address, so any one that isn't null does
    (Mojo 1.3 stops the program when a Pointer is made of address 0)."""
    return Int(external_call["poll", c_int](_p(fds if nfds > 0 else 8), c_uint(nfds), c_int(timeout_ms)))


def inet_pton(family: Int, var src: String, dst: Int) -> Int:
    return Int(external_call["inet_pton", c_int](c_int(family), src.as_c_string_span(), _p(dst)))


def getaddrinfo(var host: String, hints: Int, res_slot: Int) -> Int:
    """No service (port) string, as Flare calls it."""
    return Int(external_call["getaddrinfo", c_int](host.as_c_string_span(), Optional[Pointer[UInt8, MutUntrackedOrigin]](None), _p(hints), _p(res_slot)))


def freeaddrinfo(head: Int):
    external_call["freeaddrinfo", NoneType](_p(head))


# files, processes, time ---------------------------------------------------------------------------------------------

def fcntl(fd: Int, cmd: Int, arg: Int = 0) -> Int:
    """Always three arguments (Flare's declaration; not the variadic one)."""
    return Int(external_call["fcntl", c_int](c_int(fd), c_int(cmd), c_int(arg)))


def pipe(fds: Int) -> Int:
    """`fds`: the address of two c_ints."""
    return Int(external_call["pipe", c_int](_p(fds)))


def unlink(var path: String) -> Int:
    return Int(external_call["unlink", c_int](path.as_c_string_span()))


def chmod(var path: String, mode: Int) -> Int:
    """A file's permissions (0o600 for a stored key: only this user may read it)."""
    return Int(external_call["chmod", c_int](path.as_c_string_span(), c_uint(mode)))


def rename(var old: String, var new: String) -> Int:
    """0 when `old` now has the name `new` (replacing it, in one step on one file system)."""
    return Int(external_call["rename", c_int](old.as_c_string_span(), new.as_c_string_span()))


def getentropy(buf: Int, n: Int) -> Int:
    """Fills `n` (≤ 256) bytes at `buf` from the OS CSPRNG; 0 on success (Flare's form: flare/crypto/random.mojo)."""
    return Int(external_call["getentropy", c_int](_p(buf), c_size_t(n)))


def usleep(us: Int) -> Int:
    """Sleeps `us` microseconds; Flare's form (flare/runtime/_libc_time.mojo)."""
    return Int(external_call["usleep", Int32, Int32](Int32(us)))


def getpid() -> Int:
    return Int(external_call["getpid", Int32]())


def proc_pidinfo(pid: Int, flavor: Int, arg: UInt64, buffer: Int, size: Int) -> Int:
    """Darwin's libproc call (the AppKit host's process age and resident memory); Flare declares none. Bytes written, or ≤ 0."""
    return Int(external_call["proc_pidinfo", c_int](c_int(pid), c_int(flavor), arg, buffer, c_int(size)))


def clock_gettime(clock: Int, ts: Int) -> Int:
    """`ts`: the address of two Ints (seconds, nanoseconds)."""
    return Int(external_call["clock_gettime", c_int](c_int(clock), Pointer[Int, MutUntrackedOrigin](unsafe_from_address=ts)))


def localtime_r(seconds_addr: Int, tm_addr: Int) -> Int:
    """`seconds_addr`: the address of an Int (seconds since 1970); `tm_addr`: room for a struct tm (9 c_ints, then the zone's
    offset as an Int and a name pointer: 7 Ints is enough on Linux and the Mac). 0 when it failed."""
    return external_call["localtime_r", Int](seconds_addr, tm_addr)


def tzset():
    """Re-read $TZ: glibc's localtime_r reads the zone once, so a test that sets $TZ calls this before reading the clock."""
    external_call["tzset", NoneType]()


def strtod(text: Int) -> Float64:
    """`text`: the address of a NUL-terminated number. Looked up, not declared (_sym)."""
    var f = _sym("strtod")
    return Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> Float64]()[](text, 0)


# processes (mojoui.process) ----------------------------------------------------------------------------------------

def kill(pid: Int, sig: Int) -> Int:
    """`pid` < 0: the whole process group -pid."""
    return Int(external_call["kill", c_int](c_int(pid), c_int(sig)))


def waitpid(pid: Int, status_addr: Int, options: Int) -> Int:
    """`status_addr`: where the C int status goes (an address, as Flare passes it)."""
    return Int(external_call["waitpid", c_int](c_int(pid), status_addr, c_int(options)))


def posix_spawnp(pid_addr: Int, file: Int, actions: Int, attr: Int, argv: Int, envp: Int) -> Int:
    """All addresses: the pid_t out, a C string (searched on PATH), the file actions, the attributes (0: none, either), argv,
    envp. Looked up, not declared: the standard library declares it with pointers, which can't be null."""
    var f = _sym("posix_spawnp")
    return Int(Pointer(to=f).unsafe_bitcast[def(Int, Int, Int, Int, Int, Int) thin abi("C") -> c_int]()[](pid_addr, file, actions, attr, argv, envp))


def posix_spawn_file_actions_init(actions: Int) -> Int:
    return Int(external_call["posix_spawn_file_actions_init", c_int](_p(actions)))


def posix_spawn_file_actions_destroy(actions: Int) -> Int:
    return Int(external_call["posix_spawn_file_actions_destroy", c_int](_p(actions)))


def posix_spawn_file_actions_addopen(actions: Int, fd: Int, path: Int, flags: Int, mode: Int) -> Int:
    return Int(external_call["posix_spawn_file_actions_addopen", c_int](_p(actions), c_int(fd), _p(path), c_int(flags), c_uint(mode)))


def posix_spawn_file_actions_addchdir(actions: Int, path: Int) -> Int:
    """posix_spawn_file_actions_addchdir_np: the child changes into `path` before it runs (glibc 2.29+, macOS 10.15+).
    0 on success; a non-zero errno, or -1 when this libc doesn't have it (the caller then runs in its own cwd)."""
    var f = _sym("posix_spawn_file_actions_addchdir_np")
    if f == 0:
        return -1
    var call = Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[]
    return Int(call(actions, path))


def posix_spawn_file_actions_adddup2(actions: Int, fd: Int, to: Int) -> Int:
    return Int(external_call["posix_spawn_file_actions_adddup2", c_int](_p(actions), c_int(fd), c_int(to)))


def posix_spawn_file_actions_addclose(actions: Int, fd: Int) -> Int:
    return Int(external_call["posix_spawn_file_actions_addclose", c_int](_p(actions), c_int(fd)))


def posix_spawnattr_init(attr: Int) -> Int:
    return Int(external_call["posix_spawnattr_init", c_int](_p(attr)))


def posix_spawnattr_destroy(attr: Int) -> Int:
    return Int(external_call["posix_spawnattr_destroy", c_int](_p(attr)))


def posix_spawnattr_setflags(attr: Int, flags: Int) -> Int:
    return Int(external_call["posix_spawnattr_setflags", c_int](_p(attr), Int16(flags)))


def posix_spawnattr_setpgroup(attr: Int, pgroup: Int) -> Int:
    return Int(external_call["posix_spawnattr_setpgroup", c_int](_p(attr), c_int(pgroup)))


def environ() -> Int:
    """The address of the first `char *` in the process's environment (NULL-terminated)."""
    var at = _sym("environ")
    return 0 if at == 0 else Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at)[]


# signals (mojoui.serve's stop handler) ------------------------------------------------------------------------------

def socketpair(domain: Int, kind: Int, protocol: Int, fds: Int) -> Int:
    """`fds`: the address of two c_ints."""
    return Int(external_call["socketpair", c_int](c_int(domain), c_int(kind), c_int(protocol), _p(fds)))


def dup2(fd: Int, to: Int) -> Int:
    return Int(external_call["dup2", c_int](c_int(fd), c_int(to)))


comptime SignalHandler = def(c_int) thin abi("C") -> None


def signal(sig: Int, handler: SignalHandler) -> Int:
    return external_call["signal", Int](c_int(sig), handler)


def ignore_signal(sig: Int) -> Int:
    """signal(sig, SIG_IGN) through the one declaration above (SIG_IGN is the handler address 1 on Linux and macOS): a second
    external_call["signal"] with an Int handler doesn't compile beside it (goal 82 integration, test_saveattack)."""
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=1)
    return signal(sig, Pointer(to=raw).unsafe_bitcast[SignalHandler]()[])


# threads ------------------------------------------------------------------------------------------------------------

comptime ThreadArg = Pointer[UInt8, MutUntrackedOrigin]
comptime ThreadEntry = def(ThreadArg) thin -> ThreadArg
"""A thread's entry, as Flare's ThreadHandle.spawn_os types it (vendor/flare/runtime/_thread.mojo): `def entry(arg:
ThreadArg) -> ThreadArg`, raising nothing; the argument is an address (Int(arg))."""


def null_arg() -> ThreadArg:
    """A ThreadArg that points at nothing (an entry's usual return, which nobody reads). Address 1, as Flare's own: Mojo 1.3
    stops the program when a Pointer is made of address 0."""
    return ThreadArg(unsafe_from_address=1)


def pthread_create[entry: ThreadEntry](arg: Int, tid_out: Int) -> Int:
    """Starts `entry(arg)` on a new thread with default attributes; its id is written at `tid_out` (8 bytes). Looked up,
    not declared (_sym)."""
    var f = _sym("pthread_create")
    var call = Pointer(to=f).unsafe_bitcast[def(Int, Int, ThreadEntry, Int) thin abi("C") -> c_int]()[]
    return Int(call(tid_out, 0, entry, arg))


def pthread_detach(tid: Int) -> Int:
    var f = _sym("pthread_detach")
    return Int(Pointer(to=f).unsafe_bitcast[def(Int) thin abi("C") -> c_int]()[](tid))


def pthread_join(tid: Int) -> Int:
    var f = _sym("pthread_join")
    return Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](tid, 0))


def pthread_mutex_init(mu: Int) -> Int:
    return Int(external_call["pthread_mutex_init", Int32](mu, Int(0)))


def pthread_mutex_lock(mu: Int) -> Int:
    return Int(external_call["pthread_mutex_lock", Int32](mu))


def pthread_mutex_unlock(mu: Int) -> Int:
    return Int(external_call["pthread_mutex_unlock", Int32](mu))


def pthread_mutex_destroy(mu: Int) -> Int:
    return Int(external_call["pthread_mutex_destroy", Int32](mu))


# thread-local storage (mojoui.sqlite's per-thread connections) ----------------------------------------------------------

comptime TlsDestructor = def(Int) thin abi("C") -> None


def pthread_key_create(destructor: TlsDestructor) -> Int:
    """A thread-local slot whose value `destructor` gets when a thread holding one ends; the key, or -1."""
    var key = List[UInt64](length=1, fill=0)
    if external_call["pthread_key_create", c_int](Int(key.unsafe_ptr()), destructor) != 0:
        return -1
    return Int(key[0] & 0xFFFFFFFF) if _linux_libc() else Int(key[0])


def pthread_getspecific(key: Int) -> Int:
    return external_call["pthread_getspecific", Int](UInt64(key))


def pthread_setspecific(key: Int, value: Int) -> Int:
    return Int(external_call["pthread_setspecific", c_int](UInt64(key), value))


# files by address (mojoui.log): std's FileDescriptor and Flare declare write() their own ways, so these are looked up ---

def open_read(var path: String, waits: Bool = True) -> Int:
    """The file opened for reading (O_RDONLY | O_CLOEXEC): the fd, or -1. Without `waits`, a pipe nobody writes to is
    opened too (O_NONBLOCK) instead of holding the caller."""
    var flags = 0x1000000 if _darwin() else 0x80000
    if not waits:
        flags |= 0x4 if _darwin() else 0x800
    var f = _sym("open")
    var call = Pointer(to=f).unsafe_bitcast[def(Int, c_int) thin abi("C") -> c_int]()[]
    var fd = Int(call(Int(path.as_c_string_span().ptr()), c_int(flags)))
    _ = path.byte_length()
    return fd


def file_identity(var path: String, fd: Int = -1) -> Tuple[Int, Int]:
    """Which file a path (or an open fd) is: its device and inode; (-1, -1) when there is none. struct stat's first words: on
    Linux x86-64 and arm64 st_dev is the first eight bytes, on a Mac the first four; st_ino is the second eight on all."""
    var buf = List[UInt64](length=40, fill=0)
    var rc: Int
    if fd >= 0:
        var f = _sym("fstat")
        rc = Int(Pointer(to=f).unsafe_bitcast[def(c_int, Int) thin abi("C") -> c_int]()[](c_int(fd), Int(buf.unsafe_ptr())))
    else:
        var f = _sym("stat")
        rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](Int(path.as_c_string_span().ptr()), Int(buf.unsafe_ptr())))
        _ = path.byte_length()
    var dev = Int(buf[0] & 0xFFFFFFFF) if _darwin() else Int(buf[0])
    var out = (dev, Int(buf[1])) if rc == 0 else (-1, -1)
    _ = len(buf)
    return out


def open_append(var path: String) -> Int:
    """The file opened for appending (O_WRONLY | O_APPEND | O_CLOEXEC), made with mode 0600 when missing: the fd, or -1.
    open() is variadic, and on Apple's arm64 a variadic mode travels on the stack, where a fixed-argument call never
    puts it (a file made with mode 0000, seen on the Mac): so open() is called without O_CREAT (two arguments) and a
    missing file is made by creat(path, 0600), which isn't variadic."""
    var flags = (0x1 | 0x8 | 0x1000000) if _darwin() else (0x1 | 0x400 | 0x80000)
    var f = _sym("open")
    var call = Pointer(to=f).unsafe_bitcast[def(Int, c_int) thin abi("C") -> c_int]()[]
    var fd = Int(call(Int(path.as_c_string_span().ptr()), c_int(flags)))
    if fd < 0:
        var c = _sym("creat")
        var made = Int(Pointer(to=c).unsafe_bitcast[def(Int, c_uint) thin abi("C") -> c_int]()[](Int(path.as_c_string_span().ptr()), c_uint(0o600)))
        if made >= 0:
            _ = close(made)
        fd = Int(call(Int(path.as_c_string_span().ptr()), c_int(flags)))
    _ = path.byte_length()
    return fd


def open_write(var path: String) -> Int:
    """A file that is there, opened for writing where lseek says (O_WRONLY | O_CLOEXEC; nothing of it is cut): the fd, or -1."""
    var f = _sym("open")
    var fd = Int(Pointer(to=f).unsafe_bitcast[def(Int, c_int) thin abi("C") -> c_int]()[](Int(path.as_c_string_span().ptr()), c_int(0x1 | (0x1000000 if _darwin() else 0x80000))))
    _ = path.byte_length()
    return fd


def open_new(var path: String) -> Int:
    """A file that wasn't there, made (mode 0600) and opened for writing in one step (O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC),
    so no program started meanwhile inherits it: the fd, or -1. Not on a Mac (-1): see open_append for its variadic mode."""
    if _darwin():
        return -1
    var f = _sym("open")
    var call = Pointer(to=f).unsafe_bitcast[def(Int, c_int, c_uint) thin abi("C") -> c_int]()[]
    var fd = Int(call(Int(path.as_c_string_span().ptr()), c_int(0x1 | 0x40 | 0x80 | 0x80000), c_uint(0o600)))
    _ = path.byte_length()
    return fd


def clone_file(src: Int, dst: Int) -> Bool:
    """`dst` (an empty file) made the same as `src` without copying it (Linux FICLONE: btrfs, XFS); False: this disk can't."""
    if not _linux_libc():
        return False
    var f = _sym("ioctl")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, UInt64, c_int) thin abi("C") -> c_int]()[](c_int(dst), UInt64(0x40049409), c_int(src))) == 0


def disk_free(var path: String) -> Int:
    """Bytes a user may still write on the disk `path` is on; -1: it can't say (or not a 64-bit Linux)."""
    if not _linux_libc():
        return -1
    var buf = List[UInt64](length=32, fill=0)  # (struct statvfs: f_bsize, f_frsize, f_blocks, f_bfree, f_bavail)
    var f = _sym("statvfs")
    var rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](Int(path.as_c_string_span().ptr()), Int(buf.unsafe_ptr())))
    _ = path.byte_length()
    var out = Int(buf[1]) * Int(buf[4]) if rc == 0 else -1
    _ = len(buf)
    return out


def flock(fd: Int, op: Int) -> Int:
    """An advisory lock on an open file, the kernel's: it goes when the last descriptor of that open closes, however the
    process ends. op: 1 shared, 2 exclusive, 8 unlock, + 4 don't wait. 0: taken."""
    var f = _sym("flock")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, c_int) thin abi("C") -> c_int]()[](c_int(fd), c_int(op)))


def fsync(fd: Int) -> Int:
    """What was written to it reaches the disk itself (F_FULLFSYNC on a Mac, where fsync stops at the drive's cache)."""
    if _darwin() and fcntl(fd, 51, 0) == 0:
        return 0
    var f = _sym("fsync")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int) thin abi("C") -> c_int]()[](c_int(fd)))


def write_fd(fd: Int, addr: Int, n: Int) -> Int:
    var f = _sym("write")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, Int, c_size_t) thin abi("C") -> c_ssize_t]()[](c_int(fd), addr, c_size_t(n)))


def rename_path(var src: String, var dst: String) -> Int:
    var f = _sym("rename")
    var rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](
        Int(src.as_c_string_span().ptr()), Int(dst.as_c_string_span().ptr())))
    _ = src.byte_length()
    _ = dst.byte_length()
    return rc


def file_size(fd: Int) -> Int:
    """lseek(fd, 0, SEEK_END): the file's size (an O_APPEND fd writes there anyway)."""
    var f = _sym("lseek")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, Int64, c_int) thin abi("C") -> Int64]()[](c_int(fd), 0, c_int(2)))


def lseek(fd: Int, to: Int) -> Int:
    """The next read or write of an open file starts at byte `to`."""
    var f = _sym("lseek")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, Int64, c_int) thin abi("C") -> Int64]()[](c_int(fd), Int64(to), c_int(0)))


def cpu_count() -> Int:
    """sysconf(_SC_NPROCESSORS_ONLN), in Flare's form."""
    return external_call["sysconf", Int, c_int](c_int(84 if _linux_libc() else 58))


def read_fd(fd: Int, addr: Int, n: Int) -> Int:
    var f = _sym("read")
    return Int(Pointer(to=f).unsafe_bitcast[def(c_int, Int, c_size_t) thin abi("C") -> c_ssize_t]()[](c_int(fd), addr, c_size_t(n)))


comptime EINTR = 4  # (the same on Linux, Android and Darwin)


def errno() -> Int:
    """The calling thread's errno, through the libc's own accessor (glibc __errno_location, Darwin __error, bionic
    __errno: each returns an int *), looked up by name so nothing is declared twice; 0 when none is found."""
    for name in ["__errno_location", "__error", "__errno"]:
        var f = _sym(name)
        if f != 0:
            var at = Int(Pointer(to=f).unsafe_bitcast[def() thin abi("C") -> Int]()[]())
            if at == 0:
                return 0
            return Int(Pointer[Int32, MutUntrackedOrigin](unsafe_from_address=at)[])
    return 0


def file_mode(path: String) -> Int:
    """stat(path)'s st_mode (the file type and permission bits), or -1 when stat fails. Called by name: std.os.stat goes
    through glibc's __xstat, which Android's and Darwin's libcs don't have. st_mode's place in struct stat: byte 24 on
    x86_64 (glibc and bionic), byte 16 on arm64 Linux and Android (the generic layout), byte 4 on Darwin (the 64-bit
    inode layout: `stat` on arm64, `stat$INODE64` on Intel Macs)."""
    var name = String("stat")
    var offset = 16
    if _darwin():
        offset = 4
        comptime if CompilationTarget.is_x86():
            name = "stat$INODE64"
    else:
        comptime if CompilationTarget.is_x86():
            offset = 24
    var f = _sym(name)
    if f == 0 or path.byte_length() == 0:
        return -1
    var buf = List[UInt8](length=256, fill=0)  # (struct stat is 128 bytes on Linux arm64, 144 on x86_64 and Darwin)
    var p = path
    var rc = Int(Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](Int(p.as_c_string_span().ptr()), Int(buf.unsafe_ptr())))
    _ = p  # (keep-alive: read by address)
    if rc != 0:
        return -1
    var mode = Int(buf[offset]) | (Int(buf[offset + 1]) << 8)
    if not _darwin():  # (a 32-bit st_mode; Darwin's is 16 bits)
        mode |= (Int(buf[offset + 2]) << 16) | (Int(buf[offset + 3]) << 24)
    return mode


def nofile_limit() -> Tuple[Int, Int]:
    """getrlimit(RLIMIT_NOFILE): (soft, hard) open-file limits ((0, 0) when it can't say). Looked up (_sym): no
    declaration to clash with, no symbol for the Mac's stub."""
    var lim = List[UInt64](length=2, fill=0)
    var f = _sym("getrlimit")
    if f == 0:
        return (0, 0)
    var rc = Pointer(to=f).unsafe_bitcast[def(c_int, Int) thin abi("C") -> c_int]()[](c_int(7 if _linux_libc() else 8), Int(lim.unsafe_ptr()))
    if Int(rc) != 0:
        return (0, 0)
    var soft = Int(min(lim[0], UInt64(1) << 40))  # (RLIM_INFINITY: plenty)
    var hard = Int(min(lim[1], UInt64(1) << 40))
    return (soft, hard)


def raise_nofile() -> Int:
    """The soft open-file limit raised to the hard one (Go's runtime does the same at start; macOS caps it at OPEN_MAX,
    10240): the soft limit now."""
    var have = nofile_limit()
    var want = have[1] if _linux_libc() else min(have[1], 10240)
    if want <= have[0]:
        return have[0]
    var lim = List[UInt64](length=2, fill=0)
    lim[0] = UInt64(want)
    lim[1] = UInt64(have[1]) if have[1] < (1 << 40) else UInt64.MAX
    var f = _sym("setrlimit")
    if f == 0:
        return have[0]
    var rc = Pointer(to=f).unsafe_bitcast[def(c_int, Int) thin abi("C") -> c_int]()[](c_int(7 if _linux_libc() else 8), Int(lim.unsafe_ptr()))
    _ = len(lim)
    return want if Int(rc) == 0 else have[0]


def limit(which: Int, most: Int):
    """This process's own limit (setrlimit; Linux's numbers: 0 processor seconds, 9 address space), soft and hard."""
    var lim = List[UInt64](length=2, fill=UInt64(most))
    var f = _sym("setrlimit")
    if f != 0:
        _ = Pointer(to=f).unsafe_bitcast[def(c_int, Int) thin abi("C") -> c_int]()[](c_int(which), Int(lim.unsafe_ptr()))
    _ = len(lim)


# the program itself ---------------------------------------------------------------------------------------------------

def exe_path() -> String:
    """The running program's own path ("" if the system won't say): /proc/self/exe on Linux, _NSGetExecutablePath on
    the Mac; both looked up at run time (no new symbols to link). The Mac branch is written, not yet run (no Mac here, D-8416)."""
    var buf = List[UInt8](length=4097, fill=0)
    var n = 0
    if _darwin():
        var f = _sym("_NSGetExecutablePath")
        if f == 0:
            return ""
        var size = List[UInt32](length=1, fill=4096)
        var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=f)
        var rc = Pointer(to=raw).unsafe_bitcast[def(Int, Int) thin abi("C") -> c_int]()[](Int(buf.unsafe_ptr()), Int(size.unsafe_ptr()))
        _ = size  # (the call writes the size back: keep it alive through the call; scripts/ptr_lifetime.py)
        if rc != 0:
            return ""
        while n < 4096 and buf[n] != 0:
            n += 1
    else:
        var f = _sym("readlink")
        if f == 0:
            return ""
        var link = String("/proc/self/exe")
        var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=f)
        n = Pointer(to=raw).unsafe_bitcast[def(Int, Int, Int) thin abi("C") -> Int]()[](Int(link.as_c_string_span().ptr()), Int(buf.unsafe_ptr()), 4096)
        _ = link.byte_length()
        if n <= 0:
            return ""
    buf.resize(n, 0)
    return whole_text(buf)


def exe_dir() -> String:
    """The folder the running program is in ("." if unknown)."""
    var p = exe_path()
    var cut = p.rfind("/").or_else(-1)
    return String(p[byte=:cut]) if cut > 0 else String(".")


def realpath(path: String) -> String:
    """Canonical path via POSIX realpath(path, buf); returns "" if missing or unresolvable."""
    var f = _sym("realpath")
    if f == 0 or path == "":
        return ""
    var buf = List[UInt8](length=4096, fill=0)
    var p = path
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=f)
    var res = Pointer(to=raw).unsafe_bitcast[def(Int, Int) thin abi("C") -> Int]()[](
        Int(p.as_c_string_span().ptr()), Int(buf.unsafe_ptr())
    )
    _ = p.byte_length()
    if res == 0:
        _ = len(buf)
        return ""
    var n = 0
    while n < 4096 and buf[n] != 0:
        n += 1
    buf.resize(n, 0)
    return whole_text(buf)
