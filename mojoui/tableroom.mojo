# mojoui.tableroom: a server many people share opens a table only when it has the memory for it.
#
#   var room = take_room(path, job, WAIT_S)      # raises, in words; 0 on a desktop (OMX_TABLE_MEMORY isn't set)
#   try: … read the file …
#   finally: give_room(room)
#
# What a table takes can't be told from its file: an empty CSV cell is one byte and 40 in memory, a short text of its own
# 210, and a few KB of Parquet can hold a 200 MB string; its footer is the sender's word. So the file is read first by a
# process of its own (hosts/validate_main.mojo, MOJOUI_VALIDATE), ended when it holds more than one table may
# (OMX_TABLE_MEMORY bytes) or than the server has free, and what that read took is kept aside for this one. The room
# taken by loads in progress is one count for the whole process, so tabs opening at once add up. A file is measured once,
# until its size, times or inode change; one that couldn't be read there isn't read here. A caller on the UI thread doesn't
# wait for others' loads (wait_s 0), and its measure has UI_S seconds: what may take longer belongs in a job.

from omxcore import JobCtl
from std.os import stat
from std.sys import CompilationTarget, is_defined
from std.tempfile import TemporaryDirectory
from std.time import sleep
from mojoui.clock import now_ns
from mojoui.process import Process, file_tail
from mojoui.procstat import status_kb
from mojoui.shared import environment, memory_free, get_shared, put_shared, count_add, keep, at

comptime SLOT_ROOM = 300  # mojoui.shared slots: KB kept aside for loads in progress …
comptime SLOT_MEASURED = 301  # … the files measured (Measured's address) …
comptime SLOT_MEASURED_LOCK = 302  # … and 1 while a thread is at them
comptime WAIT_S = 10  # what a job waits for others' loads to end
comptime JOB_S = 300  # the longest measure, in a job …
comptime UI_S = 20  # … and on the UI thread
comptime LEAST_KB = 64 << 10  # a measure isn't started with less
comptime START_KB = 96 << 10  # what the measuring program holds before it reads anything
comptime BUSY = "This server hasn't the memory to open it right now: close another tab, or try again in a minute"


struct Measured(Movable):
    var marks: List[String]
    var kb: List[Int]

    def __init__(out self):
        self.marks = List[String]()
        self.kb = List[Int]()


def _mark(path: String) raises -> String:
    var s = stat(path)
    return (path + "|" + String(s.st_size) + "|" + String(s.st_ino) + "|" + String(s.st_mtimespec.tv_sec) + "." + String(s.st_mtimespec.tv_nsec)
            + "|" + String(s.st_ctimespec.tv_sec) + "." + String(s.st_ctimespec.tv_nsec))  # (the last can't be set back by who writes the file)


def _measured(mark: String, kb: Int = -1) -> Int:
    """What the file so marked took (-1: not measured); with `kb`, that is kept."""
    while count_add(SLOT_MEASURED_LOCK, 1) != 0:
        _ = count_add(SLOT_MEASURED_LOCK, -1)
        sleep(0.001)
    var addr = get_shared(SLOT_MEASURED)
    if addr == 0:
        addr = keep(Measured())
        put_shared(SLOT_MEASURED, addr)
    ref m = at[Measured](addr)[]
    var found = -1
    for i in range(len(m.marks)):
        if m.marks[i] == mark:
            found = m.kb[i]
    if kb >= 0:
        if len(m.marks) >= 256:
            _ = m.marks.pop(0)
            _ = m.kb.pop(0)
        m.marks.append(mark)
        m.kb.append(kb)
    _ = count_add(SLOT_MEASURED_LOCK, -1)
    return found


def _take(kb: Int, least: Int, job: JobCtl, wait_s: Int) raises -> Int:
    """kb kept aside, or as much as there is from `least` on; waits a little for others' loads, then raises."""
    var until = now_ns() + wait_s * 1_000_000_000
    while True:
        var free = memory_free()
        var most = free // 8 * 7 // 1024 if free >= 0 else kb + count_add(SLOT_ROOM, 0)  # (an eighth stays free)
        var before = count_add(SLOT_ROOM, kb)
        if before + kb <= most:
            return kb
        var part = most - before
        if part >= least:
            _ = count_add(SLOT_ROOM, part - kb)
            return part
        _ = count_add(SLOT_ROOM, -kb)
        if now_ns() > until:
            raise Error(BUSY)
        job.check()
        sleep(0.05)


