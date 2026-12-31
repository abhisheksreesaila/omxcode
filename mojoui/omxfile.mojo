# mojoui.omxfile: an omxplorer document on disk, one file `name.omx` (format 2): a Parquet file written by MX frame
# (no Python) whose columns are the table as it stands (the session's edits, added and removed rows baked in; kinds,
# decimal scales, dictionaries and empty cells are Parquet's own) and whose metadata ("omx") is JSON: each column's
# format, the formula columns (their text and format), the sheet's charts and pivots, and the Report (its tiles and
# its filter, as a column and a word), each column's style and every styled cell (mojoui.cellstyle: bold, colours,
# alignment…), and the tabs' names. Other tools can read its columns.
#
# Format 1 (the pyarrow shim's files) is refused with a message that says so.

from mojoui.tableroom import hold_table, Held
from omxcore import (write_parquet, read_parquet, scan_parquet, ParquetScan, Table, UNCOMPRESSED, JobCtl,
                     INT as MX_INT, DECIMAL as MX_DECIMAL, TEXT as MX_TEXT, DATE as MX_DATE, BOOL as MX_BOOL, FLOAT as MX_FLOAT, TIMESTAMP as MX_TIMESTAMP)
from mojoui.sheet import Sheet, WaitingFormula, WaitingSpec, placeholder_sheet, is_dated, INT, DECIMAL, TEXT, BOOL, DATE, FLOAT, TIMESTAMP
from mojoui.csvio import streams, read_table, shared_import
from mojoui.files import file_exists, file_name
from mojoui import libc
from mojoui.shared import environment
from mojoui.json import Json, json_string
from mojoui.numformat import ColumnFormat
from mojoui.cellstyle import ALL_PARTS
from mojoui.sheetpage import SheetObject, OBJ_CHART, OBJ_PIVOT, COMBINE_SUM, COMBINE_COUNT, COMBINE_P90, ORDER_TABLE, ORDER_AZ
from mojoui.reportpage import ReportTile, ReportFilter, new_tile, TILE_SUM, TILE_COUNT, TILE_CHART, TILE_DISTINCT, TILE_LAST

comptime FORMAT = 2
comptime FORMAT_INV = 3  # full investigation (format 2 superset: tables, media, docs, tracks, links, queries, card charts/tiles, data_dir refs)
comptime INLINE_MAX_ROWS = 2000  # cap for inline secondary/query tables stored inside .omx
comptime INLINE_MAX_BYTES = 2 * 1024 * 1024  # 2 MB cap per inline table JSON
comptime REF_TABLE_THRESHOLD = 500_000  # primary tables larger than this (or streamed) inside data_dir save as reference + edits


def _has_dotdot_segment(p: String) -> Bool:
    return p == ".." or p.startswith("../") or p.endswith("/..") or p.find("/../").or_else(-1) >= 0


def relativize_path(path: String, data_dir: String) -> String:
    """Path relative to `data_dir` (e.g. "robot/F00118.mp4"), or "" if outside `data_dir` or unsafe."""
    var base = String(data_dir.strip().rstrip("/"))
    var p = String(path.strip())
    if base == "" or p == "" or p.find("\x00").or_else(-1) >= 0 or p.find("\\").or_else(-1) >= 0 or _has_dotdot_segment(p):
        return String("")
    var prefix = base + "/"
    if not p.startswith(prefix):
        return String("")
    var rel = String(p[byte = prefix.byte_length():])
    if rel == "" or rel.startswith("/") or _has_dotdot_segment(rel):
        return String("")
    return rel^


def resolve_data_path(ref_path: String, data_dir: String) -> String:
    """Resolve a relative `ref_path` inside `data_dir`, refusing absolute paths, backslashes, NUL bytes, or `..` segments."""
    var base = String(data_dir.strip().rstrip("/"))
    var r = String(ref_path.strip())
    if base == "" or r == "" or r.startswith("/") or r.find("\x00").or_else(-1) >= 0 or r.find("\\").or_else(-1) >= 0 or _has_dotdot_segment(r):
        return String("")
    return base + "/" + r


def _schema_stub_table(sheet: Sheet) raises -> Table:
    """0-row Table preserving the primary sheet's stored columns, kinds, and scales (for big-table ref_only saves)."""
    var t = Table.empty()
    for c in range(sheet.stored()):
        var k = sheet.kind(c)
        if k == DECIMAL:
            _ = t.add_column(sheet.name(c), MX_DECIMAL, sheet.scale(c))
        elif k == INT:
            _ = t.add_column(sheet.name(c), MX_INT)
        elif k == DATE:
            _ = t.add_column(sheet.name(c), MX_DATE)
        elif k == TIMESTAMP:
            _ = t.add_column(sheet.name(c), MX_TIMESTAMP, sheet.scale(c))
        elif k == BOOL:
            _ = t.add_column(sheet.name(c), MX_BOOL)
        elif k == FLOAT:
            _ = t.add_column(sheet.name(c), MX_FLOAT, sheet.scale(c))
        else:
            _ = t.add_column(sheet.name(c), MX_TEXT)
    return t^


def serialize_inline_table(sheet: Sheet, max_rows: Int = INLINE_MAX_ROWS, max_bytes: Int = INLINE_MAX_BYTES) -> String:
    """Compact JSON encoding of a small secondary/query sheet (exact column types, scales, nulls, float64 bits).
    Returns "" if the sheet exceeds max_rows or max_bytes."""
    var rows = sheet.rows()
    var cols = sheet.stored()
    if cols <= 0 or rows > max_rows:
        return String("")
    var out = String('{"cols":[')
    for c in range(cols):
        if c > 0:
            out += ","
        out += '{"n":' + json_string(sheet.name(c)) + ',"k":' + String(sheet.kind(c)) + ',"s":' + String(sheet.scale(c)) + "}"
    out += '],"data":['
    for c in range(cols):
        if c > 0:
            out += ","
        var k = sheet.kind(c)
        if k == TEXT:
            var words = List[String]()
            var idx_map = Dict[String, Int]()
            var col_idx = String("[")
            var first = True
            for r in range(rows):
                if not sheet.alive(r):
                    continue
                if not first:
                    col_idx += ","
                first = False
                if sheet.is_null(c, r):
                    col_idx += "-1"
                else:
                    var w = sheet.plain_text(c, r)
                    var pos = idx_map.get(w, -1)
                    if pos < 0:
                        pos = len(words)
                        words.append(w)
                        idx_map[w] = pos
                    col_idx += String(pos)
            col_idx += "]"
            out += '{"w":['
            for wi in range(len(words)):
                if wi > 0:
                    out += ","
                out += json_string(words[wi])
            out += '],"i":' + col_idx + "}"
        else:
            out += "["
            var first = True
            for r in range(rows):
                if not sheet.alive(r):
                    continue
                if not first:
                    out += ","
                first = False
                if sheet.is_null(c, r):
                    out += "null"
                elif k == FLOAT:
                    out += json_string(String(sheet.value(c, r)))  # bit-exact int64 string for float64
                else:
                    out += String(sheet.value(c, r))
            out += "]"
        if out.byte_length() > max_bytes:
            return String("")
    out += "]}"
    return out^ if out.byte_length() <= max_bytes else String("")


