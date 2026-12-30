# mojoui.hosts.web_html: pure stateless Mojo HTML renderer for the web host.
#
# Renders Runtime.shown (`View`) directly from in-memory Mojo `Node`s into a single byte buffer,
# avoiding the `view_to_json -> Python json.loads -> FastHTML FT tree -> to_xml` round-trip while
# staying 100% DOM- and security-identical to `mojoui/hosts/web.py`'s FastHTML renderer.
#
# Session state (`shape`, `sent_shape`, `bg_snaps`, `pending`, `images`, `list_top`, `origin`,
# `focus`) stays in `web.py` (single source of truth); every function here is a pure view of
# `Runtime.shown` + explicit parameters.

from std.collections import Dict
from std.memory import Pointer, stack_allocation
from std.memory.alloc import alloc, Layout
from mojoui.view import (
    View, Node,
    TEXT, BUTTON, VSTACK, HSTACK, SPACER, FIELD, TOGGLE, DROPDOWN, SLIDER, PROGRESS, DIVIDER,
    SCROLL, IMAGE, SEGMENTED, RADIO, TEXTAREA, ALERT, TABS, NAVBAR, DATE, ICON, GRID, LAZYLIST,
    CANVAS, BOARD, OVERLAY, MENUBAR, MENU, ITEM, DIALOG, TOAST, POPOVER, CLIPBOARD, TABLE, ROUTE,
    DRAG, DROP, EMBED, PARAGRAPH, WEBCOMP,
    TITLE, HEADLINE, CAPTION, FIELD_SECRET,
    PROMINENT, DESTRUCTIVE, SUBTLE, ICON_ONLY, TOOL, TOOL_ON, ICON_ON, TOOL_INLINE, TOOL_INLINE_ON, TOKEN, TOKEN_LIT,
    START, CENTER, END, STRETCH,
)
from mojoui.a11y import explicit_name
from mojoui.embed import is_web_url
from mojoui.freeboard import is_free
from mojoui.app import App, Runtime
from mojoui.json import Json, J_OBJECT, json_string
from mojoui.shared import get_shared, put_shared

comptime SLOT_WEB_ICONS = 264  # mojoui.shared slot: process-wide Dict[String, String] of Lucide SVGs (+ app-logo)
comptime LIST_WINDOW = 30  # mirrors web.py LIST_WINDOW

# Menu item flags (mojoui/menus.mojo)
comptime _CHECKED = 1
comptime _DISABLED = 2
comptime _DANGER = 4


struct _IconStore(Movable):
    var map: Dict[String, String]

    def __init__(out self):
        self.map = Dict[String, String]()


def _icon_store() -> Pointer[_IconStore, MutUntrackedOrigin]:
    var addr = get_shared(SLOT_WEB_ICONS)
    if addr != 0:
        return Pointer[_IconStore, MutUntrackedOrigin](unsafe_from_address=addr)
    var p = alloc(Layout[_IconStore].single()).unsafe_leak()
    p.unsafe_write(_IconStore())
    put_shared(SLOT_WEB_ICONS, Int(p))
    return Pointer[_IconStore, MutUntrackedOrigin](unsafe_from_address=Int(p))


def web_set_icons(icons_json: String):
    """Loads/updates the process-wide SVG icon dictionary from JSON `{name: svg}` (called once at server boot under GIL,
    and once more if an app registers `app-logo`)."""
    var store = _icon_store()
    try:
        var j = Json.parse(icons_json)
        if j.kind(0) != J_OBJECT:
            return
        for k in range(j.size(0)):
            var name = j.key(0, k)
            var val = j.text(j.at(0, k))
            store[].map[name] = val
    except:
        return


def _lookup_icon(name: String) -> String:
    if name == "":
        return ""
    var addr = get_shared(SLOT_WEB_ICONS)
    if addr == 0:
        return ""
    var store = Pointer[_IconStore, MutUntrackedOrigin](unsafe_from_address=addr)
    return store[].map.get(name, "")


struct HtmlBuf(Movable):
    """Single-allocation byte buffer for zero-overhead HTML emission."""
    var bytes: List[UInt8]

    def __init__(out self, capacity: Int = 512):
        self.bytes = List[UInt8](capacity=capacity)

    def w(mut self, s: String):
        if s.byte_length() > 0:
            self.bytes.extend(s.as_bytes())

    def w_byte(mut self, c: UInt8):
        self.bytes.append(c)

    def w_int(mut self, n: Int):
        if n == 0:
            self.bytes.append(UInt8(48))
            return
        var v = n
        if v < 0:
            self.bytes.append(UInt8(45))
            # Handle min int safely by falling back to String(n) only in that extreme case
            if v == Int.MIN:
                self.bytes.extend(String(n).as_bytes()[1:])
                return
            v = -v
        var digits = stack_allocation[24, UInt8]()
        var k = 0
        while v > 0:
            digits[k] = UInt8(48 + (v % 10))
            v //= 10
            k += 1
        while k > 0:
            k -= 1
            self.bytes.append(digits[k])

    def w_esc(mut self, s: String):
        """HTML text escaping: &, <, >."""
        var sp = s.as_bytes()
        var n = len(sp)
        var start = 0
        for i in range(n):
            var c = sp[i]
            if c == 38 or c == 60 or c == 62:  # & < >
                if i > start:
                    self.bytes.extend(sp[start:i])
                if c == 38:
                    self.bytes.extend(String("&amp;").as_bytes())
                elif c == 60:
                    self.bytes.extend(String("&lt;").as_bytes())
                else:
                    self.bytes.extend(String("&gt;").as_bytes())
                start = i + 1
        if start < n:
            self.bytes.extend(sp[start:n])

    def w_attr_val(mut self, s: String):
        """Double-quoted HTML attribute escaping: &, <, >, "."""
        var sp = s.as_bytes()
        var n = len(sp)
        var start = 0
        for i in range(n):
            var c = sp[i]
            if c == 38 or c == 60 or c == 62 or c == 34:  # & < > "
                if i > start:
                    self.bytes.extend(sp[start:i])
                if c == 38:
                    self.bytes.extend(String("&amp;").as_bytes())
                elif c == 60:
                    self.bytes.extend(String("&lt;").as_bytes())
                elif c == 62:
                    self.bytes.extend(String("&gt;").as_bytes())
                else:
                    self.bytes.extend(String("&quot;").as_bytes())
                start = i + 1
        if start < n:
            self.bytes.extend(sp[start:n])

    def w_attr(mut self, name: String, val: String):
        self.w_byte(32)
        self.w(name)
        self.w('="')
        self.w_attr_val(val)
        self.w_byte(34)

    def w_attr_raw(mut self, name: String, val: String):
        """Writes an attribute whose value is known ASCII-safe (ids, numbers, static keywords)."""
        self.w_byte(32)
        self.w(name)
        self.w('="')
        self.w(val)
        self.w_byte(34)

    def w_attr_opt(mut self, name: String, val: String):
        if val.byte_length() > 0:
            self.w_attr(name, val)

    def w_attr_int(mut self, name: String, val: Int):
        self.w_byte(32)
        self.w(name)
        self.w('="')
        self.w_int(val)
        self.w_byte(34)

    def w_bool(mut self, name: String, on: Bool):
        if on:
            self.w_byte(32)
            self.w(name)

    def w_id(mut self, i: Int):
        self.w(' id="n')
        self.w_int(i)
        self.w_byte(34)

    def w_hx_common(mut self, sid: String, i: Int):
        self.w(' hx-post="/e/')
        self.w_attr_val(sid)
        self.w('" hx-vals=\'{"n":')
        self.w_int(i)
        self.w('}\' hx-target="body" hx-swap="none" hx-include="#mojoui-v"')

    def w_hx_common_second(mut self, sid: String, i: Int, second: Int):
        self.w(' hx-post="/e/')
        self.w_attr_val(sid)
        self.w('" hx-vals=\'{"n":')
        self.w_int(i)
        self.w(',"second":')
        self.w_int(second)
        self.w('}\' hx-target="body" hx-swap="none" hx-include="#mojoui-v"')

    def w_hx_common_number(mut self, sid: String, i: Int, num: Int):
        self.w(' hx-post="/e/')
        self.w_attr_val(sid)
        self.w('" hx-vals=\'{"n":')
        self.w_int(i)
        self.w(',"number":')
        self.w_int(num)
        self.w('}\' hx-target="body" hx-swap="none" hx-include="#mojoui-v"')

    def finish(deinit self) -> String:
        return String(unsafe_from_utf8=self.bytes)


def _write_icon_svg(mut b: HtmlBuf, name: String, px: Int) -> Bool:
    """Writes SVG for `name` resized from 24px to `px`. Returns True if an icon was found."""
    var svg = _lookup_icon(name)
    if svg.byte_length() == 0:
        return False
    if px == 24:
        b.w(svg)
        return True
    var px_s = String(px)
    var out = svg.replace('width="24"', 'width="' + px_s + '"').replace('height="24"', 'height="' + px_s + '"')
    b.w(out)
    return True


