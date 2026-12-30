# mojoui.tableroom: a server many people share opens a table only when it has the memory for it, and from a copy only it has.
#
#   var held = hold_table(path, job, WAIT_S)     # raises, in words; the file itself on a desktop (OMX_TABLE_MEMORY isn't set)
#   try: … read held.path …
#   except e: raise Error(held.words(e))         # (the copy's name isn't the reader's business)
#   finally: held.let_go()
#
# The copy: the engine maps the files it reads, and a mapped file somebody cuts short ends the whole process (SIGBUS). So a
# server reads its own copy (OMX_PRIVATE_DIR, nobody else's folder; a clone where the disk can), at most COPY_MAX. let_go
# deletes it: a streamed sheet has it open, and the disk gives it back when the sheet closes.
#
# The measure: what a table takes can't be told from its file: an empty CSV cell is one byte and 40 in memory, a short text
# of its own 210, and a few KB of Parquet can hold a 200 MB string; its footer is the sender's word. So the copy is read
# first by a process of its own (hosts/validate_main.mojo, MOJOUI_VALIDATE; in mojoui/hosts/bagjail.py when OMX_JAIL names
# it), ended when it holds more than one table may (OMX_TABLE_MEMORY bytes) or than the server has free, and what that read
# took is kept aside for this one. The room taken by loads in progress is one count for the whole process, so tabs opening
# at once add up. Every copy is measured: a file's size and times don't say it's the same one (what is written through a
# mapping changes neither until the disk has it). Only a refusal is kept, until they change; one that couldn't be read there
# isn't read here. A caller on the UI thread doesn't wait for others' loads (wait_s 0), and its measure has UI_S seconds:
# what may take longer belongs in a job.

from omxcore import JobCtl
from std.os import remove, rmdir, stat
from std.sys import CompilationTarget, is_defined
from std.tempfile import TemporaryDirectory, mkdtemp
from std.time import sleep
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.process import Process, file_tail
from mojoui.procstat import status_kb
from mojoui.shared import environment, memory_bytes, memory_free, get_shared, put_shared, count_add, keep, at

comptime SLOT_ROOM = 300  # mojoui.shared slots: KB kept aside for loads in progress …
comptime SLOT_REFUSED = 301  # … the files refused (Refused's address) …
comptime SLOT_REFUSED_LOCK = 302  # … and 1 while a thread is at them
comptime WAIT_S = 10  # what a job waits for others' loads to end
comptime JOB_S = 300  # the longest measure, in a job …
comptime UI_S = 20  # … and on the UI thread
comptime LEAST_KB = 64 << 10  # a measure isn't started with less
comptime START_KB = 96 << 10  # what the measuring program holds before it reads anything
comptime COPY_MAX = 32 << 30  # the largest file opened (OMX_OPEN_MAX: another number of bytes)
comptime COPY_LEAVES = 1 << 30  # what a copy leaves free on the disk, however small it is (OMX_DISK_LEAVES: another number of bytes)
comptime COPY_STEP = 16 << 20  # how much of a copy is made between two looks at the disk's room and at a cancel
comptime META_MAX = 16 << 20  # the longest description a document may have (its styles, charts and inline tables)
comptime BUSY = "This server hasn't the memory to open it right now: close another tab, or try again in a minute"


struct Refused(Movable):
    var marks: List[String]
    var why: List[String]

    def __init__(out self):
        self.marks = List[String]()
        self.why = List[String]()


def _mark(fd: Int) raises -> Tuple[String, Int]:
    """An open file's identity as it stands, and when it last changed (ns)."""
    var s = stat("/proc/self/fd/" + String(fd))
    var changed = Int(s.st_ctimespec.tv_sec) * 1_000_000_000 + Int(s.st_ctimespec.tv_nsec)  # (can't be set back by who writes the file)
    return (String(s.st_dev) + "|" + String(s.st_ino) + "|" + String(s.st_size) + "|" + String(s.st_mtimespec.tv_sec) + "." + String(s.st_mtimespec.tv_nsec) + "|" + String(changed), changed)


def _refused(mark: String, why: String = "") -> String:
    """Why the file so marked isn't opened (words that follow its name; "": nothing says so); with `why`, that is kept."""
    while count_add(SLOT_REFUSED_LOCK, 1) != 0:
        _ = count_add(SLOT_REFUSED_LOCK, -1)
        sleep(0.001)
    var addr = get_shared(SLOT_REFUSED)
    if addr == 0:
        addr = keep(Refused())
        put_shared(SLOT_REFUSED, addr)
    ref m = at[Refused](addr)[]
    var found = String("")
    for i in range(len(m.marks)):
        if m.marks[i] == mark:
            found = m.why[i]
    if why != "":
        if len(m.marks) >= 256:
            _ = m.marks.pop(0)
            _ = m.why.pop(0)
        m.marks.append(mark)
        m.why.append(why)
    _ = count_add(SLOT_REFUSED_LOCK, -1)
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