def deserialize_inline_table(j: Json, node: Int, use_gpu: Bool = False) raises -> Sheet:
    """Rebuilds a Sheet from JSON written by serialize_inline_table, validating equal column lengths."""
    var cols = j.get(node, "cols")
    var data = j.get(node, "data")
    var ncols = j.size(cols)
    if ncols <= 0 or j.size(data) != ncols:
        raise Error("invalid inline table")
    var t = Table.empty()
    var kinds = List[Int]()
    for c in range(ncols):
        var spec = j.at(cols, c)
        var name = j.text(j.get(spec, "n"))
        var k = j.number(j.get(spec, "k"), TEXT)
        var s = j.number(j.get(spec, "s"), 0)
        kinds.append(k)
        if k == DECIMAL:
            _ = t.add_column(name, MX_DECIMAL, s)
        elif k == INT:
            _ = t.add_column(name, MX_INT)
        elif k == DATE:
            _ = t.add_column(name, MX_DATE)
        elif k == TIMESTAMP:
            _ = t.add_column(name, MX_TIMESTAMP, s)
        elif k == BOOL:
            _ = t.add_column(name, MX_BOOL)
        elif k == FLOAT:
            _ = t.add_column(name, MX_FLOAT, s)
        else:
            _ = t.add_column(name, MX_TEXT)
    var expected_rows = -1
    for c in range(ncols):
        var k = kinds[c]
        var col_node = j.at(data, c)
        var n = j.size(j.get(col_node, "i")) if k == TEXT else j.size(col_node)
        if expected_rows < 0:
            expected_rows = n
        elif n != expected_rows:
            raise Error("inline table column lengths do not match")
    for c in range(ncols):
        var k = kinds[c]
        var col_node = j.at(data, c)
        if k == TEXT:
            var wnode = j.get(col_node, "w")
            var inode = j.get(col_node, "i")
            var nwords = j.size(wnode)
            for wi in range(nwords):
                _ = t.add_word(c, j.text(j.at(wnode, wi)))
            for ri in range(j.size(inode)):
                var code = j.number(j.at(inode, ri), -1)
                if code < 0 or code >= nwords:
                    t.append_null(c)
                else:
                    t.append(c, Int64(code))
        else:
            for ri in range(j.size(col_node)):
                var cell = j.at(col_node, ri)
                if k == FLOAT:
                    var s = j.text(cell)
                    if s == "":
                        t.append_null(c)
                    else:
                        t.append(c, Int64(Int(s)))
                else:
                    if not j.is_whole(cell):
                        t.append_null(c)
                    else:
                        t.append(c, Int64(j.number(cell)))
    return Sheet(t^.share(), use_gpu)


@fieldwise_init
struct SavedTableRef(Copyable, Movable):
    var name: String
    var source_ref: String  # relative path inside OMX_DATA_DIR ("" if not inside data_dir)
    var abs_path: String  # desktop fallback ("" when public)
    var sql: String  # SQL query that produced this card ("" for file tables)
    var note: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var inline_json: String  # JSON from serialize_inline_table ("" when external-only)
    var old_answer: Bool  # a query's rows, kept when it was asked again and failed (TableCard.old_answer)

    def __init__(out self, name: String, source_ref: String, abs_path: String, sql: String, note: String, x: Int, y: Int, w: Int,
                 h: Int, inline_json: String):
        """A table that holds what it says it does."""
        self = Self(name, source_ref, abs_path, sql, note, x, y, w, h, inline_json, False)


@fieldwise_init
struct SavedMediaRef(Copyable, Movable):
    var name: String
    var source_ref: String
    var abs_path: String
    var kind: Int
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var time: Float64  # playhead seconds for videos


@fieldwise_init
struct SavedDocRef(Copyable, Movable):
    var name: String
    var source_ref: String
    var abs_path: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var file_idx: Int
    var page: Int


@fieldwise_init
struct SavedTrackRef(Copyable, Movable):
    var name: String
    var source_ref: String
    var video_ref: String
    var metric: Int
    var x: Int
    var y: Int
    var w: Int
    var h: Int


@fieldwise_init
struct SavedLink(Copyable, Movable):
    var kind: Int
    var a_card: String
    var a_col: String
    var a_table: String
    var b_card: String
    var b_col: String
    var b_table: String
    var scale: Float64
    var offset: Float64
    var scale_y: Float64
    var offset_y: Float64
    var by: Int


@fieldwise_init
struct SavedQueryItem(Copyable, Movable):
    var name: String
    var sql: String
    var ask: String
    var result_table: String


@fieldwise_init
struct SavedCardObject(Copyable, Movable):
    var source: String  # TableCard name
    var kind: Int
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var value_col: String
    var group_col: String
    var across_col: String
    var style: Int
    var combine: Int
    var order: Int
    var top: Int
    var part: Int


@fieldwise_init
struct SavedCardTile(Copyable, Movable):
    var source: String
    var kind: Int
    var col_name: String
    var group_name: String
    var combine: Int
    var order: Int
    var top: Int
    var part: Int


struct Investigation(Movable):
    """Full omxplorer investigation state (format 3): references into OMX_DATA_DIR, inline query results, media + playhead,
    documents, tracks, links, QueryBook, card-sourced charts/pivots/tiles, and view layout."""

    var format_version: Int
    var source_ref: String  # primary table relative path inside OMX_DATA_DIR
    var source_abs: String  # desktop fallback for primary table
    var ref_only: Bool  # primary table rows live in source_ref (Parquet holds 0-row schema stub)
    var tables: List[SavedTableRef]
    var media: List[SavedMediaRef]
    var docs: List[SavedDocRef]
    var tracks: List[SavedTrackRef]
    var links: List[SavedLink]
    var queries: List[SavedQueryItem]
    var qb_active: Int
    var card_objects: List[SavedCardObject]
    var card_tiles: List[SavedCardTile]
    var dest: Int
    var sidecar_mode: Int
    var sidecar_tab: Int
    var missing_refs: List[String]

    def __init__(out self):
        self.format_version = FORMAT_INV
        self.source_ref = ""
        self.source_abs = ""
        self.ref_only = False
        self.tables = List[SavedTableRef]()
        self.media = List[SavedMediaRef]()
        self.docs = List[SavedDocRef]()
        self.tracks = List[SavedTrackRef]()
        self.links = List[SavedLink]()
        self.queries = List[SavedQueryItem]()
        self.qb_active = 0
        self.card_objects = List[SavedCardObject]()
        self.card_tiles = List[SavedCardTile]()
        self.dest = 0
        self.sidecar_mode = 0
        self.sidecar_tab = 0
        self.missing_refs = List[String]()

    def all_refs(self) -> List[String]:
        """Every unique safe relative data-folder ref referenced by this investigation (filtering unsafe paths)."""
        var seen = Dict[String, Bool]()
        var out = List[String]()
        var raw = List[String]()
        if self.source_ref != "":
            raw.append(self.source_ref)
        for t in self.tables:
            if t.source_ref != "":
                raw.append(t.source_ref)
        for m in self.media:
            if m.source_ref != "":
                raw.append(m.source_ref)
        for d in self.docs:
            if d.source_ref != "":
                raw.append(d.source_ref)
        for tr in self.tracks:
            if tr.source_ref != "":
                raw.append(tr.source_ref)
            if tr.video_ref != "":
                raw.append(tr.video_ref)
        for r in raw:
            var clean = String(r.strip())
            if clean == "" or clean.startswith("/") or clean.find("\x00").or_else(-1) >= 0 or clean.find("\\").or_else(-1) >= 0 or _has_dotdot_segment(clean):
                continue
            if not seen.get(clean, False):
                seen[clean] = True
                out.append(clean^)
        return out^