def _is_widget_tag_web(tag: String) -> Bool:
    """Mirrors web.py `widget_tag`: `^[a-z][a-z0-9._]*-[a-z0-9._-]*$`, len <= 64, not reserved."""
    var n = tag.byte_length()
    if n < 2 or n > 64:
        return False
    var sp = tag.as_bytes()
    if not (sp[0] >= 97 and sp[0] <= 122):
        return False
    var dash = False
    for k in range(n):
        var c = Int(sp[k])
        var ok = (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 45 or c == 46 or c == 95
        if not ok:
            return False
        if c == 45:
            dash = True
    if not dash:
        return False
    if (tag == "annotation-xml" or tag == "color-profile" or tag == "font-face" or tag == "font-face-src"
            or tag == "font-face-uri" or tag == "font-face-format" or tag == "font-face-name" or tag == "missing-glyph"):
        return False
    return True


def _is_json_object(s: String) -> Bool:
    """True when `s` parses as a JSON object with no trailing garbage (mirrors web.py `isinstance(json.loads(props), dict)`)."""
    try:
        var j = Json.parse(s)
        return j.kind(0) == J_OBJECT
    except:
        return False


def _is_dotted_ipv4(host: String) -> Bool:
    """Strict dotted IPv4 matching web.py DOTTED_IPV4 (4 decimal octets 0..255, no leading zeros)."""
    var sp = host.as_bytes()
    var n = len(sp)
    var parts = 0
    var i = 0
    while i < n:
        var start = i
        while i < n and sp[i] != 46:
            if sp[i] < 48 or sp[i] > 57:
                return False
            i += 1
        var plen = i - start
        if plen < 1 or plen > 3:
            return False
        if plen > 1 and sp[start] == 48:
            return False  # no leading zero
        var val = 0
        for k in range(start, i):
            val = val * 10 + Int(sp[k]) - 48
        if val > 255:
            return False
        parts += 1
        if i < n:
            if sp[i] != 46:
                return False
            i += 1
            if i == n:
                return False  # trailing dot already stripped
    return parts == 4


def _is_dns_host(host: String) -> Bool:
    """Strict DNS host matching web.py DNS_LABEL + last label starts with [a-z]."""
    var sp = host.as_bytes()
    var n = len(sp)
    if n == 0:
        return False
    var i = 0
    var last_start = 0
    while i < n:
        var start = i
        while i < n and sp[i] != 46:
            var c = Int(sp[i])
            var ok = (c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 45
            if not ok:
                return False
            i += 1
        var llen = i - start
        if llen < 1 or llen > 63:
            return False
        if sp[start] == 45 or sp[i - 1] == 45:
            return False
        last_start = start
        if i < n:
            i += 1
            if i == n:
                return False
    var last_first = Int(sp[last_start])
    return last_first >= 97 and last_first <= 122


def _origin_parts(url: String) -> Tuple[Bool, String, String, Int]:
    """Mirrors web.py `origin_parts(url)` (D-624, D-627): returns (ok, scheme, host, port)."""
    var sp = url.as_bytes()
    var n = len(sp)
    for i in range(n):
        var c = Int(sp[i])
        if c == 92 or c <= 32 or c == 127:  # backslash or control/space
            return (False, String(""), String(""), 0)
    var low = url.lower()
    var scheme: String
    var at: Int
    if low.startswith("http://"):
        scheme = "http"
        at = 7
    elif low.startswith("https://"):
        scheme = "https"
        at = 8
    else:
        return (False, String(""), String(""), 0)
    var auth_end = at
    while auth_end < n:
        var c = Int(sp[auth_end])
        if c == 47 or c == 63 or c == 35:  # / ? #
            break
        if c == 64 or c == 37 or c == 91 or c == 93:  # @ % [ ]
            return (False, String(""), String(""), 0)
        auth_end += 1
    if auth_end == at:
        return (False, String(""), String(""), 0)
    var colon = -1
    for i in range(at, auth_end):
        if sp[i] == 58:
            if colon >= 0:
                return (False, String(""), String(""), 0)  # second ':'
            colon = i
    var host_end = colon if colon >= 0 else auth_end
    var port = 443 if scheme == "https" else 80
    if colon >= 0:
        var pstart = colon + 1
        var plen = auth_end - pstart
        if plen > 0:
            if plen > 5:
                return (False, String(""), String(""), 0)
            var pv = 0
            for i in range(pstart, auth_end):
                if sp[i] < 48 or sp[i] > 57:
                    return (False, String(""), String(""), 0)
                pv = pv * 10 + Int(sp[i]) - 48
            if pv > 65535:
                return (False, String(""), String(""), 0)
            port = pv
    var host_bytes = List[UInt8](capacity=host_end - at)
    for i in range(at, host_end):
        var c = sp[i]
        if c >= 65 and c <= 90:
            c += 32
        host_bytes.append(c)
    if len(host_bytes) > 0 and host_bytes[len(host_bytes) - 1] == 46:
        _ = host_bytes.pop()
    var host = String(unsafe_from_utf8=host_bytes)
    if not _is_dotted_ipv4(host) and not _is_dns_host(host):
        return (False, String(""), String(""), 0)
    return (True, scheme, host, port)


def _is_loopback_name(host: String) -> Bool:
    return host == "localhost" or host == "127.0.0.1" or host == "0.0.0.0"


def _same_origin_or_unsure(url: String, origin: String) -> Bool:
    if origin.byte_length() == 0:
        return True
    var a = _origin_parts(url)
    var b = _origin_parts(origin)
    if not a[0] or not b[0]:
        return True
    if a[1] == b[1] and a[2] == b[2] and a[3] == b[3]:
        return True
    return a[1] == b[1] and a[3] == b[3] and _is_loopback_name(a[2]) and _is_loopback_name(b[2])


def _has_ws_token(s: String, tok: String) -> Bool:
    """True if whitespace-separated token `tok` appears in `s`."""
    var sp = s.as_bytes()
    var n = len(sp)
    var t = tok.as_bytes()
    var tn = len(t)
    var i = 0
    while i < n:
        while i < n and (sp[i] == 32 or sp[i] == 9 or sp[i] == 10 or sp[i] == 13):
            i += 1
        var start = i
        while i < n and not (sp[i] == 32 or sp[i] == 9 or sp[i] == 10 or sp[i] == 13):
            i += 1
        if i - start == tn:
            var eq = True
            for k in range(tn):
                if sp[start + k] != t[k]:
                    eq = False
                    break
            if eq:
                return True
    return False


def _frame_sandbox(n: Node, origin: String) -> String:
    var out = String("allow-scripts allow-forms")
    if len(n.options) == 0:
        return out
    var asked = n.options[0]
    var same = _same_origin_or_unsure(n.text, origin)
    if _has_ws_token(asked, "allow-popups"):
        out += " allow-popups"
    if _has_ws_token(asked, "allow-modals"):
        out += " allow-modals"
    if _has_ws_token(asked, "allow-downloads"):
        out += " allow-downloads"
    if not same and _has_ws_token(asked, "allow-same-origin"):
        out += " allow-same-origin"
    return out


def _frame_allow(n: Node) -> String:
    if len(n.options) < 2:
        return ""
    var asked = n.options[1]
    var out = String("")
    if _has_ws_token(asked, "clipboard-read"):
        out += "clipboard-read"
    if _has_ws_token(asked, "clipboard-write"):
        if out != "":
            out += "; "
        out += "clipboard-write"
    if _has_ws_token(asked, "fullscreen"):
        if out != "":
            out += "; "
        out += "fullscreen"
    return out


def _board_zoom(text: String) -> Int:
    """Matches web.py `re.search(r'\\bz=(\\d+)', n['text'])`, returning 100 when absent."""
    var sp = text.as_bytes()
    var n = len(sp)
    for i in range(n - 2):
        if sp[i] == 122 and sp[i + 1] == 61:  # "z="
            var prev_word = False
            if i > 0:
                var pc = Int(sp[i - 1])
                prev_word = (pc >= 48 and pc <= 57) or (pc >= 65 and pc <= 90) or (pc >= 97 and pc <= 122) or pc == 95
            if not prev_word and sp[i + 2] >= 48 and sp[i + 2] <= 57:
                var v = 0
                var k = i + 2
                while k < n and sp[k] >= 48 and sp[k] <= 57:
                    v = v * 10 + Int(sp[k]) - 48
                    k += 1
                return v
    return 100


def _zoom_css(z: Int) -> String:
    """Formats `z / 100` to match Python `f'{z / 100}'` cleanly (e.g. 100 -> '1.0', 75 -> '0.75', 125 -> '1.25')."""
    var whole = z // 100
    var frac = z % 100
    if frac == 0:
        return String(whole) + ".0"
    if frac % 10 == 0:
        return String(whole) + "." + String(frac // 10)
    if frac < 10:
        return String(whole) + ".0" + String(frac)
    return String(whole) + "." + String(frac)


def build_parents(v: View) -> List[Int]:
    var n = len(v.nodes)
    var parents = List[Int](length=n, fill=-1)
    for k in range(n):
        for c in v.nodes[k].children:
            if 0 <= c < n:
                parents[c] = k
    return parents^


def _parent_of(parents: List[Int], i: Int) -> Int:
    return parents[i] if 0 <= i < len(parents) else -1


def _parent_kind(v: View, parents: List[Int], i: Int) -> Int:
    var p = _parent_of(parents, i)
    return v.nodes[p].kind if p >= 0 else -1


def _free_board(n: Node) -> Bool:
    return n.kind == BOARD and is_free(n.text)


def _object_tone(v: View, parents: List[Int], i: Int) -> Int:
    var p = _parent_of(parents, i)
    if p < 0 or v.nodes[p].kind != BOARD:
        return 0
    ref par = v.nodes[p]
    var k = -1
    for j in range(len(par.children)):
        if par.children[j] == i:
            k = j
            break
    if k < 0 or k >= len(par.options):
        return 0
    try:
        return atol(par.options[k])
    except:
        return 0


def _is_sized_control(kind: Int) -> Bool:
    return (kind == FIELD or kind == TEXTAREA or kind == SLIDER or kind == PROGRESS
            or kind == DROPDOWN or kind == DATE or kind == LAZYLIST or kind == DIVIDER or kind == SCROLL)


def _align_css(a: Int) -> String:
    if a == 1:
        return "flex-start"
    if a == 2:
        return "center"
    if a == 3:
        return "flex-end"
    if a == 4:
        return "stretch"
    if a == 6:
        return "baseline"
    return ""


def _justify_css(j: Int) -> String:
    if j == 1:
        return "flex-start"
    if j == 2:
        return "center"
    if j == 3:
        return "flex-end"
    if j == 5:
        return "space-between"
    return ""


def _compute_wrap_style(v: View, parents: List[Int], i: Int, base_style: String, grid_end: Bool) -> String:
    """Computes the exact merged inline `style` string from `render_node` + `render()` + GRID 'E'."""
    ref n = v.nodes[i]
    var pk = _parent_kind(v, parents, i)
    var out = base_style
    if n.pad_v != 0 or n.pad_h != 0:
        if out != "":
            out += ";"
        out += "padding:" + String(n.pad_v) + "px " + String(n.pad_h) + "px"
    if n.w != 0:
        if out != "":
            out += ";"
        out += "width:" + String(n.w) + "px;flex-shrink:0"
    if n.h != 0:
        if out != "":
            out += ";"
        out += "height:" + String(n.h) + "px"
    if n.min_w != 0:
        if out != "":
            out += ";"
        out += "min-width:" + String(n.min_w) + "px"
    if n.max_w != 0:
        if out != "":
            out += ";"
        out += "max-width:" + String(n.max_w) + "px"
    if n.grows and not (n.w != 0 and pk == HSTACK) and not (n.h != 0 and pk == VSTACK):
        if out != "":
            out += ";"
        out += "flex:1 1 0;min-width:0;min-height:0" if n.kind == SCROLL else "flex:1 1 0;min-width:0"
    var spans_scroll = (n.kind == VSTACK or n.kind == HSTACK) and n.w == 0 and pk == SCROLL
    if n.fills or spans_scroll:
        if out != "":
            out += ";"
        out += "align-self:stretch"
        if n.max_w != 0:
            out += ";width:100%;margin-inline:auto"
    if n.kind == SCROLL and n.size == 0 and pk == HSTACK:
        if out != "":
            out += ";"
        out += "contain:size"
    if n.kind == BUTTON:
        if n.align_items == 1:
            if out != "":
                out += ";"
            out += "justify-content:flex-start;text-align:left"
    else:
        var ac = _align_css(n.align_items)
        if ac != "":
            if out != "":
                out += ";"
            out += "align-items:" + ac
    var jc = _justify_css(n.justify_items)
    if jc != "":
        if out != "":
            out += ";"
        out += "justify-content:" + jc
    if _is_sized_control(n.kind) and (n.w != 0 or n.grows or n.fills):
        if out != "":
            out += ";"
        out += "--control-width:100%;--control-max:100%"
    if n.hidden:
        if out != "":
            out += ";"
        out += "display:none"
    if grid_end:
        if out != "":
            out += ";"
        out += "justify-self:end;text-align:right"
    return out


def _merge_cls(base_cls: String, arrives: Bool) -> String:
    if not arrives:
        return base_cls
    if base_cls == "":
        return "mojoui-arrive"
    return base_cls + " mojoui-arrive"


def _write_wrap_tail(mut b: HtmlBuf, n: Node, base_cls: String, style: String, oob: Bool, extra_title: String = "", outer_aria: String = "", outer_role: String = ""):
    """Writes merged class, style, data-tag, hidden, title/data-tip, aria-label/role, and hx-swap-oob on the outer tag."""
    var cls = _merge_cls(base_cls, n.arrives)
    b.w_attr_opt("class", cls)
    b.w_attr_opt("style", style)
    b.w_attr_opt("data-tag", n.name)
    b.w_bool("hidden", n.hidden)
    var title_val = n.tip if n.tip != "" else extra_title
    b.w_attr_opt("title", title_val)
    b.w_attr_opt("data-tip", n.tip)
    b.w_attr_opt("aria-label", outer_aria)
    b.w_attr_opt("role", outer_role)
    if oob:
        b.w(' hx-swap-oob="true"')


def write_place_mark(mut b: HtmlBuf, v: View, parents: List[Int], i: Int, oob: Bool = False):
    ref n = v.nodes[i]
    b.w('<i hidden id="n')
    b.w_int(i)
    b.w('-place" data-kind="place"')
    if n.kind == BOARD:
        b.w_attr_int("data-w", n.spacing)
        b.w_attr_int("data-h", n.size)
        b.w_attr_int("data-reveal", n.value)
        if _free_board(n):
            b.w_attr_int("data-zoom", _board_zoom(n.text))
    else:
        var p = _parent_of(parents, i)
        var sized = p >= 0 and _free_board(v.nodes[p])
        b.w_attr_int("data-x", n.x)
        b.w_attr_int("data-y", n.y)
        b.w_attr_int("data-tone", _object_tone(v, parents, i))
        if sized:
            b.w_attr_int("data-w", n.w)
            b.w_attr_int("data-h", n.h)
    if oob:
        b.w(' hx-swap-oob="true"')
    b.w("></i>")


def write_size_mark(mut b: HtmlBuf, v: View, i: Int, shape: Int):
    ref n = v.nodes[i]
    b.w('<div hx-swap-oob="beforeend:#mojoui-sizes"><i hidden data-kind="size"')
    b.w_attr_int("data-node", i)
    b.w_attr_int("data-v", shape)
    b.w_attr_int("data-w", n.w)
    b.w_attr_int("data-h", n.h)
    b.w_attr_int("data-minw", n.min_w)
    b.w_attr_int("data-maxw", n.max_w)
    b.w("></i></div>")


def write_canvas_meta(mut b: HtmlBuf, n: Node, i: Int, oob: Bool = False):
    b.w('<i id="n')
    b.w_int(i)
    b.w('-meta" hidden')
    b.w_attr_int("data-version", n.value)
    b.w_attr_int("data-frames", n.msg2)
    b.w_attr("data-tip", n.tip)
    b.w_attr("data-name", explicit_name(n))
    b.w_attr("data-cursor", n.cursor)
    if oob:
        b.w(' hx-swap-oob="true"')
    b.w("></i>")


def write_alert(mut b: HtmlBuf, n: Node, i: Int, sid: String):
    var mid = "n" + String(i) + "-modal"
    b.w('<div id="')
    b.w(mid)
    b.w('"><div class="alert-backdrop"></div><dialog open class="alert" data-kind="alert" role="alertdialog" aria-labelledby="')
    b.w(mid)
    b.w('-t" aria-modal="true"><h3 id="')
    b.w(mid)
    b.w('-t">')
    b.w_esc(n.text)
    b.w("</h3><p>")
    b.w_esc(n.hint)
    b.w('</p><div class="buttons">')
    var nopts = len(n.options)
    for j in range(nopts):
        b.w("<button")
        if j == nopts - 1:
            b.w(' class="prominent"')
        b.w_bool("autofocus", j == 0)
        b.w_hx_common_number(sid, i, j)
        b.w(">")
        b.w_esc(n.options[j])
        b.w("</button>")
    b.w("</div></dialog></div>")


def write_rows_div[A: App](mut b: HtmlBuf, v: View, mut app: A, i: Int, sid: String, top: Int, oob: Bool = False):
    ref n = v.nodes[i]
    var row_h = n.spacing if n.spacing != 0 else 48
    var count = n.value
    var list_id = n.msg2
    b.w('<div class="rows" id="rows')
    b.w_int(i)
    b.w('" data-count="')
    b.w_int(count)
    b.w('" style="height:')
    b.w_int(count * row_h)
    b.w('px;position:relative"')
    if oob:
        b.w(' hx-swap-oob="true"')
    b.w(">")
    var first = max(0, top // row_h - 5)
    var last = min(first + LIST_WINDOW, count)
    for r in range(first, last):
        var text = app.row(list_id, r)
        b.w('<div class="row" data-row="')
        b.w_int(r)
        b.w('" style="top:')
        b.w_int(r * row_h)
        b.w("px;height:")
        b.w_int(row_h)
        b.w('px" role="button" tabindex="0" hx-trigger="click" hx-post="/e/')
        b.w_attr_val(sid)
        b.w('" hx-vals=\'{"n":')
        b.w_int(i)
        b.w(',"number":')
        b.w_int(r)
        b.w('}\' hx-swap="none" hx-target="this" hx-include="#mojoui-v">')
        b.w_esc(text)
        b.w("</div>")
    b.w("</div>")


def _write_paragraph_run(mut b: HtmlBuf, flags: String, role: String, href: String, text: String, i: Int, k: Int, msg: Int, sid: String):
    var has_b = flags.find("b").or_else(-1) >= 0
    var has_i = flags.find("i").or_else(-1) >= 0
    var has_c = flags.find("c").or_else(-1) >= 0
    var has_l = flags.find("l").or_else(-1) >= 0
    var inner_cls = String("run")
    if has_b:
        inner_cls += " strong"
    if has_i:
        inner_cls += " em"
    if has_c:
        inner_cls += " code"
    if has_l:
        b.w('<a class="run link" data-kind="run"')
        var valid_url = is_web_url(href)
        if not valid_url:
            b.w(' href="#" data-refused="1"')
        else:
            b.w_attr("href", href)
        if msg != 0:
            b.w_hx_common_number(sid, i, k)
        elif valid_url:
            b.w(' target="_blank" rel="noopener noreferrer"')
        b.w('><span class="')
        b.w(inner_cls)
        b.w('"')
        b.w_attr_opt("data-role", role)
        b.w(">")
        b.w_esc(text)
        b.w("</span></a>")
    else:
        b.w('<span class="')
        b.w(inner_cls)
        b.w('"')
        b.w_attr_opt("data-role", role)
        b.w(' data-kind="run">')
        b.w_esc(text)
        b.w("</span>")


def _button_cls(style: Int) -> String:
    if style == PROMINENT:
        return "prominent"
    if style == DESTRUCTIVE:
        return "destructive"
    if style == SUBTLE:
        return "subtle"
    if style == ICON_ONLY:
        return "subtle icon-only"
    if style == ICON_ON:
        return "subtle icon-only on"
    if style == TOOL:
        return "subtle tool"
    if style == TOOL_ON:
        return "subtle tool on"
    if style == TOOL_INLINE:
        return "subtle tool inline"
    if style == TOOL_INLINE_ON:
        return "subtle tool inline on"
    if style == TOKEN:
        return "token"
    if style == TOKEN_LIT:
        return "token lit"
    return ""


def _is_digits(s: String) -> Bool:
    var sp = s.as_bytes()
    if len(sp) == 0:
        return False
    for i in range(len(sp)):
        if sp[i] < 48 or sp[i] > 57:
            return False
    return True


def _write_table_cell[A: App](
    mut b: HtmlBuf, v: View, mut app: A, parents: List[Int],
    is_th: Bool, table_idx: Int, child_idx: Int, col_idx: Int, base_role: String,
    compact: Bool,
    sid: String, shape: Int, focus: Int, origin: String,
    img_vers: Dict[Int, Int], list_tops: Dict[Int, Int],
):
    var num = col_idx < v.nodes[table_idx].hint.byte_length() and v.nodes[table_idx].hint.as_bytes()[col_idx] == 82  # 'R'
    var lim = v.nodes[table_idx].options[col_idx] if col_idx < len(v.nodes[table_idx].options) else String("")
    var snug = (not is_th) and lim.endswith("S")
    if not lim.startswith("T"):
        while lim.endswith("S"):
            var trimmed = String(lim[byte=0 : lim.byte_length() - 1])
            lim = trimmed^
    var role = base_role
    if snug:
        role += " table-dense-snug"
    if snug and compact:
        role += " table-dense-compact-snug"
    if num:
        role += " table-num"
    var cls = String("")
    if num:
        cls = "num"
    if lim == "W":
        cls = (cls + " wrap") if cls != "" else String("wrap")
    var style = String("")
    if not is_th and _is_digits(lim):
        style = "max-width:" + lim + "px"
    elif is_th and lim.startswith("T"):
        var tail = String(lim[byte=1:])
        var tick_w = tail if _is_digits(tail) else String("1")
        style = "width:" + tick_w + "px"
    b.w("<th" if is_th else "<td")
    b.w_attr("data-role", role)
    b.w_attr_opt("class", cls)
    b.w_attr_opt("style", style)
    b.w(">")
    write_node(b, v, app, parents, child_idx, sid, shape, focus, origin, img_vers, list_tops, False, False)
    b.w("</th>" if is_th else "</td>")


def write_node[A: App](
    mut b: HtmlBuf, v: View, mut app: A, parents: List[Int],
    i: Int, sid: String, shape: Int, focus: Int, origin: String,
    img_vers: Dict[Int, Int], list_tops: Dict[Int, Int],
    oob: Bool = False, grid_end: Bool = False,
):
    """Renders node `i` (and its subtree) into `b`, exact parity with `web.py:render(s, i, sid)`."""
    ref n = v.nodes[i]
    var kind = n.kind

    # DIALOG returns early in web.py:render() without layout wrapper CSS/data-tag/hidden/arrive/tip/a11y
    if kind == DIALOG:
        b.w('<div class="dialog-layer"')
        b.w_id(i)
        b.w(' data-kind="dialog"')
        b.w_attr("data-title", n.text)
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        b.w_attr_int("data-v", shape)
        if oob:
            b.w(' hx-swap-oob="true"')
        b.w('><div class="scrim"></div><div class="dialog" role="dialog" aria-modal="true" aria-labelledby="n')
        b.w_int(i)
        b.w('-t" style="width:')
        b.w_int(n.w if n.w != 0 else 560)
        b.w('px"><div class="dialog-head"><h3 id="n')
        b.w_int(i)
        b.w('-t">')
        b.w_esc(n.text)
        b.w('</h3><button type="button" class="dialog-close" title="Close" aria-label="Close"')
        b.w_hx_common_second(sid, i, 1)
        b.w('>✕</button></div><div class="dialog-body">')
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div></div></div>")
        return

    var a11y = explicit_name(n)

    if kind == TEXT:
        var cls = String("text title") if n.style == TITLE else (String("text headline") if n.style == HEADLINE else (String("text caption") if n.style == CAPTION else String("text")))
        if n.value == 1:
            cls += " tone-warn"
        elif n.value == 2:
            cls += " tone-good"
        elif n.value == 3:
            cls += " tone-strong"
        elif n.value == 4:
            cls += " tone-accent"
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var tag = String("h1") if n.style == TITLE else (String("h3") if n.style == HEADLINE else String("p"))
        b.w("<")
        b.w(tag)
        b.w_id(i)
        b.w(' data-kind="label"')
        _write_wrap_tail(b, n, cls, style, oob)
        b.w(">")
        b.w_esc(n.text)
        b.w("</")
        b.w(tag)
        b.w(">")
        return

    if kind == PARAGRAPH:
        var nruns = len(n.options) // 4
        var is_lead = n.value == 1 and nruns > 1
        var cls = String("text paragraph lead") if is_lead else String("text paragraph")
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<p")
        b.w_id(i)
        b.w(' data-kind="paragraph"')
        _write_wrap_tail(b, n, cls, style, oob)
        b.w(">")
        if is_lead:
            _write_paragraph_run(b, n.options[0], n.options[1], n.options[2], n.options[3], i, 0, n.msg, sid)
            b.w('<span class="rest">')
            for k in range(1, nruns):
                _write_paragraph_run(b, n.options[4 * k], n.options[4 * k + 1], n.options[4 * k + 2], n.options[4 * k + 3], i, k, n.msg, sid)
            b.w("</span>")
        else:
            for k in range(nruns):
                _write_paragraph_run(b, n.options[4 * k], n.options[4 * k + 1], n.options[4 * k + 2], n.options[4 * k + 3], i, k, n.msg, sid)
        b.w("</p>")
        return

    if kind == BUTTON:
        var bcls = _button_cls(n.style)
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var is_icon_only = n.style == ICON_ONLY or n.style == ICON_ON
        var is_tool = n.style == TOOL or n.style == TOOL_ON or n.style == TOOL_INLINE or n.style == TOOL_INLINE_ON

        # FileSaver
        if n.msg2 != 0 and len(n.options) >= 3 and n.options[1] == "save":
            var has_svg = n.hint != "" and _lookup_icon(n.hint) != ""
            var cls = "button saver " + bcls + (" with-icon" if has_svg else "")
            b.w("<button")
            b.w_id(i)
            b.w(' data-kind="button" hx-post="/save/')
            b.w_attr_val(sid)
            b.w('" hx-vals=\'{"n":')
            b.w_int(i)
            b.w('}\' hx-include="#mojoui-v" hx-target="body" hx-swap="none"')
            _write_wrap_tail(b, n, cls, style, oob, "", a11y)
            b.w(">")
            if has_svg:
                _ = _write_icon_svg(b, n.hint, 18)
            if is_icon_only and has_svg:
                b.w('<span class="sr-only">')
            else:
                b.w("<span>")
            b.w_esc(n.text)
            b.w("</span></button>")
            return

        # FilePicker (outer is <label>, inner <input type="file"> receives aria-label!)
        if n.msg2 != 0:
            var has_svg = n.hint != "" and _lookup_icon(n.hint) != ""
            var cls = "button picker " + bcls + (" with-icon" if (has_svg and not is_tool) else "")
            var accept = n.options[0] if len(n.options) > 0 else String("")
            b.w("<label")
            b.w_id(i)
            b.w(' data-kind="button" tabindex="0"')
            _write_wrap_tail(b, n, cls, style, oob)
            b.w(">")
            if has_svg:
                _ = _write_icon_svg(b, n.hint, 18)
            if is_icon_only and has_svg:
                b.w('<span class="sr-only">')
            else:
                b.w("<span>")
            b.w_esc(n.text)
            b.w('</span><input type="file" name="file"')
            b.w_attr_opt("accept", accept)
            b.w(' class="picker-input" data-kind="picker"')
            b.w_attr("data-title", n.text)
            b.w(' hx-post="/upload/')
            b.w_attr_val(sid)
            b.w('" hx-encoding="multipart/form-data" hx-trigger="change" hx-target="body" hx-swap="none" hx-vals=\'{"n":')
            b.w_int(i)
            b.w('}\' hx-include="#mojoui-v"')
            b.w_attr_opt("aria-label", a11y)
            b.w("></label>")
            return

        # Regular Button
        var disabled = n.value == 1
        if is_tool:
            b.w("<button")
            b.w_id(i)
            b.w(' data-kind="button"')
            b.w_bool("disabled", disabled)
            b.w_hx_common(sid, i)
            _write_wrap_tail(b, n, bcls, style, oob, "", a11y)
            b.w(">")
            _ = _write_icon_svg(b, n.hint, 18)
            b.w("<span>")
            b.w_esc(n.text)
            b.w("</span></button>")
            return
        if n.hint == "":
            b.w("<button")
            b.w_id(i)
            b.w(' data-kind="button"')
            b.w_bool("disabled", disabled)
            b.w_hx_common(sid, i)
            _write_wrap_tail(b, n, bcls, style, oob, "", a11y)
            b.w(">")
            b.w_esc(n.text)
            b.w("</button>")
            return
        if is_icon_only:
            b.w("<button")
            b.w_id(i)
            b.w(' data-kind="button"')
            b.w_bool("disabled", disabled)
            b.w_hx_common(sid, i)
            _write_wrap_tail(b, n, bcls, style, oob, n.text, a11y)
            b.w(">")
            _ = _write_icon_svg(b, n.hint, 18)
            b.w('<span class="sr-only">')
            b.w_esc(n.text)
            b.w("</span></button>")
            return
        var cls_icon = bcls + " with-icon"
        b.w("<button")
        b.w_id(i)
        b.w(' data-kind="button"')
        b.w_bool("disabled", disabled)
        b.w_hx_common(sid, i)
        _write_wrap_tail(b, n, cls_icon, style, oob, "", a11y)
        b.w(">")
        _ = _write_icon_svg(b, n.hint, 18)
        b.w("<span>")
        b.w_esc(n.text)
        b.w("</span></button>")
        return

    if kind == FIELD:
        var editor = n.value == 1 or n.value == 3
        var secret = n.style == FIELD_SECRET
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w('<form enctype="multipart/form-data"')
        b.w_id(i)
        b.w_hx_common_second(sid, i, 1)
        b.w(' hx-sync="this:queue all"')
        _write_wrap_tail(b, n, "field", style, oob)
        b.w('><input type="')
        b.w("password" if secret else "text")
        b.w('" name="text"')
        b.w_attr("value", n.text)
        b.w_attr("placeholder", n.hint)
        b.w(' data-kind="field"')
        if editor:
            b.w(' class="cell-editor" data-focus="')
            b.w("end" if n.value == 3 else "select")
            b.w_byte(34)
        if n.size != 0:
            b.w(' data-cancel="/e/')
            b.w_attr_val(sid)
            b.w_byte(34)
            b.w_attr_int("data-node", i)
        b.w(' autocomplete="off"')
        b.w_bool("autofocus", focus == i or n.value == 1)
        b.w(' hx-trigger="input" hx-sync="closest form:queue all"')
        b.w_hx_common_second(sid, i, 0)
        b.w_attr_opt("aria-label", a11y)
        b.w("></form>")
        return

    if kind == TOGGLE:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var cls = String("toggle check") if n.style == 1 else String("toggle")
        b.w("<label")
        b.w_id(i)
        b.w(' data-kind="toggle"')
        if n.style == 1:
            b.w(' data-check="1"')
        _write_wrap_tail(b, n, cls, style, oob)
        b.w('><input type="checkbox" name="on"')
        b.w_bool("checked", n.value != 0)
        b.w(' hx-trigger="change"')
        b.w_hx_common(sid, i)
        b.w_attr_opt("aria-label", a11y)
        b.w("><span>")
        b.w_esc(n.text)
        b.w("</span></label>")
        return

    if kind == DROPDOWN:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w('<select name="number"')
        b.w_id(i)
        b.w(' data-kind="dropdown" hx-trigger="change"')
        b.w_hx_common(sid, i)
        _write_wrap_tail(b, n, "", style, oob, "", a11y)
        b.w(">")
        for j in range(len(n.options)):
            b.w('<option value="')
            b.w_int(j)
            b.w_byte(34)
            b.w_bool("selected", j == n.value)
            b.w(">")
            b.w_esc(n.options[j])
            b.w("</option>")
        b.w("</select>")
        return

    if kind == SLIDER:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w('<input type="range" min="0" max="100"')
        b.w_attr_int("value", n.value)
        b.w(' name="number"')
        b.w_id(i)
        b.w(' data-kind="slider" hx-trigger="input changed delay:60ms"')
        b.w_hx_common(sid, i)
        _write_wrap_tail(b, n, "", style, oob, "", a11y)
        b.w(">")
        return

    if kind == PROGRESS:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<progress")
        b.w_attr_int("value", n.value)
        b.w(' max="100"')
        b.w_id(i)
        b.w(' data-kind="progress"')
        _write_wrap_tail(b, n, "", style, oob, "", a11y)
        b.w("></progress>")
        return

    if kind == IMAGE:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var ver = img_vers.get(i, 0)
        b.w('<img src="/img/')
        b.w_attr_val(sid)
        b.w_byte(47)
        b.w_int(i)
        b.w("?v=")
        b.w_int(shape)
        b.w_byte(46)
        b.w_int(ver)
        b.w_byte(34)
        b.w_attr_int("width", n.spacing)
        b.w_attr_int("height", n.size)
        b.w_id(i)
        b.w(' data-kind="image" alt=""')
        if n.msg != 0:
            b.w(' tabindex="0" hx-trigger="click, keyup[key==\'Enter\']"')
            b.w_hx_common(sid, i)
            _write_wrap_tail(b, n, "image tappable", style, oob, "", a11y, "button")
        else:
            _write_wrap_tail(b, n, "image", style, oob, "", a11y)
        b.w(">")
        return

    if kind == SEGMENTED or kind == TABS or kind == RADIO:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var kind_name = String("segmented") if kind == SEGMENTED else (String("tabs") if kind == TABS else String("radio"))
        var group = "g" + String(shape) + "-" + String(i)
        b.w("<div")
        b.w_id(i)
        b.w(' role="radiogroup"')
        b.w_attr_raw("data-kind", kind_name)
        b.w_attr_raw("data-group", group)
        _write_wrap_tail(b, n, kind_name, style, oob, "", a11y)
        b.w(">")
        for j in range(len(n.options)):
            b.w('<label><input type="radio"')
            b.w_attr_raw("name", group)
            b.w_attr_int("value", j)
            b.w_bool("checked", j == n.value)
            b.w(' hx-trigger="change"')
            b.w_hx_common_number(sid, i, j)
            b.w("><span>")
            b.w_esc(n.options[j])
            b.w("</span></label>")
        b.w("</div>")
        return

    if kind == TEXTAREA:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w('<textarea name="text"')
        b.w_attr("placeholder", n.hint)
        b.w_id(i)
        b.w(' data-kind="textarea"')
        b.w_attr_int("rows", max(n.size // 24, 2))
        b.w_bool("autofocus", focus == i)
        b.w(' hx-trigger="input" hx-sync="this:queue all"')
        b.w_hx_common(sid, i)
        _write_wrap_tail(b, n, "", style, oob, "", a11y)
        b.w(">")
        b.w_esc(n.text)
        b.w("</textarea>")
        return

    if kind == ALERT:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        if not n.hidden:
            b.w(" hidden")
        _write_wrap_tail(b, n, "", style, oob)
        b.w("></div>")
        return

    if kind == NAVBAR:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<header")
        b.w_id(i)
        b.w(' data-kind="nav" data-back="')
        b.w("1" if n.msg != 0 else "0")
        b.w_byte(34)
        _write_wrap_tail(b, n, "nav", style, oob)
        b.w(">")
        if n.msg != 0:
            b.w('<button data-kind="navback"')
            b.w_hx_common(sid, i)
            b.w(">‹ Back</button>")
        b.w("<h2>")
        b.w_esc(n.text)
        b.w("</h2></header>")
        return

    if kind == DATE:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w('<input type="date" name="text"')
        b.w_attr("value", n.text)
        b.w_id(i)
        b.w(' data-kind="date" hx-trigger="change"')
        b.w_hx_common(sid, i)
        _write_wrap_tail(b, n, "", style, oob, "", a11y)
        b.w(">")
        return

    if kind == ICON:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var sz = n.size if n.size != 0 else 24
        b.w("<span")
        b.w_id(i)
        b.w(' data-kind="icon"')
        b.w_attr("data-icon", n.text)
        b.w(' aria-hidden="true"')
        _write_wrap_tail(b, n, "icon", style, oob)
        b.w(">")
        _ = _write_icon_svg(b, n.text, sz)
        b.w("</span>")
        return

    if kind == GRID:
        var cols_n = max(n.value, 1)
        var base_style: String
        if len(n.options) > 0:
            var cols = String("")
            for k in range(len(n.options)):
                if k > 0:
                    cols += " "
                var x: Int
                try:
                    x = atol(n.options[k])
                except:
                    x = 1
                cols += "minmax(0, " + String(x) + "fr)"
            base_style = "grid-template-columns:" + cols + ";gap:" + String(n.spacing) + "px;justify-items:stretch;align-items:stretch"
        elif n.style == 1:
            var cols = ("repeat(" + String(n.value - 1) + ", max-content) " if n.value > 1 else String("")) + "minmax(0, 1fr)"
            base_style = "grid-template-columns:" + cols + ";gap:" + String(n.spacing) + "px;justify-items:start;align-items:center"
        else:
            base_style = "grid-template-columns:repeat(" + String(n.value) + ", minmax(0, 1fr));gap:" + String(n.spacing) + "px"
        var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="grid"')
        b.w_attr_int("data-columns", n.value)
        _write_wrap_tail(b, n, "grid", style, oob)
        b.w(">")
        var align_e = n.hint == "E"
        for k in range(len(n.children)):
            var c = n.children[k]
            var is_end = align_e and (k % cols_n == cols_n - 1)
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, is_end)
        b.w("</div>")
        return

    if kind == LAZYLIST:
        var row_h = n.spacing if n.spacing != 0 else 48
        var base_style = "height:" + String(n.size) + "px"
        var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="list"')
        b.w_attr_int("data-row-height", row_h)
        b.w(' hx-post="/rows/')
        b.w_attr_val(sid)
        b.w_byte(47)
        b.w_int(i)
        b.w('" hx-trigger="scroll throttle:60ms, scroll delay:150ms" hx-target="#rows')
        b.w_int(i)
        b.w('" hx-swap="outerHTML" hx-sync="this:replace" hx-include="#mojoui-v"')
        _write_wrap_tail(b, n, "lazylist", style, oob)
        b.w(">")
        var top = list_tops.get(i, 0)
        write_rows_div(b, v, app, i, sid, top, False)
        b.w("</div>")
        return

    if kind == BOARD:
        var free = _free_board(n)
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var outer_cls = String("board-scroll free-scroll") if free else String("board-scroll")
        b.w("<div")
        b.w_id(i)
        _write_wrap_tail(b, n, outer_cls, style, oob)
        b.w('><div class="')
        b.w("board free" if free else "board")
        b.w('" id="n')
        b.w_int(i)
        b.w('-board" data-kind="board"')
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        if n.hint != "":
            b.w(' data-hold="1"')
        var zm = _board_zoom(n.text)
        if free:
            b.w_attr_int("data-zoom", zm)
        b.w(' style="width:')
        b.w_int(n.spacing)
        b.w("px;height:")
        b.w_int(n.size)
        b.w("px")
        if free:
            b.w(";zoom:")
            b.w(_zoom_css(zm))
        b.w('">')
        for k in range(len(n.children)):
            var c = n.children[k]
            ref ch = v.nodes[c]
            b.w('<div class="object" data-kind="object"')
            b.w_attr_int("data-index", k)
            b.w_attr("data-tag", ch.name)
            b.w_attr_int("data-x", ch.x)
            b.w_attr_int("data-y", ch.y)
            b.w_attr_int("data-w", ch.w)
            b.w_attr_int("data-h", ch.h)
            b.w_attr_int("data-tone", _object_tone(v, parents, c))
            b.w(' style="left:')
            b.w_int(ch.x)
            b.w("px;top:")
            b.w_int(ch.y)
            b.w("px;width:")
            b.w_int(ch.w)
            b.w("px;height:")
            b.w_int(ch.h)
            b.w('px">')
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
            write_place_mark(b, v, parents, c, False)
            b.w("</div>")
        write_place_mark(b, v, parents, i, False)
        b.w("</div></div>")
        return

    if kind == TABLE:
        var cols = max(n.value, 1)
        var dense = n.style == 1 or n.style == 2
        var compact = n.style == 2
        var cls = (String("table dense compact") if compact else String("table dense")) if dense else String("table")
        var nkids = len(n.children)
        var nrows = (nkids - cols + cols - 1) // cols if nkids > cols else 0
        var sel_count = 0
        var sel_bytes = n.text.as_bytes()
        for k in range(len(sel_bytes)):
            if sel_bytes[k] == 49:  # '1'
                sel_count += 1
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<table")
        b.w_id(i)
        b.w(' data-kind="table"')
        b.w_attr_int("data-rows", nrows)
        b.w_attr_int("data-columns", cols)
        b.w_attr_int("data-selected", sel_count)
        _write_wrap_tail(b, n, cls, style, oob)
        b.w("><thead><tr>")
        var head_role = (String("table-head table-dense-head table-dense-compact-head") if compact else String("table-head table-dense-head")) if dense else String("table-head")
        var h_end = min(cols, nkids)
        for k in range(h_end):
            _write_table_cell(b, v, app, parents, True, i, n.children[k], k, head_role, compact, sid, shape, focus, origin, img_vers, list_tops)
        b.w("</tr></thead><tbody>")
        var r = 0
        var start = cols
        while start < nkids:
            var picked = r < len(sel_bytes) and sel_bytes[r] == 49
            var row_role = String("table-cell")
            if dense:
                row_role += " table-dense-cell"
            if compact:
                row_role += " table-dense-compact-cell"
            if picked:
                row_role += " table-selected"
            b.w('<tr class="sel">' if picked else "<tr>")
            var r_end = min(start + cols, nkids)
            for k in range(r_end - start):
                _write_table_cell(b, v, app, parents, False, i, n.children[start + k], k, row_role, compact, sid, shape, focus, origin, img_vers, list_tops)
            b.w("</tr>")
            r += 1
            start += cols
        b.w("</tbody></table>")
        return

    if kind == ROUTE:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="route"')
        b.w_attr("data-route", n.text if n.text != "" else String("/"))
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        if not n.hidden:
            b.w(" hidden")
        _write_wrap_tail(b, n, "", style, oob)
        b.w("></div>")
        return

    if kind == DRAG:
        var style = _compute_wrap_style(v, parents, i, "gap:0px;align-items:stretch", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' draggable="true" data-kind="drag"')
        b.w_attr("data-payload", n.text)
        _write_wrap_tail(b, n, "vstack drag", style, oob)
        b.w(">")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    if kind == DROP:
        var style = _compute_wrap_style(v, parents, i, "gap:0px;align-items:stretch", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="drop"')
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        if n.msg2 != 0:
            b.w(' data-files="1"')
        _write_wrap_tail(b, n, "vstack drop", style, oob)
        b.w(">")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    if kind == EMBED:
        if n.value <= 0:
            var style = _compute_wrap_style(v, parents, i, "gap:0px", grid_end)
            b.w("<div")
            b.w_id(i)
            b.w(' data-kind="embed"')
            _write_wrap_tail(b, n, "vstack embed", style, oob)
            b.w(">")
            for c in n.children:
                write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
            b.w("</div>")
            return
        if not is_web_url(n.text):
            var style = _compute_wrap_style(v, parents, i, "gap:0px", grid_end)
            b.w("<div")
            b.w_id(i)
            b.w(' data-kind="embed" data-refused="1"')
            _write_wrap_tail(b, n, "vstack embed", style, oob)
            b.w(">")
            for c in n.children:
                write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
            b.w("</div>")
            return
        var base_style = ("height:" + String(n.size) + "px") if n.size > 0 else String("flex:1 1 0;min-height:0")
        var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
        var sbx = _frame_sandbox(n, origin)
        var alw = _frame_allow(n)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="embed"')
        b.w_attr("data-url", n.text)
        _write_wrap_tail(b, n, "embed", style, oob)
        b.w("><iframe")
        b.w_attr("src", n.text)
        b.w_attr("title", n.text)
        b.w_attr("sandbox", sbx)
        b.w(' referrerpolicy="no-referrer"')
        b.w_attr_opt("allow", alw)
        b.w_attr_opt("aria-label", a11y)
        b.w("></iframe></div>")
        return

    if kind == WEBCOMP:
        var tag = n.hint
        var props = n.text if n.text != "" else String("{}")
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var wrole = String("group") if a11y != "" else String("")
        if not _is_widget_tag_web(tag):
            b.w("<div")
            b.w_id(i)
            b.w(' data-kind="webcomponent" data-refused="1"')
            _write_wrap_tail(b, n, "webcomponent", style, oob, "", a11y, wrole)
            b.w("></div>")
            return
        var ok = _is_json_object(props)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="webcomponent"')
        b.w_attr("data-widget", tag)
        b.w_attr_int("data-widget-id", n.value)
        b.w_attr("data-props", props if ok else String("{}"))
        if not ok:
            b.w(' data-refused="1"')
        _write_wrap_tail(b, n, "webcomponent", style, oob, "", a11y, wrole)
        b.w("></div>")
        return

    if kind == CLIPBOARD:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="clipboard"')
        b.w_attr_int("data-version", n.value)
        b.w_attr("data-text", n.text)
        if not n.hidden:
            b.w(" hidden")
        _write_wrap_tail(b, n, "", style, oob)
        b.w("></div>")
        return

    if kind == TOAST:
        var action = n.options[0] if len(n.options) > 0 else String("")
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="toast"')
        b.w_attr("data-title", n.text)
        b.w_attr("data-action", action)
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        b.w_attr_int("data-seconds", n.size if n.size != 0 else 6)
        b.w_attr_int("data-v", shape)
        b.w(' role="status"')
        _write_wrap_tail(b, n, "toast", style, oob)
        b.w('><span class="toast-text">')
        b.w_esc(n.text)
        b.w("</span>")
        if action != "":
            b.w('<button type="button" class="toast-action" data-action="1"')
            b.w_hx_common_second(sid, i, 0)
            b.w(">")
            b.w_esc(action)
            b.w("</button>")
        b.w('<button type="button" class="toast-close" aria-label="Close"')
        b.w_hx_common_second(sid, i, 1)
        b.w(">✕</button></div>")
        return

    if kind == POPOVER and n.style == 1:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        var spot = String("[")
        for k in range(len(n.options)):
            if k > 0:
                spot += ", "
            spot += json_string(n.options[k])
        spot += "]"
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="spotlight"')
        b.w_attr("data-title", n.hint)
        b.w_attr("data-spot", spot)
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        b.w_attr_int("data-v", shape)
        b.w(' role="dialog"')
        b.w_attr_opt("aria-label", n.hint)
        _write_wrap_tail(b, n, "spotlight", style, oob)
        b.w(">")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    if kind == POPOVER:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="popover"')
        b.w_attr("data-title", n.hint)
        b.w_attr("data-anchor", n.text)
        b.w_attr_int("data-x", n.x)
        b.w_attr_int("data-y", n.y)
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        b.w_attr_int("data-v", shape)
        b.w(' role="dialog"')
        _write_wrap_tail(b, n, "popover", style, oob)
        b.w(">")
        if n.hint != "":
            b.w('<h4 class="popover-title">')
            b.w_esc(n.hint)
            b.w("</h4>")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    if kind == MENUBAR:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="menubar" role="menubar"')
        _write_wrap_tail(b, n, "menubar", style, oob)
        b.w(">")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    if kind == MENU:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        if n.style == 1:
            b.w("<div")
            b.w_id(i)
            b.w(' data-kind="menu" data-title="context"')
            b.w_attr("data-anchor", n.text)
            b.w_attr_int("data-x", n.x)
            b.w_attr_int("data-y", n.y)
            b.w_attr_int("data-node", i)
            b.w_attr("data-sid", sid)
            b.w_attr_int("data-v", shape)
            _write_wrap_tail(b, n, "menu context open", style, oob)
            b.w('><div class="menu-items" role="menu">')
            for c in n.children:
                write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
            b.w("</div></div>")
            return
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="menu"')
        b.w_attr("data-title", n.text)
        _write_wrap_tail(b, n, "menu", style, oob)
        b.w('><button type="button" class="menu-title" data-toggle="1" aria-haspopup="menu">')
        b.w_esc(n.text)
        b.w('</button><div class="menu-items" role="menu">')
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div></div>")
        return

    if kind == ITEM:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        if n.style == 1:
            b.w("<hr")
            b.w_id(i)
            b.w(' data-kind="item" data-sep="1"')
            _write_wrap_tail(b, n, "menu-sep", style, oob)
            b.w(">")
            return
        if n.style == 2:
            b.w("<div")
            b.w_id(i)
            b.w(' data-kind="item" data-label="1"')
            _write_wrap_tail(b, n, "menu-label", style, oob)
            b.w(">")
            b.w_esc(n.text)
            b.w("</div>")
            return
        var shortcut = n.options[0] if len(n.options) > 0 else String("")
        var flags = n.value
        var is_checked = (flags & _CHECKED) != 0
        var is_disabled = (flags & _DISABLED) != 0
        var is_danger = (flags & _DANGER) != 0
        if len(n.children) > 0:
            b.w("<div")
            b.w_id(i)
            _write_wrap_tail(b, n, "menu sub", style, oob)
            b.w('><button type="button" class="mi sub" data-kind="item"')
            b.w_attr("data-title", n.text)
            b.w(' data-submenu="1"')
            b.w_attr_opt("aria-label", a11y)
            b.w(">")
            if is_checked:
                _ = _write_icon_svg(b, "check", 15)
            elif n.hint != "":
                _ = _write_icon_svg(b, n.hint, 15)
            else:
                b.w('<span class="mi-blank"></span>')
            b.w('<span class="mi-title">')
            b.w_esc(n.text)
            b.w('</span><span class="mi-key">›</span></button><div class="menu-items" role="menu">')
            for c in n.children:
                write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
            b.w("</div></div>")
            return
        var cls = String("mi")
        if is_danger:
            cls += " danger"
        if is_checked:
            cls += " checked"
        b.w('<button type="button"')
        b.w_id(i)
        b.w(' data-kind="item"')
        b.w_attr("data-title", n.text)
        b.w_attr_opt("data-shortcut", shortcut)
        if is_checked:
            b.w(' data-checked="1"')
        b.w_bool("disabled", is_disabled)
        b.w(' role="menuitem" data-closes="1"')
        b.w_hx_common_second(sid, i, 0)
        _write_wrap_tail(b, n, cls, style, oob, "", a11y)
        b.w(">")
        if is_checked:
            _ = _write_icon_svg(b, "check", 15)
        elif n.hint != "":
            _ = _write_icon_svg(b, n.hint, 15)
        else:
            b.w('<span class="mi-blank"></span>')
        b.w('<span class="mi-title">')
        b.w_esc(n.text)
        b.w("</span>")
        if shortcut != "":
            b.w('<span class="mi-key">')
            b.w_esc(shortcut)
            b.w("</span>")
        b.w("</button>")
        return

    if kind == OVERLAY:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="overlay"')
        _write_wrap_tail(b, n, "overlay", style, oob)
        b.w(">")
        for k in range(len(n.children)):
            var c = n.children[k]
            if k == 0:
                b.w('<div class="overlay-base">')
                write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
                b.w("</div>")
            else:
                ref ch = v.nodes[c]
                var v_pin = String("end") if ch.y == END else String("start")
                if ch.x == STRETCH:
                    b.w('<div class="band v-')
                    b.w(v_pin)
                    b.w('">')
                    write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
                    b.w("</div>")
                else:
                    var h_pin = String("start") if ch.x == START else (String("end") if ch.x == END else String("center"))
                    b.w('<div class="island h-')
                    b.w(h_pin)
                    b.w(" v-")
                    b.w(v_pin)
                    if ch.fills and ch.grows:
                        b.w(" cover")
                    b.w('">')
                    write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
                    b.w("</div>")
        b.w("</div>")
        return

    if kind == CANVAS:
        var sized_w = n.w != 0 or n.width_from_parent
        var sized_h = n.h != 0 or n.height_from_parent
        var base_style = String("")
        if not sized_w:
            base_style += "width:320px"
        if not sized_h:
            if base_style != "":
                base_style += ";"
            base_style += "height:240px"
        if n.size == 2:
            if base_style != "":
                base_style += ";"
            base_style += "pointer-events:none"
        var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
        b.w("<div")
        b.w_id(i)
        b.w(' data-kind="canvas"')
        b.w_attr_int("data-node", i)
        b.w_attr("data-sid", sid)
        if n.size == 1:
            b.w(' data-keys="1"')
        if n.size == 2:
            b.w(' data-passthrough="1"')
        if n.text == "hover":
            b.w(' data-hover="1"')
        if n.size == 2 or n.size == 3:
            b.w(' data-clear="1"')
        if n.spacing == 1:
            b.w(' data-scroll="pan"')
        if n.spacing == 2:
            b.w(' data-taps="1"')
        _write_wrap_tail(b, n, "canvas", style, oob)
        b.w('><canvas role="img"')
        b.w_attr_opt("aria-label", a11y)
        b.w("></canvas>")
        write_canvas_meta(b, n, i, False)
        b.w("</div>")
        return

    if kind == DIVIDER:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<hr")
        b.w_id(i)
        _write_wrap_tail(b, n, "vertical" if n.value == 1 else String(""), style, oob)
        b.w(">")
        return

    if kind == SPACER:
        var style = _compute_wrap_style(v, parents, i, "", grid_end)
        b.w("<div")
        b.w_id(i)
        _write_wrap_tail(b, n, "spacer", style, oob)
        b.w("></div>")
        return

    if kind == SCROLL:
        var base_style = ("max-height:" + String(n.size) + "px") if n.size > 0 else String("")
        var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
        b.w("<div")
        b.w_id(i)
        if n.value == 1:
            b.w(' data-pin="1"')
        b.w_attr_opt("data-keep", n.hint)
        _write_wrap_tail(b, n, "scroll", style, oob)
        b.w(">")
        for c in n.children:
            write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
        b.w("</div>")
        return

    # VSTACK / HSTACK
    var base_cls = String("hstack")
    if kind == VSTACK:
        if n.style == 1:
            base_cls = "vstack card"
        elif n.style == 2:
            base_cls = "vstack card warn"
        elif n.style == 3:
            base_cls = "vstack card good"
        else:
            base_cls = "vstack"
    var base_style = "gap:" + String(n.spacing) + "px"
    var style = _compute_wrap_style(v, parents, i, base_style, grid_end)
    b.w("<div")
    b.w_id(i)
    _write_wrap_tail(b, n, base_cls, style, oob)
    b.w(">")
    for c in n.children:
        write_node(b, v, app, parents, c, sid, shape, focus, origin, img_vers, list_tops, False, False)
    b.w("</div>")


def _parse_int_map(raw: String) -> Dict[Int, Int]:
    var out = Dict[Int, Int]()
    if raw.byte_length() <= 2:
        return out^
    try:
        var j = Json.parse(raw)
        if j.kind(0) == J_OBJECT:
            for k in range(j.size(0)):
                out[atol(j.key(0, k))] = j.number(j.at(0, k))
    except:
        pass
    return out^


def write_btn_snap(mut b: HtmlBuf, v: View):
    """Compact JSON snapshot of tagged, non-hidden, non-msg2 buttons `[[idx, name, msg, text], ...]` for mid-rebuild click rescue."""
    b.w_byte(91)  # [
    var first = True
    for i in range(len(v.nodes)):
        ref n = v.nodes[i]
        if n.kind == BUTTON and n.name != "" and n.msg != 0 and n.msg2 == 0 and not n.hidden:
            if not first:
                b.w_byte(44)
            first = False
            b.w_byte(91)
            b.w_int(i)
            b.w_byte(44)
            b.w(json_string(n.name))
            b.w_byte(44)
            b.w_int(n.msg)
            b.w_byte(44)
            b.w(json_string(n.text))
            b.w_byte(93)
    b.w_byte(93)  # ]


def _cp_len(s: String) -> Int:
    """UTF-8 codepoint count (matches Python `len(str)` for length-prefixed framing with zero delimiter collisions)."""
    var sp = s.as_bytes()
    var count = 0
    for i in range(len(sp)):
        if (sp[i] & 0xC0) != 0x80:
            count += 1
    return count


def render_root_bundle[A: App](
    mut rt: Runtime[A], sid: String, shape: Int, focus: Int, origin: String,
    img_vers_json: String, list_tops_json: String,
) -> String:
    """Renders node 0 + all Alert overlays + metadata in one length-prefixed payload (immune to control bytes in text):
    `<full:0|1> <has_alerts:0|1> <cp_len(btns)> <cp_len(root)>\\n<btn_snap_json><root_html><overlay_html>`."""
    ref v = rt.shown
    var ncount = len(v.nodes)
    if ncount == 0:
        return "0 0 2 0\n[]"
    var parents = build_parents(v)
    var img_vers = _parse_int_map(img_vers_json)
    var list_tops = _parse_int_map(list_tops_json)
    var full = v.nodes[0].grows or v.nodes[0].fills
    var alerts = List[Int]()
    for i in range(ncount):
        if v.nodes[i].kind == ALERT:
            alerts.append(i)
    var b_btns = HtmlBuf(256)
    write_btn_snap(b_btns, v)
    var btns_s = b_btns^.finish()
    var b_root = HtmlBuf(ncount * 192 + 256)
    write_node(b_root, rt.shown, rt.app, parents, 0, sid, shape, focus, origin, img_vers, list_tops, False, False)
    var root_s = b_root^.finish()
    var b_over = HtmlBuf(len(alerts) * 512)
    for idx in alerts:
        write_alert(b_over, v.nodes[idx], idx, sid)
    var over_s = b_over^.finish()
    var out = HtmlBuf(btns_s.byte_length() + root_s.byte_length() + over_s.byte_length() + 48)
    out.w("1 " if full else "0 ")
    out.w("1 " if len(alerts) > 0 else "0 ")
    out.w_int(_cp_len(btns_s))
    out.w_byte(32)
    out.w_int(_cp_len(root_s))
    out.w_byte(10)
    out.w(btns_s)
    out.w(root_s)
    out.w(over_s)
    return out^.finish()


def render_node_html[A: App](
    mut rt: Runtime[A], i: Int, sid: String, shape: Int, focus: Int, origin: String,
    img_vers_json: String, list_tops_json: String, oob: Bool,
) -> String:
    """Renders node `i` (and its subtree) to HTML, checking parent GRID 'E' alignment automatically."""
    ref v = rt.shown
    if i < 0 or i >= len(v.nodes):
        return ""
    var parents = build_parents(v)
    var img_vers = _parse_int_map(img_vers_json)
    var list_tops = _parse_int_map(list_tops_json)
    var grid_end = False
    var p = _parent_of(parents, i)
    if p >= 0 and v.nodes[p].kind == GRID and v.nodes[p].hint == "E":
        var cols_n = max(v.nodes[p].value, 1)
        for k in range(len(v.nodes[p].children)):
            if v.nodes[p].children[k] == i:
                grid_end = (k % cols_n == cols_n - 1)
                break
    var b = HtmlBuf(512)
    write_node(b, rt.shown, rt.app, parents, i, sid, shape, focus, origin, img_vers, list_tops, oob, grid_end)
    return b^.finish()


def render_rows_div_html[A: App](mut rt: Runtime[A], i: Int, sid: String, top: Int, oob: Bool) -> String:
    if i < 0 or i >= len(rt.shown.nodes) or rt.shown.nodes[i].kind != LAZYLIST:
        return ""
    var b = HtmlBuf(2048)
    write_rows_div(b, rt.shown, rt.app, i, sid, top, oob)
    return b^.finish()


def find_route_node[A: App](rt: Runtime[A]) -> Int:
    """Index of the first ROUTE node in the current screen, or -1."""
    ref nodes = rt.shown.nodes
    for i in range(len(nodes)):
        if nodes[i].kind == ROUTE:
            return i
    return -1


def find_rebuilt_button[A: App](rt: Runtime[A], name: String, msg: Int, text: String) -> Int:
    """Exact Mojo equivalent of web.py `match_rebuilt_button`'s search over current nodes: returns the unique matching
    tagged non-hidden non-msg2 BUTTON index, or -1 if an ALERT is up or match is not unique."""
    ref nodes = rt.shown.nodes
    for i in range(len(nodes)):
        if nodes[i].kind == ALERT:
            return -1
    var hit = -1
    for i in range(len(nodes)):
        ref n = nodes[i]
        if n.kind == BUTTON and n.msg2 == 0 and not n.hidden and n.name == name and n.msg == msg and n.text == text:
            if hit >= 0:
                return -1  # ambiguous
            hit = i
    return hit


def node_meta_json[A: App](rt: Runtime[A], i: Int) -> String:
    """O(1) hot-path metadata for node `i` (avoids calling `view()` on events/patches/frames)."""
    ref nodes = rt.shown.nodes
    if i < 0 or i >= len(nodes):
        return '{"ok":false}'
    ref n = nodes[i]
    return (
        '{"ok":true,"n":' + String(len(nodes))
        + ',"kind":' + String(n.kind)
        + ',"msg":' + String(n.msg)
        + ',"msg2":' + String(n.msg2)
        + ',"value":' + String(n.value)
        + ',"size":' + String(n.size)
        + ',"style":' + String(n.style)
        + ',"text":' + json_string(n.text)
        + ',"hint":' + json_string(n.hint)
        + ',"grows":' + ("true" if n.grows else "false")
        + ',"fills":' + ("true" if n.fills else "false")
        + "}"
    )


def _is_no_partial_kind(kind: Int) -> Bool:
    return (kind == ALERT or kind == DIALOG or kind == TOAST or kind == POPOVER
            or kind == MENU or kind == LAZYLIST or kind == WEBCOMP or kind == ROUTE)


def _is_partial_container(kind: Int) -> Bool:
    return kind == VSTACK or kind == HSTACK or kind == SCROLL or kind == GRID


def _is_no_shift_kind(kind: Int) -> Bool:
    return kind == BOARD or kind == TABLE or kind == OVERLAY or kind == DROP or kind == IMAGE


def check_partial_json[A: App](
    rt: Runtime[A], had_alerts: Bool, root_full: Bool,
    kept_json: String, resync_json: String, patches_json: String,
) -> String:
    """Exact Mojo equivalent of web.py `can_partial()` — zero `view()` JSON serialization."""
    ref nodes = rt.shown.nodes
    var ncount = len(nodes)
    if ncount == 0 or had_alerts:
        return "0"
    if (nodes[0].grows or nodes[0].fills) != root_full:
        return "0"
    for i in range(ncount):
        if _is_no_partial_kind(nodes[i].kind):
            return "0"
    try:
        var jk = Json.parse(kept_json)
        if jk.size(0) != ncount or jk.number(jk.at(0, 0)) != 0:
            return "0"
        for k in range(ncount):
            var old_k = jk.number(jk.at(0, k))
            var kind = nodes[k].kind
            if old_k < 0 and kind == CLIPBOARD:
                return "0"
            if old_k >= 0 and old_k != k and _is_no_shift_kind(kind):
                return "0"
        var jr = Json.parse(resync_json)
        var resync_mask = List[Bool](length=ncount, fill=False)
        for r in range(jr.size(0)):
            var j = jr.number(jr.at(0, r))
            if j < 0 or j >= ncount:
                return "0"
            var kind = nodes[j].kind
            if not _is_partial_container(kind) or (kind == GRID and nodes[j].hint == "E"):
                return "0"
            resync_mask[j] = True
        var jp = Json.parse(patches_json)
        for p in range(jp.size(0)):
            var po = jp.at(0, p)
            var op = jp.number(jp.get(po, "op"))
            if op == 6 or op == 7 or op == 9:  # SET_PLACE, SET_SIZE, SET_TONES
                return "0"
            var pi = jp.number(jp.get(po, "node"))
            if pi < 0 or pi >= ncount or resync_mask[pi]:
                return "0"
            var kind = nodes[pi].kind
            if kind == BOARD or kind == LAZYLIST or kind == WEBCOMP or kind == CLIPBOARD:
                return "0"
        return "1"
    except:
        return "0"


def render_partial_bundle[A: App](
    mut rt: Runtime[A], sid: String, shape: Int, origin: String,
    kept_json: String, resync_json: String, patches_json: String,
    img_vers_json: String, list_tops_json: String,
    ev_node: Int, ev_text: String, ev_number: Int,
) raises -> String:
    """Builds the exact `build_partial` payload (`sync`, `upd`, `set_images`, `btns`) in Mojo without `view()`."""
    ref nodes = rt.shown.nodes
    var ncount = len(nodes)
    var parents = build_parents(rt.shown)
    var img_vers = _parse_int_map(img_vers_json)
    var list_tops = _parse_int_map(list_tops_json)
    var jk = Json.parse(kept_json)
    var kept = List[Int](capacity=ncount)
    for k in range(ncount):
        kept.append(jk.number(jk.at(0, k)))
    var jr = Json.parse(resync_json)
    var jp = Json.parse(patches_json)

    var b = HtmlBuf(2048)
    b.w('{"sync":[')
    for r in range(jr.size(0)):
        if r > 0:
            b.w_byte(44)
        var j = jr.number(jr.at(0, r))
        b.w_byte(91)
        b.w_int(j)
        b.w(',[')
        var first_c = True
        for c in nodes[j].children:
            if not first_c:
                b.w_byte(44)
            first_c = False
            if kept[c] >= 0:
                b.w_int(c)
            else:
                var cb = HtmlBuf(512)
                write_node(cb, rt.shown, rt.app, parents, c, sid, shape, -1, origin, img_vers, list_tops, False, False)
                b.w(json_string(cb^.finish()))
        b.w("]]")
    b.w('],"set_images":[')
    var changed = List[Int]()
    var seen_chg = List[Bool](length=ncount, fill=False)
    var first_img = True
    for p in range(jp.size(0)):
        var po = jp.at(0, p)
        var i = jp.number(jp.get(po, "node"))
        var op = jp.number(jp.get(po, "op"))
        if i < 0 or i >= ncount or kept[i] < 0:
            continue
        ref target = nodes[i]
        if op == 4:  # SET_IMAGE
            var nv = img_vers.get(i, 0) + 1
            img_vers[i] = nv
            if not first_img:
                b.w_byte(44)
            first_img = False
            b.w_int(i)
        var is_text_echo = op == 1 and (target.kind == FIELD or target.kind == TEXTAREA or target.kind == DATE) and target.text == ev_text
        var is_val_echo = op == 3 and (target.kind == TOGGLE or target.kind == SLIDER or target.kind == DROPDOWN or target.kind == SEGMENTED or target.kind == RADIO or target.kind == TABS) and target.value == ev_number
        var echo = (i == ev_node) and (is_text_echo or is_val_echo)
        if (op != 2 or target.kind == CANVAS) and not echo and not seen_chg[i]:
            seen_chg[i] = True
            changed.append(i)
    b.w('],"upd":[')
    for idx in range(len(changed)):
        if idx > 0:
            b.w_byte(44)
        var i = changed[idx]
        b.w_byte(91)
        if nodes[i].kind == CANVAS:
            b.w('"n')
            b.w_int(i)
            b.w('-meta",')
            var cb = HtmlBuf(192)
            write_canvas_meta(cb, nodes[i], i, False)
            b.w(json_string(cb^.finish()))
        else:
            b.w('"n')
            b.w_int(i)
            b.w('",')
            var grid_end = False
            var par = _parent_of(parents, i)
            if par >= 0 and nodes[par].kind == GRID and nodes[par].hint == "E":
                var cols_n = max(nodes[par].value, 1)
                for k in range(len(nodes[par].children)):
                    if nodes[par].children[k] == i:
                        grid_end = (k % cols_n == cols_n - 1)
                        break
            var cb = HtmlBuf(512)
            write_node(cb, rt.shown, rt.app, parents, i, sid, shape, -1, origin, img_vers, list_tops, False, grid_end)
            b.w(json_string(cb^.finish()))
        b.w_byte(93)
    b.w('],"btns":')
    write_btn_snap(b, rt.shown)
    b.w_byte(125)
    return b^.finish()


def render_patches_bundle[A: App](
    mut rt: Runtime[A], sid: String, shape: Int, origin: String,
    patches_json: String, img_vers_json: String, list_tops_json: String,
    ev_node: Int, ev_text: String, ev_number: Int,
) raises -> String:
    """Renders non-rebuild `changes_of` OOB HTML directly in Mojo without `view()`.
    Length-prefixed header (immune to control bytes in text):
    `<cp_len(imgs)> <cp_len(btns)>\\n<set_images_json><btn_snap_json><oob_html>`."""
    ref nodes = rt.shown.nodes
    var ncount = len(nodes)
    var parents = build_parents(rt.shown)
    var img_vers = _parse_int_map(img_vers_json)
    var list_tops = _parse_int_map(list_tops_json)
    var changed = List[Int]()
    var seen_chg = List[Bool](length=ncount, fill=False)
    var moved = HtmlBuf(256)
    var img_bumps = List[Int]()
    var jp = Json.parse(patches_json)
    for p in range(jp.size(0)):
        var po = jp.at(0, p)
        var i = jp.number(jp.get(po, "node"))
        var op = jp.number(jp.get(po, "op"))
        if i < 0 or i >= ncount:
            continue
        ref target = nodes[i]
        if op == 4:  # SET_IMAGE
            img_vers[i] = img_vers.get(i, 0) + 1
            img_bumps.append(i)
        var par = _parent_of(parents, i)
        if op == 7 and par >= 0 and _free_board(nodes[par]):  # SET_SIZE on free card -> SET_PLACE
            op = 6
        elif op == 7:
            var cur = par
            var inside = False
            while cur >= 0:
                var q = _parent_of(parents, cur)
                if q >= 0 and _free_board(nodes[q]):
                    inside = True
                    break
                cur = q
            if inside:
                write_size_mark(moved, rt.shown, i, shape)
                continue
        if op == 6 or ((op == 3 or op == 1) and target.kind == BOARD):  # SET_PLACE or Board value/text
            write_place_mark(moved, rt.shown, parents, i, True)
            continue
        if op == 9:  # SET_TONES
            for c in target.children:
                write_place_mark(moved, rt.shown, parents, c, True)
            continue
        var is_text_echo = op == 1 and (target.kind == FIELD or target.kind == TEXTAREA or target.kind == DATE) and target.text == ev_text
        var is_val_echo = op == 3 and (target.kind == TOGGLE or target.kind == SLIDER or target.kind == DROPDOWN or target.kind == SEGMENTED or target.kind == RADIO or target.kind == TABS) and target.value == ev_number
        var echo = (i == ev_node) and (is_text_echo or is_val_echo)
        if (op != 2 or target.kind == CANVAS) and not echo and not seen_chg[i]:
            seen_chg[i] = True
            changed.append(i)

    var b_imgs = HtmlBuf(64)
    b_imgs.w_byte(91)
    for k in range(len(img_bumps)):
        if k > 0:
            b_imgs.w_byte(44)
        b_imgs.w_int(img_bumps[k])
    b_imgs.w_byte(93)
    var imgs_s = b_imgs^.finish()

    var b_btns = HtmlBuf(256)
    write_btn_snap(b_btns, rt.shown)
    var btns_s = b_btns^.finish()

    var b_html = HtmlBuf(1024)
    for i in changed:
        if nodes[i].kind == LAZYLIST:
            continue
        if nodes[i].kind == CANVAS:
            write_canvas_meta(b_html, nodes[i], i, True)
        else:
            var grid_end = False
            var par = _parent_of(parents, i)
            if par >= 0 and nodes[par].kind == GRID and nodes[par].hint == "E":
                var cols_n = max(nodes[par].value, 1)
                for k in range(len(nodes[par].children)):
                    if nodes[par].children[k] == i:
                        grid_end = (k % cols_n == cols_n - 1)
                        break
            write_node(b_html, rt.shown, rt.app, parents, i, sid, shape, -1, origin, img_vers, list_tops, True, grid_end)
    for i in range(ncount):
        if nodes[i].kind == LAZYLIST:
            write_rows_div(b_html, rt.shown, rt.app, i, sid, list_tops.get(i, 0), True)
    var moved_s = moved^.finish()
    if moved_s.byte_length() > 0:
        b_html.w(moved_s)
    var html_s = b_html^.finish()

    var out = HtmlBuf(imgs_s.byte_length() + btns_s.byte_length() + html_s.byte_length() + 32)
    out.w_int(_cp_len(imgs_s))
    out.w_byte(32)
    out.w_int(_cp_len(btns_s))
    out.w_byte(10)
    out.w(imgs_s)
    out.w(btns_s)
    out.w(html_s)
    return out^.finish()
