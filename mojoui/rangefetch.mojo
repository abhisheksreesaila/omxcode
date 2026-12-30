# mojoui.rangefetch: parts of files on a web server, fetched by HTTP range and kept at their own places in a file as long as the
# whole one (sparse: the rest takes no room on the disk). A program that reads only those parts opens the file as if all of it were
# here (robotics round 2, L2). The system's curl does the fetching, so an app needs no TLS library of its own.
#
#   var store = RangeStore("/home/me/.cache/app/x")            # what's here already is remembered in <folder>/fetched.txt
#   store.expect("a/b.parquet", 103_671_700)                   # the file's whole size, as its server says it
#   store.want("a/b.parquet", 0, 4); store.want("a/b.parquet", 103_000_000, 103_671_700)
#   store.fetch(source, ctl)                                   # only what isn't here; a few requests, side by side; ctl: progress in bytes
#   store.text(source, address, most_bytes, ctl)               # a small answer (an API's JSON), read and not kept
#
# What's fetched is on the disk before it is written down as here, so a stop at any moment (a cancel, a crash, the power) loses the
# pieces under way and nothing else: the next fetch asks for the rest. A piece is PIECE bytes at most.
#
# Two windows may use one folder: a fetch holds the folder's lock (.lock) and reads fetched.txt again first, so the second one waits and
# finds what the first brought. A file is made under a name of its own and renamed; one that is there is never cut.
#
# Nothing the server says is trusted: a piece must arrive with the length asked for and curl's own word that it is whole, an answer past
# its bound is an error, redirects stay on https, and a fetch is refused before a file is made or anything is asked when it's above
# MOST_BYTES, MOST_PIECES or the disk's free room, when a file says it's longer than FILE_MOST, or when the folder's files (holes and
# all) would come to more than FOLDER_MOST. A fetch that fails removes the files it made and put nothing in. A token (Source.token) goes to curl on its
# standard input, never on a command line `ps` shows, and curl gives it to the server named, not to the ones it redirects to.

from std.os import listdir
from std.os.path import getsize, isfile
from omxcore import JobCtl
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.files import FileLock, private_dir, remove_tree
from mojoui.http import uri_component
from mojoui.process import Process, file_tail
from mojoui.shared import make_dir

comptime PIECE = 8 << 20
comptime NEAR = 64 << 10  # two parts closer than this come as one: a request costs more than these bytes
comptime MOST_BYTES = 2 << 30  # one fetch
comptime DISK_LEAVES = 1 << 30  # the disk's room nobody takes
comptime MOST_PIECES = 8192  # one fetch, a request each (DROID's 95,658 episodes: 53)
comptime FILE_MOST = 4 << 30  # a file's whole length (LeRobot starts another at 100 or 200 MB)
comptime FOLDER_MOST = 64 << 30  # the lengths of a folder's files, holes and all
comptime SIDE_BY_SIDE = 16
comptime RECORD = "fetched.txt"
comptime LOCK = ".lock"
comptime TOO_MUCH = "it sent more than was asked for"


@fieldwise_init
struct Source(Copyable, Movable):
    """The server the files are on."""

    var base: String  # what every file's path is added to ("https://host/x/")
    var token: String  # sent as a bearer token ("": none)
    var name: String  # what a person calls it, in a message ("Hugging Face")


@fieldwise_init
struct Span(Copyable, Movable, ImplicitlyCopyable):
    var lo: Int
    var hi: Int  # one past the last byte


struct RangeFile(Copyable, Movable):
    var size: Int  # the whole file's; -1: not known
    var here: List[Span]  # what's on the disk, in order, joined
    var wanted: List[Span]

    def __init__(out self):
        self.size = -1
        self.here = List[Span]()
        self.wanted = List[Span]()


def _before(a: Span, b: Span) -> Bool:
    return a.lo < b.lo


def joined(spans: List[Span], near: Int = 0) -> List[Span]:
    """In order, those that touch (or lie `near` bytes or less apart) as one."""
    var order = List[Span](capacity=len(spans))
    var sorted = True
    for s in spans:
        if s.hi > s.lo:
            sorted = sorted and (len(order) == 0 or order[len(order) - 1].lo <= s.lo)
            order.append(s)
    if not sorted:
        sort(order, _before)
    var out = List[Span]()
    for s in order:
        if len(out) > 0 and s.lo <= out[len(out) - 1].hi + near:
            out[len(out) - 1].hi = max(out[len(out) - 1].hi, s.hi)
        else:
            out.append(s)
    return out^