def format_json(f: ColumnFormat) -> String:
    return ('{"style": ' + String(f.style) + ', "decimals": ' + String(f.decimals) + ', "thousands": ' + ("true" if f.thousands else "false")
            + ', "parens": ' + ("true" if f.parens else "false") + ', "symbol": ' + json_string(f.symbol) + "}")


def metadata(sheet: Sheet, objects: List[SheetObject], tiles: List[ReportTile], filter: ReportFilter, tab_names: List[String] = [],
             canvas: List[Int] = []) -> String:
    var stored = sheet.stored()
    var meta = String('{"omx": ' + String(FORMAT) + ', "columns": [')
    for c in range(stored):
        meta += ("," if c > 0 else "") + '{"name": ' + json_string(sheet.name(c)) + ', "format": ' + format_json(sheet.format_of(c))
        meta += ', "style": ' + String(sheet.column_style(c).bits) + "}"
    meta += '], "formulas": ['
    for f in range(sheet.columns() - stored):
        meta += ("," if f > 0 else "") + '{"text": ' + json_string(sheet.frame.formula_text(stored + f))
        meta += ', "format": ' + format_json(sheet.format_of(stored + f)) + ', "style": ' + String(sheet.column_style(stored + f).bits) + "}"
    var later = sheet.waiting_to_save()  # (after the sheet's own: nothing there reads them)
    for f in range(len(later)):
        meta += ("," if sheet.columns() - stored + f > 0 else "") + '{"text": ' + json_string(later[f].text)
        meta += ', "format": ' + format_json(later[f].format) + ', "style": ' + String(later[f].style) + ', "waiting": true}'
    meta += '], "cells": ['  # (column, row as saved: removed rows don't count, bits)
    var cells = sheet.styled_cells(later)
    var row = 0
    var saved = 0  # rows alive before `row`
    var first = True
    for cell in cells:
        if not sheet.alive(cell[1]):
            continue
        while row < cell[1]:
            if sheet.alive(row):
                saved += 1
            row += 1
        meta += ("" if first else ",") + "[" + String(cell[0]) + "," + String(saved) + "," + String(cell[2]) + "]"
        first = False
    if len(canvas) >= 6:  # (goal 78: a free canvas: its zoom and the table's place; the objects keep their own x, y, w, h)
        meta += '], "canvas": {"free": 1, "zoom": ' + String(canvas[0]) + ', "table": [' + String(canvas[1]) + "," + String(canvas[2]) + "," + String(canvas[3]) + "," + String(canvas[4]) + "]"
        meta += ', "touched": ' + String(canvas[5]) + "}"
        meta += ', "tabs": ['
    else:
        meta += '], "tabs": ['
    for k in range(len(tab_names)):
        meta += ("," if k > 0 else "") + json_string(tab_names[k])
    meta += '], "objects": ['
    for k in range(len(objects)):
        ref o = objects[k]
        meta += ("," if k > 0 else "") + ('{"kind": ' + String(o.kind) + ', "x": ' + String(o.x) + ', "y": ' + String(o.y) + ', "w": ' + String(o.w)
                                          + ', "h": ' + String(o.h) + ', "value": ' + String(o.value) + ', "group": ' + String(o.group)
                                          + ', "across": ' + String(o.across) + ', "style": ' + String(o.style) + spec_json(o, sheet) + "}")
    meta += _waiting_json(sheet, sheet.waiting.objects, later, len(objects) == 0)
    meta += '], "report": {"tiles": ['
    for k in range(len(tiles)):
        meta += ("," if k > 0 else "") + '{"kind": ' + String(tiles[k].kind) + ', "col": ' + String(tiles[k].col) + ', "group": ' + String(tiles[k].group) + spec_json(tiles[k].chart, sheet) + "}"
    meta += _waiting_json(sheet, sheet.waiting.tiles, later, len(tiles) == 0)
    meta += '], "filter": {"col": ' + String(filter.col) + ', "word": '
    meta += json_string(sheet.text_of(filter.col, Int64(filter.code)) if filter.col >= 0 else "") + "}}}"
    return meta


def _waiting_json(sheet: Sheet, specs: List[WaitingSpec], later: List[WaitingFormula], var first: Bool) -> String:
    """The charts or tiles that wait, as they were saved, their columns under the numbers this file gives them. One that reads a
    formula taken off the sheet since goes with it, as a shown one does."""
    var out = String("")
    for spec in specs:
        var one = spec.body
        var gone = False
        for c in spec.columns:
            var n = sheet.saved_number(c[1], c[2], later)
            gone = gone or n == -2
            one += ("," if one != "" else "") + json_string(c[0]) + ":" + String(n)
        if not gone:
            out += ("" if first else ",") + "{" + one + "}"
            first = False
    return out^


def spec_json(o: SheetObject, sheet: Sheet) -> String:
    """A chart's spec as JSON keys (goal 28; all optional: an older file has none and opens as it was). The filter keeps
    its value as text, like the Report's, so it survives the column's codes changing."""
    var only = String("")
    if o.only_col >= 0:
        only = ', "only_col": ' + String(o.only_col) + ', "only_word": ' + json_string(sheet.text_of(o.only_col, Int64(o.only_code)) if sheet.kind(o.only_col) == TEXT else String(o.only_code))
    var num = String("")
    if o.num_col >= 0 and o.num_op != 0:
        num = ', "num_col": ' + String(o.num_col) + ', "num_op": ' + String(o.num_op) + ', "num_lo": ' + String(o.num_lo) + ', "num_hi": ' + String(o.num_hi)
    return ', "combine": ' + String(o.combine) + ', "order": ' + String(o.order) + ', "top": ' + String(o.top) + ', "part": ' + String(o.part) + only + num


