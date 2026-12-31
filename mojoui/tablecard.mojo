# mojoui.tablecard: tables as cards on a page (goal 39 M7). A generic component: omxplorer puts a second table (a file
# opened beside the first, a query's answer) on its sheet's Board beside its own table, charts and video cards; any app with
# a Board can. Each card has the sheet objects' chrome: a title bar (the table's name, its size, Export CSV, close; drag it
# to move the card) over a DataGrid (scroll, select, fit a column) of its own. Each card owns a block of messages and one
# canvas, allocated when it is added.
#
#   var tables = TableCards(msg_base=4100, canvas_base=230, most=8)  # messages 4100 … 4100 + 8·TABLE_MESSAGES, canvases 230 … 237
#   var k = tables.add("orders", sheet^, x, y, w, h, font, pal)   # raises when the page is full
#   update():   if tables.update(event, font, pal, folder): …        # True when the event was a card's: tables.export_asked / .closed / .selected / .acted say what
#   tables.adopt(card^, x, y, w, h)                                  # a card made off the UI thread (mojoui.tablejobs: a file, a query's answer)
#   Export CSV asks (tables.export_asked = k, tables.export_path): the app writes it with mojoui.tablejobs.TableWork.export
#   tables.cards[k].act_with("Flight plan", "route", "flight-plan", "…")  # one quiet action in its title bar (tables.acted = k when tapped)
#   view():     tables.view(k, version).at(c.x, c.y).width(c.w).height(c.h)
#   draw():     if tables.draws(canvas): tables.draw(canvas, surface, font, palette)
#   describe(): tables.describe(canvas, first, count)                # its rows as tab-separated text, for an agent
#
# SQL over the page: every table is a source by its SQL name (sql_name: "warehouse.mp4 · detections" → detections), so
#   var catalog = Catalog(); tables.add_to(catalog); var answer = query_table(catalog, "SELECT … FROM orders WHERE …")
# runs on omxcore's SQL (joins, subqueries, IN / NOT IN, CTEs) and the answer can be a card of its own.

from mojoui.app import Event
from mojoui.canvas import Surface
from mojoui.charts import grouped
from mojoui.datagrid import DataGrid, GRID_SELECTED, GRID_HEADER_DRAG, GRID_HEADER_DROP
from mojoui.links import Follow, Selection, LINK_TIME
from mojoui.sheet import Sheet, seconds_of, TEXT, DECIMAL, FLOAT, TIMESTAMP
from mojoui.text import Font
from mojoui.theme import Palette
from mojoui.view import View, Text, Button, Canvas, HStack, Spacer, Card, HEADLINE, CAPTION, ICON_ONLY, SUBTLE, CENTER, TONE_ACCENT, TONE_WARN, SET_TO, SECONDARY
from omxcore import Catalog, Table, sql, PlannerOptions, JobCtl, Frame as MxFrame
from mojoui.sqlname import sql_name, read_only_sql_refusal  # (kept importable from here; links.mojo needs it without omxcore)

comptime COMPACT_W = 560  # a card narrower than this shows its buttons as icons (goal 62)
comptime STACK_W = 420  # … and narrower than this, on a row of their own under its title
comptime TABLE_ROW_H = 30  # that row's height
comptime OLD_ANSWER = "The answer to the question before"  # (a card that keeps_old)
comptime ACTION_MIN_W = 460  # a card with its own action (act_with): its name, size, the action, Export CSV and Remove in one title bar
comptime TABLE_MESSAGES = 4  # a card's block: its grid's gestures (0), Export CSV (1), close (2), its action (3)
comptime TC_GRID = 0
comptime TC_EXPORT = 1
comptime TC_CLOSE = 2
comptime TC_ACTION = 3
comptime TABLE_HEAD_H = 36  # the title bar (the drag handle), as sheet objects have it
comptime GRID_LEFT = 16  # where a card's grid starts inside it (the card's padding; the title bar and its gap above)
comptime GRID_TOP = 16 + TABLE_HEAD_H + 4


