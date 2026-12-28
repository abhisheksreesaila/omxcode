"""One program run with little to spend and nothing to touch: what mojoui/hosts/bagwatch.py starts the bag reader through.
Whoever can put a file in a watched folder chooses what the reader reads, so the reader is given only that bag.

    python -I bagjail.py '{"memory": bytes, "cpu": seconds, "file": bytes, "read": [[ROOT, "bags/walk_1"]], "write": OUT,
                           "system": ["/usr", …], "landlock": true}' PROGRAM ARGS…

In order, then exec: address space, processor time and file size (rlimits; no core files), ended when its parent ends, no new
privileges; each thing to read opened from ROOT down, one name at a time, following no link; then Landlock: those (as opened,
so a name swapped for a link afterwards reaches nothing), `system` to read and run, OUT to write, no TCP; then a system-call
filter (x86-64 and arm64): no socket of any kind, no change of a file's mode, owner, times or attributes, no signal sent. Any
step failing:
exit REFUSED with the reason on stdout; the program never starts. Linux only.
"""
import ctypes
import json
import os
import platform
import resource
import signal
import stat
import struct
import sys

REFUSED = 121
LINK = "link outside the watched folder"

EXECUTE, WRITE_FILE, READ_FILE, READ_DIR, TRUNCATE = 1, 1 << 1, 1 << 2, 1 << 3, 1 << 14
_CREATE, _RULE, _RESTRICT = 444, 445, 446  # (the same numbers on x86-64 and arm64)


def beneath(root, rel):
    """rel under root as an O_PATH fd: a folder or a plain file, with no link anywhere on the way (OSError else)."""
    fd = os.open(root, os.O_PATH | os.O_DIRECTORY | os.O_CLOEXEC)
    for part in rel.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            os.close(fd)
            raise OSError("a path that leads out")
        try:
            down = os.open(part, os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)
        finally:
            os.close(fd)
        fd, kind = down, os.fstat(down).st_mode
        if not (stat.S_ISDIR(kind) or stat.S_ISREG(kind)):
            os.close(fd)
            raise OSError(LINK if stat.S_ISLNK(kind) else "not a regular file (a pipe, a socket or a device)")
    return fd


_libc = ctypes.CDLL(None, use_errno=True)


def _call(what, *args):
    got = _libc.syscall(*args)
    if got < 0:
        raise OSError(ctypes.get_errno(), what)
    return got


def landlock_version():
    """0: this system has none (or its container forbids it)."""
    return max(0, _libc.syscall(ctypes.c_long(_CREATE), None, ctypes.c_size_t(0), ctypes.c_uint(1)))


def confine(read, write, system):
    """This process and all it starts: `read` (fds) and `system` (paths) to read, `write` (paths) to change, no TCP."""
    v = landlock_version()
    every = (1 << 13) - 1 | (1 << 13 if v >= 2 else 0) | (TRUNCATE if v >= 3 else 0) | (1 << 15 if v >= 5 else 0)
    attr = struct.pack("QQQ", every, 3 if v >= 4 else 0, 3 if v >= 6 else 0)[:24 if v >= 6 else 16 if v >= 4 else 8]
    rules = _call("landlock", ctypes.c_long(_CREATE), attr, ctypes.c_size_t(len(attr)), ctypes.c_uint(0))

    def allow(fd, access):
        if not stat.S_ISDIR(os.fstat(fd).st_mode):
            access &= EXECUTE | WRITE_FILE | READ_FILE | TRUNCATE
        _call("landlock rule", ctypes.c_long(_RULE), ctypes.c_int(rules), ctypes.c_int(1), struct.pack("=Qi", access & every, fd), ctypes.c_uint(0))

    for fd in read:
        allow(fd, READ_FILE | READ_DIR)
    for path in system:
        try:
            fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
        except OSError:
            continue
        allow(fd, READ_FILE | READ_DIR | EXECUTE)
    for path in write:
        allow(os.open(path, os.O_PATH | os.O_CLOEXEC), every & ~EXECUTE)
    _call("landlock", ctypes.c_long(_RESTRICT), ctypes.c_int(rules), ctypes.c_uint(0))