def give_room(kb: Int):
    if kb > 0:
        _ = count_add(SLOT_ROOM, -kb)


def server_tables() -> Bool:
    """A server many people share: what one table may take is limited, and measuring it takes a moment (read in a job)."""
    return environment("OMX_TABLE_MEMORY") != ""


def take_room(path: String, job: JobCtl = JobCtl(), wait_s: Int = 0) raises -> Int:
    comptime if not CompilationTarget.is_linux() or is_defined["MOJOUI_ANDROID"]():
        return 0
    else:
        var asked = environment("OMX_TABLE_MEMORY")
        if asked == "":
            return 0
        var most = Int(asked) // 1024
        var name = String(path[byte = path.rfind("/") + 1 :])
        var too_big = name + " would take more than " + String(most >> 10) + " MB of memory to open, the most this server gives one table"
        var mark = _mark(path)
        var kb = _measured(mark)
        if kb < 0:
            var low = path.lower()
            var parquet = low.endswith(".parquet") or low.endswith(".omx")  # (a big one is read a row group at a time)
            if Int(stat(path).st_size) // 1024 > most and not parquet:  # (text only grows)
                raise Error(too_big)
            var room = _take(most, min(most, LEAST_KB), job, wait_s)
            try:
                kb = _measure(path, name, room, job, JOB_S if wait_s > 0 else UI_S)
            finally:
                give_room(room)
            if kb > room and room < most:
                raise Error(BUSY)
            _ = _measured(mark, kb)
        if kb > most:
            raise Error(too_big)
        return _take(max(kb, 1), max(kb, 1), job, wait_s)


def _measure(path: String, name: String, room: Int, job: JobCtl, seconds: Int) raises -> Int:
    """What reading `path` takes, in KB, by reading it in a process of its own; room + 1: more than `room`, and it was ended."""
    var said = String("")
    var code = -1
    var over = False
    var until = now_ns() + seconds * 1_000_000_000
    with TemporaryDirectory() as folder:
        var log = folder + "/said"
        var hidden: List[String] = ["OMX_ACCESS_KEY=", "OMX_SHARE_PROXY_SECRET=", "OMX_SHARE_ADMIN_SECRET=", "OMX_TABLE_MEMORY=", "CUDA_VISIBLE_DEVICES="]
        var p = Process.start([environment("MOJOUI_VALIDATE"), path, String(room)], log, hidden)
        while p.running():
            if _holds(p.pid) > room + START_KB:
                over = True
                _ = p.stop(0)
                break
            if now_ns() > until:
                _ = p.stop(0)
                break
            job.check()  # (raises when the tab gave up: the process is stopped as it goes)
            sleep(0.005)
        code = p.exit_code()
        said = file_tail(log)
    if over:
        return room + 1
    if code == 1:  # (not a table, or its read asked for more than the process may have: reading it here has no such limit)
        var why = said.find("not a table: ")
        var stop = said.rfind("\n0 rows, 0 columns, ")
        if 0 <= why < stop:
            raise Error(name + " can't be opened: " + String(said[byte = why + 13 : stop]).replace("`" + path + "`: ", "").replace(path, name))
    if code != 0:
        raise Error(name + " couldn't be read: it's damaged, or it takes too long")
    var end = said.rfind(" KB once read")
    if end < 0:
        raise Error(name + " couldn't be checked before opening it")
    var start = end
    var b = said.as_bytes()
    while start > 0 and 48 <= Int(b[start - 1]) <= 57:
        start -= 1
    return Int(String(said[byte = start : end]))


def _holds(pid: Int) -> Int:
    """The memory a process holds in KB, without the pages of files it mapped where the system tells them apart."""
    var own = status_kb("RssAnon", pid)
    return own if own >= 0 else status_kb("VmRSS", pid)
