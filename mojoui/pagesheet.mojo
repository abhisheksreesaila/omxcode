# mojoui.pagesheet (goal 79): a page note drawn the way Personal Note's web page looks: an ivory sheet on a warm desk
# inside a rounded host, the Write/Draw toolbar floating over its top edge, the note's emoji tile, and the Markdown text
# with its marks shown quietly (CodeMirror's look: Literata 18/1.65, Bricolage headings, marks in the markup colour,
# quotes muted italic, code in Geist Mono at .9em). Line boxes follow CSS (half-leading floored, heights in 1/64 px).
#
# The text is kept by mojoui.textedit's TextEdit (selection, words, undo); this lays it out itself: a line of Markdown
# wraps at the sheet's width where the browser wraps it (mojoui.linebreak's rules, then a word is cut anywhere), only the
# lines in view are drawn, the page scrolls and keeps the caret in view.
#
#   var page = PageSheet(); page.set_markdown(md)
#   page.draw(p, bx, x0, y0, x1, y1, k, emoji, tint)
#   page.key("ArrowDown", SHIFT, now_ms())   # 0 not a key of the page's, 1 used, 2 used and the text changed
#   page.press(x, y, shift); page.drag(x, y); page.select_word(x, y); page.select_para(x, y); page.wheel(dy)
#   page.ed.clip, page.ed.clip_version       # what was copied: show overlays.Clipboard(clip, clip_version)

from std.time import perf_counter_ns
from std.math import sqrt
from mojoui.graphemes import prev_grapheme, next_grapheme, safe_start
from mojoui.linebreak import browser_breaks
from mojoui.mdinline import inline_flags, MARK, BOLD, ITALIC, STRIKE, CODE, LINK, URL
from mojoui.textedit import TextEdit, Pos, SHIFT, CTRL, ALT, EDIT_OTHER, now_ms, decode_at, is_word_byte
from mojoui.scene import Painter, stroke_outline
from mojoui.skin import Skin, Shadow, mix, with_alpha, hexc
from mojoui.fonttext import TextStyle, measure, line_metrics, ALIGN_LEFT, ALIGN_CENTER
from mojoui.notesshell import Boxes, draw_lifted, draw_bordered, draw_emoji_tile, text_at, text_normal
from mojoui.canvas import rgba
from mojoui.jsonedit import Change, patched
from mojoui.pageink import PageInk, PageMark
from mojoui.json import Json, json_string

comptime PAGE_DESK: UInt32 = 0xFFDAE4E9  # #e9e4da
comptime PAGE_PAPER: UInt32 = 0xFFF8FDFF  # #fffdf8
comptime FOCUS_TOP = 96.0  # (goal 82) where the text starts under the paper's top (the web's .page-paper padding-top, focus or not)
comptime FOCUS_COLUMN = 680.0  # (goal 82) focus mode's column (the web's .focus-mode .page-stage width)
comptime PAGE_INK: UInt32 = 0xFF161B1F  # #1f1b16
comptime PAGE_MUTED: UInt32 = 0xFF57636B  # #6b6357
comptime PAGE_LINE: UInt32 = 0xFFCDDBE2  # #e2dbcd
comptime PAGE_SELECTION: UInt32 = 0x2EE06F2F  # rgba(47, 111, 224, .18)
comptime PAGE_ACCENT: UInt32 = 0xFFE06F2F  # #2f6fe0
comptime PAGE_FAINT: UInt32 = 0xFF889AA3  # #a39a88
comptime PAGE_MARKUP: UInt32 = 0xFFA6B2B9  # #b9b2a6
comptime TEXT_FACE = "Literata"
comptime DISPLAY_FACE = "Bricolage Grotesque"
comptime UI_FACE = "Figtree"
comptime MONO_FACE = "Geist Mono"
comptime BODY = 18.0
comptime TEXT_AT = 70.0 + 96  # where the text begins, below the scroll's top
comptime LAY_NS = 4_000_000  # how long a frame may lay out what isn't in view


def lu(v: Float64) -> Float64:
    """A length as Blink keeps it: whole 64ths of a px (floored)."""
    return Float64(Int(v * 64)) / 64


@fieldwise_init
struct InkStep(Copyable, Movable):
    """One undo step of the ink: the marks it took away (with where they were) or the one it made (gone empty), after
    `depth` steps of the words."""
    var depth: Int
    var made: List[PageMark]
    var gone: List[PageMark]
    var gone_at: List[Int]


struct Seg(Copyable, Movable):
    var text: String
    var style: TextStyle
    var color: UInt32
    var lh: Float64  # the line-height its inline box asks for
    var strike: Bool  # struck through

    def __init__(out self, text: String, style: TextStyle, color: UInt32, lh: Float64, strike: Bool = False):
        self.text = text
        self.style = style.copy()
        self.color = color
        self.lh = lh
        self.strike = strike


@fieldwise_init
struct VLine(Copyable, Movable, ImplicitlyCopyable):
    """A line as it is shown: the bytes [start, end) of its paragraph, its top under the paragraph's, height, baseline."""
    var start: Int
    var end: Int
    var top: Float64
    var height: Float64
    var base: Float64


struct ParaLay(Copyable, Movable):
    """A paragraph (a line of the Markdown) laid out: its words and width then, its pieces and the lines they wrap into."""
    var text: String
    var width: Float64
    var segs: List[Seg]
    var lines: List[VLine]
    var height: Float64
    var code: Bool  # inside a fenced block
    var starts: List[Int]  # the byte each piece starts at, and the end
    var lines_text: String  # what `segs` and `lines` are of, while the words have moved on (the next layout builds on it)
    var lines_width: Float64
    var lines_code: Bool

    def __init__(out self):
        self.code = False
        self.text = ""
        self.width = -1
        self.segs = List[Seg]()
        self.lines = List[VLine]()
        self.height = 0
        self.starts = List[Int]()
        self.lines_text = ""
        self.lines_width = -1
        self.lines_code = False


struct WrapAt(Copyable, Movable):
    """Where a wrap stands: the shown line's start, the last place it may end, the cuts so far; where an earlier wrap's cuts
    hold again (`old`, from `sync_from` on: the text there is the same), and whether they have been taken up."""
    var start: Int
    var fits: Int
    var cuts: List[Int]
    var last_len: Int  # the line before's bytes
    var old: List[Int]
    var sync_from: Int
    var synced: Bool

    def __init__(out self, var cuts: List[Int], var old: List[Int], sync_from: Int):
        self.start = cuts[len(cuts) - 1]
        self.fits = self.start
        self.cuts = cuts^
        self.last_len = 0
        self.old = old^
        self.sync_from = sync_from
        self.synced = False

    def cut(mut self, at: Int):
        self.last_len = at - self.start
        self.start = at
        self.cuts.append(at)
        if self.synced or at < self.sync_from:
            return
        var lo = 0
        var hi = len(self.old)
        while lo < hi:
            var mid = (lo + hi) // 2
            if self.old[mid] < at:
                lo = mid + 1
            else:
                hi = mid
        if lo < len(self.old) and self.old[lo] == at:
            for k in range(lo + 1, len(self.old)):
                self.cuts.append(self.old[k])
            self.synced = True


def seg_starts(segs: List[Seg]) -> List[Int]:
    """The byte each piece starts at, and the end."""
    var out = List[Int](capacity=len(segs) + 1)
    var at = 0
    for ref s in segs:
        out.append(at)
        at += s.text.byte_length()
    out.append(at)
    return out^


def first_seg(starts: List[Int], a: Int) -> Int:
    """The first piece that ends after byte a."""
    var lo = 0
    var hi = len(starts) - 1
    while lo < hi:
        var mid = (lo + hi) // 2
        if starts[mid + 1] <= a:
            lo = mid + 1
        else:
            hi = mid
    return lo


def same_from(a: List[Seg], b: List[Seg], end: Bool) -> Int:
    """How many bytes two lists of pieces lay out the same, from the start (or, `end`, from the end)."""
    var n = 0
    for k in range(min(len(a), len(b))):
        ref x = a[len(a) - 1 - k if end else k]
        ref y = b[len(b) - 1 - k if end else k]
        if x.lh != y.lh or not x.style.same(y.style):
            return n
        if x.text == y.text:
            n += x.text.byte_length()
            continue
        var p = x.text.as_bytes()
        var q = y.text.as_bytes()
        var m = min(len(p), len(q))
        var i = 0
        while i < m and (p[len(p) - 1 - i] == q[len(q) - 1 - i] if end else p[i] == q[i]):
            i += 1
        return n + i
    return n