def missing(wanted: List[Span], here: List[Span]) -> List[Span]:
    """What of `wanted` isn't `here` (both joined). One walk along the two."""
    var out = List[Span]()
    var k = 0
    for w in wanted:
        var at = w.lo
        while k < len(here) and here[k].hi <= at:
            k += 1
        var i = k
        while i < len(here) and here[i].lo < w.hi:
            if here[i].lo > at:
                out.append(Span(at, here[i].lo))
            at = max(at, here[i].hi)
            i += 1
        k = max(k, i - 1)  # (the last one may reach into the next part too)
        if at < w.hi:
            out.append(Span(at, w.hi))
    return out^


def curl_quoted(s: String) raises -> String:
    """A value in curl's config file."""
    for b in s.as_bytes():
        if b < 32 or b == 127:
            raise Error("a control character in an address or a path")
    return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""


@fieldwise_init
struct _Piece(Copyable, Movable):
    var file: String
    var lo: Int
    var hi: Int
    var whole: Bool  # the file from end to end: a server without ranges answers it too
    var landed: Bool


@fieldwise_init
struct _Ended(Copyable, Movable):
    """One transfer curl says is over."""

    var index: Int
    var code: Int  # HTTP's; 0: there was no answer
    var bytes: Int
    var exit: Int  # curl's own word on it: 0 is a whole answer


