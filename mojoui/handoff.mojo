# mojoui.handoff: from a row that knows its bag back to the tools a robotics person already has (robotics round 1, R2):
# a line to paste for Foxglove or Rerun naming the exact split file and the time in nanoseconds, and the rows on screen as
# Parquet with a windows.json a dataloader reads. A table knows its bags by its columns, whoever made it (a fleet's runs,
# moments and stops: mojoui.fleet; a query's answer that keeps them): a file (bag_file, else bag_dir) and an exact time
# (t_ns, else t_start_ns, else start_ns; its end t_end_ns, else end_ns). Without both, nothing is offered.
#
#   var c = BagColumns(sheet)                        # c.known(): this table can hand rows off
#   var m = moment_at(sheet, c, row)                 # Optional[BagMoment]: None for a row without its bag
#   foxglove_line(in_file(m.value()))                # foxglove-studio '/data/run/x_3.mcap'  # t_ns=1709… (2024-03-01T…Z, +12.8s)
#   rerun_line(…)   path_line(…)                     # rerun '/data/…'  # t_ns=… (+12.8s)     /data/…<tab>1709…
#   var job = export_job(sheet, rows, folder, "moments", source, sql)   # Job[RowsExported]: <name>_<UTC stamp>.parquet + .windows.json
#                                                    # rows: the ones to write, in order (None: all of them; an empty list: none)
#
# Neither tool takes a start time on its command line, so the time is a comment the shell drops: it is there to read
# and to seek to. A path comes from a cell or a folder's listing, which anyone may have written: it is quoted for the
# shell, and a relative one or one with control characters (a paste could end the quotes, or the line) isn't handed off
# at all: the lines themselves are "" for it. The seconds are a number or left out: a comment is no place for a cell's text.
#
# windows.json: {"schema": "omxplorer.windows.v1", "source", "query", "runs": [names], "windows": [{"run", "robot",
# "bag_file", "t_start_ns", "t_end_ns"}]}, a window a row, in the rows' order. `runs`: each run named once, in the order
# the windows first name it; a window whose row names no run has run "" and adds nothing to `runs`. A row with one time
# (a moment) covers the tenth of a second it stands for (mojoui.fleet.HZ); a run's bag_file is the split it starts in.

from omxcore import Table, ColumnKind, Job, JobBody, JobCtl, UNCOMPRESSED, write_parquet
from std.os import makedirs
from std.os.path import isdir
from mojoui.bag import Bag, bag_splits
from mojoui.clock import now_ns, wall_seconds
from mojoui.files import export_path, file_exists, file_name, safe_name
from mojoui.fleet import HZ
from mojoui.json import json_string
from mojoui.numformat import civil, two
from mojoui.sheet import Sheet, INT, DECIMAL, FLOAT, TEXT
from mojoui.uijobs import start_ui_job
from mojoui.utf8 import head

comptime NS = 1_000_000_000
comptime MOMENT_NS = NS // HZ
comptime WINDOWS_SCHEMA = "omxplorer.windows.v1"


def shell_quote(text: String) -> String:
    """`text` as one word of a POSIX shell line, whatever it holds (single quotes; one inside as '\\'')."""
    return "'" + text.replace("'", "'\\''") + "'"