struct PageSheet(Movable):
    var ed: TextEdit  # the text, caret, selection and undo
    var show_caret: Bool
    var at_end: Bool  # the caret stands at the end of its shown line (after End, a click), not at the next one's start
    var goal_x: Float64  # up and down keep this x (-1: the caret's)
    var laid: List[ParaLay]
    var tops: List[Float64]  # where the last draw put each paragraph (layout px)
    var code: List[Bool]  # per paragraph: inside a ``` block (or its fence), of the text's version `all_of`
    var lay_ns: Int  # how long a frame may lay out what isn't in view (LAY_NS; a test makes it 0: one paragraph a frame)
    var waiting: Int  # the first paragraph that may still wait for its layout
    var all_of: Int
    var all_w: Float64
    var all_pre: String
    var content_h: Float64  # the desk's content and the room it has, at the last draw
    var view_h: Float64
    var view_top: Float64
    var before_press: Pos  # the selection's start before the last press (a Shift+click reaches from it)
    var follow: Bool  # the next draw scrolls the caret into view
    var ink: PageInk  # the marks on the words, the document's and the ones made here
    var ink_done: List[InkStep]  # (one history for words and ink)
    var ink_undone: List[InkStep]
    var tool: String  # in Draw: pen | red | highlight | eraser
    var sweep: List[PageMark]  # what the eraser's drag has taken so far, and from where
    var sweep_at: List[Int]
    var erasing: Bool
    var erase_x: Float64
    var erase_y: Float64
    var preedit: String  # an input method's composition, shown at the caret, underlined (not in the text)
    var caret_rect: Tuple[Float64, Float64, Float64, Float64]  # where the caret was last drawn (layout px)
    var scroll: Float64
    # where the last draw put the text (for a tap's caret): its left and width; the paper's origin
    var text_x: Float64
    var text_w: Float64
    var paper_x: Float64
    var paper_y: Float64
    var draw_mode: Bool  # Draw (a press on the page makes a pen mark) or Write
    var wet: List[Float64]  # the mark being drawn (layout px), empty: none
    var focus_fill: UInt32  # what focus mode fills the host with (the app's paper; PAGE_PAPER by default)
    var focus: Bool  # (goal 82, focus mode) only the words: the host fills its box with paper, a column FOCUS_COLUMN wide, the text
    # FOCUS_TOP down; no border, toolbar, sheet marks, icon or ink (the marks stay in the document, only not drawn)

    def __init__(out self):
        self.ed = TextEdit()
        self.show_caret = True
        self.at_end = False
        self.goal_x = -1
        self.laid = List[ParaLay]()
        self.tops = List[Float64]()
        self.code = List[Bool]()
        self.waiting = 0
        self.lay_ns = LAY_NS
        self.all_of = -1
        self.all_w = -1
        self.all_pre = ""
        self.content_h = 0
        self.view_h = 0
        self.view_top = 0
        self.follow = False
        self.before_press = Pos(0, 0)
        self.ink = PageInk()
        self.ink_done = List[InkStep]()
        self.ink_undone = List[InkStep]()
        self.tool = "pen"
        self.sweep = List[PageMark]()
        self.sweep_at = List[Int]()
        self.erasing = False
        self.erase_x = 0
        self.erase_y = 0
        self.preedit = ""
        self.caret_rect = (-1.0, 0.0, 0.0, 0.0)
        self.scroll = 0
        self.text_x = 0
        self.text_w = 640
        self.paper_x = 0
        self.paper_y = 0
        self.draw_mode = False
        self.wet = List[Float64]()
        self.focus = False
        self.focus_fill = PAGE_PAPER

    def set_markdown(mut self, md: String):
        """Another text: the caret at its end (CodeMirror keeps the text's last newline as an empty last line), nothing
        selected, nothing to undo, at the top."""
        self.ed.set_text(md)
        self.caret_end()
        self.ed.history.clear()
        self.preedit = ""
        self.scroll = 0
        self.follow = False
        self.ink = PageInk()
        self.ink.text = md
        self.ink_done.clear()
        self.ink_undone.clear()

    def load_ink(mut self, content: String) raises:
        """The ink a page's content (JSON) holds, over the Markdown set."""
        self.ink.load(content, self.markdown())

    def markdown(self) -> String:
        return self.ed.text()

    # ------------------------------------------------ editing (goal 79 M5: typed keys, input-method commits, pastes)

    def key(mut self, name: String, mods: Int, now: Int) -> Int:
        """A key press (a typed character or a web key name; SHIFT 1, CTRL 2, ALT 4): 0 not the page's, 1 used, 2 used and
        the text or ink changed. Ctrl+V isn't taken: the host's paste comes as text (insert)."""
        var shift = (mods & SHIFT) != 0
        var ctrl = (mods & CTRL) != 0
        var alt = (mods & ALT) != 0
        var plain = not ctrl and not alt
        var version = self.ed.version
        if plain and (name == "ArrowUp" or name == "ArrowDown"):
            self.vertical(1 if name == "ArrowDown" else -1, shift)
            return 1
        if plain and (name == "PageUp" or name == "PageDown"):
            for _ in range(max(Int((self.view_h - 60) / 30), 1)):
                self.vertical(1 if name == "PageDown" else -1, shift)
            return 1
        if plain and (name == "Home" or name == "End"):
            self.line_edge(name == "End", shift)
            return 1
        if plain and name == "Tab":
            self.indent(-1 if shift else 1, now)
            return 2 if self.ed.version != version else 1
        if ctrl and not alt and not shift and (name == "[" or name == "]"):
            self.indent(-1 if name == "[" else 1, now)
            return 2 if self.ed.version != version else 1
        if ctrl and (name == "v" or name == "V"):
            return 0
        if ctrl and (name == "z" or name == "Z" or name == "y" or name == "Y"):
            if name == "y" or name == "Y" or shift or name == "Z":
                return 2 if self.redo() else 1
            return 2 if self.undo() else 1
        var r = self.ed.edit_key("Enter" if name == "Return" else ("Backspace" if name == "BackSpace" else name), mods, now)
        if not r:
            return 0
        self.at_end = False
        self.goal_x = -1
        if not (ctrl and (name == "c" or name == "C" or name == "a" or name == "A")):
            self.follow = True
        if self.ed.version != version:
            self.ink_undone.clear()
            self.ink.follow(self.markdown())
            return 2
        return 1

    def undo(mut self) -> Bool:
        """The last step back: words or ink, whichever came last (the web keeps one history for both)."""
        var n = len(self.ed.history.done)
        if len(self.ink_done) > 0 and self.ink_done[len(self.ink_done) - 1].depth >= n:
            var st = self.ink_done.pop()
            for ref m in st.made:
                self._drop_mark(m.key)
            for k in range(len(st.gone) - 1, -1, -1):
                self.ink.marks.insert(min(st.gone_at[k], len(self.ink.marks)), st.gone[k].copy())
            self.ink_undone.append(st^)
            return True
        self.follow = True
        var r = self.ed.undo()
        self.ink.follow(self.markdown())
        return r

    def redo(mut self) -> Bool:
        var n = len(self.ed.history.done)
        if len(self.ink_undone) > 0 and self.ink_undone[len(self.ink_undone) - 1].depth == n:
            var st = self.ink_undone.pop()
            for k in range(len(st.gone)):
                var at = self._mark_like(st.gone[k])
                if at >= 0:
                    _ = self.ink.marks.pop(at)
            for ref m in st.made:
                self.ink.marks.append(m.copy())
            self.ink_done.append(st^)
            return True
        self.follow = True
        var r = self.ed.redo()
        self.ink.follow(self.markdown())
        return r

    def _drop_mark(mut self, key: String):
        for i in range(len(self.ink.marks)):
            if self.ink.marks[i].source == "" and self.ink.marks[i].key == key:
                _ = self.ink.marks.pop(i)
                return

    def _mark_like(self, m: PageMark) -> Int:
        for i in range(len(self.ink.marks)):
            if self.ink.marks[i].key == m.key and self.ink.marks[i].source == m.source:
                return i
        return -1

    def _ink_step(mut self, var made: List[PageMark], var gone: List[PageMark], var gone_at: List[Int]):
        self.ed.history.seal()
        self.ed.history.undone.clear()
        self.ink_undone.clear()
        self.ink_done.append(InkStep(len(self.ed.history.done), made^, gone^, gone_at^))

    def indent(mut self, dir: Int, now: Int):
        """Tab: two spaces before each line of the selection (the caret's line), Shift+Tab takes them away again
        (CodeMirror's indentWithTab)."""
        var a = self.ed.sel_start()
        var b = self.ed.sel_end()
        var had = self.ed.has_selection()
        var caret = self.ed.caret
        var anchor = self.ed.anchor
        var out = String("")
        var last = b.para
        if had and b.byte == 0 and b.para > a.para:  # (a selection that only touches the next line's start leaves it)
            last -= 1
        var changed = False
        for i in range(a.para, last + 1):
            ref l = self.ed.paras[i]
            if i > a.para:
                out += "\n"
            var by = 0
            if dir > 0:
                by = 2 if (l.byte_length() > 0 or not had) else 0
                out += String("  ") if by > 0 else String("")
                out += l
            else:
                while by < 2 and by < l.byte_length() and l.as_bytes()[by] == 32:
                    by += 1
                out += String(l[byte=by:])
                by = -by
            changed = changed or by != 0
            if caret.para == i:
                caret.byte = max(caret.byte + by, 0)
            if anchor.para == i:
                anchor.byte = max(anchor.byte + by, 0)
        if not changed:
            return
        self.ed.replace(Pos(a.para, 0), Pos(last, self.ed.paras[last].byte_length()), out, EDIT_OTHER, now)
        self.ed.caret = self.ed.clamp(caret)
        self.ed.anchor = self.ed.clamp(anchor)
        self.follow = True
        self.ink.follow(self.markdown())

    def caret_home(mut self):
        self.ed.move_to(Pos(self.ed.caret.para, 0), False)
        self.at_end = False

    def caret_line_end(mut self):
        self.ed.move_to(Pos(self.ed.caret.para, self.ed.paras[self.ed.caret.para].byte_length()), False)

    def caret_left(mut self):
        self.ed.move_to(self.ed.prev_char(self.ed.caret), False)
        self.at_end = False

    def caret_right(mut self):
        self.ed.move_to(self.ed.next_char(self.ed.caret), False)
        self.at_end = False

    def delete_forward(mut self):
        """Delete: the character after the caret (at a line's end, the next line joins it)."""
        _ = self.key("Delete", 0, now_ms())

    # ------------------------------------------------ layout

    def sync(mut self):
        """The layouts follow the text: paragraphs an edit didn't touch keep theirs (found from both ends), the others wait
        with a height guessed from their length, to be laid out when they come into view or there is time (lay_more)."""
        if self.all_of == self.ed.version and self.all_w == self.text_w and self.all_pre == self.preedit:
            return
        var wide = self.all_w != self.text_w
        self.all_of = self.ed.version
        self.all_w = self.text_w
        self.all_pre = self.preedit
        var n = len(self.ed.paras)
        self.code.clear()
        var inside = False
        for ref l in self.ed.paras:
            var fence = l.find("```").or_else(-1) >= 0 and String(l.strip()).startswith("```")
            self.code.append(inside or fence)
            if fence:
                inside = not inside
        var m = len(self.laid)
        var f = 0
        while f < min(n, m) and self.laid[f].text == self.ed.paras[f]:
            f += 1
        var k = 0
        while k < min(n, m) - f and self.laid[m - 1 - k].text == self.ed.paras[n - 1 - k]:
            k += 1
        if n - k > f or m - k > f:
            var fresh = List[ParaLay]()
            for i in range(f, n - k):
                var pl = ParaLay()
                pl.text = self.ed.paras[i]
                pl.height = self._guess(i)
                fresh.append(pl^)
            if len(fresh) == m - k - f:
                for i in range(len(fresh)):  # (the lines they had: the next layout builds on them)
                    ref was = self.laid[f + i]
                    if len(was.lines) > 0:
                        fresh[i].height = was.height
                        swap(fresh[i].lines, was.lines)
                        swap(fresh[i].segs, was.segs)
                        fresh[i].lines_text = was.text if was.width >= 0 else was.lines_text
                        fresh[i].lines_width = was.width if was.width >= 0 else was.lines_width
                        fresh[i].lines_code = was.code if was.width >= 0 else was.lines_code
                    self.laid[f + i] = fresh[i].copy()
            else:
                var tail = List[ParaLay](capacity=k)
                for _ in range(k):
                    tail.append(self.laid.pop())
                while len(self.laid) > f:
                    _ = self.laid.pop()
                for i in range(len(fresh)):
                    self.laid.append(fresh[i].copy())
                while len(tail) > 0:
                    self.laid.append(tail.pop())
        for i in range(n):
            if wide or self.laid[i].code != self.code[i]:
                self.laid[i].width = -1
        self.waiting = 0

    def _guess(self, i: Int) -> Float64:
        """A paragraph's height before it is laid out, from its length."""
        var lines = max(Int(Float64(self.ed.paras[i].byte_length()) * 8.2 / self.text_w + 0.999), 1)
        return Float64(lines) * lu(BODY * 1.65)

    def lay_more(mut self, until_ns: Int) -> Bool:
        """Lays out paragraphs that wait, in order, until the clock says so; True while some still wait. What a paragraph
        above the window turns out to be high moves the scroll with it (nothing in view moves)."""
        self.sync()
        var y = 0.0
        for i in range(min(self.waiting, len(self.laid))):
            y += self.laid[i].height
        while self.waiting < len(self.ed.paras):
            var was = self.laid[self.waiting].height
            if self.laid[self.waiting].width != self.text_w:
                var h = self.lay(self.waiting)
                if y + was <= self.scroll - TEXT_AT:  # (above the window: from the heights as they are, not where the last frame drew)
                    self.scroll += h - was
                if Int(perf_counter_ns()) > until_ns:
                    return self.waiting + 1 < len(self.ed.paras)
            y += self.laid[self.waiting].height
            self.waiting += 1
        return False

    def lay(mut self, i: Int) -> Float64:
        """Paragraph i's layout, made again when its words (the composition in them) or the width changed; its height."""
        self.sync()
        var words = self.shown_text(i)
        if self.laid[i].width == self.text_w and self.laid[i].text == words and self.laid[i].code == self.code[i]:
            return self.laid[i].height
        var pl = ParaLay()
        pl.code = self.code[i]
        pl.segs = self.code_segments(words) if self.code[i] else self.segments(words)
        pl.width = self.text_w
        var starts = seg_starts(pl.segs)
        var n = words.byte_length()
        # what the lines it had were of, and how much of it is the same at both ends: only the lines between are broken again
        ref had = self.laid[i]
        var had_text_n = (had.text.byte_length() if had.width >= 0 else had.lines_text.byte_length())
        var reuse = (len(had.lines) > 1 and (had.width if had.width >= 0 else had.lines_width) == self.text_w
                     and (had.code if had.width >= 0 else had.lines_code) == pl.code)
        var kept: List[Int] = [0]
        var old = List[Int]()
        var sync_from = n + 1
        var old_lines = 0  # lines kept from the start
        if reuse:
            var head = same_from(had.segs, pl.segs, False)
            var tail = min(same_from(had.segs, pl.segs, True), min(had_text_n, n) - head)
            if head + 12 < n or head + 12 < had_text_n:
                var at = 0
                while at + 1 < len(had.lines) and had.lines[at].end <= head:  # (the line the change is on)
                    at += 1
                old_lines = max(0, at - 1)
                # (a line that ended before a word longer than a line was ended by how long that word is, however far the
                # change in it is: only a line with another place it could have ended, before the change, is sure)
                while old_lines > 0 and not self.sure_end(words, had.lines[old_lines].start, head - 4):
                    old_lines -= 1
                for c in range(1, old_lines + 1):
                    kept.append(had.lines[c].start)
                sync_from = n - tail + 8
                var delta = n - had_text_n
                for c in range(len(had.lines)):
                    if had.lines[c].start + delta >= sync_from:
                        old.append(had.lines[c].start + delta)
                old.append(n)
        var first_old = n + 1 if len(old) < 2 else old[0]
        var cuts = self.wrap_from(words, pl.segs, starts, kept^, old^, sync_from)
        var y = 0.0
        pl.lines.reserve(len(cuts))
        var delta = n - had_text_n
        var walk = 0  # (the line had at the same place, for what is past the change)
        for c in range(len(cuts) - 1):
            var lb: Tuple[Float64, Float64]
            if c < old_lines and reuse:
                lb = (had.lines[c].height, had.lines[c].base)
            else:
                lb = (-1.0, 0.0)
                if reuse and cuts[c] >= first_old:
                    while walk < len(had.lines) and had.lines[walk].start + delta < cuts[c]:
                        walk += 1
                    if walk < len(had.lines) and had.lines[walk].start + delta == cuts[c] and had.lines[walk].end + delta == cuts[c + 1]:
                        lb = (had.lines[walk].height, had.lines[walk].base)
                if lb[0] < 0:
                    lb = self.line_box_in(pl.segs, starts, cuts[c], cuts[c + 1])
            pl.lines.append(VLine(cuts[c], cuts[c + 1], y, lb[0], lb[1]))
            y += lb[0]
        pl.height = y
        pl.starts = starts^
        pl.text = words^
        self.laid[i] = pl^
        return y

    def shown_text(self, i: Int) -> String:
        """Paragraph i with the input method's composition at the caret."""
        if self.preedit != "" and i == self.ed.caret.para:
            ref l = self.ed.paras[i]
            return String(l[byte=0:self.ed.caret.byte]) + self.preedit + String(l[byte=self.ed.caret.byte:])
        return self.ed.paras[i]

    def shown_byte(self, para: Int, byte: Int) -> Int:
        """A place in paragraph `para`'s text as its place in shown_text."""
        return byte + self.preedit.byte_length() if para == self.ed.caret.para and byte >= self.ed.caret.byte else byte

    def text_byte(self, para: Int, shown: Int) -> Int:
        """A place in paragraph `para`'s shown_text as its place in the text: in the composition, the caret's."""
        if para != self.ed.caret.para or shown <= self.ed.caret.byte:
            return shown
        return max(shown - self.preedit.byte_length(), self.ed.caret.byte)

    def part(self, segs: List[Seg], a: Int, b: Int) -> List[Seg]:
        """The pieces of bytes [a, b)."""
        var out = List[Seg]()
        var off = 0
        for ref s in segs:
            var n = s.text.byte_length()
            var x0 = max(a - off, 0)
            var x1 = min(b - off, n)
            if x1 > x0 or (n == 0 and off >= a and off <= b):
                out.append(Seg(String(s.text[byte=x0:x1]), s.style, s.color, s.lh, s.strike))
            off += n
        return out^

    def part_in(self, segs: List[Seg], starts: List[Int], a: Int, b: Int) -> List[Seg]:
        """part, the first piece found by its start."""
        var out = List[Seg]()
        for k in range(first_seg(starts, a), len(segs)):
            var n = starts[k + 1] - starts[k]
            if starts[k] > b or (starts[k] == b and n > 0):
                break
            var x0 = max(a - starts[k], 0)
            var x1 = min(b - starts[k], n)
            if x1 > x0 or (n == 0 and starts[k] >= a and starts[k] <= b):
                out.append(Seg(String(segs[k].text[byte=x0:x1]), segs[k].style, segs[k].color, segs[k].lh, segs[k].strike))
        return out^

    def width_of(self, segs: List[Seg], a: Int, b: Int) -> Float64:
        var w = 0.0
        var off = 0
        for ref s in segs:
            var n = s.text.byte_length()
            var x0 = max(a - off, 0)
            var x1 = min(b - off, n)
            if x1 > x0:
                w += measure(s.style, String(s.text[byte=x0:x1]))
            off += n
            if off >= b:
                break
        return w

    def width_in(self, segs: List[Seg], starts: List[Int], a: Int, b: Int) -> Float64:
        """width_of, the first piece found by its start (a paragraph of thousands of pieces)."""
        var w = 0.0
        for k in range(first_seg(starts, a), len(segs)):
            if starts[k] >= b:
                break
            var x0 = max(a - starts[k], 0)
            var x1 = min(b - starts[k], starts[k + 1] - starts[k])
            if x1 > x0:
                w += measure(segs[k].style, String(segs[k].text[byte=x0:x1]))
        return w

    def too_wide(self, words: String, segs: List[Seg], starts: List[Int], a: Int, b: Int) -> Bool:
        """Wider than the text: no more of it is measured than it takes to say so."""
        var bytes = words.as_bytes()
        var look = 256
        while b - a > look:
            var e = a + look
            while e > a and (Int(bytes[e]) & 0xC0) == 0x80:
                e -= 1
            if self.width_in(segs, starts, a, e) > self.text_w:
                return True
            look *= 8
        return self.width_in(segs, starts, a, b) > self.text_w

    def wrap(self, words: String, segs: List[Seg]) -> List[Int]:
        """Where the shown lines start, and the end: the browser's `white-space: break-spaces; overflow-wrap: anywhere`
        (CodeMirror's lineWrapping): a line may end after a space, or where Chrome breaks; what is still too long is cut
        at a character."""
        return self.wrap_from(words, segs, seg_starts(segs), [0], List[Int](), words.byte_length() + 1)

    def wrap_from(self, words: String, segs: List[Seg], starts: List[Int], var cuts: List[Int], var old: List[Int], sync_from: Int) -> List[Int]:
        """wrap, from its last known cut on; a cut at or after sync_from that is also one of `old` (an earlier wrap's, of the
        same text from there on) takes up the rest of them. Most places a line may end are not measured: the ones well
        under the line before's length only when the line turns out longer."""
        var n = words.byte_length()
        if n == 0 or (len(cuts) == 1 and n <= 4096 and self.width_in(segs, starts, 0, n) <= self.text_w):
            cuts.append(n)
            return cuts^
        var st = WrapAt(cuts^, old^, sync_from)
        var i = st.start
        var bytes = words.as_bytes()
        var x = 0  # (the characters before the line: a break may depend on them)
        var before = 0
        if i > 0:
            var k = i - 1
            while k > 0 and (Int(bytes[k]) & 0xC0) == 0x80:
                k -= 1
            x = decode_at(words, k)
            if k > 0:
                k -= 1
                while k > 0 and (Int(bytes[k]) & 0xC0) == 0x80:
                    k -= 1
                before = decode_at(words, k)
        var unmeasured = List[Int]()
        for g in words[byte=i:].graphemes():
            var y = decode_at(words, i)
            if i > st.start and x != 0 and _may_break(before, x, y):
                if (i - st.start) * 8 < st.last_len * 7:
                    unmeasured.append(i)
                else:
                    self.may_end(words, segs, starts, st, unmeasured, i)
                    if st.synced:
                        return st.cuts.copy()
            before = x
            x = y
            i += g.byte_length()
        if len(unmeasured) > 0 and self.too_wide(words, segs, starts, st.start, n):
            self.replay(words, segs, starts, st, unmeasured)
            if st.synced:
                return st.cuts.copy()
        while self.too_wide(words, segs, starts, st.start, n):
            if st.fits > st.start:
                st.cut(st.fits)
            else:
                st.cut(self._cut(words, segs, starts, st.start, n))
            if st.synced:
                return st.cuts.copy()
        st.cuts.append(n)
        return st.cuts.copy()

    def sure_end(self, words: String, cut: Int, until: Int) -> Bool:
        """A line that ended at `cut` ended there whatever comes after byte `until`: it was cut inside a word (as much as
        fits), or the next place it may end comes before."""
        var bytes = words.as_bytes()
        var i = cut
        var x = 0
        var before = 0
        var k = cut - 1
        while k > 0 and (Int(bytes[k]) & 0xC0) == 0x80:
            k -= 1
        if k >= 0 and cut > 0:
            x = decode_at(words, k)
            if k > 0:
                var q = k - 1
                while q > 0 and (Int(bytes[q]) & 0xC0) == 0x80:
                    q -= 1
                before = decode_at(words, q)
        while i < min(until, len(bytes)):
            var y = decode_at(words, i)
            var may = x != 0 and _may_break(before, x, y)
            if i == cut and not may:
                return True
            if i > cut and may:
                return True
            before = x
            x = y
            i += 1
            while i < len(bytes) and (Int(bytes[i]) & 0xC0) == 0x80:
                i += 1
        return False

    def replay(self, words: String, segs: List[Seg], starts: List[Int], mut st: WrapAt, mut unmeasured: List[Int]):
        """Every place not measured so far, in order."""
        var all = unmeasured.copy()
        unmeasured.clear()
        for c in all:
            if not st.synced and c > st.start:
                self.may_end(words, segs, starts, st, unmeasured, c)

    def may_end(self, words: String, segs: List[Seg], starts: List[Int], mut st: WrapAt, mut unmeasured: List[Int], i: Int):
        """The shown line may end at i: it does not yet, or the one before i that fitted was its end."""
        if not self.too_wide(words, segs, starts, st.start, i):
            st.fits = i
            unmeasured.clear()
            return
        if len(unmeasured) > 0:
            var last = unmeasured[len(unmeasured) - 1]
            if not self.too_wide(words, segs, starts, st.start, last):
                st.fits = last
                unmeasured.clear()
            else:  # (the line is shorter than was reckoned: each place, as it comes)
                self.replay(words, segs, starts, st, unmeasured)
                if not st.synced and i > st.start:
                    self.may_end(words, segs, starts, st, unmeasured, i)
                return
        if st.fits <= st.start:
            st.fits = self._cut(words, segs, starts, st.start, i)
        st.cut(st.fits)
        # (what is left up to i may itself be too long: cut on)
        while not st.synced and self.too_wide(words, segs, starts, st.start, i):
            st.cut(self._cut(words, segs, starts, st.start, i))
        st.fits = i

    def _cut(self, words: String, segs: List[Seg], starts: List[Int], start: Int, end: Int) -> Int:
        """The last character boundary of [start, end) that still fits the width (at least one character)."""
        var stops = List[Int]()
        var pos = start
        var look = 64
        for g in words[byte=start:end].graphemes():
            pos += g.byte_length()
            stops.append(pos)
            if len(stops) >= look:
                if self.width_in(segs, starts, start, pos) > self.text_w:
                    break
                look *= 2
        var lo = 0  # (stops[0] is taken in any case)
        var hi = len(stops) - 1
        while lo < hi:
            var mid = (lo + hi + 1) // 2
            if self.width_in(segs, starts, start, stops[mid]) <= self.text_w:
                lo = mid
            else:
                hi = mid - 1
        return stops[lo] if len(stops) > 0 else end

    def line_box_in(self, segs: List[Seg], starts: List[Int], a: Int, b: Int) -> Tuple[Float64, Float64]:
        """line_box of the pieces of bytes [a, b)."""
        var body = TextStyle(TEXT_FACE, 400, False, BODY)
        var above = _above(body, BODY * 1.65)
        var below = lu(BODY * 1.65) - above
        for k in range(first_seg(starts, a), len(segs)):
            var n = starts[k + 1] - starts[k]
            if starts[k] > b or (starts[k] == b and n > 0):
                break
            if n == 0 and not (starts[k] >= a and starts[k] <= b):
                continue
            var x = _above(segs[k].style, segs[k].lh)
            above = max(above, x)
            below = max(below, lu(segs[k].lh) - x)
        return (lu(above + below), above)

    def vline_of(mut self, p: Pos, at_end: Bool) -> Int:
        """The shown line position p is on; at a wrap, the next one unless at_end."""
        _ = self.lay(p.para)
        ref ls = self.laid[p.para].lines
        for k in range(len(ls)):
            if p.byte < ls[k].end or k == len(ls) - 1 or (p.byte == ls[k].end and at_end):
                return k
        return 0

    def x_at(mut self, para: Int, vline: Int, byte: Int) -> Float64:
        """A position's x, from the text's left."""
        _ = self.lay(para)
        return self.width_of(self.laid[para].segs, self.laid[para].lines[vline].start, byte)

    def byte_at(mut self, para: Int, vline: Int, x: Float64) -> Int:
        """The character boundary of a shown line nearest x (from the text's left)."""
        _ = self.lay(para)
        var l = self.laid[para].lines[vline]
        var words = self.laid[para].text
        var best = l.start
        var best_d = abs(x)
        var i = l.start
        while i < l.end:
            i = next_grapheme(words, i)
            var d = abs(x - self.width_of(self.laid[para].segs, l.start, i))
            if d < best_d:
                best_d = d
                best = i
            elif d > best_d + 60:
                break
        return best

    def vertical(mut self, dir: Int, extend: Bool):
        """Up or down a shown line, at the x it started from; past the first or last line: the text's start or end."""
        var p = self.ed.caret
        var k = self.vline_of(p, self.at_end)
        if self.goal_x < 0:
            self.goal_x = self.x_at(p.para, k, p.byte)
        var para = p.para
        var v = k + dir
        if v < 0:
            para -= 1
            if para >= 0:
                _ = self.lay(para)
                v = len(self.laid[para].lines) - 1
        elif v >= len(self.laid[p.para].lines):
            para += 1
            v = 0
        var goal = self.goal_x
        if para < 0 or para >= len(self.ed.paras):
            var last = len(self.ed.paras) - 1
            self.ed.move_to(Pos(0, 0) if para < 0 else Pos(last, self.ed.paras[last].byte_length()), extend)
            self.at_end = False
        else:
            var b = self.byte_at(para, v, goal)
            self.at_end = b == self.laid[para].lines[v].end
            self.ed.move_to(Pos(para, self.text_byte(para, b)), extend)
            self.goal_x = goal
        self.follow = True

    def line_edge(mut self, end: Bool, extend: Bool):
        """Home and End: the shown line's edge."""
        var p = self.ed.caret
        var at = self.vline_of(p, self.at_end)
        var l = self.laid[p.para].lines[at]
        self.ed.move_to(Pos(p.para, self.text_byte(p.para, l.end if end else l.start)), extend)
        self.at_end = end
        self.goal_x = -1
        self.follow = True

    # ------------------------------------------------ the pointer (layout px, as the last draw laid it out)

    def hit(mut self, x: Float64, y: Float64) -> Tuple[Pos, Bool]:
        """The position nearest (x, y), and whether it stands at its shown line's end."""
        if len(self.tops) == 0:
            return (Pos(0, 0), False)
        var para = 0
        while para + 1 < len(self.tops) and para + 1 < len(self.ed.paras) and y >= self.tops[para + 1]:
            para += 1
        _ = self.lay(para)
        var v = 0
        while v + 1 < len(self.laid[para].lines) and y >= self.tops[para] + self.laid[para].lines[v + 1].top:
            v += 1
        var b = self.byte_at(para, v, x - self.text_x)
        return (Pos(para, self.text_byte(para, b)), b == self.laid[para].lines[v].end)  # (a composition isn't text yet)

    def on_words(mut self, x: Float64, y: Float64) -> Bool:
        """(x, y) is on a shown line with words, from 6 px before them to 28 px past them: the web's onText (a press there
        types; elsewhere it starts a mark)."""
        for para in range(min(len(self.tops), len(self.ed.paras))):
            var ph = self.lay(para)
            if y < self.tops[para] or y >= self.tops[para] + ph:
                continue
            for ref l in self.laid[para].lines:
                var t = self.tops[para] + l.top
                if y >= t and y < t + l.height:
                    return l.end > l.start and x >= self.text_x - 6 and x <= self.text_x + self.width_of(self.laid[para].segs, l.start, l.end) + 28
        return False

    def tap(mut self, x: Float64, y: Float64) -> Bool:
        """A tap on the text: the caret at the nearest character boundary of the shown line under it. False when the tap is
        not on a line's words (the web starts a mark there)."""
        var r = self.press(x, y, False)
        self.ed.dragging = False
        return r

    def extend_tap(mut self, x: Float64, y: Float64) -> Bool:
        """A Shift+click (its press already moved the caret): the selection from where it was before that press."""
        var from_ = self.before_press
        if not self.tap(x, y):
            return False
        self.ed.anchor = self.ed.clamp(from_)
        return True

    def press(mut self, x: Float64, y: Float64, extend: Bool) -> Bool:
        """The pointer went down on the words: the caret there (Shift: the selection reaches there). drag follows."""
        if not self.on_words(x, y):
            return False
        var h = self.hit(x, y)
        self.before_press = self.ed.anchor
        self.ed.move_to(h[0], extend)
        self.at_end = h[1]
        self.goal_x = -1
        self.ed.dragging = True
        return True

    def drag(mut self, x: Float64, y: Float64) -> Bool:
        if not self.ed.dragging:
            return False
        var h = self.hit(x, y)
        self.ed.move_to(h[0], True)
        self.at_end = h[1]
        self.follow = True
        return True

    def release(mut self) -> Bool:
        var was = self.ed.dragging
        self.ed.dragging = False
        return was

    def select_word(mut self, x: Float64, y: Float64) -> Bool:
        """A double click: the word under it."""
        if not self.on_words(x, y):
            return False
        var p = self.hit(x, y)[0]
        var b = self.ed.paras[p.para].as_bytes()
        var a = p.byte
        var e = p.byte
        while a > 0 and is_word_byte(b[a - 1]):
            a -= 1
        while e < len(b) and is_word_byte(b[e]):
            e += 1
        if a == e:  # (not in a word: the one character after it)
            e = next_grapheme(self.ed.paras[p.para], e) if e < len(b) else e
        self.ed.move_to(Pos(p.para, a), False)
        self.ed.move_to(Pos(p.para, e), True)
        self.at_end = False
        return True

    def select_para(mut self, x: Float64, y: Float64) -> Bool:
        """A triple click: the line of Markdown under it."""
        if not self.on_words(x, y):
            return False
        var p = self.hit(x, y)[0]
        self.ed.move_to(Pos(p.para, 0), False)
        self.ed.move_to(Pos(p.para, self.ed.paras[p.para].byte_length()), True)
        return True

    def wheel(mut self, dy: Float64) -> Bool:
        """The page scrolled by dy px (down: positive); True when it moved."""
        var was = self.scroll
        self.scroll = min(max(self.scroll + dy, 0), max(self.content_h - self.view_h, 0))
        return self.scroll != was

    # ------------------------------------------------ Draw mode: pen marks over the page (the web's ink layer)

    def mark_press(mut self, x: Float64, y: Float64):
        self.wet.clear()
        self.erasing = self.tool == "eraser"
        if self.erasing:
            self.sweep.clear()
            self.sweep_at.clear()
            self.erase_x = x
            self.erase_y = y
            self._erase_at(x, y)
            return
        self.wet.append(x)
        self.wet.append(y)

    def mark_move(mut self, x: Float64, y: Float64):
        if self.erasing:  # (along the way from the last place: a fast drag leaves no gaps)
            var dx = x - self.erase_x
            var dy = y - self.erase_y
            var n = max(Int(sqrt(dx * dx + dy * dy) / 8), 1)
            for q in range(1, n + 1):
                self._erase_at(self.erase_x + dx * Float64(q) / Float64(n), self.erase_y + dy * Float64(q) / Float64(n))
            self.erase_x = x
            self.erase_y = y
        elif len(self.wet) > 0:
            self.wet.append(x)
            self.wet.append(y)

    def marking(self) -> Bool:
        """A mark is being drawn, or erased."""
        return self.erasing or len(self.wet) > 0

    def mark_release(mut self) -> Bool:
        """The mark being drawn becomes a mark of the page (anchored to the word nearest its start), or what the eraser
        took is gone, one undo step; True when the ink changed."""
        if self.erasing:
            self.erasing = False
            if len(self.sweep) == 0:
                return False
            self._ink_step(List[PageMark](), self.sweep.copy(), self.sweep_at.copy())
            self.sweep.clear()
            self.sweep_at.clear()
            return True
        if len(self.wet) < 4:
            self.wet.clear()
            return False
        # (ink-state.js: points from the stroke's own top-left; (dx, dy) puts that corner relative to the box of the first
        # character of the word under the mark)
        var x0 = self.wet[0]
        var y0 = self.wet[1]
        for i in range(0, len(self.wet), 2):
            x0 = min(x0, self.wet[i])
            y0 = min(y0, self.wet[i + 1])
        var pts = List[Float64]()
        for i in range(0, len(self.wet), 2):
            pts.append(Float64(Int((self.wet[i] - x0) * 10 + (0.5 if self.wet[i] >= x0 else -0.5))) / 10)
            pts.append(Float64(Int((self.wet[i + 1] - y0) * 10 + (0.5 if self.wet[i + 1] >= y0 else -0.5))) / 10)
        var anchor = self._nearest_word(self.wet[0], self.wet[1], x0, y0)
        self.ink.text = self.markdown()
        self.ink.add(self.tool, pts^, anchor[0], anchor[1], anchor[2], anchor[3])
        self._ink_step([self.ink.marks[len(self.ink.marks) - 1].copy()], List[PageMark](), List[Int]())
        self.wet.clear()
        return True

    def _erase_at(mut self, x: Float64, y: Float64):
        """The marks with a point within 12 px of (x, y), taken."""
        var i = len(self.ink.marks) - 1
        while i >= 0:
            var o = self.mark_origin(i)
            if o[2]:
                ref pts = self.ink.marks[i].points
                for k in range(0, len(pts), 2):
                    # (the nearest point of the line from the one before: a fast stroke has few points)
                    var bx = o[0] + pts[k] - x
                    var by = o[1] + pts[k + 1] - y
                    var ax = o[0] + pts[max(k - 2, 0)] - x
                    var ay = o[1] + pts[max(k - 2, 0) + 1] - y
                    var lx = bx - ax
                    var ly = by - ay
                    var l2 = lx * lx + ly * ly
                    var t = min(max(-(ax * lx + ay * ly) / l2, 0.0), 1.0) if l2 > 0 else 0.0
                    var dx = ax + lx * t
                    var dy = ay + ly * t
                    if dx * dx + dy * dy < 144:
                        self.sweep.append(self.ink.erase(i))
                        self.sweep_at.append(i)
                        break
            i -= 1

    def mark_origin(mut self, i: Int) -> Tuple[Float64, Float64, Bool]:
        """Where mark i's top left is (layout px, as the last draw laid the page out); False: it is on no word here."""
        var pos = self.ink.marks[i].pos
        if pos < 0 or len(self.tops) == 0:
            return (0.0, 0.0, False)
        var base = 0
        for para in range(min(len(self.tops), len(self.ed.paras))):
            var n = self.ed.paras[para].byte_length()
            if pos <= base + n:
                var byte = self.shown_byte(para, pos - base)
                var v = self.vline_of(Pos(para, byte), False)
                var l = self.laid[para].lines[v]
                var x = self.text_x + (0.0 if self.ink.marks[i].margin else self.width_of(self.laid[para].segs, l.start, byte))
                return (x + self.ink.marks[i].dx, self.tops[para] + l.top + self._char_top(para, v, byte) + self.ink.marks[i].dy, True)
            base += n + 1
        return (0.0, 0.0, False)

    def _char_top(self, para: Int, v: Int, byte: Int) -> Float64:
        """How far under a shown line's top a character's own box begins (its face's ascent above the baseline), which is
        what the web measures a mark's place from."""
        return self.laid[para].lines[v].base - Float64(line_metrics(self._style_at(para, byte)).ascent)

    def _style_at(self, para: Int, byte: Int) -> TextStyle:
        var off = 0
        for ref s in self.laid[para].segs:
            var n = s.text.byte_length()
            if byte >= off and byte < off + n:
                return s.style.copy()
            off += n
        return TextStyle(TEXT_FACE, 400, False, BODY)

    def _nearest_word(self, x: Float64, y: Float64, cx: Float64, cy: Float64) -> Tuple[Int, Int, Float64, Float64]:
        """(start, end) of the word whose box is nearest (x, y), as offsets into the Markdown, and (cx, cy) from the box of
        its first character (its left, its line's top)."""
        var best = (0, 0, 0.0, 0.0)
        var best_d = 1e300
        var base = 0
        for para in range(min(len(self.tops), len(self.ed.paras))):
            if para < len(self.laid):
                for vi in range(len(self.laid[para].lines)):
                    var l = self.laid[para].lines[vi]
                    var top = self.tops[para] + l.top
                    var ly = top + l.height / 2
                    var px = self.text_x
                    var off = l.start
                    for ref sg in self.part(self.laid[para].segs, l.start, l.end):
                        var wx = px
                        var woff = off
                        for wd in sg.text.split(" "):
                            var w = String(wd)
                            var ww = measure(sg.style, w)
                            if w.byte_length() > 0:
                                var at = max(wx, min(x, wx + ww))
                                var d = (x - at) * (x - at) + (y - ly) * (y - ly)
                                if d < best_d:
                                    best_d = d
                                    best = (base + self.text_byte(para, woff), base + self.text_byte(para, woff + w.byte_length()), cx - wx, cy - top - self._char_top(para, vi, woff))
                            wx += ww + measure(sg.style, " ")
                            woff += w.byte_length() + 1
                        px += measure(sg.style, sg.text)
                        off += sg.text.byte_length()
            base += self.ed.paras[para].byte_length() + 1
        return best

    def page_json(mut self, source: String) raises -> String:
        """The page as it is saved when it was read from `source` (review 3): that text with its markdown replaced, when it
        changed, and the marks made here added after the ones it had; every other member (its other ink, keys nobody here
        knows) as it was. A page made here: the web's shape."""
        var md = self.markdown()
        self.ink.follow(md)
        if source == "":
            return self.ink.save('{"version":1,"markdown":' + json_string(md) + ',"ink":{"marks":[],"drawings":[]}}')
        var j = Json.parse(source)
        var out = source
        if j.get(0, "markdown") < 0 or j.text(j.get(0, "markdown")) != md:
            out = patched(out, [Change("markdown", json_string(md))])
        return self.ink.save(out)

    def caret_end(mut self):
        var last = len(self.ed.paras) - 1
        self.ed.move_to(Pos(last, self.ed.paras[last].byte_length()), False)
        self.at_end = False
        self.goal_x = -1

    def insert(mut self, text: String):
        """Text at the caret, over the selection (a newline in it splits the line); the caret ends after it."""
        self.ed.insert(text, now_ms())
        self.at_end = False
        self.goal_x = -1
        self.follow = True
        self.ink_undone.clear()
        self.ink.follow(self.markdown())

    def newline(mut self):
        self.insert("\n")

    def backspace(mut self):
        _ = self.key("Backspace", 0, now_ms())

    def code_segments(self, line: String) -> List[Seg]:
        """A line of a fenced block: its fence in the markup colour, its code in the mono face."""
        var mono = TextStyle(MONO_FACE, 400, False, BODY * 0.9)
        if String(line.strip()).startswith("```"):  # (its ticks quiet, the language after them plain)
            var e = line.find("```").or_else(-1)
            while e < line.byte_length() and line.as_bytes()[e] == 96:
                e += 1
            var body = TextStyle(TEXT_FACE, 400, False, BODY)
            return [Seg(String(line[byte=0:e]), body, PAGE_MARKUP, BODY * 1.65), Seg(String(line[byte=e:]), body, PAGE_INK, BODY * 1.65)]
        return [Seg(line, mono, PAGE_INK, BODY * 1.65)]

    def segments(self, line: String) -> List[Seg]:
        """A Markdown line as styled pieces (headings, list and quote marks, bold, italic, inline code)."""
        var out = List[Seg]()
        var lh = BODY * 1.65
        var b = line.as_bytes()
        var n = len(b)
        var at = 0
        var quote = False
        while True:  # quotes: each > a mark, what follows muted and slanted
            var k = at
            while k < n and k < at + 4 and b[k] == 32:
                k += 1
            if k >= n or b[k] != 62 or k - at > 3:
                break
            quote = True
            var qst = TextStyle(TEXT_FACE, 400, True, BODY)
            if k > at:
                out.append(Seg(String(line[byte=at:k]), qst, PAGE_MUTED, lh))
            out.append(Seg(">", qst, PAGE_MUTED, lh))
            at = k + 1
        # a heading, a list's mark
        var head = at
        while head < n and head < at + 3 and b[head] == 32:
            head += 1
        var hashes = 0
        while head + hashes < n and b[head + hashes] == 35:
            hashes += 1
        var face = String(TEXT_FACE)
        var weight = 400
        var size = BODY
        if hashes > 0 and hashes <= 6 and (head + hashes == n or b[head + hashes] == 32):
            size = BODY * (1.9 if hashes == 1 else (1.4 if hashes == 2 else (1.15 if hashes == 3 else 1.0)))
            lh = size * 1.25 if hashes == 1 else size * 1.65
            face = String(DISPLAY_FACE)
            weight = 700
            var hst = TextStyle(face, weight, quote, size)
            var end = min(head + hashes + 1, n)
            out.append(Seg(String(line[byte=at:end]), hst, PAGE_MUTED if quote else PAGE_MARKUP, lh))
            at = end
        var task = at
        if size == BODY and weight == 400 and not _rule(line, at):
            var k = at
            while k < n and b[k] == 32:
                k += 1
            var e = k
            if k < n and (b[k] == 45 or b[k] == 42 or b[k] == 43):
                e = k + 1
            else:
                while e < n and b[e] >= 48 and b[e] <= 57:
                    e += 1
                e = e + 1 if e > k and e < n and (b[e] == 46 or b[e] == 41) else k
            if e > k and e < n and b[e] == 32:
                var st = TextStyle(TEXT_FACE, 400, quote, BODY)
                if k > at:
                    out.append(Seg(String(line[byte=at:k]), st, PAGE_INK, lh))
                out.append(Seg(String(line[byte=k:e]), st, PAGE_MUTED if quote else PAGE_MARKUP, lh))
                at = e
                if e + 4 < n and b[e + 1] == 91 and (b[e + 2] == 32 or b[e + 2] == 120 or b[e + 2] == 88) and b[e + 3] == 93 and b[e + 4] == 32:  # (a task's box: no link)
                    task = e + 4
        # the words (mojoui.mdinline): marks quiet, links in the accent, addresses quiet, code in the mono face
        var flags = inline_flags(line, max(at, task))
        var k = at
        while k < n:
            var e = k
            while e < n and flags[e] == flags[k]:
                e += 1
            var f = flags[k]
            var color = PAGE_MUTED if quote else (PAGE_MARKUP if (f & URL) != 0 else (PAGE_ACCENT if (f & LINK) != 0 else (PAGE_MARKUP if (f & MARK) != 0 else PAGE_INK)))
            var st = TextStyle(MONO_FACE if (f & CODE) != 0 else face, 700 if (f & BOLD) != 0 else weight, quote or (f & ITALIC) != 0, size * 0.9 if (f & CODE) != 0 else size)
            out.append(Seg(String(line[byte=k:e]), st, color, lh, (f & STRIKE) != 0))
            k = e
        return out^

    def line_box(self, segs: List[Seg]) -> Tuple[Float64, Float64]:
        """(height, baseline from the top) of a line box holding the strut and these pieces."""
        var body = TextStyle(TEXT_FACE, 400, False, BODY)
        var above = _above(body, BODY * 1.65)
        var below = lu(BODY * 1.65) - above
        for ref s in segs:
            var a = _above(s.style, s.lh)
            above = max(above, a)
            below = max(below, lu(s.lh) - a)
        return (lu(above + below), above)

    def draw[P: Painter](mut self, mut p: P, mut bx: Boxes, x0: Float64, y0: Float64, x1: Float64, y1: Float64, k: Float64, emoji: String,
                         tint: UInt32, radius: Float64, mode_draw: Bool = False):
        """The page host filling (x0, y0)–(x1, y1) (its border inside), the desk, toolbar, sheet and text."""
        var w = x1 - x0
        var h = y1 - y0
        var focus = self.focus
        if focus:  # (the web's focus mode: .page-host inset 0, no border or radius, the paper's colour)
            p.rect(x0, y0, w, h, self.focus_fill, 0)
        else:
            draw_bordered(p, x0, y0, w, h, radius, PAGE_DESK, PAGE_LINE)
        bx.add("page.host", x0, y0, w, h)
        var edge = 0.0 if focus else 1.0
        var dx = x0 + edge
        var dy = y0 + edge
        var dw = w - 2 * edge
        var dh = h - 2 * edge
        bx.add("page.desk", dx, dy, dw, dh)
        p.push_clip(dx, dy, dw, dh)
        var stage_w = min(FOCUS_COLUMN if focus else 860.0, dw - 32)
        var sx = dx + 16 + (dw - 32 - stage_w) / 2
        self.text_w = stage_w if focus else stage_w - 220
        var t0 = Int(perf_counter_ns())
        _ = self.lay(self.ed.caret.para)
        # what the window shows is always laid out; the rest as there is time (a 300 KB page took 0.8 s at once)
        var seen_from = self.scroll - TEXT_AT
        var y = 0.0
        self.sync()
        for para in range(len(self.ed.paras)):
            if y + self.laid[para].height > seen_from - 200 and y < seen_from + dh + 300:
                var was = self.laid[para].height
                var h = self.lay(para)
                if h != was and y + was <= seen_from:  # (above the window: what is in it stays)
                    self.scroll += h - was
                    seen_from += h - was
            elif y > seen_from + dh + 300:
                break
            y += self.laid[para].height
        if self.lay_more(t0 + self.lay_ns):
            p.set_again()
        var text_h = self._text_height()
        # the sheet (behind the toolbar); in Draw a hint sits under the toolbar and the sheet moves down by its height
        var sheet_at = 0.0 if focus else 28.0 + 44 + 14 - 16 + (27.0 if self.draw_mode else 0.0)
        var paper_h = max(1080.0, text_h + 96 + 360)
        self.content_h = sheet_at + paper_h + 120
        self.view_h = dh
        self.view_top = dy
        if self.follow:  # (the caret moved: scrolled into view, clear of the toolbar)
            self.follow = False
            var at = self._caret_at()
            var cy = sheet_at + 96 + at[0]
            if cy + at[1] + 5 > self.scroll + dh:  # (CodeMirror's margin)
                self.scroll = cy + at[1] + 5 - dh
            elif cy - 72 < self.scroll:
                self.scroll = cy - 72
        self.scroll = min(max(self.scroll, 0), max(self.content_h - dh, 0))
        var top = dy + 28 - self.scroll
        var paper_y = dy + sheet_at - self.scroll
        var paper_shadow = List[Shadow]()
        paper_shadow.append(Shadow(0, 1, 0, 0, rgba(31, 27, 22, 15)))
        paper_shadow.append(Shadow(0, 18, 40, -18, rgba(60, 40, 10, 89)))
        if not focus:
            draw_lifted(p, sx, paper_y, stage_w, paper_h, 3, paper_shadow, PAGE_PAPER)
        bx.add("page.paper", sx, paper_y, stage_w, paper_h)
        var sheet = 1
        while not focus and Float64(sheet) * 1080 < paper_h:  # (where paper would break)
            var my = paper_y + Float64(sheet) * 1080
            if my > dy - 30 and my < dy + dh:
                var dash = sx
                while dash < sx + stage_w:
                    p.rect(dash, my, min(3.0, sx + stage_w - dash), 1, PAGE_LINE, 0)
                    dash += 6
                var mst = TextStyle(UI_FACE, 500, False, 11)
                mst.letter_spacing = 0.66
                var words = "PAGE " + String(sheet + 1)
                text_normal(p, mst, words, sx + stage_w - 14 - measure(mst, words), my + 5, PAGE_FAINT)
            sheet += 1
        if emoji != "" and not focus:
            draw_emoji_tile(p, emoji, sx + 110, paper_y + 18, 64, 18, 38, mix(tint, 36, PAGE_PAPER))
            bx.add("page.icon", sx + 110, paper_y + 18, 64, 64)
        # the text
        var tx = sx if focus else sx + 110
        var ty = paper_y + FOCUS_TOP
        self.text_x = tx
        self.paper_x = sx
        self.paper_y = paper_y
        self.tops.clear()
        var tw = self.text_w
        var joined = String("")
        for ref l in self.ed.paras:
            joined += l if l.byte_length() <= 2000 else String(l[byte = 0 : safe_start(l, 2000)])
            if joined.byte_length() > 400:
                break
        var name = String(" ".join(String(joined).split()))
        var cps = String("")
        var n = 0
        for c in name.codepoints():
            if n >= 40:
                break
            cps += String(c)
            n += 1
        bx.add("page.editor:" + cps, tx, ty, tw, text_h)
        var sel0 = self.ed.sel_start()
        var sel1 = self.ed.sel_end()
        var selected = self.ed.has_selection() and self.preedit == "" and not self.draw_mode
        var caret = self.ed.caret
        var pre_at = caret.byte if self.preedit != "" else -1
        var at_y = ty
        for para in range(len(self.ed.paras)):
            self.tops.append(at_y)
            at_y += self.laid[para].height
        for i in range(len(self.ink.marks)):  # (the highlighter under the words: the web multiplies it over them)
            if self.ink.marks[i].tool == "highlight" and not focus:
                self._draw_mark(p, i)
        for para in range(len(self.ed.paras)):
            var ph = self.laid[para].height
            if ty + ph < dy - 8 or ty > dy + dh + 8 or self.laid[para].width != self.text_w:  # (out of view)
                ty += ph
                continue
            var caret_byte = caret.byte + self.preedit.byte_length()
            var caret_v = self.vline_of(Pos(para, caret_byte), self.at_end) if caret.para == para else -1
            for v in range(len(self.laid[para].lines)):
                var l = self.laid[para].lines[v]
                var ly = ty + l.top
                var base = ly + l.base
                if ly + l.height < dy - 8:  # (a long paragraph: only its lines in view)
                    continue
                if ly > dy + dh + 8:
                    break
                ref segs = self.laid[para].segs
                if selected and para >= sel0.para and para <= sel1.para:
                    var from_ = sel0.byte if para == sel0.para else 0
                    var to = sel1.byte if para == sel1.para else self.laid[para].text.byte_length() + 1
                    if from_ <= l.end and to >= l.start and (from_ < l.end or to > l.end or l.start == l.end):
                        var x0_ = tx + (self.width_of(segs, l.start, from_) if from_ > l.start else 0.0)
                        var x1_ = tx + tw if to > l.end else tx + self.width_of(segs, l.start, to)
                        if x1_ > x0_:
                            p.rect(x0_, ly, x1_ - x0_, l.height, PAGE_SELECTION, 0)
                var x = tx
                for ref s in self.part_in(segs, self.laid[para].starts, l.start, l.end):
                    p.run(s.style, s.text, x, base, s.color, ALIGN_LEFT)
                    var sw = measure(s.style, s.text)
                    if s.strike:
                        p.rect(x, base - s.style.size * 0.26, sw, 1, s.color, 0)
                    x += sw
                if pre_at >= 0 and caret.para == para:  # (the composition, underlined as input methods show it)
                    var a = max(pre_at, l.start)
                    var e = min(pre_at + self.preedit.byte_length(), l.end)
                    if e > a:
                        var pre_x0 = tx + self.width_of(segs, l.start, a)
                        p.rect(pre_x0, base + 2, tx + self.width_of(segs, l.start, e) - pre_x0, 1.5, PAGE_INK, 0)
                if v == caret_v and self.show_caret and not self.draw_mode:
                    var caret_x = tx + self.width_of(segs, l.start, caret_byte)
                    var cx = (caret_x - 0.59) if caret_x > tx else tx - 0.59
                    var ct = ly + 4
                    var ch = 20.0
                    if l.height > 33:  # (a heading's line: as tall as its own words)
                        var m = line_metrics(self._style_at(para, min(caret_byte, max(l.end - 1, l.start))))
                        ct = ly + l.base - Float64(m.ascent)
                        ch = Float64(m.ascent + m.descent)
                    p.rect(cx, ct, 2, ch, PAGE_INK, 0)
                    self.caret_rect = (cx, ct, 2.0, ch)
            ty += ph
        # the marks, over the words
        for i in range(len(self.ink.marks)):
            if self.ink.marks[i].tool != "highlight" and not focus:
                self._draw_mark(p, i)
        if len(self.wet) >= 4 and not focus:
            var rel = List[Float64]()
            for i in range(0, len(self.wet), 2):
                rel.append(self.wet[i] - self.wet[0])
                rel.append(self.wet[i + 1] - self.wet[1])
            var look = tool_look(self.tool)
            if self.tool == "highlight":
                _smooth(p, self.wet[0], self.wet[1], rel, look[1], look[0])
            else:
                _polyline(p, self.wet[0], self.wet[1], rel, look[1], look[0])
        # the toolbar, sticky at the desk's top
        if not focus:
            self._toolbar(p, bx, sx, max(top, dy), stage_w, mode_draw or self.draw_mode)
        if self.draw_mode and not focus:
            var hst = TextStyle(UI_FACE, 400, False, 12.5)
            var words = String("Drawing. Press Esc or Write to type again.")
            var hw = measure(hst, words) + 28
            var hx = sx + (stage_w - hw) / 2
            var hy = max(top, dy) + 44 + 8
            p.rect(hx, hy, hw, 27, PAGE_INK, 13.5)
            text_normal(p, hst, words, hx + 14, hy + 6, PAGE_PAPER)
            bx.add("page.draw-hint", hx, hy, hw, 27)
        p.pop_clip()

    def _draw_mark[P: Painter](mut self, mut p: P, i: Int):
        var o = self.mark_origin(i)
        if not o[2]:
            return
        var look = tool_look(self.ink.marks[i].tool)
        if self.ink.marks[i].tool == "highlight":
            _smooth(p, o[0], o[1], self.ink.marks[i].points, look[1], look[0])
        else:
            _polyline(p, o[0], o[1], self.ink.marks[i].points, look[1], look[0])

    def _text_height(mut self) -> Float64:
        self.sync()
        var h = 0.0
        for ref l in self.laid:
            h += l.height
        return h

    def _caret_at(mut self) -> Tuple[Float64, Float64]:
        """The caret's shown line: its top under the text's, and its height."""
        var y = 0.0
        self.sync()
        for para in range(self.ed.caret.para):
            y += self.laid[para].height
        var v = self.vline_of(Pos(self.ed.caret.para, self.ed.caret.byte + self.preedit.byte_length()), self.at_end)
        var l = self.laid[self.ed.caret.para].lines[v]
        return (y + l.top, l.height)

    def _toolbar[P: Painter](self, mut p: P, mut bx: Boxes, sx: Float64, y: Float64, stage_w: Float64, mode_draw: Bool):
        var st = TextStyle(UI_FACE, 500, False, 13)
        var groups = List[List[String]]()
        groups.append(["Write", "Draw"])
        groups.append(["Pen", "Red", "Highlighter", "Eraser"])
        groups.append(["Rectangle", "Ellipse", "Text"])
        var swatch: List[UInt32] = [hexc("#1d3f9e"), hexc("#d23b26"), hexc("#ffd400")]
        var tools: List[String] = ["pen", "red", "highlight", "eraser"]
        var group_names: List[String] = ["page.group:Mode", "page.group:Ink", "page.group:Shapes and text"]
        # widths first (max-content), then centred
        var widths = List[List[Float64]]()
        var total = 16.0
        for g in range(3):
            var ws = List[Float64]()
            for bi in range(len(groups[g])):
                var bw = 22 + measure(st, groups[g][bi]) + (16.0 if g == 1 and bi < 3 else 0.0)
                ws.append(bw)
                total += bw + (4.0 if bi > 0 else 0.0)
            widths.append(ws^)
        total += 14 * 3  # (the web's toolbar has a fourth, empty item: one more 14 px gap after the shapes, measured)
        var x = sx + (stage_w - total) / 2
        draw_lifted(p, x, y, total, 44, 12, _shadow2(), PAGE_PAPER)
        bx.add("page.tools", x, y, total, 44)
        var bxp = x + 8
        for g in range(3):
            var gx = bxp
            for bi in range(len(groups[g])):
                if bi > 0:
                    bxp += 4
                var bw = widths[g][bi]
                var on = (g == 0 and ((bi == 0) != mode_draw)) or (g == 1 and mode_draw and tools[bi] == self.tool)
                draw_bordered(p, bxp, y + 6, bw, 32, 8, PAGE_INK if on else PAGE_PAPER, PAGE_INK if on else PAGE_LINE)
                var lx = bxp + 11
                if g == 1 and bi < 3:
                    p.circle(lx + 5, y + 6 + 16, 5, swatch[bi])
                    lx += 16
                text_normal(p, st, groups[g][bi], lx, y + 6 + 8.5, PAGE_PAPER if on else PAGE_INK)
                bx.add("page.tool:" + groups[g][bi], bxp, y + 6, bw, 32)
                bxp += bw
            bx.add(group_names[g], gx, y + 6, bxp - gx, 32)
            bxp += 14


