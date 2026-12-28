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
#   var job = export_job(sheet, order, folder, "moments", source, sql)   # Job[RowsExported]: <name>_<UTC stamp>.parquet + .windows.json
#
# Neither tool takes a start time on its command line, so the time is a comment the shell drops: it is there to read
# and to seek to. A path comes from a cell, which anyone may have written: it is quoted for the shell, and a relative
# one or one with control characters (a paste could end the quotes, or the line) isn't handed off at all.
#
# windows.json: {"schema": "omxplorer.windows.v1", "source", "query", "runs": [names], "windows": [{"run", "robot",
# "bag_file", "t_start_ns", "t_end_ns"}]}, a window a row, in the rows' order. A row with one time (a moment) covers the
# tenth of a second it stands for (mojoui.fleet.HZ); a run's bag_file is its first split.

from omxcore import Table, ColumnKind, Job, JobBody, JobCtl, UNCOMPRESSED, write_parquet
from std.os import listdir
from std.os.path import isdir
from mojoui.clock import now_ns, wall_seconds
from mojoui.files import export_path, file_exists, file_name
from mojoui.fleet import HZ
from mojoui.json import json_string
from mojoui.numformat import civil, two
from mojoui.sheet import Sheet, INT, TEXT
from mojoui.uijobs import start_ui_job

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
        part = "0" + part
    var d = civil(day)
    var year = String(d[0])
    while year.byte_length() < 4:
        year = "0" + year
    return year + "-" + two(d[1]) + "-" + two(d[2]) + "T" + two(t // 3600) + ":" + two((t // 60) % 60) + ":" + two(t % 60) + "." + part + "Z"


def utc_stamp(seconds: Int) -> String:
    """A file name's stamp in UTC: 20240301T123456Z."""
    var s = iso_utc(seconds * NS)
    return String(s[byte=:19]).replace("-", "").replace(":", "") + "Z"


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


def foxglove_line(m: BagMoment) -> String:
    return "foxglove-studio " + shell_quote(m.file) + "  # t_ns=" + String(m.start_ns) + " (" + iso_utc(m.start_ns) + (", +" + m.into + "s" if m.into != "" else String("")) + ")"


def rerun_line(m: BagMoment) -> String:
    return "rerun " + shell_quote(m.file) + "  # t_ns=" + String(m.start_ns) + (" (+" + m.into + "s)" if m.into != "" else String(""))


def path_line(m: BagMoment) -> String:
    """The path and the time, tab-separated (two cells of a spreadsheet, two fields of a script)."""
    return m.file + "\t" + String(m.start_ns)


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
        self.into = s.index("t")
        self.whole = self.start >= 0 and s.name(self.start) == "start_ns"

    def known(self) -> Bool:
        return self.file >= 0 and self.start >= 0


def _safe_path(p: String) -> Bool:
    if not p.startswith("/"):
        return False
    for b in p.as_bytes():
        if Int(b) < 32 or Int(b) == 127:
            return False
    return p.find("\u0085") < 0 and p.find("\u009b") < 0  # (the C1 controls a terminal also obeys: next line, CSI)


def _seconds(text: String) -> String:
    """12.80 → 12.8, 5.00 → 5.0 (a file's column comes back with the places its reader gave it)."""
    var t = text
    while t.find(".") >= 0 and t.endswith("0") and not t.endswith(".0"):
        var less = String(t[byte = : t.byte_length() - 1])
        t = less
    return t


def moment_at(s: Sheet, c: BagColumns, row: Int) -> Optional[BagMoment]:
    """Where `row` is in its bag; None for no row, or one that doesn't say (or whose path isn't safe to paste). Reads the
    table only, never the disk: a view asks this on every rebuild."""
    if not c.known() or row < 0 or row >= s.rows() or not s.alive(row) or s.is_null(c.file, row) or s.is_null(c.start, row):
        return None
    var file = s.plain_text(c.file, row)
    if not _safe_path(file):
        return None
    var start = Int(s.value(c.start, row))
    var end = Int(s.value(c.end, row)) if c.end >= 0 and not s.is_null(c.end, row) else start + MOMENT_NS
    return BagMoment(s.plain_text(c.run, row) if c.run >= 0 else String(""), s.plain_text(c.robot, row) if c.robot >= 0 else String(""),
                     file, start, end, "0.0" if c.whole else (_seconds(s.plain_text(c.into, row)) if c.into >= 0 else String("")))


def in_file(m: BagMoment) -> BagMoment:
    """`m` in the file to open. A run's row names a folder: a loose bag's own file in it (<run>.mcap, beside other runs'),
    else the bag's first split, where the run starts (x_2 before x_10: the shorter name first). A folder that has
    neither, or can't be read, stays as it is: never another run's file."""
    var out = m.copy()
    if not isdir(m.file):
        return out^
    var dir = String(m.file.rstrip("/"))
    for ext in [".mcap", ".db3"]:
        if m.run != "" and m.run.find("/") < 0 and file_exists(dir + "/" + m.run + ext):
            out.file = dir + "/" + m.run + ext
            return out^
    if file_name(dir) != m.run:
        return out^
    var best = String("")
    try:
        for e in listdir(dir):
            var n = String(e)
            if (n.endswith(".mcap") or n.endswith(".db3")) and (best == "" or n.byte_length() < best.byte_length() or (n.byte_length() == best.byte_length() and n < best)):
                best = n
    except:
        pass
    if best != "":
        out.file = dir + "/" + best
    return out^


struct RowsExported(Movable):
    var path: String
    var windows_path: String
    var rows: Int
    var windows: Int  # rows with a place in a bag; the others are in the table only
    var ms: Float64

    def __init__(out self, path: String, windows_path: String, rows: Int, windows: Int):
        self.path = path
        self.windows_path = windows_path
        self.rows = rows
        self.windows = windows
        self.ms = 0.0


def export_rows(s: Sheet, order: List[Int], folder: String, name: String, source: String, query: String, ctl: JobCtl = JobCtl()) raises -> RowsExported:
    """The table's rows as they are on screen (`order`: the grid's sorted rows, empty: as they come; removed rows left
    out, edits and formula columns in) → <name>_<UTC stamp>.parquet, and beside it .windows.json. `source`: the folder
    or file they came from; `query`: the SQL that made them ("": none)."""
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
    for i in range(len(order) if len(order) > 0 else s.rows()):
        if i % 4096 == 0:
            ctl.check()
        var r = order[i] if len(order) > 0 else i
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
            if m.run != last and not (m.run in runs):
                runs.append(m.run)
            last = m.run
            windows += (",\n" if placed > 0 else "\n") + "  {\"run\": " + json_string(m.run) + ", \"robot\": " + json_string(m.robot) + ", \"bag_file\": " + json_string(m.file)
            windows += ", \"t_start_ns\": " + String(m.start_ns) + ", \"t_end_ns\": " + String(m.end_ns) + "}"
            placed += 1
    var base = export_path(folder, name + "_" + utc_stamp(Int(wall_seconds())), "", "rows")
    write_parquet(base + ".parquet", t, "", UNCOMPRESSED)  # (any reader opens it, a build without the codecs too)
    var j = "{\"schema\": " + json_string(WINDOWS_SCHEMA) + ",\n \"source\": " + json_string(source) + ",\n \"query\": " + json_string(query) + ",\n \"runs\": ["
    for k in range(len(runs)):
        j += (", " if k > 0 else "") + json_string(runs[k])
    with open(base + ".windows.json", "w") as f:
        f.write(j + "],\n \"windows\": [" + windows + "]}\n")
    return RowsExported(base + ".parquet", base + ".windows.json", rows, placed)


struct RowsExportJob(JobBody):
    comptime Out = RowsExported
    var sheet: Sheet
    var order: List[Int]
    var folder: String
    var name: String
    var source: String
    var query: String

    def __init__(out self, var sheet: Sheet, var order: List[Int], folder: String, name: String, source: String, query: String):
        self.sheet = sheet^
        self.order = order^
        self.folder = folder
        self.name = name
        self.source = source
        self.query = query

    def run(mut self, ctl: JobCtl) raises -> RowsExported:
        var t0 = now_ns()
        var r = export_rows(self.sheet, self.order, self.folder, self.name, self.source, self.query, ctl)
        r.ms = Float64(now_ns() - t0) / 1e6
        return r^


def export_job(sheet: Sheet, order: List[Int], folder: String, name: String, source: String, query: String) -> Job[RowsExported]:
    """export_rows on a thread of its own, over a snapshot: the person goes on working."""
    return start_ui_job(RowsExportJob(sheet.snapshot(), order.copy(), folder, name, source, query))