struct Held(Movable):
    """A table's file while it's read: what to read, and the memory kept aside for it."""
    var path: String  # what to read: the server's own copy, or the file itself
    var asked: String  # the path it was asked for by
    var folder: String  # the copy's folder ("": no copy)
    var kb: Int

    def __init__(out self, path: String):
        self.path = path
        self.asked = path
        self.folder = ""
        self.kb = 0

    def words(self, e: Error) -> String:
        return String(e).replace(self.path, self.asked)

    def let_go(mut self):
        """Read (or it failed): the memory kept aside is free again and the copy goes (what has it open keeps it until it closes)."""
        if self.kb > 0:
            _ = count_add(SLOT_ROOM, -self.kb)
        self.kb = 0
        if self.folder != "":
            try:
                remove(self.path)
            except:
                pass  # (it wasn't made)
            try:
                rmdir(self.folder)
            except:
                pass
        self.folder = ""


def server_tables() -> Bool:
    """A server many people share: what one table may take is limited, and measuring it takes a moment (read in a job)."""
    return environment("OMX_TABLE_MEMORY") != ""


def hold_table(path: String, job: JobCtl = JobCtl(), wait_s: Int = 0, document: Bool = False) raises -> Held:
    """The file, ready to be read (`document`: as an omxplorer document, mojoui.omxfile, not as a table)."""
    var held = Held(path)
    comptime if CompilationTarget.is_linux() and not is_defined["MOJOUI_ANDROID"]():
        if server_tables():
            var fd = libc.open_read(path, waits=False)
            if fd < 0:
                raise Error("couldn't open " + path + ": it isn't there, or this server may not read it")
            try:
                _hold(held, fd, job, wait_s, document)
            except e:
                held.let_go()
                raise Error(held.words(e))
            finally:
                _ = libc.close(fd)
    return held^


def _hold(mut held: Held, fd: Int, job: JobCtl, wait_s: Int, document: Bool) raises:
    var most = Int(environment("OMX_TABLE_MEMORY")) // 1024
    var name = String(held.asked[byte = held.asked.rfind("/").or_else(-1) + 1 :])
    var too_big = " would take more than " + String(most >> 10) + " MB of memory to open, the most this server gives one table"
    if libc.file_mode("/proc/self/fd/" + String(fd)) & 0o170000 != 0o100000:
        raise Error(name + " isn't a file")
    var as_ = String("|document") if document else String("|table")
    var before = _mark(fd)
    var mark = before[0] + as_
    var no = _refused(mark)
    if no != "":
        raise Error(name + no)
    var size = libc.file_size(fd)
    var parquet = document or held.asked.lower().endswith(".parquet")  # (a big one is read a row group at a time)
    if size // 1024 > most and not parquet:  # (text only grows)
        raise Error(name + too_big)
    _copy(held, fd, name, size, job)
    var after = _mark(fd)
    # (a refusal is kept only when nobody can have changed the file since without its mark saying so: a clock's tick is a few ms)
    var copied = stat(held.path)
    var settled = after[0] == before[0] and Int(copied.st_ctimespec.tv_sec) * 1_000_000_000 + Int(copied.st_ctimespec.tv_nsec) - after[1] > 50_000_000
    var room = _take(most, min(most, LEAST_KB), job, wait_s)
    var kb: Int
    var why: String
    var lasting: Bool  # (the answer is the file's, not the machine's moment: worth remembering)
    try:
        var found = _measure(held.path, room, document, job, JOB_S if wait_s > 0 else UI_S)
        kb = found[0]
        why = found[1]
        lasting = found[2]
    finally:
        _ = count_add(SLOT_ROOM, -room)
    if room < most and (kb > room or why != ""):  # (with less than a table may have, neither says anything about the file)
        raise Error(BUSY)
    if why == "" and kb > most:
        why = too_big
    if why != "":
        if settled and lasting:
            _ = _refused(mark, why)
        raise Error(name + why)
    held.kb = _take(max(kb, 1), max(kb, 1), job, wait_s)


def _copy(mut held: Held, fd: Int, name: String, size: Int, job: JobCtl) raises:
    var asked = environment("OMX_OPEN_MAX")
    var most = Int(asked) if asked != "" else COPY_MAX
    if size > most:
        raise Error(name + " is over " + String(most >> 20) + " MB, the largest file this server opens")
    var asked_leaves = environment("OMX_DISK_LEAVES")
    var leaves = Int(asked_leaves) if asked_leaves != "" else COPY_LEAVES
    var where = environment("OMX_PRIVATE_DIR")
    held.folder = mkdtemp(prefix="open-", dir=Optional[String](where) if where != "" else Optional[String](None))
    held.path = held.folder + "/" + name
    var out = libc.open_new(held.path)
    if out < 0:
        raise Error("this server couldn't make its copy of " + name)
    _ = libc.lseek(fd, 0)
    var why = copy_bytes(fd, out, name, size, most, leaves, held.folder, job)
    _ = libc.close(out)
    if why != "":
        raise Error(why)