def _rule(line: String, at: Int) -> Bool:
    """A thematic break (---, * * *, ___), which isn't a list's mark."""
    var b = line.as_bytes()
    var ch = 0
    var n = 0
    for i in range(at, len(b)):
        var c = Int(b[i])
        if c == 32 or c == 9:
            continue
        if (c != 45 and c != 42 and c != 95) or (ch != 0 and c != ch):
            return False
        ch = c
        n += 1
    return n >= 3


def _may_break(before: Int, x: Int, y: Int) -> Bool:
    """A line may end between characters x and y (before: the one before x): after a space, where Chrome breaks printable
    ASCII, and between ideographs and kana (not before their closing marks)."""
    if x == 32 or x == 9:
        return True
    if y == 32 or y == 9:
        return False
    if x < 128 and y < 128:
        return browser_breaks(before, x, y)
    if x == 0x2014 or x == 0x2013 or x == 0x200B:  # (after a dash)
        return y != 0x2014
    if y == 0x2014:  # (an em dash may start a line)
        return True
    if y == 0x3001 or y == 0x3002 or y == 0x300D or y == 0x300F or y == 0xFF09 or y == 0xFF0C or y == 0xFF1A or y == 0xFF01 or y == 0xFF1F or y == 0x30FC or y == 0x3063 or y == 0x30C3:
        return False
    if x == 0x300C or x == 0x300E or x == 0xFF08:
        return False
    return _ideograph(x) or _ideograph(y)


