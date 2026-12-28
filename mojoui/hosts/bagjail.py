"""One program run with little to spend and nothing to touch: what mojoui/hosts/bagwatch.py starts the bag reader through.
Whoever can put a file in a watched folder chooses what the reader reads, so the reader is given only that bag.

    python -I bagjail.py '{"memory": bytes, "cpu": seconds, "file": bytes, "read": [[ROOT, "bags/walk_1"]], "write": OUT,
                           "system": ["/usr", …], "landlock": true}' PROGRAM ARGS…
    python -I bagjail.py --check OUT CHECKER FILE KB HOW      # a server's table checker on one file (mojoui/tableroom.mojo)

In order, then exec: every open file but the standard three closed; address space, processor time and file size (rlimits; no
core files), ended when its parent ends, no new privileges; each thing to read opened from ROOT down, one name at a time,
following no link; then Landlock: those (as opened, so a name swapped for a link afterwards reaches nothing), `system` to
read and run, OUT to write, no TCP; then a system-call filter (x86-64 and arm64): no socket of any kind, no change of a
file's mode, owner, times or attributes, no signal sent or arranged for, no other process's place on the processors changed.
Any step failing:
exit REFUSED with the reason on stdout; the program never starts. Linux only.
"""
import ctypes
import json
import os
import platform
import re
import resource
import signal
import stat
import struct
import subprocess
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
    os.close(rules)


# what the filter refuses (EPERM), by machine: its audit number, [calls], and two that are allowed on this process only, then fcntl, ioctl, setpriority, ioprio_set and
# the calls that say how the process they name runs (_ONLY)
_CALLS = {
    "x86_64": (0xC000003E, [41, 53, 62, 90, 91, 92, 93, 94, 101, 129, 132, 133, 188, 189, 190, 197, 198, 199, 200, 235, 259, 260, 261, 268, 280, 297, 310, 311, 424, 425, 452, 463, 466, 256, 279], 234, 302, 72, 16, 141, 251, [142, 144, 203, 314]),
    "aarch64": (0xC00000B7, [198, 199, 129, 33, 52, 53, 54, 55, 117, 88, 5, 6, 7, 14, 15, 16, 130, 138, 240, 270, 271, 424, 425, 452, 463, 466, 238, 239], 131, 261, 25, 29, 140, 30, [118, 119, 122, 274]),
}  # socket, socketpair, kill, tkill, rt_(tg)sigqueueinfo, chmod…, chown…, utime…, mknod…, …xattr, ptrace, process_vm_…, pidfd_send_signal, io_uring_setup (it opens sockets too), migrate_pages, move_pages; tgkill, prlimit64;
#   …; sched_setparam, sched_setscheduler, sched_setaffinity, sched_setattr


def has_filter():
    return platform.machine() in _CALLS


def filter_calls():
    """The seccomp filter, for this and all it starts; nothing on a machine it has no list for (has_filter)."""
    if not has_filter():
        return
    audit, calls, tgkill, prlimit, fcntl, ioctl, setpriority, ioprio, sched = _CALLS[platform.machine()]
    load, equal, over, end = 0x20, 0x15, 0x35, 0x06  # (BPF: load a word of seccomp_data, jump if equal, jump if at least, return)
    lines = [(load, 4), (equal, audit, "known", "killed"), "known", (load, 0), (over, 0x40000000, "refused", None)]  # (x32's numbers: refused as well)
    lines += [(equal, call, "refused", None) for call in calls]
    lines += [(equal, tgkill, "own", None), (equal, prlimit, "self", None), (equal, fcntl, "file", None), (equal, ioctl, "device", None),
              (equal, setpriority, "priority", None), (equal, ioprio, "disk", None), *((equal, call, "self", None) for call in sched), (over, 0, "allowed", None),
              # (a signal of one's choice sent by a file's readiness: F_SETOWN, F_SETSIG, F_SETOWN_EX; FIOSETOWN, SIOCSPGRP)
              "file", (load, 24), *((equal, what, "refused", None) for what in (8, 10, 15)), (over, 0, "allowed", None),
              "device", (load, 24), *((equal, what, "refused", None) for what in (0x8901, 0x8902)), (over, 0, "allowed", None),
              "priority", (load, 16), (equal, 0, None, "refused"), (load, 24), (equal, 0, "allowed", "refused"),  # (PRIO_PROCESS, itself)
              "disk", (load, 16), (equal, 1, None, "refused"), (load, 24), (equal, 0, "allowed", "refused"),  # (IOPRIO_WHO_PROCESS, itself)
              "own", (load, 16), (equal, os.getpid(), "allowed", "refused"),  # (abort() signals itself so; the pid stays through exec)
              "self", (load, 16), (equal, 0, "allowed", "refused"),
              "allowed", (end, 0x7FFF0000), "refused", (end, 0x00050000 | 1), "killed", (end, 0x80000000)]
    at, ops = {}, []
    for line in lines:
        if isinstance(line, str):
            at[line] = len(ops)
        else:
            ops.append(line)
    code = b"".join(struct.pack("=HBBI", op[0], *((at[to] - k - 1 if to else 0) for to in (op[2:] or (None, None))), op[1]) for k, op in enumerate(ops))
    held = ctypes.create_string_buffer(code, len(code))
    program = ctypes.create_string_buffer(struct.pack("HxxxxxxP", len(ops), ctypes.addressof(held)))
    if _libc.prctl(22, ctypes.c_ulong(2), program, 0, 0) != 0:  # PR_SET_SECCOMP, SECCOMP_MODE_FILTER
        raise OSError(ctypes.get_errno(), "the system-call filter")


