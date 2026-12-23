# Web host, Mojo side: the app runs inside the Python web server (FastHTML).
# Python calls three functions per app (see hosts/web_main.mojo): start a
# session, get the screen as JSON, and send an event (getting back what changed).
# The HTML is made in Python by mojoui/hosts/web.py.

from mojoui.look import look_web_css
from mojoui.boardlook import board_web_css
from std.memory import Pointer
from std.memory.alloc import alloc, Layout

from mojoui.view import View, BUTTON, BUTTON_DISABLED, DROPDOWN, IMAGE, SEGMENTED, RADIO, TABS, ALERT, LAZYLIST, CANVAS, PARAGRAPH
from mojoui.paragraph import link_href
from mojoui.a11y import explicit_name
from mojoui.diff import Diff, SET_SIZE, placed
from mojoui.view import BOARD
from mojoui.freeboard import is_free
from mojoui.app import App, Event, Runtime, budget_from_env
from mojoui.webcomponent import commands_json, assets_json
from mojoui.canvas import Surface
from mojoui.theme import Palette, hex_of, palette_css, tokens_css, theme_tokens
from mojoui.clock import now_ns
from mojoui.uijobs import wake_pipe
from mojoui.wake import fx_wake_pipe, fx_wake_take_json
from mojoui.hosts.web_html import (
    web_set_icons, render_root_bundle, render_node_html, render_rows_div_html,
    render_partial_bundle, render_patches_bundle, check_partial_json,
    node_meta_json, find_rebuilt_button, find_route_node,
)
from mojoui.pygil import python_hosted, gil_release, gil_restore
from mojoui.geometry import register_rects, SLOT_RECT_HOST
from mojoui.json import Json, J_ARRAY, J_OBJECT, json_string
from mojoui.shared import put_shared, ensure_shared, serial
from std.ffi import c_int