def read_spec(j: Json, node: Int, mut o: SheetObject, sheet: Sheet):
    """The keys spec_json wrote, each checked (an unknown value keeps the default, a condition that isn't here is left out)."""
    _ = _read_whole_spec(j, node, o, sheet, List[Int]())


def _read_whole_spec(j: Json, node: Int, mut o: SheetObject, sheet: Sheet, columns: List[Int]) -> Bool:
    """read_spec, its columns through `columns` (_saved_columns). False when it has a condition this table can't ask: without it
    the chart would count every row."""
    var combine = j.number(j.get(node, "combine"), COMBINE_SUM)
    o.combine = combine if COMBINE_SUM <= combine <= COMBINE_P90 else COMBINE_SUM
    var order = j.number(j.get(node, "order"), ORDER_TABLE)
    o.order = order if ORDER_TABLE <= order <= ORDER_AZ else ORDER_TABLE
    o.top = max(j.number(j.get(node, "top"), 0), 0)
    var part = j.number(j.get(node, "part"), 0)
    o.part = part if 0 <= part <= 3 and (part == 0 or (0 <= o.group < sheet.columns() and is_dated(sheet.kind(o.group)))) else 0
    var only = _here(columns, j.number(j.get(node, "only_col"), -1))
    o.only_col = -1  # (every row, unless the file names a filter it still can)
    var nc = _here(columns, j.number(j.get(node, "num_col"), -1))
    var op = j.number(j.get(node, "num_op"), 0)
    o.num_col = -1
    o.num_op = 0
    if 0 <= nc < sheet.columns() and (sheet.kind(nc) == INT or sheet.kind(nc) == DECIMAL) and 1 <= op <= 5:  # (a number condition on a number column)
        o.num_col = nc
        o.num_op = op
        o.num_lo = j.number(j.get(node, "num_lo"), 0)
        o.num_hi = j.number(j.get(node, "num_hi"), 0)
    if 0 <= only < sheet.columns() and (sheet.kind(only) == TEXT or sheet.kind(only) == BOOL):
        var word = j.text(j.get(node, "only_word"))
        if sheet.kind(only) == BOOL:
            o.only_col = only
            o.only_code = 1 if word == "1" else 0
        else:
            for code in range(sheet.word_count(only)):
                if sheet.text_of(only, Int64(code)) == word:
                    o.only_col = only
                    o.only_code = code
    var asked = j.number(j.get(node, "only_col"), -1) >= 0
    var asked_number = j.number(j.get(node, "num_col"), -1) >= 0 and op != 0
    return (o.only_col >= 0 or not asked) and (o.num_col >= 0 or not asked_number)


def save_omx(path: String, sheet: Sheet, objects: List[SheetObject] = [], tiles: List[ReportTile] = [],
             filter: ReportFilter = ReportFilter(-1, 0), tab_names: List[String] = [], canvas: List[Int] = []) raises:
    """Writes the table as it stands (every alive row, the edits applied), its styles, the sheet's charts and pivots,
    the Report (its tiles and filter) and the tabs' names to `path` (.omx)."""
    # uncompressed for now: a document saved on Linux must open on the Mac build, which has no zstd or snappy (vendoring static codecs for it is a follow-up)
    var meta = metadata(sheet, objects, tiles, filter, tab_names, canvas)
    if sheet.streamed():  # (D-214: streamed out a row group at a time, the edits applied; atomic, so it may replace the file it reads)
        sheet.frame.save(path, meta, UNCOMPRESSED)
    else:
        write_parquet(path, sheet.frame.bake(), meta, UNCOMPRESSED)


def format_from(j: Json, node: Int) -> ColumnFormat:
    """A saved format, or Automatic if it isn't one this code can draw."""
    if node < 0:
        return ColumnFormat.auto()
    var f = ColumnFormat(j.number(j.get(node, "style")), j.number(j.get(node, "decimals"), -1), j.flag(j.get(node, "thousands"), True),
                         j.flag(j.get(node, "parens")), j.text(j.get(node, "symbol"), "$"))
    return f^ if f.valid() else ColumnFormat.auto()


def is_number(sheet: Sheet, c: Int) -> Bool:
    return 0 <= c < sheet.columns() and (sheet.kind(c) == INT or sheet.kind(c) == DECIMAL)


def is_text(sheet: Sheet, c: Int) -> Bool:
    return 0 <= c < sheet.stored() and sheet.kind(c) == TEXT


def read_meta(path: String, mut table: Table) raises -> Json:
    """The file's table (moved into `table`) and its metadata, refused unless it is a format-2 omxplorer document."""
    var r = read_parquet(path)
    table = r.take_table()
    if table.columns() == 0:
        raise Error("it has no columns")
    return parse_meta(r.metadata)


def parse_meta(text: String) raises -> Json:
    """A document's "omx" metadata, accepting format 2 (single sheet) and format 3 (full investigation)."""
    if text == "":
        raise Error("it isn't an omxplorer document")
    var most = environment("OMX_META_MAX")  # (mojoui.tableroom's checker sets it: a document's JSON takes many times its length to read)
    if most != "" and text.byte_length() > Int(most):
        raise Error("its description (styles, charts, tables kept inside) is over " + String(Int(most) >> 20) + " MB")
    var j = Json.parse(text)
    var version = j.number(j.get(0, "omx"))
    if version == 1:
        raise Error("it was saved by an older omxplorer (format 1); open the original CSV and save it again")
    if version > FORMAT_INV:
        raise Error("it was saved by a newer omxplorer (format " + String(version) + "); upgrade omxplorer to open it")
    if version != FORMAT and version != FORMAT_INV:
        raise Error("it isn't an omxplorer document")
    return j^


def open_omx(path: String, use_gpu: Bool = True) raises -> Sheet:
    """Reads `path` (.omx): the table, its formula columns and every column's format."""
    var j = Json()
    return read_document(path, j, use_gpu)


def read_document(path: String, mut j: Json, use_gpu: Bool) raises -> Sheet:
    """The table with its formulas and formats; `j` is the file's metadata (the objects and the Report are in it).
    A document too big for memory (as for a Parquet file, D-184) opens streamed (D-214)."""
    var held = _hold(path)
    try:
        return _read_document(held.path, j, use_gpu)
    except e:
        raise Error(held.words(e))
    finally:
        held.let_go()


def _hold(path: String, job: JobCtl = JobCtl(), wait_s: Int = 0) raises -> Held:
    try:
        return hold_table(path, job, wait_s, document=True)
    except e:
        raise Error("can't open " + path + ": " + String(e))


