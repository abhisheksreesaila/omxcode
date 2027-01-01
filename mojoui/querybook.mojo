# mojoui.querybook: a dedicated Queries workspace (left saved-query index + schema reference, right large SQL editor
# over the live result table). Replaces cramped modal SQL dialogs and avoids tab explosion when running many queries.
#
#   var qb = QueryBook()
#   qb.ensure_default("fleet")
#   var v = qb.view(schema_lines, result_view, msg_base=QB_MSG)

from mojoui.view import (View, Text, Button, TextField, TextArea, Canvas, HStack, VStack, Spacer, Divider, Scroll,
                         HEADLINE, CAPTION, PLAIN, SUBTLE, PROMINENT, CENTER, START, STRETCH,
                         TONE_ACCENT, TONE_WARN, TONE_GOOD, NO_MSG, PRESS, PAN, DOUBLE, HOVER, RELEASE)
from mojoui.app import Event
from mojoui.charts import grouped, fixed

comptime QB_SELECT = 0      # + k (0..31): select saved query k
comptime QB_NEW = 32        # + New query
comptime QB_NAME = 33       # query name changed
comptime QB_ASK = 34        # natural-language ask field changed
comptime QB_SQL = 35        # SQL text changed
comptime QB_RUN = 36        # run active query
comptime QB_PROMOTE = 37    # open active query result as a Data tab
comptime QB_SNAPSHOT = 38   # freeze active query result as an independent editable copy
comptime QB_TO_REPORT = 39  # jump to Report with active query selected as source
comptime QB_DELETE = 40     # delete active query (when > 1)
comptime QB_RESIZE_SIDE = 41   # drag vertical splitter between left sidebar and SQL/results
comptime QB_RESIZE_SPLIT = 42  # drag horizontal splitter between SQL editor and inline results
comptime QB_MESSAGES = 48
comptime QB_MAX = 32
comptime QB_DEFAULT_SIDE_W = 240
comptime QB_MIN_SIDE_W = 160
comptime QB_MAX_SIDE_W = 480
comptime QB_DEFAULT_EDITOR_H = 190
comptime QB_MIN_EDITOR_H = 85
comptime QB_MAX_EDITOR_H = 520
comptime QB_HANDLE = 8


@fieldwise_init
struct SavedQuery(Copyable, Movable):
    """One named SQL query in the Queries workspace, retaining its last good result if a later edit fails."""

    var name: String
    var sql: String
    var ask: String
    var result_table: String
    var last_rows: Int
    var last_ms: Float64
    var place: String  # where it ran, as it's said after the time: " on CPU"
    var error: String
    var has_run: Bool

    def __init__(out self, name: String, sql: String):
        self.name = name
        self.sql = sql
        self.ask = ""
        self.result_table = ""
        self.last_rows = 0
        self.last_ms = 0.0
        self.place = ""
        self.error = ""
        self.has_run = False

    def subtitle(self) -> String:
        if self.error != "":
            return "error (kept last)" if self.result_table != "" else "error"
        if not self.has_run:
            return "not run"
        return grouped(self.last_rows) + " rows · " + fixed(self.last_ms, 1) + " ms" + self.place


