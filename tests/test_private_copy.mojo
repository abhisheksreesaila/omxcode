# mojoui.tableroom's copy of a file somebody else writes: it leaves the disk its room and hears a cancel however the bytes
# come. tests/test_private_copy.py runs it with a folder on a disk of 96 MB.
from std.os import setenv
from std.python import Python, PythonObject
from std.sys import argv
from std.testing import assert_equal, assert_true
from std.time import sleep
from omxcore import Job, JobBody, JobCtl, start_job
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.tableroom import copy_bytes

comptime MB = 1 << 20


def writer(first: Int, total: Int) raises -> PythonObject:
    """A process that writes to a pipe: `first` bytes, a moment later the rest, so with one byte first every count after it is odd."""
    var sub = Python.import_module("subprocess")
    var sys = Python.import_module("sys")
    var code = String("import os, time\nos.write(1, bytes(") + String(first) + "))\ntime.sleep(0.2)\nleft = " + String(total) + "\nwhile left > 0: left -= os.write(1, bytes(65536))"
    return sub.Popen(Python.list(sys.executable, "-c", code), stdout=sub.PIPE, bufsize=0)


struct Endless(JobBody):
    """A copy that goes on until it's told to stop (or has made 16 GB, several seconds later)."""
    comptime Out = String
    var fd: Int

    def __init__(out self, fd: Int):
        self.fd = fd

    def run(mut self, ctl: JobCtl) raises -> String:
        var out = libc.open_append("/dev/null")
        var why = copy_bytes(self.fd, out, "endless.csv", 0, 16 << 30, 0, "/", ctl)
        _ = libc.close(out)
        return why


def test_new(folder: String) raises:
    # a file made for nobody else, never one that is there already, and never handed to a program started meanwhile
    var path = folder + "/new"
    var made = libc.open_new(path)
    assert_true(made >= 0)
    assert_equal(libc.fcntl(made, 1, 0), 1, "close-on-exec")
    assert_equal(libc.open_new(path), -1, "a file that is there isn't opened")
    _ = libc.close(made)


def test_grows(folder: String) raises:
    var full = String("there is no room on this server's disk to open grows.csv right now")
    # it was 1 byte when it was measured, and has 500 MB by the time it's read: the disk keeps its 32 MB
    for first in [65536, 1]:
        var p = writer(first, 500 * MB)
        var to = folder + "/grows-" + String(first)
        var out = libc.open_new(to)
        var why = copy_bytes(Int(py=p.stdout.fileno()), out, "grows.csv", 1, 32 << 30, 32 * MB, folder, JobCtl())
        var free = libc.disk_free(folder)
        p.kill()
        _ = p.wait()
        _ = libc.close(out)
        assert_equal(why, full, String(free // MB) + " MB left")
        assert_true(free >= 32 * MB, String(free // MB) + " MB left")
        assert_true(free < 56 * MB, "and what there was room for was copied: " + String(free // MB) + " MB left")
        _ = Python.import_module("os").remove(to)


def test_clone(folder: String) raises:
    # a disk that clones (btrfs, XFS) keeps the same two rules: the room it leaves, and the largest file, as it is once cloned
    with open(folder + "/file", "w") as f:
        f.write("x" * (3 * MB))
    var fd = libc.open_read(folder + "/file")
    var probe = libc.open_new(folder + "/probe")
    assert_true(libc.clone_file(fd, probe), folder + " is on a disk that can't clone: this shows nothing")
    _ = libc.close(probe)
    var said = List[String]()
    var made = List[Int]()
    var most: List[Int] = [32 << 30, 32 << 30, MB]
    var leaves: List[Int] = [MB, 1 << 60, MB]
    for i in range(3):
        var out = libc.open_new(folder + "/out" + String(i))
        said.append(copy_bytes(fd, out, "f.csv", 1, most[i], leaves[i], folder, JobCtl()))  # (1 byte when it was looked at)
        made.append(libc.file_size(out))
        _ = libc.close(out)
    _ = libc.close(fd)
    assert_equal(said[0], "")
    assert_equal(made[0], 3 * MB)
    assert_equal(said[1], "there is no room on this server's disk to open f.csv right now")
    assert_equal(made[1], 0)
    assert_equal(said[2], "f.csv is over 1 MB, the largest file this server opens")


def test_cancel() raises:
    # cancelled in the middle of a copy whose reads are short
    var p = writer(1, 100 << 30)
    var job = start_job(Endless(Int(py=p.stdout.fileno())))
    sleep(0.5)
    job.cancel()
    var asked = now_ns()
    var said = String("")
    try:
        said = job.result()
    except e:
        said = String(e)
    var ms = (now_ns() - asked) // 1_000_000
    p.kill()
    _ = p.wait()
    assert_equal(said, "cancelled")
    assert_true(ms < 500, "it went on for " + String(ms) + " ms")  # (a cancelled job says so whenever it ends)


def main() raises:
    var part = String(argv()[2])
    if part == "new":
        test_new(String(argv()[1]))
    elif part == "grows":
        test_grows(String(argv()[1]))
    elif part == "clone":
        test_clone(String(argv()[1]))
    else:
        test_cancel()
    print("private copy: ok")