def _ideograph(c: Int) -> Bool:
    return (0x2E80 <= c <= 0x9FFF) or (0xAC00 <= c <= 0xD7A3) or (0xF900 <= c <= 0xFAFF) or (0xFF00 <= c <= 0xFFEF) or (0x1F300 <= c <= 0x1FAFF) or (0x20000 <= c <= 0x3FFFF)


def _shadow2() -> List[Shadow]:
    var s = List[Shadow]()
    s.append(Shadow(0, 6, 18, 0, rgba(20, 16, 10, 26)))
    s.append(Shadow(0, 0, 0, 1, rgba(20, 16, 10, 14)))
    return s^


def _above(st: TextStyle, lh: Float64) -> Float64:
    """How far above its baseline an inline box of this style and line-height reaches (half-leading floored + ascent)."""
    var m = line_metrics(st)
    var half = (lu(lh) - Float64(m.ascent + m.descent)) / 2
    var hf = Float64(Int(half)) if half >= 0 else -Float64(Int(-half + 0.999999))
    return hf + Float64(m.ascent)


def _polyline[P: Painter](mut p: P, x0: Float64, y0: Float64, pts: List[Float64], width: Float64, color: UInt32):
    """A stroke through points (relative to (x0, y0)) with round caps and joins."""
    for i in range(0, len(pts) - 2, 2):
        p.line(x0 + pts[i], y0 + pts[i + 1], x0 + pts[i + 2], y0 + pts[i + 3], width, color)
    for i in range(0, len(pts), 2):
        p.circle(x0 + pts[i], y0 + pts[i + 1], width / 2, color)


def tool_look(tool: String) -> Tuple[UInt32, Float64]:
    """A pen's colour and width (strokes.js TOOLS)."""
    if tool == "red":
        return (hexc("#d23b26"), 2.6)
    if tool == "highlight":
        return (with_alpha(hexc("#ffd400"), 0.38), 16.0)
    return (hexc("#1d3f9e"), 2.4)


def _smooth[P: Painter](mut p: P, x0: Float64, y0: Float64, pts: List[Float64], width: Float64, color: UInt32):
    """A translucent stroke: one op, so it doesn't darken where it crosses itself."""
    var abs_pts = List[Float64](capacity=len(pts))
    for i in range(0, len(pts) - 1, 2):
        abs_pts.append(x0 + pts[i])
        abs_pts.append(y0 + pts[i + 1])
    p.polygon(stroke_outline(abs_pts, width), color)

