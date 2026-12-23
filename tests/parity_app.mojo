# Comprehensive web parity & benchmark app: exercises ALL 30+ mojoui node kinds, modifiers,
# security edge cases (escaping, web_url, frame_sandbox, widget_tag, bad JSON), patches,
# partial rebuilds, and a realistic 160+ node interactive screen.
from mojoui.app import App, Event
from mojoui.view import (
    View, Node, VStack, HStack, Text, Button, TextField, Toggle, Dropdown, Slider, ProgressBar, Card,
    Divider, Spacer, Scroll, Image, Segmented, Radio, TextArea, Alert, Tabs, NavBar, DatePicker,
    Icon, Grid, LazyList, Canvas, Board, Overlay,
    TITLE, HEADLINE, CAPTION, FIELD_SECRET,
    TONE_WARN, TONE_GOOD, TONE_STRONG, TONE_ACCENT,
    CARD, CARD_WARN, CARD_GOOD,
    PLAIN, PROMINENT, DESTRUCTIVE, SUBTLE, ICON_ONLY, TOOL, TOOL_ON, ICON_ON, TOOL_INLINE, TOOL_INLINE_ON, TOKEN, TOKEN_LIT,
    START, CENTER, END, STRETCH, BETWEEN, BASELINE,
    BUTTON, BUTTON_DISABLED, VSTACK, FIELD, TOGGLE, GRID, BOARD, OVERLAY, DIALOG, TOAST, POPOVER, CLIPBOARD, TABLE, ROUTE, DRAG, DROP, EMBED, PARAGRAPH, WEBCOMP, MENUBAR, MENU, ITEM,
    _container,
)

comptime MSG_INC = 1
comptime MSG_PATCH_TEXT = 2
comptime MSG_ADD_ITEM = 3
comptime MSG_ALERT = 4
comptime MSG_BENCH_SCREEN = 5
comptime MSG_BTN_CLICK = 6
comptime MSG_BG_REBUILD = 7


def _leaf(var n: Node) -> View:
    var ns = List[Node]()
    ns.append(n^)
    return View(ns^)