def memory():
    """The memory there is: the machine's, or the container's own limit when that is less."""
    try:
        with open("/sys/fs/cgroup/memory.max") as f:
            limits = [int(f.read())]
    except (OSError, ValueError):
        limits = []
    return min([os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE"), *limits])


def system_of(program):
    """What a program needs of the system to start: the folders of its libraries, Python's, and what the runtimes look at."""
    try:
        needs = subprocess.run(["ldd", program], capture_output=True, text=True, timeout=20).stdout  # (our own program: safe to ask)
    except (OSError, subprocess.TimeoutExpired):
        needs = ""
    libs = {d for x in re.findall(r"=> (/\S+)", needs) for d in (os.path.dirname(x), os.path.dirname(os.path.realpath(x)))}
    return ["/usr", "/lib", "/lib64", "/etc/ld.so.cache", "/dev/urandom", "/sys/devices/system", "/proc/cpuinfo", "/proc/meminfo", program,
            sys.prefix, sys.base_prefix, os.path.realpath(sys.prefix), *sorted(libs),
            *(p for p in os.environ.get("LD_LIBRARY_PATH", "").split(":") if p)]


ADDRESSES = 8 << 30  # address space a runtime sets aside and never touches
CHECK_ENV = ("PATH", "LD_LIBRARY_PATH", "LANG", "OMX_STREAM_ROWS", "OMX_MEMORY_BYTES", "OMX_META_MAX")


def check(out, checker, file, kb, how):
    """The job of a server's table checker (hosts/validate_main.mojo): it reads that file, its own numbers in /proc, and
    writes nothing but the word that starts its peak memory again."""
    for k in set(os.environ) - set(CHECK_ENV):
        del os.environ[k]  # (no key of the server's goes along)
    os.environ.update(HOME=out, TMPDIR=out, CUDA_VISIBLE_DEVICES="")
    me = f"/proc/{os.getpid()}/"
    return {"memory": (int(kb) << 10) + ADDRESSES, "cpu": 300, "file": 1 << 20, "read": [os.path.split(file)], "write": out,
            "system": [*system_of(checker), me + "status"], "touch": [me + "clear_refs"], "landlock": landlock_version() > 0}, [checker, file, kb, how]


def close_inherited():
    """Nothing the server has open goes along, whatever was being opened as it started this."""
    for fd in os.listdir("/proc/self/fd"):
        if int(fd) > 2:
            try:
                os.close(int(fd))
            except OSError:  # (the listing's own)
                pass


def main():
    close_inherited()
    job, program = check(*sys.argv[2:7]) if sys.argv[1] == "--check" else (json.loads(sys.argv[1]), sys.argv[2:])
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
            f.write("1000" if sys.argv[1] == "--check" else "500")
    except OSError:
        pass
    read = [beneath(root, rel) for root, rel in job["read"]]
    if job["landlock"]:
        confine(read, [job["write"], "/dev/null", *job.get("touch", ())], job["system"])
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
