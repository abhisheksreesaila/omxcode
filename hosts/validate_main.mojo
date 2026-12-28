# The web host's upload check (goal 62 M7): reads a visitor's CSV or Parquet file with the reader the app uses
# (mojoui.csvio.read_table), in a process of its own, so a file that would crash the reader ends only this check and the
# server goes on for every other visitor. Prints the table's size and the memory its read took ("N rows, M columns,
# K KB once read": the web host refuses a table past its budget before the app reads it in the shared server, round 3);
# exits 1 (with the reason) when it isn't a table.
# With a second argument (KB) it is an omxplorer Server's measure (mojoui.tableroom): the file as the app would open it (a
# third, "document": an .omx with all it describes), a Parquet file too big to read whole a row group at a time, and it ends
# itself after 5 minutes of the processor.
#   scripts/mxbuild.sh hosts/validate_main.mojo -o build/omxplorer/web/validate && build/omxplorer/web/validate file.csv
from omxcore import scan_parquet
from mojoui import libc
from mojoui.csvio import read_table, read_parquet_file, streams
from mojoui.json import Json
from mojoui.omxfile import Investigation, open_investigation, deserialize_inline_table
from mojoui.procstat import status_kb
from mojoui.reportpage import ReportTile, ReportFilter
from mojoui.shared import arguments, exit_with
from mojoui.sheet import Sheet
from mojoui.sheetpage import SheetObject


def peak_restarts() -> Bool:
    """VmHWM counts from now on (Linux); False: it can't."""
    try:
        with open("/proc/self/clear_refs", "w") as f:
            f.write("5")
        return True
    except:
        return False


def main():
    var args = arguments()
    if len(args) < 2:
        print("usage: validate <file.csv|file.parquet>")
        exit_with(2)
    var before = status_kb("VmRSS")
    var base = status_kb("RssAnon")
    if len(args) > 2:
        try:
            with open("/proc/self/oom_score_adj", "w") as f:  # (memory runs out: this ends first, not the server)
                f.write("1000")
        except:
            pass
        libc.limit(0, 300)
        try:
            libc.limit(9, (Int(args[2]) << 10) + (8 << 30))
            var rows = 0
            var columns = 0
            var took = -1
            var document = len(args) > 3 and args[3] == "document"
            if document or args[1].lower().endswith(".parquet"):
                # a document as the app opens it: its table with its styles and formulas, what it describes, the tables kept in it
                var inv = Investigation()
                var kept = List[Sheet]()
                if document:
                    var objects = List[SheetObject]()
                    var tiles = List[ReportTile]()
                    var filter = ReportFilter(-1, 0)
                    var tabs = List[String]()
                    var canvas = List[Int]()
                    kept.append(open_investigation(args[1], inv, objects, tiles, filter, tabs, canvas, "", False, False))
                    for t in inv.tables:
                        if t.inline_json != "":
                            try:
                                kept.append(deserialize_inline_table(Json.parse(t.inline_json), 0, False))
                            except:
                                pass  # (the app leaves such a table out and says so)
                var scan = scan_parquet(args[1])
                rows = scan.rows()
                columns = scan.columns()
                if streams(rows, columns):
                    var every = List[Int]()
                    for c in range(columns):
                        every.append(c)
                    # The file is mapped: its pages read so far count as held, though the system takes them back when it
                    # needs to, so a big file would seem to need its own size. What each group took is counted without
                    # those of the groups before it; where the peak can't start again, all of it is (too much, never too little).
                    took = status_kb("VmHWM") - before
                    for g in range(scan.row_groups()):
                        var paged = status_kb("RssFile") + max(status_kb("RssShmem"), 0)  # (a file on a disk in memory is counted as shared)
                        var again = base >= 0 and paged >= 0 and peak_restarts()
                        _ = scan.read_group(g, every)
                        took = max(took, status_kb("VmHWM") - (paged + base if again else before))
                elif not document:
                    _ = read_parquet_file(args[1], whole=True)
                _ = len(kept) + len(inv.tables)  # (held while the groups were read, as the app does)
            else:
                var imp = read_table(args[1], whole=True)
                rows = imp.rows
                columns = len(imp.columns)
            if took < 0:
                took = status_kb("VmHWM") - before
            print(String(rows) + " rows, " + String(columns) + " columns, " + String(max(took, 0)) + " KB once read")
        except e:
            print("not a table: " + String(e))
            print("0 rows, 0 columns, " + String(max(status_kb("VmHWM") - before, 0)) + " KB once read")
            exit_with(1)
        return
    try:
        var imp = read_table(args[1], whole=True)  # (every row group decoded here, not only a big file's first: goal 62's audit)
        var took = max(status_kb("VmHWM") - before, 0)
        print(String(imp.rows) + " rows, " + String(len(imp.columns)) + " columns, " + String(took) + " KB once read")
    except e:
        print("not a table: " + String(e))
        exit_with(1)