def _read_document(path: String, mut j: Json, use_gpu: Bool) raises -> Sheet:
    var sheet = placeholder_sheet()
    var big = Optional[ParquetScan](None)
    try:
        var scan = scan_parquet(path)  # (the footer only: how big it is)
        if scan.columns() > 0 and streams(scan.rows(), scan.columns()):
            big = scan^
    except:
        pass  # (not Parquet, or unreadable: the whole read below says why, as it always has)
    var streamed = Bool(big)
    if streamed:  # (decided first: a big document's metadata problems are reported, never "fixed" by reading it whole)
        try:
            j = parse_meta(big.value().metadata())
        except e:
            raise Error("can't open " + path + ": " + String(e))
        sheet = Sheet(big.value(), use_gpu)
    else:
        var table = Table()
        try:
            j = read_meta(path, table)
        except e:
            raise Error("can't open " + path + ": " + String(e))
        sheet = Sheet(table^.share(), use_gpu)
    _apply_meta_to_sheet(sheet, j, path)
    return sheet^


def style_from(j: Json, node: Int) -> Int:
    """A saved style's bits, or plain if it isn't a style this code knows."""
    var bits = j.number(node, 0) if node >= 0 else 0
    return bits if bits & ~ALL_PARTS == 0 and bits >= 0 else 0


def _here(columns: List[Int], saved: Int) -> Int:
    """A saved column's number on this sheet (`columns`: _saved_columns; empty: as it is); -1 when it isn't on it."""
    if saved < 0:
        return -1
    if len(columns) == 0:
        return saved
    return columns[saved] if saved < len(columns) else -1


def _saved_columns(j: Json, sheet: Sheet) -> List[Int]:
    """For each column the file has (stored, then its formulas): its number on this sheet, -1 for a formula that waits."""
    var out = List[Int]()
    for c in range(sheet.stored()):
        out.append(c)
    var formulas = j.get(0, "formulas")
    for k in range(j.size(formulas)):
        out.append(sheet.index(_formula_name(j, k)))
    return out^


def _formula_name(j: Json, k: Int) -> String:
    return String(j.text(j.get(j.at(j.get(0, "formulas"), k), "text")).split("=")[0].strip())


def _is_column_key(key: String) -> Bool:
    return key in ["value", "group", "across", "col", "only_col", "num_col"]


def _in_file(j: Json, node: Int, columns: List[Int]) -> Bool:
    """Every column a saved chart or tile names is one the file has (else it's damaged, and left out as it always was)."""
    for i in range(j.size(node)):
        if _is_column_key(j.key(node, i)) and j.number(j.at(node, i), -1) >= len(columns):
            return False
    return True


def _waiting_spec(j: Json, node: Int, sheet: Sheet) -> WaitingSpec:
    var body = String("")
    var columns = List[Tuple[String, Int, String]]()
    for i in range(j.size(node)):
        var key = j.key(node, i)
        if _is_column_key(key):
            var c = max(j.number(j.at(node, i), -1), -1)
            columns.append((key, c, _formula_name(j, c - sheet.stored()) if c >= sheet.stored() else String("")))
        else:
            body += ("," if body != "" else "") + json_string(key) + ":" + j.dump(j.at(node, i))
    return WaitingSpec(body, columns^)


def _read_page(j: Json, mut sheet: Sheet, mut objects: List[SheetObject], mut tiles: List[ReportTile], mut filter: ReportFilter,
               mut tab_names: List[String], mut canvas: List[Int]):
    """The canvas, the tabs' names, the sheet's charts and pivots, the Report and its filter, as saved. A chart, pivot or tile
    whose value, group or condition isn't on this sheet waits (sheet.waiting): it isn't shown, least of all without its
    condition, and saving writes it back."""
    var columns = _saved_columns(j, sheet)
    tab_names = List[String]()
    canvas = List[Int]()  # (goal 78: [zoom, table x, y, w, h, touched] for a free canvas; empty: an older file, which opens tiled)
    var cv = j.get(0, "canvas")
    if cv >= 0 and j.number(j.get(cv, "free")) == 1:
        var t = j.get(cv, "table")
        if j.size(t) == 4:
            canvas.append(max(25, min(j.number(j.get(cv, "zoom"), 100), 200)))
            for k in range(4):
                canvas.append(max(j.number(j.at(t, k)), 0))
            canvas.append(j.number(j.get(cv, "touched"), 1))
    var tabs = j.get(0, "tabs")
    for k in range(min(j.size(tabs), 2)):
        var name = j.text(j.at(tabs, k))
        tab_names.append(name if name.byte_length() <= 64 else "")
    objects = List[SheetObject]()
    var specs = j.get(0, "objects")
    for k in range(j.size(specs)):
        var o = j.at(specs, k)
        var kind = j.number(j.get(o, "kind"))
        if (kind != OBJ_CHART and kind != OBJ_PIVOT) or not _in_file(j, o, columns):
            continue
        var value = _here(columns, j.number(j.get(o, "value"), -1))
        var group = _here(columns, j.number(j.get(o, "group"), -1))
        var across = _here(columns, j.number(j.get(o, "across"), -1))
        var dated = kind == OBJ_CHART and 0 <= group < sheet.columns() and is_dated(sheet.kind(group)) and 1 <= j.number(j.get(o, "part"), 0) <= 3  # (a chart of a date's months)
        var whole = is_number(sheet, value) and (is_text(sheet, group) or dated) and (j.number(j.get(o, "across"), -1) < 0 or is_text(sheet, across))
        var obj = SheetObject.chart(value, group, j.number(j.get(o, "x")), j.number(j.get(o, "y")), j.number(j.get(o, "w"), 520), j.number(j.get(o, "h"), 340))
        obj.kind = kind
        obj.across = across
        obj.style = j.number(j.get(o, "style"))
        if _read_whole_spec(j, o, obj, sheet, columns) and whole:
            objects.append(obj^)
        else:
            sheet.waiting.objects.append(_waiting_spec(j, o, sheet))
    tiles = List[ReportTile]()
    var report = j.get(0, "report")
    var tile_specs = j.get(report, "tiles")
    for k in range(j.size(tile_specs)):
        var t = j.at(tile_specs, k)
        var kind = j.number(j.get(t, "kind"), -1)
        if not (TILE_SUM <= kind <= TILE_LAST) or not _in_file(j, t, columns):
            continue
        var col = _here(columns, j.number(j.get(t, "col"), -1))
        var group = _here(columns, j.number(j.get(t, "group"), -1))
        var column_ok = (0 <= col < sheet.columns()) if (kind == TILE_DISTINCT or kind == TILE_COUNT) else is_number(sheet, col)  # (distinct and count: any column)
        var dated = kind == TILE_CHART and 0 <= group < sheet.columns() and is_dated(sheet.kind(group)) and 1 <= j.number(j.get(t, "part"), 0) <= 3
        var whole = column_ok and (kind != TILE_CHART or is_text(sheet, group) or dated)
        if whole:
            var tile = new_tile(kind, col, group)
            if _read_whole_spec(j, t, tile.chart, sheet, columns):
                tiles.append(tile^)
                continue
        sheet.waiting.tiles.append(_waiting_spec(j, t, sheet))
    var f = j.get(report, "filter")
    var fcol = j.number(j.get(f, "col"), -1)
    filter = ReportFilter(-1, 0)
    if is_text(sheet, fcol):
        var code = sheet.code_of(fcol, j.text(j.get(f, "word")))
        if code >= 0:
            filter = ReportFilter(fcol, code)