def json_str(s: String) -> String:
    """A JSON string literal."""
    var out = String('"')
    for c in s.codepoint_slices():
        if c == '"':
            out += '\\"'
        elif c == "\\":
            out += "\\\\"
        elif c == "\n":
            out += "\\n"
        elif c == "\r":
            out += "\\r"
        elif c == "\t":
            out += "\\t"
        elif c.byte_length() == 1 and Int(c.as_bytes()[0]) < 0x20:  # other control characters
            var b = Int(c.as_bytes()[0])
            out += "\\u00" + String("0123456789abcdef"[byte = b // 16]) + String("0123456789abcdef"[byte = b % 16])
        else:
            out += c
    return out + '"'


def view_to_json(v: View) -> String:
    var out = String("[")
    for i in range(len(v.nodes)):
        ref n = v.nodes[i]
        if i > 0:
            out += ","
        out += '{"kind":' + String(n.kind) + ',"text":' + json_str(n.text) + ',"msg":' + String(n.msg)
        out += ',"style":' + String(n.style) + ',"spacing":' + String(n.spacing) + ',"value":' + String(n.value)
        out += ',"hint":' + json_str(n.hint) + ',"msg2":' + String(n.msg2) + ',"size":' + String(n.size)
        out += ',"pad_v":' + String(n.pad_v) + ',"pad_h":' + String(n.pad_h) + ',"w":' + String(n.w) + ',"h":' + String(n.h)
        out += ',"min_w":' + String(n.min_w) + ',"max_w":' + String(n.max_w) + ',"grows":' + ("true" if n.grows else "false")
        out += ',"fills":' + ("true" if n.fills else "false") + ',"align_items":' + String(n.align_items)
        out += ',"justify_items":' + String(n.justify_items) + ',"name":' + json_str(n.name) + ',"tip":' + json_str(n.tip) + ',"a11y_name":' + json_str(explicit_name(n)) + (',"cursor":' + json_str(n.cursor) if n.cursor != "" else "")
        out += ',"width_from_parent":' + ("true" if n.width_from_parent else "false") + ',"height_from_parent":' + ("true" if n.height_from_parent else "false")
        out += ',"x":' + String(n.x) + ',"y":' + String(n.y) + (',"arrive":true' if n.arrives else "") + (',"hidden":true' if n.hidden else "")
        out += ',"options":['
        for j in range(len(n.options)):
            if j > 0:
                out += ","
            out += json_str(n.options[j])
        out += '],"children":['
        for j in range(len(n.children)):
            if j > 0:
                out += ","
            out += String(n.children[j])
        out += "]}"
    return out + "]"


def _mark_inside(v: View, i: Int, mut marks: List[Bool]):
    marks[i] = True
    for c in v.nodes[i].children:
        _mark_inside(v, c, marks)


def in_free_cards(v: View) -> List[Bool]:
    """Which nodes are a free canvas's card or inside one (mojoui.freeboard)."""
    var out = List[Bool](length=len(v.nodes), fill=False)
    for n in v.nodes:
        if n.kind == BOARD and is_free(n.text):
            for c in n.children:
                _mark_inside(v, c, out)
    return out^


def sizes_only(d: Diff, shown: View) -> Bool:
    """A partial rebuild that keeps every node where it was (nothing came, went or moved between stacks) and whose sizes
    are all a Board's cards' or, on a free canvas, anything's inside a card (a live resize also sizes the card's canvas, its
    grid: mojoui.freeboard): the web takes it as patches, so a card being dragged isn't swapped out under the pointer (a
    whole new screen would restart its canvases every frame and lose the drag's pointer capture)."""
    if not d.partial or len(d.resync) > 0 or len(d.kept) != len(shown.nodes):
        return False
    for j in range(len(d.kept)):
        if d.kept[j] != j:
            return False
    var on_board = placed(shown)
    var inside = in_free_cards(shown)
    for p in d.patches:
        if p.op == SET_SIZE and not on_board[p.node] and not inside[p.node]:
            return False
    return True


def diff_to_json(d: Diff, shown: View, morph: Int = 0) -> String:
    """What changed, for web.py; `morph` (ms, App.transition): the page swaps it inside a view transition (mojoui.transition)."""
    var m = String(',"morph":') + String(morph) if morph > 0 else String("")
    if d.rebuild and not sizes_only(d, shown):
        if d.partial:
            var out = String('{"rebuild":true,"partial":true') + m + String(',"kept":[')
            for i in range(len(d.kept)):
                if i > 0:
                    out += ","
                out += String(d.kept[i])
            out += '],"resync":['
            for i in range(len(d.resync)):
                if i > 0:
                    out += ","
                out += String(d.resync[i])
            out += '],"patches":['
            for i in range(len(d.patches)):
                ref p = d.patches[i]
                if i > 0:
                    out += ","
                out += '{"op":' + String(p.op) + ',"node":' + String(p.node) + ',"text":' + json_str(p.text) + ',"number":' + String(p.number) + "}"
            return out + "]}"
        return '{"rebuild":true' + m + "}"
    var out = String('{"rebuild":false') + m + String(',"patches":[')
    for i in range(len(d.patches)):
        ref p = d.patches[i]
        if i > 0:
            out += ","
        out += '{"op":' + String(p.op) + ',"node":' + String(p.node) + ',"text":' + json_str(p.text) + ',"number":' + String(p.number) + "}"
    return out + "]}"


struct WebSession[A: App](Movable):
    """One browser tab: the app, plus the pixels of the canvas frame last drawn."""

    var rt: Runtime[Self.A]
    var pixels: List[UInt32]
    var rect_tags: List[String]  # where the page says its tagged views are (web_rects), 4 numbers each in rect_vals
    var rect_vals: List[Float64]
    var session_id: Int

    def __init__(out self):
        self.rect_tags = List[String]()
        self.rect_vals = List[Float64]()
        self.session_id = serial()
        self.rt = Runtime(Self.A(), self.session_id)
        self.rt.watch(budget_from_env())  # MOJOUI_BUDGET_MS: the slow-frame watchdog (SLOW: lines in the server's log)
        self.pixels = List[UInt32]()


def tab_at[A: App](handle: Int) -> Pointer[WebSession[A], MutUntrackedOrigin]:
    return Pointer[WebSession[A], MutUntrackedOrigin](unsafe_from_address=handle)


def session_at[A: App](handle: Int) -> Pointer[Runtime[A], MutUntrackedOrigin]:
    return Pointer(to=tab_at[A](handle)[].rt).unsafe_origin_cast[MutUntrackedOrigin]()


def web_init_shared[A: App]():
    """Builds the app's shared data once per server process (before any session)."""
    ensure_shared()
    A.init_shared()


def web_new[A: App]() -> Int:
    """Starts one app session (one browser tab) and returns its handle. (Python hosts the app here: said once, under the
    lock, so pygil never needs a Python call to learn it: web_draw paints without the lock.)"""
    ensure_shared()
    _ = python_hosted()
    var tab = alloc(Layout[WebSession[A]].single()).unsafe_leak()
    tab.unsafe_write(WebSession[A]())
    var rect_fn = web_rect_of[A]  # (mojoui.geometry.rect_of: a drawn pointer asks where a tagged view is; the page's last report answers)
    register_rects(Pointer(to=rect_fn).unsafe_bitcast[Int]()[], Int(tab))
    return Int(tab)


def web_rects[A: App](handle: Int, data: String):
    """The page's report of where its tagged views are: {"card2.meaning": [x, y, w, h], …} in viewport pixels (mojoui/hosts/web.py
    PAGE_JS). Replaces the last report; at most 400 views are kept."""
    var tab = tab_at[A](handle)
    var tags = List[String]()
    var vals = List[Float64]()
    try:
        var j = Json.parse(data)
        for k in range(min(j.size(0) if j.kind(0) == J_OBJECT else 0, 400)):  # (goal 79's Json: members by at() and key(), the merge with main)
            var a = j.at(0, k)
            if j.kind(a) == J_ARRAY and j.size(a) == 4:
                tags.append(j.key(0, k))
                for q in range(4):
                    vals.append(j.real(j.at(a, q)))
    except:
        return
    tab[].rect_tags = tags^
    tab[].rect_vals = vals^


def web_rect_of[A: App](host_addr: Int, tag_addr: Int, tag_len: Int, out_addr: Int) abi("C") -> Int:
    """mojoui.geometry.rect_of for the tab being drawn (web_draw says which): [x, y, w, h] from the page's last report."""
    var tab = tab_at[A](host_addr)
    var bytes = List[UInt8](capacity=tag_len)
    var tp = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=tag_addr)
    for k in range(tag_len):
        bytes.append(tp[k])
    var tag = String(unsafe_from_utf8=bytes)
    for i in range(len(tab[].rect_tags)):
        if tab[].rect_tags[i] == tag:
            var out = Pointer[Float64, MutUntrackedOrigin](unsafe_from_address=out_addr)
            for k in range(4):
                out[k] = tab[].rect_vals[4 * i + k]
            return 1
    return 0


def web_title[A: App](handle: Int) -> String:
    return session_at[A](handle)[].app.title()


def web_theme_key[A: App](handle: Int) -> String:
    """The app's theme's key (Theme.key): the page restyles when it changes."""
    return session_at[A](handle)[].app.theme().key()


def web_theme[A: App](handle: Int) -> String:
    """The app's theme for the page, as five parts split by U+001F: its id, its body classes, its palette, fonts and
    corners as CSS variables (--o-page, --o-accent, --o-font, --o-radius-card…: what theme style sheets and widgets read),
    its style sheet (D-260), and its tokens as JSON for widgets' theme(el, tokens) (goal 34b)."""
    var t = session_at[A](handle)[].app.theme()
    var sheet = t.web_css + (look_web_css(t.look, "body." + t.id + " ") if t.id != "" else String(""))  # (the look's rules after the theme's own: hover and :focus rules stay more specific)
    sheet += board_web_css(t.palette, "body ", t.look.motion.spring)  # (a Board's tones and the link UI's pieces, from any palette)
    var vars = (palette_css(t.palette) + tokens_css(t)) if t.id != "" else String("")
    return t.id + chr(31) + t.classes + chr(31) + vars + chr(31) + sheet + chr(31) + theme_tokens(t)


def web_logo[A: App](handle: Int) -> String:
    return session_at[A](handle)[].app.logo()


def web_view[A: App](handle: Int) -> String:
    return view_to_json(session_at[A](handle)[].shown)


def web_draw[A: App](handle: Int, node: Int, width: Int, height: Int, scale: Float64, still: Bool = False) -> String:
    """Paints canvas node `node` at width × height pixels. Returns
    {"address", "width", "height", "diff"}: where the RGBA pixels are (valid until the next
    call for this tab) and what else changed on screen."""
    var tab = tab_at[A](handle)
    put_shared(SLOT_RECT_HOST, handle)  # (rect_of answers for the tab being drawn: the pointer ring and the orb ask while they draw)
    var w = min(max(width, 1), 4096)
    var h = min(max(height, 1), 4096)
    if len(tab[].pixels) != w * h:
        tab[].pixels = List[UInt32](length=w * h, fill=0)
    var surface = Surface(Int(tab[].pixels.unsafe_ptr()), w, h, scale if scale > 0 else 1.0)
    surface.still = still  # (the page asked for reduced motion, or an agent wants the settled picture)
    # The paint runs without Python's lock (goal 62 M5): each tab has its own lock in web.py, so tabs paint in parallel
    # on every core instead of one at a time; the app's Python calls take the lock themselves (python_enter)
    var ts = gil_release()
    var d = tab[].rt.draw(node, surface)
    gil_restore(ts)
    return ('{"address":' + String(Int(tab[].pixels.unsafe_ptr())) + ',"width":' + String(w) + ',"height":' + String(h)
            + ',"again":' + ("true" if surface.again else "false") + ',"diff":' + diff_to_json(d, tab[].rt.shown, tab[].rt.take_transition()) + "}")


def web_gesture[A: App](handle: Int, node: Int, kind: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, zoom: Float64, pressure: Float64 = 0) -> String:
    var rt = session_at[A](handle)
    var d = rt[].gesture(node, kind, x, y, dx, dy, zoom, pressure)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_key[A: App](handle: Int, node: Int, name: String, modifiers: Int) -> String:
    var rt = session_at[A](handle)
    var d = rt[].key(node, name, modifiers)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_cancel[A: App](handle: Int, node: Int, text: String) -> String:
    var rt = session_at[A](handle)
    var d = rt[].cancel(node, text)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_resize[A: App](handle: Int, width: Int, height: Int) -> String:
    """The page's viewport is width × height CSS pixels (on load, and when the window changes): App.resize."""
    var rt = session_at[A](handle)
    var d = rt[].resize(width, height)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_appearance[A: App](handle: Int, dark: Bool) -> String:
    """The browser's colour scheme (prefers-color-scheme), on load and when it changes: App.appearance."""
    var rt = session_at[A](handle)
    var d = rt[].appearance(dark)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_frame[A: App](handle: Int, node: Int, microseconds: Int) -> String:
    var rt = session_at[A](handle)
    var ts = gil_release()  # (a playing canvas's frame event: on every core, as its paint, goal 62 M5)
    var d = rt[].frame(node, microseconds)
    var out = diff_to_json(d, rt[].shown, rt[].take_transition())
    gil_restore(ts)
    return out


def web_event[A: App](handle: Int, node: Int, second: Bool, text: String, number: Int) -> String:
    """A control changed: look its message up in the current screen (like the native
    hosts do), run update(), and return what changed. Bad node → nothing happens."""
    var rt = session_at[A](handle)
    var e = control_event(rt[].shown, node, second, text, number)
    if e.message == 0:
        return '{"ignored":true}'
    var d = rt[].dispatch(e)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def control_event(shown: View, node: Int, second: Bool, text: String, number: Int) -> Event:
    """The event a control of the shown screen sends (node, its second message or not, the text and number it reports);
    message 0: no such node, it doesn't listen, or a link with no href. An option's text and a link's href come from the
    screen, never from the sender (the web host, the agent link)."""
    if node < 0 or node >= len(shown.nodes):
        return Event(0, "", 0)
    ref n = shown.nodes[node]
    var message = n.msg2 if second else n.msg
    if second and n.kind == BUTTON and n.msg2 == 0 and n.size != 0 and len(n.options) > 0:  # a button's other face (View.alternate)
        message = n.size
    if message == 0 or (n.kind == BUTTON and n.value == BUTTON_DISABLED):  # (a disabled button: nothing, whoever sent it, goal 106 C7)
        return Event(0, "", 0)
    var event_text = text
    if n.kind == DROPDOWN or n.kind == SEGMENTED or n.kind == RADIO or n.kind == TABS or n.kind == ALERT:
        # the option's text comes from the screen, not the browser; a number that names no option is no event (an app
        # indexes its own list with it: a crafted number out of range read past its end, goal 62's security audit)
        if number < 0 or number >= len(n.options):
            return Event(0, "", 0)
        event_text = n.options[number]
    elif n.kind == PARAGRAPH:  # a link's tap: its href from the screen (number = the run), never the browser's word
        event_text = link_href(n, number)
        if event_text == "":
            return Event(0, "", 0)
    return Event(message, event_text, number)


def web_widget_event[A: App](handle: Int, node: Int, name: String, payload: String) -> String:
    """Widget node `node` emitted `name` with `payload` (JSON): its on_event through update(); what changed."""
    var rt = session_at[A](handle)
    if not rt[].accepts_widget_event(node, name, payload):
        return '{"ignored":true}'
    var d = rt[].widget_event(node, name, payload)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_reply[A: App](handle: Int, seq: Int, text: String, error: String) -> String:
    """A widget's answer to command `seq` (or why there's none) through update(); what changed."""
    var rt = session_at[A](handle)
    if not rt[].knows_reply(seq):
        return '{"ignored":true}'
    var d = rt[].reply(seq, text, error)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_commands[A: App](handle: Int) -> String:
    """The widget commands the app asked for since the last call, as JSON: [{seq, tag, widget, name, args}]."""
    return commands_json(session_at[A](handle)[].take_commands())


def web_set_widget[A: App](handle: Int, tag: String, id: Int, field: String, value: String) -> Bool:
    """An agent's set (Runtime.set_widget): the widget's mojoui.set command, taken with the next web_commands."""
    return session_at[A](handle)[].set_widget(tag, id, field, value)


def web_assets[A: App]() -> String:
    """App.web_assets() as a JSON list of bundle names."""
    return assets_json(A.web_assets())


def web_poll[A: App](handle: Int) -> String:
    """The tab's effects (HTTP replies, timer ticks) that are due, through update(); what changed (web.py's clock
    or FX wake thread calls it). Keeps the GIL held so apps using Python interop in update() stay safe."""
    var rt = session_at[A](handle)
    var d = rt[].poll(now_ns() // 1000)
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_session_id[A: App](handle: Int) -> Int:
    """This tab's unique integer session id (for O(1) per-session FX wake routing in web.py)."""
    return tab_at[A](handle)[].session_id


def web_has_jobs[A: App](handle: Int) -> Int:
    """1 when this app handles App.jobs_message(), 0 otherwise."""
    return 1 if session_at[A](handle)[].app.jobs_message() != 0 else 0


def web_fx_wake_fd() -> Int:
    """The read end of the dedicated FX-wake pipe (HTTP/SSE completions)."""
    return fx_wake_pipe()


def web_fx_wake_take() -> String:
    """Pending FX wake targets as JSON {"broadcast":0|1,"fx":[...]}."""
    return fx_wake_take_json()


def web_jobs[A: App](handle: Int) -> String:
    """A background job ended (mojoui.uijobs' pipe was readable): App.jobs_message through update(); what changed (web.py's
    jobs thread calls it for every tab). '{}' when the app takes no such message."""
    var rt = session_at[A](handle)
    var m = rt[].app.jobs_message()
    if m == 0:
        return "{}"
    var ts = gil_release()  # (every decoded video frame wakes every tab: their updates run on every core, goal 62 M5)
    var d = rt[].dispatch(Event(m, String(""), 0))
    var out = diff_to_json(d, rt[].shown, rt[].take_transition())
    gil_restore(ts)
    return out


def web_hosted[A: App](handle: Int, documents: String, public: Bool):
    """App.hosted: this tab's own documents folder, and whether the app runs on the public internet (goal 62)."""
    session_at[A](handle)[].app.hosted(documents, public)
    _ = session_at[A](handle)[].refresh()  # (the screen shown is the public one from the first page, goal 62's review)


def web_open_document[A: App](handle: Int, path: String):
    """App.open_document: open a document or data file in this session (without holding Python's lock)."""
    var rt = session_at[A](handle)
    var ts = gil_release()
    rt[].app.open_document(path)
    _ = rt[].refresh()
    gil_restore(ts)


def web_set_allowed_paths[A: App](handle: Int, paths_json: String):
    """App.set_allowed_paths: set a per-session allowlist of external file paths (e.g. for a share link)."""
    session_at[A](handle)[].app.set_allowed_paths(paths_json)


def web_take_download[A: App](handle: Int) -> String:
    """App.take_download: a file or folder the app made for the person to keep ("" for none); web.py sends it."""
    return session_at[A](handle)[].app.take_download()


def web_asks[A: App](handle: Int) -> String:
    """(goal 84) The system asks the app made since the last call (mojoui.systemask), as JSON [{"kind", "title", "path"}]:
    web.py prints each as the desktop hosts do (`ASK: <kind> <title>`) and hands a share's file to the page as a download
    (the browser's own share). Taken, so they never pile up in a long session. Not answered: an ask that wants an answer
    (pick, save, print, share's "shown") never hears one on the web yet; use the web's own controls there (FilePicker,
    FileSaver, App.take_download)."""
    var out = String("[")
    var n = 0
    for a in session_at[A](handle)[].take_asks():
        out += ("," if n > 0 else "") + '{"kind": ' + json_string(a.kind_name()) + ', "title": ' + json_string(a.title) + ', "path": ' + json_string(a.path) + ', "msg": ' + String(a.msg) + ', "line": ' + json_string(a.line()) + "}"
        n += 1
    return out + "]"


def web_answer[A: App](handle: Int, msg: Int, text: String, number: Int) -> String:
    """(goal 89) A system ask answered by the page (a locate: navigator.geolocation's fix, "lat,lon,acc" with number 1, or why
    not with 0) through update(); what changed. Only a message the app asked a locate with is taken (web.py keeps them)."""
    var rt = session_at[A](handle)
    var d = rt[].dispatch(Event(msg, text, number, error="" if number != 0 else text))
    return diff_to_json(d, rt[].shown, rt[].take_transition())


def web_wake_fd() -> Int:
    """The read end of the jobs' wake pipe (mojoui.uijobs.wake_pipe): web.py's jobs thread blocks on it."""
    return wake_pipe()


def web_wake_in[A: App](handle: Int) -> Int:
    """Microseconds until web_poll has something to do (-1: nothing until the next event)."""
    return session_at[A](handle)[].wake_in(now_ns() // 1000)


def web_rows[A: App](handle: Int, node: Int, first: Int, count: Int) -> String:
    """JSON list of row texts first..first+count of a LazyList (asked for on demand)."""
    var rt = session_at[A](handle)
    if node < 0 or node >= len(rt[].shown.nodes) or rt[].shown.nodes[node].kind != LAZYLIST:
        return "[]"
    ref n = rt[].shown.nodes[node]
    var out = String("[")
    var last = min(first + count, n.value)
    for i in range(max(first, 0), last):
        if i > max(first, 0):
            out += ","
        out += json_str(rt[].app.row(n.msg2, i))
    return out + "]"


def web_describe[A: App](handle: Int, node: Int, first: Int, count: Int) -> String:
    """Canvas node `node`'s content as text (App.describe, D-163): "" for anything else."""
    var rt = session_at[A](handle)
    if node < 0 or node >= len(rt[].shown.nodes) or rt[].shown.nodes[node].kind != CANVAS:
        return ""
    return rt[].app.describe(rt[].shown.nodes[node].style, first, count)


def web_spot[A: App](handle: Int, node: Int, name: String) -> String:
    """App.spot for canvas node `node`: "x,y" in points ("-1,-1" when there's none)."""
    var rt = session_at[A](handle)
    if node < 0 or node >= len(rt[].shown.nodes):
        return "-1,-1"
    var at = rt[].app.spot(rt[].shown.nodes[node].style, name)
    return String(at[0]) + "," + String(at[1])


def web_image[A: App](handle: Int, node: Int) -> String:
    """Where an image's RGBA pixels are: "address width height bytes" (valid until the next event)."""
    var rt = session_at[A](handle)
    if node < 0 or node >= len(rt[].shown.nodes) or rt[].shown.nodes[node].kind != IMAGE:
        return "0 0 0 0"
    ref n = rt[].shown.nodes[node]
    var nbytes = len(n.pixels) * 4
    return String(Int(n.pixels.unsafe_ptr())) + " " + String(n.spacing) + " " + String(n.size) + " " + String(nbytes)


def web_close[A: App](handle: Int):
    """A session ends (its tab closed or expired, the server stopping): App.closing first, then it's freed."""
    var tab = tab_at[A](handle)
    tab[].rt.closing()
    tab.unsafe_deinit_pointee()
    tab.unsafe_free()


def web_render_root[A: App](
    handle: Int, sid: String, shape: Int, focus: Int, origin: String,
    img_vers_json: String, list_tops_json: String,
) -> String:
    return render_root_bundle(session_at[A](handle)[], sid, shape, focus, origin, img_vers_json, list_tops_json)


def web_render_node[A: App](
    handle: Int, node: Int, sid: String, shape: Int, focus: Int, origin: String,
    img_vers_json: String, list_tops_json: String, oob: Bool,
) -> String:
    return render_node_html(session_at[A](handle)[], node, sid, shape, focus, origin, img_vers_json, list_tops_json, oob)


def web_render_rows[A: App](handle: Int, node: Int, sid: String, top: Int, oob: Bool) -> String:
    return render_rows_div_html(session_at[A](handle)[], node, sid, top, oob)


def web_can_partial[A: App](
    handle: Int, had_alerts: Bool, root_full: Bool,
    kept_json: String, resync_json: String, patches_json: String,
) -> String:
    return check_partial_json(session_at[A](handle)[], had_alerts, root_full, kept_json, resync_json, patches_json)


def web_render_partial[A: App](
    handle: Int, sid: String, shape: Int, origin: String,
    kept_json: String, resync_json: String, patches_json: String,
    img_vers_json: String, list_tops_json: String,
    ev_node: Int, ev_text: String, ev_number: Int,
) raises -> String:
    return render_partial_bundle(
        session_at[A](handle)[], sid, shape, origin,
        kept_json, resync_json, patches_json, img_vers_json, list_tops_json,
        ev_node, ev_text, ev_number,
    )


def web_render_patches[A: App](
    handle: Int, sid: String, shape: Int, origin: String,
    patches_json: String, img_vers_json: String, list_tops_json: String,
    ev_node: Int, ev_text: String, ev_number: Int,
) raises -> String:
    return render_patches_bundle(
        session_at[A](handle)[], sid, shape, origin,
        patches_json, img_vers_json, list_tops_json,
        ev_node, ev_text, ev_number,
    )


def web_node_meta[A: App](handle: Int, node: Int) -> String:
    return node_meta_json(session_at[A](handle)[], node)


def web_find_button[A: App](handle: Int, name: String, msg: Int, text: String) -> Int:
    return find_rebuilt_button(session_at[A](handle)[], name, msg, text)


def web_find_route[A: App](handle: Int) -> Int:
    return find_route_node(session_at[A](handle)[])