struct Main(App):
    var count: Int
    var mode: Int  # 0 = all-30-kinds parity screen, 1 = realistic 160+ node bench screen, 2 = partial-rebuild screen
    var items: Int
    var show_alert: Bool
    var clicks: Int

    def __init__(out self):
        self.count = 0
        self.mode = 0
        self.items = 3
        self.show_alert = False
        self.clicks = 0

    def title(self) -> String:
        return "ParityApp"

    def row(self, list_id: Int, index: Int) -> String:
        return "Row #" + String(index) + " <a&b> \"q\""

    def update(mut self, e: Event):
        if e.message == MSG_INC:
            self.count += 1
        elif e.message == MSG_PATCH_TEXT:
            self.count += 10
        elif e.message == MSG_ADD_ITEM:
            self.mode = 2
            self.items += 1
        elif e.message == MSG_ALERT:
            self.show_alert = not self.show_alert
        elif e.message == MSG_BENCH_SCREEN:
            self.mode = 1
        elif e.message == MSG_BTN_CLICK:
            self.clicks += 1
        elif e.message == MSG_BG_REBUILD:
            self.count += 100

    def _view_bench(self) -> View:
        var root = List[View]()
        # Toolbar: 12 icon tool buttons + field + dropdown
        var tb = List[View]()
        for k in range(12):
            tb.append(Button("Act " + String(k), 10 + k, TOOL, icon="play").tag("btn-" + String(k)).tooltip("Action " + String(k)))
        tb.append(TextField("search query", placeholder="Filter...", on_change=50).width(200))
        tb.append(Dropdown(["All", "Active", "Done", "Archived"], 1, on_select=51))
        root.append(HStack(tb, spacing=4).padding(4, 8))

        # 4-col x 30-row dense Table with Paragraph + Button cells (~160+ nodes total)
        var tcells = List[View]()
        for c in range(4):
            tcells.append(Text("Col " + String(c), style=CAPTION))
        for r in range(30):
            tcells.append(Text("Episode run #" + String(r)))
            var pn = Node(PARAGRAPH, "Pick gripper", options=["", "", "", "Pick ", "b", "", "", "gripper", "c", "", "", "z=" + String(r)])
            tcells.append(_leaf(pn^))
            tcells.append(Text(String(12 + r) + ".5 ms").tone(TONE_GOOD))
            tcells.append(Button("Open", 100 + r, SUBTLE).tag("row-" + String(r)))
        var sel = String("")
        for r in range(30):
            sel += "1" if (r % 6 == 1 or r % 6 == 4) else "0"
        root.append(_container(Node(TABLE, sel, style=1, value=4, hint="LLRR", options=["160", "W", "90", "90"]), tcells))

        # Side controls: 10 toggles + 10 sliders + 1 canvas
        var side = List[View]()
        for k in range(10):
            side.append(Toggle("Flag " + String(k), k % 2 == 1, on_toggle=200 + k))
            side.append(Slider(50, on_change=220 + k))
        side.append(Canvas(1, 3).width(400).height(200))
        root.append(Card(side, spacing=6).padding(12, 12))
        return VStack(root, spacing=8).fill().grow()

    def _view_partial(self) -> View:
        var rows = List[View]()
        rows.append(Text("Count: " + String(self.count) + " Clicks: " + String(self.clicks)))
        for k in range(self.items):
            rows.append(Text("Item " + String(k)))
        rows.append(Button("Add", MSG_ADD_ITEM, PROMINENT).tag("add-btn"))
        rows.append(Button("Action", MSG_BTN_CLICK, SUBTLE).tag("target-btn"))
        return VStack(rows, spacing=6).fill()

    def view(self) -> View:
        if self.mode == 1:
            return self._view_bench()
        if self.mode == 2:
            return self._view_partial()

        var kids = List[View]()
        # 1. TEXT variants + XSS/HTML escaping + U+001F control byte + layout modifiers
        kids.append(Text("Title <script>&\"'" + chr(31) + "ok", style=TITLE).tone(TONE_WARN).tag("t-title").tooltip("Tip <\"&>").arrive())
        kids.append(Text("Head " + String(self.count), style=HEADLINE).tone(TONE_GOOD).padding(4, 8).min_width(80).max_width(400))
        kids.append(Text("Cap", style=CAPTION).tone(TONE_STRONG).hidden())
        kids.append(Text("Accent").tone(TONE_ACCENT).width(120).height(30))

        # 2. PARAGRAPH (normal + lead + link + refused javascript: link)
        kids.append(_leaf(Node(PARAGRAPH, "plain", msg=1, options=[
            "", "", "", "Plain & <text> ",
            "bi", "accent", "", "BoldItalic",
            "cl", "mono", "https://example.com/a?x=1&y=2", "GoodLink",
            "l", "", "javascript:alert(1)", "BadLink",
        ])))
        kids.append(_leaf(Node(PARAGRAPH, "lead", value=1, msg=0, options=[
            "b", "k", "", "Key",
            "l", "", "https://example.com/", "External",
            "l", "", "data:text/html,hi", "RefusedNoMsg",
        ])))

        # 3. BUTTON variants (all styles, disabled, icon-only w/ & w/o tip, FileSaver, FilePicker)
        kids.append(Button("Plain", MSG_INC, PLAIN).tag("btn-plain").align(START))
        kids.append(Button("Prom", MSG_INC, PROMINENT).label("Prom Label"))
        kids.append(Button("Destr", MSG_INC, DESTRUCTIVE).disabled())
        kids.append(Button("Subtle", MSG_INC, SUBTLE, icon="star"))
        kids.append(Button("Del", MSG_INC, ICON_ONLY, icon="trash"))
        kids.append(Button("Del2", MSG_INC, ICON_ON, icon="trash").tooltip("Delete Tip"))
        kids.append(Button("Play", MSG_INC, TOOL, icon="play"))
        kids.append(Button("Pause", MSG_INC, TOOL_ON, icon="pause"))
        kids.append(Button("Inl", MSG_INC, TOOL_INLINE, icon="check"))
        kids.append(Button("InlOn", MSG_INC, TOOL_INLINE_ON, icon="check"))
        kids.append(Button("Tok", MSG_INC, TOKEN))
        kids.append(Button("TokLit", MSG_INC, TOKEN_LIT))
        kids.append(_leaf(Node(BUTTON, "Save File", msg=1, msg2=2, hint="save", style=SUBTLE, options=["out.txt", "save", "text/plain"])))
        kids.append(_leaf(Node(BUTTON, "Pick File", msg=1, msg2=2, hint="upload", style=ICON_ONLY, options=[".csv,.json"])).label("Upload CSV"))

        # 4. FIELD variants (normal with U+001F, secret, focused, echo, cancel)
        kids.append(TextField("val\"&<" + chr(31) + "end", placeholder="hint<\"", on_change=1, on_submit=2, on_cancel=3).label("Name Field").width(220))
        kids.append(_leaf(Node(FIELD, "pw", style=FIELD_SECRET, value=1, hint="secret", msg=1, msg2=2, size=3)))
        kids.append(_leaf(Node(FIELD, "ed", value=3, hint="echo", msg=1, msg2=2)))

        # 5. TOGGLE (switch & checkbox)
        kids.append(Toggle("Dark", True, on_toggle=1).label("Dark switch"))
        kids.append(_leaf(Node(TOGGLE, "Agree", style=1, value=0, msg=1)))

        # 6. DROPDOWN, SLIDER, PROGRESS, DATE, TEXTAREA
        kids.append(Dropdown(["One", "Two & <3>"], 1, on_select=1).label("Pick one").fill())
        kids.append(Slider(42, on_change=1).label("Volume").grow())
        kids.append(ProgressBar(75).label("Loading"))
        kids.append(DatePicker("2026-12-22", on_change=1).label("When"))
        kids.append(TextArea("line1\n<line2>", placeholder="notes", on_change=1, height=96).label("Notes"))

        # 7. IMAGE (plain & tappable)
        var px = List[UInt32](length=4, fill=0xFF00FF00)
        kids.append(Image(px, 2, 2).label("Logo img"))
        kids.append(Image(px, 2, 2, on_tap=1).tooltip("Tap pic"))

        # 8. SEGMENTED, TABS, RADIO
        kids.append(Segmented(["A", "B"], 1, on_select=1).label("Seg"))
        kids.append(Tabs(["Tab1", "Tab2"], 0, on_select=1).label("Tabs"))
        kids.append(Radio(["R1", "R2"], 1, on_select=1).label("Radio"))

        # 9. NAVBAR, ICON, DIVIDER, SPACER
        kids.append(NavBar("Nav <Title>", on_back=1))
        kids.append(NavBar("NoBack"))
        kids.append(Icon("star", size=18))
        kids.append(Divider())
        kids.append(Divider(vertical=True))
        kids.append(Spacer())

        # 10. GRID (equal, fitted, fractional, hint="E")
        var g1 = List[View]()
        g1.append(Text("A"))
        g1.append(Text("100"))
        g1.append(Text("B"))
        g1.append(Text("200"))
        kids.append(_container(Node(GRID, "", value=2, spacing=8, hint="E"), g1))
        var g2 = List[View]()
        g2.append(Text("K"))
        g2.append(Text("V"))
        kids.append(_container(Node(GRID, "", value=2, style=1, spacing=4), g2))
        var g3 = List[View]()
        g3.append(Text("L"))
        g3.append(Text("R"))
        kids.append(_container(Node(GRID, "", value=2, spacing=6, options=["52", "48"]), g3))

        # 11. LAZYLIST
        kids.append(LazyList(10, 1, on_tap=1, height=160, row_height=32))

        # 12. BOARD (free + zoom + tones)
        var bkids = List[View]()
        bkids.append(Text("Card1").tag("c1").at(10, 20).width(150).height(80))
        bkids.append(Text("Card2").tag("c2").at(200, 30).width(140).height(90))
        kids.append(_container(Node(BOARD, "clips free z=125", spacing=800, size=600, value=1, hint="hold", options=["1", "2"]), bkids))

        # 13. TABLE (dense + compact + wrap + max-width + snug + tick + selected)
        var tcells = List[View]()
        tcells.append(Text("Tick"))
        tcells.append(Text("Name"))
        tcells.append(Text("Val"))
        tcells.append(Text("x"))
        tcells.append(Text("Alpha"))
        tcells.append(Text("42"))
        tcells.append(Text("o"))
        tcells.append(Text("Beta"))
        tcells.append(Text("99"))
        kids.append(_container(Node(TABLE, "10", style=2, value=3, hint="LLR", options=["T28", "W", "80S"]), tcells))

        # 14. ROUTE, DRAG, DROP, CLIPBOARD
        kids.append(_leaf(Node(ROUTE, "/items/42", msg=1)))
        kids.append(_leaf(Node(ROUTE, "", msg=1)))
        var dk = List[View]()
        dk.append(Text("DragMe"))
        kids.append(_container(Node(DRAG, '{"id":1}'), dk))
        var drk = List[View]()
        drk.append(Text("DropHere"))
        kids.append(_container(Node(DROP, "", msg=1, msg2=2), drk))
        kids.append(_leaf(Node(CLIPBOARD, "copied <text>", value=3)))

        # 15. EMBED security edge cases
        var e0 = List[View]()
        e0.append(Text("Standin0"))
        kids.append(_container(Node(EMBED, "https://example.com", value=0, size=300), e0))
        var e1 = List[View]()
        e1.append(Text("StandinBad"))
        kids.append(_container(Node(EMBED, "javascript:alert(1)", value=1, size=300), e1))
        var e2 = List[View]()
        e2.append(Text("StandinSame"))
        kids.append(_container(Node(EMBED, "http://localhost:5001/page", value=1, size=0, options=["allow-popups allow-same-origin", "clipboard-read fullscreen"]), e2).label("Frame Same"))
        var e3 = List[View]()
        e3.append(Text("StandinCross"))
        kids.append(_container(Node(EMBED, "https://other.example.org/app", value=1, size=480, options=["allow-same-origin allow-downloads", "clipboard-write"]), e3))
        var e4 = List[View]()
        e4.append(Text("StandinWeird"))
        kids.append(_container(Node(EMBED, "http://127.1:5001/x", value=1, size=200, options=["allow-same-origin"]), e4))

        # 16. WEBCOMP security edge cases
        kids.append(_leaf(Node(WEBCOMP, '{"a":1,"s":"<x>"}', hint="mx-counter", value=7, msg=1)).label("Counter Widget"))
        kids.append(_leaf(Node(WEBCOMP, '{"a":1}', hint="font-face", value=8, msg=1)))
        kids.append(_leaf(Node(WEBCOMP, "not-json", hint="mx-bad", value=9, msg=1)))
        kids.append(_leaf(Node(WEBCOMP, "[1,2]", hint="mx-arr", value=10, msg=1)))

        # 17. DIALOG, TOAST, POPOVER (normal + Spotlight)
        var dlg_k = List[View]()
        dlg_k.append(Text("Inside dialog"))
        kids.append(_container(Node(DIALOG, "Dlg <Title>", msg2=1), dlg_k).width(420))
        kids.append(_leaf(Node(TOAST, "Saved!", options=["Undo"], msg=1, msg2=2, size=5)))
        var sp_k = List[View]()
        sp_k.append(Text("Spot body"))
        kids.append(_container(Node(POPOVER, "t-title", style=1, hint="Spot Title", options=["lit:t-title", "wire:a->b"]), sp_k))
        var pop_k = List[View]()
        pop_k.append(Text("Pop body"))
        kids.append(_container(Node(POPOVER, "btn-plain", style=0, hint="Pop Head"), pop_k).at(10, 20))

        # 18. MENUBAR, MENU (normal & context), ITEM (sep, label, submenu, checked/danger/disabled/shortcut)
        var sub_k = List[View]()
        sub_k.append(_leaf(Node(ITEM, "SubChild", msg=1, options=["Ctrl+K"], value=1 | 4)))
        var m_k = List[View]()
        m_k.append(_leaf(Node(ITEM, "", style=1)))
        m_k.append(_leaf(Node(ITEM, "Section", style=2)))
        m_k.append(_container(Node(ITEM, "More", hint="star"), sub_k))
        m_k.append(_leaf(Node(ITEM, "Disabled", msg=1, value=2)))
        var mb_k = List[View]()
        mb_k.append(_container(Node(MENU, "File"), m_k))
        var ctx_k = List[View]()
        ctx_k.append(_leaf(Node(ITEM, "CtxAct", msg=1, hint="copy")))
        mb_k.append(_container(Node(MENU, "btn-plain", style=1), ctx_k).at(5, 6))
        kids.append(_container(Node(MENUBAR, ""), mb_k))

        # 19. OVERLAY (base, island, cover, band)
        var ov_k = List[View]()
        ov_k.append(Text("Base"))
        ov_k.append(Text("Corner").at(END, END))
        ov_k.append(Text("Cover").at(CENTER, START).fill().grow())
        ov_k.append(Text("Band").at(STRETCH, END))
        kids.append(_container(Node(OVERLAY, ""), ov_k))

        # 20. CANVAS variants
        kids.append(Canvas(1, 5, on_frame=1, keys=True, hover=True, scroll_pans=True).cursor("pointer").tooltip("Chart tip"))
        kids.append(Canvas(2, 1, taps=True).passthrough().width(200).height(100))

        # 21. SCROLL inside HSTACK (contain:size + spans_scroll) + CARD variants
        var sc_inner = List[View]()
        sc_inner.append(Text("Scrolled"))
        var hs_k = List[View]()
        hs_k.append(Scroll(_container(Node(VSTACK, "", style=CARD_WARN, spacing=4), sc_inner), height=0, pinned=True, keep="k1").grow())
        var good_k = List[View]()
        good_k.append(Text("Good"))
        hs_k.append(_container(Node(VSTACK, "", style=CARD_GOOD, spacing=4), good_k).align(BASELINE).justify(BETWEEN))
        kids.append(HStack(hs_k, spacing=8))

        # 22. Control buttons for mode switching (alert, partial, 163-node bench)
        kids.append(Button("ToggleAlert", MSG_ALERT, SUBTLE).tag("btn-alert"))
        kids.append(Button("GoPartial", MSG_ADD_ITEM, SUBTLE).tag("btn-partial"))
        kids.append(Button("GoBench", MSG_BENCH_SCREEN, SUBTLE).tag("btn-bench"))

        # 23. ALERT
        if self.show_alert:
            kids.append(Alert("Sure?", "Delete <all>?", ["Cancel", "Delete"], on_choose=1))

        return VStack(kids, spacing=6).fill().grow()