def copy_bytes(fd: Int, into: Int, name: String, size: Int, most: Int, leaves: Int, folder: String, job: JobCtl) -> String:
    """What `fd` gives, to its end, written to `into` (an empty file; a clone where the disk can): "", or why it stopped."""
    var no_room = "there is no room on this server's disk to open " + name + " right now"
    var over = name + " is over " + String(most >> 20) + " MB, the largest file this server opens"
    var left = libc.disk_free(folder)
    if left >= 0 and left < leaves:
        return no_room
    if libc.clone_file(fd, into):
        return over if libc.file_size(into) > most else String("")  # (it may have grown since `size`)
    var done = 0
    var next_check = 0  # (a count that only grows: a read may give any number of bytes)
    var why = String("")
    var block = List[UInt8](length=1 << 20, fill=0)
    while why == "":
        if done >= next_check:
            next_check = done + COPY_STEP
            var free = libc.disk_free(folder)  # (the file may have grown since `size`: always room for what comes before the next look)
            if free >= 0 and free - max(size - done, COPY_STEP + len(block)) < leaves:
                why = no_room
                break
            try:
                job.check()
            except e:
                why = String(e)
                break
        var n = libc.read_fd(fd, Int(block.unsafe_ptr()), len(block))
        if n == 0:
            break
        var put = 0
        while n > put:
            var w = libc.write_fd(into, Int(block.unsafe_ptr()) + put, n - put)
            if w <= 0:
                break
            put += w
        done += n
        if n < 0 or put < n:
            why = "this server couldn't copy " + name + (": its disk is full" if n > 0 else "")
        elif done > most:  # (it grows as it's read)
            why = over
    _ = len(block)
    return why


def _measure(path: String, room: Int, document: Bool, job: JobCtl, seconds: Int) raises -> Tuple[Int, String, Bool]:
    """What reading `path` takes, in KB, by reading it in a process of its own; room + 1: more than `room`, and it was ended.
    With why not (words that follow the file's name) when it couldn't be read."""
    var said = String("")
    var code = -1
    var over = False
    var late = False
    var until = now_ns() + seconds * 1_000_000_000
    with TemporaryDirectory(dir=Optional[String](String(path[byte = : path.rfind("/").or_else(-1)]))) as folder:
        var log = folder + "/said"
        var env: List[String] = ["OMX_ACCESS_KEY=", "OMX_SHARE_PROXY_SECRET=", "OMX_SHARE_ADMIN_SECRET=", "OMX_TABLE_MEMORY=", "CUDA_VISIBLE_DEVICES=",
                                 "OMX_META_MAX=" + String(META_MAX), "OMX_MEMORY_BYTES=" + String(memory_bytes())]  # (it streams what this process would)
        var argv = List[String]()
        if environment("OMX_JAIL") != "":
            argv = [environment("OMX_JAIL_PYTHON"), "-I", environment("OMX_JAIL"), "--check", folder]
        argv += [environment("MOJOUI_VALIDATE"), path, String(room), "document" if document else "table"]
        var p = Process.start(argv, log, env)
        while p.running():
            if _holds(p.pid) > room + START_KB:
                over = True
                _ = p.stop(0)
                break
            if now_ns() > until:
                late = True
                _ = p.stop(0)
                break
            job.check()  # (raises when the tab gave up: the process is stopped as it goes)
            sleep(0.005)
        code = p.exit_code()
        said = file_tail(log)
    if over:
        return (room + 1, String(""), True)
    if late:
        return (-1, " wasn't opened: checking it took over " + String(seconds) + " seconds", False)  # (a busy machine's, not the file's: not remembered)
    if code == 1:  # (not a table, or its read asked for more than the process may have: reading it here has no such limit)
        var why = said.find("not a table: ").or_else(-1)
        var stop = said.rfind("\n0 rows, 0 columns, ").or_else(-1)
        if 0 <= why < stop:
            return (-1, " can't be opened: " + String(said[byte = why + 13 : stop]).replace("`" + path + "`: ", "").replace(path, String(path[byte = path.rfind("/").or_else(-1) + 1 :])), True)
    if code == 121 or code == 126 or code == 127:  # (it never started: nothing is known of the file)
        print("mojoui.tableroom: the checker didn't start: " + said)
        raise Error("This server can't check files right now, so it opens none")
    if code == 137 or code == 255:  # (killed from outside, the kernel's when memory ran short, or lost: the machine's moment, not the file's)
        return (-1, " couldn't be checked right now: try again in a moment", False)
    if code == 152:  # (SIGXCPU: its 300 s of processor time ran out; that's the file's size or shape, not a busy moment)
        return (-1, " wasn't opened: checking it took over 300 seconds of processor time", True)
    if code != 0:
        return (-1, " couldn't be read: it's damaged", True)
    var end = said.rfind(" KB once read").or_else(-1)
    if end < 0:
        return (-1, " couldn't be checked before opening it", True)
    var start = end
    var b = said.as_bytes()
    while start > 0 and 48 <= Int(b[start - 1]) <= 57:
        start -= 1
    return (Int(String(said[byte = start : end])), String(""), True)


def _holds(pid: Int) -> Int:
    """The memory a process holds in KB, without the pages of files it mapped where the system tells them apart."""
    var own = status_kb("RssAnon", pid)
    return own if own >= 0 else status_kb("VmRSS", pid)