struct QueryBook(Movable):
    """Ordered library of saved SQL queries with one active query in the editor."""

    var queries: List[SavedQuery]
    var active: Int
    var next_num: Int
    var sidebar_w: Int
    var editor_h: Int
    var side_anchor: Float64
    var split_anchor: Float64
    var side_hot: Bool
    var split_hot: Bool

    def __init__(out self):
        self.queries = List[SavedQuery]()
        self.active = 0
        self.next_num = 1
        self.sidebar_w = QB_DEFAULT_SIDE_W
        self.editor_h = QB_DEFAULT_EDITOR_H
        self.side_anchor = Float64(QB_HANDLE) * 0.5
        self.split_anchor = Float64(QB_HANDLE) * 0.5
        self.side_hot = False
        self.split_hot = False

    def handle_side_resize(mut self, event: Event, win_w: Int) -> Bool:
        """Drag vertical splitter to widen/narrow the left Queries/Schema sidebar; double-click resets."""
        if event.number == HOVER:
            var hot = event.x >= 0 and event.y >= 0
            if hot != self.side_hot:
                self.side_hot = hot
                return True
            return False
        if event.number == PRESS:
            self.side_anchor = event.x
            self.side_hot = True
            return True
        if event.number == RELEASE:
            self.side_hot = False
            return True
        var max_w = max(QB_MIN_SIDE_W, min(QB_MAX_SIDE_W, win_w - 420))
        if event.number == DOUBLE:
            self.sidebar_w = min(QB_DEFAULT_SIDE_W, max_w)
            return True
        if event.number == PAN:
            var delta = Int(event.x - self.side_anchor)
            if delta == 0:
                return False
            var old = self.sidebar_w
            self.sidebar_w = max(QB_MIN_SIDE_W, min(self.sidebar_w + delta, max_w))
            return self.sidebar_w != old
        return False

    def handle_split_resize(mut self, event: Event, body_h: Int) -> Bool:
        """Drag horizontal splitter between SQL editor and inline result grid; double-click resets."""
        if event.number == HOVER:
            var hot = event.x >= 0 and event.y >= 0
            if hot != self.split_hot:
                self.split_hot = hot
                return True
            return False
        if event.number == PRESS:
            self.split_anchor = event.y
            self.split_hot = True
            return True
        if event.number == RELEASE:
            self.split_hot = False
            return True
        var max_h = max(QB_MIN_EDITOR_H, min(QB_MAX_EDITOR_H, body_h - 180))
        if event.number == DOUBLE:
            self.editor_h = min(QB_DEFAULT_EDITOR_H, max_h)
            return True
        if event.number == PAN:
            var delta = Int(event.y - self.split_anchor)
            if delta == 0:
                return False
            var old = self.editor_h
            self.editor_h = max(QB_MIN_EDITOR_H, min(self.editor_h + delta, max_h))
            return self.editor_h != old
        return False

    def ensure_default(mut self, default_table: String):
        if len(self.queries) == 0:
            var tbl = default_table if default_table != "" else String("table")
            self.queries.append(SavedQuery("Query 1", "SELECT * FROM " + tbl + " LIMIT 100"))
            self.active = 0
            self.next_num = 2

    def add(mut self, default_table: String) -> Int:
        if len(self.queries) >= QB_MAX:
            return self.active
        var tbl = default_table if default_table != "" else String("table")
        var n = self.next_num
        self.next_num += 1
        self.queries.append(SavedQuery("Query " + String(n), "SELECT * FROM " + tbl + " LIMIT 100"))
        self.active = len(self.queries) - 1
        return self.active

    def select(mut self, k: Int):
        if 0 <= k < len(self.queries):
            self.active = k

    def remove_active(mut self):
        if len(self.queries) <= 1:
            return
        _ = self.queries.pop(self.active)
        if self.active >= len(self.queries):
            self.active = len(self.queries) - 1

    def current_name(self) -> String:
        return self.queries[self.active].name if 0 <= self.active < len(self.queries) else String("Query 1")

    def current_sql(self) -> String:
        return self.queries[self.active].sql if 0 <= self.active < len(self.queries) else String("")

    def current_ask(self) -> String:
        return self.queries[self.active].ask if 0 <= self.active < len(self.queries) else String("")

    def current_result(self) -> String:
        return self.queries[self.active].result_table if 0 <= self.active < len(self.queries) else String("")

    def set_name(mut self, name: String):
        if 0 <= self.active < len(self.queries):
            self.queries[self.active].name = name

    def set_sql(mut self, sql: String):
        if 0 <= self.active < len(self.queries):
            self.queries[self.active].sql = sql

    def set_ask(mut self, ask: String):
        if 0 <= self.active < len(self.queries):
            self.queries[self.active].ask = ask

    def record_success(mut self, table_name: String, rows: Int, ms: Float64, place: String = ""):
        if 0 <= self.active < len(self.queries):
            self.queries[self.active].result_table = table_name
            self.queries[self.active].last_rows = rows
            self.queries[self.active].last_ms = ms
            self.queries[self.active].place = place
            self.queries[self.active].error = ""
            self.queries[self.active].has_run = True

    def record_error(mut self, problem: String):
        """Record a SQL failure while preserving the previous successful result_table."""
        if 0 <= self.active < len(self.queries):
            self.queries[self.active].error = problem

    def find_by_result(self, table_name: String) -> Int:
        for k in range(len(self.queries)):
            if self.queries[k].result_table == table_name:
                return k
        return -1

    def view(self, schema_lines: List[String], var result_view: View, msg_base: Int,
             editor_h: Int = 0, body_h: Int = 560, side_canvas: Int = -1, split_canvas: Int = -1, handle_version: Int = 0) -> View:
        """Left resizable saved-query index + schema reference; right resizable SQL editor over the inline result view."""
        var eh = editor_h if editor_h > 0 else self.editor_h
        # Left index column
        var left_items = List[View]()
        left_items.append(HStack(Text("Queries", HEADLINE), Spacer(),
                                 Button("New", msg_base + QB_NEW, SUBTLE, icon="plus").tag("qb-new").tooltip("Add a new SQL query"),
                                 spacing=6).fill().align(CENTER).height(32))
        var q_rows = List[View]()
        for k in range(len(self.queries)):
            ref q = self.queries[k]
            var label = q.name + "  (" + q.subtitle() + ")"
            q_rows.append(Button(label, msg_base + QB_SELECT + k, PLAIN if k == self.active else SUBTLE, icon="database")
                          .fill().align(START).tag("qb-item-" + String(k)))
        left_items.append(VStack(q_rows, spacing=2).fill().align(STRETCH))
        left_items.append(Divider().fill())
        left_items.append(HStack(Text("Tables & Columns", HEADLINE), Spacer()).fill().align(CENTER).height(24))
        var s_rows = List[View]()
        for line in schema_lines:
            s_rows.append(Text(line, CAPTION))
        left_items.append(Scroll(VStack(s_rows, spacing=4).fill().align(START), height=max(140, body_h - 280)).fill().grow())
        var sidebar = VStack(left_items, spacing=8).width(self.sidebar_w).padding(8, 10).align(STRETCH).tag("qb-rail")

        # Right editor + result column
        var q = self.queries[self.active].copy() if 0 <= self.active < len(self.queries) else SavedQuery("Query 1", "")
        var has_res = q.result_table != ""
        var head_items = List[View]()
        head_items.append(TextField(q.name, "Query name", on_change=msg_base + QB_NAME, on_submit=msg_base + QB_RUN).width(180).tag("query-name"))
        if q.has_run and q.error == "":
            head_items.append(Text(grouped(q.last_rows) + " rows · " + fixed(q.last_ms, 1) + " ms" + q.place, CAPTION).tone(TONE_GOOD))
        head_items.append(Spacer())
        if has_res:
            head_items.append(Button("Open as Tab", msg_base + QB_PROMOTE, SUBTLE, icon="sheet").tag("qb-promote").tooltip("View this query result full-bleed in Data"))
            head_items.append(Button("Snapshot", msg_base + QB_SNAPSHOT, SUBTLE, icon="copy").tag("qb-snapshot").tooltip("Freeze an independent editable copy of this result"))
            head_items.append(Button("Report", msg_base + QB_TO_REPORT, SUBTLE, icon="chart-bar").tag("qb-report").tooltip("Use this query as a source in Report"))
        if len(self.queries) > 1:
            head_items.append(Button("Delete", msg_base + QB_DELETE, SUBTLE, icon="close").tag("qb-delete").tooltip("Remove this query"))
        head_items.append(Button("Run", msg_base + QB_RUN, PROMINENT, icon="play").tag("run-query").tooltip("Run this SQL query (Ctrl+Enter)"))
        var editor_head = HStack(head_items, spacing=6).fill().align(CENTER).height(36)

        var right_items = List[View]()
        right_items.append(editor_head^)
        right_items.append(TextField(q.ask, "Ask in words (optional): taught with the SQL below, asked again it runs it",
                                     on_change=msg_base + QB_ASK, on_submit=msg_base + QB_RUN).fill().tag("ask"))
        right_items.append(TextArea(q.sql, "SELECT … FROM … JOIN LINKED …", msg_base + QB_SQL, height=eh).fill().tag("sql"))
        if q.error != "":
            right_items.append(Text(q.error, CAPTION).tone(TONE_WARN).tag("query-said"))
        if split_canvas >= 0:
            right_items.append(Canvas(split_canvas, handle_version, on_gesture=msg_base + QB_RESIZE_SPLIT, hover=True)
                               .fill().height(QB_HANDLE).cursor("ns-resize").tag("qb-split-handle")
                               .tooltip("Drag to resize SQL editor vs results · Double-click to reset"))
        else:
            right_items.append(Divider().fill())
        right_items.append(result_view^)
        var main = VStack(right_items, spacing=6).padding(8, 10).grow().align(STRETCH).tag("qb-main")
        if side_canvas >= 0:
            var side_handle = Canvas(side_canvas, handle_version, on_gesture=msg_base + QB_RESIZE_SIDE, hover=True).width(QB_HANDLE).grow().cursor("ew-resize").tag("qb-side-handle").tooltip("Drag to resize sidebar · Double-click to reset")
            return HStack(sidebar^, side_handle^, main^, spacing=0).fill().grow().align(STRETCH).tag("querybook")
        return HStack(sidebar^, Divider().fill(), main^, spacing=0).fill().grow().align(STRETCH).tag("querybook")