def iso_utc(ns: Int) -> String:
    """Nanoseconds since 1970 as ISO 8601 in UTC, every digit kept: 2024-03-01T12:34:56.123456789Z."""
    var s = ns // NS  # (floors: before 1970 too)
    var day = s // 86400
    var t = s - day * 86400
    var part = String(ns - s * NS)
    while part.byte_length() < 9:
        var part_new = "0" + part
        part = part_new^
    var d = civil(day)
    var year = String(d[0])
    while year.byte_length() < 4:
        var year_new = "0" + year
        year = year_new^
    return year + "-" + two(d[1]) + "-" + two(d[2]) + "T" + two(t // 3600) + ":" + two((t // 60) % 60) + ":" + two(t % 60) + "." + part + "Z"


def utc_stamp(seconds: Int) -> String:
    """A file name's stamp in UTC: 20240301T123456Z."""
    var s = iso_utc(seconds * NS)
    return head(s, 19).replace("-", "").replace(":", "") + "Z"


@fieldwise_init
struct BagMoment(Copyable, Movable):
    """One row's place in its bag: the file (a run's row: the bag's folder, until in_file picks its first split) and the
    exact times on the bag's clock; `into`: seconds into the run as the table says them ("": it doesn't)."""

    var run: String
    var robot: String
    var file: String
    var start_ns: Int
    var end_ns: Int
    var into: String


def safe_path(p: String) -> Bool:
    """A path a line may hold: from the root, no control characters (C0, DEL, and the C1 ones a terminal also obeys)."""
    if not p.startswith("/"):
        return False
    var b = p.as_bytes()
    for i in range(len(b)):
        var c = Int(b[i])
        if c < 32 or c == 127 or (c == 0xC2 and i + 1 < len(b) and Int(b[i + 1]) < 0xA0):  # (C2 80 … C2 9F: U+0080 … U+009F)
            return False
    return True


def _number(text: String) -> Bool:
    """Digits, one sign first, dots: what a line may say of the seconds."""
    var b = text.as_bytes()
    for i in range(len(b)):
        var c = Int(b[i])
        if not ((c >= 48 and c <= 57) or c == 46 or (c == 45 and i == 0)):
            return False
    return len(b) > 0


def _plus(m: BagMoment) -> String:
    """"+12.8s", or "" when the row doesn't say (or says something that isn't a number)."""
    return ("" if m.into.startswith("-") else "+") + m.into + "s" if _number(m.into) else String("")


def foxglove_line(m: BagMoment) -> String:
    """The command, or "" for a path no line may hold."""
    if not safe_path(m.file):
        return ""
    var plus = _plus(m)
    return "foxglove-studio " + shell_quote(m.file) + "  # t_ns=" + String(m.start_ns) + " (" + iso_utc(m.start_ns) + (", " + plus if plus != "" else String("")) + ")"


def rerun_line(m: BagMoment) -> String:
    """The command, or "" for a path no line may hold."""
    if not safe_path(m.file):
        return ""
    var plus = _plus(m)
    return "rerun " + shell_quote(m.file) + "  # t_ns=" + String(m.start_ns) + (" (" + plus + ")" if plus != "" else String(""))


def path_line(m: BagMoment) -> String:
    """The path and the time, tab-separated (two cells of a spreadsheet, two fields of a script); "" for a path no line
    may hold."""
    return m.file + "\t" + String(m.start_ns) if safe_path(m.file) else String("")


def _first(s: Sheet, names: List[String], kind: Int) -> Int:
    for n in names:
        var c = s.index(n)
        if c >= 0 and s.kind(c) == kind:
            return c
    return -1


struct BagColumns(Copyable, Movable):
    """Which of a table's columns say where its rows are in their bags (-1: it lacks one)."""

    var run: Int
    var robot: Int
    var file: Int
    var start: Int
    var end: Int
    var into: Int
    var whole: Bool  # a row is a whole run

    def __init__(out self, s: Sheet):
        self.run = _first(s, ["run"], TEXT)
        self.robot = _first(s, ["robot"], TEXT)
        self.file = _first(s, ["bag_file", "bag_dir"], TEXT)
        self.start = _first(s, ["t_ns", "t_start_ns", "start_ns"], INT)
        self.end = _first(s, ["t_end_ns", "end_ns"], INT)
        self.into = -1  # (a number only: a text column called t is somebody's words)
        for kind in [DECIMAL, INT, FLOAT]:
            if self.into < 0:
                self.into = _first(s, ["t"], kind)
        self.whole = self.start >= 0 and s.name(self.start) == "start_ns"

    def known(self) -> Bool:
        return self.file >= 0 and self.start >= 0


def _seconds(text: String) -> String:
    """12.80 → 12.8, 5.00 → 5.0 (a file's column comes back with the places its reader gave it)."""
    var t = text
    while t.find(".").or_else(-1) >= 0 and t.endswith("0") and not t.endswith(".0"):
        var less = String(t[byte = : t.byte_length() - 1])
        t = less
    return t


def moment_at(s: Sheet, c: BagColumns, row: Int) -> Optional[BagMoment]:
    """Where `row` is in its bag; None for no row, or one that doesn't say (or whose path isn't safe to paste). Reads the
    table only, never the disk: a view asks this on every rebuild."""
    if not c.known() or row < 0 or row >= s.rows() or not s.alive(row) or s.is_null(c.file, row) or s.is_null(c.start, row):
        return None
    var file = s.plain_text(c.file, row)
    if not safe_path(file):
        return None
    var start = Int(s.value(c.start, row))
    var end = Int(s.value(c.end, row)) if c.end >= 0 and not s.is_null(c.end, row) else start + MOMENT_NS
    return BagMoment(s.plain_text(c.run, row) if c.run >= 0 else String(""), s.plain_text(c.robot, row) if c.robot >= 0 else String(""),
                     file, start, end, "0.0" if c.whole else (_seconds(s.plain_text(c.into, row)) if c.into >= 0 else String("")))


def _start_file(files: List[String], start_ns: Int) -> String:
    """The first of a bag's files holding start_ns, else the first with a message in it, else "". Each file's index is
    read on its own, and only until one holds it: the first, nearly always."""
    var first = String("")
    for f in files:
        try:
            var b = Bag.open(f)
            if b.files[0].messages() == 0:
                continue
            if b.start_ns <= start_ns <= b.end_ns:
                return f
            if first == "":
                first = f
        except:
            pass
    return first


def in_file(m: BagMoment) -> BagMoment:
    """`m` in the file to open. A run's row names a folder: a bag's own (its metadata.yaml, or files under its name) is
    read as mojoui.bag reads it, and the file is the split the run starts in; a loose bag is its own file in the folder
    it shares with others (<run>.mcap). A folder where neither is found, or whose file no line may hold, stays as it is:
    never another run's file."""
    var out = m.copy()
    if not isdir(m.file):
        return out^
    var dir = String(m.file.rstrip("/"))
    var found = String("")
    var whole = file_exists(dir + "/metadata.yaml")
    if not whole and m.run != "" and m.run.find("/").or_else(-1) < 0:
        for ext in [".mcap", ".db3", ".MCAP", ".DB3"]:
            if found == "" and file_exists(dir + "/" + m.run + ext):
                found = dir + "/" + m.run + ext
    if found == "" and (whole or file_name(dir) == m.run):
        try:
            var problems = List[String]()
            found = _start_file(bag_splits(dir, problems), m.start_ns)
        except:
            pass  # (a folder mojoui.bag refuses names no file)
    if found != "" and safe_path(found):
        out.file = found
    return out^


struct RowsExported(Movable):
    var folder: String  # where the two files are: the folder asked for, or their own in it (together)
    var path: String
    var windows_path: String
    var rows: Int
    var windows: Int  # rows with a place in a bag; the others are in the table only
    var said: String  # what was written, when it isn't rows and windows (mojoui.episodelist: "172 dropped, 12 kept")
    var line: String  # a command that uses it ("": none)
    var ms: Float64

    def __init__(out self, folder: String, path: String, windows_path: String, rows: Int, windows: Int):
        self.folder = folder
        self.path = path
        self.windows_path = windows_path
        self.rows = rows
        self.windows = windows
        self.said = ""
        self.line = ""
        self.ms = 0.0


def export_name(folder: String, name: String, seconds: Int) -> String:
    """<folder>/<name>_<UTC stamp>, a name no export there has yet (a second one in the same second: …Z_2). A long name
    gives way to the stamp (a file name's cap would cut the stamp off: mojoui.files.safe_name)."""
    var stem = safe_name(name, "rows")
    if stem.byte_length() > 72:
        var less = head(stem, 72)
        stem = less
    stem += "_" + utc_stamp(seconds)
    var base = export_path(folder, stem, "", "rows")
    var k = 1
    while file_exists(base + ".parquet") or file_exists(base + ".windows.json") or isdir(base):
        k += 1
        base = export_path(folder, stem + "_" + String(k), "", "rows")
    return base


def export_rows(s: Sheet, order: Optional[List[Int]], folder: String, name: String, source: String, query: String, together: Bool = False,
                ctl: JobCtl = JobCtl()) raises -> RowsExported:
    """Rows of the table as they are on screen (`order`: the sheet's rows to write, in that order, an empty list writing
    none; None: every row as it comes; removed rows left out, edits and formula columns in) → <name>_<UTC stamp>.parquet,
    and beside it .windows.json. `together`: the two in a folder of their own, named the same (one thing to hand over).
    `source`: the folder or file the rows came from; `query`: the SQL that made them ("": none)."""
    var t = Table.empty()
    var cols = s.columns()
    for c in range(cols):
        _ = t.add_column(s.name(c), ColumnKind(s.kind(c)), s.scale(c))
    var known = BagColumns(s)
    var runs = List[String]()
    var last = String("")
    var windows = String("")
    var placed = 0
    var rows = 0
    for i in range(len(order.value()) if order else s.rows()):
        if i % 4096 == 0:
            ctl.check()
        var r = order.value()[i] if order else i
        if r < 0 or r >= s.rows() or not s.alive(r):
            continue
        rows += 1
        for c in range(cols):
            if s.is_null(c, r):
                t.append_null(c)
            elif s.kind(c) == TEXT:
                t.append_text(c, s.plain_text(c, r))
            else:
                t.append(c, s.value(c, r))
        var at = moment_at(s, known, r)
        if at:
            var m = in_file(at.value())
            if m.run != "" and m.run != last and not (m.run in runs):
                runs.append(m.run)
            last = m.run
            windows += (",\n" if placed > 0 else "\n") + "  {\"run\": " + json_string(m.run) + ", \"robot\": " + json_string(m.robot) + ", \"bag_file\": " + json_string(m.file)
            windows += ", \"t_start_ns\": " + String(m.start_ns) + ", \"t_end_ns\": " + String(m.end_ns) + "}"
            placed += 1
    var base = export_name(folder, name, Int(wall_seconds()))
    var into = folder
    if together:
        into = base
        makedirs(into, exist_ok=True)
        base = into + "/" + file_name(into)
    write_parquet(base + ".parquet", t, "", UNCOMPRESSED)  # (any reader opens it, a build without the codecs too)
    var j = "{\"schema\": " + json_string(WINDOWS_SCHEMA) + ",\n \"source\": " + json_string(source) + ",\n \"query\": " + json_string(query) + ",\n \"runs\": ["
    for k in range(len(runs)):
        j += (", " if k > 0 else "") + json_string(runs[k])
    with open(base + ".windows.json", "w") as f:
        f.write(j + "],\n \"windows\": [" + windows + "]}\n")
    return RowsExported(into, base + ".parquet", base + ".windows.json", rows, placed)


struct RowsExportJob(JobBody):
    comptime Out = RowsExported
    var sheet: Sheet
    var order: Optional[List[Int]]
    var together: Bool
    var folder: String
    var name: String
    var source: String
    var query: String

    def __init__(out self, var sheet: Sheet, var order: Optional[List[Int]], folder: String, name: String, source: String, query: String, together: Bool):
        self.sheet = sheet^
        self.order = order^
        self.together = together
        self.folder = folder
        self.name = name
        self.source = source
        self.query = query

    def run(mut self, ctl: JobCtl) raises -> RowsExported:
        var t0 = now_ns()
        var r = export_rows(self.sheet, self.order, self.folder, self.name, self.source, self.query, self.together, ctl)
        r.ms = Float64(now_ns() - t0) / 1e6
        return r^


def export_job(sheet: Sheet, order: Optional[List[Int]], folder: String, name: String, source: String, query: String, together: Bool = False) -> Job[RowsExported]:
    """export_rows on a thread of its own, over a snapshot: the person goes on working."""
    return start_ui_job(RowsExportJob(sheet.snapshot(), order.copy(), folder, name, source, query, together))