def open_document(path: String, mut objects: List[SheetObject], mut tiles: List[ReportTile], mut filter: ReportFilter) raises -> Sheet:
    var tab_names = List[String]()
    return open_document(path, objects, tiles, filter, tab_names)


def open_document(path: String, mut objects: List[SheetObject], mut tiles: List[ReportTile], mut filter: ReportFilter,
                  mut tab_names: List[String]) raises -> Sheet:
    var canvas = List[Int]()
    return open_document(path, objects, tiles, filter, tab_names, canvas)


def open_document(path: String, mut objects: List[SheetObject], mut tiles: List[ReportTile], mut filter: ReportFilter,
                  mut tab_names: List[String], mut canvas: List[Int]) raises -> Sheet:
    """Reads `path` (.omx): returns the table and fills in the sheet's objects, the Report and the tabs' names as
    saved (the sheet's, the Report's; "" for one that keeps its own name). An object or tile that names a column the
    table doesn't have (or a kind this code doesn't know) is left out rather than trusted."""
    var j = Json()
    var sheet = read_document(path, j, True)
    _read_page(j, sheet, objects, tiles, filter, tab_names, canvas)
    return sheet^


def _investigation_json(inv: Investigation) -> String:
    var out = String('{"source_ref":') + json_string(inv.source_ref) + ',"source_abs":' + json_string(inv.source_abs)
    out += ',"ref_only":' + ("true" if inv.ref_only else "false")
    out += ',"dest":' + String(inv.dest) + ',"sidecar_mode":' + String(inv.sidecar_mode) + ',"sidecar_tab":' + String(inv.sidecar_tab)
    out += ',"qb_active":' + String(inv.qb_active) + ',"tables":['
    for k in range(len(inv.tables)):
        ref t = inv.tables[k]
        if k > 0:
            out += ","
        out += ('{"name":' + json_string(t.name) + ',"source_ref":' + json_string(t.source_ref)
                + ',"abs_path":' + json_string(t.abs_path) + ',"sql":' + json_string(t.sql)
                + ',"note":' + json_string(t.note) + ',"x":' + String(t.x) + ',"y":' + String(t.y)
                + ',"w":' + String(t.w) + ',"h":' + String(t.h))
        if t.old_answer:
            out += ',"old_answer":true'
        if t.inline_json != "":
            out += ',"inline":' + t.inline_json
        out += "}"
    out += '],"media":['
    for k in range(len(inv.media)):
        ref m = inv.media[k]
        if k > 0:
            out += ","
        out += ('{"name":' + json_string(m.name) + ',"source_ref":' + json_string(m.source_ref)
                + ',"abs_path":' + json_string(m.abs_path) + ',"kind":' + String(m.kind)
                + ',"x":' + String(m.x) + ',"y":' + String(m.y) + ',"w":' + String(m.w) + ',"h":' + String(m.h)
                + ',"time":' + String(m.time) + "}")
    out += '],"docs":['
    for k in range(len(inv.docs)):
        ref d = inv.docs[k]
        if k > 0:
            out += ","
        out += ('{"name":' + json_string(d.name) + ',"source_ref":' + json_string(d.source_ref)
                + ',"abs_path":' + json_string(d.abs_path) + ',"x":' + String(d.x) + ',"y":' + String(d.y)
                + ',"w":' + String(d.w) + ',"h":' + String(d.h) + ',"file_idx":' + String(d.file_idx) + ',"page":' + String(d.page) + "}")
    out += '],"tracks":['
    for k in range(len(inv.tracks)):
        ref tr = inv.tracks[k]
        if k > 0:
            out += ","
        out += ('{"name":' + json_string(tr.name) + ',"source_ref":' + json_string(tr.source_ref)
                + ',"video_ref":' + json_string(tr.video_ref) + ',"metric":' + String(tr.metric)
                + ',"x":' + String(tr.x) + ',"y":' + String(tr.y) + ',"w":' + String(tr.w) + ',"h":' + String(tr.h) + "}")
    out += '],"links":['
    for k in range(len(inv.links)):
        ref l = inv.links[k]
        if k > 0:
            out += ","
        out += ('{"kind":' + String(l.kind) + ',"a_card":' + json_string(l.a_card) + ',"a_col":' + json_string(l.a_col)
                + ',"a_table":' + json_string(l.a_table) + ',"b_card":' + json_string(l.b_card)
                + ',"b_col":' + json_string(l.b_col) + ',"b_table":' + json_string(l.b_table)
                + ',"scale":' + String(l.scale) + ',"offset":' + String(l.offset)
                + ',"scale_y":' + String(l.scale_y) + ',"offset_y":' + String(l.offset_y) + ',"by":' + String(l.by) + "}")
    out += '],"queries":['
    for k in range(len(inv.queries)):
        ref q = inv.queries[k]
        if k > 0:
            out += ","
        out += ('{"name":' + json_string(q.name) + ',"sql":' + json_string(q.sql)
                + ',"ask":' + json_string(q.ask) + ',"result_table":' + json_string(q.result_table) + "}")
    out += '],"card_objects":['
    for k in range(len(inv.card_objects)):
        ref o = inv.card_objects[k]
        if k > 0:
            out += ","
        out += ('{"source":' + json_string(o.source) + ',"kind":' + String(o.kind)
                + ',"x":' + String(o.x) + ',"y":' + String(o.y) + ',"w":' + String(o.w) + ',"h":' + String(o.h)
                + ',"value_col":' + json_string(o.value_col) + ',"group_col":' + json_string(o.group_col)
                + ',"across_col":' + json_string(o.across_col) + ',"style":' + String(o.style)
                + ',"combine":' + String(o.combine) + ',"order":' + String(o.order) + ',"top":' + String(o.top) + ',"part":' + String(o.part) + "}")
    out += '],"card_tiles":['
    for k in range(len(inv.card_tiles)):
        ref t = inv.card_tiles[k]
        if k > 0:
            out += ","
        out += ('{"source":' + json_string(t.source) + ',"kind":' + String(t.kind)
                + ',"col_name":' + json_string(t.col_name) + ',"group_name":' + json_string(t.group_name)
                + ',"combine":' + String(t.combine) + ',"order":' + String(t.order) + ',"top":' + String(t.top) + ',"part":' + String(t.part) + "}")
    out += "]}"
    return out^