def add_sheet(mut catalog: Catalog, name: String, frame: MxFrame) raises:
    """A sheet's frame as the catalog's table `name`. A frame in memory that nothing has touched (no edits, appended or
    removed rows, merges or formulas) goes in as its shared table, any other as the frame. omxcore a9a3c37 streams a
    frame through a join without counting its filter first (F-158), so a selective filter on a big sheet no longer
    made it the build side: goal 47's fleet ⨝ telemetry questions ran 5–12× slower than on 834ef9a. A plain table's
    filter is counted first (D-7006). A column of 128-bit totals is refused either way, as add_frame refuses it."""
    frame.refuse_wide()
    if not frame.scan and len(frame.cells) == 0 and len(frame.added) == 0 and len(frame.removed) == 0 and len(frame.aliases) == 0 and len(frame.formulas) == 0:
        catalog.add_table(name, frame.base)
    else:
        catalog.add_frame(name, frame)


def query_table(mut catalog: Catalog, text: String, ctl: JobCtl = JobCtl(), join_budget: Int = 0, threads: Int = 0,
                sort_budget: Int = 0) raises -> Table:
    """The answer of a SQL query over the catalog's tables, as a table (raises with the engine's message, which names the
    place in the text: "SQL error at line 1, column 21: …"). `ctl`: the job it runs for (the engine stops when it's
    cancelled); `join_budget`: the bytes a materialized join may take; `threads`: the cores it may use; `sort_budget`:
    the bytes a sort holds before it spills to disk (each 0: the engine's default; goal 62 M7)."""
    var o = PlannerOptions()
    o.job = ctl
    if join_budget > 0:
        o.join_budget = join_budget
    if threads > 0:
        o.threads = threads
    if sort_budget > 0:
        o.sort_budget = sort_budget
    var refused = read_only_sql_refusal(text)
    if refused != "":
        raise Error(refused)
    var r = sql(catalog, text, o)
    return r.take_table()


def link_text(sheet: Sheet, c: Int, row: Int) -> String:
    """A cell as links compare it: a number with decimals as typed (its column's format rounds it), the rest as shown."""
    var kind = sheet.kind(c)
    return sheet.plain_text(c, row) if kind == FLOAT or kind == DECIMAL else sheet.display(c, row)


def picked_row(sheet: Sheet, name: String, row: Int, col: Int) -> Selection:
    """Row `row` of the table called `name`, picked in column `col`, as mojoui.links follows it: every cell as text, and a
    date with a time in seconds too (a time link's clock, whatever the column's format shows)."""
    var names = List[String]()
    var cells = List[String]()
    var seconds = List[Optional[Float64]]()
    for c in range(sheet.columns()):
        names.append(sheet.name(c))
        cells.append(link_text(sheet, c, row) if row >= 0 else String(""))
        var timed = row >= 0 and sheet.kind(c) == TIMESTAMP and not sheet.is_null(c, row)
        seconds.append(Optional(seconds_of(sheet.value(c, row))) if timed else Optional[Float64](None))
    var here = 0 <= col < sheet.columns()
    return Selection(name, name, row, names[col] if here else String(""), cells[col] if here else String("")).with_row(names, cells, seconds)