# what the filter refuses (EPERM), by machine: (its audit number, [calls])
_CALLS = {
    "x86_64": (0xC000003E, [41, 53, 62, 90, 91, 92, 93, 94, 101, 132, 133, 188, 189, 190, 197, 198, 199, 200, 235, 259, 260, 261, 268, 280, 310, 311, 424, 425, 452, 463, 466]),
    "aarch64": (0xC00000B7, [198, 199, 129, 33, 52, 53, 54, 55, 117, 88, 5, 6, 7, 14, 15, 16, 130, 270, 271, 424, 425, 452, 463, 466]),
}  # socket, socketpair, kill, tkill, chmod…, chown…, utime…, mknod…, …xattr, ptrace, process_vm_…, pidfd_send_signal, io_uring_setup (it opens sockets too)


def filter_calls():
    """The seccomp filter, for this and all it starts. False: a machine it has no list for."""
    if platform.machine() not in _CALLS:
        return False
    audit, calls = _CALLS[platform.machine()]
    refuse, allow = 0x00050000 | 1, 0x7FFF0000  # SECCOMP_RET_ERRNO | EPERM, SECCOMP_RET_ALLOW
    ops = [(0x20, 0, 0, 4), (0x15, 1, 0, audit), (0x06, 0, 0, 0x80000000), (0x20, 0, 0, 0)]  # (another architecture's calls: ended)
    ops += [(0x35, len(calls) + 1, 0, 0x40000000)]  # (x32's numbers: refused as well; each jump below lands on the last line)
    ops += [(0x15, len(calls) - k, 0, call) for k, call in enumerate(calls)]
    ops += [(0x06, 0, 0, allow), (0x06, 0, 0, refuse)]
    code = b"".join(struct.pack("=HBBI", *op) for op in ops)
    held = ctypes.create_string_buffer(code, len(code))
    program = ctypes.create_string_buffer(struct.pack("HxxxxxxP", len(ops), ctypes.addressof(held)))
    if _libc.prctl(22, ctypes.c_ulong(2), program, 0, 0) != 0:  # PR_SET_SECCOMP, SECCOMP_MODE_FILTER
        raise OSError(ctypes.get_errno(), "the system-call filter")
    return True


def memory():
    """The memory there is: the machine's, or the container's own limit when that is less."""
    try:
        with open("/sys/fs/cgroup/memory.max") as f:
            limits = [int(f.read())]
    except (OSError, ValueError):
        limits = []
    return min([os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE"), *limits])


def main():
    job, program = json.loads(sys.argv[1]), sys.argv[2:]
    for what, most in ((resource.RLIMIT_AS, job["memory"]), (resource.RLIMIT_CPU, job["cpu"]), (resource.RLIMIT_FSIZE, job["file"]), (resource.RLIMIT_CORE, 0)):
        hard = resource.getrlimit(what)[1]
        end = most + (5 if what == resource.RLIMIT_CPU else 0)  # (the soft one first: its signal says which limit it was)
        end = end if hard == resource.RLIM_INFINITY else min(end, hard)
        resource.setrlimit(what, (min(most, end), end))
    for option, value in ((1, signal.SIGKILL), (38, 1)):  # PR_SET_PDEATHSIG, PR_SET_NO_NEW_PRIVS
        if _libc.prctl(option, ctypes.c_ulong(value), 0, 0, 0) != 0:
            raise OSError(ctypes.get_errno(), "prctl")
    try:
        with open("/proc/self/oom_score_adj", "w") as f:  # (short of memory, the system ends this, not the server)
            f.write("500")
    except OSError:
        pass
    read = [beneath(root, rel) for root, rel in job["read"]]
    if job["landlock"]:
        confine(read, [job["write"], "/dev/null"], job["system"])
    filter_calls()
    for s in (signal.SIGXFSZ, signal.SIGPIPE):  # (Python ignores them, and an ignored signal stays ignored in the program)
        signal.signal(s, signal.SIG_DFL)
    os.execv(program[0], program)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print((e.strerror if isinstance(e, OSError) else None) or e, flush=True)
        sys.exit(REFUSED)