def _parse_investigation(j: Json, mut inv: Investigation):
    inv = Investigation()
    inv.format_version = j.number(j.get(0, "omx"), FORMAT)
    var node = j.get(0, "investigation")
    if node < 0:
        return
    inv.source_ref = j.text(j.get(node, "source_ref"))
    inv.source_abs = j.text(j.get(node, "source_abs"))
    inv.ref_only = j.flag(j.get(node, "ref_only"), False)
    inv.dest = j.number(j.get(node, "dest"), 0)
    inv.sidecar_mode = j.number(j.get(node, "sidecar_mode"), 0)
    inv.sidecar_tab = j.number(j.get(node, "sidecar_tab"), 0)
    inv.qb_active = j.number(j.get(node, "qb_active"), 0)
    var ts = j.get(node, "tables")
    for k in range(j.size(ts)):
        var o = j.at(ts, k)
        var inl = j.get(o, "inline")
        inv.tables.append(SavedTableRef(
            j.text(j.get(o, "name")), j.text(j.get(o, "source_ref")), j.text(j.get(o, "abs_path")),
            j.text(j.get(o, "sql")), j.text(j.get(o, "note")),
            j.number(j.get(o, "x")), j.number(j.get(o, "y")), j.number(j.get(o, "w"), 520), j.number(j.get(o, "h"), 320),
            j.dump(inl) if inl >= 0 else String(""), j.flag(j.get(o, "old_answer")),
        ))
    var ms = j.get(node, "media")
    for k in range(j.size(ms)):
        var o = j.at(ms, k)
        inv.media.append(SavedMediaRef(
            j.text(j.get(o, "name")), j.text(j.get(o, "source_ref")), j.text(j.get(o, "abs_path")),
            j.number(j.get(o, "kind")), j.number(j.get(o, "x")), j.number(j.get(o, "y")),
            j.number(j.get(o, "w"), 520), j.number(j.get(o, "h"), 340), j.real(j.get(o, "time"), 0.0),
        ))
    var ds = j.get(node, "docs")
    for k in range(j.size(ds)):
        var o = j.at(ds, k)
        inv.docs.append(SavedDocRef(
            j.text(j.get(o, "name")), j.text(j.get(o, "source_ref")), j.text(j.get(o, "abs_path")),
            j.number(j.get(o, "x")), j.number(j.get(o, "y")), j.number(j.get(o, "w"), 520), j.number(j.get(o, "h"), 620),
            j.number(j.get(o, "file_idx"), 0), j.number(j.get(o, "page"), 0),
        ))
    var trs = j.get(node, "tracks")
    for k in range(j.size(trs)):
        var o = j.at(trs, k)
        inv.tracks.append(SavedTrackRef(
            j.text(j.get(o, "name")), j.text(j.get(o, "source_ref")), j.text(j.get(o, "video_ref")),
            j.number(j.get(o, "metric"), 0), j.number(j.get(o, "x")), j.number(j.get(o, "y")),
            j.number(j.get(o, "w"), 720), j.number(j.get(o, "h"), 240),
        ))
    var ls = j.get(node, "links")
    for k in range(j.size(ls)):
        var o = j.at(ls, k)
        inv.links.append(SavedLink(
            j.number(j.get(o, "kind")), j.text(j.get(o, "a_card")), j.text(j.get(o, "a_col")), j.text(j.get(o, "a_table")),
            j.text(j.get(o, "b_card")), j.text(j.get(o, "b_col")), j.text(j.get(o, "b_table")),
            j.real(j.get(o, "scale"), 1.0), j.real(j.get(o, "offset"), 0.0),
            j.real(j.get(o, "scale_y"), 1.0), j.real(j.get(o, "offset_y"), 0.0), j.number(j.get(o, "by"), 0),
        ))
    var qs = j.get(node, "queries")
    for k in range(j.size(qs)):
        var o = j.at(qs, k)
        inv.queries.append(SavedQueryItem(
            j.text(j.get(o, "name")), j.text(j.get(o, "sql")), j.text(j.get(o, "ask")), j.text(j.get(o, "result_table")),
        ))
    var cos = j.get(node, "card_objects")
    for k in range(j.size(cos)):
        var o = j.at(cos, k)
        inv.card_objects.append(SavedCardObject(
            j.text(j.get(o, "source")), j.number(j.get(o, "kind")),
            j.number(j.get(o, "x")), j.number(j.get(o, "y")), j.number(j.get(o, "w"), 520), j.number(j.get(o, "h"), 340),
            j.text(j.get(o, "value_col")), j.text(j.get(o, "group_col")), j.text(j.get(o, "across_col")),
            j.number(j.get(o, "style")), j.number(j.get(o, "combine"), COMBINE_SUM),
            j.number(j.get(o, "order"), ORDER_TABLE), j.number(j.get(o, "top"), 0), j.number(j.get(o, "part"), 0),
        ))
    var cts = j.get(node, "card_tiles")
    for k in range(j.size(cts)):
        var o = j.at(cts, k)
        inv.card_tiles.append(SavedCardTile(
            j.text(j.get(o, "source")), j.number(j.get(o, "kind"), -1),
            j.text(j.get(o, "col_name")), j.text(j.get(o, "group_name")),
            j.number(j.get(o, "combine"), COMBINE_SUM), j.number(j.get(o, "order"), ORDER_TABLE),
            j.number(j.get(o, "top"), 0), j.number(j.get(o, "part"), 0),
        ))


def save_investigation(path: String, sheet: Sheet, inv: Investigation, objects: List[SheetObject] = [],
                       tiles: List[ReportTile] = [], filter: ReportFilter = ReportFilter(-1, 0),
                       tab_names: List[String] = [], canvas: List[Int] = []) raises:
    """Writes a format-3 full investigation `.omx` (Parquet primary table or 0-row schema stub when `inv.ref_only`,
    plus all format-2 metadata and the `investigation` payload)."""
    var base = metadata(sheet, objects, tiles, filter, tab_names, canvas)
    # Upgrade "omx": 2 → "omx": 3 and splice "investigation": {...} before the closing brace
    var meta = String('{"omx": ' + String(FORMAT_INV)) + String(base[byte = String('{"omx": ' + String(FORMAT)).byte_length() : base.byte_length() - 1])
    meta += ', "investigation": ' + _investigation_json(inv) + "}"
    if inv.ref_only:
        var stub = _schema_stub_table(sheet)
        write_parquet(path, stub, meta, UNCOMPRESSED)
    elif sheet.streamed():
        sheet.frame.save(path, meta, UNCOMPRESSED)
    else:
        write_parquet(path, sheet.frame.bake(), meta, UNCOMPRESSED)