struct RangeStore(Movable):
    var folder: String
    var files: Dict[String, RangeFile]
    var bytes: Int  # fetched since it was opened
    var requests: Int

    def __init__(out self, folder: String) raises:
        """Raises when the folder can't be made."""
        self.folder = folder
        self.files = Dict[String, RangeFile]()
        self.bytes = 0
        self.requests = 0
        if not private_dir(folder):
            raise Error("can't write in " + folder)
        self._read_record()

    def _read_record(mut self):
        """fetched.txt as it is now: "size N path" (the file was made, N bytes long, nothing in it) and "here LO HI path", a line each. A
        line cut short says nothing. What this store was told of a file (its length, what's wanted of it) stays."""
        var said = Dict[String, RangeFile]()
        for ref f in self.files.values():
            f.here = List[Span]()
        var text: String
        try:
            with open(self.folder + "/" + RECORD, "r") as f:
                text = f.read()
        except:
            return
        var lines = text.split("\n")
        for i in range(len(lines) - 1):  # (after the last line's end there is nothing, or a line the power cut)
            var w = String(lines[i]).split(" ", 3)
            try:
                if len(w) >= 3 and String(w[0]) == "size":
                    var rest = String(lines[i])
                    var name = String(rest[byte = 6 + String(w[1]).byte_length() :])
                    ref f = said.setdefault(name, RangeFile())
                    f.size = Int(String(w[1]))
                    f.here = List[Span]()
                elif len(w) == 4 and String(w[0]) == "here":
                    var s = Span(Int(String(w[1])), Int(String(w[2])))
                    if 0 <= s.lo < s.hi:
                        said.setdefault(String(w[3]), RangeFile()).here.append(s)
            except:
                pass
        for item in said.items():
            var p = self.folder + "/" + item.key
            try:  # (a file someone deleted or cut is fetched again)
                ref f = self.files.setdefault(item.key, RangeFile())
                if f.size < 0:
                    f.size = item.value.size
                if f.size == item.value.size and isfile(p) and getsize(p) == f.size:
                    f.here = joined(item.value.here)
            except:
                pass

    def names(self) -> List[String]:
        var out = List[String]()
        for k in self.files.keys():
            out.append(k)
        return out^

    def _note(self, lines: String, sync: Bool) raises:
        """More lines in fetched.txt (`sync`: on the disk itself before this returns)."""
        var path = self.folder + "/" + RECORD
        var fd = libc.open_append(path)
        if fd < 0:
            raise Error("can't write " + path)
        var ends = True
        try:  # (a line the power cut short is ended first)
            var size = getsize(path)
            if size > 0:
                ends = _get(path, size - 1, 1)[0] == 10
        except:
            pass
        var text = ("" if ends else "\n") + lines
        var ok = libc.write_fd(fd, Int(text.unsafe_ptr()), text.byte_length()) == text.byte_length()
        _ = text.byte_length()
        if sync:
            _ = libc.fsync(fd)
        _ = libc.close(fd)
        if not ok:
            raise Error("can't write " + path + " (is the disk full?)")

    def expect(mut self, file: String, size: Int) raises:
        """How long the whole file is. Raises for a path that leaves the folder (or is one of this store's own), or a size that isn't one."""
        if not inside(file) or file == RECORD or file.startswith("."):
            raise Error("refusing the file name " + file)
        if size < 0:
            raise Error(file + " has no size")
        ref f = self.files.setdefault(file, RangeFile())
        if f.size != size:
            f.size = size
            f.here = List[Span]()

    def size(self, file: String) -> Int:
        """The whole file's size, -1 when nobody said it."""
        var f = self.files.get(file)
        return f.value().size if f else -1

    def want(mut self, file: String, lo: Int, hi: Int) raises:
        """Bytes lo (included) to hi (not) are needed: the next fetch() brings what of them isn't here."""
        var size = self.size(file)
        if not 0 <= lo <= hi <= size:
            raise Error(file + ": bytes " + String(lo) + " to " + String(hi) + " aren't in it (it has " + String(size) + ")")
        if size > FILE_MOST:
            raise Error(file + " says it is " + megabytes(size) + " long: a file over " + megabytes(FILE_MOST) + " isn't read")
        self.files[file].wanted.append(Span(lo, hi))

    def want_all(mut self, file: String) raises:
        self.want(file, 0, self.size(file))

    def fetch(mut self, source: Source, ctl: JobCtl = JobCtl()) raises:
        """Brings every byte wanted. Raises, saying why in words, when one doesn't come; those that did stay. Waits while another window
        fetches into this folder (a cancelled job stops waiting)."""
        var asked = List[String]()
        for name in self.names():
            if len(self.files[name].wanted) > 0:
                asked.append(name)
        if len(asked) == 0:
            return
        var lock = self._hold(ctl)
        self._read_record()
        var pieces = List[_Piece]()
        var made = List[String]()
        var temp = String("")
        try:
            var total = self._plan(source, asked, pieces, ctl)
            if len(pieces) > 0:
                ctl.add_total(total)
                temp = self._temp()
                var last = String("")
                for i in range(len(pieces)):
                    if pieces[i].file != last:
                        last = pieces[i].file
                        if self._make(last, self.files[last].size, temp):
                            made.append(last)
                var config = List[String]()
                for i in range(len(pieces)):
                    ref p = pieces[i]
                    config.append(_transfer(source, source.base + encoded(p.file), i, temp, p.hi - p.lo, "" if p.whole else String(p.lo) + "-" + String(p.hi - 1), i > 0))
                self.requests += len(pieces)
                self._run(source, String("").join(config), temp, pieces, ctl)
        except e:
            for name in made:  # (nothing of it came: its holes don't stay)
                if len(self.files[name].here) == 0:
                    _ = libc.unlink(self.folder + "/" + name)
            if temp != "":
                _tidy(temp)
            lock.release()
            raise e^
        if temp != "":
            _tidy(temp)
        lock.release()

    def _plan(mut self, source: Source, asked: List[String], mut pieces: List[_Piece], ctl: JobCtl) raises -> Int:
        """The pieces to ask for, and their bytes in all. Raises when they are more than one fetch may bring: nothing is made yet."""
        var parts = List[List[Span]]()
        var total = 0
        var count = 0
        for name in asked:
            ref f = self.files[name]
            var ask = joined(missing(joined(f.wanted), f.here), NEAR)
            f.wanted = List[Span]()
            for m in ask:
                count += (m.hi - m.lo + PIECE - 1) // PIECE
                total += m.hi - m.lo
            parts.append(ask^)
            ctl.check()
        if count == 0:
            return 0
        if total > MOST_BYTES:
            raise Error(source.name + ": that needs " + megabytes(total) + ", more than " + megabytes(MOST_BYTES) + " at once isn't fetched")
        if count > MOST_PIECES:
            raise Error(source.name + ": that is in " + String(count) + " pieces, more than " + String(MOST_PIECES) + " at once aren't fetched")
        var long = 0
        for name in self.names():
            var there = False
            try:
                there = isfile(self.folder + "/" + name)
            except:
                pass
            if there or name in asked:
                long += self.files[name].size
        if long > FOLDER_MOST:
            raise Error(source.name + ": its files say they are " + megabytes(long) + " long together, more than " + megabytes(FOLDER_MOST) + " isn't kept of one dataset (" + self.folder
                        + " may be deleted: it's fetched again when it's needed)")
        var free = libc.disk_free(self.folder)
        if free >= 0 and total > free - DISK_LEAVES:
            raise Error("that needs " + megabytes(total) + " and the disk has " + megabytes(free) + " free (1 GB of it is left alone)")
        for i in range(len(asked)):
            for m in parts[i]:
                for at in range(m.lo, m.hi, PIECE):
                    var end = min(at + PIECE, m.hi)
                    pieces.append(_Piece(asked[i], at, end, at == 0 and end == self.files[asked[i]].size, False))
        return total

    def _hold(self, ctl: JobCtl) raises -> FileLock:
        """This folder's lock, waited for. (A disk that has no locks: none; two windows may then fetch the same thing twice.)"""
        var lock = FileLock()
        var path = self.folder + "/" + LOCK
        if lock.take(path):
            return lock^
        var probe = self.folder + "/.lock-" + String(libc.getpid()) + "-" + String(now_ns())
        var works = FileLock()
        var locks = works.take(probe)
        works.release()
        _ = libc.unlink(probe)
        while locks and not lock.take(path):
            ctl.check()
            _ = libc.poll(0, 0, 20)
        return lock^

    def text(mut self, source: Source, address: String, most: Int, ctl: JobCtl = JobCtl(), form: String = "") raises -> String:
        """A small answer: what `address` says (`form`: posted to it), `most` bytes at most."""
        var temp = self._temp()
        try:
            self.requests += 1
            var none = List[_Piece]()
            self._run(source, _transfer(source, address, 0, temp, most, "", False, form), temp, none, ctl)
            var out: String
            if getsize(temp + "/0") > most:
                raise Error(source.name + ": " + TOO_MUCH)
            with open(temp + "/0", "r") as f:
                out = f.read()
            self.bytes += out.byte_length()
            _tidy(temp)
            return out^
        except e:
            _tidy(temp)
            raise e^

    def _temp(self) raises -> String:
        var t = self.folder + "/.fetch-" + String(libc.getpid()) + "-" + String(now_ns())
        if not private_dir(t):
            raise Error("can't write in " + self.folder)
        return t

    def _make(self, file: String, size: Int, temp: String) raises -> Bool:
        """The file as long as the whole one, with nothing in it yet; False when it's there. (Made beside, then named: one of another length
        is replaced, never cut under somebody who reads it.)"""
        var path = self.folder + "/" + file
        if isfile(path) and getsize(path) == size:
            return False
        make_dir(String(path[byte = : path.rfind("/").or_else(-1)]))
        var new = temp + "/new"
        with open(new, "w") as f:
            f.write("")
        if size > 0:
            var zero = List[UInt8](length=1, fill=0)
            _put(new, size - 1, zero)
        self._note("size " + String(size) + " " + file + "\n", False)
        if libc.rename(new, path) != 0:
            raise Error("can't write " + path)
        return True

    def _run(mut self, source: Source, config: String, temp: String, mut pieces: List[_Piece], ctl: JobCtl) raises:
        """curl on `config`; every piece is put in its file as soon as it's here. No pieces: one answer, left in temp/0."""
        var log = temp + "/log"
        var curl: Process
        try:
            curl = Process.start_fed(["curl", "-q", "-sS", "--parallel", "--parallel-max", String(SIDE_BY_SIDE), "-K", "-"], config, log)
        except:
            raise Error("curl isn't on this machine: it's what fetches from " + source.name)
        var ended = Dict[Int, _Ended]()
        var counted = 0
        var landed = 0  # bytes in their places
        var first = 0  # the pieces before it are in their places
        var read = 0  # of the log
        try:
            while True:
                var on = curl.running()
                var lines = String("")  # (what this round put in place: written down once the disk has it)
                var touched = List[String]()
                for e in _ends(log, read):
                    ended[e.index] = e.copy()
                    if e.index >= len(pieces) or pieces[e.index].landed:
                        continue
                    ref p = pieces[e.index]
                    if e.exit == 0 and (e.code == 206 or (e.code == 200 and p.whole)) and e.bytes == p.hi - p.lo:
                        if self._land(p, temp + "/" + String(e.index)):
                            landed += p.hi - p.lo
                            lines += "here " + String(p.lo) + " " + String(p.hi) + " " + p.file + "\n"
                            if p.file not in touched:
                                touched.append(p.file)
                for t in touched:
                    _sync(self.folder + "/" + t)
                    self.files[t].here = joined(self.files[t].here)
                if lines != "":
                    self._note(lines, True)
                while first < len(pieces) and pieces[first].landed:
                    first += 1
                var arrived = landed
                for i in range(first, min(len(ended) + 2 * SIDE_BY_SIDE, len(pieces))):  # (those under way: curl begins them in order)
                    if not pieces[i].landed:
                        try:
                            var got = getsize(temp + "/" + String(i))
                            if got > pieces[i].hi - pieces[i].lo + NEAR:  # (an older curl's bound counts only a length the server says)
                                raise Error(TOO_MUCH)
                            arrived += min(got, pieces[i].hi - pieces[i].lo)
                        except e:
                            if String(e) == TOO_MUCH:
                                raise Error(source.name + ": " + TOO_MUCH)
                if arrived > counted:
                    ctl.advance(arrived - counted)
                    counted = arrived
                if not on:
                    break
                ctl.check()
                _ = libc.poll(0, 0, 8)
        except e:
            _ = curl.stop(500)
            raise e^
        for i in range(max(len(pieces), 1)):
            var e = ended.get(i)
            var good = pieces[i].landed if len(pieces) > 0 else Bool(e) and e.value().code == 200 and e.value().exit == 0
            if not good:
                raise Error(source.name + ": " + _why(e.value().code if e else 0, file_tail(log), e.value().exit if e else curl.exit_code(), source.token != ""))
        if curl.exit_code() != 0:  # (every answer was whole, and curl isn't happy with the run)
            raise Error(source.name + ": " + _why(0, file_tail(log), curl.exit_code(), False))

    def _land(mut self, mut p: _Piece, temp: String) raises -> Bool:
        var data: List[UInt8]
        with open(temp, "r") as f:
            data = f.read_bytes()
        if len(data) != p.hi - p.lo:
            return False
        _put(self.folder + "/" + p.file, p.lo, data)
        self.files[p.file].here.append(Span(p.lo, p.hi))  # (put in order once a round: _run)
        self.bytes += len(data)
        p.landed = True
        _ = libc.unlink(temp)
        return True

    def part(self, file: String, lo: Int, hi: Int) raises -> List[UInt8]:
        """Bytes lo to hi of a file, once they're here."""
        if len(missing([Span(lo, hi)], self.files[file].here)) > 0:
            raise Error(file + ": bytes " + String(lo) + " to " + String(hi) + " aren't here yet")
        return _get(self.folder + "/" + file, lo, hi - lo)