struct TableCard(Movable):
    """One card: its name, its table and grid, where it sits, its slot, and a line saying where it came from."""

    var name: String
    var sheet: Sheet
    var grid: DataGrid
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var slot: Int
    var source: String  # the file it was read from ("" none): a relative path in a cell is read beside it
    var note: String  # where it came from ("from orders.csv", "a query"), shown under the title ("": none)
    var stamp: Int  # which card this is (TableCards counts them up): a replaced table gets a new one
    var old_answer: Bool  # its question was asked again and failed (keeps_old): these rows answer the one before
    var action: String  # one quiet action in its title bar ("": none): its label, icon, tag (an agent's tool) and tooltip
    var action_icon: String
    var action_tag: String
    var action_tip: String
    var span_first: Int  # the followed recording's rows (a log sliced by a key link): first row, -1 the whole table
    var span_count: Int  #   … how many; a time follow (select_at_time) looks only there, where its key column holds span_key
    var span_column: String
    var span_key: String
    var _span_code: Int  # span_key's dictionary code in a TEXT key column (-1: compare words)
    var _span_edits: Int  # sheet.edits() when the span was taken (an edit since: the span is stale, nothing follows)
    var _span_mono: Int  # time column verified in-span: every row the key's, alive, non-decreasing (-2 unchecked, -100 - c: c is not)
    var _mono_col: Int    # cached column verified monotonic non-decreasing (-2 unchecked, -1 unsorted)
    var _mono_edits: Int  # sheet.edits() when _mono_col was checked

    def __init__(out self, name: String, var sheet: Sheet, slot: Int, x: Int, y: Int, w: Int, h: Int, font: Font, pal: Palette):
        self.name = name
        self.sheet = sheet^
        self.grid = DataGrid()
        self.grid.drag_headers = True  # (a header dragged out is a column carried to another card: mojoui.linkdrag)
        self.grid.prepare(self.sheet, font, pal)
        var small = self.sheet.rows() <= 5000  # (a small table's numbers read whole too: 52.0101265, not 52.010…)
        for c in range(self.sheet.stored()):  # (words read whole: a text column is as wide as its longest)
            if self.sheet.kind(c) == TEXT or small:
                self.grid.fit(c, self.sheet, font, pal)
        self.slot = slot
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.note = ""
        self.stamp = 0
        self.source = ""
        self.old_answer = False
        self.action = ""
        self.action_icon = ""
        self.action_tag = ""
        self.action_tip = ""
        self.span_first = -1
        self.span_count = 0
        self.span_column = ""
        self.span_key = ""
        self._span_code = -1
        self._span_edits = -1
        self._span_mono = -2
        self._mono_col = -2
        self._mono_edits = -1

    def act_with(mut self, label: String, icon: String, tag: String, tip: String):
        """Its one quiet action (beside Export CSV): tables.acted says when it was tapped. Its card wants at least
        ACTION_MIN_W points (else the title bar squeezes its size and pushes Remove off the card)."""
        self.action = label
        self.action_icon = icon
        self.action_tag = tag
        self.action_tip = tip

    def facts(self) -> String:
        """Its size, in a few words: "23 rows · 5 columns"."""
        var rows = self.sheet.rows()
        var cols = self.sheet.columns()
        return grouped(rows) + (" row" if rows == 1 else " rows") + " · " + String(cols) + (" column" if cols == 1 else " columns")

    def number_at(self, c: Int, row: Int) -> Float64:
        """Column c at `row` as Float64 without formatting to text when numeric (a date with a time: seconds since 1970)."""
        var kind = self.sheet.kind(c)
        if kind == FLOAT:
            return Float64(from_bits=UInt64(self.sheet.value(c, row)))
        if kind == DECIMAL:
            var scale = 1.0
            for _ in range(self.sheet.scale(c)):
                scale *= 10.0
            return Float64(self.sheet.value(c, row)) / scale
        if kind == TIMESTAMP:
            return seconds_of(self.sheet.value(c, row))
        if kind != TEXT:
            return Float64(self.sheet.value(c, row))
        try:
            return atof(self.sheet.plain_text(c, row))
        except:
            return 0.0

    def _is_monotonic(mut self, c: Int) -> Bool:
        if self._mono_edits == self.sheet.edits() and (self._mono_col == c or self._mono_col == -100 - c):
            return self._mono_col == c
        self._mono_edits = self.sheet.edits()
        var n = self.sheet.rows()
        var prev = -1e300
        for r in range(n):
            if not self.sheet.alive(r) or self.sheet.is_null(c, r):
                self._mono_col = -100 - c
                return False
            var v = self.number_at(c, r)
            if v < prev:
                self._mono_col = -100 - c
                return False
            prev = v
        self._mono_col = c
        return True

    def follow_span(mut self, column: String, key: String, first: Int, count: Int):
        """The recording a key link follows on this log (`column` = `key`, rows first..first+count): time follows stay in it.
        count 0: the followed key has no rows here, so a time follow moves nothing (never another recording's row)."""
        self.span_column = column
        self.span_key = key
        self.span_first = max(first, 0) if count > 0 else 0
        self.span_count = max(count, 0)
        var kc = self.sheet.index(column)
        self._span_code = self.sheet.code_of(kc, key) if kc >= 0 and self.sheet.kind(kc) == TEXT else -1
        self._span_edits = self.sheet.edits()
        self._span_mono = -2

    def clear_span(mut self):
        """No recording followed: a time follow looks at the whole table again (its key link was removed)."""
        self.span_first = -1
        self.span_count = 0
        self.span_column = ""
        self.span_key = ""
        self._span_mono = -2

    def _is_key(self, kc: Int, r: Int) -> Bool:
        if self._span_code >= 0:
            return not self.sheet.is_null(kc, r) and self.sheet.value(kc, r) == Int64(self._span_code)
        return self.sheet.plain_text(kc, r) == self.span_key

    def span_where(self, column: String, key: String) -> Tuple[Int, Int]:
        """(first row, rows to the last) holding `key` in `column` by a scan (a short log; a long one uses its KeyIndex)."""
        var kc = self.sheet.index(column)
        var first = -1
        var last = -1
        if kc >= 0:
            var code = self.sheet.code_of(kc, key) if self.sheet.kind(kc) == TEXT else -1
            if self.sheet.kind(kc) == TEXT and code < 0:
                return (-1, 0)
            for r in range(self.sheet.rows()):
                var hit = (not self.sheet.is_null(kc, r) and self.sheet.value(kc, r) == Int64(code)) if code >= 0 else self.sheet.plain_text(kc, r) == key
                if hit and self.sheet.alive(r):
                    if first < 0:
                        first = r
                    last = r
        return (first, last - first + 1 if first >= 0 else 0)

    def _span_sorted(mut self, c: Int, kc: Int) -> Bool:
        """The span is one clean run on column c (every row the key's, alive, a time, non-decreasing): binary search is
        exact there. Checked once per span and column."""
        if self._span_mono == c:
            return True
        if self._span_mono == -100 - c:  # (this column found unsorted in this span; another may still be sorted)
            return False
        var end = min(self.span_first + self.span_count, self.sheet.rows())
        var prev = -1e300
        for r in range(self.span_first, end):
            if not self.sheet.alive(r) or self.sheet.is_null(c, r) or not self._is_key(kc, r):
                self._span_mono = -100 - c
                return False
            var v = self.number_at(c, r)
            if not (v >= prev):  # (a NaN is not sorted either)
                self._span_mono = -100 - c
                return False
            prev = v
        self._span_mono = c
        return True

    def select_at_time(mut self, column: String, time: Float64, reveal: Bool = False) -> Int:
        """Selects and reveals the alive row whose `column` is nearest `time` (0-based row, else -1). Never interrupts an
        in-progress edit or block drag, uses O(log N) binary search once `column` is verified non-decreasing, and never sets
        `TableCards.selected` so playhead updates stay non-reentrant."""
        if self.grid.editing or self.grid.dragging:
            return self.grid.cur_row
        var c = self.sheet.index(column)
        var n = self.sheet.rows()
        if c < 0 or n == 0:
            return -1
        var best = -1
        if self.span_first >= 0:  # (a log of many recordings, one followed: its rows only; the same second in another run is not this moment)
            var kc = self.sheet.index(self.span_column)
            if kc < 0 or self.span_count == 0 or self._span_edits != self.sheet.edits():
                return -1  # (its key has no rows here, or the table changed since: stay put rather than land in another run)
            var lo0 = self.span_first
            var hi0 = min(self.span_first + self.span_count, n)
            if hi0 - lo0 > 64 and self._span_sorted(c, kc):
                var lo = lo0
                var hi = hi0 - 1
                while lo < hi:
                    var mid = (lo + hi) // 2
                    if self.number_at(c, mid) < time:
                        lo = mid + 1
                    else:
                        hi = mid
                best = lo
                if lo > lo0 and abs(self.number_at(c, lo - 1) - time) <= abs(self.number_at(c, lo) - time):
                    best = lo - 1
            else:
                var gap = 1e300
                for r in range(lo0, hi0):
                    if not self.sheet.alive(r) or self.sheet.is_null(c, r) or not self._is_key(kc, r):
                        continue
                    var d = abs(self.number_at(c, r) - time)
                    if d < gap:
                        gap = d
                        best = r
        elif n > 64 and self._is_monotonic(c):
            var lo = 0
            var hi = n - 1
            while lo < hi:
                var mid = (lo + hi) // 2
                if self.number_at(c, mid) < time:
                    lo = mid + 1
                else:
                    hi = mid
            best = lo
            if lo > 0 and abs(self.number_at(c, lo - 1) - time) <= abs(self.number_at(c, lo) - time):
                best = lo - 1
        else:
            var gap = 1e300
            for r in range(n):
                if not self.sheet.alive(r) or self.sheet.is_null(c, r):
                    continue
                var d = abs(self.number_at(c, r) - time)
                if d < gap:
                    gap = d
                    best = r
        var keep_col = self.grid.cur_col if self.grid.cur_col >= 0 else c
        if best >= 0 and self.grid.cur_row != best:
            self.grid.select(best, keep_col)
            self.grid.ring = List[Float64]()  # snap selection ring directly to the playhead row (no 15 Hz spring lag)
            self.grid.reveal_cell(best, keep_col, self.sheet)
        elif best >= 0 and reveal:
            self.grid.reveal_cell(best, keep_col, self.sheet)
        return best