def _rebuild_formulas(mut sheet: Sheet, j: Json, path: String) raises:
    """The saved formula columns, in their order. One over a column that is a date with a time can't be built (the engine that
    saved it counted in billionths of a second, or read the days alone); it waits (sheet.waiting), and so do those that read it.
    The rest are built: what's saved names a column by its number, which _saved_columns turns into the one it has here."""
    var formulas = j.get(0, "formulas")
    for k in range(j.size(formulas)):
        var spec = j.at(formulas, k)
        var text = j.text(j.get(spec, "text"))
        var why = String("")
        var c = -1
        var waits = sheet.waits_in_formula(text)
        if not waits:
            try:
                c = sheet.formula(text)
            except e:
                why = String(e)
                if sheet.time_in_formula(text) == "" and not j.flag(j.get(spec, "waiting")):
                    raise Error("can't open " + path + ": a formula column can't be rebuilt: " + why)
        var format = format_from(j, j.get(spec, "format"))
        var style = style_from(j, j.get(spec, "style"))
        if c >= 0:
            sheet.set_format(c, format)
            sheet.set_column_style(c, style)
        else:
            if sheet.waiting.why == "":
                sheet.waiting.why = why
            sheet.waiting.formulas.append(WaitingFormula(_formula_name(j, k), text, format^, style, List[Tuple[Int, Int]]()))


def _apply_meta_to_sheet(mut sheet: Sheet, j: Json, path: String) raises:
    var specs = j.get(0, "columns")
    if j.size(specs) != sheet.stored():
        raise Error("can't open " + path + ": it describes " + String(j.size(specs)) + " columns but stores " + String(sheet.stored()))
    for c in range(sheet.stored()):
        if j.text(j.get(j.at(specs, c), "name")) != sheet.name(c):
            raise Error("can't open " + path + ": column " + String(c + 1) + " is described as another name than it is stored under")
    for c in range(sheet.stored()):
        sheet.set_format(c, format_from(j, j.get(j.at(specs, c), "format")))
        sheet.set_column_style(c, style_from(j, j.get(j.at(specs, c), "style")))
    _rebuild_formulas(sheet, j, path)
    var columns = _saved_columns(j, sheet)
    var waits = List[Int]()  # (for each formula of the file: which of those that wait it is)
    var n = 0
    for c in range(sheet.stored(), len(columns)):
        waits.append(n)
        n += 1 if columns[c] < 0 else 0
    var cells = j.get(0, "cells")  # (missing in files saved before goal 21: no styles)
    for k in range(j.size(cells)):
        var spec = j.at(cells, k)
        var saved = j.number(j.at(spec, 0), -1)
        var row = j.number(j.at(spec, 1), -1)
        if not (0 <= saved < len(columns) and 0 <= row < sheet.rows()):
            continue
        if columns[saved] >= 0:
            sheet.set_cell_style(columns[saved], row, style_from(j, j.at(spec, 2)))
        elif waits[saved - sheet.stored()] < len(sheet.waiting.formulas):
            sheet.waiting.formulas[waits[saved - sheet.stored()]].cells.append((row, style_from(j, j.at(spec, 2))))


def _ref_path_allowed(path: String, has_allowed: Bool, allowed_paths: List[String]) -> Bool:
    if not has_allowed:
        return True
    var p = String(path.strip())
    if p == "" or p.find("\x00").or_else(-1) >= 0 or _has_dotdot_segment(p):
        return False
    var canon = libc.realpath(p)
    var check = canon if canon != "" else p
    for a in allowed_paths:
        if a.endswith("/"):
            if check.startswith(a):
                return True
        else:
            if check == a:
                return True
    return False


def open_investigation(path: String, mut inv: Investigation, mut objects: List[SheetObject], mut tiles: List[ReportTile],
                       mut filter: ReportFilter, mut tab_names: List[String], mut canvas: List[Int],
                       data_dir: String = "", use_gpu: Bool = True, allow_abs: Bool = True,
                       has_allowed: Bool = False, allowed_paths: List[String] = [], job: JobCtl = JobCtl(), wait_s: Int = 0) raises -> Sheet:
    """Opens a format-2 or format-3 `.omx` file, populating `inv` (empty for format 2). For a `ref_only` format-3 file,
    loads rows from `resolve_data_path(inv.source_ref, data_dir)` (or `inv.source_abs` when `data_dir == ""` and
    `allow_abs`), enforcing `allowed_paths` when `has_allowed` is True, and records any missing/denied external file
    in `inv.missing_refs` rather than crashing. `job`, `wait_s`: mojoui.tableroom (a server opens one in a job)."""
    var held = _hold(path, job, wait_s)
    try:
        return _open_investigation(held.path, inv, objects, tiles, filter, tab_names, canvas, data_dir, use_gpu, allow_abs, has_allowed, allowed_paths, job, wait_s)
    except e:
        raise Error(held.words(e))
    finally:
        held.let_go()


def _open_investigation(path: String, mut inv: Investigation, mut objects: List[SheetObject], mut tiles: List[ReportTile],
                        mut filter: ReportFilter, mut tab_names: List[String], mut canvas: List[Int], data_dir: String, use_gpu: Bool,
                        allow_abs: Bool, has_allowed: Bool, allowed_paths: List[String], job: JobCtl, wait_s: Int) raises -> Sheet:
    var j = Json()
    var sheet = _read_document(path, j, use_gpu)
    _parse_investigation(j, inv)
    if inv.ref_only:
        var resolved = resolve_data_path(inv.source_ref, data_dir) if data_dir != "" else String("")
        if resolved == "" and data_dir == "" and allow_abs and inv.source_abs != "":
            resolved = inv.source_abs
        if resolved != "" and _ref_path_allowed(resolved, has_allowed, allowed_paths) and file_exists(resolved):
            try:
                var sh = shared_import(resolved)
                if sh:
                    var imp = sh.take()
                    sheet = Sheet(imp.scan.value(), use_gpu) if imp.streamed() else Sheet(imp.table, use_gpu)
                    imp.let_go()
                else:
                    var imp = read_table(resolved, job, wait_s=wait_s)
                    sheet = Sheet(imp.scan.value(), use_gpu) if imp.streamed() else Sheet(imp.table, use_gpu)
                    imp.let_go()
                _apply_meta_to_sheet(sheet, j, path)
            except:
                inv.missing_refs.append(inv.source_ref if inv.source_ref != "" else file_name(resolved))
        else:
            inv.missing_refs.append(inv.source_ref if inv.source_ref != "" else (file_name(inv.source_abs) if inv.source_abs != "" else String("primary table")))
    _read_page(j, sheet, objects, tiles, filter, tab_names, canvas)
    return sheet^


def inspect_omx_refs(path: String) raises -> List[String]:
    """Reads only the Parquet footer of `path` (.omx) and returns every relative data-folder ref it names."""
    var scan = scan_parquet(path)
    var j = parse_meta(scan.metadata())
    var inv = Investigation()
    _parse_investigation(j, inv)
    return inv.all_refs()