def _get(path: String, at: Int, n: Int) raises -> List[UInt8]:
    """`n` bytes of a file from byte `at` (by address, not FileHandle.seek: scripts/seek_lint.py)."""
    var out = List[UInt8](length=n, fill=0)
    var fd = libc.open_read(path)
    var done = 0
    if fd >= 0 and libc.lseek(fd, at) == at:
        while done < n:
            var got = libc.read_fd(fd, Int(out.unsafe_ptr()) + done, n - done)
            if got <= 0:
                break
            done += got
    if fd >= 0:
        _ = libc.close(fd)
    if done < n:
        raise Error("can't read " + path)
    return out^


def _sync(path: String) raises:
    var fd = libc.open_write(path)
    var ok = fd >= 0 and libc.fsync(fd) == 0
    if fd >= 0:
        _ = libc.close(fd)
    if not ok:
        raise Error("can't write " + path + " (is the disk full?)")


def _put(path: String, at: Int, data: List[UInt8]) raises:
    """`data` at byte `at` of a file that is there."""
    var fd = libc.open_write(path)
    if fd < 0:
        raise Error("can't write " + path)
    var ok = libc.lseek(fd, at) == at
    var done = 0
    while ok and done < len(data):
        var n = libc.write_fd(fd, Int(data.unsafe_ptr()) + done, len(data) - done)
        ok = n > 0
        done += max(n, 0)
    _ = libc.close(fd)
    if not ok:
        raise Error("can't write " + path + " (is the disk full?)")