struct TableCards(Movable, Sized):
    """The tables on a page besides its own, each with its own messages and canvas."""

    var cards: List[TableCard]
    var made: Int  # cards put on the page so far (each one's stamp)
    var msg_base: Int
    var canvas_base: Int
    var most: Int
    var closed: Int  # the card the last update() removed (its index then), else -1
    var exported: String  # the file the last update() wrote (Export CSV), else ""
    var selected: Int  # the card whose grid selected a cell in the last update() (its grid's cur_row, cur_col), else -1
    var problem: String  # why the last export failed, else ""
    var acted: Int  # the card whose action the last update() was, else -1
    var export_asked: Int  # the card whose Export CSV the last update() was (export_path: where it goes), else -1
    var export_path: String
    var dragged: Int  # the card whose column header the last update() dragged (GRID_HEADER_DRAG) or let go (GRID_HEADER_DROP), else -1
    var drag_state: Int  # which of the two
    var drag_column: String  # the column carried
    var drag_x: Float64  # the pointer, in the page's (the Board's) coordinates
    var drag_y: Float64
    var menu_asked: Int  # the card whose row the last update() was a right click on (that row is selected), else -1
    var menu_x: Int  # … and where on its grid (a mojoui.menus.ContextMenu's place)
    var menu_y: Int

    def __init__(out self, msg_base: Int, canvas_base: Int, most: Int = 8):
        self.cards = List[TableCard]()
        self.made = 0
        self.msg_base = msg_base
        self.canvas_base = canvas_base
        self.most = most
        self.closed = -1
        self.exported = ""
        self.selected = -1
        self.problem = ""
        self.acted = -1
        self.export_asked = -1
        self.export_path = ""
        self.dragged = -1
        self.drag_state = 0
        self.drag_column = ""
        self.drag_x = 0
        self.drag_y = 0
        self.menu_asked = -1
        self.menu_x = 0
        self.menu_y = 0

    def __len__(self) -> Int:
        return len(self.cards)

    def _free_slot(self) -> Int:
        for s in range(self.most):
            var used = False
            for k in range(len(self.cards)):
                if self.cards[k].slot == s:
                    used = True
            if not used:
                return s
        return -1

    def add(mut self, name: String, var sheet: Sheet, x: Int, y: Int, w: Int, h: Int, font: Font, pal: Palette) raises -> Int:
        """A card for the table at (x, y), w × h points; its index. A name already on the page is replaced (a query run
        again under the same name answers in the same card, where it was)."""
        var at = self.find(name)
        if at >= 0:
            var slot = self.cards[at].slot
            var px = self.cards[at].x
            var py = self.cards[at].y
            var pw = self.cards[at].w
            var ph = self.cards[at].h
            self.cards[at] = TableCard(name, sheet^, slot, px, py, pw, ph, font, pal)
            self._stamp(at)
            return at
        var slot = self._free_slot()
        if slot < 0:
            raise Error("A page holds up to " + String(self.most) + " extra tables: close one first")
        self.cards.append(TableCard(name, sheet^, slot, x, y, w, h, font, pal))
        self._stamp(len(self.cards) - 1)
        return len(self.cards) - 1

    def adopt(mut self, var card: TableCard, x: Int, y: Int, w: Int, h: Int) raises -> Int:
        """A card made elsewhere (a job: mojoui.tablejobs) put on the page at (x, y), w × h points; its index. A name
        already on the page is replaced where it was, as add() does."""
        var at = self.find(card.name)
        if at >= 0:
            card.slot = self.cards[at].slot
            card.x = self.cards[at].x
            card.y = self.cards[at].y
            card.w = self.cards[at].w
            card.h = self.cards[at].h
            self.cards[at] = card^
            self._stamp(at)
            return at
        var slot = self._free_slot()
        if slot < 0:
            raise Error("A page holds up to " + String(self.most) + " extra tables: close one first")
        card.slot = slot
        card.x = x
        card.y = y
        card.w = w
        card.h = h
        self.cards.append(card^)
        self._stamp(len(self.cards) - 1)
        return len(self.cards) - 1

    def _stamp(mut self, k: Int):
        self.made += 1
        self.cards[k].stamp = self.made

    def keeps_old(mut self, name: String):
        """The question behind the card called `name` was asked again and failed: its rows are the answer before. The card
        says so and offers no Export until an answer replaces it (adopt, add)."""
        var k = self.find(name)
        if k >= 0:
            self.cards[k].old_answer = True

    def named(self, name: String) -> Int:
        """The card called exactly `name` (find also takes SQL names, which can be another card's), else -1."""
        for k in range(len(self.cards)):
            if self.cards[k].name == name:
                return k
        return -1

    def find(self, name: String) -> Int:
        """The card called `name` (or whose SQL name it is), else -1."""
        for k in range(len(self.cards)):
            if self.cards[k].name == name or self.sql_name_of(k) == name:
                return k
        return -1

    def sql_name_of(self, k: Int, page_name: String = "") -> String:
        """Card k's SQL name, unique on the page: the first card with a name keeps it, a later one (or one that shares
        the page's own table's name, `page_name`) gets _2, _3… so a query never reads the wrong table and Export CSV
        never writes over another card's file."""
        var base = sql_name(self.cards[k].name)
        var n = 1
        if page_name != "" and sql_name(page_name) == base:
            n += 1
        for j in range(k):
            if sql_name(self.cards[j].name) == base:
                n += 1
        return base if n == 1 else base + "_" + String(n)

    def remove(mut self, k: Int):
        if 0 <= k < len(self.cards):
            _ = self.cards.pop(k)

    def clear(mut self):
        self.cards = List[TableCard]()

    def msg(self, k: Int) -> Int:
        return self.msg_base + self.cards[k].slot * TABLE_MESSAGES

    def canvas(self, k: Int) -> Int:
        return self.canvas_base + self.cards[k].slot

    def owns(self, message: Int) -> Bool:
        return self.msg_base <= message < self.msg_base + self.most * TABLE_MESSAGES

    def follow_time(mut self, follows: List[Follow], reveal: Bool = False) -> Int:
        """Applies every `LINK_TIME` follow to its table card (`select_at_time`); how many cards moved to a new row."""
        var moved = 0
        for f in follows:
            if f.kind != LINK_TIME:
                continue
            var k = self.find(f.table)
            if k < 0:
                k = self.find(f.card)
            if k >= 0:
                var prev = self.cards[k].grid.cur_row
                var now = self.cards[k].select_at_time(f.column, f.time, reveal=reveal)
                if now >= 0 and now != prev:
                    moved += 1
        return moved

    def add_to(self, mut catalog: Catalog, page_name: String = "") raises:
        """Every card's table as a SQL source, by its unique SQL name (sql_name_of; edits included)."""
        for k in range(len(self.cards)):
            add_sheet(catalog, self.sql_name_of(k, page_name), self.cards[k].sheet.frame)

    def query(self, text: String, page_name: String, page: Sheet) raises -> Sheet:
        """A SQL query over every card's table and the page's own table (`page`, as `page_name`; "": left out): its
        answer as a sheet."""
        var catalog = Catalog()
        var page_sql = String("")
        if page_name != "" and self.find(page_name) < 0:
            page_sql = page_name
            add_sheet(catalog, sql_name(page_name), page.frame)
        self.add_to(catalog, page_sql)
        return Sheet(query_table(catalog, text).share(), False)

    def update(mut self, event: Event, font: Font, pal: Palette, folder: String) -> Bool:
        """True when `event` was a card's: its grid scrolled or selected (selected = its index), Export CSV wrote
        <folder>/<sql name>.csv (exported = the path; problem when it failed), or its close removed it (closed)."""
        self.closed = -1
        self.exported = ""
        self.selected = -1
        self.problem = ""
        self.acted = -1
        self.export_asked = -1
        self.dragged = -1
        self.menu_asked = -1
        if not self.owns(event.message):
            return False
        for k in range(len(self.cards)):
            var m0 = self.msg(k)
            if m0 <= event.message < m0 + TABLE_MESSAGES:
                var which = event.message - m0
                if which == TC_GRID and event.number == SET_TO:  # (an agent set the grid to a row: picked, as a tap on it would)
                    ref c = self.cards[k]
                    try:
                        var shown = Int(atof(event.text) + 0.5) - 1
                        var row = c.grid.shown_row(shown, c.sheet)
                        if row >= 0:
                            c.grid.select(row, max(c.grid.cur_col, 0))
                            c.grid.reveal_cell(row, max(c.grid.cur_col, 0), c.sheet)
                            self.selected = k
                    except:
                        pass
                elif which == TC_GRID and event.number == SECONDARY:  # (a right click on a row: picked, and the app's menu for it)
                    ref c = self.cards[k]
                    var hit = c.grid.cell_hit(event.x, event.y, c.sheet)
                    if hit[0] >= 0 and hit[1] >= 0:
                        c.grid.select(hit[0], hit[1])
                        self.selected = k
                        self.menu_asked = k
                        self.menu_x = Int(event.x)
                        self.menu_y = Int(event.y)
                elif which == TC_GRID:
                    ref c = self.cards[k]
                    var r = c.grid.handle(event, c.sheet, font, pal)
                    if r == GRID_SELECTED:
                        self.selected = k
                    elif r == GRID_HEADER_DRAG or r == GRID_HEADER_DROP:
                        self.dragged = k
                        self.drag_state = r
                        self.drag_column = c.sheet.grid_name(c.grid.drag_col)
                        self.drag_x = Float64(c.x + GRID_LEFT) + event.x
                        self.drag_y = Float64(c.y + GRID_TOP) + event.y
                elif which == TC_EXPORT and not self.cards[k].old_answer:  # (asked here, written by the app's job: a million rows take a second)
                    self.export_asked = k
                    self.export_path = folder + "/" + self.sql_name_of(k) + ".csv"
                elif which == TC_CLOSE:
                    self.remove(k)
                    self.closed = k
                elif which == TC_ACTION and self.cards[k].action != "":
                    self.acted = k
                return True
        return True  # (a card closed since: its late gestures are dropped)

    def _card_of_canvas(self, canvas: Int) -> Int:
        for k in range(len(self.cards)):
            if self.canvas(k) == canvas:
                return k
        return -1

    def draws(self, canvas: Int) -> Bool:
        return self._card_of_canvas(canvas) >= 0

    def draw(mut self, canvas: Int, mut s: Surface, font: Font, pal: Palette):
        var k = self._card_of_canvas(canvas)
        if k >= 0:
            ref c = self.cards[k]
            c.grid.draw(s, c.sheet, font, pal)

    def spot(self, canvas: Int, name: String) -> Tuple[Float64, Float64]:
        """Where column `name`'s header is on card `canvas`'s grid (App.spot), else (-1, -1)."""
        var k = self._card_of_canvas(canvas)
        if k < 0:
            return (-1.0, -1.0)
        return self.cards[k].grid.header_spot(name, self.cards[k].sheet)

    def describe(self, canvas: Int, first: Int, count: Int) -> String:
        """Card `canvas`'s rows for an agent: its name, then the header and `count` rows from `first` (0: 25), tab-separated."""
        var k = self._card_of_canvas(canvas)
        if k < 0:
            return ""
        ref c = self.cards[k]
        var out = c.name + " (" + c.facts() + ")\n"
        var cols = c.sheet.grid_columns()
        for col in range(cols):
            out += ("\t" if col > 0 else "") + c.sheet.grid_name(col)
        var n = count if count > 0 else 25
        var i = first
        var got = 0
        while got < n:
            var r = c.grid.shown_row(i, c.sheet)
            if r < 0:
                break
            i += 1
            if not c.sheet.grid_alive(r):
                continue
            out += "\n"
            for col in range(cols):
                out += ("\t" if col > 0 else "") + c.sheet.grid_text(col, r)
            got += 1
        return out^

    def grid_tag(self, k: Int) -> String:
        """The tag card k's grid carries (an agent's tool; where a context menu or popover for it is anchored)."""
        return "table-" + self.sql_name_of(k).replace("_", "-")

    def view(self, k: Int, version: Int, tools: List[View] = []) -> View:
        """Card k: its title bar (name, where it came from, its size, the app's own `tools`, Export CSV, close) over its
        grid, filling the card."""
        ref c = self.cards[k]
        var name = self.sql_name_of(k)
        var rows = c.sheet.rows()
        var parts = List[View]()
        parts.append(Text(c.name, HEADLINE).tag("table-title").tooltip(c.facts() + (" · " + c.note if c.note != "" else String(""))))
        parts.append(Text(grouped(rows) + (" row" if rows == 1 else " rows"), CAPTION).tone(TONE_ACCENT))  # (as the sheet's own table says it)
        if c.old_answer:
            parts.append(Text(OLD_ANSWER, CAPTION).tone(TONE_WARN).tag("old-answer").tooltip("The last question failed. Run one that works to export its answer"))
        parts.append(Spacer())
        if c.note != "" and c.w >= 560:  # (where it came from, when there's room: else in the title's tooltip)
            parts.append(Text(c.note, CAPTION))
        # A narrow card (a Board's tiles split as cards arrive: 260 points at 1440×900, goal 62) keeps every button: icons
        # only under COMPACT_W (their words stay as tooltips and names), and on a row of their own under STACK_W, so the
        # grid never covers them. Three slots either way (title bar, button row, grid): only what's in them changes.
        var style = ICON_ONLY if c.w < COMPACT_W else SUBTLE
        var acts = List[View]()
        if c.action != "":
            acts.append(Button(c.action, self.msg(k) + TC_ACTION, style, icon=c.action_icon).tag(c.action_tag).tooltip(c.action_tip))
        for t in tools:
            acts.append(t.copy())
        if not c.old_answer:  # (its file would pass for the answer to the question that failed)
            acts.append(Button("Export CSV", self.msg(k) + TC_EXPORT, style, icon="download").tag("export-" + name.replace("_", "-"))
                        .tooltip("Save " + c.name + " as " + name + ".csv in your documents"))
        acts.append(Button("Remove", self.msg(k) + TC_CLOSE, ICON_ONLY, icon="close").tag("close-" + name.replace("_", "-")).tooltip("Close " + c.name))
        var row = List[View]()
        if c.w < STACK_W:
            row.append(Spacer())
            for a in acts:
                row.append(a.copy())
        else:
            for a in acts:
                parts.append(a.copy())
        var head = HStack(parts^, spacing=8).fill().align(CENTER).height(TABLE_HEAD_H)
        var buttons = HStack(row^, spacing=4).fill().align(CENTER).height(TABLE_ROW_H + 4 if c.w < STACK_W else 4)
        var plays = False  # (a column whose files play in a card: its cells are links, underlined under the pointer, goal 78)
        for p in c.grid.plays:
            if p != "":
                plays = True
        var grid = Canvas(self.canvas(k), version + c.grid.version, on_gesture=self.msg(k) + TC_GRID, keys=True, scroll_pans=True, hover=plays).fill().grow().tag(self.grid_tag(k))
        if plays:
            grid = grid^.cursor("pointer" if c.grid.hover_link(c.sheet) else "").tooltip(c.grid.hover_tip(c.sheet))
        grid = grid^.label("Table " + c.name + ", " + c.facts())  # (a drawn grid: its name for a screen reader)
        grid = grid^.settable("row", 1, Float64(max(rows, 1)))  # (an agent picks a row by its number: SET_TO, as a tap would)
        return Card(head^, buttons^, grid^, spacing=0)  # (the button row carries the old 4-point gap)