def _tidy(temp: String):
    try:
        remove_tree(temp)
    except:
        pass


def _transfer(source: Source, address: String, index: Int, temp: String, most: Int, span: String, after: Bool, form: String = "") raises -> String:
    """One transfer of curl's config. Every option is said again for each: curl forgets them at `next`, the ones that keep it on https too."""
    var schemes = "=https" if source.base.startswith("https://") else "=http,https"
    var c = String("next\n") if after else String("")
    c += "url = " + curl_quoted(address) + "\nlocation\nfail\nmax-redirs = 5\nproto = \"" + schemes + "\"\nproto-redir = \"" + schemes + "\"\n"
    c += "connect-timeout = 10\nspeed-limit = 1\nspeed-time = 20\nmax-time = 900\nretry = 2\nretry-max-time = 30\n"
    c += "max-filesize = " + String(most) + "\noutput = " + curl_quoted(temp + "/" + String(index)) + "\n"
    c += "write-out = \"%{stderr}ENDED " + String(index) + " %{response_code} %{size_download} %{exitcode}\\n\"\n"
    if span != "":
        c += "range = \"" + span + "\"\n"
    if form != "":
        c += "data-raw = " + curl_quoted(form) + "\n"
    if source.token != "":
        c += "header = " + curl_quoted("Authorization: Bearer " + source.token) + "\n"
    return c


def _ends(log: String, mut read: Int) -> List[_Ended]:
    """The transfers curl has said are over since the last time (`read`: how much of the log that was; whole lines only)."""
    var out = List[_Ended]()
    var fd = libc.open_read(log)
    if fd < 0:
        return out^
    var n = libc.file_size(fd) - read
    var new = List[UInt8](length=max(n, 0), fill=0)
    var done = 0
    if n > 0 and libc.lseek(fd, read) == read:
        while done < n:
            var got = libc.read_fd(fd, Int(new.unsafe_ptr()) + done, n - done)
            if got <= 0:
                break
            done += got
    _ = libc.close(fd)
    while done > 0 and new[done - 1] != 10:
        done -= 1
    read += done
    new.shrink(done)
    for line in String(from_utf8_lossy=new).splitlines():
        var w = String(line).split(" ")
        if len(w) == 5 and String(w[0]) == "ENDED":
            try:
                out.append(_Ended(Int(String(w[1])), Int(String(w[2])), Int(String(w[3])), Int(String(w[4]))))
            except:
                pass
    return out^


def _why(code: Int, log: String, exit: Int, token: Bool) -> String:
    """Why a piece didn't come, for a person."""
    if code == 401 or code == 403:
        return "it isn't there, or it's private" + (" and this HF_TOKEN doesn't open it" if token else " (HF_TOKEN, when set, is sent)")
    if code == 404:
        return "there's no such thing there"
    if code == 429:
        return "too many requests for now: try again in a few minutes"
    if code >= 500:
        return "it has a problem of its own (" + String(code) + "): try again"
    var last = String("")
    for line in log.splitlines():
        if String(line).startswith("curl: "):
            last = String(line)
    if exit == 63 or "Maximum file size" in last:
        return TOO_MUCH
    if last != "":
        return last
    return "the answer wasn't what was asked for" + (" (" + String(code) + ")" if code > 0 else String(""))


def inside(file: String) -> Bool:
    """A path that stays in the folder it is put in: relative, no empty, "." or ".." part, no backslash or control character."""
    if file == "" or file.byte_length() > 1000:
        return False
    for b in file.as_bytes():
        if b < 32 or b == 127 or b == 92:
            return False
    for part in file.split("/"):
        if String(part) == "" or String(part) == "." or String(part) == ".." or String(part).byte_length() > 200:
            return False
    return True


def encoded(file: String) -> String:
    """A file's path in an address: each part encoded, the slashes kept."""
    var out = String("")
    var parts = file.split("/")
    for i in range(len(parts)):
        out += ("/" if i > 0 else "") + uri_component(String(parts[i]))
    return out^


def megabytes(n: Int) -> String:
    """"8.4 MB"."""
    if n >= 1_000_000_000:
        return String(n // 1_000_000_000) + "." + String(n // 100_000_000 % 10) + " GB"
    return String(n // 1_000_000) + "." + String(n // 100_000 % 10) + " MB"
