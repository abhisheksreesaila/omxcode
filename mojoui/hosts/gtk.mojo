# Linux host: draws a mojoui View with real GTK4 widgets (styled by libadwaita).
#
# Test mode (used by scripts/check): MOJOUI_TEST="tap:Greet;type:Your name=Ada;
# submit:Your name;toggle:Notifications;select:0=Large;slide:0=70" drives the
# real widgets through their normal APIs (so their real signals fire), then
# prints each widget's state as GTK reports it and quits. The window isn't
# shown unless MOJOUI_SHOT=<file.png> asks GTK to render it to a PNG.
# (type/submit/enter/holdtext find a field by its hint, else by its tag: type:link=fleet.episode = telemetry.episode.)
# (tap:X finds the button titled X, else the one tagged X: the name an agent calls it by; else an Image(on_tap) tagged X.)

from mojoui.shared import arguments, exit_with
from mojoui.pastefile import paste_png_path, written_paste
from mojoui.look import look_gtk_css
from mojoui.gtkcss import for_this_gtk, SEGMENTS
from mojoui.procstat import proc_age_ms, rss_mb
from mojoui.shared import ensure_shared
from std.ffi import external_call, c_int, c_char, c_uint
from std.memory import Pointer, stack_allocation
from std.os import setenv as os_setenv
from std.memory.alloc import alloc, Layout

from mojoui.menus import items_text, CHECKED, DISABLED, DANGER
from mojoui.graphemes import typed_text
from mojoui.view import (
    CLIPBOARD, TABLE, ROUTE, DRAG, DROP, EMBED, WEBCOMP, PARAGRAPH, View, TEXT, BUTTON, VSTACK, HSTACK, SPACER, FIELD, TOGGLE, DROPDOWN, SLIDER, PROGRESS, DIVIDER, SCROLL, IMAGE,
    SEGMENTED, RADIO, TEXTAREA, ALERT, TABS, NAVBAR, DATE, ICON, GRID, LAZYLIST, CANVAS, BOARD, MENUBAR, MENU, ITEM, DIALOG, TOAST, POPOVER, SECONDARY, PAN, ZOOM, TAP, WHEEL, HOVER, IME_COMMIT, IME_PREEDIT, PASTE,
    START, CENTER, END, STRETCH, BETWEEN, AUTO, Node, CARD, CARD_WARN, CARD_GOOD,
    TITLE, HEADLINE, CAPTION, PROMINENT, DESTRUCTIVE, OVERLAY, PRESS, RELEASE, DOUBLE, SUBTLE, ICON_ONLY, ICON_ON, TOOL, TOOL_ON, TOOL_INLINE, TOOL_INLINE_ON, TOKEN, TOKEN_LIT, KEY, SHIFT, CTRL, ALT,
    BOARD_LIVE, BOARD_ZOOM, BOARD_VIEW, BOARD_PICK, HOVER, DIVIDER_VERTICAL, BUTTON_DISABLED,
)
from mojoui.a11y import audit, explicit_name, needs_name, accessible_name
from mojoui.diff import Diff, Patch, diff, SET_TEXT, SET_VALUE, SET_IMAGE, SET_PLACE, SET_SIZE, SET_TIP, SET_TONES
from mojoui.boardlook import board_gtk_css
from mojoui.freeboard import handle_at, handle_cursor, handle_point, handle_of, handle_name, board_zoom, is_free, HANDLE_NONE, HANDLE_MOVE, NO_SNAP, FIRST_FRAME
from mojoui.app import App, Event, Runtime, ms, budget_from_env
from mojoui.transition import MORPH_FROM_SCALE, MORPH_SETTLE_MS, MORPH_SETTLE_GTK, fade_ease
from mojoui.canvas import Surface, rgba
from mojoui.png import encode_png
from mojoui.present import Presenter, gpu_canvas_gate, fcall
from mojoui.gpu2d_gl import GPU2D
from mojoui.gpu2d import build_batches, execute_cpu
from mojoui.gpu2d_backend import set_backend_name
from mojoui.gpu import GPU_BUILD
from mojoui.text import Font
from mojoui.scene import Scene, OP_RECT, OP_CIRCLE, OP_LINE, OP_TEXT, OP_FILL, OP_CLIP, OP_UNCLIP, OP_IMAGE, OP_POLY, OP_STROKE, OP_SHADOW, corner_rect
from std.collections import Dict, Set
from mojoui.icons_data import LUCIDE_NAMES, lucide_svg
from mojoui.theme import Palette, Theme, Look, hex_of, mix, build_surface_index
from mojoui.embed import is_web_url
from mojoui.webcomponent import is_widget_tag
from mojoui.json import json_string
from mojoui.actions import post_action, action_reply
from mojoui.view import NO_MSG, HOLD_MS, is_file_saver
from mojoui.view import FIELD_SECRET, CANVAS_TAPS
from mojoui.view import PASTE_FILE
from mojoui.systemask import SystemAsk, ASK_PICK, ASK_SAVE, ASK_PRINT, ASK_SHARE, ASK_FULLSCREEN, ASK_LOCATE, ASK_OPEN_URL, ASK_COPY, ASK_NOTIFY, ASK_UNNOTIFY, maps_link
from mojoui.libc import getpid as _getpid
from mojoui.hosts.gtk_webview import (
    WebViews, Inbound, webviews_at, start as webviews_start, new_view, send as webview_send, probe as webview_probe, drop as webview_drop,
    take_message, theme_message, IN_EVENT, IN_REPLY, kill as webview_kill, show_instead,
)
from mojoui.bitmap import Bitmap
from mojoui.hosts.gtktree import tree_words
from mojoui.hosts.hangwatch import hang_watch, loop_wakes, loop_waits
from mojoui.hangmarks import begin as mark_begin, end as mark_end, MARK_BUILD, MARK_PART, MARK_PATCH
from mojoui.hosts.gtk_held import (
    Held, hold, same_view, HELD_MESSAGE, HELD_SEND, HELD_OPTION, HELD_FIELD, HELD_GESTURE, HELD_KEY, HELD_WORDS, HELD_CANCEL, HELD_CLICK, HELD_BOARD, HELD_LINK, HELD_SHORTCUT,
)
from mojoui.hosts.gtk_webview import facts_json, inspect as webview_inspect, wk
from mojoui.uijobs import wake_pipe, drain_wakes
from mojoui.wake import fx_wake_pipe
from mojoui.tray import TrayItem
from mojoui.geometry import register_rects
from mojoui.regions import regions, headline_in
from mojoui.hosts.devtools import DEVTOOLS
from mojoui.hosts.agent_link import listen_unix, accept_one, read_some, next_line, send_all, close_fd, link_error, MAX_LINE, LINE_NONE, LINE_BAD
from mojoui.hosts.web import view_to_json, control_event
from mojoui.json import Json
from mojoui.paragraph import pango_markup, link_href, runs_of
from mojoui.linebreak import css_breaks, plain_words, label_words
from std.math import log2, floor, ceil, sin
from std.time import perf_counter_ns, sleep
from mojoui.utf8 import whole_c_text

comptime G_APPLICATION_NON_UNIQUE = 32
comptime G_PRIORITY_DEFAULT = 0
comptime G_PRIORITY_DEFAULT_IDLE = 200
comptime FX_LATE_MS = 100  # the longest a reply that is in waits for the drawing (on_fx_late)
comptime HORIZONTAL = 0
comptime VERTICAL = 1
comptime ALIGN_CENTER = 3
comptime RTLD_DEFAULT = 0  # glibc
comptime NODE_KEY = "mojoui-node"
comptime DROP_FILES_KEY = "mojoui-drop-files"  # a DropTarget's box → its GtkDropTarget for files (on_file)
comptime DRAG_KEY = "mojoui-drag-source"  # a Draggable's box → its GtkDragSource
comptime DROP_KEY = "mojoui-drop-target"  # a DropTarget's box → its GtkDropTarget
comptime G_TYPE_STRING = 64  # G_TYPE_MAKE_FUNDAMENTAL(16)
comptime GDK_ACTION_COPY = 1


# ---------- small C helpers ----------

def c_str(addr: Int) -> String:
    """Copies a NUL-terminated C string into a Mojo String."""
    return whole_c_text(addr)  # (a picked file's name may be any bytes)


def getenv(name: String) -> String:
    var n = name
    return c_str(external_call["getenv", Int](n.as_c_string_span()))


def is_set(name: String) -> Bool:
    """Whether an environment variable is set at all (even to "")."""
    var n = name
    return external_call["getenv", Int](n.as_c_string_span()) != 0


def ccall[T: RegisterPassable = Int, *A: AnyType](name: String, *args: *A) -> T:
    """Calls a C function found at run time, with this call's argument types.
    (For functions we need with several signatures, e.g. g_signal_connect_data.)"""
    var n = name
    var addr = external_call["dlsym", Int](RTLD_DEFAULT, n.as_c_string_span())
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=addr)
    var f = Pointer(to=raw).unsafe_bitcast[def(*a: *A) thin abi("C") -> T]()[]
    return f(*args)


def toggle_groups() -> Bool:
    """Has this libadwaita AdwToggleGroup, GNOME's segmented control (1.7 on)? Looked up at run time, so one build links
    against older ones too (Ubuntu 24.04's 1.5, D-10610): Segmented and Tabs are then linked GtkToggleButtons."""
    var n = String("adw_toggle_group_new")
    return external_call["dlsym", Int](RTLD_DEFAULT, n.as_c_string_span()) != 0


def seg_set_active(w: Int, index: Int):
    """A Segmented's (or Tabs') chosen option, either build of it (toggle_groups)."""
    if toggle_groups():
        # index < 0 (none chosen, goal 106 C7: an A2UI ChoicePicker with no value): GTK_INVALID_LIST_POSITION, no toggle on
        _ = ccall("adw_toggle_group_set_active", w, c_uint(0xFFFFFFFF) if index < 0 else c_uint(index))
        return
    # Linked toggle buttons in one group. Turning a button on fires "toggled", and on_seg_button may then run the app's
    # update and redraw synchronously (outside writing(): a test step, a burst), which can free `w` and its buttons: so
    # only the chosen button is touched, last, and nothing after it (the group turns the others off; a button turned off
    # never reaches the app). index < 0 (none chosen): every button off, none on. (Review round 1.)
    var b = external_call["gtk_widget_get_first_child", Int](w)
    if index < 0:
        while b != 0:
            external_call["gtk_toggle_button_set_active", NoneType](b, c_int(0))
            b = external_call["gtk_widget_get_next_sibling", Int](b)
        return
    for _ in range(index):
        if b == 0:
            return
        b = external_call["gtk_widget_get_next_sibling", Int](b)
    if b != 0:
        external_call["gtk_toggle_button_set_active", NoneType](b, c_int(1))


def seg_active(w: Int) -> Int:
    """The chosen option's index, or -1 when none is (GTK_INVALID_LIST_POSITION; every linked button off)."""
    if toggle_groups():
        var at = ccall[c_uint]("adw_toggle_group_get_active", w)
        return -1 if at == c_uint(0xFFFFFFFF) else Int(at)
    var b = external_call["gtk_widget_get_first_child", Int](w)
    var j = 0
    while b != 0:
        if external_call["gtk_toggle_button_get_active", c_int](b) != 0:
            return j
        b = external_call["gtk_widget_get_next_sibling", Int](b)
        j += 1
    return -1


def seg_label(w: Int, index: Int) -> String:
    if toggle_groups():
        # AdwToggle *adw_toggle_group_get_toggle (AdwToggleGroup *, guint index): NULL past the end (or for
        # GTK_INVALID_LIST_POSITION, what get_active answers with nothing chosen); const char *adw_toggle_get_label
        # (AdwToggle *): may be NULL too (c_str gives ""). (Review round 1; libadwaita 1.7 isn't on the VM: unrun.)
        if index < 0:
            return ""
        var t = ccall("adw_toggle_group_get_toggle", w, c_uint(index))
        if t == 0:
            return ""
        return c_str(ccall("adw_toggle_get_label", t))
    if index < 0:
        return ""
    var b = external_call["gtk_widget_get_first_child", Int](w)
    for _ in range(index):
        if b != 0:
            b = external_call["gtk_widget_get_next_sibling", Int](b)
    return c_str(external_call["gtk_button_get_label", Int](b)) if b != 0 else String("")


def connect(obj: Int, signal: String, callback: def(Int, Int) thin abi("C"), data: Int):
    var s = signal
    _ = ccall("g_signal_connect_data", obj, s.as_c_string_span(), callback, data, 0, 0)


def connect3(obj: Int, signal: String, callback: def(Int, Int, Int) thin abi("C"), data: Int):
    var s = signal
    _ = ccall("g_signal_connect_data", obj, s.as_c_string_span(), callback, data, 0, 0)


def connect_any[F: AnyType](obj: Int, signal: String, callback: F, data: Int):
    """g_signal_connect for a callback of any C signature (doubles, return values…)."""
    var s = signal
    _ = ccall("g_signal_connect_data", obj, s.as_c_string_span(), callback, data, 0, 0)


def remove_class(widget: Int, name: String):
    var n = name
    external_call["gtk_widget_remove_css_class", NoneType](widget, n.as_c_string_span())


def set_tone(widget: Int, tone: Int):
    """A label's tone class (Text(…).tone()): one of mui-tone-warn/good/strong/accent, or none."""
    var names: List[String] = ["", "mui-tone-warn", "mui-tone-good", "mui-tone-strong", "mui-tone-accent"]
    var native: List[String] = ["", "warning", "success", "", "accent"]  # (libadwaita's own colours: the look with no theme)
    for k in range(1, 5):
        remove_class(widget, names[k])
        if native[k] != "":
            remove_class(widget, native[k])
    if 1 <= tone <= 4:
        add_class(widget, names[tone])
        if native[tone] != "":
            add_class(widget, native[tone])


def tone_of(widget: Int) -> String:
    """The tone a label shows (for the test report): "warn", "good", "strong", "accent" or ""."""
    var names: List[String] = ["warn", "good", "strong", "accent"]
    for n in names:
        var cls = "mui-tone-" + n
        if external_call["gtk_widget_has_css_class", c_int](widget, cls.as_c_string_span()) != 0:
            return n
    return ""


def add_class(widget: Int, name: String):
    var n = name
    external_call["gtk_widget_add_css_class", NoneType](widget, n.as_c_string_span())


comptime TONE_CLASSES: List[String] = ["", "mui-tone-dim", "mui-tone-lift", "mui-tone-source", "mui-tone-target", "mui-tone-focus"]


def board_clips(n: Node) -> Bool:
    """A Board whose children are held to their size (Board(clips=True)): a tiled one, or a free canvas (mojoui.freeboard)."""
    return n.text.startswith("clips")


def board_scale(n: Node) -> Float64:
    """How big a Board draws its page: a free canvas's zoom (mojoui.freeboard), else 1."""
    return Float64(board_zoom(n.text)) / 100.0 if is_free(n.text) else 1.0


def place_board_child(fixed: Int, widget: Int, x: Int, y: Int, scale: Float64):
    """A Board child at x, y (page points); on a zoomed free canvas, scaled about its top-left (GtkFixed's own child
    transform: the card's text is drawn at the zoomed size, not stretched as a picture)."""
    if scale == 1.0:
        external_call["gtk_fixed_move", NoneType](fixed, widget, Float64(x), Float64(y))
        return
    var pt = List[Float32](length=2, fill=0)
    pt[0] = Float32(Float64(x) * scale)
    pt[1] = Float32(Float64(y) * scale)
    var t = external_call["gsk_transform_translate", Int](Int(0), Int(pt.unsafe_ptr()))
    t = external_call["gsk_transform_scale", Int](t, Float32(scale), Float32(scale))
    external_call["gtk_fixed_set_child_transform", NoneType](fixed, widget, t)
    external_call["gsk_transform_unref", NoneType](t)
    _ = len(pt)


def board_tone(board: Node, k: Int) -> Int:
    """Board child k's tone (Board(tones=…), kept in the Board's options), 0 when none was given."""
    if k < len(board.options):
        try:
            return Int(board.options[k])
        except:
            return 0
    return 0


def set_board_tone(widget: Int, tone: Int):
    """A Board child wears its tone's class (mojoui.boardlook's rules ease between them) and no other."""
    var names = materialize[TONE_CLASSES]()
    for t in range(1, len(names)):
        if t == tone:
            add_class(widget, names[t])
        else:
            remove_class(widget, names[t])


def mark_button_labels(widget: Int):
    """A button's own labels (its title, AdwButtonContent's, a tool's) marked mui-in-button: a role's type around the
    button doesn't reach them, as on the web, where a role's words rule is for its .text views, not a button's title
    (the console's text action took its sidebar head's mono and tracking: 102 wide for 76, D-511)."""
    var c = external_call["gtk_widget_get_first_child", Int](widget)
    while c != 0:
        if c_str(external_call["gtk_widget_get_css_name", Int](c)) == "label":
            add_class(c, "mui-in-button")
        mark_button_labels(c)
        c = external_call["gtk_widget_get_next_sibling", Int](c)


def app_data(name: String) -> Int:
    var key = name
    return external_call["g_object_get_data", Int](external_call["g_application_get_default", Int](), key.as_c_string_span())


def set_app_data(name: String, value: Int):
    var key = name
    external_call["g_object_set_data", NoneType](external_call["g_application_get_default", Int](), key.as_c_string_span(), value)


def set_node(widget: Int, node: Int):
    """Ties a widget to node `node` through the node's id, which stays the same while a partial rebuild renumbers
    the nodes around it (so the widgets that stay need no new data)."""
    var key = String(NODE_KEY)
    var id = -1
    if node >= 0 and node < app_data("mojoui-ids-n"):
        id = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=app_data("mojoui-ids")).unsafe_offset(node)[]
    external_call["g_object_set_data", NoneType](widget, key.as_c_string_span(), id + 1)  # +1: never NULL


def get_node(widget: Int) -> Int:
    """The node a widget stands for now (-1: none, or gone)."""
    var key = String(NODE_KEY)
    var id = external_call["g_object_get_data", Int](widget, key.as_c_string_span()) - 1
    if id < 0 or id >= app_data("mojoui-id-node-n"):
        return -1
    return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=app_data("mojoui-id-node")).unsafe_offset(id)[]


def set_busy(on: Bool):
    """Marks that the host itself is changing widgets, so their signals are ignored.

    Kept on the GApplication (a real C call), not in a Mojo field: the signals
    arrive re-entrantly while a `mut self` method runs, and the compiler may
    assume nothing else reads that field in between.
    """
    var key = String("mojoui-busy")
    var app = external_call["g_application_get_default", Int]()
    external_call["g_object_set_data", NoneType](app, key.as_c_string_span(), 1 if on else 0)


def set_waiting():
    """Marks that a rebuild waits for its idle turn: input that comes now is held (goal 81, M4)."""
    var key = String("mojoui-busy")
    var app = external_call["g_application_get_default", Int]()
    external_call["g_object_set_data", NoneType](app, key.as_c_string_span(), 2)


def writing() -> Bool:
    """Whether the host itself is changing widgets right now: their signals are its own, not a person's."""
    var key = String("mojoui-busy")
    var app = external_call["g_application_get_default", Int]()
    return external_call["g_object_get_data", Int](app, key.as_c_string_span()) == 1


comptime GTK_ACCESSIBLE_PROPERTY_LABEL = 4  # (gtkenums.h, GtkAccessibleProperty)


def set_accessible_label(w: Int, name: String):
    """The name a screen reader says for widget w (mojoui.a11y.explicit_name; "": none of ours, the widget's own words
    name it, so a label set before (a canvas whose words went) is taken off)."""
    if w == 0:
        return
    if name == "":
        external_call["gtk_accessible_reset_property", NoneType](w, c_int(GTK_ACCESSIBLE_PROPERTY_LABEL))
        return
    var n = name
    external_call["gtk_accessible_update_property", NoneType, num_fixed_args=2](w, c_int(GTK_ACCESSIBLE_PROPERTY_LABEL), n.as_c_string_span(), c_int(-1))


def accessible_label_is(w: Int, name: String) -> String:
    """Under GTK_A11Y=test (GTK's own test accessibility backend): "" when w's accessible label is `name`, else what
    GTK says differs (tests: the a11y step)."""
    var n = name
    var err = external_call["gtk_test_accessible_check_property", Int, num_fixed_args=2](w, c_int(GTK_ACCESSIBLE_PROPERTY_LABEL), n.as_c_string_span(), c_int(-1))
    if err == 0:
        return ""
    var out = c_str(err)
    external_call["g_free", NoneType](err)
    return out if out != "" else "differs"


def busy() -> Bool:
    var key = String("mojoui-busy")
    var app = external_call["g_application_get_default", Int]()
    return external_call["g_object_get_data", Int](app, key.as_c_string_span()) != 0


def texture(pixels: List[UInt32], w: Int, h: Int) -> Int:
    """A GdkMemoryTexture holding a copy of the RGBA pixels."""
    comptime GDK_MEMORY_R8G8B8A8 = 5
    var n = len(pixels) * 4
    var bytes = external_call["g_bytes_new", Int](Int(pixels.unsafe_ptr()), n)  # copies
    var tex = external_call["gdk_memory_texture_new", Int](c_int(w), c_int(h), c_int(GDK_MEMORY_R8G8B8A8), bytes, w * 4)
    external_call["g_bytes_unref", NoneType](bytes)
    return tex


def width(widget: Int, w: Int):
    """A control's default width (a GTK minimum). build() skips it when the app sizes the view."""
    external_call["gtk_widget_set_size_request", NoneType](widget, c_int(w), c_int(-1))


comptime INDEX_KEY = "mojoui-index"


def set_index(obj: Int, index: Int):
    var key = String(INDEX_KEY)
    external_call["g_object_set_data", NoneType](obj, key.as_c_string_span(), index + 1)


def get_index(obj: Int) -> Int:
    var key = String(INDEX_KEY)
    return external_call["g_object_get_data", Int](obj, key.as_c_string_span()) - 1


def count_up(name: String):
    """A counter kept on the GApplication (safe to bump from re-entrant callbacks)."""
    var key = name
    var app = external_call["g_application_get_default", Int]()
    var n = external_call["g_object_get_data", Int](app, key.as_c_string_span())
    external_call["g_object_set_data", NoneType](app, key.as_c_string_span(), n + 1)


def counter(name: String) -> Int:
    var key = name
    var app = external_call["g_application_get_default", Int]()
    return external_call["g_object_get_data", Int](app, key.as_c_string_span())


def gtk_icon(name: String) -> String:
    """mojoui icon names → the Lucide SVG the web shows (when the set has it: D-4741), else Adwaita symbolic icons."""
    for n in materialize[LUCIDE_NAMES]():
        if n == name:
            return "mojoui-" + name  # the same Lucide SVG as the web (written by install_icons)
    if name == "star": return "starred-symbolic"
    if name == "trash": return "user-trash-symbolic"
    if name == "gear": return "emblem-system-symbolic"
    if name == "plus": return "list-add-symbolic"
    if name == "check": return "object-select-symbolic"
    if name == "calendar": return "x-office-calendar-symbolic"
    if name == "search": return "system-search-symbolic"
    if name == "heart": return "emblem-favorite-symbolic"
    if name == "home": return "go-home-symbolic"
    if name == "person": return "avatar-default-symbolic"
    if name == "travel": return "airplane-mode-symbolic"
    if name == "food": return "emoji-food-symbolic"
    if name == "fun": return "emoji-activities-symbolic"
    if name == "chart": return "x-office-spreadsheet-symbolic"
    if name == "app-logo": return "mojoui-app-logo"  # (the app's own mark: App.logo, installed by install_icons)
    for n in materialize[LUCIDE_NAMES]():
        if n == name:
            return "mojoui-" + name  # the same Lucide SVG as the web (written by install_icons)
    return "image-missing-symbolic"


def install_icons(theme: Theme, logo: String):
    """Writes the Lucide icons as SVG files in the theme's ink (and its ink on filled, accent buttons) to a cache folder
    and adds it to the display's icon theme: icons named "mojoui-<name>" and "mojoui-<name>-light"."""
    var ink = hex_of(theme.icon_ink)
    var on_accent = hex_of(theme.icon_on_accent)
    var base = c_str(external_call["g_get_user_cache_dir", Int]()) + "/mojoui/icons-" + (theme.id if theme.id != "" else "1") + "-" + String(ink[byte=1:]) + String(on_accent[byte=1:])  # (ascii: a colour's hex)
    _ = external_call["g_mkdir_with_parents", c_int](base.as_c_string_span(), c_int(0o755))
    for n in materialize[LUCIDE_NAMES]():
        var svg = lucide_svg(n)
        for variant in [("", ink), ("-light", on_accent)]:
            var path = base + "/mojoui-" + n + variant[0] + ".svg"
            try:
                with open(path, "w") as f:
                    f.write(svg.replace("currentColor", variant[1]))
            except:
                pass
    if logo != "":  # the app's own mark, in its own colours (not recoloured: "app-logo", not a symbolic icon)
        try:
            with open(base + "/mojoui-app-logo.svg", "w") as f:
                f.write(logo)
        except:
            pass
    var display = external_call["gdk_display_get_default", Int]()
    var icon_theme = external_call["gtk_icon_theme_get_for_display", Int](display)
    # This ink's folder goes first in the search path, not last: the icons keep their names in every ink, so after a live
    # switch (light to night: App.appearance) the folder added last must win, or the night's icons show the day's ink
    # (a mic glyph white on a white button, goal 77 M7a, D-7787).
    var old = external_call["gtk_icon_theme_get_search_path", Int](icon_theme)
    var paths = List[String]()
    paths.append(base)
    var k = 0
    while old != 0:
        var at = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=old + 8 * k)[]
        if at == 0:
            break
        var dir = c_str(at)
        if dir != base:
            paths.append(dir)
        k += 1
    if old != 0:
        external_call["g_strfreev", NoneType](old)
    var ptrs = List[Int]()
    for i in range(len(paths)):
        ptrs.append(Int(paths[i].as_c_string_span().ptr()))
    ptrs.append(0)
    external_call["gtk_icon_theme_set_search_path", NoneType](icon_theme, Int(ptrs.unsafe_ptr()))
    _ = len(ptrs)
    _ = len(paths)


def mojo_icon(gtk_name: String) -> String:
    if gtk_name.startswith("mojoui-"):
        return String(gtk_name[byte=7:])
    for n in ["star", "trash", "gear", "plus", "check", "calendar", "search", "heart", "home", "person", "travel", "food", "fun", "chart"]:
        if gtk_icon(n) == gtk_name:
            return n
    return "?"


def parse_date(text: String) -> Tuple[Int, Int, Int]:
    """ "YYYY-MM-DD" → (year, month, day); (2000, 1, 1) if it doesn't parse."""
    try:
        var parts = text.split("-")
        if len(parts) == 3:
            return (Int(String(parts[0])), Int(String(parts[1])), Int(String(parts[2])))
    except:
        pass
    return (2000, 1, 1)


def one_decimal(v: Float32) -> String:
    var tenths = Int(Float64(v) * 10 + (0.5 if v >= 0 else -0.5))
    var sign = "-" if tenths < 0 else ""
    tenths = abs(tenths)
    return sign + String(tenths // 10) + "." + String(tenths % 10)


def two(n: Int) -> String:
    return ("0" if n < 10 else "") + String(n)


def calendar_date(cal: Int) -> String:
    var dt = external_call["gtk_calendar_get_date", Int](cal)
    var y = Int(external_call["g_date_time_get_year", c_int](dt))
    var m = Int(external_call["g_date_time_get_month", c_int](dt))
    var d = Int(external_call["g_date_time_get_day_of_month", c_int](dt))
    external_call["g_date_time_unref", NoneType](dt)
    return String(y) + "-" + two(m) + "-" + two(d)


def calendar_select(cal: Int, text: String):
    var ymd = parse_date(text)
    var dt = external_call["g_date_time_new_local", Int](c_int(ymd[0]), c_int(ymd[1]), c_int(ymd[2]), c_int(0), c_int(0), Float64(0))
    external_call["gtk_calendar_select_day", NoneType](cal, dt)
    external_call["g_date_time_unref", NoneType](dt)


def buffer_text(buffer: Int) -> String:
    """All the text in a GtkTextBuffer."""
    var start = List[Int](length=16, fill=0)  # GtkTextIter is ~80 bytes; 128 is plenty
    var end = List[Int](length=16, fill=0)
    external_call["gtk_text_buffer_get_bounds", NoneType](buffer, Int(start.unsafe_ptr()), Int(end.unsafe_ptr()))
    var raw = external_call["gtk_text_buffer_get_text", Int](buffer, Int(start.unsafe_ptr()), Int(end.unsafe_ptr()), c_int(0))
    # Keep the iterator buffers alive until here: Mojo frees values right after their
    # last use, and turning a pointer into an Int doesn't count as a use.
    _ = len(start)
    _ = len(end)
    var text = c_str(raw)
    external_call["g_free", NoneType](raw)
    return text


def fresh_rows(list: Int, count: Int):
    """Gives a GtkListView a new model of `count` placeholder items, so every visible
    row is bound again (asking the app for its text); the scroll position is kept."""
    var model = external_call["gtk_string_list_new", Int](0)
    var empty = String("")
    for _ in range(count):
        external_call["gtk_string_list_append", NoneType](model, empty.as_c_string_span())
    var selection = external_call["gtk_list_view_get_model", Int](list)
    external_call["gtk_no_selection_set_model", NoneType](selection, model)
    external_call["g_object_unref", NoneType](model)


def refresh_rows(list: Int, count: Int):
    """Re-binds the rows on screen: fresh items over the range of rows GTK drew since the
    last refresh (cheap; keeps the scroll position and row widgets), or a new model if the
    row count changed."""
    var selection = external_call["gtk_list_view_get_model", Int](list)
    var model = external_call["gtk_no_selection_get_model", Int](selection)
    if Int(external_call["g_list_model_get_n_items", c_uint](model)) != count:
        fresh_rows(list, count)
        return
    var rows = external_call["gtk_list_view_get_factory", Int](list)  # (each list's own range, on its factory: one for the whole app left the other lists' rows as they were, goal 81)
    var lo = String("mojoui-bound-lo")
    var hi = String("mojoui-bound-hi")
    var first = external_call["g_object_get_data", Int](rows, lo.as_c_string_span()) - 1
    var last = external_call["g_object_get_data", Int](rows, hi.as_c_string_span()) - 1
    external_call["g_object_set_data", NoneType](rows, lo.as_c_string_span(), 0)  # start tracking afresh:
    external_call["g_object_set_data", NoneType](rows, hi.as_c_string_span(), 0)  # the splice re-binds what's shown
    var n = min(last + 1, count) - max(first, 0)
    if first < 0 or n <= 0:
        return
    first = max(first, 0)
    var empty = String("")
    var additions = List[Int](length=n + 1, fill=Int(empty.unsafe_ptr()))  # n pointers to "" + NULL
    additions[n] = 0
    _ = empty.as_c_string_span()  # make sure "" is NUL-terminated
    external_call["gtk_string_list_splice", NoneType](model, c_uint(first), c_uint(n), Int(additions.unsafe_ptr()))
    _ = len(additions)  # keep the pointer array alive past the call
    _ = empty.byte_length()


def spacer(orientation: Int) -> Int:
    """An empty widget that soaks up free space (for justify)."""
    var s = external_call["gtk_box_new", Int](c_int(orientation), c_int(0))
    if orientation == HORIZONTAL:
        external_call["gtk_widget_set_hexpand", NoneType](s, c_int(1))
    else:
        external_call["gtk_widget_set_vexpand", NoneType](s, c_int(1))
    return s


def escape_newlines(text: String) -> String:
    return text.replace("\n", "\\n")


# ---------- the host ----------

struct GtkCanvas(Copyable, Movable):
    """One Canvas on screen: its GtkPicture, gesture controllers and the pixels last drawn."""

    var node: Int
    var widget: Int  # GtkPicture showing the pixels as a texture
    var drag: Int  # GtkGestureDrag
    var scroll: Int  # GtkEventControllerScroll
    var click: Int  # GtkGestureClick
    var secondary: Int  # GtkGestureClick for the right button (SECONDARY: a context menu)
    var keys: Int  # GtkEventControllerKey (the canvas takes focus when pressed)
    var im: Int  # its GtkIMMulticontext (keys go through the input method first; goal 79)
    var im_on: Bool  # it has the keyboard: words are being written there (App.takes_text) and the canvas is focused
    var composing: String  # the composition as the input method last reported it ("": none)
    var committed: Bool  # it committed something since commit_composition asked it to end
    var test_preedit: String  # (tests: imepreedit:) the preedit the next preedit-changed reports
    var test_preedit_on: Bool
    var im_x: Int  # the candidate window's rect last given to the input method (points)
    var im_y: Int
    var im_w: Int
    var im_h: Int
    var motion_ctl: Int  # GtkEventControllerMotion
    var pinch_ctl: Int  # GtkGestureZoom
    var pixels: List[UInt32]
    var wpx: Int
    var hpx: Int
    var scale: Float64
    var drawn: Int  # the version last drawn (-1: none yet)
    var draws: Int
    var draw_ms: Float64  # how long the last draw took (paint + upload), for GLIDE
    var paint_ms: Float64  # of which the app's drawing (and the screen catching up)
    var upload_ms: Float64  # of which handing the pixels to GTK (a texture, a paintable)
    var frames: Int  # frame events sent
    var first_us: Int  # frame-clock time of the first and last frame event (for FRAMES)
    var last_us: Int
    var drag_x: Float64  # the drag's offset so far
    var drag_y: Float64
    var start_x: Float64  # where the drag started (canvas points)
    var start_y: Float64
    var ptr_x: Float64  # where the pointer is (canvas points; ptr_seen: it has been seen; a pointer in the snap box's
    var ptr_y: Float64  # strip, D-7577, is a little outside the canvas, so negative is a place, not "unknown")
    var ptr_seen: Bool
    var pinch: Float64  # the pinch's scale so far
    var moved: Bool  # the current press became a drag (so it's not a tap)
    var pressure: Float64  # the pen's pressure at the last press or move (0: the device has none), goal 40
    var test_pressure: Float64  # the `stroke:` test step's pressure for the next press or move (-1: read the device)
    var test_zoom: Bool  # the `zoom:` test step's scroll is a ctrl+scroll (a zoom on a canvas whose scroll pans)
    var armed: Bool  # a tick callback is running (only while frames, a redraw or a resize may be due)
    var quiet: Int  # idle ticks in a row (layout can change after ticks, so wait before stopping)
    var spare: Scene  # the list before that, recycled for the next frame (its memory, not its content)
    var prev: Scene  # the display list last drawn (MOJOUI_SCENE): a layer that comes again unchanged keeps its nodes
    var layer_nodes: List[Int]  # the GskRenderNode built for each of prev's layers
    var layer_tex: List[Int]  # a moved layer's node rendered once into a texture (0: none), at layer_tex_k, its bounds'
    var layer_tex_k: List[Float64]  # top-left at (layer_tex_x, layer_tex_y): a pan or zoom then moves pixels (goal 40)
    var layer_tex_x: List[Float64]
    var layer_tex_y: List[Float64]
    var layer_tex_w: List[Float64]  # the texture's node's bounds' size (the layer's own units): its scale's 4096 px cap
    var layer_tex_h: List[Float64]
    var pending: Int  # a GPU picture queued last frame, shown once this frame's GPU work is queued (-1: none, D-746)
    var pending_w: Int
    var pending_h: Int
    var pending_blended: Bool
    var on_gpu: Bool  # the last frame went through the GPU 2D renderer (mojoui.gpu2d_gl), not GSK nodes
    var gpu_hands: Int  # pictures handed to GTK that the GPU 2D renderer drew (goal 79: gpushot's gpu_frames)
    var cpu_hands: Int  # and that something else drew (cpu_frames)
    # drawing ahead (D-7560): an animating GPU 2D canvas draws its next frame right after this frame's paint, while the
    # GPU is idle, sampled at the next frame's time; the next frame's tick shows it if nothing changed since, else drops it
    var ahead_slot: Int  # the GPU 2D ring slot drawn ahead, not shown yet (-1: none)
    var ahead_changes: Int  # Runtime.changes, the node's version, the size and the frame time it was drawn for
    var ahead_version: Int
    var ahead_w: Int
    var ahead_h: Int
    var ahead_scale: Float64
    var ahead_due: Int  # (frame-clock µs)
    var ahead_again: Bool  # the frame drawn ahead asked for another (still animating)
    var ahead_ms: Float64  # its draw's CPU time
    var aheads: Int  # frames shown from a drawn-ahead picture, and drawn-ahead pictures dropped (framebench counts them)
    var ahead_dropped: Int
    var hands: Int  # pictures handed to GTK (any path); the frame that showed the last one (Host.paints_done's count, -1:
    var shown_frame: Int  # handed outside a frame), and whether it was drawn by the GPU 2D renderer
    var shown_gpu: Bool
    var ahead_opaque: Bool  # the frame drawn ahead is opaque everywhere (GPU2D.opaque when it was drawn)
    var ahead_still: Bool  # less motion was on when it was drawn
    var frame_sent_us: Int  # the frame event for this frame time went out early, with the drawing ahead (0: none)
    var bench_scene_ms: Float64  # (framebench, D-7929) the app's own painting of the Scene, and the GPU 2D renderer's batch building
    var bench_batch_ms: Float64
    var draw_log: List[Float64]  # (framebench open, D-7944) each draw's own CPU time, in order, while logging
    var draw_logging: Bool
    var bench_draw_ms: Float64  # (framebench) CPU time of this canvas's draws since the step's gesture, and of those that
    var bench_inframe_ms: Float64  # ran inside a frame's paint (already in that frame's paint time)
    # graphics offload (D-7570): a .gpu() canvas's picture inside a GtkGraphicsOffload (0: none), itself inside a box
    # whose layout snaps it to whole logical and device pixels (GTK offloads only then); the dmabuf texture handed last
    # (0: the last picture went as a GL texture) and whether GTK's subsurface showed it, read after the paint (the paint
    # count it was seen in, -1: not yet); frames refused (GTK composited the dmabuf itself) and a back-off after one
    var offload: Int
    var snap: Int
    var dmabuf_tex: Int
    var offload_check: Bool
    var offload_paint: Int
    var offloaded: Int
    var offload_refused: Int
    var offload_backoff: Int
    # (goal 75 review, D-7575) a dmabuf frame GTK may composite itself (not confirmed offloaded last time: the first,
    # the first after a back-off or a GL-texture frame, after a refusal) is handed over only once our GL fence has
    # signalled (GTK samples a dmabuf with no sync file wait): last_offloaded says GTK's subsurface showed the dmabuf
    # handed last; frames fenced so far, and whether the one handed last was; refused frames handed unfenced (stays 0)
    var last_offloaded: Bool
    var last_fenced: Bool
    var offload_fenced: Int
    var offload_unfenced: Int
    # (D-7577) the snap box steps aside (no inset, offload off) while frames can't be offloaded (see-through ones); its
    # background is the canvas's own (bg_want: the scene's opaque fill, drawn last; bg: the one set)
    var aside: Bool
    var bg_want: UInt32
    var bg: UInt32

    def __init__(out self, node: Int, widget: Int):
        self.node = node
        self.widget = widget
        self.drag = 0
        self.scroll = 0
        self.click = 0
        self.secondary = 0
        self.keys = 0
        self.im = 0
        self.im_on = False
        self.composing = ""
        self.committed = False
        self.test_preedit = ""
        self.test_preedit_on = False
        self.im_x = -1
        self.im_y = 0
        self.im_w = 0
        self.im_h = 0
        self.motion_ctl = 0
        self.pinch_ctl = 0
        self.pixels = List[UInt32]()
        self.wpx = 0
        self.hpx = 0
        self.scale = 1
        self.drawn = -1
        self.draws = 0
        self.draw_ms = 0
        self.paint_ms = 0
        self.upload_ms = 0
        self.frames = 0
        self.first_us = 0
        self.last_us = 0
        self.drag_x = 0
        self.drag_y = 0
        self.start_x = 0
        self.start_y = 0
        self.ptr_x = -1
        self.ptr_y = -1
        self.ptr_seen = False
        self.pinch = 1
        self.moved = False
        self.layer_tex = List[Int]()
        self.layer_tex_k = List[Float64]()
        self.layer_tex_x = List[Float64]()
        self.layer_tex_y = List[Float64]()
        self.layer_tex_w = List[Float64]()
        self.layer_tex_h = List[Float64]()
        self.pressure = 0
        self.test_pressure = -1
        self.test_zoom = False
        self.armed = False
        self.quiet = 0
        self.prev = Scene(0, 0, 1)
        self.spare = Scene(0, 0, 1)
        self.layer_nodes = List[Int]()
        self.pending = -1
        self.pending_w = 0
        self.pending_h = 0
        self.pending_blended = False
        self.on_gpu = False
        self.gpu_hands = 0
        self.cpu_hands = 0
        self.ahead_slot = -1
        self.ahead_changes = 0
        self.ahead_version = 0
        self.ahead_w = 0
        self.ahead_h = 0
        self.ahead_scale = 1
        self.ahead_due = 0
        self.ahead_again = False
        self.ahead_ms = 0
        self.aheads = 0
        self.ahead_dropped = 0
        self.hands = 0
        self.shown_frame = -1
        self.shown_gpu = False
        self.ahead_opaque = False
        self.ahead_still = False
        self.frame_sent_us = 0
        self.bench_draw_ms = 0
        self.draw_log = List[Float64]()
        self.draw_logging = False
        self.bench_scene_ms = 0
        self.bench_batch_ms = 0
        self.bench_inframe_ms = 0
        self.offload = 0
        self.snap = 0
        self.dmabuf_tex = 0
        self.offload_check = False
        self.offload_paint = -1
        self.offloaded = 0
        self.offload_refused = 0
        self.offload_backoff = 0
        self.last_offloaded = False
        self.last_fenced = False
        self.offload_fenced = 0
        self.offload_unfenced = 0
        self.aside = False
        self.bg_want = 0
        self.bg = 0


struct BoardChild(Copyable, Movable):
    """One object on a Board: dragged by its header (move) or its bottom-right corner (resize)."""

    var board: Int  # the Board node
    var node: Int  # the child node
    var index: Int  # its index among the board's children
    var widget: Int
    var fixed: Int  # the GtkFixed holding it
    var drag: Int  # GtkGestureDrag
    var active: Bool
    var resizing: Bool
    var handle: Int  # a free canvas's drag: which handle (mojoui.freeboard), HANDLE_NONE: none
    var live: Bool  # a free canvas's drag has sent a motion frame (it moved)
    var zscale: Float64  # the zoom the drag's offsets are measured at (the press's, or the last zoom change's)
    var base_x: Float64  # the gesture's offset the press counts from (0; after a zoom mid-drag, the last frame sent's)
    var base_y: Float64
    var sent_x: Float64  # the gesture's offset at the last frame sent
    var sent_y: Float64

    def __init__(out self, board: Int, node: Int, index: Int, widget: Int, fixed: Int, drag: Int):
        self.board = board
        self.node = node
        self.index = index
        self.widget = widget
        self.fixed = fixed
        self.drag = drag
        self.active = False
        self.resizing = False
        self.handle = HANDLE_NONE
        self.live = False
        self.zscale = 1.0
        self.base_x = 0
        self.base_y = 0
        self.sent_x = 0
        self.sent_y = 0


def arrive_on_spring(w: Int):
    """.arrive(): hidden (opacity 0) until it's mapped, then its opacity 0 → 1 and its top margin 10 → 0 on
    AdwSpringAnimations (damping ratio 1: no bounce; stiffness 220, mojoui.spring's). libadwaita skips an animation on an
    unmapped widget, so it starts from the widget's first "map" (and only that one: a tab shown again doesn't replay it)."""
    external_call["gtk_widget_set_opacity", NoneType](w, Float64(0))
    connect(w, "map", on_arrive_map, 0)


def on_arrive_map(w: Int, data: Int) abi("C"):
    var key = String("mui-arrived")
    if external_call["g_object_get_data", Int](w, key.as_c_string_span()) != 0:
        return
    external_call["g_object_set_data", NoneType](w, key.as_c_string_span(), 1)
    for k in range(2):
        var name = String("opacity") if k == 0 else String("margin-top")
        var target = external_call["adw_property_animation_target_new", Int](w, name.as_c_string_span())  # (the animation takes it)
        var params = external_call["adw_spring_params_new", Int](Float64(1.0), Float64(1.0), Float64(220.0))  # (… and these)
        var anim = external_call["adw_spring_animation_new", Int](w, Float64(0.0) if k == 0 else Float64(10.0), Float64(1.0) if k == 0 else Float64(0.0), params, target)
        external_call["adw_animation_play", NoneType](anim)


struct GtkHost[A: App](Movable):
    var rt: Runtime[Self.A]
    var canvases: List[GtkCanvas]
    var boards: List[BoardChild]
    var window_w: Int  # the window's width in points (boards narrower than 720 become lists)
    var board_list: Bool  # the last build showed boards as lists
    var clip_node: Int  # the Board child being built: its outer is a clip holder exactly its node's size (-1: none)
    var board_scrollers: List[Tuple[Int, Int]]  # (Board node, its GtkScrolledWindow)
    var board_drags: List[Tuple[Int, Int]]  # (Board node, its drag gesture): a Board whose objects all change keeps it
    var hold_bi: Int  # a press on a Board child that may become a hold (Board(on_hold=…)): its index in boards, else -1
    var hold_serial: Int  # counts presses: a hold timer that fires for an older press does nothing
    var hold_x: Float64  # where the press was (the board's coordinates)
    var hold_y: Float64
    var held: Bool  # the hold was sent: letting go sends "release"
    var hold_t0: Int  # when the press was (ns)
    var release_hold: Bool  # a release that came mid-update, sent once it's done
    var test_drag: Int  # (tests) the board gesture hold: pressed, for release:
    var test_alt: Bool  # (tests) freedrag:…,alt: the drag runs as with Alt held (no snap)
    var view_serial: Int  # a free canvas's scroll: its "view" event goes once the page stops (each change counts up)
    var zoom_board: Int  # a free canvas whose zoom just changed: its page's scroll follows (by zoom_ratio) once laid out
    var zoom_ratio: Float64
    var step_no: Int  # (tests) the step running, numbering MOJOUI_SHOTS_EACH's pictures
    var first_hand_age_ms: Float64  # the process's age when its first canvas picture went to GTK (firstscreen:)
    var revealed: Int  # the last Board reveal token scrolled to (Board's value)
    var clip_version: Int  # the Clipboard view's version last copied
    var embed_version: Int  # the WebFrame's version last opened in the browser
    var paint_timed: Bool  # before-/after-paint are connected (MOJOUI_TRACE, or a framebench step asked)
    var paint_t0: Int  # the frame clock's before-paint time (ns), and every frame's paint phase since bench started (ms)
    var frame_paints: List[Float64]
    var frame_times: List[Int]  # when each frame was painted (ns): the intervals between them say whether frames were on time
    var key_draws: Int  # draws of canvases that take keys (the grid), across rebuilds: GLIDE counts them
    var key_draw_ms: Float64
    var clip_text: String  # (tests print it: the clipboard itself is asynchronous)
    var paste_node: Int  # the canvas a paste was pressed in, while the clipboard is read (the widgets' numbering)
    var paste_style: Int  # and its Canvas id: found by it when a rebuild meanwhile replaced its widget (D-8906)
    var reveal_pending: Int  # a Board node waiting for its layout to scroll a child into view, or -1
    var window: Int
    var widgets: List[Int]  # the GTK widget drawn for each node of rt.shown
    var outers: List[Int]  # what each node's widget sits in its parent as (the widget, or a clamp around it)
    var kinds: List[Int]  # each shown node's kind (a partial rebuild closes what went: dialogs, popovers)
    var ids: List[Int]  # each shown node's id (set_node stores ids: they survive renumbering)
    var id_node: List[Int]  # id → the node it is now (-1: gone)
    var content_w: Int  # the content area's size last told to the app (App.resize)
    var content_h: Int
    var echo_node: Int  # the field whose event the app just answered (-1: none), and the text it sent
    var echo_text: String
    var built: View  # while a rebuild waits: the screen the widgets still show
    var new_of_old: List[Int]  # while a partial rebuild waits: each of its nodes' node on the new screen (-1: its widget goes)
    var full_waits: Bool  # a full rebuild waits
    var pending: Diff  # a partial rebuild waiting for the next idle turn
    var has_pending: Bool
    var partial_ok: Bool
    var always_fresh: Bool  # (MOJOUI_ALWAYS_FRESH=1, a test: every change builds the whole screen again; what a patched one is held against, goal 81)
    var scene_mode: Bool  # (MOJOUI_SCENE=0 turns it off) canvases that record a display list are drawn by GTK's renderer (goal 26)
    var layouts: Dict[String, Int]  # PangoLayouts by text, face and size (an index into the lists below), kept across frames
    var layout_w: List[Float64]  # each layout's width and baseline (pixels), measured once
    var layout_base: List[Float64]
    var key_suffix: String  # the last text's face, size and colour as a key suffix (and what it was made from)
    var key_weight: Int
    var key_size: Float64
    var key_color: UInt32
    var key_slant: Float64
    var layout_nodes: List[Int]  # each one's text as a render node, built once (its colour is part of the key)
    var pango: Int  # the PangoContext text is laid out in
    var pic_hash: List[UInt64]  # pictures drawn by GTK's own renderer, as textures (picture_texture)
    var pic_w: List[Int]
    var pic_tex: List[Int]
    var pic_used: List[Int]
    var pic_turn: Int
    var scratch: List[Float32]  # GdkRGBA, graphene rects and points, GskRoundedRect handed to GTK by address
    var nodes_built: Int  # layers built into render nodes, and layers reused untouched (bench reports them)
    var nodes_reused: Int
    var layer_textures: Int  # moved layers rendered into textures (layer_texture)
    var built_keys: List[String]  # per layer key: how often it was built into nodes whole, and how often new ops were
    var built_counts: List[Int]  # only added to what was kept (Scene.appends); framebench reports them (goal 40)
    var appended_counts: List[Int]
    var trimmed_counts: List[Int]  # (layers made from their kept nodes after a removal, D-1707)
    var cells_built: Int  # the "cells" layer built into nodes (not reused), and pixel textures handed to GTK: bench reports them
    var uploads: Int
    var new_layouts: Int  # text laid out for the first time, and how long that took (ns): the replay's own trace
    var new_layout_ns: Int
    var dialog: Int  # the open alert dialog, if any
    var want_w: Int  # last App.window_size() applied to the GTK window
    var want_h: Int
    var popovers: List[Int]  # context-menu popovers parented to anchors (unparented at the next rebuild)
    var popups: List[Int]  # popovers to pop up once the new screen is in the window
    var shortcut_keys: Int  # the window's key controller: menu shortcuts (Ctrl+S) from anywhere
    var escape_keys: Int  # the window's last-chance key controller: an Escape nothing else took fires the item declaring "Escape" (goal 76)
    var toast_overlay: Int  # AdwToastOverlay around the screen (toasts float over it)
    var page: Int  # GtkScrolledWindow inside it: a screen taller than the window scrolls, as a web page does
    var toast: Int  # the toast showing, if any (kept across rebuilds while its node stays)
    var toast_text: String
    var toast_claimed: Bool  # the new screen still has the toast's node
    var skin_provider: Int  # the theme's CSS provider (replaced when App.theme() changes: Settings → Appearance, a mode's tint)
    var skin_key: String  # the theme that provider is for (Theme.key)
    var skin_classes: String  # the CSS classes it put on the window
    var closed: Bool  # the window closed (close-request answered): test steps stop, no report
    var hidden: Bool  # background mode (App.background): the window was closed and only hid; the tray opens it again
    var tray: TrayItem  # background mode: the tray item (published at start; registered() while a panel shows it)
    var dark_told: Int  # what App.appearance last said (1 dark, 0 light, -1 not yet): only a change is told again
    var forcing_scheme: Bool  # set while the host itself changes light/dark (a theme forcing one): not the person's change
    var icons_key: String  # the ink the icons were written in
    var on_accent: UInt32  # the theme's icon ink on the accent (the "-light" icons): a role asking for it gets them (D-7786)
    var fonts: Bool  # the app's own fonts (Inter, JetBrains Mono) were handed to fontconfig
    var css: Int  # one GtkCssProvider for padding classes
    var css_rules: String
    var css_names: Set[String]  # O(1) membership for layout_class
    var css_dirty: Bool  # flush_layout_css() reloads self.css once after build()/update_part()
    var one_line: Set[String]  # the look's roles whose words stay on one line, cut with an ellipsis
    var breaks_words: Set[String]  # the look's roles whose long words break anywhere (PANGO_WRAP_WORD_CHAR)
    var look: Look  # the theme's look (a Paragraph's runs take their roles' type from it, as Pango markup)
    var look_roles: Dict[String, Int]  # O(1) role→surface index for self.look
    var fit_nodes: List[Int]  # nodes needing fit_measures() (GRID shares, flowing VSTACK, measured roles)
    var ch_cache: Dict[Int, Float64]  # cached "0" width (px) per GTK widget pointer (cleared on show/update_part/theme change)
    var gap_roles: List[String]  # the look's roles with a column gap of their own (a grid's: Surface.column_gap), and
    var gap_cols: List[Int]  # that gap
    var focus: Int  # text field to keep focused across the next rebuild (-1: none)
    var key_node: Int  # the canvas node that had the keyboard last (it gets it back when an in-place editor closes)
    var editor_keys: Int  # the in-place editor's key controller (test steps press Escape through it)
    var editor_open: Bool  # the last build showed an in-place editor
    var picker_node: Int  # the FilePicker whose dialog is open
    var picker_msg: Int  # its on_pick / on_save message (the answer goes by message: a rebuild meanwhile may renumber nodes)
    var ask_msg: Int  # (goal 82) the last system ask's answer message (the test step answer: answers it)
    var soon_msgs: List[Int]  # (goal 92) answers known at once (a copy, a dry open, a reminder refused, share's "shown"), given on the
    var soon_texts: List[String]  # next idle turn: asks run before apply() has applied its change, so an answer now re-entered it
    var print_msg: Int  # a print dialog's answer message
    var editor_node: Int  # (its node there)
    var fx_source: Int  # the GLib timeout that next polls the runtime's effects (HTTP replies, timers; 0: none)
    var fx_due: Int  # when it fires (µs, g_get_monotonic_time)
    var webviews: Int  # the WebComponents' WebKitGTK views (mojoui/hosts/gtk_webview.mojo), on the heap: its address
    var webview_focus: Int  # a view that had the keyboard when a rebuild moved it (it gets it back), or 0
    var link_fds: List[Int]  # the agent link's connections (MOJOUI_AGENT_SOCKET, docs/agent.md), and what each has sent
    var link_bufs: List[List[UInt8]]  # raw bytes so far without a newline (decoded a whole line at a time)
    var input_buf: List[UInt8]  # App.input_lines: stdin's bytes so far without a newline
    var input_ended: Bool  # stdin closed: its last lines, then the end event, are delivered
    var input_armed: Bool  # a retry is queued (lines arrived while the screen was being rebuilt)
    var jobs_armed: Bool  # a jobs retry is queued (a job ended while the screen was being rebuilt)
    var fx_late: Int  # while a request is out: a 100 ms timeout above the redraws (on_fx_late; 0: none)
    var fx_woken: Bool  # an FX wake arrived while the screen was being rebuilt
    var fx_retry_armed: Bool  # an idle FX retry is queued
    # GPU canvases (goal 36b, mojoui/present.mojo): the Presenter (on the heap: its address; 0 until run() probes),
    # the GDK GL context its textures live in (0: none), and what happened to each GPU-drawn picture
    var pres: Int
    var gl_ctx: Int
    var canvas_scale: Float64  # MOJOUI_CANVAS_SCALE: pixels per point for canvases (0: the screen's)
    var present_told: Bool
    var gpu_blended: Int  # drawn by the GPU's blending into a texture: shown as it is
    var gpu_copied: Int  # left in CUDA memory, copied GPU→GPU into a texture
    var cpu_copied: Int  # drawn on the GPU but copied to the CPU (the old path: no interop, or it failed)
    var present_ns: Int
    var present_lag: Bool  # MOJOUI_PRESENT_LAG=1: an animating canvas's GPU picture is shown a frame later (D-747)
    # the GPU 2D renderer for Canvas(…).gpu() (goal 75, mojoui/gpu2d_gl.mojo): a GPU2D on the heap (its address; 0 until
    # a .gpu() canvas first draws), the GDK GL context it draws in, whether it works (0 untried, 1 yes, -1 no: the
    # canvases use GSK nodes), and framebench's ask to wait for the GPU in each frame (so its work is counted)
    var g2d: Int
    var g2d_ctx: Int
    var g2d_state: Int
    var g2d_wait: Bool
    var offload_told: Bool  # the one-time line about graphics offload (D-7570) is out; offload_why: why it isn't used
    var offload_why: String
    var snap_css: Int  # the snap boxes' backgrounds (D-7577): one style sheet for the display, #mui-snap-<canvas> rules
    var draw_ahead: Bool  # animating GPU 2D canvases draw their next frame after this frame's paint (D-7560; MOJOUI_DRAW_AHEAD=0: off)
    var ahead_input: Bool  # a GPU 2D canvas a key or a press made stale between frames draws then too, in an idle turn, not at the next tick, when little of the frame is left (D-8051; MOJOUI_DRAW_AHEAD=frames: animations only)
    var ahead_hooked: Bool  # the frame clock's after-paint is connected for it, and an idle turn is queued to draw ahead
    var ahead_queued: Bool
    var ahead_due_us: Int  # the next frame's time (frame-clock µs) and the display's refresh interval, from the last paint
    var ahead_interval_us: Int
    var in_paint: Bool  # between the frame clock's before-paint and after-paint (when paint_timed)
    var paints_done: Int  # frames painted since paint_timed (after-paints); the last 64 paint times by paints_done % 64
    var paint_ring: List[Float64]
    var paint_counter: List[Int]  # each of those paints' frame counter and when it ended (monotonic µs): framebench reads
    var paint_end_us: List[Int]  # when the compositor presented it (GTK's frame timings, D-7572)
    # View transitions (mojoui.transition, App.transition): the window's child is a GtkOverlay around the toast overlay; a
    # morph lays the last frame's picture over it and fades it on the frame clock while the content settles (a CSS transform)
    var morph_overlay: Int  # the GtkOverlay (0 until the first screen is up)
    var morph_live: Int  # a GtkWidgetPaintable of the window, kept: its current image is the last frame drawn (a widget's own render
    # node is dropped whenever anything inside queues a draw, as a breathing orb does every frame; the paintable keeps its image).
    # The window's, not the overlay's: the window's background is in it (a translucent band, the Stage's side shade, would let
    # the new window colour through the old picture at once)
    var morph_pic: Int  # the old picture fading over the content (0: no morph running)
    var morph_ms: Int  # its fade's length
    var morph_t0: Int  # the frame clock (µs) at its first frame (-1 until then)
    var morph_begin_ns: Int  # what the snapshot took (perf_counter ns)
    var morph_frames: List[Int]  # the frame clock (µs) at each of its frames
    var morph_count: Int  # morphs so far (the trace numbers them)
    var morph_addr: Int  # the host's address for the settle's end (morph_settled), from begin_morph
    var settle_end_ns: Int  # when the last morph's settle is over (perf_counter ns): then the root takes off mui-morph-root

    def __init__(out self, var app: Self.A):
        self.rt = Runtime(app^)
        self.rt.trace = getenv("MOJOUI_TRACE") != ""
        self.rt.watch(budget_from_env())  # MOJOUI_BUDGET_MS: the slow-frame watchdog (SLOW: lines)
        self.pres = 0
        self.gl_ctx = 0
        self.canvas_scale = 0
        var cs = getenv("MOJOUI_CANVAS_SCALE")
        if cs != "":
            try:
                self.canvas_scale = Float64(cs)
            except:
                self.canvas_scale = 0
        self.present_told = False
        self.gpu_blended = 0
        self.gpu_copied = 0
        self.cpu_copied = 0
        self.present_ns = 0
        self.present_lag = getenv("MOJOUI_PRESENT_LAG") == "1"
        self.g2d = 0
        self.g2d_ctx = 0
        self.g2d_state = 0
        self.offload_told = False
        self.offload_why = String("")
        self.snap_css = 0
        self.g2d_wait = False
        self.draw_ahead = getenv("MOJOUI_DRAW_AHEAD") != "0"
        self.ahead_input = getenv("MOJOUI_DRAW_AHEAD") == "" or getenv("MOJOUI_DRAW_AHEAD") == "input"
        self.ahead_hooked = False
        self.ahead_queued = False
        self.ahead_due_us = 0
        self.ahead_interval_us = 16667
        self.in_paint = False
        self.paints_done = 0
        self.paint_ring = List[Float64](length=64, fill=0)
        self.paint_counter = List[Int](length=64, fill=-1)
        self.paint_end_us = List[Int](length=64, fill=0)
        self.partial_ok = getenv("MOJOUI_NO_PARTIAL") == ""
        self.always_fresh = getenv("MOJOUI_ALWAYS_FRESH") == "1"
        self.scene_mode = getenv("MOJOUI_SCENE") != "0"  # (the default since goal 27, D-261; 0: the pixel path)
        self.layouts = Dict[String, Int]()
        self.layout_w = List[Float64]()
        self.layout_base = List[Float64]()
        self.layout_nodes = List[Int]()
        self.key_suffix = ""
        self.key_weight = -1
        self.key_size = -1
        self.key_color = 0
        self.key_slant = 0
        self.pango = 0
        self.pic_hash = List[UInt64]()
        self.pic_w = List[Int]()
        self.pic_tex = List[Int]()
        self.pic_used = List[Int]()
        self.pic_turn = 0
        self.scratch = List[Float32](length=32, fill=0)
        self.nodes_built = 0
        self.nodes_reused = 0
        self.new_layouts = 0
        self.new_layout_ns = 0
        self.cells_built = 0
        self.built_keys = List[String]()
        self.built_counts = List[Int]()
        self.appended_counts = List[Int]()
        self.trimmed_counts = List[Int]()
        self.layer_textures = 0
        self.uploads = 0  # (MOJOUI_NO_PARTIAL=1: every shape change rebuilds the window, to compare)
        self.canvases = List[GtkCanvas]()
        self.boards = List[BoardChild]()
        self.window_w = 0
        self.board_list = False
        self.clip_node = -1
        self.board_scrollers = List[Tuple[Int, Int]]()
        self.board_drags = List[Tuple[Int, Int]]()
        self.hold_bi = -1
        self.hold_serial = 0
        self.hold_x = 0
        self.hold_y = 0
        self.held = False
        self.hold_t0 = 0
        self.release_hold = False
        self.test_drag = 0
        self.test_alt = False
        self.view_serial = 0
        self.zoom_board = -1
        self.zoom_ratio = 1.0
        self.step_no = 0
        self.first_hand_age_ms = -1
        self.revealed = 0
        self.paste_node = -1
        self.paste_style = -1
        self.reveal_pending = -1
        self.clip_version = 0
        self.embed_version = 0
        self.key_draws = 0
        self.paint_t0 = 0
        self.paint_timed = False
        self.frame_paints = List[Float64]()
        self.frame_times = List[Int]()
        self.key_draw_ms = 0
        self.clip_text = ""
        self.window = 0
        self.widgets = List[Int]()
        self.outers = List[Int]()
        self.kinds = List[Int]()
        self.ids = List[Int]()
        self.id_node = List[Int]()
        self.content_w = 0
        self.content_h = 0
        self.echo_node = -1
        self.echo_text = ""
        self.built = View([])
        self.new_of_old = List[Int]()
        self.full_waits = False
        self.pending = Diff(False, List[Patch]())
        self.has_pending = False
        self.dialog = 0
        self.want_w = 0
        self.want_h = 0
        self.popovers = List[Int]()
        self.popups = List[Int]()
        self.shortcut_keys = 0
        self.escape_keys = 0
        self.toast_overlay = 0
        self.page = 0
        self.toast = 0
        self.toast_text = ""
        self.toast_claimed = False
        self.skin_provider = 0
        self.skin_key = "?"
        self.skin_classes = ""
        self.forcing_scheme = False
        self.dark_told = -1
        self.closed = False
        self.hidden = False
        self.tray = TrayItem("", "")
        self.icons_key = ""
        self.on_accent = 0
        self.fonts = False
        self.css = 0
        self.css_rules = ""
        self.css_names = Set[String]()
        self.css_dirty = False
        self.one_line = Set[String]()
        self.look = Look.none()
        self.look_roles = Dict[String, Int]()
        self.fit_nodes = List[Int]()
        self.ch_cache = Dict[Int, Float64]()
        self.breaks_words = Set[String]()
        self.gap_roles = List[String]()
        self.gap_cols = List[Int]()
        self.focus = -1
        self.key_node = -1
        self.editor_keys = 0
        self.editor_open = False
        self.picker_node = -1
        self.picker_msg = 0
        self.ask_msg = 0
        self.soon_msgs = List[Int]()
        self.soon_texts = List[String]()
        self.print_msg = 0
        self.editor_node = -1
        self.fx_source = 0
        self.fx_late = 0
        self.fx_due = 0
        var wv = alloc(Layout[WebViews].single()).unsafe_leak()  # (lives as long as the window: WebKit's callbacks hold its address)
        wv.unsafe_write(WebViews())
        self.webviews = Int(wv)
        self.webview_focus = 0
        self.link_fds = List[Int]()
        self.link_bufs = List[List[UInt8]]()
        self.input_buf = List[UInt8]()
        self.input_ended = False
        self.input_armed = False
        self.jobs_armed = False
        self.fx_woken = False
        self.fx_retry_armed = False
        self.morph_overlay = 0
        self.morph_live = 0
        self.morph_pic = 0
        self.morph_ms = 0
        self.morph_t0 = -1
        self.morph_begin_ns = 0
        self.morph_frames = List[Int]()
        self.morph_count = 0
        self.morph_addr = 0
        self.settle_end_ns = 0

    def schedule_effects(mut self, self_addr: Int):
        """Arms one GLib timeout for when the runtime next has something to hand over (a reply, a timer's tick):
        Runtime.wake_in. An earlier need replaces a later timeout; nothing to wait for arms nothing."""
        var now = Int(external_call["g_get_monotonic_time", Int64]())
        var both = self.rt.wake_and_timer_in(now)  # (one reading of the clock for both: review 5)
        var w = both[0]
        if self.fx_late == 0 and len(self.rt.inflight) > 0:  # (before any return: whatever is armed below may starve)
            self.fx_late = Int(external_call["g_timeout_add", c_uint](c_uint(FX_LATE_MS), on_fx_late[Self.A], self_addr))
        if w < 0:
            return
        var due = now + w
        if self.fx_source != 0:
            if self.fx_due <= due:
                return
            _ = external_call["g_source_remove", c_int](c_uint(self.fx_source))
        self.fx_due = due
        # A timer's tick at the default priority (they're far apart, and late ticks are wrong ticks); the few-ms polls
        # for replies below GTK's redraw (120), so they never starve the frames (D-323)
        var prio = G_PRIORITY_DEFAULT if both[1] == w else G_PRIORITY_DEFAULT_IDLE
        self.fx_source = Int(external_call["g_timeout_add_full", c_uint](c_int(prio), c_uint((w + 999) // 1000), on_effects[Self.A], self_addr, Int(0)))

    def padding_class(mut self, v: Int, h: Int) -> String:
        """A CSS class giving `v`/`h` padding (GTK has no padding setter; CSS does it)."""
        return self.layout_class("mui-p-" + String(v) + "-" + String(h), "padding: " + String(v) + "px " + String(h) + "px;")

    def layout_class(mut self, name: String, body: String) -> String:
        """A CSS class with layout-only rules (sizes, padding: never colours, which are the theme's), queued and loaded once per build."""
        if name not in self.css_names:
            self.css_names.add(name)
            self.css_rules += "." + name + " { " + body + " }\n"
            self.css_dirty = True
        return name

    def flush_layout_css(mut self):
        """Loads all newly added layout_class rules into GTK in one stylesheet pass instead of re-cascading per widget."""
        if not self.css_dirty:
            return
        if self.css == 0:
            self.css = external_call["gtk_css_provider_new", Int]()
            var display = external_call["gdk_display_get_default", Int]()
            external_call["gtk_style_context_add_provider_for_display", NoneType](display, self.css, c_uint(800))
        var rules = self.css_rules
        external_call["gtk_css_provider_load_from_string", NoneType](self.css, rules.as_c_string_span())
        self.css_dirty = False

    def apply_layout(mut self, i: Int, w: Int) -> Int:
        """Maps node i's own layout settings onto its GTK widget; returns what goes into the parent."""
        var pad_v = self.rt.shown.nodes[i].pad_v
        var pad_h = self.rt.shown.nodes[i].pad_h
        if pad_v != 0 or pad_h != 0:
            add_class(w, self.padding_class(pad_v, pad_h))
        ref node = self.rt.shown.nodes[i]
        if node.hidden:  # (.hidden(): in the tree, not drawn; its signals still fire for test steps, D-7601)
            external_call["gtk_widget_set_visible", NoneType](w, c_int(0))
        if node.name != "":  # a tagged view can be styled by the design's CSS (.mui-tag-toolbar)
            add_class(w, "mui-tag-" + node.name)
            if node.kind == TEXT and node.name in self.one_line:  # (the look's one-line words: cut with an ellipsis, never wrapped)
                external_call["gtk_label_set_wrap", NoneType](w, c_int(0))
                external_call["gtk_label_set_ellipsize", NoneType](w, c_int(3))  # PANGO_ELLIPSIZE_END
                external_call["gtk_label_set_xalign", NoneType](w, Float32(0))
            if self.ends_row(node.name):  # (the role sits at its row's end, the free room before it: the web's margin-left auto)
                external_call["gtk_widget_set_hexpand", NoneType](w, c_int(1))
                external_call["gtk_widget_set_halign", NoneType](w, c_int(2))  # GTK_ALIGN_END
            if node.kind == TEXT and node.name in self.breaks_words:  # (a long word breaks anywhere, as the web's overflow-wrap: anywhere)
                external_call["gtk_label_set_wrap_mode", NoneType](w, c_int(2))  # PANGO_WRAP_WORD_CHAR
                external_call["gtk_label_set_natural_wrap_mode", NoneType](w, c_int(0))  # (INHERIT: one-line naturals with char wrapping made boxes ask for more height than their natural)
                external_call["gtk_label_set_xalign", NoneType](w, Float32(0))
                external_call["gtk_label_set_justify", NoneType](w, c_int(0))  # (its wrapped lines from the leading edge too: a Text centres them)
        if node.tip != "":
            var tip = node.tip
            external_call["gtk_widget_set_tooltip_text", NoneType](w, tip.as_c_string_span())
        if node.arrives:  # (.arrive(): fades and rises into place on a spring, once; libadwaita skips it when animations are off)
            arrive_on_spring(w)
        var spoken = explicit_name(node)
        if spoken != "":
            set_accessible_label(self.widgets[i] if self.widgets[i] != 0 else w, spoken)  # (on the control itself, not its clamp)
        var want_w = max(node.w, node.min_w)
        if want_w != 0 or node.h != 0:
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(want_w if want_w != 0 else -1), c_int(node.h if node.h != 0 else -1))
        # GTK size requests are minimums; AdwClamp caps the width: at max_w, or exactly at a
        # fixed width (so a fixed-width view never grows past it, as on the other hosts).
        if node.h != 0 and node.kind == BUTTON:  # a button given a height is that high, padding and all (the look's mui-fixed-h)
            add_class(w, "mui-fixed-h")
        if node.w != 0:  # a fixed width never takes spare room (GTK passes children's expand up)
            external_call["gtk_widget_set_hexpand", NoneType](w, c_int(0))
        if node.h != 0:
            external_call["gtk_widget_set_vexpand", NoneType](w, c_int(0))
        var cap = node.max_w if node.max_w != 0 else node.w
        if cap == 0 and node.kind != TEXT and self.measured(node):
            cap = UNMEASURED  # (a measured box or paragraph, as the web's max-width in ch: fit_measures sets its clamp to the measure, D-524, D-525)
        if cap != 0:
            var clamp = external_call["adw_clamp_new", Int]()
            external_call["adw_clamp_set_maximum_size", NoneType](clamp, c_int(cap))
            external_call["adw_clamp_set_tightening_threshold", NoneType](clamp, c_int(cap))
            external_call["adw_clamp_set_child", NoneType](clamp, w)
            if node.hidden:
                external_call["gtk_widget_set_visible", NoneType](clamp, c_int(0))
            return clamp
        return w

    def regrid(mut self, j: Int, kept: List[Int], self_addr: Int) -> Int:
        """A grid whose children changed: the ones that stay move to their new cells (never taken out, so they don't
        arrive again), the ones that went are removed, new ones are built and attached. Returns how many were built."""
        var grid = self.widgets[j]
        var cols = max(self.rt.shown.nodes[j].value, 1)
        var want = List[Int]()
        var built = 0
        var children = self.rt.shown.nodes[j].children.copy()
        for c in children:
            want.append(self.outers[c] if kept[c] >= 0 else 0)
        var staying = Set[Int]()
        for w in want:
            staying.add(w)
        var cur = external_call["gtk_widget_get_first_child", Int](grid)
        while cur != 0:
            var next = external_call["gtk_widget_get_next_sibling", Int](cur)
            if cur not in staying:
                external_call["gtk_grid_remove", NoneType](grid, cur)
            cur = next
        var layout = external_call["gtk_widget_get_layout_manager", Int](grid)
        var prev = 0
        for k in range(len(children)):
            var child = want[k]
            if child != 0:
                var lc = external_call["gtk_layout_manager_get_layout_child", Int](layout, child)
                external_call["gtk_grid_layout_child_set_column", NoneType](lc, c_int(k % cols))
                external_call["gtk_grid_layout_child_set_row", NoneType](lc, c_int(k // cols))
            else:
                child = self.build(children[k], self_addr)
                self.place_in_grid(j, children[k], child, k)
                external_call["gtk_grid_attach", NoneType](grid, child, c_int(k % cols), c_int(k // cols), c_int(1), c_int(1))
                external_call["gtk_widget_insert_after", NoneType](child, grid, prev)  # (in node order: the order a screen reader reads, goal 81)
                built += 1
            prev = child
        return built

    def column_gap(self, role: String, spacing: Int) -> Int:
        """A grid's column gap: its role's own (Surface.column_gap, D-495), else its spacing."""
        for g in range(len(self.gap_roles)):
            if self.gap_roles[g] == role:
                return self.gap_cols[g]
        return spacing

    def place_in_grid(self, grid: Int, c: Int, child: Int, k: Int):
        """A grid's k-th item. A fitted grid's (style 1) from its start, centred down: the web's justify-items: start,
        align-items: center (a key's or a value's box its words' width, not the column's, D-495). An item told to fill
        fills. (diff.mojo builds an item again when it comes into or leaves the last column of such a grid.)"""
        ref g = self.rt.shown.nodes[grid]
        ref n = self.rt.shown.nodes[c]
        var last = k % max(g.value, 1) == max(g.value, 1) - 1
        if g.style == 1:
            if not n.fills:
                external_call["gtk_widget_set_halign", NoneType](child, c_int(1))
            external_call["gtk_widget_set_valign", NoneType](child, c_int(3))
            if not last and n.kind == TEXT:
                external_call["gtk_label_set_wrap", NoneType](self.widgets[c], c_int(0))  # (a fitted column is as wide as its widest words, never wrapped: the web's max-content)
        if g.hint == "E" and last:  # (the last column's items at its trailing edge)
            external_call["gtk_widget_set_halign", NoneType](child, c_int(2))  # GTK_ALIGN_END

    def board_drag(self, board: Int) -> Bool:
        """Whether Board node `board` (current numbering) has its drag gesture on record."""
        for bd in self.board_drags:
            if bd[0] == board:
                return True
        return False

    def reboard(mut self, j: Int, kept: List[Int], self_addr: Int) -> Int:
        """A Board whose objects changed (an in-place editor opening, a chart added): the objects that stay stay put
        (the grid keeps its canvas, its keyboard and its drag), the ones that went are removed, new ones are put
        where they say. Returns how many were built."""
        var fixed = self.widgets[j]
        var drag = 0
        for bd in self.board_drags:
            if bd[0] == j:
                drag = bd[1]
        var children = self.rt.shown.nodes[j].children.copy()
        var want = List[Int]()
        for c in children:
            want.append(self.outers[c] if kept[c] >= 0 else 0)
        var staying = Set[Int]()
        for w in want:
            staying.add(w)
        var cur = external_call["gtk_widget_get_first_child", Int](fixed)
        while cur != 0:
            var next = external_call["gtk_widget_get_next_sibling", Int](cur)
            if cur not in staying:
                external_call["gtk_fixed_remove", NoneType](fixed, cur)
            cur = next
        var mine = List[BoardChild]()
        var built = 0
        for k in range(len(children)):
            var c = children[k]
            var child = want[k]
            var entry = BoardChild(j, c, k, child, fixed, drag)
            if child == 0:
                self.clip_node = c if board_clips(self.rt.shown.nodes[j]) and self.rt.shown.nodes[c].name != "board-guide" else -1  # (a snap guide is a bare line)
                child = self.build(c, self_addr)
                external_call["gtk_fixed_put", NoneType](fixed, child, Float64(self.rt.shown.nodes[c].x), Float64(self.rt.shown.nodes[c].y))
                if board_scale(self.rt.shown.nodes[j]) != 1.0:
                    place_board_child(fixed, child, self.rt.shown.nodes[c].x, self.rt.shown.nodes[c].y, board_scale(self.rt.shown.nodes[j]))
                # (in node order: what draws on top is what a drag picks)
                external_call["gtk_widget_insert_after", NoneType](child, fixed, mine[len(mine) - 1].widget if len(mine) > 0 else 0)
                entry.widget = child
                want[k] = child
                built += 1
            else:
                var dragging = drag != 0 and external_call["gtk_gesture_is_active", c_int](drag) != 0
                for b in self.boards:
                    if b.board == j and b.node == c and dragging:  # (a drag that ended while busy left them set)
                        entry.active = b.active
                        entry.resizing = b.resizing
                        entry.handle = b.handle
                        entry.live = b.live
                        entry.zscale = b.zscale
                        entry.base_x = b.base_x
                        entry.base_y = b.base_y
                        entry.sent_x = b.sent_x
                        entry.sent_y = b.sent_y
            set_board_tone(entry.widget, board_tone(self.rt.shown.nodes[j], k))  # (its tone goes by its place: a new or moved one's too, goal 81)
            mine.append(entry^)
        var boards = List[BoardChild]()
        for b in self.boards:
            if b.board != j:
                boards.append(b.copy())
        for e in mine:
            boards.append(e.copy())
        var last = 0
        for k in range(len(boards)):  # (each board's drag knows its first object's place in the list)
            if boards[k].drag != last:
                set_index(boards[k].drag, k)
                last = boards[k].drag
        self.boards = boards^
        return built

    def laid_out(self, i: Int) -> Int:
        """The widget apply_layout() gave node i's sizes and tooltip: what's in its parent, less a Board child's clip
        and a width cap's clamp (0: nothing on screen)."""
        var w = self.outers[i]
        if w == 0:
            return 0
        var clip_class = String("mui-board-clip")
        if Int(external_call["gtk_widget_has_css_class", c_int](w, clip_class.as_c_string_span())) != 0:
            w = external_call["gtk_overlay_get_child", Int](w)  # (the scroller under the grip)
            if w == 0:
                return 0
            w = external_call["gtk_scrolled_window_get_child", Int](w)
            if w == 0:
                return 0
            if Int(external_call["g_type_check_instance_is_a", c_int](w, external_call["gtk_viewport_get_type", Int]())) != 0:
                w = external_call["gtk_viewport_get_child", Int](w)
        ref node = self.rt.shown.nodes[i]
        if (node.max_w != 0 or node.w != 0) and Int(external_call["g_type_check_instance_is_a", c_int](w, external_call["adw_clamp_get_type", Int]())) != 0:
            w = external_call["adw_clamp_get_child", Int](w)
        return w

    def resize_widget(self, i: Int):
        """A SET_SIZE patch: node i's sizes onto the widget apply_layout() sized (inside its clamp, if it has one)."""
        ref node = self.rt.shown.nodes[i]
        var target = self.laid_out(i)
        if target == 0:
            return
        var clip_class = String("mui-board-clip")
        if Int(external_call["gtk_widget_has_css_class", c_int](self.outers[i], clip_class.as_c_string_span())) != 0:
            # (a Board child's clip: the holder takes the size, and so does what it holds)
            external_call["gtk_widget_set_size_request", NoneType](self.outers[i], c_int(node.w if node.w > 0 else -1), c_int(node.h if node.h > 0 else -1))
        var cap = node.max_w if node.max_w != 0 else node.w
        var clamp = external_call["gtk_widget_get_parent", Int](target)
        if cap != 0 and clamp != 0 and Int(external_call["g_type_check_instance_is_a", c_int](clamp, external_call["adw_clamp_get_type", Int]())) != 0:
            external_call["adw_clamp_set_maximum_size", NoneType](clamp, c_int(cap))
            external_call["adw_clamp_set_tightening_threshold", NoneType](clamp, c_int(cap))
        var want_w = max(node.w, node.min_w)
        if want_w != 0 or node.h != 0:  # (only a cap changed: a control's own size stays, as apply_layout() leaves it)
            external_call["gtk_widget_set_size_request", NoneType](target, c_int(want_w if want_w != 0 else -1), c_int(node.h if node.h != 0 else -1))

    def full_page(self):
        """For a picture (MOJOUI_SHOT), after the test's report: the page scroller stops scrolling, so a screen taller
        than the window shows whole (the window grows to it), as the web's full-page screenshot shows its whole page.
        Before D-440 the window always grew; the boxes reported before this are the window's own size's (D-461)."""
        if self.page != 0:
            external_call["gtk_scrolled_window_set_policy", NoneType](self.page, c_int(2), c_int(2))  # NEVER, NEVER

    def surface_at(self, role: String) -> Int:
        return self.look_roles.get(role, -1) if role != "" else -1

    def light_icons(self, role: String) -> Bool:
        """A view whose own role asks for the theme's ink on the accent as its icons' ink (Surface.icon_ink: a mic button
        filled in the ink, a kind's glyph on a coloured square) shows the "-light" icons written in it: GTK's icons are
        files in two inks, not CSS colours (D-7786; the web takes any icon_ink from CSS)."""
        if role == "" or self.on_accent == 0:
            return False
        var k = self.surface_at(role)
        return k >= 0 and self.look.surfaces[k].icon_ink == self.on_accent

    def fit_shares(self, k: Int):
        """A Grid with column shares (52, 48): each cell asks for its column's share of the grid's width, so the columns
        add up to it exactly (GTK has no fractional columns; the web's are fr). After each layout, as fit_measures."""
        var grid = self.widgets[k]
        var total = Int(external_call["gtk_widget_get_width", c_int](grid))
        if total <= 0:
            return
        ref n = self.rt.shown.nodes[k]
        var cols = max(n.value, 1)
        var shares = List[Int]()
        var sum = 0
        for c in range(cols):
            var v = 1
            if c < len(n.options):
                try:
                    v = max(Int(n.options[c]), 1)
                except:
                    v = 1
            shares.append(v)
            sum += v
        var room = total - self.column_gap(n.name, n.spacing) * (cols - 1)
        var used = 0
        for c in range(cols):
            var want = room - used if c == cols - 1 else room * shares[c] // sum
            used += want
            for r in range((len(n.children) + cols - 1) // cols):
                var cell = external_call["gtk_grid_get_child_at", Int](grid, c_int(c), c_int(r))
                if cell == 0:
                    continue
                var have = List[c_int](length=2, fill=0)
                external_call["gtk_widget_get_size_request", NoneType](cell, Int(have.unsafe_ptr()), Int(have.unsafe_ptr()) + 4)
                if Int(have[0]) != want:
                    external_call["gtk_widget_set_size_request", NoneType](cell, c_int(want), have[1])

    def fit_blocks(self, k: Int):
        """Block words with a max width in block-flow column k: as wide as the column up to that width, from its leading
        edge (a trailing margin takes the rest; place_child uncapped their clamp). After each layout, as fit_measures."""
        ref n = self.rt.shown.nodes[k]
        for c in n.children:
            if c >= len(self.widgets) or self.widgets[c] == 0 or not self.block_words(n, self.rt.shown.nodes[c]):
                continue
            var cap = self.rt.shown.nodes[c].max_w
            if cap <= 0:
                continue
            var label = self.widgets[c]
            var width = Int(external_call["gtk_widget_get_width", c_int](label))
            if width <= 0:
                continue
            var room = width + Int(external_call["gtk_widget_get_margin_end", c_int](label))
            var margin = c_int(max(room - cap, 0))
            if external_call["gtk_widget_get_margin_end", c_int](label) != margin:
                external_call["gtk_widget_set_margin_end", NoneType](label, margin)

    def refresh_fit_nodes(mut self):
        """Records only nodes that need post-layout sizing (GRID shares, flowing VSTACK, measured roles) so fit_measures() skips everything else."""
        self.fit_nodes = List[Int]()
        var lim = min(len(self.kinds), min(len(self.widgets), len(self.rt.shown.nodes)))
        for k in range(lim):
            if self.widgets[k] == 0:
                continue
            ref n = self.rt.shown.nodes[k]
            if (self.kinds[k] == GRID and len(n.options) > 0) or (self.kinds[k] == VSTACK and self.flows(n.name)) or self.measured(n):
                self.fit_nodes.append(k)

    def fit_measures(mut self):
        """A paragraph whose role has a measure (Surface.max_chars) is at most that many "0"s of its font wide (measured
        in the label's own font, CSS's ch), from its leading edge, as the web's max-width in ch: a trailing margin takes
        what's left of its room (D-472; GTK's max-width-chars counts an average character and its natural width for
        wrapped words balances the lines, so the layout never settled). Runs after each layout; a change asks for another."""
        var lim = min(len(self.kinds), min(len(self.widgets), len(self.rt.shown.nodes)))
        for idx in range(len(self.fit_nodes)):
            var k = self.fit_nodes[idx]
            if k < 0 or k >= lim or self.widgets[k] == 0:
                continue
            if self.kinds[k] == GRID and len(self.rt.shown.nodes[k].options) > 0:
                self.fit_shares(k)
                continue
            if self.kinds[k] == VSTACK and self.flows(self.rt.shown.nodes[k].name):
                self.fit_blocks(k)
                continue
            if not self.measured(self.rt.shown.nodes[k]):
                continue
            var boxed = self.kinds[k] != PARAGRAPH and self.kinds[k] != TEXT
            var clamped = k < len(self.outers) and self.outers[k] != 0 and Int(external_call["g_type_check_instance_is_a", c_int](self.outers[k], external_call["adw_clamp_get_type", Int]())) != 0
            if boxed and not clamped:
                continue
            var label = self.widgets[k]
            var width = Int(external_call["gtk_widget_get_width", c_int](label))
            if width <= 0:
                continue
            var ch = self.ch_cache.get(label, 0.0)
            if ch <= 0.0:
                var zero = String("0")
                var layout = external_call["gtk_widget_create_pango_layout", Int](label, zero.as_c_string_span())  # ("0" in the label's own font: CSS's ch)
                if boxed:  # (a box's own font isn't its role's, which its words wear: the role's family and size, as CSS's ch)
                    var sf_idx = self.surface_at(self.rt.shown.nodes[k].name)
                    if sf_idx < 0:
                        external_call["g_object_unref", NoneType](layout)
                        continue
                    ref sf = self.look.surfaces[sf_idx]
                    var spec = (sf.font if sf.font != "" else self.look.type.family) + " " + String(sf.font_size if sf.font_size > 0 else self.look.type.body) + "px"
                    var desc = external_call["pango_font_description_from_string", Int](spec.as_c_string_span())
                    external_call["pango_layout_set_font_description", NoneType](layout, desc)
                    external_call["pango_font_description_free", NoneType](desc)
                var size = stack_allocation[2, c_int]()
                external_call["pango_layout_get_pixel_size", NoneType](layout, Int(size), Int(size.unsafe_offset(1)))
                ch = Float64(Int(size.unsafe_offset(0)[]))
                var extents = stack_allocation[8, c_int]()  # (sub-pixel: the ink and logical rects in Pango units)
                external_call["pango_layout_get_extents", NoneType](layout, Int(0), Int(extents))
                if Int(extents.unsafe_offset(2)[]) > 0:
                    ch = Float64(Int(extents.unsafe_offset(2)[])) / 1024.0
                external_call["g_object_unref", NoneType](layout)
                if ch <= 0.0:
                    continue
                self.ch_cache[label] = ch
            var sf_k = self.surface_at(self.rt.shown.nodes[k].name)
            if sf_k < 0:
                continue
            var chars = self.look.surfaces[sf_k].max_chars
            if boxed:  # (a box: its clamp at the measure; it hugs at most that, from its leading edge)
                var most_box = c_int(Int(ch * Float64(chars) + 0.5))
                if external_call["adw_clamp_get_maximum_size", c_int](self.outers[k]) != most_box:
                    external_call["adw_clamp_set_maximum_size", NoneType](self.outers[k], most_box)
                    external_call["adw_clamp_set_tightening_threshold", NoneType](self.outers[k], most_box)
                continue
            var most = Int(ch * Float64(chars) + 0.5)
            if clamped:  # (its clamp caps its natural width at the measure, so a column that hugs it is the web's width; in
                # a column wider than the measure the clamp would centre it: then the clamp takes the column and the margin
                # below holds the measure from the leading edge, D-525)
                var outer = self.outers[k]
                var cap_now = Int(external_call["adw_clamp_get_maximum_size", c_int](outer))
                var given = Int(external_call["gtk_widget_get_width", c_int](outer))
                var want = cap_now
                if cap_now == UNMEASURED:
                    want = most
                elif given > max(cap_now, most) + 1:
                    want = given
                if want != cap_now:
                    external_call["adw_clamp_set_maximum_size", NoneType](outer, c_int(want))
                    external_call["adw_clamp_set_tightening_threshold", NoneType](outer, c_int(want))
            var room = width + Int(external_call["gtk_widget_get_margin_end", c_int](label))
            var margin = c_int(max(room - most, 0))
            if external_call["gtk_widget_get_margin_end", c_int](label) != margin:
                external_call["gtk_widget_set_margin_end", NoneType](label, margin)

    def one_line_words(self, n: Int):
        """The words in view n (and in its views) stay on one line, cut with an ellipsis: a dense table's cell (the web's
        table.dense td .text: nowrap, overflow hidden, text-overflow ellipsis)."""
        if n < 0 or n >= len(self.rt.shown.nodes) or n >= len(self.widgets):
            return
        var kids = self.rt.shown.nodes[n].children.copy()
        if self.rt.shown.nodes[n].kind == TEXT and self.widgets[n] != 0:
            external_call["gtk_label_set_wrap", NoneType](self.widgets[n], c_int(0))
            external_call["gtk_label_set_ellipsize", NoneType](self.widgets[n], c_int(3))  # PANGO_ELLIPSIZE_END
        for c in kids:
            self.one_line_words(c)

    def fit_tables(self):
        """Each Table's columns share its width as a browser's automatic table layout does (the web's is a <table>):
        every column at least its widest cell's narrowest (min-content), then the room up to each one's widest
        (max-content) shared by how much each wants, then any more room by their widest. Runs after each layout; a
        change asks for another (D-442)."""
        for k in range(min(len(self.kinds), len(self.widgets), len(self.rt.shown.nodes))):
            if self.kinds[k] != TABLE or self.widgets[k] == 0:
                continue
            var grid = self.widgets[k]
            var holder = external_call["gtk_widget_get_parent", Int](grid)
            if holder == 0:
                continue
            var room = Int(external_call["gtk_widget_get_width", c_int](holder))
            if room <= 0:
                continue
            var cols = max(self.rt.shown.nodes[k].value, 1)
            var rows = len(self.rt.shown.nodes[k].children) // cols
            var lo = List[Int](length=cols, fill=0)
            var hi = List[Int](length=cols, fill=0)
            var m = List[c_int](length=2, fill=0)
            var fixed = List[Bool](length=cols, fill=False)  # (a column of a set width: no share of more room)
            var dense = self.rt.shown.nodes[k].style == 1 or self.rt.shown.nodes[k].style == 2
            for c in range(cols):
                var lim = self.rt.shown.nodes[k].options[c] if c < len(self.rt.shown.nodes[k].options) else String("")
                var cap = 0  # (a cut column's widest, the web's td max-width: border-box, a cap on its cells' widths)
                if dense and lim != "W" and not lim.startswith("T"):
                    var digits = String(lim[byte = 0 : lim.byte_length() - 1]) if lim.endswith("S") else lim
                    try:
                        cap = Int(digits) if digits != "" else 0
                    except:
                        cap = 0
                for r in range(rows):
                    var cell = external_call["gtk_grid_get_child_at", Int](grid, c_int(c), c_int(r))
                    if cell == 0:
                        continue
                    external_call["gtk_widget_measure", NoneType](cell, c_int(HORIZONTAL), c_int(-1), Int(m.unsafe_ptr()), Int(m.unsafe_ptr()) + 4, Int(0), Int(0))
                    var a, b = Int(m[0]), max(Int(m[1]), Int(m[0]))
                    if dense and lim != "W":  # (a dense cell's words are one line: its narrowest is its widest, as the
                        a = b                # browser's nowrap; GTK's cut labels would measure an ellipsis)
                        if cap > 0 and not (r == 0):  # (the head's words aren't cut: the web's max-width is on the td)
                            a, b = min(a, cap), min(b, cap)
                    lo[c] = max(lo[c], a)
                    hi[c] = max(hi[c], b)
                if lim.startswith("T") and lim.byte_length() > 1:  # the tick column: the theme's width overall, its box when wider (the web's th width, border-box)
                    try:
                        var tw = Int(lim[byte=1:])
                        lo[c], hi[c] = max(lo[c], tw), max(lo[c], tw)
                        fixed[c] = True
                    except:
                        pass
            var sum_lo = 0
            var sum_hi = 0
            var free_hi = 0  # (the columns more room goes to: all but a set width's, unless every one is set)
            for c in range(cols):
                sum_lo += lo[c]
                sum_hi += hi[c]
                if not fixed[c]:
                    free_hi += hi[c]
            var all_fixed = free_hi == 0
            if all_fixed:
                free_hi = sum_hi
            # Each column's exact share, then whole pixels by rounding where each column ends (its edge is the
            # browser's to half a pixel): the floors' remainder, up to a pixel a column, all went to the last one, and
            # the models table's ACCESS column stood 126 for the web's 121.3 (D-550).
            var want = List[Int](length=cols, fill=0)
            var exact = Float64(0)
            var edge = 0
            for c in range(cols):
                var v = Float64(lo[c])
                if room >= sum_hi and sum_hi > 0:
                    v = Float64(hi[c]) + (Float64(room - sum_hi) * Float64(hi[c]) / Float64(free_hi) if all_fixed or not fixed[c] else 0.0)
                elif room > sum_lo and sum_hi > sum_lo:
                    v = Float64(lo[c]) + Float64(room - sum_lo) * Float64(hi[c] - lo[c]) / Float64(sum_hi - sum_lo)
                exact += v
                var next = Int(exact + 0.5)
                want[c] = next - edge
                edge = next
            for c in range(cols):
                var spacer = external_call["gtk_grid_get_child_at", Int](grid, c_int(c), c_int(-1))
                if spacer == 0:
                    continue
                external_call["gtk_widget_get_size_request", NoneType](spacer, Int(m.unsafe_ptr()), Int(m.unsafe_ptr()) + 4)
                if Int(m[0]) != want[c]:
                    external_call["gtk_widget_set_size_request", NoneType](spacer, c_int(want[c]), c_int(0))
            _ = len(m)

    def equal_shares(self, i: Int) -> Bool:
        """A row whose children all grow from zero, as the web's flex: 1 1 0: equal shares."""
        ref node = self.rt.shown.nodes[i]
        var growers = 0
        for c in node.children:
            if self.rt.shown.nodes[c].grows and self.rt.shown.nodes[c].w == 0:
                growers += 1
        return growers >= 2 and growers == len(node.children)

    def build_child(mut self, parent: Int, c: Int, self_addr: Int) -> Int:
        """Builds child c of stack `parent` and aligns it in the stack."""
        var child = self.build(c, self_addr)
        ref node = self.rt.shown.nodes[parent]
        ref dn = self.rt.shown.nodes[c]
        self.place_child(node, dn, child)
        if node.kind == HSTACK and dn.kind == DIVIDER and not dn.sized_width():
            # a Divider between a row's parts stands up: 1 px wide, a control high, 6 px each side (the web's .hstack > hr)
            # (its room is the look's Controls.divider_side: GTK's own is none, as before D-440)
            var sep = self.widgets[c]
            external_call["gtk_orientable_set_orientation", NoneType](sep, c_int(VERTICAL))
            external_call["gtk_widget_set_size_request", NoneType](sep, c_int(-1), c_int(dn.h if dn.h != 0 else (-1 if dn.height_from_parent else 28)))
            external_call["gtk_widget_set_valign", NoneType](sep, c_int(ALIGN_CENTER))
            var plain = String("mui-divider")
            external_call["gtk_widget_remove_css_class", NoneType](sep, plain.as_c_string_span())
            add_class(sep, "mui-divider-up")
        elif dn.kind == DIVIDER and dn.value == DIVIDER_VERTICAL:
            # Divider(vertical=True) outside a row stands up too: 1 px wide, a control high unless the app gave it a
            # height (goal 106 C7, A2UI's axis "vertical"; a sized one stands up too: review S2)
            var sep = self.widgets[c]
            external_call["gtk_orientable_set_orientation", NoneType](sep, c_int(VERTICAL))
            if not dn.sized_height():
                external_call["gtk_widget_set_size_request", NoneType](sep, c_int(-1), c_int(28))
            var plain = String("mui-divider")
            external_call["gtk_widget_remove_css_class", NoneType](sep, plain.as_c_string_span())
            add_class(sep, "mui-divider-up")
        elif node.kind == VSTACK and dn.kind == DIVIDER and not dn.sized_width():
            # a Divider in a column spans it, as the web's hr does (goal 106 C7: it stopped at its 280 px when the column
            # aligned its children to the start); it keeps that 280 as its least width, so no column narrows
            external_call["gtk_widget_set_halign", NoneType](self.widgets[c], c_int(0))  # GTK_ALIGN_FILL
            external_call["gtk_widget_set_halign", NoneType](child, c_int(0))
        if node.kind == VSTACK and self.rt.shown.nodes[c].kind == TEXT and node.align_items == START:
            external_call["gtk_label_set_justify", NoneType](self.widgets[c], c_int(0))  # left-aligned lines too
            external_call["gtk_label_set_xalign", NoneType](self.widgets[c], Float32(0))
        return child

    def ends_row(self, role: String) -> Bool:
        var k = self.surface_at(role) if role != "" else -1
        return k >= 0 and self.look.surfaces[k].ends_row

    def flows(self, role: String) -> Bool:
        """Whether a role lays its children as block flow (Surface.block_flow)."""
        var k = self.surface_at(role) if role != "" else -1
        return k >= 0 and self.look.surfaces[k].block_flow

    def block_words(self, parent: Node, child: Node) -> Bool:
        """Words (a Text or Paragraph) in a block-flow column: a block, as wide as the column, at most their max width
        (the web's display: block with max-width), not their words' width (D-523)."""
        return (child.kind == TEXT or child.kind == PARAGRAPH) and parent.kind == VSTACK and self.flows(parent.name)

    def measured(self, node: Node) -> Bool:
        """Whether the role a view wears gives it a measure (Surface.max_chars)."""
        var k = self.surface_at(node.name) if node.name != "" else -1
        return k >= 0 and self.look.surfaces[k].max_chars > 0

    def place_child(self, parent: Node, child_node: Node, child: Int):
        """Aligns a stack's child: the stack's align, then the child's own fill/grow."""
        var vertical = parent.kind == VSTACK or parent.kind == DRAG or parent.kind == DROP or parent.kind == EMBED or parent.kind == WEBCOMP  # (one child, stacked down)
        var cross = ALIGN_CENTER
        if parent.align_items == START:
            cross = 1  # GTK_ALIGN_START
        elif parent.align_items == END:
            cross = 2  # GTK_ALIGN_END
        var wrapper = parent.kind == DRAG or parent.kind == DROP or parent.kind == EMBED or parent.kind == WEBCOMP  # (its one view across it, as the web's align-items: stretch, D-494)
        var spans = vertical and child_node.kind == SCROLL  # (a Scroll spans its column: the web's .scroll { width: 100% }, D-502)
        var block = self.block_words(parent, child_node)
        if parent.align_items == STRETCH or child_node.fills or child_node.kind == SPACER or wrapper or spans or block:
            cross = 0  # GTK_ALIGN_FILL
        if block and child_node.max_w > 0 and Int(external_call["g_type_check_instance_is_a", c_int](child, external_call["adw_clamp_get_type", Int]())) != 0:
            # (AdwClamp centres a capped child: the cap is fit_measures' trailing margin instead, from the leading edge)
            external_call["adw_clamp_set_maximum_size", NoneType](child, c_int(10000))
            external_call["adw_clamp_set_tightening_threshold", NoneType](child, c_int(10000))
        if block and child_node.kind == TEXT:  # (a block's lines read from its leading edge)
            var label = child
            if Int(external_call["g_type_check_instance_is_a", c_int](child, external_call["adw_clamp_get_type", Int]())) != 0:
                label = external_call["adw_clamp_get_child", Int](child)
            external_call["gtk_label_set_xalign", NoneType](label, Float32(0))
            external_call["gtk_label_set_justify", NoneType](label, c_int(0))
        # A spacer takes room only along its stack (else a Spacer in a toolbar makes the whole bar tall); a view
        # with a fixed size along the stack never takes spare room there (as on the other hosts).
        if vertical:
            external_call["gtk_widget_set_halign", NoneType](child, c_int(cross))
            if child_node.kind == SPACER:
                external_call["gtk_widget_set_hexpand", NoneType](child, c_int(0))
            if child_node.grows and child_node.h == 0:
                external_call["gtk_widget_set_vexpand", NoneType](child, c_int(1))
                external_call["gtk_widget_set_valign", NoneType](child, c_int(0))
        else:
            external_call["gtk_widget_set_valign", NoneType](child, c_int(cross))
            if child_node.kind == SPACER:
                external_call["gtk_widget_set_vexpand", NoneType](child, c_int(0))
            if child_node.grows and child_node.w == 0:
                external_call["gtk_widget_set_hexpand", NoneType](child, c_int(1))
                external_call["gtk_widget_set_halign", NoneType](child, c_int(0))

    def build(mut self, i: Int, self_addr: Int) -> Int:
        """Creates the GTK widget for node i (and its children)."""
        var node = self.rt.shown.nodes[i].copy()  # copy: building children mutates self
        # A control's built-in width yields when the app sizes it (fill, grow or width).
        var sized = node.sized_width()
        var w: Int
        if node.kind == TEXT:
            var t = label_words(self.rt.shown.nodes, i)  # (the browser's line breaks and ends, D-548, D-549)
            w = external_call["gtk_label_new", Int](t.as_c_string_span())
            external_call["gtk_label_set_wrap", NoneType](w, c_int(1))
            external_call["gtk_label_set_natural_wrap_mode", NoneType](w, c_int(1))  # prefer one line; wrap only when squeezed
            external_call["gtk_label_set_justify", NoneType](w, c_int(2))  # centre
            if node.w > 0 or node.align_items == START:  # a text given a width is a column of a row (a table's cell): it reads from the leading edge, as on the web; so does Text(…).align(START) (Soak Mission × omxcode: phone copy reads left-aligned)
                external_call["gtk_label_set_justify", NoneType](w, c_int(0))
                external_call["gtk_label_set_xalign", NoneType](w, Float32(0))
            if node.style == TITLE:
                add_class(w, "title-1")
            elif node.style == HEADLINE:
                add_class(w, "title-4")
            elif node.style == CAPTION:
                add_class(w, "caption")
                add_class(w, "dim-label")
            set_tone(w, node.value)
        elif node.kind == PARAGRAPH:  # one wrapping label: the runs as Pango markup (escaped), GTK breaks the lines (D-470)
            var empty = String("")
            w = external_call["gtk_label_new", Int](empty.as_c_string_span())
            var markup = pango_markup(node, self.look)
            external_call["gtk_label_set_markup", NoneType](w, markup.as_c_string_span())
            external_call["gtk_label_set_wrap", NoneType](w, c_int(1))
            external_call["gtk_label_set_wrap_mode", NoneType](w, c_int(2))  # PANGO_WRAP_WORD_CHAR: words, a long one broken (the web's overflow-wrap: anywhere)
            external_call["gtk_label_set_natural_wrap_mode", NoneType](w, c_int(1))  # (as a Text: one line when there's room)
            external_call["gtk_label_set_justify", NoneType](w, c_int(0))
            external_call["gtk_label_set_xalign", NoneType](w, Float32(0))
            add_class(w, "mui-paragraph")
            var role = self.surface_at(node.name) if node.name != "" else -1
            set_node(w, i)
            connect_any(w, "activate-link", on_activate_link[Self.A], self_addr)
        elif node.kind == BUTTON:
            var t = node.text
            if node.hint != "" and (node.style == ICON_ONLY or node.style == ICON_ON):  # just the icon; the title is the tooltip
                var icon = gtk_icon(node.hint) + ("-light" if self.light_icons(node.name) else "")
                w = external_call["gtk_button_new_from_icon_name", Int](icon.as_c_string_span())
                external_call["gtk_widget_set_tooltip_text", NoneType](w, t.as_c_string_span())
                if node.style == ICON_ON:
                    add_class(w, "mui-tool-on")
            elif node.style == TOOL or node.style == TOOL_ON or node.style == TOOL_INLINE or node.style == TOOL_INLINE_ON:  # the icon above (or beside) a small title
                var inline = node.style == TOOL_INLINE or node.style == TOOL_INLINE_ON
                w = external_call["gtk_button_new", Int]()
                var box = external_call["gtk_box_new", Int](c_int(HORIZONTAL if inline else VERTICAL), c_int(6 if inline else 2))
                if node.hint != "":
                    var icon = gtk_icon(node.hint)
                    _ = external_call["gtk_box_append", NoneType](box, external_call["gtk_image_new_from_icon_name", Int](icon.as_c_string_span()))
                var label = external_call["gtk_label_new", Int](t.as_c_string_span())
                add_class(label, "mui-tool-label")
                external_call["gtk_box_append", NoneType](box, label)
                external_call["gtk_button_set_child", NoneType](w, box)
                add_class(w, "mui-tool")
                if inline:
                    add_class(w, "mui-tool-inline")
                if node.style == TOOL_ON or node.style == TOOL_INLINE_ON:
                    add_class(w, "mui-tool-on")
            elif node.hint != "":  # icon + title
                w = external_call["gtk_button_new", Int]()
                var content = external_call["adw_button_content_new", Int]()
                var icon = gtk_icon(node.hint) + ("-light" if node.style == PROMINENT and node.hint != "" else "")
                external_call["adw_button_content_set_icon_name", NoneType](content, icon.as_c_string_span())
                external_call["adw_button_content_set_label", NoneType](content, t.as_c_string_span())
                external_call["gtk_button_set_child", NoneType](w, content)
            else:
                w = external_call["gtk_button_new_with_label", Int](t.as_c_string_span())
                var words = external_call["gtk_button_get_child", Int](w)  # a squeezed title wraps, as the web's does
                if words != 0:
                    external_call["gtk_label_set_wrap", NoneType](words, c_int(1))
                    external_call["gtk_label_set_natural_wrap_mode", NoneType](words, c_int(1))  # (one line when there's room)
                    if node.align_items == START:
                        external_call["gtk_label_set_xalign", NoneType](words, Float32(0))
            if node.align_items == START and node.style != ICON_ONLY and node.style != ICON_ON:  # its content at the leading edge (a sidebar row)
                var child = external_call["gtk_button_get_child", Int](w)
                if child != 0:
                    external_call["gtk_widget_set_halign", NoneType](child, c_int(1))  # GTK_ALIGN_START
            mark_button_labels(w)
            if node.style == PROMINENT:
                add_class(w, "suggested-action")
                if node.hint == "":
                    add_class(w, "pill")
            elif node.style == DESTRUCTIVE:
                add_class(w, "destructive-action")
            elif node.style == SUBTLE or node.style == ICON_ONLY or node.style == ICON_ON or node.style == TOOL or node.style == TOOL_ON or node.style == TOOL_INLINE or node.style == TOOL_INLINE_ON:
                add_class(w, "flat")
            elif node.style == TOKEN or node.style == TOKEN_LIT:  # a word in a sentence: flat, tight, in the accent (libadwaita's own accent colour)
                add_class(w, "flat")
                if node.style == TOKEN_LIT:
                    add_class(w, "mui-token-lit")  # (just changed: a theme marks it for a moment)
                add_class(w, self.layout_class("mui-token", "padding: 0 3px; min-height: 0; min-width: 0; border-radius: 4px;"))
                var label = external_call["gtk_button_get_child", Int](w)
                if label != 0:
                    add_class(label, "accent")
                    add_class(label, "mui-token-label")
            connect(w, "clicked", on_clicked[Self.A], self_addr)
        elif node.kind == FIELD:
            w = external_call["gtk_entry_new", Int]()
            if node.value >= 1:
                add_class(w, "mui-cell-editor")
            if node.style == FIELD_SECRET:  # (.secret(): masked as typed; GTK_INPUT_PURPOSE_PASSWORD keeps it out of input methods' memory)
                external_call["gtk_entry_set_visibility", NoneType](w, c_int(0))
                external_call["gtk_entry_set_input_purpose", NoneType](w, c_int(8))
                add_class(w, "mui-secret")
            if node.size != 0:  # on_cancel: Escape
                var esc = external_call["gtk_event_controller_key_new", Int]()
                set_node(esc, i)
                connect_any(esc, "key-pressed", on_field_key[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](w, esc)
                if node.value >= 1:
                    self.editor_keys = esc
            var t = node.text
            var h = node.hint
            external_call["gtk_editable_set_text", NoneType](w, t.as_c_string_span())
            external_call["gtk_entry_set_placeholder_text", NoneType](w, h.as_c_string_span())
            if not sized:
                width(w, 220)
            connect(w, "changed", on_field_changed[Self.A], self_addr)
            connect(w, "activate", on_field_submit[Self.A], self_addr)
        elif node.kind == TOGGLE:
            var t = node.text
            w = external_call["gtk_check_button_new_with_label", Int](t.as_c_string_span())
            external_call["gtk_check_button_set_active", NoneType](w, c_int(node.value))
            connect(w, "toggled", on_toggled[Self.A], self_addr)
        elif node.kind == DROPDOWN:
            var model = external_call["gtk_string_list_new", Int](0)
            for o in node.options:
                var s = o
                external_call["gtk_string_list_append", NoneType](model, s.as_c_string_span())
            w = external_call["gtk_drop_down_new", Int](model, 0)
            external_call["gtk_drop_down_set_selected", NoneType](w, c_uint(node.value))
            connect3(w, "notify::selected", on_selected[Self.A], self_addr)
        elif node.kind == SLIDER:
            w = external_call["gtk_scale_new_with_range", Int](c_int(HORIZONTAL), Float64(0), Float64(100), Float64(1))
            external_call["gtk_range_set_value", NoneType](w, Float64(node.value))
            if not sized:
                width(w, 240)
            connect(w, "value-changed", on_slid[Self.A], self_addr)
        elif node.kind == PROGRESS:
            w = external_call["gtk_progress_bar_new", Int]()
            external_call["gtk_progress_bar_set_fraction", NoneType](w, Float64(node.value) / 100.0)
            if not sized:
                width(w, 240)
        elif node.kind == DIVIDER:
            w = external_call["gtk_separator_new", Int](c_int(HORIZONTAL))
            if not sized:
                width(w, 280)
            add_class(w, "mui-divider")  # (its room above and below: the look's Controls.divider_gap; GTK's own is none)
        elif node.kind == IMAGE:
            var tex = texture(node.pixels, node.spacing, node.size)
            w = external_call["gtk_picture_new_for_paintable", Int](tex)
            external_call["g_object_unref", NoneType](tex)
            external_call["gtk_picture_set_can_shrink", NoneType](w, c_int(0))
            external_call["gtk_picture_set_content_fit", NoneType](w, c_int(3))  # scale-down: never bigger than its pixels
            external_call["gtk_widget_set_halign", NoneType](w, c_int(ALIGN_CENTER))
            external_call["gtk_widget_set_valign", NoneType](w, c_int(ALIGN_CENTER))
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(node.spacing), c_int(node.size))
            if node.msg != 0:  # Image(on_tap=…): a click sends its message, as a button's (goal 71)
                set_node(w, i)
                var tap = external_call["gtk_gesture_click_new", Int]()
                connect_any(tap, "released", on_image_released[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](w, tap)
                var pointer = String("pointer")
                external_call["gtk_widget_set_cursor_from_name", NoneType](w, pointer.as_c_string_span())
                add_class(w, "mui-tappable")
        elif node.kind == CANVAS:
            w = external_call["gtk_picture_new", Int]()
            external_call["gtk_picture_set_can_shrink", NoneType](w, c_int(1))  # its size comes from the layout
            external_call["gtk_picture_set_content_fit", NoneType](w, c_int(0))  # fill: the pixels match its size
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(-1 if sized else 320), c_int(-1 if node.sized_height() else 240))
            var ci = len(self.canvases)
            var c = GtkCanvas(i, w)
            set_index(w, ci)
            # (D-7570: the picture can go to the compositor as a subsurface; a box snaps it to whole logical and device
            # pixels, which GTK's offload needs. The box takes the canvas's whole place, so the pointer controllers go
            # on it: a press, move or scroll in the strip the snap leaves still reaches the canvas, D-7577)
            var off = 0
            var snap = 0
            if node.hint == "gpu" and offload_unavailable() == "":
                off = external_call["gtk_graphics_offload_new", Int](w)
                if getenv("MOJOUI_OFFLOAD_REFUSE") == "1":  # (tests, D-7575: GTK composites every dmabuf itself)
                    external_call["gtk_graphics_offload_set_enabled", NoneType](off, c_int(1))  # GTK_GRAPHICS_OFFLOAD_DISABLED
                snap = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(0))
                external_call["gtk_widget_set_layout_manager", NoneType](snap, external_call["gtk_custom_layout_new", Int](0, on_snap_measure, on_snap_allocate))
                external_call["gtk_box_append", NoneType](snap, off)
                var sname = "mui-snap-" + String(ci)
                external_call["gtk_widget_set_name", NoneType](snap, sname.as_c_string_span())
                c.offload = off
                c.snap = snap
            var pw = snap if snap != 0 else w  # (the widget the pointer controllers go on)
            var drag = external_call["gtk_gesture_drag_new", Int]()
            set_index(drag, ci)
            connect_any(drag, "drag-begin", on_drag_begin[Self.A], self_addr)
            connect_any(drag, "drag-update", on_drag_update[Self.A], self_addr)
            connect_any(drag, "drag-end", on_drag_end[Self.A], self_addr)
            external_call["gtk_widget_add_controller", NoneType](pw, drag)
            var scroll = 0
            if node.spacing != CANVAS_TAPS:  # (goal 92: Canvas(taps=True): the wheel scrolls the page that holds it)
                scroll = external_call["gtk_event_controller_scroll_new", Int](c_int(3 if node.spacing == 1 else 1))  # both axes when it pans, else vertical
                set_index(scroll, ci)
                connect_any(scroll, "scroll", on_scroll[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](pw, scroll)
            var motion = external_call["gtk_event_controller_motion_new", Int]()
            set_index(motion, ci)
            connect_any(motion, "motion", on_motion[Self.A], self_addr)
            if node.text == "hover":  # (Canvas(hover=True): the pointer leaving says so too)
                connect(motion, "leave", on_motion_leave[Self.A], self_addr)
            external_call["gtk_widget_add_controller", NoneType](pw, motion)  # (on the snap box, as the canvas's other controllers: goal 79)
            if node.cursor != "":
                external_call["gtk_widget_set_cursor_from_name", NoneType](w, node.cursor.as_c_string_span())
            var pinch = 0
            if node.spacing != CANVAS_TAPS:  # (taps only: never a zoom)
                pinch = external_call["gtk_gesture_zoom_new", Int]()
                set_index(pinch, ci)
                connect3(pinch, "begin", on_pinch_begin[Self.A], self_addr)
                connect_any(pinch, "scale-changed", on_pinch[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](pw, pinch)
            var click = external_call["gtk_gesture_click_new", Int]()
            set_index(click, ci)
            connect_any(click, "released", on_click_released[Self.A], self_addr)
            external_call["gtk_widget_add_controller", NoneType](pw, click)
            var secondary = external_call["gtk_gesture_click_new", Int]()  # the right button: SECONDARY (a context menu)
            external_call["gtk_gesture_single_set_button", NoneType](secondary, c_uint(3))
            set_index(secondary, ci)
            connect_any(secondary, "released", on_secondary_released[Self.A], self_addr)
            external_call["gtk_widget_add_controller", NoneType](pw, secondary)
            var keys = 0
            if node.size == 1:  # Canvas(keys=True): a press gives it the keyboard
                external_call["gtk_widget_set_focusable", NoneType](w, c_int(1))
                keys = external_call["gtk_event_controller_key_new", Int]()
                set_index(keys, ci)
                connect_any(keys, "key-pressed", on_key_pressed[Self.A], self_addr)
                connect_any(keys, "key-released", on_key_released[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](w, keys)
                # (goal 79) while words are being written (App.takes_text) keys go through the system's input method first:
                # commits and preedits come back as text. It isn't the controller's own (on_key_pressed offers it the key):
                # it would take the letters of every app (review 6, M2)
                var im = external_call["gtk_im_multicontext_new", Int]()
                set_index(im, ci)
                external_call["gtk_im_context_set_client_widget", NoneType](im, w)
                var focus = external_call["gtk_event_controller_focus_new", Int]()
                set_index(focus, ci)
                connect_any(focus, "enter", on_canvas_focus[Self.A], self_addr)
                connect_any(focus, "leave", on_canvas_unfocus[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](w, focus)
                connect_any(im, "commit", on_im_commit[Self.A], self_addr)
                connect_any(im, "preedit-changed", on_im_preedit[Self.A], self_addr)
                c.im = im
                print("IME: context=" + String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](im))), flush=True)
            if node.size == 2:  # .passthrough(): it only shows; presses go to what's under it (.see_through(), size 3: nothing to do
                # here, every GTK canvas keeps its alpha; it takes presses as any canvas does)
                external_call["gtk_widget_set_can_target", NoneType](w, c_int(0))
                if snap != 0:
                    external_call["gtk_widget_set_can_target", NoneType](snap, c_int(0))
            c.drag = drag
            c.scroll = scroll
            c.click = click
            c.secondary = secondary
            c.keys = keys
            c.motion_ctl = motion
            c.pinch_ctl = pinch
            self.canvases.append(c^)
            self.arm(ci, self_addr)
            # A picture asks for its texture's size in pixels, which would grow the canvas each
            # redraw on a scaled screen: a scrolled window that never scrolls takes no size from it.
            self.widgets[i] = w
            var holder = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_policy", NoneType](holder, c_int(3), c_int(3))  # GTK_POLICY_EXTERNAL
            external_call["gtk_scrolled_window_set_child", NoneType](holder, snap if snap != 0 else w)
            if node.size != 1:  # (no Tab stop of its own, as on the web: only a canvas that takes keys is one; the scrolled
                external_call["gtk_widget_set_can_focus", NoneType](holder, c_int(0))  # window grabs itself by can-focus, not focusable)
            external_call["gtk_widget_set_size_request", NoneType](holder, c_int(-1 if sized else 320), c_int(-1 if node.sized_height() else 240))
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(-1), c_int(-1))
            if node.size == 2:
                external_call["gtk_widget_set_can_target", NoneType](holder, c_int(0))
            w = holder
        elif node.kind == SEGMENTED or node.kind == TABS:
            if getenv("MOJOUI_TEST") != "":  # (which build of the segmented control this libadwaita gave, for goal 106 C1)
                print("MOJOUI segmented: " + ("adw_toggle" if toggle_groups() else "linked"), flush=True)
            if toggle_groups():
                w = ccall("adw_toggle_group_new")  # GNOME's own segmented control
                for j in range(len(node.options)):
                    var t = ccall("adw_toggle_new")
                    var label = node.options[j]
                    _ = ccall("adw_toggle_set_label", t, label.as_c_string_span())
                    _ = ccall("adw_toggle_group_add", w, t)
                seg_set_active(w, node.value)
                connect3(w, "notify::active", on_toggle_group[Self.A], self_addr)
            else:  # (libadwaita before 1.7: linked toggle buttons, one chosen at a time)
                w = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(0))
                add_class(w, "linked")
                add_class(w, SEGMENTS)  # (what a theme's toggle-group rules style here: mojoui.gtkcss)
                external_call["gtk_widget_set_hexpand", NoneType](w, c_int(0))  # (its buttons share the width it is given, as AdwToggleGroup's do; it asks for none)
                var first = 0
                for j in range(len(node.options)):
                    var label = node.options[j]
                    var b = external_call["gtk_toggle_button_new_with_label", Int](label.as_c_string_span())
                    if first == 0:
                        first = b
                    else:
                        external_call["gtk_toggle_button_set_group", NoneType](b, first)
                    external_call["gtk_toggle_button_set_active", NoneType](b, c_int(1 if j == node.value else 0))
                    external_call["gtk_widget_set_hexpand", NoneType](b, c_int(1))
                    set_node(b, i)
                    set_index(b, j)
                    connect(b, "toggled", on_seg_button[Self.A], self_addr)
                    external_call["gtk_box_append", NoneType](w, b)
            if node.kind == TABS:
                add_class(w, "round")
        elif node.kind == RADIO:
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(4))
            var first = 0
            for j in range(len(node.options)):
                var label = node.options[j]
                var b = external_call["gtk_check_button_new_with_label", Int](label.as_c_string_span())
                if first == 0:
                    first = b
                else:
                    external_call["gtk_check_button_set_group", NoneType](b, first)  # radio look
                external_call["gtk_check_button_set_active", NoneType](b, c_int(1 if j == node.value else 0))
                set_node(b, i)
                set_index(b, j)
                connect(b, "toggled", on_radio[Self.A], self_addr)
                external_call["gtk_box_append", NoneType](w, b)
        elif node.kind == TEXTAREA:
            var view = external_call["gtk_text_view_new", Int]()
            external_call["gtk_text_view_set_wrap_mode", NoneType](view, c_int(2))  # GTK_WRAP_WORD
            external_call["gtk_text_view_set_left_margin", NoneType](view, c_int(8))
            external_call["gtk_text_view_set_top_margin", NoneType](view, c_int(8))
            var buffer = external_call["gtk_text_view_get_buffer", Int](view)
            var t = node.text
            external_call["gtk_text_buffer_set_text", NoneType](buffer, t.as_c_string_span(), c_int(-1))
            set_node(buffer, i)
            connect(buffer, "changed", on_text_changed[Self.A], self_addr)
            self.widgets[i] = view
            w = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_child", NoneType](w, view)
            add_class(w, "card")
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(-1 if sized else 320), c_int(node.size))
        elif node.kind == ALERT:
            var heading = node.text
            var body = node.hint
            w = external_call["adw_alert_dialog_new", Int](heading.as_c_string_span(), body.as_c_string_span())
            for j in range(len(node.options)):
                var id = String(j)
                var label = node.options[j]
                external_call["adw_alert_dialog_add_response", NoneType](w, id.as_c_string_span(), label.as_c_string_span())
            var cancel = String("0")  # Escape answers with the first button (Cancel), as on Apple platforms
            external_call["adw_alert_dialog_set_close_response", NoneType](w, cancel.as_c_string_span())
            set_node(w, i)
            connect3(w, "response", on_alert_response[Self.A], self_addr)
            _ = external_call["g_object_ref_sink", Int](w)
            self.dialog = w
            self.widgets[i] = w
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))  # nothing in the layout itself
        elif node.kind == NAVBAR:
            w = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(8))
            if node.msg != 0:
                var icon = String("go-previous-symbolic")
                var back = external_call["gtk_button_new_from_icon_name", Int](icon.as_c_string_span())
                add_class(back, "flat")
                var tip = String("Back")
                external_call["gtk_widget_set_tooltip_text", NoneType](back, tip.as_c_string_span())  # also its accessible name
                set_node(back, i)
                connect(back, "clicked", on_clicked[Self.A], self_addr)
                external_call["gtk_box_append", NoneType](w, back)
            var t = node.text
            var title = external_call["gtk_label_new", Int](t.as_c_string_span())
            add_class(title, "title-2")
            external_call["gtk_box_append", NoneType](w, title)
        elif node.kind == DATE:
            w = external_call["gtk_calendar_new", Int]()
            calendar_select(w, node.text)
            connect(w, "day-selected", on_day_selected[Self.A], self_addr)
        elif node.kind == ICON:
            var name = gtk_icon(node.text) + ("-light" if self.light_icons(node.name) else "")
            w = external_call["gtk_image_new_from_icon_name", Int](name.as_c_string_span())
            external_call["gtk_image_set_pixel_size", NoneType](w, c_int(node.size))
        elif node.kind == GRID:
            w = external_call["gtk_grid_new", Int]()
            external_call["gtk_grid_set_row_spacing", NoneType](w, c_uint(node.spacing))
            var col_gap = self.column_gap(node.name, node.spacing)  # (a role's column gap, as the web's column-gap: D-495)
            external_call["gtk_grid_set_column_spacing", NoneType](w, c_uint(col_gap))
            external_call["gtk_grid_set_column_homogeneous", NoneType](w, c_int(0 if node.style == 1 or len(node.options) > 0 else 1))  # (fitted: columns to their content; shares: fit_measures() sizes them)
            for k in range(len(node.children)):
                var child = self.build(node.children[k], self_addr)
                self.place_in_grid(i, node.children[k], child, k)
                external_call["gtk_grid_attach", NoneType](w, child, c_int(k % node.value), c_int(k // node.value), c_int(1), c_int(1))
        elif node.kind == LAZYLIST:
            var model = external_call["gtk_string_list_new", Int](0)
            var empty = String("")
            for _ in range(node.value):  # placeholders only; row text is asked for when a row is shown
                external_call["gtk_string_list_append", NoneType](model, empty.as_c_string_span())
            var selection = external_call["gtk_no_selection_new", Int](model)
            var factory = external_call["gtk_signal_list_item_factory_new", Int]()
            set_node(factory, i)
            connect3(factory, "setup", on_row_setup[Self.A], self_addr)
            connect3(factory, "bind", on_row_bind[Self.A], self_addr)
            connect3(factory, "unbind", on_row_unbind, self_addr)
            var list = external_call["gtk_list_view_new", Int](selection, factory)
            external_call["gtk_list_view_set_single_click_activate", NoneType](list, c_int(1))
            add_class(list, "boxed-list")
            set_node(list, i)
            connect3(list, "activate", on_row_activate[Self.A], self_addr)
            self.widgets[i] = list
            w = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_child", NoneType](w, list)
            external_call["gtk_scrolled_window_set_policy", NoneType](w, c_int(2), c_int(1))
            external_call["gtk_widget_set_size_request", NoneType](w, c_int(-1 if sized else 340), c_int(node.size))
        elif node.kind == SPACER:
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
            external_call["gtk_widget_set_hexpand", NoneType](w, c_int(1))
            external_call["gtk_widget_set_vexpand", NoneType](w, c_int(1))
        elif node.kind == SCROLL:
            w = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_policy", NoneType](w, c_int(2), c_int(1))  # never, automatic
            external_call["gtk_scrolled_window_set_max_content_height", NoneType](w, c_int(node.size if node.size > 0 else -1))  # (0: as tall as it is given)
            external_call["gtk_scrolled_window_set_propagate_natural_height", NoneType](w, c_int(1))
            external_call["gtk_scrolled_window_set_propagate_natural_width", NoneType](w, c_int(1))
            for c in node.children:
                var content = self.build(c, self_addr)
                external_call["gtk_widget_set_valign", NoneType](content, c_int(1))  # its own height: a taller scroll doesn't stretch it
                external_call["gtk_scrolled_window_set_child", NoneType](w, content)
            if node.value == 1:  # pinned: it follows its end as the content grows, unless scrolled up
                var adj = external_call["gtk_scrolled_window_get_vadjustment", Int](w)
                connect(adj, "changed", on_pin_changed, 0)
                connect(adj, "value-changed", on_pin_moved, 0)
        elif node.kind == DIALOG:
            var dlg = external_call["adw_dialog_new", Int]()
            var title = node.text
            external_call["adw_dialog_set_title", NoneType](dlg, title.as_c_string_span())
            external_call["adw_dialog_set_content_width", NoneType](dlg, c_int(node.w if node.w > 0 else 560))
            var box = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
            add_class(box, "mui-dialog")
            var head = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(12))
            add_class(head, "mui-dialog-head")
            var label = external_call["gtk_label_new", Int](title.as_c_string_span())
            add_class(label, "title-4")
            external_call["gtk_label_set_xalign", NoneType](label, Float32(0))
            external_call["gtk_widget_set_hexpand", NoneType](label, c_int(1))
            external_call["gtk_box_append", NoneType](head, label)
            var close_icon = String("window-close-symbolic")
            var close = external_call["gtk_button_new_from_icon_name", Int](close_icon.as_c_string_span())
            add_class(close, "flat")
            add_class(close, "circular")
            var close_tip = String("Close")
            external_call["gtk_widget_set_tooltip_text", NoneType](close, close_tip.as_c_string_span())
            set_node(close, i)
            connect(close, "clicked", on_overlay_close[Self.A], self_addr)
            external_call["gtk_box_append", NoneType](head, close)
            external_call["gtk_box_append", NoneType](box, head)
            for c in node.children:
                var content = self.build(c, self_addr)
                add_class(content, "mui-dialog-body")
                external_call["gtk_box_append", NoneType](box, content)
            external_call["adw_dialog_set_child", NoneType](dlg, box)
            set_node(dlg, i)
            connect(dlg, "closed", on_dialog_closed[Self.A], self_addr)
            _ = external_call["g_object_ref_sink", Int](dlg)
            self.dialog = dlg
            self.widgets[i] = dlg
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))  # nothing in the layout itself
        elif node.kind == CLIPBOARD or node.kind == ROUTE:  # nothing on screen (a Route is state here: no URL)
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
        elif node.kind == TABLE:  # a grid whose columns size to their content; each cell in a box wearing its role
            w = external_call["gtk_grid_new", Int]()
            add_class(w, "mui-table")  # (a theme's rules for what's in a table: its tick boxes, D-492)
            if node.style == 2:
                add_class(w, "mui-table-compact")
            var cols = max(node.value, 1)
            for k in range(len(node.children)):
                var child = self.build(node.children[k], self_addr)
                var col = k % cols
                var row = k // cols
                var cell = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(0))
                add_class(cell, "mui-tag-table-head" if row == 0 else "mui-tag-table-cell")
                # a dense table's cells wear the dense roles too, as the web's (D-493): table-dense-head/-cell, on a phone
                # the compact ones over them, a snug column's cells table-dense-snug; their words stay on one line, cut,
                # but in a column that wraps ("W")
                var lim = node.options[col] if col < len(node.options) else String("")
                if node.style == 1 or node.style == 2:
                    var compact = node.style == 2
                    var snug = row > 0 and not lim.startswith("T") and lim.endswith("S")
                    add_class(cell, "mui-tag-table-dense-head" if row == 0 else "mui-tag-table-dense-cell")
                    if compact:
                        add_class(cell, "mui-tag-table-dense-compact-head" if row == 0 else "mui-tag-table-dense-compact-cell")
                    if snug:
                        add_class(cell, "mui-tag-table-dense-snug")
                        if compact:
                            add_class(cell, "mui-tag-table-dense-compact-snug")
                    if lim != "W":
                        self.one_line_words(node.children[k])
                var num = col < node.hint.byte_length() and String(node.hint[byte=col]) == "R"
                if num:
                    add_class(cell, "mui-tag-table-num")
                if row > 0 and row - 1 < node.text.byte_length() and String(node.text[byte = row - 1]) == "1":
                    add_class(cell, "mui-tag-table-selected")
                external_call["gtk_widget_set_hexpand", NoneType](cell, c_int(1))
                # a cell's view fills the cell, as a block in the web's <td> does (words keep to their side); a button or a
                # tick box keeps its own width at its side
                var ck = self.rt.shown.nodes[node.children[k]].kind
                var keeps = ck == BUTTON or ck == TOGGLE
                external_call["gtk_widget_set_halign", NoneType](child, c_int((2 if num else 1) if keeps else 0))  # end, start or fill
                if ck == TEXT:
                    external_call["gtk_label_set_xalign", NoneType](self.widgets[node.children[k]], Float32(1 if num else 0))
                external_call["gtk_widget_set_valign", NoneType](child, c_int(3))  # centre
                external_call["gtk_widget_set_hexpand", NoneType](child, c_int(1))
                external_call["gtk_box_append", NoneType](cell, child)
                external_call["gtk_grid_attach", NoneType](w, cell, c_int(col), c_int(row), c_int(1), c_int(1))
            for col in range(cols):  # row -1: an empty box per column whose width fit_tables() sets (the column's share)
                external_call["gtk_grid_attach", NoneType](w, external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(0)), c_int(col), c_int(-1), c_int(1), c_int(1))
            # in a scroller that never shows a bar: the columns' shares are minimums, and they mustn't hold the window
            # at its width when it gets narrower (the next layout shares the new width)
            self.widgets[i] = w
            var holder = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_policy", NoneType](holder, c_int(3), c_int(2))  # EXTERNAL across, NEVER down
            external_call["gtk_scrolled_window_set_propagate_natural_width", NoneType](holder, c_int(1))
            external_call["gtk_scrolled_window_set_propagate_natural_height", NoneType](holder, c_int(1))
            external_call["gtk_scrolled_window_set_child", NoneType](holder, w)
            w = holder
        elif node.kind == TOAST:
            if self.toast != 0 and self.toast_text == node.text:  # the same toast, still up: keep it
                set_node(self.toast, i)
            else:
                if self.toast != 0:
                    set_node(self.toast, -1)
                    external_call["adw_toast_dismiss", NoneType](self.toast)
                    external_call["g_object_unref", NoneType](self.toast)
                var t = node.text
                var toast = external_call["adw_toast_new", Int](t.as_c_string_span())
                if len(node.options) > 0:
                    var action = node.options[0]
                    external_call["adw_toast_set_button_label", NoneType](toast, action.as_c_string_span())
                external_call["adw_toast_set_timeout", NoneType](toast, c_uint(node.size if node.size > 0 else 6))
                _ = external_call["g_object_ref", Int](toast)
                set_node(toast, i)
                connect(toast, "button-clicked", on_toast_action[Self.A], self_addr)
                connect(toast, "dismissed", on_toast_dismissed[Self.A], self_addr)
                self.toast = toast
                self.toast_text = node.text
                if self.toast_overlay != 0:
                    external_call["adw_toast_overlay_add_toast", NoneType](self.toast_overlay, toast)
            self.toast_claimed = True
            self.widgets[i] = self.toast
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
        elif node.kind == POPOVER:
            var box = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(8))
            add_class(box, "mui-popover")
            if node.hint != "" and node.style != 1:  # (a Spotlight's hint is for a screen reader: its card says it)
                var title = node.hint
                var label = external_call["gtk_label_new", Int](title.as_c_string_span())
                add_class(label, "title-4")
                external_call["gtk_label_set_xalign", NoneType](label, Float32(0))
                external_call["gtk_box_append", NoneType](box, label)
            for c in node.children:
                external_call["gtk_box_append", NoneType](box, self.build(c, self_addr))
            var popover = external_call["gtk_popover_new", Int]()
            var inside = box
            if node.style == 1:  # (a Spotlight's words wrap at its width, not at the window's)
                var wide = node.w if node.w > 0 else 400
                external_call["gtk_widget_set_size_request", NoneType](box, c_int(wide), c_int(-1))
                inside = external_call["adw_clamp_new", Int]()
                external_call["adw_clamp_set_maximum_size", NoneType](inside, c_int(wide))
                external_call["adw_clamp_set_tightening_threshold", NoneType](inside, c_int(wide))
                external_call["adw_clamp_set_child", NoneType](inside, box)
            external_call["gtk_popover_set_child", NoneType](popover, inside)
            external_call["gtk_popover_set_position", NoneType](popover, c_int(3))  # GTK_POS_BOTTOM
            add_class(popover, "mui-popover-surface")
            connect(popover, "map", on_popover_map, 0)  # (once it shows, the keyboard goes in: arrows and Return pick)
            var arrows = external_call["gtk_event_controller_key_new", Int]()
            connect_any(arrows, "key-pressed", on_popover_key, popover)
            external_call["gtk_widget_add_controller", NoneType](popover, arrows)
            var anchor = self.anchor_of(node.text)
            external_call["gtk_widget_set_parent", NoneType](popover, anchor)
            var at_x = node.x
            var at_y = node.y
            if node.style == 1:  # (a Spotlight stays while the person uses what it points at: a click elsewhere isn't its close)
                external_call["gtk_popover_set_autohide", NoneType](popover, c_int(0))
                if anchor != self.window:
                    connect(popover, "map", on_spotlight_map, node.w if node.w > 0 else 400)
                else:  # (it points at nothing: in the window's middle)
                    external_call["gtk_popover_set_has_arrow", NoneType](popover, c_int(0))
                    at_x = max(Int(external_call["gtk_widget_get_width", c_int](anchor)), 900) // 2
                    at_y = max(Int(external_call["gtk_widget_get_height", c_int](anchor)), 600) // 4
            if at_x != 0 or at_y != 0:
                var rect = List[Int32](length=4, fill=0)
                rect[0] = Int32(at_x)
                rect[1] = Int32(at_y)
                rect[2] = 1
                rect[3] = 1
                external_call["gtk_popover_set_pointing_to", NoneType](popover, Int(rect.unsafe_ptr()))
                _ = len(rect)
            set_node(popover, i)
            connect(popover, "closed", on_menu_closed[Self.A], self_addr)
            self.popovers.append(popover)
            self.popups.append(popover)
            self.widgets[i] = popover
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
        elif node.kind == MENUBAR:
            w = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(2))
            add_class(w, "mui-menubar")
            for c in node.children:
                external_call["gtk_box_append", NoneType](w, self.build(c, self_addr))
        elif node.kind == MENU:
            var box = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
            add_class(box, "mui-menu-items")
            for c in node.children:
                external_call["gtk_box_append", NoneType](box, self.build(c, self_addr))
            var popover = external_call["gtk_popover_new", Int]()
            external_call["gtk_popover_set_child", NoneType](popover, box)
            external_call["gtk_popover_set_has_arrow", NoneType](popover, c_int(0))
            external_call["gtk_popover_set_position", NoneType](popover, c_int(3))  # GTK_POS_BOTTOM
            add_class(popover, "mui-menu-popover")
            if node.style == 1:  # a context menu: over its anchor at (x, y); closing it (not through an item) is on_close
                var anchor = self.anchor_of(node.text)
                var rect = List[Int32](length=4, fill=0)
                rect[0] = Int32(node.x)
                rect[1] = Int32(node.y)
                rect[2] = 1
                rect[3] = 1
                external_call["gtk_widget_set_parent", NoneType](popover, anchor)
                external_call["gtk_popover_set_pointing_to", NoneType](popover, Int(rect.unsafe_ptr()))
                _ = len(rect)
                set_node(popover, i)
                connect(popover, "closed", on_menu_closed[Self.A], self_addr)
                self.popovers.append(popover)
                self.popups.append(popover)
                self.widgets[i] = popover
                w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))  # nothing in the layout itself
            else:
                var t = node.text
                w = external_call["gtk_menu_button_new", Int]()
                external_call["gtk_menu_button_set_label", NoneType](w, t.as_c_string_span())
                external_call["gtk_menu_button_set_popover", NoneType](w, popover)
                add_class(w, "flat")
                add_class(w, "mui-menu")
        elif node.kind == ITEM:
            if node.style == 1:
                w = external_call["gtk_separator_new", Int](c_int(HORIZONTAL))
                add_class(w, "mui-menu-sep")
            elif node.style == 2:
                var t = node.text
                w = external_call["gtk_label_new", Int](t.as_c_string_span())
                external_call["gtk_label_set_xalign", NoneType](w, Float32(0))
                add_class(w, "mui-menu-label")
            else:
                var row = external_call["gtk_box_new", Int](c_int(HORIZONTAL), c_int(10))
                var lead: Int
                if node.value & CHECKED != 0:
                    var check = String("object-select-symbolic")
                    lead = external_call["gtk_image_new_from_icon_name", Int](check.as_c_string_span())
                elif node.hint != "":
                    var icon = gtk_icon(node.hint)
                    lead = external_call["gtk_image_new_from_icon_name", Int](icon.as_c_string_span())
                else:
                    lead = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
                external_call["gtk_widget_set_size_request", NoneType](lead, c_int(16), c_int(-1))
                external_call["gtk_box_append", NoneType](row, lead)
                var t = node.text
                var label = external_call["gtk_label_new", Int](t.as_c_string_span())
                external_call["gtk_label_set_xalign", NoneType](label, Float32(0))
                external_call["gtk_widget_set_hexpand", NoneType](label, c_int(1))
                external_call["gtk_box_append", NoneType](row, label)
                if len(node.children) > 0:  # a submenu: its own popover, opening to the right
                    var arrow = String("›")
                    var tail = external_call["gtk_label_new", Int](arrow.as_c_string_span())
                    add_class(tail, "mui-menu-key")
                    external_call["gtk_box_append", NoneType](row, tail)
                    var box = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
                    add_class(box, "mui-menu-items")
                    for c in node.children:
                        external_call["gtk_box_append", NoneType](box, self.build(c, self_addr))
                    var sub = external_call["gtk_popover_new", Int]()
                    external_call["gtk_popover_set_child", NoneType](sub, box)
                    external_call["gtk_popover_set_has_arrow", NoneType](sub, c_int(0))
                    external_call["gtk_popover_set_position", NoneType](sub, c_int(1))  # GTK_POS_RIGHT
                    add_class(sub, "mui-menu-popover")
                    w = external_call["gtk_menu_button_new", Int]()
                    external_call["gtk_menu_button_set_child", NoneType](w, row)
                    external_call["gtk_menu_button_set_popover", NoneType](w, sub)
                    external_call["gtk_menu_button_set_direction", NoneType](w, c_int(1))  # GTK_ARROW_RIGHT
                else:
                    if len(node.options) > 0:
                        var key = node.options[0]
                        var tail = external_call["gtk_label_new", Int](key.as_c_string_span())
                        add_class(tail, "mui-menu-key")
                        external_call["gtk_box_append", NoneType](row, tail)
                    w = external_call["gtk_button_new", Int]()
                    external_call["gtk_button_set_child", NoneType](w, row)
                    connect(w, "clicked", on_item_clicked[Self.A], self_addr)
                add_class(w, "flat")
                add_class(w, "mui-menu-item")
                if node.value & DANGER != 0:
                    add_class(w, "mui-danger")
                if node.value & DISABLED != 0:
                    external_call["gtk_widget_set_sensitive", NoneType](w, c_int(0))
        elif node.kind == OVERLAY:
            w = external_call["gtk_overlay_new", Int]()
            for k in range(len(node.children)):
                var c = node.children[k]
                var child = self.build(c, self_addr)
                if k == 0:
                    external_call["gtk_widget_set_hexpand", NoneType](child, c_int(1))
                    external_call["gtk_widget_set_vexpand", NoneType](child, c_int(1))
                    external_call["gtk_overlay_set_child", NoneType](w, child)
                elif self.rt.shown.nodes[c].fills and self.rt.shown.nodes[c].grows:  # a layer that covers the whole overlay (.fill().grow(): mojoui.orb.RimView, the cloud frame)
                    external_call["gtk_widget_set_halign", NoneType](child, c_int(0))
                    external_call["gtk_widget_set_valign", NoneType](child, c_int(0))
                    external_call["gtk_overlay_add_overlay", NoneType](w, child)
                elif self.rt.shown.nodes[c].x == STRETCH:  # a band (.pin(STRETCH, START or END)): the overlay's whole width at its top or bottom edge, no margin, its own height (mojoui.stage's TV, D-6711)
                    external_call["gtk_widget_set_halign", NoneType](child, c_int(0))
                    external_call["gtk_widget_set_valign", NoneType](child, c_int(2 if self.rt.shown.nodes[c].y == END else 1))
                    external_call["gtk_overlay_add_overlay", NoneType](w, child)
                else:  # an island: pinned to an edge, 12 pt in, its natural size
                    ref pin = self.rt.shown.nodes[c]
                    external_call["gtk_widget_set_halign", NoneType](child, c_int(1 if pin.x == START else (2 if pin.x == END else ALIGN_CENTER)))
                    external_call["gtk_widget_set_valign", NoneType](child, c_int(2 if pin.y == END else 1))
                    external_call["gtk_widget_set_margin_top", NoneType](child, c_int(12))
                    external_call["gtk_widget_set_margin_bottom", NoneType](child, c_int(12))
                    external_call["gtk_widget_set_margin_start", NoneType](child, c_int(12))
                    external_call["gtk_widget_set_margin_end", NoneType](child, c_int(12))
                    add_class(child, "mui-island")
                    external_call["gtk_overlay_add_overlay", NoneType](w, child)
        elif node.kind == BOARD:
            var inner: Int
            if self.window_w != 0 and self.window_w < 720:  # a phone-width window: the objects as a list
                self.board_list = True
                inner = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(16))
                for c in node.children:
                    if self.rt.shown.nodes[c].kind == FIELD and self.rt.shown.nodes[c].value >= 1:
                        continue  # an in-place editor has no cell to sit over in the list
                    var child = self.build(c, self_addr)
                    external_call["gtk_widget_set_halign", NoneType](child, c_int(0))  # fill the width
                    external_call["gtk_widget_set_hexpand", NoneType](child, c_int(1))
                    external_call["gtk_box_append", NoneType](inner, child)
            else:
                inner = external_call["gtk_fixed_new", Int]()
                var scale = board_scale(node)
                external_call["gtk_widget_set_size_request", NoneType](inner, c_int(Int(Float64(node.spacing) * scale + 0.5)), c_int(Int(Float64(node.size) * scale + 0.5)))
                external_call["gtk_widget_set_hexpand", NoneType](inner, c_int(1))  # at least the visible page (its dotted
                external_call["gtk_widget_set_vexpand", NoneType](inner, c_int(1))  # background); positions stay absolute
                # One drag gesture on the board itself (never on the object it moves: a gesture
                # measures from the widget it's attached to, so a moving widget would measure
                # against itself and jitter); drag-begin finds the object under the pointer.
                var drag = external_call["gtk_gesture_drag_new", Int]()
                set_index(drag, len(self.boards))  # its first child in self.boards
                connect_any(drag, "drag-begin", on_board_drag_begin[Self.A], self_addr)
                connect_any(drag, "drag-update", on_board_drag_update[Self.A], self_addr)
                connect_any(drag, "drag-end", on_board_drag_end[Self.A], self_addr)
                if is_free(node.text):  # (a free canvas: its edges are grabbed before the card's own content sees the press)
                    external_call["gtk_event_controller_set_propagation_phase", NoneType](drag, c_int(1))  # GTK_PHASE_CAPTURE
                external_call["gtk_widget_add_controller", NoneType](inner, drag)
                self.board_drags.append((i, drag))
                if is_free(node.text):  # (Ctrl+wheel zooms the page; its scrolling tells the app what shows, mojoui.freeboard)
                    var wheel = external_call["gtk_event_controller_scroll_new", Int](c_int(3))  # BOTH_AXES
                    external_call["gtk_event_controller_set_propagation_phase", NoneType](wheel, c_int(1))
                    var wkey = String(BOARD_DRAG_KEY)
                    external_call["g_object_set_data", NoneType](wheel, wkey.as_c_string_span(), drag)
                    connect_any(wheel, "scroll", on_board_wheel[Self.A], self_addr)
                    external_call["gtk_widget_add_controller", NoneType](inner, wheel)
                if board_clips(node):  # (a tiled Board: the pointer says what a press does, as the web's cursors)
                    var motion = external_call["gtk_event_controller_motion_new", Int]()
                    var key = String(BOARD_DRAG_KEY)
                    external_call["g_object_set_data", NoneType](motion, key.as_c_string_span(), drag)
                    connect_any(motion, "motion", on_board_motion[Self.A], self_addr)
                    external_call["gtk_widget_add_controller", NoneType](inner, motion)
                for k in range(len(node.children)):
                    var c = node.children[k]
                    self.clip_node = c if board_clips(node) and self.rt.shown.nodes[c].name != "board-guide" else -1  # (a snap guide is a bare line)
                    var child = self.build(c, self_addr)
                    external_call["gtk_fixed_put", NoneType](inner, child, Float64(self.rt.shown.nodes[c].x), Float64(self.rt.shown.nodes[c].y))
                    if scale != 1.0:
                        place_board_child(inner, child, self.rt.shown.nodes[c].x, self.rt.shown.nodes[c].y, scale)
                    self.boards.append(BoardChild(i, c, k, child, inner, drag))
                    set_board_tone(child, board_tone(node, k))
            # The page scrolls when it's bigger than the room it's given (both ways).
            w = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_policy", NoneType](w, c_int(1), c_int(1))  # automatic, automatic
            external_call["gtk_scrolled_window_set_child", NoneType](w, inner)
            add_class(inner, "mui-board")
            if is_free(node.text):  # (a free canvas: every edge resizes, so no corner grip; mojoui.boardlook)
                add_class(inner, "mui-board-free")
            add_class(w, "mui-board-scroll")  # (the sheet's frame: a theme can ring it, as the web's .board-scroll)
            self.widgets[i] = inner  # patches move and size the board's own widget
            self.board_scrollers.append((i, w))
            if is_free(node.text) and not self.board_list:  # (the page scrolled: the app hears what shows once it stops)
                connect_any(external_call["gtk_scrolled_window_get_hadjustment", Int](w), "value-changed", on_board_scrolled[Self.A], self_addr)
                connect_any(external_call["gtk_scrolled_window_get_vadjustment", Int](w), "value-changed", on_board_scrolled[Self.A], self_addr)
            if node.value != 0 and node.value != self.revealed:
                self.reveal_pending = i
        elif node.kind == DRAG or node.kind == DROP or node.kind == EMBED or node.kind == WEBCOMP:  # one child, in a box that drags, takes drops, or stands in for a page
            w = external_call["gtk_box_new", Int](c_int(VERTICAL), c_int(0))
            for c in node.children:
                external_call["gtk_box_append", NoneType](w, self.build_child(i, c, self_addr))
            if node.kind == DRAG:  # a GtkDragSource carrying the payload as a string (a local drop reads it straight)
                var src = external_call["gtk_drag_source_new", Int]()
                external_call["gtk_drag_source_set_actions", NoneType](src, c_int(GDK_ACTION_COPY))
                var gv = List[Int](length=3, fill=0)  # (a GValue: its type, then two words)
                _ = external_call["g_value_init", Int](Int(gv.unsafe_ptr()), Int(G_TYPE_STRING))
                var payload = node.text
                external_call["g_value_set_string", NoneType](Int(gv.unsafe_ptr()), payload.as_c_string_span())
                var provider = external_call["gdk_content_provider_new_for_value", Int](Int(gv.unsafe_ptr()))
                external_call["g_value_unset", NoneType](Int(gv.unsafe_ptr()))
                _ = gv[0]  # (keeps the GValue's memory alive through the calls above: an address doesn't)
                external_call["gtk_drag_source_set_content", NoneType](src, provider)
                external_call["g_object_unref", NoneType](provider)
                external_call["gtk_widget_add_controller", NoneType](w, src)
                var key = String(DRAG_KEY)
                external_call["g_object_set_data", NoneType](w, key.as_c_string_span(), src)
            elif node.kind == DROP:  # a GtkDropTarget for strings: its drop sends the node's on_drop with the text
                var target = external_call["gtk_drop_target_new", Int](Int(G_TYPE_STRING), c_int(GDK_ACTION_COPY))
                set_node(target, i)
                connect_any(target, "drop", on_drop[Self.A], self_addr)
                external_call["gtk_widget_add_controller", NoneType](w, target)
                var key = String(DROP_KEY)
                external_call["g_object_set_data", NoneType](w, key.as_c_string_span(), target)
                if node.msg2 != 0:  # on_file: a second target for files from outside (the file manager's GdkFileList)
                    var files = external_call["gtk_drop_target_new", Int](external_call["gdk_file_list_get_type", Int](), c_int(GDK_ACTION_COPY))
                    set_node(files, i)
                    connect_any(files, "drop", on_drop_files[Self.A], self_addr)
                    external_call["gtk_widget_add_controller", NoneType](w, files)
                    var fkey = String(DROP_FILES_KEY)
                    external_call["g_object_set_data", NoneType](w, fkey.as_c_string_span(), files)
            elif node.kind == WEBCOMP:  # its widget in a WebKitGTK view of its own (kept across rebuilds), else `instead`
                self.place_webview(i, w, self_addr)
            elif node.size > 0 and not node.sized_height():
                external_call["gtk_widget_set_size_request", NoneType](w, c_int(-1), c_int(node.size))
        else:
            var orientation = VERTICAL if node.kind == VSTACK else HORIZONTAL
            w = external_call["gtk_box_new", Int](c_int(orientation), c_int(node.spacing))
            if node.kind == VSTACK and (node.style == CARD or node.style == CARD_WARN or node.style == CARD_GOOD):
                add_class(w, "card")  # libadwaita's own card look
                add_class(w, "mui-card")
                if node.style == CARD_WARN:
                    add_class(w, "mui-warn")
                elif node.style == CARD_GOOD:
                    add_class(w, "mui-good")
            if node.kind == HSTACK:
                external_call["gtk_widget_set_halign", NoneType](w, c_int(ALIGN_CENTER))
                if self.equal_shares(i):
                    external_call["gtk_box_set_homogeneous", NoneType](w, c_int(1))
            # justify: GtkBox packs from the start; invisible expanding spacers do the rest.
            var j = node.justify_items
            for c in node.children:  # a growing child takes all the free space: no spacers
                if self.rt.shown.nodes[c].grows:
                    j = AUTO
            if j == CENTER or j == END:
                external_call["gtk_box_append", NoneType](w, spacer(orientation))
            for k in range(len(node.children)):
                var c = node.children[k]
                if j == BETWEEN and k > 0:
                    external_call["gtk_box_append", NoneType](w, spacer(orientation))
                var child = self.build_child(i, c, self_addr)
                external_call["gtk_box_append", NoneType](w, child)
            if j == CENTER:
                external_call["gtk_box_append", NoneType](w, spacer(orientation))
        if node.kind == BUTTON and node.value == BUTTON_DISABLED:  # (View.disabled(): greyed, takes no clicks, goal 106 C7)
            external_call["gtk_widget_set_sensitive", NoneType](w, c_int(0))
        set_node(w, i)
        if self.widgets[i] == 0:  # (some branches already stored an inner control)
            self.widgets[i] = w
        var outer = self.apply_layout(i, w)
        if i == self.clip_node:  # (a Board child: held in a clip exactly its size, as the web's absolute box with overflow hidden)
            self.clip_node = -1
            outer = board_clip(outer, self.rt.shown.nodes[i])
        self.outers[i] = outer
        return outer

    def show(mut self, self_addr: Int):
        """(Re)builds the window's content from rt.shown."""
        var t_show = perf_counter_ns()
        set_busy(True)
        if self.dialog != 0:  # the previous screen's alert (or dialog) goes with it
            set_node(self.dialog, -1)  # (closing now isn't on_close: the screen is being replaced)
            _ = external_call["adw_dialog_force_close", c_int](self.dialog)
            external_call["g_object_unref", NoneType](self.dialog)
            self.dialog = 0
        for pop in self.popovers:  # and its context menus (parented to anchors, not in the layout)
            set_node(pop, -1)  # (closing now isn't on_close: the screen is being replaced)
            external_call["gtk_popover_popdown", NoneType](pop)
            external_call["gtk_widget_unparent", NoneType](pop)
        self.popovers = List[Int]()
        self.popups = List[Int]()
        if len(held_input()[]) > 0 or self.paste_node >= 0:
            var map = List[Int]()
            if len(self.built.nodes) > 0:  # (a rebuild waited: what its widgets showed, against what comes)
                var d = diff(self.built, self.rt.shown)
                map = List[Int](length=len(self.built.nodes), fill=-1)
                for j in range(len(d.kept)):
                    if d.kept[j] >= 0:
                        map[d.kept[j]] = j
                if not d.rebuild:
                    for j in range(len(map)):
                        map[j] = j
            self.name_held(map)
            if self.paste_node >= 0 and len(self.built.nodes) > 0:
                self.paste_node = map[self.paste_node] if self.paste_node < len(map) and map[self.paste_node] >= 0 else same_view(self.built, self.rt.shown, self.paste_node)
        self.has_pending = False  # (a full rebuild covers any partial one waiting)
        self.full_waits = False
        self.built = View([])
        self.new_of_old = List[Int]()
        self.widgets = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.outers = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.kinds = List[Int](capacity=len(self.rt.shown.nodes))
        self.ids = List[Int](capacity=len(self.rt.shown.nodes))
        self.id_node = List[Int](capacity=len(self.rt.shown.nodes))
        for k in range(len(self.rt.shown.nodes)):
            self.kinds.append(self.rt.shown.nodes[k].kind)
            self.ids.append(k)
            self.id_node.append(k)
        self.publish_ids()
        self.settle_held()
        self.release_canvases(List[Bool]())
        self.canvases = List[GtkCanvas]()
        self.boards = List[BoardChild]()
        self.board_scrollers = List[Tuple[Int, Int]]()
        self.board_drags = List[Tuple[Int, Int]]()
        self.echo_node = -1
        var root = self.build(0, self_addr)
        self.flush_layout_css()
        self.ch_cache = Dict[Int, Float64]()
        self.refresh_fit_nodes()
        if self.rt.shown.nodes[0].grows or self.rt.shown.nodes[0].fills:  # the screen fills the window
            external_call["gtk_widget_set_valign", NoneType](root, c_int(0))
            external_call["gtk_widget_set_halign", NoneType](root, c_int(0))
        else:
            external_call["gtk_widget_set_valign", NoneType](root, c_int(ALIGN_CENTER))
            external_call["gtk_widget_set_margin_top", NoneType](root, c_int(32))
            external_call["gtk_widget_set_margin_bottom", NoneType](root, c_int(32))
            external_call["gtk_widget_set_margin_start", NoneType](root, c_int(32))
            external_call["gtk_widget_set_margin_end", NoneType](root, c_int(32))
        if self.toast_overlay == 0:  # toasts float over whatever screen is up
            self.toast_overlay = external_call["adw_toast_overlay_new", Int]()
            self.morph_overlay = external_call["gtk_overlay_new", Int]()  # (a view transition's old picture lies over it: begin_morph)
            external_call["gtk_overlay_set_child", NoneType](self.morph_overlay, self.toast_overlay)
            install_morph_css()  # (the root wears mui-morph-root only while a morph settles: a transform and a transition left on every
            # app's content root all the time made pnote's GPU canvas miss a refresh now and then, D-8220)
            external_call["gtk_window_set_child", NoneType](self.window, self.morph_overlay)
            self.morph_live = external_call["gtk_widget_paintable_new", Int](self.window)
            # (a screen taller than the window scrolls instead of growing the window past the size asked for, as the
            # web's page does; across, the screen's own minimum still holds: D-440)
            self.page = external_call["gtk_scrolled_window_new", Int]()
            external_call["gtk_scrolled_window_set_policy", NoneType](self.page, c_int(2), c_int(1))  # NEVER across, AUTOMATIC down
            external_call["adw_toast_overlay_set_child", NoneType](self.toast_overlay, self.page)
        external_call["gtk_scrolled_window_set_child", NoneType](self.page, root)
        if self.toast != 0 and not self.toast_claimed:  # the new screen has no toast: the old one goes
            set_node(self.toast, -1)
            external_call["adw_toast_dismiss", NoneType](self.toast)
            external_call["g_object_unref", NoneType](self.toast)
            self.toast = 0
            self.toast_text = ""
        self.toast_claimed = False
        if self.reveal_pending >= 0:
            _ = external_call["gtk_widget_add_tick_callback", c_uint](root, on_reveal_tick[Self.A], self_addr, 0)
        if self.dialog != 0 and (getenv("MOJOUI_TEST") == "" or getenv("MOJOUI_SHOT") != ""):  # plain tests drive it unseen
            external_call["adw_dialog_present", NoneType](self.dialog, self.window)
        for pop in self.popups:  # a context menu opens once its anchor is in the window
            external_call["gtk_popover_popup", NoneType](pop)
        self.popups = List[Int]()
        self.focus_after_build(List[Bool](length=len(self.rt.shown.nodes), fill=True))
        self.sync_webviews(self_addr)
        set_busy(False)
        self.flush_wakes_soon(self_addr)
        if self.rt.trace:
            print("TRACE: rebuild " + ms(perf_counter_ns() - t_show) + " widgets " + String(len(self.rt.shown.nodes)))

    def focus_after_build(mut self, fresh: List[Bool]):
        """After new widgets went up: an in-place editor takes the keyboard, or it goes back to the canvas that had it.
        fresh: which nodes were just built (an editor that stayed keeps its text and caret)."""
        var editor = False
        for k in range(len(self.rt.shown.nodes)):  # an in-place editor (.focused()) takes the keyboard, its text selected
            if self.rt.shown.nodes[k].kind == FIELD and self.rt.shown.nodes[k].value >= 1 and self.widgets[k] != 0:
                editor = True
                self.editor_node = k
                if not fresh[k]:
                    continue
                if self.rt.shown.nodes[k].value == 1:
                    _ = external_call["gtk_widget_grab_focus", c_int](self.widgets[k])
                    external_call["gtk_editable_select_region", NoneType](self.widgets[k], c_int(0), c_int(-1))
                else:  # .echo(): the canvas typing into it keeps the keyboard
                    external_call["gtk_editable_set_position", NoneType](self.widgets[k], c_int(-1))  # (a click goes on from the end)
                    for c in self.canvases:
                        if c.node == self.key_node:
                            self.grab_quietly(c.widget)
                self.focus = -1
        if not editor:
            self.editor_keys = 0
            if self.editor_open and (self.focus < 0 or self.focus == self.editor_node):  # an in-place editor closed (not
                self.focus = -1  # by someone typing in another field): the keyboard goes back to the canvas it came from
                for c in self.canvases:
                    if c.node == self.key_node:
                        self.grab_quietly(c.widget)
        self.editor_open = editor
        if not editor and self.focus < 0:  # no text field has the keyboard: a canvas that takes keys gets it (arrows work at once)
            var root_focus = external_call["gtk_root_get_focus", Int](self.window) if self.window != 0 else 0
            var typing = root_focus != 0 and Int(external_call["g_type_check_instance_is_a", c_int](root_focus, external_call["gtk_editable_get_type", Int]())) != 0
            if not typing:
                for c in self.canvases:
                    if c.keys != 0:
                        self.grab_quietly(c.widget)
                        self.key_node = c.node
                        break
        if 0 <= self.focus < len(self.widgets) and self.rt.shown.nodes[self.focus].kind == FIELD:
            _ = external_call["gtk_entry_grab_focus_without_selecting", c_int](self.widgets[self.focus])  # keep typing
        self.focus = -1

    def grab_quietly(self, widget: Int):
        """Gives `widget` the keyboard without scrolling a board to it: the host's own focus moves (the keyboard back to
        the grid after a popover) mustn't move the page under the person; their Tab still scrolls as GTK does."""
        var viewports = List[Int]()
        for bs in self.board_scrollers:
            var child = external_call["gtk_scrolled_window_get_child", Int](bs[1])
            if child != 0 and Int(external_call["g_type_check_instance_is_a", c_int](child, external_call["gtk_viewport_get_type", Int]())) != 0:
                external_call["gtk_viewport_set_scroll_to_focus", NoneType](child, c_int(0))
                viewports.append(child)
        _ = external_call["gtk_widget_grab_focus", c_int](widget)
        for v in viewports:
            external_call["gtk_viewport_set_scroll_to_focus", NoneType](v, c_int(1))

    def publish_ids(self):
        """Hands set_node()/get_node() the id tables (kept on the GApplication: they're free functions)."""
        set_app_data("mojoui-ids", Int(self.ids.unsafe_ptr()))
        set_app_data("mojoui-ids-n", len(self.ids))
        set_app_data("mojoui-id-node", Int(self.id_node.unsafe_ptr()))
        set_app_data("mojoui-id-node-n", len(self.id_node))

    def anchor_of(self, tag: String) -> Int:
        """The widget of the view tagged `tag`, for a popover; none, or no tag: the window. (An empty tag matched the untagged
        views, once one inside the popover itself: GTK realized the two for ever.)"""
        var found = self.window
        if tag != "":
            for k in range(min(len(self.rt.shown.nodes), len(self.widgets))):
                if self.rt.shown.nodes[k].name == tag and self.widgets[k] != 0:
                    found = self.widgets[k]
        return found

    def update_part(mut self, self_addr: Int):
        """A partial rebuild (Diff.partial): the widgets the diff kept stay as they are (with their hover, scroll,
        focus, animations and a drag in progress); only the new parts are built, and only the stacks whose children
        changed lay them out again."""
        var t0 = perf_counter_ns()
        set_busy(True)
        self.has_pending = False
        for j in self.pending.resync:  # a Board shown as a list (a narrow window), or one with no objects yet: whole
            if self.rt.shown.nodes[j].kind == BOARD and (self.board_list or not self.board_drag(self.pending.kept[j])):
                self.show(self_addr)
                return
        var key_before = self.key_node
        var kept = self.pending.kept.copy()
        var resync = self.pending.resync.copy()
        var patches = self.pending.patches.copy()
        ref nodes = self.rt.shown.nodes
        var n = len(nodes)
        var old_n = len(self.widgets)
        var new_of_old = List[Int](length=old_n, fill=-1)
        for j in range(n):
            if kept[j] >= 0:
                new_of_old[kept[j]] = j
        self.name_held(new_of_old)
        # What went: its dialog closes, its popovers go (the rest goes with the widgets that held it).
        for o in range(old_n):
            if new_of_old[o] >= 0 or self.widgets[o] == 0:
                continue
            var kind = self.kinds[o]
            if (kind == DIALOG or kind == ALERT) and self.widgets[o] == self.dialog:
                set_node(self.dialog, -1)  # (closing now isn't on_close: the app took it away)
                _ = external_call["adw_dialog_force_close", c_int](self.dialog)
                external_call["g_object_unref", NoneType](self.dialog)
                self.dialog = 0
            elif kind == POPOVER or kind == MENU:
                var rest = List[Int]()
                for pop in self.popovers:
                    if pop == self.widgets[o]:
                        set_node(pop, -1)
                        external_call["gtk_popover_popdown", NoneType](pop)
                        external_call["gtk_widget_unparent", NoneType](pop)
                    else:
                        rest.append(pop)
                self.popovers = rest^
        # Ids: the kept nodes keep theirs (their widgets' data stays right); the rest are new.
        var free = List[Int]()  # (the ids of nodes that went: their widgets are gone, so the ids can be used again)
        for o in range(old_n):
            if new_of_old[o] < 0 and o < len(self.ids) and 0 <= self.ids[o] < len(self.id_node):
                self.id_node[self.ids[o]] = -1
                free.append(self.ids[o])
        var ids = List[Int](length=n, fill=-1)
        for j in range(n):
            if kept[j] >= 0:
                ids[j] = self.ids[kept[j]]
                self.id_node[ids[j]] = j
            elif len(free) > 0:
                ids[j] = free.pop()
                self.id_node[ids[j]] = j
            else:
                ids[j] = len(self.id_node)
                self.id_node.append(j)
        self.ids = ids^
        self.publish_ids()
        self.settle_held()
        self.built = View([])
        self.new_of_old = List[Int]()
        var widgets = List[Int](length=n, fill=0)
        var outers = List[Int](length=n, fill=0)
        var kinds = List[Int](capacity=n)
        for j in range(n):
            kinds.append(nodes[j].kind)
            if kept[j] >= 0:
                widgets[j] = self.widgets[kept[j]]
                outers[j] = self.outers[kept[j]]
        self.widgets = widgets^
        self.outers = outers^
        self.kinds = kinds^
        # Canvases and boards that stay are renumbered (and their controllers told their new place in the list).
        var staying = List[Bool](length=len(self.canvases), fill=False)
        for k in range(len(self.canvases)):
            var cn = self.canvases[k].node
            staying[k] = cn >= 0 and cn < old_n and new_of_old[cn] >= 0
        self.release_canvases(staying)
        var canvases = List[GtkCanvas]()
        for ref c in self.canvases:
            if c.node >= 0 and c.node < old_n and new_of_old[c.node] >= 0:
                var moved = c.copy()
                moved.node = new_of_old[c.node]
                var ci = len(canvases)
                for ctl in [moved.widget, moved.drag, moved.scroll, moved.click, moved.secondary, moved.keys, moved.motion_ctl, moved.pinch_ctl]:
                    if ctl != 0:
                        set_index(ctl, ci)
                canvases.append(moved^)
        self.canvases = canvases^
        var boards = List[BoardChild]()
        var last_drag = 0
        for ref b in self.boards:
            if b.board >= 0 and b.board < old_n and new_of_old[b.board] >= 0 and new_of_old[b.node] >= 0:
                var moved = b.copy()
                moved.board = new_of_old[b.board]
                moved.node = new_of_old[b.node]
                if moved.drag != last_drag:  # (a board's drag knows its first child's place in the list)
                    set_index(moved.drag, len(boards))
                    last_drag = moved.drag
                boards.append(moved^)
        self.boards = boards^
        var scrollers = List[Tuple[Int, Int]]()
        for bs in self.board_scrollers:
            if 0 <= bs[0] < old_n and new_of_old[bs[0]] >= 0:
                scrollers.append((new_of_old[bs[0]], bs[1]))
        self.board_scrollers = scrollers^
        var drags = List[Tuple[Int, Int]]()
        for bd in self.board_drags:
            if 0 <= bd[0] < old_n and new_of_old[bd[0]] >= 0:
                drags.append((new_of_old[bd[0]], bd[1]))
        self.board_drags = drags^
        self.focus = new_of_old[self.focus] if 0 <= self.focus < old_n else -1
        self.key_node = new_of_old[self.key_node] if 0 <= self.key_node < old_n else -1
        self.editor_node = new_of_old[self.editor_node] if 0 <= self.editor_node < old_n else -1
        self.picker_node = new_of_old[self.picker_node] if 0 <= self.picker_node < old_n else -1
        self.reveal_pending = new_of_old[self.reveal_pending] if 0 <= self.reveal_pending < old_n else -1
        self.echo_node = new_of_old[self.echo_node] if 0 <= self.echo_node < old_n else -1
        self.paste_node = new_of_old[self.paste_node] if 0 <= self.paste_node < old_n else -1
        # The stacks whose children changed: build the new children, drop the old, put them in order.
        var moving = List[Int]()  # kept popovers whose anchor is being built again: held, then moved to the new one
        for j in range(n):
            if kept[j] >= 0 and (self.kinds[j] == POPOVER or (self.kinds[j] == MENU and self.rt.shown.nodes[j].style == 1)) and self.widgets[j] != 0:
                # (so far only the kept views have their widgets: an anchor being built again isn't found, and this one moves)
                if external_call["gtk_widget_get_parent", Int](self.widgets[j]) != self.anchor_of(self.rt.shown.nodes[j].text):
                    _ = external_call["g_object_ref", Int](self.widgets[j])
                    external_call["gtk_widget_unparent", NoneType](self.widgets[j])
                    moving.append(j)
        var dialog_before = self.dialog
        var built = 0
        self.toast_claimed = False
        for j in resync:
            var box = self.widgets[j]
            if self.rt.shown.nodes[j].kind == GRID:
                built += self.regrid(j, kept, self_addr)
                continue
            if self.rt.shown.nodes[j].kind == BOARD:
                built += self.reboard(j, kept, self_addr)
                continue
            if self.rt.shown.nodes[j].kind == HSTACK:
                external_call["gtk_box_set_homogeneous", NoneType](box, c_int(1 if self.equal_shares(j) else 0))
            var want = List[Int]()
            for c in self.rt.shown.nodes[j].children.copy():
                if kept[c] >= 0:
                    want.append(self.outers[c])
                else:
                    want.append(self.build_child(j, c, self_addr))
                    built += 1
            var staying = Set[Int]()
            for w in want:
                staying.add(w)
            var cur = external_call["gtk_widget_get_first_child", Int](box)
            while cur != 0:
                var next = external_call["gtk_widget_get_next_sibling", Int](cur)
                if cur not in staying and not is_webview(cur):  # (a WebComponent's view stays: sync_webviews owns it)
                    external_call["gtk_box_remove", NoneType](box, cur)
                cur = next
            var prev = 0
            for child in want:
                if external_call["gtk_widget_get_parent", Int](child) == box:
                    external_call["gtk_box_reorder_child_after", NoneType](box, child, prev)
                else:
                    external_call["gtk_box_insert_child_after", NoneType](box, child, prev)
                prev = child
        self.flush_layout_css()
        var toast_shown = False
        for j in range(n):
            if self.kinds[j] == TOAST and self.widgets[j] == self.toast and self.toast != 0:
                toast_shown = True
        if self.toast != 0 and not toast_shown:  # its node went: the toast goes
            set_node(self.toast, -1)
            external_call["adw_toast_dismiss", NoneType](self.toast)
            external_call["g_object_unref", NoneType](self.toast)
            self.toast = 0
            self.toast_text = ""
        self.toast_claimed = False
        if self.dialog != 0 and self.dialog != dialog_before and (getenv("MOJOUI_TEST") == "" or getenv("MOJOUI_SHOT") != ""):
            external_call["adw_dialog_present", NoneType](self.dialog, self.window)
        for pop in self.popups:  # a new context menu opens once its anchor is in the window
            external_call["gtk_popover_popup", NoneType](pop)
        self.popups = List[Int]()
        if self.reveal_pending >= 0:
            _ = external_call["gtk_widget_add_tick_callback", c_uint](self.window, on_reveal_tick[Self.A], self_addr, 0)
        for j in moving:  # a kept popover whose anchor was built again moves to the new anchor
            external_call["gtk_widget_set_parent", NoneType](self.widgets[j], self.anchor_of(self.rt.shown.nodes[j].text))
            external_call["g_object_unref", NoneType](self.widgets[j])
            external_call["gtk_popover_popup", NoneType](self.widgets[j])
        if self.key_node < 0 and key_before >= 0:  # the canvas that had the keyboard was built again: the new one has it
            for c in self.canvases:
                if c.keys != 0:
                    self.key_node = c.node
                    break
        var fresh = List[Bool](length=n, fill=False)
        for j in range(n):
            fresh[j] = kept[j] < 0
        self.focus_after_build(fresh)  # (a kept field keeps its text and caret: someone may be typing in it)
        self.ch_cache = Dict[Int, Float64]()
        self.refresh_fit_nodes()
        self.apply_patches(patches, self_addr, fresh)
        self.flush_wakes_soon(self_addr)
        if self.rt.trace:
            print("TRACE: partial " + ms(perf_counter_ns() - t0) + " built " + String(built) + " of " + String(n) + " in " + String(len(resync)) + " stacks")

    def tell_size(mut self, self_addr: Int):
        """The content area's size, if it changed, goes to the app (App.resize); the screen follows as patches."""
        var area = self.toast_overlay if self.toast_overlay != 0 else self.window
        var w = Int(external_call["gtk_widget_get_width", c_int](area))
        var h = Int(external_call["gtk_widget_get_height", c_int](area))
        if w <= 0 or h <= 0 or (w == self.content_w and h == self.content_h):
            return
        self.content_w = w
        self.content_h = h
        var t0 = perf_counter_ns()
        var d = self.rt.resize(w, h)
        self.trace_diff("resize " + String(w) + "x" + String(h), t0, d)
        self.apply(d, self_addr)

    def scroller_of(self, board: Int) -> Int:
        for bs in self.board_scrollers:
            if bs[0] == board:
                return bs[1]
        return 0

    def reveal(mut self) -> Bool:
        """Scrolls the pending Board so its reveal child shows (clear of the islands). Returns
        False while the page isn't laid out yet (try again next frame)."""
        var i = self.reveal_pending
        if i < 0 or i >= len(self.rt.shown.nodes) or self.rt.shown.nodes[i].kind != BOARD:
            self.reveal_pending = -1
            return True
        ref b = self.rt.shown.nodes[i]
        var k = b.value % 64 - 1
        var sw = self.scroller_of(i)
        if sw == 0 or k < 0 or k >= len(b.children):
            self.reveal_pending = -1
            return True
        var vadj = external_call["gtk_scrolled_window_get_vadjustment", Int](sw)
        var hadj = external_call["gtk_scrolled_window_get_hadjustment", Int](sw)
        var page = external_call["gtk_adjustment_get_page_size", Float64](vadj)
        var upper = external_call["gtk_adjustment_get_upper", Float64](vadj)
        if page <= 0 or (not self.board_list and upper < Float64(b.size) * board_scale(b) - 1):
            return False
        # where the card really is (on the page, or stacked in the narrow list): its widget's bounds
        var rect = List[Float32](length=4, fill=0)  # graphene_rect_t: x, y, width, height
        var inner = self.widgets[i]
        ref card = self.rt.shown.nodes[b.children[k]]
        var zs = board_scale(b)  # (a zoomed free canvas: the page is drawn that much smaller)
        var cx = Float64(card.x) * zs  # (on the page: where the app put it, not where GTK has got to moving it: a card the tiling just
        var cy = Float64(card.y) * zs  # moved would be scrolled to its old place)
        var cw = Float64(card.w) * zs
        var ch = Float64(card.h) * zs
        if self.board_list:
            if external_call["gtk_widget_compute_bounds", c_int](self.widgets[b.children[k]], inner, Int(rect.unsafe_ptr())) == 0:
                return False
            cx = Float64(rect[0])
            cy = Float64(rect[1])
            cw = Float64(rect[2])
            ch = Float64(rect[3])
        if cw <= 0 or ch <= 0:  # (an object just put on the Board isn't laid out yet: next frame)
            return False
        _ = len(rect)
        var v = external_call["gtk_adjustment_get_value", Float64](vadj)
        if cy < v + 72 or cy + min(ch, page - 160) > v + page - 56:  # (clear of the top and bottom islands)
            external_call["gtk_adjustment_set_value", NoneType](vadj, max(cy - 88, 0.0))
        var hv = external_call["gtk_adjustment_get_value", Float64](hadj)
        var hpage = external_call["gtk_adjustment_get_page_size", Float64](hadj)
        if cx < hv or cx + min(cw, hpage - 48) > hv + hpage:
            external_call["gtk_adjustment_set_value", NoneType](hadj, max(cx - 24, 0.0))
        self.revealed = b.value
        self.reveal_pending = -1
        return True

    def in_view(self, board: Int) -> List[String]:
        """Tags of the Board's children whose header (top-left 44 pt) is inside the visible page."""
        var out = List[String]()
        var sw = self.scroller_of(board)
        if sw == 0:
            return out^
        var vadj = external_call["gtk_scrolled_window_get_vadjustment", Int](sw)
        var hadj = external_call["gtk_scrolled_window_get_hadjustment", Int](sw)
        var v = external_call["gtk_adjustment_get_value", Float64](vadj)
        var vp = external_call["gtk_adjustment_get_page_size", Float64](vadj)
        var h = external_call["gtk_adjustment_get_value", Float64](hadj)
        var hp = external_call["gtk_adjustment_get_page_size", Float64](hadj)
        for c in self.rt.shown.nodes[board].children:
            ref n = self.rt.shown.nodes[c]
            if Float64(n.y) >= v - 1 and Float64(n.y + 44) <= v + vp + 1 and Float64(n.x) >= h - 1 and Float64(n.x + 44) <= h + hp + 1:
                out.append(n.name)
        sort(out)
        return out^

    def install_fonts(mut self):
        """Hands the app's own fonts (mojoui/hosts/static/fonts, copied next to the binary by scripts/build.sh as
        fonts/) to fontconfig, so GTK can use Inter and JetBrains Mono whether or not the system has them (D-155)."""
        var dir = getenv("MOJOUI_FONTS")
        if dir == "":
            var self_exe = String("/proc/self/exe")
            var exe = c_str(external_call["g_file_read_link", Int](self_exe.as_c_string_span(), 0))
            var slash = exe.rfind("/").or_else(-1)
            dir = (String(exe[byte=:slash]) if slash > 0 else String(".")) + "/fonts"
        var config = external_call["FcConfigGetCurrent", Int]()
        for name in ["Inter-Regular.ttf", "Inter-Medium.ttf", "Inter-SemiBold.ttf", "JetBrainsMono-Regular.ttf", "JetBrainsMono-Bold.ttf",
                     "Geist-Variable.ttf", "GeistMono-Variable.ttf"]:  # (Geist: the omxqua theme, D-331)
            var path = dir + "/" + name
            if external_call["FcConfigAppFontAddFile", c_int](config, path.as_c_string_span()) != 0:
                self.fonts = True

    def apply_design(mut self, self_addr: Int):
        """Styles the window with the app's theme (App.theme()): once at start, and again when it changes (a skin
        picked in Settings, a mode's tint): the old provider goes, the new one loads, so the switch is live (D-156).
        The host knows no theme: no theme is libadwaita as the system has it (D-260)."""
        var theme = self.rt.app.theme()
        var key = theme.key()
        if key == self.skin_key:
            return
        self.skin_key = key
        for ref c in self.canvases:  # (drawn views paint from the theme: a switch redraws them, not only a new version, D-673)
            c.drawn = -1
        self.arm_all(self_addr)
        var display = external_call["gdk_display_get_default", Int]()
        if self.skin_provider != 0:
            external_call["gtk_style_context_remove_provider_for_display", NoneType](display, self.skin_provider)
            external_call["g_object_unref", NoneType](self.skin_provider)
            self.skin_provider = 0
        for old in self.skin_classes.split(" "):
            var name = String(old)
            if name != "":
                external_call["gtk_widget_remove_css_class", NoneType](self.window, name.as_c_string_span())
        self.skin_classes = theme.classes
        var manager = external_call["adw_style_manager_get_default", Int]()
        self.forcing_scheme = True  # (the dark/light change this causes is ours, not the person's: on_dark_changed skips it)
        external_call["adw_style_manager_set_color_scheme", NoneType](manager, c_int((4 if theme.palette.dark else 1) if theme.id != "" else 0))  # a theme: FORCE_DARK / FORCE_LIGHT; none: the system's (DEFAULT)
        self.forcing_scheme = False
        if theme.id == "":  # (back to the system's: tell the app what that is now, on the next idle turn)
            _ = external_call["g_idle_add", c_uint](on_idle_appearance[Self.A], self_addr)
        self.one_line = Set[String]()
        self.look = theme.look.copy()
        self.look_roles = build_surface_index(self.look)
        self.ch_cache = Dict[Int, Float64]()
        self.breaks_words = Set[String]()
        self.gap_roles = List[String]()
        self.gap_cols = List[Int]()
        for sf in theme.look.surfaces:
            if sf.breaks_words:
                self.breaks_words.add(sf.role)
            if sf.one_line:
                self.one_line.add(sf.role)
            if sf.column_gap >= 0:
                self.gap_roles.append(sf.role)
                self.gap_cols.append(sf.column_gap)
        self.refresh_fit_nodes()
        var sheet = theme.gtk_css + (look_gtk_css(theme.look, "window." + theme.id + " ") if theme.id != "" else String(""))  # (the look's rules after the theme's own)
        sheet += board_gtk_css(theme.palette, "window." + theme.id + " " if theme.id != "" else "", theme.look.motion.ease)  # (a Board's tones and the link UI's pieces, from any palette)
        sheet = for_this_gtk(sheet, Int(external_call["gtk_get_minor_version", c_uint]()), toggle_groups())
        if sheet != "":
            self.skin_provider = external_call["gtk_css_provider_new", Int]()
            external_call["gtk_css_provider_load_from_string", NoneType](self.skin_provider, sheet.as_c_string_span())
            external_call["gtk_style_context_add_provider_for_display", NoneType](display, self.skin_provider, c_uint(801))
        for c in theme.classes.split(" "):
            var name = String(c)
            if name != "":
                add_class(self.window, name)
        self.on_accent = theme.icon_on_accent
        var ink = theme.id + hex_of(theme.icon_ink) + hex_of(theme.icon_on_accent)
        if ink != self.icons_key:  # (the icons' ink doesn't follow the accent: a tab switch doesn't rewrite them)
            self.icons_key = ink
            install_icons(theme, self.rt.app.logo())
            if self.rt.app.logo() != "" and self.window != 0:
                var icon = String("mojoui-app-logo")
                external_call["gtk_window_set_icon_name", NoneType](self.window, icon.as_c_string_span())  # (the window's icon, where the desktop shows one)

    def im_wanted(self, ci: Int) -> Bool:
        """Words are being written on canvas ci (App.takes_text): its keys are the input method's first."""
        ref c = self.canvases[ci]
        var n = self.shown_at(c.node)  # (the merge of goals 79 and 81: while a rebuild waits the widgets are numbered as the old screen)
        return c.im != 0 and n >= 0 and n < len(self.rt.shown.nodes) and self.rt.shown.nodes[n].kind == CANVAS and self.rt.app.takes_text(self.rt.shown.nodes[n].style)

    def im_focus(mut self, ci: Int, on: Bool):
        if self.canvases[ci].im == 0 or self.canvases[ci].im_on == on:
            return
        self.canvases[ci].im_on = on
        if on:
            external_call["gtk_im_context_focus_in", NoneType](self.canvases[ci].im)
        else:
            external_call["gtk_im_context_reset", NoneType](self.canvases[ci].im)
            external_call["gtk_im_context_focus_out", NoneType](self.canvases[ci].im)

    def commit_composition(mut self, ci: Int, self_addr: Int):
        """A press elsewhere, or the keyboard leaving: what was being composed is the text, as in a browser's field (a click away
        commits it there). Some input methods commit it themselves when they are told to end; then it isn't done twice."""
        if self.canvases[ci].im == 0 or self.canvases[ci].composing == "":
            return
        var text = String(self.canvases[ci].composing)
        self.canvases[ci].committed = False
        external_call["gtk_im_context_reset", NoneType](self.canvases[ci].im)
        if ci >= len(self.canvases) or self.canvases[ci].committed:
            return
        self.canvases[ci].composing = ""
        self.canvases[ci].test_preedit_on = False
        self.canvas_words(ci, IME_COMMIT, text, self_addr)  # (held, by the canvas's id, while a rebuild waits: goal 81)
        self.canvas_words(ci, IME_PREEDIT, "", self_addr)

    def im_follow(mut self):
        """Each canvas's input method is on while words are being written there and the canvas has the keyboard."""
        for ci in range(len(self.canvases)):
            if self.canvases[ci].im != 0:
                self.im_focus(ci, self.im_wanted(ci) and external_call["gtk_widget_has_focus", c_int](self.canvases[ci].widget) != 0)

    def im_key(mut self, ci: Int, controller: Int) -> Bool:
        """The key event the controller is handling, offered to the input method where words are being written: True, it took it."""
        if not self.im_wanted(ci):
            return False
        var event = external_call["gtk_event_controller_get_current_event", Int](controller)
        if event == 0:
            return False
        self.im_focus(ci, True)
        return external_call["gtk_im_context_filter_keypress", c_int](self.canvases[ci].im, event) != 0
    def wait_partial(mut self, var d: Diff, self_addr: Int):
        """Diff d (kept, resync, patches) is done on the main loop's next turn."""
        self.new_of_old = List[Int](length=len(self.built.nodes), fill=-1)
        for j in range(len(d.kept)):
            if d.kept[j] >= 0:
                self.new_of_old[d.kept[j]] = j
        self.pending = d^
        set_waiting()
        if not self.has_pending:
            self.has_pending = True
            _ = external_call["g_idle_add_full", c_uint](c_int(REBUILD_PRIORITY), on_idle_partial[Self.A], self_addr, Int(0))

    def shown_at(self, node: Int) -> Int:
        """A widget's node (get_node) on the screen as the app has it now: while a rebuild waits the widgets are still
        numbered as the old screen (-1: gone, or not known until it's built)."""
        if self.full_waits:
            return -1
        if not self.has_pending:
            return node if node < len(self.rt.shown.nodes) else -1
        return self.new_of_old[node] if 0 <= node < len(self.new_of_old) else -1

    def id_of(self, node: Int) -> Int:
        return self.ids[node] if 0 <= node < len(self.ids) else -1

    def name_held(mut self, new_of_old: List[Int]):
        """Each held input's view on the new screen (called while the ids are still the old screen's)."""
        var queue = held_input()
        for ref h in queue[]:
            h.node = -1
            if h.id < 0 or h.id >= len(self.id_node):
                continue
            var o = self.id_node[h.id]
            if 0 <= o < len(new_of_old) and new_of_old[o] >= 0:
                h.node = new_of_old[o]
            elif len(self.built.nodes) > 0:
                h.node = same_view(self.built, self.rt.shown, o)
            elif len(new_of_old) == 0:  # (the same screen built again)
                h.node = o

    def settle_held(mut self):
        """Held input by its new ids; what was for views that went goes with them."""
        var queue = held_input()
        if len(queue[]) == 0:
            return
        var rest = List[Held]()
        for ref h in queue[]:
            if h.what == HELD_MESSAGE or h.what == HELD_SHORTCUT:
                rest.append(h.copy())
            elif 0 <= h.node < len(self.ids):
                var k = h.copy()
                k.id = self.ids[h.node]
                rest.append(k^)
        queue[] = rest^

    def begin_morph(mut self, ms: Int, self_addr: Int):
        """A view transition (App.transition): the window as last drawn (its render node: GtkWidgetPaintable's current image,
        no copy) laid over the content, which settles from MORPH_FROM_SCALE to 1 (a CSS transform transition: install_morph_css)
        while the picture fades on the frame clock (on_morph_tick). Called before the change reaches the widgets or the style
        sheet, so the picture is the old screen. A morph already running is caught mid-blend: the new picture includes it."""
        var t0 = Int(perf_counter_ns())
        var still = self.old_picture()
        if self.morph_pic != 0:
            self.end_morph()
        var pic = external_call["gtk_picture_new_for_paintable", Int](still)
        external_call["g_object_unref", NoneType](still)  # (the picture holds it)
        external_call["gtk_picture_set_content_fit", NoneType](pic, c_int(0))  # GTK_CONTENT_FIT_FILL: the overlay's own size, 1:1
        external_call["gtk_picture_set_can_shrink", NoneType](pic, c_int(1))
        external_call["gtk_widget_set_can_target", NoneType](pic, c_int(0))  # (clicks reach the new screen at once)
        _ = external_call["g_object_ref", Int](pic)  # (ours until an idle turn after it leaves: end_morph may run inside its own tick)
        external_call["gtk_overlay_add_overlay", NoneType](self.morph_overlay, pic)
        if getenv("MOJOUI_MORPH_SETTLE") != "0":
            add_class(self.toast_overlay, "mui-morph-root")  # (its transform and transition only while it settles: morph_settled takes it off)
            add_class(self.toast_overlay, "mui-morph-from")
        self.morph_addr = self_addr
        self.morph_pic = pic
        self.morph_ms = ms
        self.morph_t0 = -1
        self.morph_frames = List[Int]()
        self.morph_count += 1
        _ = external_call["gtk_widget_add_tick_callback", c_uint](pic, on_morph_tick[Self.A], self_addr, 0)
        self.morph_begin_ns = Int(perf_counter_ns()) - t0

    def old_picture(self) -> Int:
        """The window's last frame cut to the overlay's rect, as a static paintable the overlay's size (no pixels copied: the
        frame's render node, translated and clipped)."""
        var img = external_call["gdk_paintable_get_current_image", Int](self.morph_live)
        var wb = List[Float32](length=4, fill=0)  # the window's bounds in its own coordinates (the paintable's origin)
        var ob = List[Float32](length=4, fill=0)  # the overlay's, in the window's
        _ = external_call["gtk_widget_compute_bounds", c_int](self.window, self.window, Int(wb.unsafe_ptr()))
        _ = external_call["gtk_widget_compute_bounds", c_int](self.morph_overlay, self.window, Int(ob.unsafe_ptr()))
        var snap = external_call["gtk_snapshot_new", Int]()
        var clip = List[Float32](length=4, fill=0)
        clip[2] = ob[2]
        clip[3] = ob[3]
        external_call["gtk_snapshot_push_clip", NoneType](snap, Int(clip.unsafe_ptr()))
        var shift = List[Float32](length=2, fill=0)
        shift[0] = wb[0] - ob[0]
        shift[1] = wb[1] - ob[1]
        external_call["gtk_snapshot_translate", NoneType](snap, Int(shift.unsafe_ptr()))
        external_call["gdk_paintable_snapshot", NoneType](img, snap, Float64(external_call["gdk_paintable_get_intrinsic_width", c_int](img)),
                                                          Float64(external_call["gdk_paintable_get_intrinsic_height", c_int](img)))
        external_call["gtk_snapshot_pop", NoneType](snap)
        var size = List[Float32](length=2, fill=0)
        size[0] = ob[2]
        size[1] = ob[3]
        var out = external_call["gtk_snapshot_free_to_paintable", Int](snap, Int(size.unsafe_ptr()))
        external_call["g_object_unref", NoneType](img)
        _ = len(wb) + len(ob) + len(clip) + len(shift) + len(size)  # (kept alive across the calls)
        if out == 0:
            return external_call["gdk_paintable_new_empty", Int](c_int(Int(ob[2])), c_int(Int(ob[3])))
        # (Not rendered into a texture first: gsk_renderer_render_texture on the window's own renderer left a canvas showing its
        # previous picture for ~1.8 s after the morph, D-8404; the node is drawn again each frame instead.)
        return out

    def morph_tick(mut self, clock: Int) -> Bool:
        """One frame of the morph: the picture's opacity on the fade's ease; False once it has gone (the callback ends)."""
        var now = Int(external_call["gdk_frame_clock_get_frame_time", Int64](clock))
        if self.morph_t0 < 0:
            self.morph_t0 = now
            remove_class(self.toast_overlay, "mui-morph-from")  # (the settle starts with the fade's first frame)
        self.morph_frames.append(now)
        var t = Float64(now - self.morph_t0) / Float64(max(self.morph_ms, 1) * 1000)
        if t >= 1.0:
            self.end_morph()
            return False
        external_call["gtk_widget_set_opacity", NoneType](self.morph_pic, Float64(1.0 - fade_ease(t)))
        return True

    def end_morph(mut self):
        """The picture goes; what the morph measured is printed (MOJOUI_TRACE or MOJOUI_MORPH_TRACE)."""
        if self.morph_pic == 0:
            return
        external_call["gtk_overlay_remove_overlay", NoneType](self.morph_overlay, self.morph_pic)
        _ = external_call["g_idle_add", c_uint](on_unref_idle, self.morph_pic)
        self.morph_pic = 0
        remove_class(self.toast_overlay, "mui-morph-from")
        # the settle runs MORPH_SETTLE_MS from the fade's first frame; the root keeps its transition until then (and a little after)
        self.settle_end_ns = Int(perf_counter_ns()) + MORPH_SETTLE_MS * 1_000_000
        if self.morph_addr != 0:
            _ = external_call["g_timeout_add", c_uint](c_uint(MORPH_SETTLE_MS + 60), on_morph_settled[Self.A], self.morph_addr)
        var worst = 0
        for k in range(1, len(self.morph_frames)):
            worst = max(worst, self.morph_frames[k] - self.morph_frames[k - 1])
        var ran = (self.morph_frames[len(self.morph_frames) - 1] - self.morph_frames[0]) // 1000 if len(self.morph_frames) > 1 else 0
        if self.rt.trace or getenv("MOJOUI_MORPH_TRACE") != "":
            print("MORPH: " + String(self.morph_count) + " fade " + String(self.morph_ms) + " ms ran " + String(ran) + " ms, " + String(len(self.morph_frames))
                  + " frames, longest frame gap " + one_decimal(Float32(Float64(worst) / 1000.0)) + " ms, snapshot " + one_decimal(Float32(Float64(self.morph_begin_ns) / 1e6)) + " ms", flush=True)

    def sync_window_size(mut self):
        """Resize the GTK window when App.window_size() changes dynamically (no-op for static apps or MOJOUI_WINDOW)."""
        if self.window == 0 or self.content_w == 0 or getenv("MOJOUI_WINDOW") != "":
            return
        var want = self.rt.app.window_size()
        if want[0] > 0 and want[1] > 0 and (want[0] != self.want_w or want[1] != self.want_h):
            self.want_w = want[0]
            self.want_h = want[1]
            external_call["gtk_window_set_default_size", NoneType](self.window, c_int(want[0]), c_int(want[1]))

    def apply(mut self, d: Diff, self_addr: Int):
        var morph = self.rt.take_transition()
        if morph > 0 and self.morph_overlay != 0 and animations_enabled() and getenv("MOJOUI_MORPH") != "0":
            self.begin_morph(morph, self_addr)  # (before the change touches the widgets or the style sheet: the picture is the old screen)
        self.im_follow()  # (every event comes through here: whether words are being written may have changed)
        self.schedule_effects(self_addr)  # (every event comes through here: what it asked for gets its poll)
        self.send_commands(self_addr)  # (and the widget commands it asked for go to their pages)
        self.apply_design(self_addr)
        self.sync_window_size()
        self.theme_webviews()  # (a new theme reaches the widgets' pages even when no view changed)
        self.copy_if_asked()
        self.open_if_asked()
        if self.full_waits:
            return  # (it builds whatever the screen is by then)
        if d.rebuild or self.always_fresh:
            # On the main loop's next turn, never inside a signal handler: a widget that goes may be the one that sent
            # the signal. Input that comes before it is held (held_input) and sent after.
            if not self.has_pending:
                swap(self.built, self.rt.before)  # (what the widgets show until then)
                if d.partial and self.partial_ok and not self.always_fresh and len(self.widgets) > 0 and not busy():
                    self.wait_partial(d.copy(), self_addr)
                    return
            else:  # another change of shape before the first was built: both at once, from what the widgets show
                var both = diff(self.built, self.rt.shown)
                if not both.rebuild:  # (it's back as it was: nothing to build, only patches)
                    both.partial = True
                    both.kept = List[Int](capacity=len(self.rt.shown.nodes))
                    for k in range(len(self.rt.shown.nodes)):
                        both.kept.append(k)
                if both.partial:
                    self.wait_partial(both^, self_addr)
                    return
                self.has_pending = False
            self.full_waits = True
            self.new_of_old = List[Int]()
            set_waiting()
            _ = external_call["g_idle_add_full", c_uint](c_int(REBUILD_PRIORITY), on_idle_rebuild[Self.A], self_addr, Int(0))
            return
        if self.has_pending:  # the widgets are still the old screen's: these patches wait for the partial rebuild
            for p in d.patches:
                self.pending.patches.append(p.copy())
            return
        mark_begin(self.rt.marks, MARK_PATCH, len(d.patches))
        self.apply_patches(d.patches, self_addr)
        mark_end(self.rt.marks)

    def apply_patches(mut self, patches: List[Patch], self_addr: Int, fresh: List[Bool] = List[Bool]()):
        """The patches onto the widgets; then every long list's rows again (fresh: nodes just built, which skip that)."""
        set_busy(True)
        var sized_any = False
        for p in patches:
            var w = self.widgets[p.node]
            var kind = self.rt.shown.nodes[p.node].kind
            if p.op == SET_TEXT:
                var t = p.text
                if kind == PARAGRAPH:
                    var markup = pango_markup(self.rt.shown.nodes[p.node], self.look)
                    external_call["gtk_label_set_markup", NoneType](w, markup.as_c_string_span())
                elif kind == TEXT:
                    var shown = label_words(self.rt.shown.nodes, p.node) if self.rt.shown.nodes[p.node].text == t else css_breaks(t)
                    external_call["gtk_label_set_text", NoneType](w, shown.as_c_string_span())
                elif kind == BUTTON and self.rt.shown.nodes[p.node].hint != "":
                    if self.rt.shown.nodes[p.node].style == TOOL or self.rt.shown.nodes[p.node].style == TOOL_ON or self.rt.shown.nodes[p.node].style == TOOL_INLINE or self.rt.shown.nodes[p.node].style == TOOL_INLINE_ON:
                        external_call["gtk_label_set_text", NoneType](external_call["gtk_widget_get_last_child", Int](external_call["gtk_button_get_child", Int](w)), t.as_c_string_span())
                    elif self.rt.shown.nodes[p.node].style == ICON_ONLY or self.rt.shown.nodes[p.node].style == ICON_ON:
                        if self.rt.shown.nodes[p.node].tip == "":  # (a tooltip of its own stays)
                            external_call["gtk_widget_set_tooltip_text", NoneType](w, t.as_c_string_span())
                    else:
                        external_call["adw_button_content_set_label", NoneType](external_call["gtk_button_get_child", Int](w), t.as_c_string_span())
                elif kind == BUTTON or kind == TOGGLE:
                    external_call["gtk_button_set_label", NoneType](w, t.as_c_string_span()) if kind == BUTTON else external_call["gtk_check_button_set_label", NoneType](w, t.as_c_string_span())
                elif kind == FIELD and not is_held(w):  # (a change held while busy is newer than this patch: D-1321)
                    if c_str(external_call["gtk_editable_get_text", Int](w)) != p.text:  # don't fight the typist
                        external_call["gtk_editable_set_text", NoneType](w, t.as_c_string_span())
                        drop_held(w)  # (the app's own value just written: the change this set held (D-1321) is older than the app's next one, goal 73)
            if p.op == SET_TEXT and kind == TABLE:  # which rows are selected
                var cols = max(self.rt.shown.nodes[p.node].value, 1)
                var r = 0
                while True:
                    var first = external_call["gtk_grid_get_child_at", Int](w, c_int(0), c_int(r + 1))
                    if first == 0:
                        break
                    var on = r < p.text.byte_length() and String(p.text[byte=r]) == "1"
                    for k in range(cols):
                        var cell = external_call["gtk_grid_get_child_at", Int](w, c_int(k), c_int(r + 1))
                        if cell != 0:
                            var name = String("mui-tag-table-selected")
                            if on:
                                external_call["gtk_widget_add_css_class", NoneType](cell, name.as_c_string_span())
                            else:
                                external_call["gtk_widget_remove_css_class", NoneType](cell, name.as_c_string_span())
                    r += 1
            if p.op == SET_TEXT and kind == ICON:  # (goal 81: it stayed the old picture)
                var name = gtk_icon(p.text)
                external_call["gtk_image_set_from_icon_name", NoneType](w, name.as_c_string_span())
            elif p.op == SET_TEXT and kind == TEXTAREA:
                var buffer = external_call["gtk_text_view_get_buffer", Int](w)
                if buffer_text(buffer) != p.text:  # don't fight the typist
                    var t = p.text
                    external_call["gtk_text_buffer_set_text", NoneType](buffer, t.as_c_string_span(), c_int(-1))
            elif p.op == SET_TEXT and kind == DATE:
                if calendar_date(w) != p.text:
                    calendar_select(w, p.text)
            elif p.op == SET_TEXT and kind == NAVBAR:
                var title = external_call["gtk_widget_get_last_child", Int](w)
                var t = p.text
                external_call["gtk_label_set_text", NoneType](title, t.as_c_string_span())
            elif p.op == SET_VALUE and (kind == SEGMENTED or kind == TABS):
                seg_set_active(w, p.number)
            elif p.op == SET_VALUE and kind == RADIO:
                var b = external_call["gtk_widget_get_first_child", Int](w)
                var j = 0
                while b != 0:
                    external_call["gtk_check_button_set_active", NoneType](b, c_int(1 if j == p.number else 0))
                    b = external_call["gtk_widget_get_next_sibling", Int](b)
                    j += 1
            elif p.op == SET_VALUE and kind == TEXT:  # a label's tone changed
                set_tone(w, self.rt.shown.nodes[p.node].value)
                _ = self.ch_cache.pop(w, 0.0)
            elif p.op == SET_VALUE and kind == BOARD:
                var token = self.rt.shown.nodes[p.node].value
                if token != 0 and token != self.revealed:
                    self.reveal_pending = p.node
                    _ = external_call["gtk_widget_add_tick_callback", c_uint](self.window, on_reveal_tick[Self.A], self_addr, 0)
            elif p.op == SET_VALUE and kind == LAZYLIST:
                pass  # the refresh below hands it a model of the new length
            elif p.op == SET_VALUE:
                if kind == TOGGLE:
                    external_call["gtk_check_button_set_active", NoneType](w, c_int(p.number))
                elif kind == DROPDOWN:
                    external_call["gtk_drop_down_set_selected", NoneType](w, c_uint(p.number))
                elif kind == SLIDER:
                    external_call["gtk_range_set_value", NoneType](w, Float64(p.number))
                elif kind == PROGRESS:
                    external_call["gtk_progress_bar_set_fraction", NoneType](w, Float64(p.number) / 100.0)
            elif p.op == SET_IMAGE:
                ref img = self.rt.shown.nodes[p.node]
                var tex = texture(img.pixels, img.spacing, img.size)
                external_call["gtk_picture_set_paintable", NoneType](w, tex)
                external_call["g_object_unref", NoneType](tex)
            elif p.op == SET_SIZE:
                self.resize_widget(p.node)
                sized_any = True
            elif p.op == SET_TIP:  # a canvas's words (its tooltip and accessible name), in place: the picture stays
                var tip = p.text
                var target = self.laid_out(p.node)  # (where apply_layout() put it: a canvas sits in a wrapper)
                if target == 0:
                    target = w
                if tip == "":  # (none, as a new one has; "" would be an empty tooltip)
                    external_call["gtk_widget_set_tooltip_markup", NoneType](target, Int(0))
                else:
                    external_call["gtk_widget_set_tooltip_text", NoneType](target, tip.as_c_string_span())
                var cursor = self.rt.shown.nodes[p.node].cursor  # (and its pointer shape: a link under it, goal 78)
                if cursor == "":
                    external_call["gtk_widget_set_cursor", NoneType](w, Int(0))
                else:
                    external_call["gtk_widget_set_cursor_from_name", NoneType](w, cursor.as_c_string_span())
                set_accessible_label(w, explicit_name(self.rt.shown.nodes[p.node]))
            elif p.op == SET_TONES and kind == BOARD:  # (each child's tone: classes the theme eases between, mojoui.boardlook)
                for b in self.boards:
                    if b.board == p.node:
                        set_board_tone(b.widget, board_tone(self.rt.shown.nodes[p.node], b.index))
            elif p.op == SET_PLACE and not self.board_list:  # (a list ignores positions)
                ref n = self.rt.shown.nodes[p.node]
                if kind == BOARD:
                    var sc = board_scale(n)
                    external_call["gtk_widget_set_size_request", NoneType](w, c_int(Int(Float64(n.spacing) * sc + 0.5)), c_int(Int(Float64(n.size) * sc + 0.5)))
                else:
                    for b in self.boards:
                        if b.node == p.node:
                            place_board_child(b.fixed, b.widget, n.x, n.y, board_scale(self.rt.shown.nodes[b.board]))
            elif p.op == SET_TEXT and kind == BOARD and not self.board_list:  # (a free canvas's zoom changed: every card scaled again)
                ref n = self.rt.shown.nodes[p.node]
                var sc = board_scale(n)
                var was = List[c_int](length=2, fill=0)
                external_call["gtk_widget_get_size_request", NoneType](w, Int(was.unsafe_ptr()), Int(was.unsafe_ptr()) + 4)
                var new_w = Int(Float64(n.spacing) * sc + 0.5)
                external_call["gtk_widget_set_size_request", NoneType](w, c_int(new_w), c_int(Int(Float64(n.size) * sc + 0.5)))
                for b in self.boards:
                    if b.board == p.node:
                        ref cn = self.rt.shown.nodes[b.node]
                        place_board_child(b.fixed, b.widget, cn.x, cn.y, sc)
                if Int(was[0]) > 0 and Int(was[0]) != new_w:
                    self.zoom_board = p.node
                    self.zoom_ratio = Float64(new_w) / Float64(Int(was[0]))
                    _ = external_call["g_timeout_add", c_uint](c_uint(40), on_zoom_scroll[Self.A], self_addr)
                _ = len(was)
            # SET_MSG needs nothing: events look the message up in rt.shown.
        if sized_any:  # (a view resized in place, a free card's live resize: its canvases draw again at their new size on the next ticks,
            self.arm_all(self_addr)  # with no new version; the others are idle at once)
        # Ask for the visible rows of every long list again: row text isn't part of the
        # view, so an edit that keeps the row count wouldn't show otherwise. GTK only
        # re-binds rows whose items changed, so the list gets fresh items (scroll is kept).
        for k in range(len(self.rt.shown.nodes)):
            if self.rt.shown.nodes[k].kind == LAZYLIST and self.widgets[k] != 0 and not (k < len(fresh) and fresh[k]):
                refresh_rows(self.widgets[k], self.rt.shown.nodes[k].value)
        if 0 <= self.echo_node < len(self.rt.shown.nodes) and self.widgets[self.echo_node] != 0:
            # The app answered a field's event with another value than was typed (it cleared the field after Return,
            # say): the field shows the app's. A diff can't see it when the app's own value didn't change.
            ref en = self.rt.shown.nodes[self.echo_node]
            var ew = self.widgets[self.echo_node]
            var want = en.text
            if en.kind == FIELD and want != self.echo_text and not is_held(ew) and c_str(external_call["gtk_editable_get_text", Int](ew)) != want:
                external_call["gtk_editable_set_text", NoneType](ew, want.as_c_string_span())
            elif en.kind == TEXTAREA and want != self.echo_text:
                var buffer = external_call["gtk_text_view_get_buffer", Int](ew)
                if buffer_text(buffer) != want:
                    external_call["gtk_text_buffer_set_text", NoneType](buffer, want.as_c_string_span(), c_int(-1))
        self.echo_node = -1
        self.arm_all(self_addr)  # a new version, frames starting, or a layout change: canvases look again
        self.sync_webviews(self_addr)
        set_busy(False)

    # ---------- WebComponents (goal 34 M3: mojoui/hosts/gtk_webview.mojo) ----------

    def place_webview(mut self, i: Int, box: Int, self_addr: Int):
        """WebComponent node i's view into its box: the one its key (tag, id) already has (moved from the old screen's
        box: it is never loaded again), or a new one. Without WebKitGTK the box keeps its `instead` view."""
        ref n = self.rt.shown.nodes[i]
        if not is_widget_tag(n.hint) or not webviews_start(self.webviews, Self.A.web_assets()):
            return
        var wv = webviews_at(self.webviews)
        var k = wv[].slot_of(n.hint, n.value)
        if k < 0:
            k = new_view(self.webviews, n.hint, n.value, on_webview_message[Self.A], on_webview_ended[Self.A], self_addr)
        var view = wv[].slots[k].view
        var parent = external_call["gtk_widget_get_parent", Int](view)
        if parent != box:
            if parent != 0:
                var root = external_call["gtk_widget_get_root", Int](view)
                var focus = external_call["gtk_root_get_focus", Int](root) if root != 0 else 0
                if focus != 0 and (focus == view or external_call["gtk_widget_is_ancestor", c_int](focus, view) != 0):
                    self.webview_focus = view  # (someone is typing in it: the keyboard follows it into the new screen)
                external_call["gtk_box_remove", NoneType](parent, view)
            external_call["gtk_box_append", NoneType](box, view)
        if wv[].slots[k].gone:  # (its web process ended twice: the stand-in shows, D-621)
            show_instead(view)
            return
        var c = external_call["gtk_widget_get_first_child", Int](box)
        while c != 0:  # (the stand-in stays built, hidden: patches still find it)
            if c != view:
                external_call["gtk_widget_set_visible", NoneType](c, c_int(0))
            c = external_call["gtk_widget_get_next_sibling", Int](c)

    def theme_webviews(mut self):
        """The app's theme changed without a rebuild (light/dark, a tint): every live widget page gets the new theme and
        tokens (its theme(el, tokens) restyles it in place). Pages already wearing this theme get nothing."""
        var wv = webviews_at(self.webviews)
        if wv[].state != 1 or len(wv[].slots) == 0:
            return
        var t = self.rt.app.theme()
        var key = t.key()
        var msg = String("")
        for k in range(len(wv[].slots)):
            if wv[].slots[k].gone or wv[].slots[k].theme == key:
                continue
            if msg == "":
                msg = theme_message(t)
            wv[].slots[k].theme = key
            webview_send(self.webviews, k, msg)

    def sync_webviews(mut self, self_addr: Int):
        """After a build or patches: each shown WebComponent's page gets the theme and its props when they changed (JSON,
        through mojoui.native.receive; the widget's update(), never a remount), and views whose key left go."""
        var wv = webviews_at(self.webviews)
        if wv[].state != 1:
            return
        for ref slot in wv[].slots:
            slot.seen = False
        var theme_key = String("")
        var theme_msg = String("")
        for i in range(len(self.rt.shown.nodes)):
            ref n = self.rt.shown.nodes[i]
            if n.kind != WEBCOMP:
                continue
            var k = wv[].slot_of(n.hint, n.value)
            if k < 0:
                continue
            wv[].slots[k].seen = True  # (on the screen, even where nothing is built for it now: its view and state wait, D-622)
            if i >= len(self.widgets) or self.widgets[i] == 0:
                continue
            if theme_msg == "":
                var t = self.rt.app.theme()
                theme_key = t.key()
                theme_msg = theme_message(t)
            if wv[].slots[k].theme != theme_key:
                wv[].slots[k].theme = theme_key
                webview_send(self.webviews, k, theme_msg)
            if wv[].slots[k].props != n.text:
                wv[].slots[k].props = n.text
                webview_send(self.webviews, k, '{"widget":{"tag":' + json_string(n.hint) + ',"id":' + String(n.value) + ',"props":' + json_string(n.text) + "}}")
        var k = len(wv[].slots) - 1
        while k >= 0:
            if not wv[].slots[k].seen:
                if wv[].slots[k].view == self.webview_focus:
                    self.webview_focus = 0
                webview_drop(self.webviews, k)
            k -= 1
        if self.webview_focus != 0 and external_call["gtk_widget_get_root", Int](self.webview_focus) != 0:
            _ = external_call["gtk_widget_grab_focus", c_int](self.webview_focus)
            self.webview_focus = 0
        self.send_commands(self_addr)

    def send_commands(mut self, self_addr: Int):
        """The widget commands the app asked for, each to its widget's page; one whose widget isn't on the screen is
        answered with an error (through the inbox, on the next idle turn, as a page's reply is)."""
        for url in self.rt.take_opens():  # (pages the app asked for: mojoui.browser)
            open_url(url)
        for a in self.rt.take_asks():  # (goal 82: the system's dialogs the app asked for)
            self.ask(a, self_addr)
        var commands = self.rt.take_commands()
        if len(commands) == 0:
            return
        var wv = webviews_at(self.webviews)
        for c in commands:
            var k = wv[].slot_of(c.tag, c.widget) if wv[].state == 1 else -1
            if k >= 0:
                if c.reply != NO_MSG or c.name == "mojoui.set":  # (an agent's set: its answer is taken, then dropped by the runtime)
                    wv[].sent_to(c.seq, c.tag, c.widget)  # (only this widget's page may answer it, D-620)
                webview_send(self.webviews, k, '{"commands":[' + c.json() + "]}")
            elif c.reply != NO_MSG:
                var why = "no widget " + c.tag + "#" + String(c.widget) + " on the screen" + ("" if wv[].state == 1 else " (WebKitGTK isn't installed)")
                wv[].inbox.append(Inbound(IN_REPLY, c.tag, c.widget, "", "null", c.seq, why))
                arm_webview_inbox[Self.A](self_addr)

    def webview_inbox(mut self, self_addr: Int) -> Bool:
        """Hands the pages' events and replies to update(), in order, while the screen is the shown one (True: some wait)."""
        var wv = webviews_at(self.webviews)
        if wv[].tab_out != 0:  # a page passed the keyboard on: GTK's own Tab move, from that view, wrapping at the ends
            var direction = c_int(0 if wv[].tab_out == 1 else 1)  # GTK_DIR_TAB_FORWARD, GTK_DIR_TAB_BACKWARD
            wv[].tab_out = 0
            wv[].tab_at = Int(external_call["g_get_monotonic_time", Int64]())
            wv[].tab_back = Int(direction) == 1
            var view = wv[].tab_view
            # (WebKit's view claims any focus move that starts inside it: for this one move it can't take the keyboard,
            # so GTK carries on to the next widget in the window's own order; then it can again)
            if view != 0:
                external_call["gtk_widget_set_can_focus", NoneType](view, c_int(0))
            if external_call["gtk_widget_child_focus", c_int](self.window, direction) == 0:
                external_call["gtk_window_set_focus", NoneType](self.window, 0)
                _ = external_call["gtk_widget_child_focus", c_int](self.window, direction)
            if view != 0:
                external_call["gtk_widget_set_can_focus", NoneType](view, c_int(1))
        while len(wv[].inbox) > 0:
            if busy() or self.has_pending:
                return True
            var m = wv[].inbox.pop(0)
            if m.kind == IN_EVENT:  # (by its key, not a node number: the screen may have been rebuilt since, D-595)
                for i in range(len(self.rt.shown.nodes)):
                    if self.rt.shown.nodes[i].kind == WEBCOMP and self.rt.shown.nodes[i].hint == m.tag and self.rt.shown.nodes[i].value == m.id:
                        self.apply(self.rt.widget_event(i, m.name, m.data), self_addr)
                        break
            elif self.rt.knows_reply(m.seq):
                self.apply(self.rt.reply(m.seq, m.data, m.error), self_addr)
        return False

    # ---------- canvases ----------

    def arm(mut self, ci: Int, self_addr: Int):
        """Ticks canvas ci on every display frame until it's idle again (no frames asked for,
        current version drawn at the current size): idle canvases don't wake the CPU."""
        if 0 <= ci < len(self.canvases):
            self.canvases[ci].quiet = 0
        if 0 <= ci < len(self.canvases) and not self.canvases[ci].armed:
            self.canvases[ci].armed = True
            _ = external_call["gtk_widget_add_tick_callback", c_uint](self.canvases[ci].widget, on_tick[Self.A], self_addr, 0)

    def arm_all(mut self, self_addr: Int):
        for k in range(len(self.canvases)):
            self.arm(k, self_addr)

    def idle(self, ci: Int) -> Bool:
        ref c = self.canvases[ci]
        if self.rt.shown.nodes[c.node].msg2 != 0:
            return False
        var w = Int(external_call["gtk_widget_get_width", c_int](c.widget))
        var h = Int(external_call["gtk_widget_get_height", c_int](c.widget))
        return w > 0 and c.drawn == self.rt.shown.nodes[c.node].value and c.wpx == Int(Float64(w) * c.scale + 0.5) and c.hpx == Int(Float64(h) * c.scale + 0.5)

    def canvas_send(mut self, ci: Int, kind: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, zoom: Float64, self_addr: Int):
        if ci < 0 or ci >= len(self.canvases):
            return
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_GESTURE, self.id_of(self.canvases[ci].node), kind=kind, x=x, y=y, dx=dx, dy=dy, zoom=zoom, pressure=self.canvases[ci].pressure))
            return
        var t0 = perf_counter_ns()
        var p = self.canvases[ci].pressure if kind == PRESS or kind == PAN or kind == RELEASE else 0.0
        var d = self.rt.gesture(self.canvases[ci].node, kind, x, y, dx, dy, zoom, p)
        self.trace_diff("event gesture", t0, d)
        self.apply(d, self_addr)
        self.ahead_after_input(self_addr)

    def canvas_key(mut self, ci: Int, name: String, modifiers: Int, self_addr: Int, paste: Bool = False):
        """A key to canvas ci; held while a rebuild waits. paste: Ctrl+V pressed while a full rebuild waited (its canvas
        unknown then): the clipboard is read for it when the held key is sent (D-8906)."""
        if ci < 0 or ci >= len(self.canvases):
            return
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_KEY, self.id_of(self.canvases[ci].node), name, modifiers, paste))
            return
        var t0 = perf_counter_ns()
        var d = self.rt.key(self.canvases[ci].node, name, modifiers)
        self.trace_diff("event key " + name, t0, d)
        self.apply(d, self_addr)
        self.ahead_after_input(self_addr)

    def read_paste(mut self, ci: Int, style: Int, self_addr: Int):
        """(goal 79) A paste on canvas ci (its Canvas id `style`): the system clipboard's text read for it (PASTE), or (goal 82)
        a picture on it (a screenshot, an image copied in another app) or files copied in the file manager, as PASTE_FILE in
        place of the text, as a browser hands a page the clipboard's files first. paste_node follows rebuilds meanwhile."""
        var display = external_call["gdk_display_get_default", Int]()
        var clip = external_call["gdk_display_get_clipboard", Int](display)
        var formats = external_call["gdk_clipboard_get_formats", Int](clip)
        self.paste_node = self.canvases[ci].node
        self.paste_style = style
        var files_ok = self.rt.app.takes_paste_files(style)
        if files_ok and external_call["gdk_content_formats_contain_gtype", c_int](formats, external_call["gdk_file_list_get_type", Int]()) != 0:
            external_call["gdk_clipboard_read_value_async", NoneType](clip, external_call["gdk_file_list_get_type", Int](), c_int(0), 0, on_paste_files[Self.A], self_addr)
        elif files_ok and external_call["gdk_content_formats_contain_gtype", c_int](formats, external_call["gdk_texture_get_type", Int]()) != 0:
            external_call["gdk_clipboard_read_texture_async", NoneType](clip, 0, on_paste_texture[Self.A], self_addr)
        else:
            external_call["gdk_clipboard_read_text_async", NoneType](clip, 0, on_paste_read[Self.A], self_addr)

    def paste_canvas(mut self) -> Int:
        """The canvas a paste's clipboard read is for (then forgotten): the widget it was pressed in, wherever rebuilds put it,
        or, when a rebuild replaced that widget, the canvas with the same Canvas id on the screen shown now (D-8906)."""
        var ci = self.canvas_at(self.paste_node)
        if ci < 0 and self.paste_style >= 0:
            var old = busy() and len(self.built.nodes) > 0  # (while a rebuild waits the widgets are the old screen's)
            for k in range(len(self.canvases)):
                var n = self.canvases[k].node
                if old and 0 <= n < len(self.built.nodes) and self.built.nodes[n].kind == CANVAS and self.built.nodes[n].style == self.paste_style:
                    ci = k
                elif not old and 0 <= n < len(self.rt.shown.nodes) and self.rt.shown.nodes[n].kind == CANVAS and self.rt.shown.nodes[n].style == self.paste_style:
                    ci = k
        self.paste_node = -1
        self.paste_style = -1
        return ci

    def canvas_words(mut self, ci: Int, kind: Int, text: String, self_addr: Int, x: Float64 = 0, y: Float64 = 0, w: Float64 = 0, h: Float64 = 0, cursor: Float64 = 0):
        """An input method's words (IME_COMMIT, IME_PREEDIT) or pasted ones (PASTE), to canvas ci."""
        if ci < 0 or ci >= len(self.canvases) or writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_WORDS, self.id_of(self.canvases[ci].node), text, kind=kind, x=x, y=y, dx=w, dy=h, zoom=cursor))
            return
        var d = self.rt.commit(self.canvases[ci].node, text) if kind == IME_COMMIT else self.rt.text_event(self.canvases[ci].node, kind, text, x, y, w, h, cursor)  # (goal 79: a letter typed where no words are being written is a key)
        self.apply(d, self_addr)

    def send_option(mut self, node: Int, index: Int, self_addr: Int):
        """A control's choice: its message with the option's words."""
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_OPTION, self.id_of(node), number=index))
            return
        if node < 0 or node >= len(self.rt.shown.nodes) or index < 0 or index >= len(self.rt.shown.nodes[node].options):
            return
        var words = self.rt.shown.nodes[node].options[index]
        self.send(node, False, words, index, self_addr)

    def cancel_field(mut self, node: Int, text: String, self_addr: Int):
        """Escape in a field with on_cancel."""
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_CANCEL, self.id_of(node), text))
            return
        var d = self.rt.cancel(node, text)
        self.apply(d, self_addr)

    def board_send(mut self, child: Int, kind: Int, dx: Float64, dy: Float64, self_addr: Int):
        """A Board's object (its node) was moved (PAN) or resized (ZOOM): its Board hears its place among the objects now
        (held by the object, not its place: the rebuild may put another there)."""
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_BOARD, self.id_of(child), kind=kind, dx=dx, dy=dy))
            return
        for k in range(len(self.boards)):
            if self.boards[k].node == child:
                var d = self.rt.gesture(self.boards[k].board, kind, Float64(self.boards[k].index), 0, dx, dy, 1)
                self.apply(d, self_addr)
                return

    def canvas_at(self, node: Int) -> Int:
        for k in range(len(self.canvases)):
            if self.canvases[k].node == node:
                return k
        return -1

    def pointer(self, ci: Int) -> Tuple[Float64, Float64]:
        """Where the pointer is over canvas ci (its centre if it hasn't been seen)."""
        ref c = self.canvases[ci]
        if c.ptr_seen:
            return (c.ptr_x, c.ptr_y)
        return (Float64(Int(external_call["gtk_widget_get_width", c_int](c.widget))) / 2,
                Float64(Int(external_call["gtk_widget_get_height", c_int](c.widget))) / 2)

    def at_canvas(self, ci: Int, ctl: Int, x: Float64, y: Float64) -> Tuple[Float64, Float64]:
        """(x, y) from the controller's widget into canvas ci's picture's points. The pointer controllers sit on the snap
        box when there is one (D-7577): it holds the whole canvas place, the picture a little inside it, so a point in
        the strip between them comes out just outside the picture (negative, or past its size), still the canvas's."""
        var cw = external_call["gtk_event_controller_get_widget", Int](ctl)
        var pic = self.canvases[ci].widget
        if cw == 0 or cw == pic:
            return (x, y)
        var pin = List[Float32](length=2, fill=0)
        var pout = List[Float32](length=2, fill=0)
        pin[0] = Float32(x)
        pin[1] = Float32(y)
        var ok = external_call["gtk_widget_compute_point", c_int](cw, pic, Int(pin.unsafe_ptr()), Int(pout.unsafe_ptr())) != 0
        var r = (Float64(pout[0]), Float64(pout[1])) if ok else (x, y)
        _ = len(pin)
        _ = len(pout)
        return r

    def tick(mut self, ci: Int, clock: Int, self_addr: Int) -> Bool:
        """Every display frame: send a frame event if the canvas asked for them, then redraw if
        needed. Returns whether to keep ticking."""
        if ci < 0 or ci >= len(self.canvases):
            return False
        var node = self.canvases[ci].node
        var now = Int(external_call["gdk_frame_clock_get_frame_time", Int64](clock))
        var sent = self.canvases[ci].frame_sent_us
        self.canvases[ci].frame_sent_us = 0
        if self.rt.shown.nodes[node].msg2 != 0 and sent > 0 and abs(now - sent) * 2 <= self.ahead_interval_us:
            pass  # (this frame's event went out after the last paint, when its picture was drawn ahead, D-7560)
        elif self.rt.shown.nodes[node].msg2 != 0:
            var last = self.canvases[ci].last_us
            self.canvases[ci].last_us = now
            if self.canvases[ci].frames == 0:
                self.canvases[ci].first_us = now
            self.canvases[ci].frames += 1
            var t0 = perf_counter_ns()
            var d = self.rt.frame(node, now - last if last > 0 else 16667)
            self.trace_diff("event frame", t0, d)
            var widget = self.canvases[ci].widget
            self.apply(d, self_addr)
            if d.rebuild:
                # the new widgets get their own ticks; a canvas a partial rebuild kept loses this callback, so it
                # isn't armed any more (else arm() skips it and its frames stop: maccheck's ticker, 2026-10-22)
                for k in range(len(self.canvases)):
                    if self.canvases[k].widget == widget:
                        self.canvases[k].armed = False
                        self.arm(k, self_addr)
                return False
        else:
            self.canvases[ci].last_us = 0
        self.draw_canvas(ci, self_addr, False, now)
        if ci < len(self.canvases) and self.idle(ci):
            self.canvases[ci].quiet += 1
            if self.canvases[ci].quiet >= 30:  # (~0.5 s: lets late relayouts, e.g. lists filling in, settle)
                self.canvases[ci].armed = False
                self.flush_pending(ci, True)
                return False
        elif ci < len(self.canvases):
            self.canvases[ci].quiet = 0
        return True

    def presenter(self) -> Pointer[Presenter, MutUntrackedOrigin]:
        return Pointer[Presenter, MutUntrackedOrigin](unsafe_from_address=self.pres)

    def show_gpu_picture(mut self, ci: Int, widget: Int, mut surface: Surface, w: Int, h: Int, again: Bool) -> Bool:
        """A picture the canvas left on the GPU (surface.gpu_slot: blended into a texture; surface.gpu_address: in CUDA
        memory, copied GPU→GPU into one) goes to the picture as a GdkGLTexture, no copy to the CPU. False: show
        the pixels in CPU memory instead (copied back here first if the GPU path failed)."""
        if not surface.gpu_drawn:
            self.flush_pending(ci, False)  # (a CPU picture this time: a GPU one still waiting is dropped, its slot freed)
            return False
        var t0 = perf_counter_ns()
        var slot = surface.gpu_slot
        var how = String("blended on the GPU into a GL texture")
        if slot < 0 and surface.gpu_address != 0:
            how = "GPU→GPU copy into a GL texture"
            if surface.gpu_device == self.presenter()[].device:
                slot = self.presenter()[].acquire(w, h)
                if slot >= 0 and not self.presenter()[].copy_in(slot, surface.gpu_address, w, h):
                    slot = -1
            if slot < 0:  # (all textures still held, a copy failure, or another GPU's memory): back to the CPU this frame
                if self.pres != 0:
                    _ = self.presenter()[].download(surface.gpu_address, surface.address, w * h * 4)
        if slot < 0:
            self.cpu_copied += 1
            if not self.present_told:
                self.present_told = True
                var why = self.presenter()[].why if self.pres != 0 else String("no presenter")
                print("mojoui: GPU canvas pictures are copied to the CPU for the screen (" + why + ")", flush=True)
            return False
        var pr = self.presenter()
        Pointer[Int, MutUntrackedOrigin](unsafe_from_address=pr[].busy_flag(slot))[] = 1  # (in flight: the ring skips it)
        var last = self.canvases[ci].pending
        if last >= 0:  # last frame's picture: finished by now (its work was queued a frame ago)
            self.hand_texture(widget, last, self.canvases[ci].pending_w, self.canvases[ci].pending_h)
            self.canvases[ci].pending = -1
        if again and self.present_lag:  # animating, opted in: show it next frame while the GPU works on it (D-747)
            self.canvases[ci].pending = slot
            self.canvases[ci].pending_w = w
            self.canvases[ci].pending_h = h
        else:
            self.hand_texture(widget, slot, w, h)
        if surface.gpu_slot >= 0:
            self.gpu_blended += 1
        else:
            self.gpu_copied += 1
        self.present_ns += Int(perf_counter_ns() - t0)
        if not self.present_told:
            self.present_told = True
            print("mojoui: GPU canvas pictures go to the screen without a copy to the CPU (" + how + "; " + pr[].why + ")", flush=True)
        return True

    def gpu2d_gpu_ms(mut self, every: Bool = False) -> Float64:
        """The GPU time of the GPU 2D renderer's last frame timed, or (every) of all its frames timed since the last call,
        summed (ms; -1 when GL has no timer queries or none was)."""
        if self.g2d == 0 or self.g2d_ctx == 0:
            return -1
        var prev = external_call["gdk_gl_context_get_current", Int]()
        external_call["gdk_gl_context_make_current", NoneType](self.g2d_ctx)
        var ns = self.gpu2d()[].gl.gpu_time(not every)
        if prev != 0:
            external_call["gdk_gl_context_make_current", NoneType](prev)
        else:
            external_call["gdk_gl_context_clear_current", NoneType]()
        return Float64(ns) / 1e6 if ns >= 0 else -1.0

    def gpu2d(self) -> Pointer[GPU2D, MutUntrackedOrigin]:
        return Pointer[GPU2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)

    def gpu2d_ready(mut self, self_addr: Int) -> Bool:
        """Whether .gpu() canvases draw with the GPU 2D renderer: the first time, makes a GDK GL context (GL 3.3 core or
        GLES 3.0, whichever GDK gives) and starts the GL backend in it (shaders compiled, the atlas uploaded: nothing
        compiles mid-frame), and tells the app which (mojoui.gpu2d_backend). No: GSK nodes, as every other canvas."""
        if self.g2d_state != 0:
            return self.g2d_state == 1
        self.g2d_state = -1
        var why = String("")
        var rname = String("?")
        var renderer = external_call["gtk_native_get_renderer", Int](self.window) if self.window != 0 else 0
        if renderer != 0:
            rname = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](renderer)))
        var gl_renderer = rname.find("GL").or_else(-1) >= 0 or rname.find("Ngl").or_else(-1) >= 0  # (GskGLRenderer, GskNglRenderer)
        if not gl_renderer and getenv("MOJOUI_GPU2D") != "force":
            why = "GTK's renderer is " + rname + ", which copies GL textures through the CPU (D-737)"
            if not Self.A.GPU_2D and getenv("GSK_RENDERER") == "" and getenv("MOJOUI_GPU2D") != "0":
                why += "; the first screen had no .gpu() canvas: declare App.GPU_2D = True so GTK's GL renderer is picked at start (D-7562)"
            set_backend_name("cpu (" + why + ")")
            print("mojoui: .gpu() canvases: GSK nodes (" + why + ")", flush=True)
            return False
        startup_mark("gpu2d start")
        var display = external_call["gdk_display_get_default", Int]()
        var err = List[Int](length=1, fill=0)
        var ctx = external_call["gdk_display_create_gl_context", Int](display, Int(err.unsafe_ptr())) if display != 0 else 0
        if ctx == 0 or external_call["gdk_gl_context_realize", c_int](ctx, Int(err.unsafe_ptr())) == 0:
            var msg = c_str(Pointer[Int, MutUntrackedOrigin](unsafe_from_address=err[0] + 8)[]) if err[0] != 0 else String("")
            why = "no GL on this display" + (" (" + msg + ")" if msg != "" else String(""))
            if ctx != 0:
                external_call["g_object_unref", NoneType](ctx)
            ctx = 0
        _ = len(err)
        if ctx != 0:
            var prev = external_call["gdk_gl_context_get_current", Int]()
            external_call["gdk_gl_context_make_current", NoneType](ctx)
            var es = external_call["gdk_gl_context_get_use_es", c_int](ctx) != 0
            startup_mark("gl context")
            var g = alloc(Layout[GPU2D].single()).unsafe_leak()
            g.unsafe_write(GPU2D())
            var started = g[].start(es)
            startup_mark("gpu2d backend")
            if started:
                self.g2d = Int(g)
                self.g2d_ctx = ctx
                self.g2d_state = 1
                var off_why = offload_unavailable()
                if off_why == "":  # (D-7570: the ring textures as dmabufs, for graphics offload; EGL on GTK's Wayland display)
                    if not g[].gl.dmabuf.start(external_call["gdk_wayland_display_get_egl_display", Int](display)):
                        off_why = g[].gl.dmabuf.why.copy()
                if off_why != "":
                    self.offload_why = off_why
                    print("mojoui: .gpu() canvases: no graphics offload (" + off_why + "); frames go to GTK as GL textures", flush=True)
            else:
                why = g[].gl.why.copy()
                g[].gl.close()
                g.unsafe_deinit_pointee()
                g.unsafe_free()
            if prev != 0:
                external_call["gdk_gl_context_make_current", NoneType](prev)
            else:
                external_call["gdk_gl_context_clear_current", NoneType]()
            if self.g2d_state != 1:
                external_call["g_object_unref", NoneType](ctx)
        if self.g2d_state == 1:
            set_backend_name("gpu2d-GL (" + self.gpu2d()[].gl.why + "; shown by " + rname + ")")
            var clock = external_call["gtk_widget_get_frame_clock", Int](self.window) if self.window != 0 else 0
            if clock != 0 and not self.ahead_hooked:  # (drawing ahead, D-7560: after each paint, see on_ahead_after_paint)
                self.ahead_hooked = True
                connect(clock, "after-paint", on_ahead_after_paint[Self.A], self_addr)
        else:
            set_backend_name("cpu (" + why + "; GSK nodes on " + rname + ")")
        print("mojoui: .gpu() canvases: " + ("the GPU 2D renderer, " + self.gpu2d()[].gl.why if self.g2d_state == 1 else "GSK nodes (" + why + ")"), flush=True)
        return self.g2d_state == 1

    def gpu2d_show(mut self, ci: Int, widget: Int, sc: Scene, w: Int, h: Int) -> Bool:
        """The canvas's display list drawn by the GPU 2D renderer into a ring texture and shown as a GdkGLTexture
        (GTK's release callback frees the slot; GTK waits on the frame's GL fence before sampling it). False: every
        texture is still held, or GL failed (then .gpu() canvases go back to GSK nodes for good)."""
        var slot = self.gpu2d_draw(ci, widget, sc, w, h)
        if slot < 0:
            return False
        if self.first_hand_age_ms < 0:
            startup_mark("gpu2d hand")
        self.gpu2d_hand(ci, widget, slot, w, h, self.gpu2d()[].opaque)
        return True

    def gpu2d_draw(mut self, ci: Int, widget: Int, sc: Scene, w: Int, h: Int) -> Int:
        """The canvas's display list drawn by the GPU 2D renderer into a ring texture, fenced and held (not shown yet):
        its slot, or -1 (every texture still held, or GL failed: then .gpu() canvases go back to GSK nodes for good)."""
        var g = self.gpu2d()
        var prev = external_call["gdk_gl_context_get_current", Int]()
        external_call["gdk_gl_context_make_current", NoneType](self.g2d_ctx)
        if self.first_hand_age_ms < 0:
            startup_mark("gpu2d draw")
        var slot = g[].draw(sc, self.canvases[ci].prev, widget if self.canvases[ci].on_gpu else 0, w, h)
        if self.first_hand_age_ms < 0:
            startup_mark("gpu2d drawn")
        if self.canvases[ci].snap != 0:  # (the snap box's strip shows the canvas's own background, D-7577)
            self.canvases[ci].bg_want = scene_background(sc)
        var t_wait = perf_counter_ns()
        if slot >= 0 and self.g2d_wait:  # (framebench: the GPU's part of the frame counted in draw_ms)
            g[].gl.wait(slot)
        var wait_ns = Int(perf_counter_ns() - t_wait)
        if prev != 0:
            external_call["gdk_gl_context_make_current", NoneType](prev)
        else:
            external_call["gdk_gl_context_clear_current", NoneType]()
        if slot < 0:
            if not g[].gl.ok:
                print("mojoui: the GPU 2D renderer failed (" + g[].gl.why + "): .gpu() canvases use GSK nodes from now on", flush=True)
                self.g2d_state = -1
                set_backend_name("cpu (the GPU 2D renderer failed: " + g[].gl.why + ")")
            return -1
        if not self.canvases[ci].on_gpu:  # (from GSK nodes to the GPU path: the kept nodes and layer textures go)
            self.canvases[ci].on_gpu = True
            var staying = List[Bool](length=len(self.canvases), fill=True)
            staying[ci] = False
            self.release_canvases(staying)
        Pointer[Int, MutUntrackedOrigin](unsafe_from_address=g[].gl.busy_flag(slot))[] = 1
        if self.rt.trace:
            print("TRACE: gpu2d " + String(w) + "x" + String(h) + " batches " + ms(g[].batch_ns) + " ms, GL " + ms(g[].render_ns) + " ms, GPU wait " + ms(wait_ns) + " ms, layers rebuilt "
                  + String(g[].rebuilt) + " reused " + String(g[].reused) + " grown " + String(g[].grown) + " (runs " + String(g[].runs_built) + " -> " + String(g[].runs_merged) + "), uploaded " + String(g[].gl.uploaded // 1024) + " KB (" + ms(g[].gl.upload_ns) + " ms; polygon plan " + ms(g[].gl.plan_ns) + " ms), "
                  + String(g[].gl.draws) + " draws, " + String(g[].gl.poly_groups) + " polygon groups")
        return slot

    def gpu2d_hand(mut self, ci: Int, widget: Int, slot: Int, w: Int, h: Int, opaque: Bool):
        """A GPU 2D ring texture (drawn, fenced, held) → the picture: as a dmabuf texture GTK offloads to the compositor
        when it can (offload_hand, D-7570), else as a GdkGLTexture."""
        if self.offload_hand(ci, widget, slot, w, h, opaque):
            return
        self.canvases[ci].dmabuf_tex = 0
        self.canvases[ci].offload_check = False
        self.canvases[ci].last_offloaded = False  # (the next dmabuf frame may be composited by GTK: fenced, D-7575)
        var g = self.gpu2d()
        var b = external_call["gdk_gl_texture_builder_new", Int]()
        external_call["gdk_gl_texture_builder_set_sync", NoneType](b, g[].gl.sync[slot])
        external_call["gdk_gl_texture_builder_set_context", NoneType](b, self.g2d_ctx)
        external_call["gdk_gl_texture_builder_set_id", NoneType](b, c_uint(g[].gl.tex[slot]))
        external_call["gdk_gl_texture_builder_set_width", NoneType](b, c_int(w))
        external_call["gdk_gl_texture_builder_set_height", NoneType](b, c_int(h))
        # an opaque frame as GDK_MEMORY_R8G8B8X8 (GTK neither converts its alpha nor blends it), else GDK_MEMORY_R8G8B8A8
        # (straight alpha, what the backend draws)
        external_call["gdk_gl_texture_builder_set_format", NoneType](b, c_int(31 if opaque and getenv("MOJOUI_GPU2D_OPAQUE") != "0" else 5))
        var tex = external_call["gdk_gl_texture_builder_build", Int](b, on_gl_texture_released, g[].gl.busy_flag(slot))
        external_call["g_object_unref", NoneType](b)
        external_call["gtk_picture_set_paintable", NoneType](widget, tex)
        external_call["g_object_unref", NoneType](tex)

    def offload_hand(mut self, ci: Int, widget: Int, slot: Int, w: Int, h: Int, opaque: Bool) -> Bool:
        """Graphics offload (D-7570): an opaque frame of a canvas inside a GtkGraphicsOffload, placed on whole logical
        and device pixels, goes to the picture as a GdkDmabufTexture of the ring texture (exported once per texture),
        carrying the frame's fence in the dmabuf itself, so GTK attaches it to its subsurface and the compositor waits
        for the GPU, not GTK. False (the frame goes as a GL texture): no offload widget, no dmabuf export, a see-through
        frame (straight alpha: the compositor would need the color-representation protocol), the picture not on whole
        pixels yet (its box is asked to place it again), or a back-off after GTK refused one. Offload gone for good (no
        export): the snap box goes (unsnap); a see-through frame: it steps aside (no inset) until an opaque one (D-7577).
        A frame GTK may composite itself (the dmabuf handed last wasn't seen on GTK's subsurface: the first, after a
        back-off, a refusal or GL textures) is handed over only once our fence has signalled (D-7575)."""
        var g = self.gpu2d()
        if self.canvases[ci].offload == 0:
            return False
        if not g[].gl.dmabuf.ok:
            self.unsnap(ci)
            return False
        if not opaque or getenv("MOJOUI_GPU2D_OPAQUE") == "0":
            self.snap_aside(ci, True)
            return False
        if self.canvases[ci].aside:  # (an opaque frame again: the box snaps; this frame goes as a GL texture)
            self.snap_aside(ci, False)
            return False
        if self.canvases[ci].bg != self.canvases[ci].bg_want:
            self.snap_background(ci)
        ref c = self.canvases[ci]
        if c.offload_backoff > 0:
            c.offload_backoff -= 1
            return False
        if not self.on_whole_pixels(widget, w, h):
            if c.snap != 0:
                external_call["gtk_widget_queue_allocate", NoneType](c.snap)
            return False
        var prev = external_call["gdk_gl_context_get_current", Int]()
        external_call["gdk_gl_context_make_current", NoneType](self.g2d_ctx)
        var first = self.first_hand_age_ms < 0
        var ok = g[].gl.dmabuf.export(slot, g[].gl.tex[slot]) and g[].gl.dmabuf.fence(slot)
        if first:
            startup_mark("dmabuf exported")
        var risky = not c.last_offloaded
        if ok and risky:  # (GTK's own renderer samples a dmabuf without waiting on its sync file: our fence first)
            g[].gl.wait(slot)
            if first:
                startup_mark("fence waited")
            c.offload_fenced += 1
        c.last_fenced = risky
        if prev != 0:
            external_call["gdk_gl_context_make_current", NoneType](prev)
        else:
            external_call["gdk_gl_context_clear_current", NoneType]()
        if not ok:
            self.offload_off("the ring texture's dmabuf: " + g[].gl.dmabuf.why)
            return False
        var fourcc = g[].gl.dmabuf.fourcc[slot]
        if (fourcc & 0xFF) == 0x41:  # 'A' → 'X' (AB24 → XB24): the same layout, its alpha ignored (an opaque frame)
            fourcc = (fourcc & ~0xFF) | 0x58
        var b = external_call["gdk_dmabuf_texture_builder_new", Int]()
        external_call["gdk_dmabuf_texture_builder_set_display", NoneType](b, external_call["gdk_display_get_default", Int]())
        external_call["gdk_dmabuf_texture_builder_set_width", NoneType](b, c_uint(w))
        external_call["gdk_dmabuf_texture_builder_set_height", NoneType](b, c_uint(h))
        external_call["gdk_dmabuf_texture_builder_set_fourcc", NoneType](b, c_uint(fourcc))
        external_call["gdk_dmabuf_texture_builder_set_modifier", NoneType](b, UInt64(g[].gl.dmabuf.modifier[slot]))
        external_call["gdk_dmabuf_texture_builder_set_premultiplied", NoneType](b, c_int(1))
        external_call["gdk_dmabuf_texture_builder_set_n_planes", NoneType](b, c_uint(1))
        external_call["gdk_dmabuf_texture_builder_set_fd", NoneType](b, c_uint(0), c_int(g[].gl.dmabuf.fd[slot]))
        external_call["gdk_dmabuf_texture_builder_set_stride", NoneType](b, c_uint(0), c_uint(g[].gl.dmabuf.stride[slot]))
        external_call["gdk_dmabuf_texture_builder_set_offset", NoneType](b, c_uint(0), c_uint(g[].gl.dmabuf.offset[slot]))
        var err = List[Int](length=1, fill=0)
        var tex = external_call["gdk_dmabuf_texture_builder_build", Int](b, on_gl_texture_released, g[].gl.busy_flag(slot), Int(err.unsafe_ptr()))
        external_call["g_object_unref", NoneType](b)
        if first:
            startup_mark("dmabuf texture built")
        if tex == 0:
            var msg = c_str(Pointer[Int, MutUntrackedOrigin](unsafe_from_address=err[0] + 8)[]) if err[0] != 0 else String("")
            _ = len(err)
            self.offload_off("GTK took no dmabuf texture (" + msg + ")")
            return False
        _ = len(err)
        external_call["gtk_picture_set_paintable", NoneType](widget, tex)
        external_call["g_object_unref", NoneType](tex)
        if first:
            startup_mark("paintable set")
        c.dmabuf_tex = tex
        c.offload_check = True
        if not self.offload_told:
            self.offload_told = True
            print("mojoui: .gpu() canvases: frames go to GTK as dmabufs for graphics offload (" + g[].gl.dmabuf.why + ")", flush=True)
        return True

    def offload_off(mut self, why: String):
        """Graphics offload stops for good (the frames go as GL textures, each canvas's snap box goes at its next frame),
        saying why once."""
        if self.g2d != 0:
            self.gpu2d()[].gl.dmabuf.ok = False
        self.offload_why = why
        print("mojoui: .gpu() canvases: no graphics offload (" + why + "); frames go to GTK as GL textures", flush=True)

    def snap_aside(mut self, ci: Int, aside: Bool):
        """Canvas ci's snap box steps aside (aside: its picture takes the whole canvas place, offload off, as if the box
        weren't there) while its frames can't be offloaded (see-through), and snaps again for an opaque one (D-7577)."""
        ref c = self.canvases[ci]
        if c.snap == 0 or c.aside == aside:
            return
        c.aside = aside
        var key = String("mojoui-aside")
        external_call["g_object_set_data", NoneType](c.snap, key.as_c_string_span(), 1 if aside else 0)
        var off = aside or getenv("MOJOUI_OFFLOAD_REFUSE") == "1"
        external_call["gtk_graphics_offload_set_enabled", NoneType](c.offload, c_int(1 if off else 0))
        external_call["gtk_widget_queue_allocate", NoneType](c.snap)

    def unsnap(mut self, ci: Int):
        """Graphics offload is gone for good (D-7570's export failed, or GTK took no dmabuf texture): canvas ci's picture
        leaves the offload widget and its snap box for the scrolled window itself, the pointer controllers move back onto
        it, and the box goes (D-7577)."""
        ref c = self.canvases[ci]
        if c.snap == 0:
            return
        var holder = external_call["gtk_widget_get_ancestor", Int](c.snap, external_call["gtk_scrolled_window_get_type", Int]())
        if holder == 0:
            return
        var w = c.widget
        _ = external_call["g_object_ref", Int](w)
        for ctl in [c.drag, c.scroll, c.motion_ctl, c.pinch_ctl, c.click, c.secondary]:
            if ctl != 0 and external_call["gtk_event_controller_get_widget", Int](ctl) == c.snap:
                _ = external_call["g_object_ref", Int](ctl)  # (remove drops the box's reference; add takes ours)
                external_call["gtk_widget_remove_controller", NoneType](c.snap, ctl)
                external_call["gtk_widget_add_controller", NoneType](w, ctl)
        external_call["gtk_graphics_offload_set_child", NoneType](c.offload, 0)
        external_call["gtk_scrolled_window_set_child", NoneType](holder, w)  # (the box and the offload widget go with it)
        external_call["g_object_unref", NoneType](w)
        c.offload = 0
        c.snap = 0
        c.aside = False
        c.bg = 0
        c.last_offloaded = False

    def snap_background(mut self, ci: Int):
        """The snap boxes' style sheet again: each box (#mui-snap-<canvas>) painted with its canvas's own background
        (the scene's opaque fill), so the strip the snap leaves shows no seam in light or dark (D-7577)."""
        self.canvases[ci].bg = self.canvases[ci].bg_want
        var rules = String("")
        for k in range(len(self.canvases)):
            ref c = self.canvases[k]
            if c.snap == 0 or c.bg == 0:
                continue
            var v = c.bg
            rules += "#mui-snap-" + String(k) + " { background-color: rgb(" + String(Int(v & 0xFF)) + ", " + String(Int((v >> 8) & 0xFF)) + ", " + String(Int((v >> 16) & 0xFF)) + "); }\n"
        if self.snap_css == 0:
            self.snap_css = external_call["gtk_css_provider_new", Int]()
            external_call["gtk_style_context_add_provider_for_display", NoneType](external_call["gdk_display_get_default", Int](), self.snap_css, c_uint(802))
        external_call["gtk_css_provider_load_from_string", NoneType](self.snap_css, rules.as_c_string_span())

    def on_whole_pixels(self, widget: Int, w: Int, h: Int) -> Bool:
        """The picture widget sits on whole logical and device pixels of its surface and its texture (w × h) is exactly
        its size in device pixels: GTK offloads it 1:1."""
        var native = external_call["gtk_widget_get_native", Int](widget)
        if native == 0:
            return False
        var surface = external_call["gtk_native_get_surface", Int](native)
        var lw = Int(external_call["gtk_widget_get_width", c_int](widget))
        var lh = Int(external_call["gtk_widget_get_height", c_int](widget))
        var scale = external_call["gdk_surface_get_scale", Float64](surface) if surface != 0 else 1.0
        var r = snap_rect(widget, lw, lh)
        return (r[0] == 0 and r[1] == 0 and r[2] == lw and r[3] == lh
                and abs(Float64(lw) * scale - Float64(w)) < 1e-3 and abs(Float64(lh) * scale - Float64(h)) < 1e-3)

    def offload_after_paint(mut self):
        """After a paint: for each canvas whose last picture went as a dmabuf texture, whether GTK's subsurface shows it
        (offload_texture: GTK's own state); a refused one makes the canvas show GL textures for a while (GTK composited
        the dmabuf itself, without waiting on our fence: only the compositor's implicit sync does that, D-7570)."""
        for ci in range(len(self.canvases)):
            ref c = self.canvases[ci]
            if not c.offload_check:
                continue
            c.offload_check = False
            var t = offload_texture(c.offload, c.widget)
            c.last_offloaded = t == c.dmabuf_tex and t != 0  # (-1, unreadable: not known, so the next one is fenced)
            if t == c.dmabuf_tex and t != 0:
                c.offloaded += 1
                c.offload_paint = self.paints_done
            elif t >= 0:
                c.offload_refused += 1
                if not c.last_fenced:  # (GTK sampled it with nothing waiting for our GPU work: counted, should stay 0)
                    c.offload_unfenced += 1
                c.offload_backoff = 60
                if self.rt.trace:
                    print("TRACE: offload refused for canvas " + String(ci) + " (GTK composited the dmabuf); GL textures for 60 frames", flush=True)

    def frame_ns(self, frame_us: Int) -> Int:
        """A frame-clock time (µs, g_get_monotonic_time's clock) on mojoui.clock.now_ns's clock (ns, what Scene.t_ns
        holds); 0 for 0."""
        if frame_us <= 0:
            return 0
        return Int(perf_counter_ns()) + (frame_us - Int(external_call["g_get_monotonic_time", Int64]())) * 1000

    def wants_ahead(self, ci: Int) -> Bool:
        """Canvas ci draws its next frame ahead (D-7560): a GPU 2D canvas, ticking, that will draw again next frame
        because it is animating (it asked for another frame, or takes frame events), with nothing drawn ahead yet."""
        ref c = self.canvases[ci]
        ref n = self.rt.shown.nodes[c.node]
        return (self.draw_ahead and self.g2d_state == 1 and self.scene_mode and c.armed and c.on_gpu and c.ahead_slot < 0
                and n.hint == "gpu" and (n.msg2 != 0 or c.drawn == -1 or (self.ahead_input and c.drawn != n.value)))

    def ahead_after_input(mut self, self_addr: Int):
        """(ahead_input) After input on a canvas, between frames: a GPU 2D canvas it made stale draws in an idle turn."""
        if not self.ahead_input or self.in_paint or self.ahead_queued or self.g2d_state != 1:
            return
        for k in range(len(self.canvases)):
            if self.wants_ahead(k):
                var now = Int(external_call["g_get_monotonic_time", Int64]())
                if self.ahead_due_us <= now:  # (the frame clock idled: the next frame's time isn't known yet)
                    self.ahead_due_us = now + self.ahead_interval_us
                self.ahead_queued = True
                _ = external_call["g_idle_add", c_uint](on_ahead_idle[Self.A], self_addr)
                return

    def drop_ahead(mut self, ci: Int):
        """Canvas ci's frame drawn ahead won't be shown (something changed since it was drawn): its slot is free again."""
        if ci < 0 or ci >= len(self.canvases) or self.canvases[ci].ahead_slot < 0:
            return
        if self.g2d != 0:
            Pointer[Int, MutUntrackedOrigin](unsafe_from_address=self.gpu2d()[].gl.busy_flag(self.canvases[ci].ahead_slot))[] = 0
        self.canvases[ci].ahead_slot = -1
        self.canvases[ci].ahead_dropped += 1

    def draw_ahead_now(mut self, self_addr: Int):
        """Right after a frame's paint (an idle turn: input already waiting goes first): every canvas that wants_ahead
        draws the next frame now, while the GPU is idle, its animations sampled at that frame's time. The frame events
        go out first, then the draws, so no canvas's early frame is made stale by another's event; each frame drawn
        ahead remembers Runtime.changes after all of it, and the next tick shows it only if nothing changed since."""
        var due = self.ahead_due_us
        var n = len(self.canvases)
        var want = List[Bool](length=n, fill=False)
        for ci in range(n):
            want[ci] = self.wants_ahead(ci)
        for ci in range(n):
            var node = self.canvases[ci].node
            if want[ci] and self.rt.shown.nodes[node].msg2 != 0:
                var last = self.canvases[ci].last_us
                self.canvases[ci].last_us = due
                self.canvases[ci].frame_sent_us = due
                if self.canvases[ci].frames == 0:
                    self.canvases[ci].first_us = due
                self.canvases[ci].frames += 1
                var t0 = perf_counter_ns()
                var d = self.rt.frame(node, due - last if last > 0 else self.ahead_interval_us)
                self.trace_diff("event frame (ahead)", t0, d)
                var widget = self.canvases[ci].widget
                self.apply(d, self_addr)
                if d.rebuild or len(self.canvases) != n:  # (new widgets: they tick and draw as usual)
                    for k in range(len(self.canvases)):
                        if self.canvases[k].widget == widget:
                            self.canvases[k].armed = False
                            self.arm(k, self_addr)
                    return
        for ci in range(n):
            if want[ci]:
                self.draw_canvas(ci, self_addr, True, due)
                if len(self.canvases) != n:
                    return
        for ci in range(n):
            if want[ci] and self.canvases[ci].ahead_slot >= 0:
                self.canvases[ci].ahead_changes = self.rt.changes

    def flush_pending(mut self, ci: Int, show: Bool):
        """MOJOUI_PRESENT_LAG=1 keeps a canvas's last GPU picture back a frame: when the canvas stops redrawing, show it
        (show=True); when a CPU picture replaces it, free its slot (review item 6)."""
        if ci < 0 or ci >= len(self.canvases) or self.canvases[ci].pending < 0 or self.pres == 0:
            return
        var slot = self.canvases[ci].pending
        self.canvases[ci].pending = -1
        if show:
            self.hand_texture(self.canvases[ci].widget, slot, self.canvases[ci].pending_w, self.canvases[ci].pending_h)
        else:
            _ = self.presenter()[].settle(slot)
            Pointer[Int, MutUntrackedOrigin](unsafe_from_address=self.presenter()[].busy_flag(slot))[] = 0

    def hand_texture(mut self, widget: Int, slot: Int, w: Int, h: Int):
        """A finished ring texture → the picture, as a GdkGLTexture (GTK's release callback frees the slot)."""
        var pr = self.presenter()
        var sync = pr[].settle(slot)  # (a copy finished and unmapped; a painted one's GL fence for GTK to wait on)
        var b = external_call["gdk_gl_texture_builder_new", Int]()
        if sync != 0:
            external_call["gdk_gl_texture_builder_set_sync", NoneType](b, sync)
        external_call["gdk_gl_texture_builder_set_context", NoneType](b, self.gl_ctx)
        external_call["gdk_gl_texture_builder_set_id", NoneType](b, c_uint(pr[].tex[slot]))
        external_call["gdk_gl_texture_builder_set_width", NoneType](b, c_int(w))
        external_call["gdk_gl_texture_builder_set_height", NoneType](b, c_int(h))
        external_call["gdk_gl_texture_builder_set_format", NoneType](b, c_int(5))  # GDK_MEMORY_R8G8B8A8, as texture()
        var tex = external_call["gdk_gl_texture_builder_build", Int](b, on_gl_texture_released, pr[].busy_flag(slot))
        external_call["g_object_unref", NoneType](b)
        external_call["gtk_picture_set_paintable", NoneType](widget, tex)
        external_call["g_object_unref", NoneType](tex)

    def draw_ahead_canvas(mut self, ci: Int, widget: Int, node: Int, wpx: Int, hpx: Int, scale: Float64, due_us: Int, self_addr: Int):
        """draw_canvas(ahead=True): the next frame (at due_us) drawn now by the GPU 2D renderer and kept, not shown."""
        if not (self.scene_mode and self.canvases[ci].on_gpu and self.g2d_state == 1 and self.rt.shown.nodes[node].hint == "gpu"):
            return
        var version = self.rt.shown.nodes[node].value
        var drawn = self.canvases[ci].drawn
        if not (drawn == -1 or drawn != version or self.canvases[ci].wpx != wpx or self.canvases[ci].hpx != hpx):
            return  # (nothing new to draw: a frame event that changed nothing)
        var t0 = perf_counter_ns()
        var sc = Scene(0, 0, 1)
        swap(sc, self.canvases[ci].spare)
        sc.reset(wpx, hpx, scale)
        sc.is_still = not animations_enabled()
        sc.t_ns = self.frame_ns(due_us)
        var r = self.rt.draw_scene(node, sc)
        if not r[0]:
            swap(sc, self.canvases[ci].spare)
            return
        var again = sc.again
        self.canvases[ci].bench_scene_ms += Float64(Int(perf_counter_ns() - t0)) / 1e6
        var slot = self.gpu2d_draw(ci, widget, sc, wpx, hpx)
        if slot >= 0:
            self.canvases[ci].bench_batch_ms += Float64(self.gpu2d()[].batch_ns) / 1e6
            again = again or self.gpu2d()[].more  # (D-7940: raster tiles left for later frames)
        if slot < 0:  # (every texture held, or GL failed: the tick draws it as usual)
            swap(sc, self.canvases[ci].spare)
            self.apply(r[1], self_addr)
            return
        swap(self.canvases[ci].spare, self.canvases[ci].prev)  # (the layer cache now holds this list: it is prev)
        self.canvases[ci].prev = sc^
        var took = Float64(Int(perf_counter_ns() - t0)) / 1e6
        var opaque = self.gpu2d()[].opaque
        var in_paint = self.in_paint
        ref c = self.canvases[ci]
        c.ahead_slot = slot
        c.ahead_changes = -1  # (set once every canvas has drawn ahead: draw_ahead_now)
        c.ahead_version = version
        c.ahead_w = wpx
        c.ahead_h = hpx
        c.ahead_scale = scale
        c.ahead_due = due_us
        c.ahead_again = again
        c.ahead_opaque = opaque
        c.ahead_still = not animations_enabled()
        c.ahead_ms = took
        c.draws += 1
        c.draw_ms = took
        c.paint_ms = took
        c.upload_ms = 0
        c.bench_draw_ms += took
        if c.draw_logging:
            c.draw_log.append(took)
        if in_paint:
            c.bench_inframe_ms += took
        if self.rt.trace:
            print("TRACE: draw canvas ahead " + String(self.rt.shown.nodes[node].style) + " " + String(wpx) + "x" + String(hpx) + " " + String(took) + " ms, for the frame at +"
                  + String((due_us - Int(external_call["g_get_monotonic_time", Int64]())) // 1000) + " ms")
        self.apply(r[1], self_addr)

    def show_ahead(mut self, ci: Int, widget: Int):
        """Canvas ci's frame drawn ahead goes to the picture (its tick, nothing changed since it was drawn)."""
        var slot = self.canvases[ci].ahead_slot
        self.canvases[ci].ahead_slot = -1
        self.gpu2d_hand(ci, widget, slot, self.canvases[ci].ahead_w, self.canvases[ci].ahead_h, self.canvases[ci].ahead_opaque)
        var frame = self.paints_done if self.in_paint else -1
        ref c = self.canvases[ci]
        c.wpx = c.ahead_w
        c.hpx = c.ahead_h
        c.scale = c.ahead_scale
        c.drawn = c.ahead_version if not c.ahead_again else -1
        c.aheads += 1
        c.hands += 1
        c.gpu_hands += 1
        if self.first_hand_age_ms < 0:
            self.first_hand_age_ms = proc_age_ms()
        c.shown_frame = frame
        c.shown_gpu = True

    def keep_views(mut self, self_addr: Int):
        """(D-8016) The window is closing: a tiled canvas whose view is settled but not kept yet (a note opened and left
        within a second) is drawn up to three times more, now, so the next open shows it."""
        if not self.scene_mode or self.g2d == 0 or self.g2d_state != 1 or not self.gpu2d()[].tiles.keeping_due():
            return
        var t0 = Int(perf_counter_ns())
        self.gpu2d()[].tiles.hurry = True
        for ci in range(len(self.canvases)):
            for _ in range(3):
                if Int(perf_counter_ns()) - t0 > 200_000_000:
                    break
                self.canvases[ci].drawn = -1
                self.draw_canvas(ci, self_addr)
                if not self.gpu2d()[].more:
                    break
        self.gpu2d()[].tiles.hurry = False
        if getenv("MOJOUI_SNAP_LOG") == "1":
            print("SNAP: closing: kept in " + String(round(Float64(Int(perf_counter_ns()) - t0) / 1e6, 1)) + " ms", flush=True)

    def draw_canvas(mut self, ci: Int, self_addr: Int, ahead: Bool = False, frame_us: Int = 0):
        """Asks the app to paint canvas ci at its real pixel size (if its size or version changed), for the frame at
        frame_us (frame-clock µs; 0: now). A frame drawn ahead for this one is shown instead when nothing changed since
        (D-7560). ahead=True: draws the next frame now (frame_us is its time) into a GPU 2D texture kept for that
        frame's tick; only a GPU 2D canvas that drew its last frame on the GPU draws ahead."""
        var widget = self.canvases[ci].widget
        var node = self.canvases[ci].node
        var w = Int(external_call["gtk_widget_get_width", c_int](widget))
        var h = Int(external_call["gtk_widget_get_height", c_int](widget))
        var native = external_call["gtk_widget_get_native", Int](widget)
        if w <= 0 or h <= 0 or native == 0:
            return
        var scale = external_call["gdk_surface_get_scale", Float64](external_call["gtk_native_get_surface", Int](native))
        if self.canvas_scale > 0:  # (MOJOUI_CANVAS_SCALE: e.g. 1 on a 1.6× screen; the picture is scaled up on the GPU)
            scale = self.canvas_scale
        var wpx = Int(Float64(w) * scale + 0.5)
        var hpx = Int(Float64(h) * scale + 0.5)
        var version = self.rt.shown.nodes[node].value
        if ahead:
            self.draw_ahead_canvas(ci, widget, node, wpx, hpx, scale, frame_us, self_addr)
            return
        if self.canvases[ci].ahead_slot >= 0:  # a frame drawn ahead for this one: shown if nothing changed since
            var timed = self.canvases[ci].ahead_again or self.rt.shown.nodes[node].msg2 != 0  # (a still picture: its time doesn't matter)
            var on_time = frame_us <= 0 or not timed or abs(frame_us - self.canvases[ci].ahead_due) * 2 <= self.ahead_interval_us
            var same = (self.canvases[ci].ahead_changes == self.rt.changes and self.canvases[ci].ahead_version == version
                        and self.canvases[ci].ahead_w == wpx and self.canvases[ci].ahead_h == hpx and self.canvases[ci].ahead_scale == scale
                        and self.canvases[ci].ahead_still == (not animations_enabled()) and self.g2d_state == 1)
            if on_time and same:
                self.show_ahead(ci, widget)
                return
            self.drop_ahead(ci)
            self.canvases[ci].drawn = -1  # (drawn now instead, as it would have been)
        if wpx == self.canvases[ci].wpx and hpx == self.canvases[ci].hpx and version == self.canvases[ci].drawn:
            return
        var t0 = perf_counter_ns()
        var again = False
        var d = Diff(False, List[Patch]())
        var t1 = t0
        var drew_scene = False
        var via_gpu2d = False
        if self.scene_mode:  # the display list, drawn by GTK's own renderer (render nodes; GPU on a real display)
            var on_gpu = self.rt.shown.nodes[node].hint == "gpu" and self.gpu2d_ready(self_addr)  # (before the app draws: it may ask which)
            var sc = Scene(0, 0, 1)
            swap(sc, self.canvases[ci].spare)
            sc.reset(wpx, hpx, scale)
            sc.is_still = not animations_enabled()
            sc.t_ns = self.frame_ns(frame_us)  # (animations sample the frame's time, as a frame drawn ahead does)
            if self.first_hand_age_ms < 0:
                startup_mark("first draw")
            var r = self.rt.draw_scene(node, sc)
            if self.first_hand_age_ms < 0:
                startup_mark("app painted")
            if r[0]:
                drew_scene = True
                d = r[1].copy()
                again = sc.again
                t1 = perf_counter_ns()
                self.canvases[ci].bench_scene_ms += Float64(Int(t1 - t0)) / 1e6
                if on_gpu and self.gpu2d_show(ci, widget, sc, wpx, hpx):
                    via_gpu2d = True
                    again = again or self.gpu2d()[].more  # (D-7940: raster tiles left for later frames)
                    if self.rt.trace:
                        print("TRACE: gpu2d app draw_scene " + ms(Int(t1) - Int(t0)) + " ms, " + String(sc.ops()) + " ops")
                    t1 = perf_counter_ns()  # (the GPU path: draw_ms is all of it, the app's draw, batches, GL and the wait)
                    swap(self.canvases[ci].spare, self.canvases[ci].prev)  # (this frame's list is next frame's prev; the
                    self.canvases[ci].prev = sc^  # old prev's memory is recycled)
                else:
                    if self.canvases[ci].on_gpu:  # (back from the GPU path: no kept nodes or textures match prev any more)
                        self.canvases[ci].on_gpu = False
                        self.canvases[ci].prev = Scene(0, 0, 1)
                    if sc.has_runs():  # (real faces, which GTK's nodes don't hold: drawn on the CPU, goal 79's first-five-minutes run)
                        if len(self.canvases[ci].pixels) != wpx * hpx:
                            self.canvases[ci].pixels = List[UInt32](length=wpx * hpx, fill=0)
                        var surface = Surface(Int(self.canvases[ci].pixels.unsafe_ptr()), wpx, hpx, scale)
                        var font = Font()
                        sc.raster(surface, font)
                        var tex = texture(self.canvases[ci].pixels, wpx, hpx)
                        external_call["gtk_picture_set_paintable", NoneType](widget, tex)
                        external_call["g_object_unref", NoneType](tex)
                        self.uploads += 1
                        swap(self.canvases[ci].spare, sc)
                    else:
                        self.replay(ci, sc^, wpx, hpx)
        if not drew_scene:
            if len(self.canvases[ci].pixels) != wpx * hpx:
                self.canvases[ci].pixels = List[UInt32](length=wpx * hpx, fill=0)
            var surface = Surface(Int(self.canvases[ci].pixels.unsafe_ptr()), wpx, hpx, scale)
            surface.still = not animations_enabled()  # (GNOME's "reduce animation": animations jump to their end)
            var gl_prev = 0
            var gpu = self.pres != 0 and self.presenter()[].ok
            if gpu:  # GPU drawing code may leave its picture on the GPU, or blend into a texture (mojoui/present.mojo)
                surface.gpu_ok = True
                surface.gpu_painter = self.pres
                gl_prev = external_call["gdk_gl_context_get_current", Int]()
                external_call["gdk_gl_context_make_current", NoneType](self.gl_ctx)
            d = self.rt.draw(node, surface)
            again = surface.again
            t1 = perf_counter_ns()
            if not self.show_gpu_picture(ci, widget, surface, wpx, hpx, again):
                var tex = texture(self.canvases[ci].pixels, wpx, hpx)
                external_call["gtk_picture_set_paintable", NoneType](widget, tex)
                external_call["g_object_unref", NoneType](tex)
            if gpu:
                if gl_prev != 0:
                    external_call["gdk_gl_context_make_current", NoneType](gl_prev)
                else:
                    external_call["gdk_gl_context_clear_current", NoneType]()
            self.uploads += 1
        self.trace_diff("refresh after draw", t0, d)
        var t2 = perf_counter_ns()
        self.canvases[ci].paint_ms = Float64(Int(t1 - t0)) / 1e6
        self.canvases[ci].upload_ms = Float64(Int(t2 - t1)) / 1e6
        self.canvases[ci].draw_ms = Float64(Int(t2 - t0)) / 1e6
        if self.canvases[ci].keys != 0:
            self.key_draws += 1
            self.key_draw_ms = self.canvases[ci].draw_ms
        self.canvases[ci].wpx = wpx
        self.canvases[ci].hpx = hpx
        self.canvases[ci].scale = scale
        self.canvases[ci].drawn = version if not again else -1  # mid-animation: draw again next frame
        self.canvases[ci].draws += 1
        self.canvases[ci].hands += 1
        if self.first_hand_age_ms < 0:
            self.first_hand_age_ms = proc_age_ms()
            startup_mark("first picture")
        if via_gpu2d:
            self.canvases[ci].gpu_hands += 1
        else:
            self.canvases[ci].cpu_hands += 1
        self.canvases[ci].shown_frame = self.paints_done if self.in_paint else -1
        self.canvases[ci].shown_gpu = via_gpu2d
        self.canvases[ci].bench_draw_ms += self.canvases[ci].draw_ms
        if self.canvases[ci].draw_logging:
            self.canvases[ci].draw_log.append(self.canvases[ci].draw_ms)
        if self.scene_mode:
            if via_gpu2d:
                self.canvases[ci].bench_batch_ms += Float64(self.gpu2d()[].batch_ns) / 1e6
        if self.in_paint:
            self.canvases[ci].bench_inframe_ms += self.canvases[ci].draw_ms
        if self.rt.trace:
            print("TRACE: draw canvas " + String(self.rt.shown.nodes[node].style) + " " + String(wpx) + "x" + String(hpx) + " " + String(self.canvases[ci].draw_ms) + " ms (paint "
                  + String(self.canvases[ci].paint_ms) + ", upload " + String(self.canvases[ci].upload_ms) + ")")
        self.apply(d, self_addr)

    # ---------- the display list (goal 26): render nodes, drawn by GTK's renderer ----------

    def at(self, k: Int) -> Int:
        """The address of scratch float k (structs handed to GTK by pointer)."""
        return Int(self.scratch.unsafe_ptr()) + k * 4

    def put_rgba(mut self, c: UInt32):
        self.scratch[0] = Float32(Int(c & 255)) / 255
        self.scratch[1] = Float32(Int((c >> 8) & 255)) / 255
        self.scratch[2] = Float32(Int((c >> 16) & 255)) / 255
        self.scratch[3] = Float32(Int((c >> 24) & 255)) / 255

    def put_rect(mut self, x: Float64, y: Float64, w: Float64, h: Float64):
        self.scratch[4] = Float32(x)
        self.scratch[5] = Float32(y)
        self.scratch[6] = Float32(w)
        self.scratch[7] = Float32(h)

    def snap_rect(mut self, snap: Int, x: Float64, y: Float64, w: Float64, h: Float64, c: UInt32, radius: Float64):
        if w <= 0 or h <= 0:
            return
        self.put_rgba(c)
        self.put_rect(x, y, w, h)
        if radius <= 0:
            external_call["gtk_snapshot_append_color", NoneType](snap, self.at(0), self.at(4))
            return
        _ = external_call["gsk_rounded_rect_init_from_rect", Int](self.at(8), self.at(4), Float32(radius))  # (12 floats at 8)
        external_call["gtk_snapshot_push_rounded_clip", NoneType](snap, self.at(8))
        external_call["gtk_snapshot_append_color", NoneType](snap, self.at(0), self.at(4))
        external_call["gtk_snapshot_pop", NoneType](snap)

    def layout_of(mut self, text: String, size: Float64, weight: Int, slant: Float64, color: UInt32) -> Int:
        """The text laid out in the app's own fonts (Inter, JetBrains Mono) and turned into a render node once; kept
        for the next frames (a scroll brings a few new rows; everything else is placed again as it was)."""
        if weight != self.key_weight or size != self.key_size or color != self.key_color or slant != self.key_slant:  # (most cells share these)
            self.key_weight = weight
            self.key_size = size
            self.key_color = color
            self.key_slant = slant
            self.key_suffix = "\x1f" + String(weight) + "\x1f" + String(Int(size * 100)) + "\x1f" + String(color) + ("\x1fi" if slant != 0 else "")
        var key = text + self.key_suffix
        var hit = self.layouts.get(key)
        if hit:
            return hit.value()
        self.new_layouts += 1
        var t_new = perf_counter_ns()
        if len(self.layout_nodes) > 30000:  # (scrolled through a lot: start over rather than grow without end)
            for ln in self.layout_nodes:
                if ln != 0:
                    external_call["gsk_render_node_unref", NoneType](ln)
            self.layouts = Dict[String, Int]()
            self.layout_nodes = List[Int]()
            self.layout_w = List[Float64]()
            self.layout_base = List[Float64]()
        if self.pango == 0:
            self.pango = external_call["gtk_widget_create_pango_context", Int](self.window)
        var layout = external_call["pango_layout_new", Int](self.pango)
        var desc = external_call["pango_font_description_new", Int]()
        var family = String("JetBrains Mono") if weight >= 2 else String("Inter")
        external_call["pango_font_description_set_family", NoneType](desc, family.as_c_string_span())
        external_call["pango_font_description_set_weight", NoneType](desc, c_int(500 if weight == 1 else (700 if weight == 3 else 400)))
        external_call["pango_font_description_set_absolute_size", NoneType](desc, Float64(size * 1024))
        if slant != 0:
            external_call["pango_font_description_set_style", NoneType](desc, c_int(2))  # PANGO_STYLE_ITALIC
        external_call["pango_layout_set_font_description", NoneType](layout, desc)
        external_call["pango_font_description_free", NoneType](desc)
        var t = text
        external_call["pango_layout_set_text", NoneType](layout, t.as_c_string_span(), c_int(t.byte_length()))
        var wh = List[Int32](length=2, fill=0)
        external_call["pango_layout_get_pixel_size", NoneType](layout, Int(wh.unsafe_ptr()), Int(wh.unsafe_ptr()) + 4)
        self.put_rgba(color)
        var ts = external_call["gtk_snapshot_new", Int]()
        external_call["gtk_snapshot_append_layout", NoneType](ts, layout, self.at(0))
        self.layout_nodes.append(external_call["gtk_snapshot_free_to_node", Int](ts))
        self.layout_w.append(Float64(Int(wh[0])))
        self.layout_base.append(Float64(Int(external_call["pango_layout_get_baseline", c_int](layout))) / 1024)
        external_call["g_object_unref", NoneType](layout)  # (the layout itself isn't needed again: its node and measures are kept)
        self.layouts[key] = len(self.layout_nodes) - 1
        self.new_layout_ns += Int(perf_counter_ns()) - Int(t_new)
        return len(self.layout_nodes) - 1

    def snap_text(mut self, snap: Int, text: String, x: Float64, baseline: Float64, size: Float64, c: UInt32, weight: Int, align: Int, slant: Float64):
        var li = self.layout_of(text, size, weight, slant, c)
        var node = self.layout_nodes[li]
        if node == 0:
            return
        var tw = self.layout_w[li]
        var base = self.layout_base[li]
        var left = x - (tw if align == 2 else (tw / 2 if align == 1 else 0))
        self.scratch[20] = Float32(left)
        self.scratch[21] = Float32(baseline - base)
        self.scratch[22] = -self.scratch[20]
        self.scratch[23] = -self.scratch[21]
        external_call["gtk_snapshot_translate", NoneType](snap, self.at(20))  # (there and back: cheaper than save/restore)
        external_call["gtk_snapshot_append_node", NoneType](snap, node)
        external_call["gtk_snapshot_translate", NoneType](snap, self.at(22))

    def count_trimmed(mut self, key: String):
        """One more layer made from its kept nodes after ops were taken out (framebench's trimmed_by_layer, D-1707)."""
        for k in range(len(self.built_keys)):
            if self.built_keys[k] == key:
                self.trimmed_counts[k] += 1
                return
        self.built_keys.append(key)
        self.built_counts.append(0)
        self.appended_counts.append(0)
        self.trimmed_counts.append(1)

    def build_layer(mut self, sc: Scene, i: Int) -> Int:
        """Layer i of the scene as one render node (0 when it draws nothing)."""
        var r = sc.layer_range(i)
        return self.build_ops(sc, r[0], r[1])

    def picture_texture(mut self, b: Bitmap) -> Int:
        """A picture as a GdkTexture, made once (its pixels copied into it) and kept: the 16 drawn last (a texture holds a
        copy of its picture's pixels, 8 MB for a 1920 × 1080 one)."""
        self.pic_turn += 1
        for k in range(len(self.pic_hash)):
            if self.pic_hash[k] == b[].hash and self.pic_w[k] == b[].w:
                self.pic_used[k] = self.pic_turn
                return self.pic_tex[k]
        var k = 0
        while k < len(self.pic_hash) and len(self.pic_hash) >= 16:  # (the one drawn longest ago goes)
            var oldest = 0
            for j in range(len(self.pic_used)):
                if self.pic_used[j] < self.pic_used[oldest]:
                    oldest = j
            external_call["g_object_unref", NoneType](self.pic_tex[oldest])
            _ = self.pic_hash.pop(oldest)
            _ = self.pic_w.pop(oldest)
            _ = self.pic_tex.pop(oldest)
            _ = self.pic_used.pop(oldest)
        var tex = texture(b[].levels[0], b[].w, b[].h)
        self.pic_hash.append(b[].hash)
        self.pic_w.append(b[].w)
        self.pic_tex.append(tex)
        self.pic_used.append(self.pic_turn)
        return tex

    def build_ops(mut self, sc: Scene, first: Int, end: Int) -> Int:
        """The scene's ops [first, end) as one render node (0 when they draw nothing)."""
        var snap = external_call["gtk_snapshot_new", Int]()
        for op in range(first, end):
            var kind = Int(sc.kinds[op])
            var c = sc.colors[op]
            if kind == OP_RECT and sc.num(op, 5) < 0:  # (D-8021: a corner of its own: a path)
                var r0 = sc.num(op, 4)
                var pts = corner_rect(sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), sc.num(op, 3), r0, r0, -sc.num(op, 5), r0)
                var b = external_call["gsk_path_builder_new", Int]()
                external_call["gsk_path_builder_move_to", NoneType](b, Float32(pts[0]), Float32(pts[1]))
                for z in range(1, len(pts) // 2):
                    external_call["gsk_path_builder_line_to", NoneType](b, Float32(pts[2 * z]), Float32(pts[2 * z + 1]))
                external_call["gsk_path_builder_close", NoneType](b)
                var path = external_call["gsk_path_builder_free_to_path", Int](b)
                self.put_rgba(c)
                external_call["gtk_snapshot_append_fill", NoneType](snap, path, c_int(0), self.at(0))  # GSK_FILL_RULE_WINDING
                external_call["gsk_path_unref", NoneType](path)
            elif kind == OP_FILL or kind == OP_RECT:
                self.snap_rect(snap, sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), sc.num(op, 3), c, sc.num(op, 4) if kind == OP_RECT else 0)
            elif kind == OP_SHADOW:  # (goal 80) GTK's own Gaussian blur of the rounded box (GSK: sigma = radius / 2, as CSS)
                external_call["gtk_snapshot_push_blur", NoneType](snap, Float64(sc.num(op, 5)))
                self.snap_rect(snap, sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), sc.num(op, 3), c, sc.num(op, 4))
                external_call["gtk_snapshot_pop", NoneType](snap)
            elif kind == OP_CIRCLE:
                var rr = sc.num(op, 2)
                self.snap_rect(snap, sc.num(op, 0) - rr, sc.num(op, 1) - rr, 2 * rr, 2 * rr, c, rr)
            elif kind == OP_LINE:  # (the grid's lines are straight across or down: thin rects)
                var x0 = sc.num(op, 0)
                var y0 = sc.num(op, 1)
                var x1 = sc.num(op, 2)
                var y1 = sc.num(op, 3)
                var lw = max(sc.num(op, 4), 1.0)
                if x0 == x1:
                    self.snap_rect(snap, x0 - lw / 2, min(y0, y1), lw, abs(y1 - y0), c, 0)
                elif y0 == y1:
                    self.snap_rect(snap, min(x0, x1), y0 - lw / 2, abs(x1 - x0), lw, c, 0)
                else:  # (any other line: a stroked path)
                    var b = external_call["gsk_path_builder_new", Int]()
                    external_call["gsk_path_builder_move_to", NoneType](b, Float32(x0), Float32(y0))
                    external_call["gsk_path_builder_line_to", NoneType](b, Float32(x1), Float32(y1))
                    var path = external_call["gsk_path_builder_free_to_path", Int](b)
                    var stroke = external_call["gsk_stroke_new", Int](Float32(lw))
                    self.put_rgba(c)
                    external_call["gtk_snapshot_append_stroke", NoneType](snap, path, stroke, self.at(0))
                    external_call["gsk_stroke_free", NoneType](stroke)
                    external_call["gsk_path_unref", NoneType](path)
            elif kind == OP_POLY:  # (a filled path, non-zero: an ink stroke's outline; GTK's renderer fills it antialiased)
                var m = Int(sc.num(op, 1))
                var b = external_call["gsk_path_builder_new", Int]()
                external_call["gsk_path_builder_move_to", NoneType](b, Float32(sc.poly_x(op, 0)), Float32(sc.poly_y(op, 0)))
                for z in range(1, m):
                    external_call["gsk_path_builder_line_to", NoneType](b, Float32(sc.poly_x(op, z)), Float32(sc.poly_y(op, z)))
                external_call["gsk_path_builder_close", NoneType](b)
                var path = external_call["gsk_path_builder_free_to_path", Int](b)
                self.put_rgba(c)
                external_call["gtk_snapshot_append_fill", NoneType](snap, path, c_int(0), self.at(0))  # GSK_FILL_RULE_WINDING
                external_call["gsk_path_unref", NoneType](path)
            elif kind == OP_STROKE:  # (D-7940: a polyline, round caps and joins, GTK's renderer strokes it)
                var m = Int(sc.num(op, 1))
                var b = external_call["gsk_path_builder_new", Int]()
                external_call["gsk_path_builder_move_to", NoneType](b, Float32(sc.poly_x(op, 0)), Float32(sc.poly_y(op, 0)))
                for z in range(1, m):
                    external_call["gsk_path_builder_line_to", NoneType](b, Float32(sc.poly_x(op, z)), Float32(sc.poly_y(op, z)))
                var path = external_call["gsk_path_builder_free_to_path", Int](b)
                var stroke = external_call["gsk_stroke_new", Int](Float32(sc.num(op, 2)))
                external_call["gsk_stroke_set_line_cap", NoneType](stroke, c_int(1))  # GSK_LINE_CAP_ROUND
                external_call["gsk_stroke_set_line_join", NoneType](stroke, c_int(1))  # GSK_LINE_JOIN_ROUND
                self.put_rgba(c)
                external_call["gtk_snapshot_append_stroke", NoneType](snap, path, stroke, self.at(0))
                external_call["gsk_stroke_free", NoneType](stroke)
                external_call["gsk_path_unref", NoneType](path)
            elif kind == OP_CLIP:
                self.put_rect(sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), sc.num(op, 3))
                external_call["gtk_snapshot_push_clip", NoneType](snap, self.at(4))
            elif kind == OP_UNCLIP:
                external_call["gtk_snapshot_pop", NoneType](snap)
            elif kind == OP_IMAGE:  # (pixels made elsewhere: a texture, scaled by the renderer)
                var tex = self.picture_texture(sc.images[Int(sc.num(op, 4))])
                self.put_rect(sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), sc.num(op, 3))
                external_call["gtk_snapshot_append_scaled_texture", NoneType](snap, tex, c_int(2 if sc.num(op, 5) > 0 else 1), self.at(4))  # GSK_SCALING_FILTER_TRILINEAR, NEAREST
            elif kind == OP_TEXT:
                self.snap_text(snap, sc.text_at(op), sc.num(op, 0), sc.num(op, 1), sc.num(op, 2), c, Int(sc.num(op, 4)), Int(sc.num(op, 5)), sc.num(op, 3))
        return external_call["gtk_snapshot_free_to_node", Int](snap)

    def bounds(mut self, node: Int) -> Tuple[Float64, Float64, Float64, Float64]:
        """A render node's bounds: left, top, width, height."""
        external_call["gsk_render_node_get_bounds", NoneType](node, self.at(28))
        return (Float64(self.scratch[28]), Float64(self.scratch[29]), Float64(self.scratch[30]), Float64(self.scratch[31]))

    def layer_texture(mut self, node: Int, k: Float64) -> Tuple[Int, Float64, Float64, Float64]:
        """A moved layer's node rendered once, at scale k (smaller if it would pass 4096 px: tex_scale), by the window's
        renderer: (texture, its scale, the node's bounds' left and top). A pan then moves these pixels instead of filling
        every path again (cairo re-fills a kept node on every frame: 1,000 strokes cost ~32 ms, D-1216). (0, …) if it can't."""
        var renderer = external_call["gtk_native_get_renderer", Int](self.window)
        if renderer == 0:
            return (0, 0.0, 0.0, 0.0)
        var b = self.bounds(node)
        var bx = b[0]
        var by = b[1]
        var bw = b[2]
        var bh = b[3]
        if bw <= 0 or bh <= 0:
            return (0, 0.0, 0.0, 0.0)
        var tk = tex_scale(k, bw, bh)
        var fx = floor(bx * tk)  # (the texture's corner on a whole pixel: a pan by whole pixels then shows it unresampled)
        var fy = floor(by * tk)
        bw += bx - fx / tk
        bh += by - fy / tk
        bx = fx / tk
        by = fy / tk
        var snap = external_call["gtk_snapshot_new", Int]()
        external_call["gtk_snapshot_scale", NoneType](snap, Float32(tk), Float32(tk))
        self.scratch[26] = Float32(-bx)
        self.scratch[27] = Float32(-by)
        external_call["gtk_snapshot_translate", NoneType](snap, self.at(26))
        external_call["gtk_snapshot_append_node", NoneType](snap, node)
        var root = external_call["gtk_snapshot_free_to_node", Int](snap)
        if root == 0:
            return (0, 0.0, 0.0, 0.0)
        self.put_rect(0, 0, Float64(Int(bw * tk + 0.999)), Float64(Int(bh * tk + 0.999)))
        var t = external_call["gsk_renderer_render_texture", Int](renderer, root, self.at(4))
        external_call["gsk_render_node_unref", NoneType](root)
        self.layer_textures += 1
        return (t, tk, bx, by)

    def append_texture(mut self, old: Int, tk: Float64, ox: Float64, oy: Float64, add: Int) -> Tuple[Int, Float64, Float64, Float64]:
        """A layer's texture (at scale tk, its top-left at ox, oy in the layer's units) with the node `add` (the ops the
        layer gained) drawn on top: the old pixels are copied 1:1 (at whole-pixel offsets, so they never soften) and only
        the new ops are filled (D-1219). (0, …) when the grown texture would pass 4096 px (the caller renders it whole)."""
        var renderer = external_call["gtk_native_get_renderer", Int](self.window)
        if renderer == 0 or old == 0 or add == 0:
            return (0, 0.0, 0.0, 0.0)
        var tw = Float64(Int(external_call["gdk_texture_get_width", c_int](old)))
        var th = Float64(Int(external_call["gdk_texture_get_height", c_int](old)))
        var a = self.bounds(add)
        var px = Float64(Int(max(ox - a[0], 0.0) * tk + 0.999))  # (whole pixels the texture grows by, left and up)
        var py = Float64(Int(max(oy - a[1], 0.0) * tk + 0.999))
        var nx = ox - px / tk
        var ny = oy - py / tk
        var w = Float64(Int(max(px + tw, (a[0] + a[2] - nx) * tk) + 0.999))
        var h = Float64(Int(max(py + th, (a[1] + a[3] - ny) * tk) + 0.999))
        if w > 4096 or h > 4096:
            return (0, 0.0, 0.0, 0.0)
        var snap = external_call["gtk_snapshot_new", Int]()
        self.put_rect(px, py, tw, th)
        external_call["gtk_snapshot_append_texture", NoneType](snap, old, self.at(4))
        external_call["gtk_snapshot_scale", NoneType](snap, Float32(tk), Float32(tk))
        self.scratch[26] = Float32(-nx)
        self.scratch[27] = Float32(-ny)
        external_call["gtk_snapshot_translate", NoneType](snap, self.at(26))
        external_call["gtk_snapshot_append_node", NoneType](snap, add)
        var root = external_call["gtk_snapshot_free_to_node", Int](snap)
        if root == 0:
            return (0, 0.0, 0.0, 0.0)
        self.put_rect(0, 0, w, h)
        var t = external_call["gsk_renderer_render_texture", Int](renderer, root, self.at(4))
        external_call["gsk_render_node_unref", NoneType](root)
        self.layer_textures += 1
        return (t, tk, nx, ny)

    def mend_texture(mut self, old: Int, tk: Float64, ox: Float64, oy: Float64, node: Int, box: List[Float64]) -> Int:
        """A layer's texture (scale tk, top-left ox, oy) after ops inside `box` (the layer's units) were taken out: the old
        pixels outside the box (whole pixels, copied 1:1) and the layer's new node drawn inside it, clipped there, so
        the rest isn't filled again (D-1220). Same size and place. 0 when the box covers most of it (render it whole)."""
        var renderer = external_call["gtk_native_get_renderer", Int](self.window)
        if renderer == 0 or old == 0 or node == 0:
            return 0
        var tw = Float64(Int(external_call["gdk_texture_get_width", c_int](old)))
        var th = Float64(Int(external_call["gdk_texture_get_height", c_int](old)))
        var x0 = max(Float64(Int((box[0] - ox) * tk)) - 3, 0.0)  # (whole pixels, a little wider for the edge's AA)
        var y0 = max(Float64(Int((box[1] - oy) * tk)) - 3, 0.0)
        var x1 = min(Float64(Int((box[2] - ox) * tk + 0.999)) + 3, tw)
        var y1 = min(Float64(Int((box[3] - oy) * tk + 0.999)) + 3, th)
        if x1 <= x0 or y1 <= y0:  # (it drew outside the texture: nothing to mend)
            _ = external_call["g_object_ref", Int](old)
            return old
        if (x1 - x0) * (y1 - y0) > 0.5 * tw * th:
            return 0
        var snap = external_call["gtk_snapshot_new", Int]()
        var keep: List[Float64] = [0, 0, tw, y0, 0, y1, tw, th - y1, 0, y0, x0, y1 - y0, x1, y0, tw - x1, y1 - y0]  # (around the box)
        for k in range(4):
            if keep[4 * k + 2] <= 0 or keep[4 * k + 3] <= 0:
                continue
            self.put_rect(keep[4 * k], keep[4 * k + 1], keep[4 * k + 2], keep[4 * k + 3])
            external_call["gtk_snapshot_push_clip", NoneType](snap, self.at(4))
            self.put_rect(0, 0, tw, th)
            external_call["gtk_snapshot_append_texture", NoneType](snap, old, self.at(4))
            external_call["gtk_snapshot_pop", NoneType](snap)
        self.put_rect(x0, y0, x1 - x0, y1 - y0)
        external_call["gtk_snapshot_push_clip", NoneType](snap, self.at(4))
        external_call["gtk_snapshot_save", NoneType](snap)
        external_call["gtk_snapshot_scale", NoneType](snap, Float32(tk), Float32(tk))
        self.scratch[26] = Float32(-ox)
        self.scratch[27] = Float32(-oy)
        external_call["gtk_snapshot_translate", NoneType](snap, self.at(26))
        external_call["gtk_snapshot_append_node", NoneType](snap, node)
        external_call["gtk_snapshot_restore", NoneType](snap)
        external_call["gtk_snapshot_pop", NoneType](snap)
        var root = external_call["gtk_snapshot_free_to_node", Int](snap)
        if root == 0:
            return 0
        self.put_rect(0, 0, tw, th)
        var t = external_call["gsk_renderer_render_texture", Int](renderer, root, self.at(4))
        external_call["gsk_render_node_unref", NoneType](root)
        self.layer_textures += 1
        return t

    def count_built(mut self, key: String, appended: Bool):
        """One more build (or append, D-1219) of a layer with this key (framebench's per-layer counts)."""
        for k in range(len(self.built_keys)):
            if self.built_keys[k] == key:
                if appended:
                    self.appended_counts[k] += 1
                else:
                    self.built_counts[k] += 1
                return
        self.built_keys.append(key)
        self.built_counts.append(0 if appended else 1)
        self.appended_counts.append(1 if appended else 0)
        self.trimmed_counts.append(0)

    def built_report(self, appended: Bool, trimmed: Bool = False) -> String:
        """key:count,key:count (- when no layer was built)."""
        var out = String("")
        for k in range(len(self.built_keys)):
            var n = self.trimmed_counts[k] if trimmed else (self.appended_counts[k] if appended else self.built_counts[k])
            out += ("," if out != "" else "") + (self.built_keys[k] if self.built_keys[k] != "" else String("_")) + ":" + String(n)
        return out if out != "" else String("-")

    def release_canvases(mut self, staying: List[Bool]):
        """The render nodes of the canvases that go (all of them when `staying` is empty)."""
        for k in range(len(self.canvases)):
            if k < len(staying) and staying[k]:
                continue
            self.drop_ahead(k)
            for n in self.canvases[k].layer_nodes:
                if n != 0:
                    external_call["gsk_render_node_unref", NoneType](n)
            self.canvases[k].layer_nodes = List[Int]()
            for t in self.canvases[k].layer_tex:
                if t != 0:
                    external_call["g_object_unref", NoneType](t)
            self.canvases[k].layer_tex = List[Int]()
            self.canvases[k].layer_tex_k = List[Float64]()
            self.canvases[k].layer_tex_x = List[Float64]()
            self.canvases[k].layer_tex_y = List[Float64]()
            self.canvases[k].layer_tex_w = List[Float64]()
            self.canvases[k].layer_tex_h = List[Float64]()

    def replay(mut self, ci: Int, var sc: Scene, wpx: Int, hpx: Int):
        """The display list onto canvas ci's picture: each layer becomes a render node, and a layer that came again
        unchanged keeps last frame's node (no new nodes, and GTK's renderer sees the same node: nothing to redraw)."""
        var t_replay = perf_counter_ns()
        self.new_layouts = 0
        self.new_layout_ns = 0
        var nodes = List[Int]()
        var kept = List[Bool]()
        var added = List[Int]()  # a layer that only gained ops (Scene.appends): those ops' node, else 0 (D-1219)
        var cuts = List[List[Float64]]()  # a layer that only lost ops (Scene.removes): the box they were in, else empty (D-1220)
        for i in range(sc.layers()):
            var node = 0
            kept.append(False)
            added.append(0)
            cuts.append(List[Float64]())
            var had = i < len(self.canvases[ci].layer_nodes) and i < self.canvases[ci].prev.layers()
            if had and sc.same_layer(i, self.canvases[ci].prev, i):
                kept[i] = True
                node = self.canvases[ci].layer_nodes[i]
                if node != 0:
                    _ = external_call["gsk_render_node_ref", Int](node)
                self.nodes_reused += 1
            else:
                var shared = sc.appends(i, self.canvases[ci].prev, i) if had and self.canvases[ci].layer_nodes[i] != 0 else -1
                if shared >= 0:  # (the kept node and the new ops' node side by side: nothing drawn before is built again)
                    var r = sc.layer_range(i)
                    added[i] = self.build_ops(sc, r[0] + shared, r[1])
                    node = self.canvases[ci].layer_nodes[i]
                    if added[i] != 0:
                        node = joined(node, added[i])
                    else:  # (the new ops draw nothing: the same picture)
                        _ = external_call["gsk_render_node_ref", Int](node)
                    self.count_built(sc.layer_keys[i], True)
                else:
                    var gone = sc.removed_ops(i, self.canvases[ci].prev, i) if had and self.canvases[ci].layer_nodes[i] != 0 else List[Int]()
                    var trimmed = trimmed_node(self.canvases[ci].layer_nodes[i], self.canvases[ci].prev, i, gone) if len(gone) > 0 else -1
                    if trimmed >= 0:  # (ops only taken out: the kept nodes, none built again, D-1707)
                        node = trimmed
                        self.count_trimmed(sc.layer_keys[i])
                    else:
                        node = self.build_layer(sc, i)
                        self.count_built(sc.layer_keys[i], False)
                    if len(gone) > 0 and i < len(self.canvases[ci].layer_tex) and self.canvases[ci].layer_tex[i] != 0:  # (worth asking only with pixels to mend)
                        cuts[i] = sc.removed_box(self.canvases[ci].prev, i, gone)
                self.nodes_built += 1
                if sc.layer_keys[i] == "cells":
                    self.cells_built += 1
            nodes.append(node)
        var tex = List[Int]()
        var tex_k = List[Float64]()
        var tex_x = List[Float64]()
        var tex_y = List[Float64]()
        var tex_w = List[Float64]()
        var tex_h = List[Float64]()
        for i in range(len(nodes)):  # a moved layer's texture: kept with its node unless the zoom drifted (D-1216)
            var t = 0
            var tk = 0.0
            var bx = 0.0
            var by = 0.0
            var bw = 0.0
            var bh = 0.0
            ref cv = self.canvases[ci]
            var cut = len(cuts[i]) == 4
            if (kept[i] or added[i] != 0 or cut) and i < len(cv.layer_tex) and cv.layer_tex[i] != 0:
                # (against the scale a texture made now would have: past the 4096 px cap that stays put however far
                # the zoom goes, so the texture is kept rather than made again, the same size, every frame)
                var want = tex_scale(sc.layer_tk[i], cv.layer_tex_w[i], cv.layer_tex_h[i])
                var ratio = want / cv.layer_tex_k[i]
                if ratio >= 0.75 and ratio <= 1.34:
                    t = cv.layer_tex[i]
                    tk = cv.layer_tex_k[i]
                    bx = cv.layer_tex_x[i]
                    by = cv.layer_tex_y[i]
                    bw = cv.layer_tex_w[i]
                    bh = cv.layer_tex_h[i]
                    cv.layer_tex[i] = 0  # (handed over)
            if t != 0 and added[i] != 0:  # (it grew: the new ops drawn onto a copy of the pixels, D-1219)
                var grown = self.append_texture(t, tk, bx, by, added[i])
                external_call["g_object_unref", NoneType](t)
                t = grown[0]
                if t != 0:
                    tk = grown[1]
                    bx = grown[2]
                    by = grown[3]
                    var nb = self.bounds(nodes[i])
                    bw = nb[2]
                    bh = nb[3]
            if t != 0 and cut:  # (it lost ops: only the box they were in drawn again, D-1220)
                var near = nodes_near(nodes[i], cuts[i], 4.0 / tk)  # (D-1707: only what can touch the box is drawn there)
                var mended = self.mend_texture(t, tk, bx, by, near if near != 0 else nodes[i], cuts[i])
                if near != 0:
                    external_call["gsk_render_node_unref", NoneType](near)
                external_call["g_object_unref", NoneType](t)
                t = mended
            if t == 0 and sc.moved(i) and nodes[i] != 0 and (kept[i] or added[i] != 0 or cut):  # (a layer that changes every frame, the wet stroke, stays nodes)
                var made = self.layer_texture(nodes[i], sc.layer_tk[i])
                t = made[0]
                tk = made[1]
                bx = made[2]
                by = made[3]
                var nb = self.bounds(nodes[i])
                bw = nb[2]
                bh = nb[3]
            if added[i] != 0:
                external_call["gsk_render_node_unref", NoneType](added[i])
            tex.append(t)
            tex_k.append(tk)
            tex_x.append(bx)
            tex_y.append(by)
            tex_w.append(bw)
            tex_h.append(bh)
        for t in self.canvases[ci].layer_tex:
            if t != 0:
                external_call["g_object_unref", NoneType](t)
        var snap = external_call["gtk_snapshot_new", Int]()
        for i in range(len(nodes)):
            var n = nodes[i]
            if n == 0:
                continue
            if sc.moved(i) and tex[i] != 0:  # (a pan or a zoom: the layer's pixels, moved and scaled; nothing rebuilt or re-filled)
                var k = sc.layer_tk[i]
                external_call["gtk_snapshot_save", NoneType](snap)
                self.scratch[26] = Float32(sc.layer_tx[i] + tex_x[i] * k)
                self.scratch[27] = Float32(sc.layer_ty[i] + tex_y[i] * k)
                external_call["gtk_snapshot_translate", NoneType](snap, self.at(26))
                external_call["gtk_snapshot_scale", NoneType](snap, Float32(k / tex_k[i]), Float32(k / tex_k[i]))
                self.put_rect(0, 0, Float64(Int(external_call["gdk_texture_get_width", c_int](tex[i]))), Float64(Int(external_call["gdk_texture_get_height", c_int](tex[i]))))
                external_call["gtk_snapshot_append_texture", NoneType](snap, tex[i], self.at(4))
                external_call["gtk_snapshot_restore", NoneType](snap)
            elif sc.moved(i):  # (no texture: the kept node, moved and scaled by the renderer)
                external_call["gtk_snapshot_save", NoneType](snap)
                self.scratch[26] = Float32(sc.layer_tx[i])
                self.scratch[27] = Float32(sc.layer_ty[i])
                external_call["gtk_snapshot_translate", NoneType](snap, self.at(26))
                external_call["gtk_snapshot_scale", NoneType](snap, Float32(sc.layer_tk[i]), Float32(sc.layer_tk[i]))
                external_call["gtk_snapshot_append_node", NoneType](snap, n)
                external_call["gtk_snapshot_restore", NoneType](snap)
            else:
                external_call["gtk_snapshot_append_node", NoneType](snap, n)
        self.canvases[ci].layer_tex = tex^
        self.canvases[ci].layer_tex_k = tex_k^
        self.canvases[ci].layer_tex_x = tex_x^
        self.canvases[ci].layer_tex_y = tex_y^
        self.canvases[ci].layer_tex_w = tex_w^
        self.canvases[ci].layer_tex_h = tex_h^
        self.scratch[24] = Float32(wpx)
        self.scratch[25] = Float32(hpx)
        var paintable = external_call["gtk_snapshot_free_to_paintable", Int](snap, self.at(24))
        if paintable != 0:
            external_call["gtk_picture_set_paintable", NoneType](self.canvases[ci].widget, paintable)
            external_call["g_object_unref", NoneType](paintable)
        for n in self.canvases[ci].layer_nodes:
            if n != 0:
                external_call["gsk_render_node_unref", NoneType](n)
        self.canvases[ci].layer_nodes = nodes^
        swap(self.canvases[ci].spare, self.canvases[ci].prev)  # (the old list's memory becomes next frame's)
        if self.rt.trace:
            print("TRACE: replay " + String(sc.ops()) + " ops, " + String(self.new_layouts) + " new layouts in " + ms(self.new_layout_ns) + " ms, all "
                  + ms(Int(perf_counter_ns()) - Int(t_replay)) + " ms")
        self.canvases[ci].prev = sc^

    def copy_if_asked(mut self):
        """A Clipboard view whose version moved on: its text goes on the system clipboard."""
        for ref n in self.rt.shown.nodes:
            if n.kind == CLIPBOARD and n.value > 0 and n.value != self.clip_version:
                self.clip_version = n.value
                var t = n.text
                var display = external_call["gdk_display_get_default", Int]()
                external_call["gdk_clipboard_set_text", NoneType](external_call["gdk_display_get_clipboard", Int](display), t.as_c_string_span())
                self.clip_text = t

    def open_if_asked(mut self):
        """A WebFrame whose version moved on: its page opens in the browser (xdg-open, or the command in $MOJOUI_OPENER)."""
        for ref n in self.rt.shown.nodes:
            if n.kind == EMBED and n.value > 0 and n.value != self.embed_version:
                self.embed_version = n.value
                open_url(n.hint if n.hint != "" else n.text)

    def canvases_drawn(self) -> Bool:
        """Whether every canvas shows its current version at its current size."""
        if self.has_pending or self.full_waits:
            return False  # (a partial or full rebuild waiting: self.canvases may still hold the old screen's node numbers; review 9 of goal 101)
        for ref c in self.canvases:
            if c.node < 0 or c.node >= len(self.rt.shown.nodes):
                return False
            var w = Int(external_call["gtk_widget_get_width", c_int](c.widget))
            var h = Int(external_call["gtk_widget_get_height", c_int](c.widget))
            if c.drawn != self.rt.shown.nodes[c.node].value or c.wpx == 0 or c.wpx != Int(Float64(w) * c.scale + 0.5) or c.hpx != Int(Float64(h) * c.scale + 0.5):
                return False
        return True

    def trace_diff(self, what: String, t0: Int, d: Diff):
        """MOJOUI_TRACE: one line per change the app made (its kind and how long the app took)."""
        if self.rt.trace:
            print("TRACE: " + what + " " + ms(perf_counter_ns() - t0) + " nodes " + String(len(self.rt.shown.nodes))
                  + (" REBUILD" if d.rebuild else " patches " + String(len(d.patches))))

    def link_request(mut self, line: String, self_addr: Int) -> String:
        """One agent-link request (docs/agent.md; the protocol web.py's link speaks): the answer, one JSON line. Events go
        through the same paths a person's do; a set goes through the runtime's checks and the page's declared fields."""
        try:
            var j = Json.parse(line)
            var op = j.text(j.get(0, "op"))
            if op == "view":
                var busy_now = busy() or self.has_pending or len(webviews_at(self.webviews)[].inbox) > 0
                return ('{"ok":true,"title":' + json_string(self.rt.app.title()) + ',"design":' + json_string(self.rt.app.theme().id)
                        + ',"nodes":' + view_to_json(self.rt.shown.for_agent()) + ',"widgets":' + facts_json(self.webviews)
                        + ',"busy":' + ("true" if busy_now else "false") + "}")
            if op == "regions":  # (where each region and card is in the window, in pixels: mojoui.regions; a recorder frames them)
                return '{"ok":true,"regions":' + regions_json(self) + "}"
            if op == "bounds":  # (where the view tagged `tag`, or node `node` of `view`, is in the window, in pixels: x, y, w, h; w = 0 when it isn't shown)
                var want = j.text(j.get(0, "tag"))
                var at = j.number(j.get(0, "node"), -1)
                for i in range(len(self.rt.shown.nodes)):
                    if (i == at or (at < 0 and self.rt.shown.nodes[i].name == want)) and i < len(self.widgets) and self.widgets[i] != 0:
                        var b = widget_rect(self, self.widgets[i])
                        return ('{"ok":true,"x":' + String(Int(b[0] + 0.5)) + ',"y":' + String(Int(b[1] + 0.5)) + ',"w":' + String(Int(b[2] + 0.5))
                                + ',"h":' + String(Int(b[3] + 0.5)) + "}")
                return link_error("nothing tagged " + want + " on the screen")
            if (op == "event" or op == "gesture" or op == "key" or op == "set") and self.rt.shown.person_dialog():
                return link_error("a dialog only a person can answer is open")
            if op == "set":
                var tag = j.text(j.get(0, "tag"))
                var id = j.number(j.get(0, "id"))
                if not self.rt.set_widget(tag, id, j.text(j.get(0, "field")), j.text(j.get(0, "value"))):
                    return link_error("no widget " + tag + "#" + String(id) + " on the screen, a field that isn't a word, or a value that isn't JSON")
                self.send_commands(self_addr)
                return '{"ok":true}'
            var node = j.number(j.get(0, "node"), -1)
            if node < 0 or node >= len(self.rt.shown.nodes):
                return link_error("no node " + String(node) + " on the screen")
            if self.rt.shown.person_only(node):
                return link_error("only a person can do that")
            if busy() or self.has_pending:
                return link_error("the screen is being rebuilt: ask again")
            if op == "describe":
                ref n = self.rt.shown.nodes[node]
                var text = self.rt.app.describe(n.style, j.number(j.get(0, "first")), j.number(j.get(0, "count"))) if n.kind == CANVAS else String("")
                return '{"ok":true,"text":' + json_string(text) + "}"
            if op == "rows":
                ref n = self.rt.shown.nodes[node]
                var out = String('{"ok":true,"rows":[')
                if n.kind == LAZYLIST:
                    var first = max(j.number(j.get(0, "first")), 0)
                    var last = min(first + j.number(j.get(0, "count"), 50), n.value)
                    for r in range(first, last):
                        if r > first:
                            out += ","
                        out += json_string(self.rt.app.row(n.msg2, r))
                return out + "]}"
            var d: Diff
            if op == "event":
                var e = control_event(self.rt.shown, node, j.number(j.get(0, "second")) != 0, j.text(j.get(0, "text")), j.number(j.get(0, "number")))
                if e.message == 0:
                    return link_error("that control doesn't listen")
                d = self.rt.dispatch(e)
            elif op == "gesture":
                d = self.rt.gesture(node, j.number(j.get(0, "kind"), TAP), j.real(j.get(0, "x")), j.real(j.get(0, "y")), j.real(j.get(0, "dx")),
                                    j.real(j.get(0, "dy")), j.real(j.get(0, "zoom"), 1.0))
            elif op == "key":
                d = self.rt.key(node, j.text(j.get(0, "name")), j.number(j.get(0, "modifiers")))
            else:
                return link_error("no op " + op)
            self.apply(d, self_addr)
            return '{"ok":true}'
        except e:
            return link_error("not a request: " + String(e))

    def flush_wakes_soon(mut self, self_addr: Int):
        """If an FX wake landed mid-rebuild, drain it at idle priority after the rebuild finishes (D-323)."""
        if self.fx_woken and not self.fx_retry_armed:
            self.fx_retry_armed = True
            _ = external_call["g_idle_add_full", c_uint](c_int(G_PRIORITY_DEFAULT_IDLE), on_fx_retry[Self.A], self_addr, Int(0))

    def fx_now(mut self, self_addr: Int) -> Bool:
        """Polls due HTTP/SSE effects immediately; False while busy or rebuilding."""
        if busy() or self.has_pending:
            self.fx_woken = True
            return False
        self.fx_woken = False
        if self.fx_source != 0:
            _ = external_call["g_source_remove", c_int](c_uint(self.fx_source))
            self.fx_source = 0
        var t0 = perf_counter_ns()
        var d = self.rt.poll(Int(external_call["g_get_monotonic_time", Int64]()))
        if len(d.patches) > 0 or d.rebuild:
            self.trace_diff("event effects", t0, d)
        self.apply(d, self_addr)
        return True

    def jobs_now(mut self, self_addr: Int) -> Bool:
        """App.jobs_message to update(), and the screen patched; False while a rebuild is under way."""
        if busy() or self.has_pending:
            return False
        var d = self.rt.dispatch(Event(self.rt.app.jobs_message(), String(""), 0))
        self.apply(d, self_addr)
        return True

    def input_lines_now(mut self, self_addr: Int) -> Bool:
        """App.input_lines: every whole line read from stdin so far goes to update(), then the end once stdin closed.
        False when the screen is being rebuilt (they wait for the next idle turn)."""
        var message = self.rt.app.input_lines()
        while True:
            if busy() or self.has_pending:
                return False
            var line = next_line(self.input_buf)
            if line[0] == LINE_NONE:
                break
            if line[0] == LINE_BAD:
                continue
            var d = self.rt.dispatch(Event(message, line[1], 0))
            self.apply(d, self_addr)
        if self.input_ended:
            self.input_ended = False
            var d = self.rt.dispatch(Event(message, String(""), -1))
            self.apply(d, self_addr)
        return True

    def ask(mut self, a: SystemAsk, self_addr: Int):
        """(goal 82) A system ask (mojoui.systemask) with GTK's own dialogs: GtkFileDialog (pick, save), GtkPrintDialog printing
        the PDF file (print), GtkFileLauncher showing the file in the file manager (share: Linux has no share sheet), full
        screen. Prints `ASK: <kind> <title>`; MOJOUI_ASK_DRY=1 opens nothing (the test step answer: answers)."""
        print("ASK: " + a.line(), flush=True)
        if a.msg != 0:
            self.ask_msg = a.msg
        if a.kind == ASK_FULLSCREEN:
            if a.accept == "1":
                external_call["gtk_window_fullscreen", NoneType](self.window)
            else:
                external_call["gtk_window_unfullscreen", NoneType](self.window)
            return
        if a.kind == ASK_LOCATE:  # (goal 89: no desktop location service here, GeoClue is out of scope: the app hears why;
            # MOJOUI_TEST_LOCATION is answered by the Runtime before an ask reaches a host)
            self.answer_soon(a.msg, "no location service on this desktop (MOJOUI_TEST_LOCATION=lat,lon gives one)", self_addr)
            return
        if a.kind == ASK_COPY:  # (goal 92: the display's clipboard)
            var display = external_call["gdk_display_get_default", Int]()
            var t = a.title
            external_call["gdk_clipboard_set_text", NoneType](external_call["gdk_display_get_clipboard", Int](display), t.as_c_string_span())
            _ = t
            self.clip_text = a.title
            self.answer_soon(a.msg, "copied", self_addr)
            return
        if a.kind == ASK_NOTIFY or a.kind == ASK_UNNOTIFY:  # (goal 92: reminders are kept by a phone; a desktop window says so)
            self.answer_soon(a.msg, "not kept on this desktop: the phone app schedules reminders", self_addr)
            return
        if a.kind == ASK_OPEN_URL:  # (goal 92: GtkUriLauncher, the desktop's own opener; a geo: link opens OpenStreetMap)
            var link = maps_link(a.title, False)
            if getenv("MOJOUI_ASK_DRY") == "1" or getenv("MOJOUI_TEST") != "":  # (a check never opens the owner's browser)
                print("OPEN_URL: dry " + link, flush=True)
                self.answer_soon(a.msg, "opened (dry run)", self_addr)
                return
            var launcher = external_call["gtk_uri_launcher_new", Int](link.as_c_string_span())
            external_call["gtk_uri_launcher_launch", NoneType](launcher, self.window, 0, 0, 0)
            external_call["g_object_unref", NoneType](launcher)
            _ = link
            print("OPEN_URL: asked " + link, flush=True)
            self.answer_soon(a.msg, "opened", self_addr)
            return
        if getenv("MOJOUI_ASK_DRY") == "1":
            return
        if a.kind == ASK_PICK or a.kind == ASK_SAVE:
            self.picker_node = -1
            self.picker_msg = a.msg
            var dialog = external_call["gtk_file_dialog_new", Int]()
            var title = a.title
            external_call["gtk_file_dialog_set_title", NoneType](dialog, title.as_c_string_span())
            if a.kind == ASK_PICK:
                accept_filter(dialog, a.accept, "Files it opens")
                external_call["gtk_file_dialog_open", NoneType](dialog, self.window, 0, on_file_picked[Self.A], self_addr)
            else:
                var suggested = a.path
                if suggested != "":
                    external_call["gtk_file_dialog_set_initial_name", NoneType](dialog, suggested.as_c_string_span())
                external_call["gtk_file_dialog_save", NoneType](dialog, self.window, 0, on_file_saved[Self.A], self_addr)
            return
        if a.kind == ASK_PRINT:
            self.print_msg = a.msg
            var pd = external_call["gtk_print_dialog_new", Int]()
            var title = a.title
            external_call["gtk_print_dialog_set_title", NoneType](pd, title.as_c_string_span())
            var path = a.path
            var file = external_call["g_file_new_for_path", Int](path.as_c_string_span())
            external_call["gtk_print_dialog_print_file", NoneType](pd, self.window, 0, file, 0, on_printed[Self.A], self_addr)
            external_call["g_object_unref", NoneType](file)
            return
        if a.kind == ASK_SHARE:
            var path = a.path
            var file = external_call["g_file_new_for_path", Int](path.as_c_string_span())
            var launcher = external_call["gtk_file_launcher_new", Int](file)
            external_call["gtk_file_launcher_open_containing_folder", NoneType](launcher, self.window, 0, 0, 0)
            external_call["g_object_unref", NoneType](file)
            self.answer_soon(a.msg, "shown", self_addr)

    def answer_soon(mut self, msg: Int, text: String, self_addr: Int):
        """(goal 92) An answer known at once, given on the next idle turn (on_idle_answers), never inside the ask: asks run before
        apply() applies the change that made them, so an answer now came in under it."""
        if msg == 0:
            return
        self.soon_msgs.append(msg)
        self.soon_texts.append(text)
        if len(self.soon_msgs) == 1:
            _ = external_call["g_idle_add_full", c_uint](c_int(200), on_idle_answers[Self.A], self_addr, Int(0))  # G_PRIORITY_DEFAULT_IDLE: after a waiting rebuild

    def answer(mut self, msg: Int, text: String, self_addr: Int):
        """A message with a path from outside the widgets (a file dialog's answer, a dropped file): to update() now, or,
        while a rebuild is pending, held and sent once it's up (drain_held), in order."""
        if msg == 0:
            return
        if busy() or self.has_pending or len(held_input()[]) > 0:
            hold(held_input()[], Held(HELD_MESSAGE, -1, text, msg))
            return
        var d = self.rt.dispatch(Event(msg, text, 0))
        self.apply(d, self_addr)

    def drain_held(mut self, self_addr: Int):
        """The input held while a rebuild waited, in the order it came, until one of them asks for another rebuild (which
        sends the rest). A field's words that the app has already change nothing (D-1321)."""
        var queue = held_input()
        while len(queue[]) > 0 and not busy() and not self.has_pending:
            var h = queue[].pop(0)
            if h.what == HELD_MESSAGE:
                var d = self.rt.dispatch(Event(h.number, h.text, 0))
                self.apply(d, self_addr)
                continue
            if h.what == HELD_SHORTCUT:
                _ = self.shortcut(h.text, self_addr)
                continue
            var node = self.id_node[h.id] if 0 <= h.id < len(self.id_node) else -1
            if node < 0 or node >= len(self.rt.shown.nodes):
                continue
            if h.what == HELD_SEND:
                self.send(node, h.second, h.text, h.number, self_addr)
            elif h.what == HELD_OPTION:
                self.send_option(node, h.number, self_addr)
            elif h.what == HELD_FIELD:
                self.held_words(node, h.text, self_addr)
            elif h.what == HELD_GESTURE:
                var ci = self.canvas_at(node)
                if ci >= 0:
                    self.canvases[ci].pressure = h.pressure
                    self.canvas_send(ci, h.kind, h.x, h.y, h.dx, h.dy, h.zoom, self_addr)
            elif h.what == HELD_KEY:
                var kci = self.canvas_at(node)
                var kstyle = self.rt.shown.nodes[node].style
                self.canvas_key(kci, h.text, h.number, self_addr)
                if h.second and 0 <= kci < len(self.canvases) and self.rt.app.takes_paste(kstyle):  # (Ctrl+V held in a full rebuild's wait: its paste now, D-8906)
                    self.read_paste(kci, kstyle, self_addr)
            elif h.what == HELD_WORDS:
                self.canvas_words(self.canvas_at(node), h.kind, h.text, self_addr, h.x, h.y, h.dx, h.dy, h.zoom)
            elif h.what == HELD_CANCEL:
                self.cancel_field(node, h.text, self_addr)
            elif h.what == HELD_CLICK:
                button_clicked[Self.A](self_addr, node)
            elif h.what == HELD_BOARD:
                self.board_send(node, h.kind, h.dx, h.dy, self_addr)
            elif h.what == HELD_LINK:
                link_clicked[Self.A](self_addr, node, h.number)

    def held_words(mut self, node: Int, text: String, self_addr: Int):
        """A field's (or text area's) words typed while a rebuild waited: shown again if the rebuild put the app's back,
        and its on_change, unless the app has them already."""
        var kind = self.rt.shown.nodes[node].kind
        if (kind != FIELD and kind != TEXTAREA) or self.rt.shown.nodes[node].text == text or self.widgets[node] == 0:
            return
        set_busy(True)  # (its own signals aren't a person's)
        if kind == FIELD:
            if c_str(external_call["gtk_editable_get_text", Int](self.widgets[node])) != text:
                var t = text
                external_call["gtk_editable_set_text", NoneType](self.widgets[node], t.as_c_string_span())
        else:
            var buffer = external_call["gtk_text_view_get_buffer", Int](self.widgets[node])
            if buffer_text(buffer) != text:
                var t = text
                external_call["gtk_text_buffer_set_text", NoneType](buffer, t.as_c_string_span(), c_int(-1))
        set_busy(False)
        self.send(node, False, text, 0, self_addr)

    def shortcut(mut self, name: String, self_addr: Int) -> Bool:
        """The menu item declaring this shortcut fires; False: none does."""
        for i in range(len(self.rt.shown.nodes)):
            ref n = self.rt.shown.nodes[i]
            if n.kind == ITEM and len(n.options) > 0 and n.options[0] == name and n.value & DISABLED == 0 and n.msg != 0:
                if busy():
                    hold(held_input()[], Held(HELD_SHORTCUT, -1, name))
                else:
                    self.send(i, False, "", 0, self_addr)
                return True
        return False

    def send(mut self, node: Int, second: Bool, text: String, number: Int, self_addr: Int):
        """A widget changed: build the event, run update(), patch the widgets. While a rebuild waits (node: the widget's,
        as the old screen numbers it) it's held and sent after."""
        if writing():
            return
        if busy():
            hold(held_input()[], Held(HELD_SEND, self.id_of(node), text, number, second), 0 <= node < len(self.kinds) and self.kinds[node] == SLIDER)
            return
        if node < 0 or node >= len(self.rt.shown.nodes):
            return
        ref n = self.rt.shown.nodes[node]
        var message = n.msg2 if second else n.msg
        if message == 0:
            return
        self.focus = node if n.kind == FIELD else -1
        var typed = n.kind == FIELD or n.kind == TEXTAREA
        var t0 = perf_counter_ns()
        var d = self.rt.dispatch(Event(message, text, number))
        self.trace_diff("event " + String(message), t0, d)
        if typed:  # (controlled input: if the app's value isn't what was typed, the field shows the app's)
            self.echo_node = node
            self.echo_text = text
        self.apply(d, self_addr)


def on_drop[A: App](target: Int, value: Int, x: Float64, y: Float64, host_addr: Int) abi("C") -> c_int:
    """A string let go over a DropTarget: its on_drop, with event.text = the string."""
    var node = get_node(target)
    if node < 0 or writing():
        return 0
    var text = c_str(external_call["g_value_get_string", Int](value))
    host_at[A](host_addr)[].send(node, False, text, 0, host_addr)
    return 1


def on_drop_files[A: App](target: Int, value: Int, x: Float64, y: Float64, host_addr: Int) abi("C") -> c_int:
    """Files let go over a DropTarget with on_file (a GdkFileList): its on_file once per file, event.text = its path."""
    var node = get_node(target)
    if node < 0 or writing():
        return 0
    var files = external_call["g_value_get_boxed", Int](value)
    if files == 0:
        return 0
    var list = external_call["gdk_file_list_get_files", Int](files)  # (a GSList of GFile: the list is ours, the files aren't)
    var paths = List[String]()
    var at = list
    while at != 0:
        var file = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at)[]
        var raw = external_call["g_file_get_path", Int](file)
        if raw != 0:  # (a file with no local path, e.g. on a phone over MTP: skipped)
            paths.append(c_str(raw))
            external_call["g_free", NoneType](raw)
        at = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at + 8)[]
    external_call["g_slist_free", NoneType](list)
    var host = host_at[A](host_addr)
    var now = host[].shown_at(node)
    if now < 0 or host[].rt.shown.nodes[now].kind != DROP or host[].rt.shown.nodes[now].msg2 == 0:
        return 0
    var msg = host[].rt.shown.nodes[now].msg2  # (by message, not node: the first file's screen may renumber the nodes)
    for p in paths:
        host[].answer(msg, p, host_addr)
    return 1 if len(paths) > 0 else 0


def open_url(url: String):
    """A page in the browser: xdg-open, or the command in $MOJOUI_OPENER (checks read what it was given)."""
    if not is_web_url(url):  # (http and https only, D-576)
        print("mojoui: refused to open " + String(url.split(":")[0]) + ": (not an http or https URL)")
        return
    var opener = getenv("MOJOUI_OPENER")
    if opener == "":
        opener = "xdg-open"
    var u = url
    var quoted = external_call["g_shell_quote", Int](u.as_c_string_span())
    var cmd = opener + " " + c_str(quoted)
    external_call["g_free", NoneType](quoted)
    if external_call["g_spawn_command_line_async", c_int](cmd.as_c_string_span(), Int(0)) == 0:
        print("mojoui: could not run " + cmd)


def on_activate_link[A: App](label: Int, uri: Int, host_addr: Int) abi("C") -> c_int:
    """A Paragraph's link tapped (GTK's activate-link: uri = the run's index, set by pango_markup): its on_link with
    event.number = the run and event.text = its href from the screen; with no on_link, the href opens in the browser."""
    if writing():
        return 1
    var index = 0
    for c in c_str(uri).as_bytes():
        if c < 48 or c > 57:
            return 1
        index = index * 10 + Int(c - 48)
    if busy():
        hold(held_input()[], Held(HELD_LINK, id_data(label), number=index))
        return 1
    link_clicked[A](host_addr, get_node(label), index)
    return 1


def link_clicked[A: App](host_addr: Int, node: Int, index: Int):
    var host = host_at[A](host_addr)
    if node < 0 or node >= len(host[].rt.shown.nodes):
        return
    var href = link_href(host[].rt.shown.nodes[node], index)
    if href == "":
        return
    if host[].rt.shown.nodes[node].msg == 0:
        open_url(href)
        return
    host[].send(node, False, href, index, host_addr)


def is_webview(widget: Int) -> Bool:
    var key = String("mojoui-webview")
    return external_call["g_object_get_data", Int](widget, key.as_c_string_span()) != 0


def arm_webview_inbox[A: App](host_addr: Int):
    var host = host_at[A](host_addr)
    var wv = webviews_at(host[].webviews)
    if not wv[].armed:
        wv[].armed = True
        _ = external_call["g_idle_add", c_uint](on_webview_inbox[A], host_addr)


def on_webview_message[A: App](ucm: Int, value: Int, host_addr: Int) abi("C"):
    """A page's message (the "mojoui" script message handler): checked in gtk_webview.take_message; events and replies
    reach update() on the next idle turn (never inside WebKit's callback)."""
    var host = host_at[A](host_addr)
    if take_message(host[].webviews, ucm, value):
        arm_webview_inbox[A](host_addr)


def on_webview_ended[A: App](view: Int, reason: c_int, host_addr: Int) abi("C"):
    """A widget's web process ended (after gtk_webview.on_terminated): the error replies it left in the inbox for the
    commands that page never answered reach update() on the next idle turn (D-680)."""
    var host = host_at[A](host_addr)
    if len(webviews_at(host[].webviews)[].inbox) > 0:
        arm_webview_inbox[A](host_addr)


def on_webview_inbox[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    if host[].webview_inbox(host_addr):
        return 1  # (the screen is being rebuilt: again on the next idle turn)
    webviews_at(host[].webviews)[].armed = False
    return 0


def on_link_accept[A: App](fd: c_int, condition: c_uint, host_addr: Int) abi("C") -> c_int:
    """An agent host connects to the agent link (MOJOUI_AGENT_SOCKET): its requests are read on the main loop."""
    var c = accept_one(Int(fd))
    if c >= 0:
        var host = host_at[A](host_addr)
        host[].link_fds.append(c)
        host[].link_bufs.append(List[UInt8]())
        _ = external_call["g_unix_fd_add", c_uint](c_int(c), c_uint(1 | 8 | 16), on_link_read[A], host_addr)  # G_IO_IN | ERR | HUP
    return 1  # (keep listening)


def on_link_read[A: App](fd: c_int, condition: c_uint, host_addr: Int) abi("C") -> c_int:
    """Requests on an agent-link connection, one JSON line each, answered in order; a closed connection is dropped."""
    var host = host_at[A](host_addr)
    var k = -1
    for i in range(len(host[].link_fds)):
        if host[].link_fds[i] == Int(fd):
            k = i
    if k < 0:
        return 0
    var got = read_some(Int(fd), host[].link_bufs[k])
    if got == 0 or (got < 0 and (Int(condition) & (8 | 16)) != 0):
        close_fd(Int(fd))
        _ = host[].link_fds.pop(k)
        _ = host[].link_bufs.pop(k)
        return 0
    if got < 0:
        return 1
    while True:
        var line = next_line(host[].link_bufs[k])
        if line[0] == LINE_NONE:
            if len(host[].link_bufs[k]) > MAX_LINE:
                close_fd(Int(fd))
                _ = host[].link_fds.pop(k)
                _ = host[].link_bufs.pop(k)
                return 0
            return 1
        var answer = link_error("not UTF-8 JSON text") if line[0] == LINE_BAD else host[].link_request(line[1], host_addr)
        if not send_all(Int(fd), answer + "\n"):
            close_fd(Int(fd))
            _ = host[].link_fds.pop(k)
            _ = host[].link_bufs.pop(k)
            return 0


def on_input_read[A: App](fd: c_int, condition: c_uint, host_addr: Int) abi("C") -> c_int:
    """App.input_lines: stdin has bytes (or closed): read what's there, hand the whole lines to update()."""
    var host = host_at[A](host_addr)
    var buf = List[UInt8](length=65536, fill=0)
    var n = wk[Int]("read", fd, Int(buf.unsafe_ptr()), Int(65536))  # (looked up: the standard library declares read() its own way)
    for k in range(max(n, 0)):
        host[].input_buf.append(buf[k])
    _ = len(buf)
    var closed = n == 0 or (n < 0 and (Int(condition) & (8 | 16)) != 0)
    if closed:
        var tail = len(host[].input_buf)
        if tail > 0 and host[].input_buf[tail - 1] != 0x0A:
            host[].input_buf.append(0x0A)  # (a last line without its newline still counts)
        host[].input_ended = True
    if not host[].input_lines_now(host_addr) and not host[].input_armed:
        host[].input_armed = True
        _ = external_call["g_timeout_add", c_uint](c_uint(1), on_input_retry[A], host_addr)
    return 0 if closed else 1


def on_jobs_woken[A: App](fd: c_int, condition: c_uint, host_addr: Int) abi("C") -> c_int:
    """App.jobs_message: a background job ended (or raw C++ shim wrote wake_pipe): update() now, unless a rebuild is
    under way (then in a millisecond)."""
    _ = drain_wakes(Int(fd))
    var host = host_at[A](host_addr)
    if not host[].jobs_now(host_addr) and not host[].jobs_armed:
        host[].jobs_armed = True
        _ = external_call["g_timeout_add", c_uint](c_uint(1), on_jobs_retry[A], host_addr)
    return 1


def on_fx_woken[A: App](fd: c_int, condition: c_uint, host_addr: Int) abi("C") -> c_int:
    """Dedicated FX wake pipe (G_PRIORITY_DEFAULT_IDLE, D-323): HTTP replies and SSE chunks poll Runtime immediately
    while still yielding to GTK redraws (priority 120) so flooding streams never starve frames."""
    _ = drain_wakes(Int(fd))
    var host = host_at[A](host_addr)
    if not host[].fx_now(host_addr) and not host[].fx_retry_armed:
        host[].fx_retry_armed = True
        _ = external_call["g_idle_add_full", c_uint](c_int(G_PRIORITY_DEFAULT_IDLE), on_fx_retry[A], host_addr, Int(0))
    return 1


def on_fx_late[A: App](host_addr: Int) abi("C") -> c_int:
    """Replies yield to drawing (D-323), but not for ever: where every frame is slow (no graphics card) and something is always
    moving (a loading shimmer), the idle sources above never ran and a page waited for an answer it already had (D-12651)."""
    var host = host_at[A](host_addr)
    var overdue = host[].fx_source != 0 and Int(external_call["g_get_monotonic_time", Int64]()) > host[].fx_due + FX_LATE_MS * 1000 // 2
    if overdue or host[].rt.has_fx_ready():
        _ = host[].fx_now(host_addr)
    if len(host[].rt.inflight) > 0:
        return 1  # G_SOURCE_CONTINUE
    host[].fx_late = 0
    return 0


def on_fx_retry[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    host[].fx_retry_armed = False
    if host[].fx_woken:
        _ = host[].fx_now(host_addr)
    return 0


def host_rect_of[A: App](host_addr: Int, tag_addr: Int, tag_len: Int, out_addr: Int) abi("C") -> Int:
    """mojoui.geometry.rect_of: the view tagged `tag` on screen now, in the window's coordinates (4 float64s out)."""
    var host = host_at[A](host_addr)
    var bytes = List[UInt8](capacity=tag_len)
    var tp = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=tag_addr)
    for k in range(tag_len):
        bytes.append(tp[k])
    var tag = String(unsafe_from_utf8=bytes^)
    ref nodes = host[].rt.shown.nodes
    for i in range(len(nodes)):
        if nodes[i].name == tag and i < len(host[].widgets) and host[].widgets[i] != 0:
            var rect = List[Float32](length=4, fill=0)
            var ok = external_call["gtk_widget_compute_bounds", c_int](host[].widgets[i], host[].window, Int(rect.unsafe_ptr())) != 0
            var out = Pointer[Float64, MutUntrackedOrigin](unsafe_from_address=out_addr)
            for k in range(4):
                out[k] = Float64(rect[k])
            _ = len(rect)
            return 1 if ok else 0
    return 0


def on_jobs_retry[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    if host[].jobs_now(host_addr):
        host[].jobs_armed = False
        return 0
    return 1  # (still rebuilding: again in a millisecond)


def on_input_retry[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    if host[].input_lines_now(host_addr):
        host[].input_armed = False
        return 0
    return 1  # (still rebuilding: again in a millisecond)


def host_at[A: App](addr: Int) -> Pointer[GtkHost[A], MutUntrackedOrigin]:
    return Pointer[GtkHost[A], MutUntrackedOrigin](unsafe_from_address=addr)


# ---------- signal handlers (GTK calls these) ----------

def on_live_report[A: App](host_addr: Int) abi("C") -> c_int:
    report[A](host_addr)
    print("LIVE: reported", flush=True)
    return 1  # G_SOURCE_CONTINUE: again at the next signal


def on_effects[A: App](host_addr: Int) abi("C") -> c_int:
    """The runtime's effects are due: replies and ticks go to update(), the screen catches up, the next poll is armed."""
    var host = host_at[A](host_addr)
    host[].fx_source = 0
    if busy():  # (a rebuild is on its way: hand them over just after it)
        host[].fx_due = Int(external_call["g_get_monotonic_time", Int64]()) + 5000
        # (the default priority: a timer's tick may be among them, and an idle source can starve, D-12651)
        host[].fx_source = Int(external_call["g_timeout_add_full", c_uint](c_int(G_PRIORITY_DEFAULT), c_uint(5), on_effects[A], host_addr, Int(0)))
        return 0
    var t0 = perf_counter_ns()
    var d = host[].rt.poll(Int(external_call["g_get_monotonic_time", Int64]()))
    if len(d.patches) > 0 or d.rebuild:
        host[].trace_diff("event effects", t0, d)
    host[].apply(d, host_addr)  # (arms the next poll)
    return 0  # G_SOURCE_REMOVE: each poll arms its own


comptime REBUILD_PRIORITY = -100  # (G_PRIORITY_HIGH: before the next input event and the next frame, so little is ever held)


def on_loop_poll(fds: Int, n: c_uint, timeout: c_int) abi("C") -> c_int:
    """The main loop's wait (GLib's poll function): what's outside it is a turn (the hang monitor, goal 81 M5)."""
    var marks = app_data("mojoui-marks")
    loop_waits(marks)
    var r = external_call["g_poll", c_int](fds, n, timeout)
    loop_wakes(marks)
    return r


def on_idle_answers[A: App](host_addr: Int) abi("C") -> c_int:
    """(goal 92) The answers answer_soon kept, in order (each through answer(), which holds it while a rebuild still waits)."""
    var host = host_at[A](host_addr)
    var msgs = host[].soon_msgs.copy()
    var texts = host[].soon_texts.copy()
    host[].soon_msgs = List[Int]()
    host[].soon_texts = List[String]()
    for k in range(len(msgs)):
        host[].answer(msgs[k], texts[k], host_addr)
    return 0


def on_idle_partial[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    if host[].has_pending:  # (a full rebuild may have come first)
        mark_begin(host[].rt.marks, MARK_PART, len(host[].rt.shown.nodes))
        host[].update_part(host_addr)  # update_part() clears the busy flag (apply_patches)
        mark_end(host[].rt.marks)
    host[].drain_held(host_addr)
    return 0


def on_idle_rebuild[A: App](host_addr: Int) abi("C") -> c_int:
    var marks = host_at[A](host_addr)[].rt.marks
    mark_begin(marks, MARK_BUILD, len(host_at[A](host_addr)[].rt.shown.nodes))
    host_at[A](host_addr)[].show(host_addr)  # show() clears the busy flag
    mark_end(marks)
    host_at[A](host_addr)[].drain_held(host_addr)
    return 0  # G_SOURCE_REMOVE: run once


def intervals(times: List[Int]) -> List[Float64]:
    """The gaps between consecutive frames (ms); a pause over 100 ms (the bench waiting) isn't a frame interval."""
    var out = List[Float64]()
    for k in range(1, len(times)):
        var g = Float64(times[k] - times[k - 1]) / 1e6
        if g > 0 and g < 100:
            out.append(g)
    return out^


def share_within(xs: List[Float64], limit: Float64) -> Float64:
    """The share (percent) of xs at or under limit (frames on time for 120 Hz: 9.5 ms, a little slack on 8.3)."""
    if len(xs) == 0:
        return 0
    var n = 0
    for x in xs:
        if x <= limit:
            n += 1
    return 100.0 * Float64(n) / Float64(len(xs))


def gpu_shot[A: App](host_addr: Int, which: String, path: String):
    """gpushot:K=path (goal 79, D-7911): the picture canvas K shows now, read from what GTK holds (the GPU 2D renderer's
    dmabuf or GL texture), rendered by GTK's own renderer as it composites it, written as a PNG at device pixels.
    Prints `GPUSHOT: <path> <w>x<h> texture=<type> gpu_frames=<n> cpu_frames=<n>` (pictures this canvas handed GTK by
    each path so far): a check passes only a picture the GPU drew."""
    var host = host_at[A](host_addr)
    var node = canvas_node(host[], which)
    var ci = -1
    for k in range(len(host[].canvases)):
        if host[].canvases[k].node == node:
            ci = k
    if ci < 0:
        print("GPUSHOT: no canvas " + which, flush=True)
        return
    var still_by = perf_counter_ns() + 3_000_000_000  # (an animating canvas settles first)
    while (host[].canvases[ci].prev.again or host[].canvases[ci].ahead_slot >= 0) and perf_counter_ns() < still_by:
        pump()
        external_call["g_usleep", NoneType](c_uint(1000))
    for _ in range(30):
        settle()
        external_call["g_usleep", NoneType](c_uint(2000))
    ref c = host[].canvases[ci]
    var w = c.wpx
    var h = c.hpx
    var paintable = external_call["gtk_picture_get_paintable", Int](c.widget)
    var renderer = external_call["gtk_native_get_renderer", Int](host[].window)
    if paintable == 0 or renderer == 0 or w <= 0 or h <= 0:
        print("GPUSHOT: " + path + " nothing shown", flush=True)
        return
    var tname = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](paintable)))
    var snap = external_call["gtk_snapshot_new", Int]()
    external_call["gdk_paintable_snapshot", NoneType](paintable, snap, Float64(w), Float64(h))
    var root = external_call["gtk_snapshot_free_to_node", Int](snap)
    var got = List[UInt32](length=w * h, fill=0)
    var drew = False
    if root != 0:
        var tex = external_call["gsk_renderer_render_texture", Int](renderer, root, 0)
        if tex != 0 and Int(external_call["gdk_texture_get_width", c_int](tex)) == w and Int(external_call["gdk_texture_get_height", c_int](tex)) == h:
            external_call["gdk_texture_download", NoneType](tex, Int(got.unsafe_ptr()), w * 4)  # (B8G8R8A8 premultiplied)
            drew = True
        if tex != 0:
            external_call["g_object_unref", NoneType](tex)
        external_call["gsk_render_node_unref", NoneType](root)
    if not drew:
        print("GPUSHOT: " + path + " no picture", flush=True)
        return
    for i in range(w * h):
        var b = got[i]
        got[i] = ((b >> 16) & 0xFF) | (b & 0xFF00FF00) | ((b & 0xFF) << 16)
    var png = encode_png(got, w, h)
    try:
        with open(path, "w") as f:
            f.write_bytes(Span(png))
    except:
        print("GPUSHOT: can't write " + path, flush=True)
        return
    print("GPUSHOT: " + path + " " + String(w) + "x" + String(h) + " texture=" + tname + " gpu_frames=" + String(c.gpu_hands)
          + " cpu_frames=" + String(c.cpu_hands), flush=True)


def gl_check[A: App](host_addr: Int, which: String):
    """gpucheck:K (goal 75 review, D-7575): canvas K drawn once more on the GPU path (a back-off cleared, so an opaque
    frame goes as a dmabuf when offload is on), then the picture GTK holds rendered by GTK's own renderer, as GTK
    composites it when its subsurface doesn't show it (MOJOUI_OFFLOAD_REFUSE=1 makes GTK refuse every one), read back
    and compared with gpu2d's CPU executor on the Scene that frame drew: M1's bounds (mean ≤ 1.5 levels, ≤ 0.5 % of
    pixels with a channel more than 40 off). Prints `GPU2D GL CHECK: … texture=<GdkDmabufTexture|GdkGLTexture>
    offloaded=… fenced=… mean=… far=…% ok|FAIL`."""
    var host = host_at[A](host_addr)
    var node = canvas_node(host[], which)
    var ci = -1
    for k in range(len(host[].canvases)):
        if host[].canvases[k].node == node:
            ci = k
    if ci < 0 or host[].g2d == 0 or not host[].canvases[ci].on_gpu:
        print("GPU2D GL CHECK: canvas " + which + " isn't drawn by the GPU 2D renderer", flush=True)
        return
    var still_by = perf_counter_ns() + 3_000_000_000  # (an animating canvas settles first: the frame checked is the
    while (host[].canvases[ci].prev.again or host[].canvases[ci].ahead_slot >= 0) and perf_counter_ns() < still_by:  # one shown)
        pump()
        external_call["g_usleep", NoneType](c_uint(1000))
    host[].canvases[ci].offload_backoff = 0
    host[].canvases[ci].drawn = -1
    var hands0 = host[].canvases[ci].hands
    host[].arm(ci, host_addr)
    var by = perf_counter_ns() + 3_000_000_000
    while host[].canvases[ci].hands == hands0 and perf_counter_ns() < by:
        pump()
        external_call["g_usleep", NoneType](c_uint(1000))
    var after = perf_counter_ns() + 150_000_000  # (the frame's paint and after-paint: GTK's offload decision read)
    while perf_counter_ns() < after:
        pump()
        external_call["g_usleep", NoneType](c_uint(1000))
    ref c = host[].canvases[ci]
    var w = c.wpx
    var h = c.hpx
    var paintable = external_call["gtk_picture_get_paintable", Int](c.widget)
    var renderer = external_call["gtk_native_get_renderer", Int](host[].window)
    if c.hands == hands0 or paintable == 0 or renderer == 0 or w <= 0 or h <= 0 or c.prev.width() != w or c.prev.height() != h:
        print("GPU2D GL CHECK: canvas " + which + " drew no picture to check", flush=True)
        return
    var tname = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](paintable)))
    var snap = external_call["gtk_snapshot_new", Int]()
    external_call["gdk_paintable_snapshot", NoneType](paintable, snap, Float64(w), Float64(h))  # (1:1, device pixels)
    var root = external_call["gtk_snapshot_free_to_node", Int](snap)
    var got = List[UInt32](length=w * h, fill=0)
    var drew = False
    if root != 0:
        var tex = external_call["gsk_renderer_render_texture", Int](renderer, root, 0)
        if tex != 0 and Int(external_call["gdk_texture_get_width", c_int](tex)) == w and Int(external_call["gdk_texture_get_height", c_int](tex)) == h:
            external_call["gdk_texture_download", NoneType](tex, Int(got.unsafe_ptr()), w * 4)  # (B8G8R8A8 premultiplied)
            drew = True
        if tex != 0:
            external_call["g_object_unref", NoneType](tex)
        external_call["gsk_render_node_unref", NoneType](root)
    var g = host[].gpu2d()
    var want = List[UInt32](length=w * h, fill=0)
    var surface = Surface(Int(want.unsafe_ptr()), w, h, c.prev.scale())
    execute_cpu(build_batches(c.prev, g[].atlas, g[].font), g[].atlas, surface)
    var total = 0
    var far = 0
    for i in range(w * h):
        var a = want[i]
        var b = got[i]
        var bb = ((b >> 16) & 0xFF) | (b & 0xFF00) | ((b & 0xFF) << 16)  # (BGRA bytes → our R, G, B order)
        var worst = 0
        for ch in range(3):
            var d = abs(Int((a >> UInt32(8 * ch)) & 0xFF) - Int((bb >> UInt32(8 * ch)) & 0xFF))
            total += d
            worst = max(worst, d)
        if worst > 40:
            far += 1
    var mean = Float64(total) / Float64(3 * w * h) if drew else 999.0
    var far_pc = 100.0 * Float64(far) / Float64(w * h) if drew else 100.0
    var ok = drew and mean <= 1.5 and far_pc <= 0.5
    # the snap box (D-7577): none (no offload: never made, or gone for good), aside (see-through frames: no inset) or on;
    # the picture's inset in it; what a press 0.5 pt inside the box's top-left corner (the strip, when inset) lands on
    # and where the canvas gets it; the box's background vs the scene's
    var snap_said = String(" snap=none")
    if c.snap != 0:
        var o = List[Float32](length=2, fill=0)
        var at = List[Float32](length=2, fill=0)
        _ = external_call["gtk_widget_compute_point", c_int](c.widget, c.snap, Int(o.unsafe_ptr()), Int(at.unsafe_ptr()))
        var inset_x = Float64(at[0])
        var inset_y = Float64(at[1])
        # (in the strip on the side the snap left, halfway along it: the left one when inset there, else the top one)
        var px = 0.5 if inset_x >= 1 else Float64(Int(external_call["gtk_widget_get_width", c_int](c.snap))) / 2
        var py = 0.5 if inset_x < 1 else Float64(Int(external_call["gtk_widget_get_height", c_int](c.snap))) / 2
        o[0] = Float32(px)
        o[1] = Float32(py)
        _ = external_call["gtk_widget_compute_point", c_int](c.snap, host[].window, Int(o.unsafe_ptr()), Int(at.unsafe_ptr()))
        var shut = external_call["gtk_widget_get_can_target", c_int](host[].window) == 0  # (test windows ignore the real
        if shut:  # pointer: targeting back on just for this pick)
            external_call["gtk_widget_set_can_target", NoneType](host[].window, c_int(1))
        var picked = external_call["gtk_widget_pick", Int](host[].window, Float64(at[0]), Float64(at[1]), c_int(0))
        if shut:
            external_call["gtk_widget_set_can_target", NoneType](host[].window, c_int(0))
        var lands = String("snap") if picked == c.snap else (String("picture") if picked == c.widget else (
            String("none") if picked == 0 else String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](picked)))))
        var xy = host[].at_canvas(ci, c.drag, px, py)
        _ = len(o)
        _ = len(at)
        var want_bg = scene_background(c.prev)
        snap_said = (" snap=" + (String("aside") if c.aside else String("on")) + " inset=" + String(round(inset_x, 2)) + "," + String(round(inset_y, 2))
                     + " strip_press=" + lands + " at " + String(round(px, 1)) + "," + String(round(py, 1)) + " strip_at=" + String(round(xy[0], 2)) + "," + String(round(xy[1], 2))
                     + " bg=" + hex_rgb(c.bg) + " scene_bg=" + hex_rgb(want_bg))
    print("GPU2D GL CHECK: canvas=" + which + " " + String(w) + "x" + String(h) + " texture=" + tname + " offloaded=" + String(Int(c.last_offloaded))
          + " fenced=" + String(Int(c.last_fenced)) + " refused=" + String(c.offload_refused) + " fenced_frames=" + String(c.offload_fenced)
          + " unfenced=" + String(c.offload_unfenced) + snap_said + " mean=" + String(round(mean, 4)) + " far=" + String(round(far_pc, 4)) + "%" + (" ok" if ok else " FAIL"), flush=True)
    _ = len(got)
    _ = len(want)


def frame_bench[A: App](host_addr: Int, rest: String):
    """framebench:K=pan|zoom|draw|finish|erase|deepzoom|type|grow,N (goal 40; type: goal 74; grow: goal 75): N gestures on canvas K, one at a time (PAN by 7,4 points, to and
    fro every 20; ZOOM by 1.01× around the middle, in then out; one pen stroke of N moves; finish: short strokes, press,
    three moves, release, every frame timed, the releases and the frame after each also on their own; erase: one drag
    of N moves to and fro, where moves that hit nothing don't redraw and count as unchanged; deepzoom: zoom's steps
    after an untimed 8× zoom, past a page texture's 4096 px cap), each followed by the frame that shows it. A frame's
    work = handling the gesture (the app's update and the diff) + the canvas's redraw (draw_scene and the replay into
    render nodes, or draw() and the upload; every draw of the canvas since the gesture, a frame drawn ahead included, and
    a GPU 2D canvas's GPU time for each) + GTK's paint of the frame that shows the new picture (before-paint to
    after-paint, without the canvas's own draws inside it, already counted; D-7563) + a round trip to
    the display after it (gdk_display_sync: the X server's own drawing, which cairo's paint only queues) + the canvas's
    whole picture rendered to a texture by the same renderer (raster: GTK paints only damage; this is the full cost, so
    the sum is an upper bound; not counted for a frame GTK's subsurface showed under graphics offload, which GTK never
    composites: printed beside as work_raster_p95/max, D-7571). Pan and draw
    are drags (PRESS, the moves, RELEASE): the app's current tool says what they do. Prints FRAMEBENCH
    with p50/p95/max of the work and of its parts, the layers built and reused, each layer key's whole builds and
    appends (built_by_layer, appended_by_layer: key:count), the textures rendered, and the renderer GTK used."""
    var host = host_at[A](host_addr)
    var kv = split_at(rest, "=")
    var spec = split_at(kv[1], ",")
    var what = spec[0] if spec[0] != "typing" else String("type")
    var count = max(to_int(spec[1]), 1)
    var node = canvas_node(host[], kv[0])
    var ci = -1
    for k in range(len(host[].canvases)):
        if host[].canvases[k].node == node:
            ci = k
    if ci < 0:
        print("TEST: no canvas", kv[0])
        return
    if not host[].paint_timed:
        var clock = external_call["gtk_widget_get_frame_clock", Int](host[].window)
        if clock != 0:
            connect(clock, "before-paint", on_before_paint[A], host_addr)
            connect(clock, "after-paint", on_after_paint[A], host_addr)
            host[].paint_timed = True
    var renderer = external_call["gtk_native_get_renderer", Int](host[].window)
    var rname = String("unknown")
    if renderer != 0:
        var cname = external_call["g_type_name_from_instance", Int](renderer)
        rname = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=cname))
    # a GPU 2D canvas's GPU work is counted in draw_ms: its frames timed on the GPU (time-elapsed queries, read after
    # the frame's raster below, which syncs the GPU) and the last one's (the frame draw_ms is the CPU time of) added; MOJOUI_GPU2D_BENCH_WAIT=1: instead each frame
    # blocks until the GPU is done (that also counts whatever the GPU ran before it, e.g. GTK's last paint)
    var paced = getenv("MOJOUI_BENCH_PACED") == "1"  # (goal 79: frames shown: one gesture per display frame and nothing of this
    # measurement inside it: no GPU queries, no display round trip, no raster. Printed: gap_* (from one shown frame's paint
    # to the next one's: a page's requestAnimationFrame gaps) and lat_* (the gesture to its frame painted and handed over))
    var g2d_timed = host[].g2d != 0 and host[].g2d_state == 1 and getenv("MOJOUI_GPU2D_BENCH_WAIT") != "1" and not paced
    host[].g2d_wait = host[].g2d != 0 and not g2d_timed and not paced
    if g2d_timed:
        host[].gpu2d()[].gl.timing = True
    var gpus = List[Float64]()
    var scenes = List[Float64]()  # (D-7929) per timed frame: the app's Scene painting, the GPU 2D batch building (both inside draw)
    var batches = List[Float64]()
    var gpu_frames = 0  # timed frames whose picture the GPU 2D renderer drew (D-7564)
    var aheads0 = host[].canvases[ci].aheads
    var dropped0 = host[].canvases[ci].ahead_dropped
    var missed_suspended = 0  # (missed frames while the window was suspended: hidden, another workspace)
    var ring_full0 = host[].gpu2d()[].gl.full if host[].g2d != 0 else 0
    var gaps = List[Float64]()
    var lats = List[Float64]()
    var code_lats = List[Float64]()  # (D-8101) the gesture to the end of the paint that shows it (the frame begun, the app's own code done; GSK's render after it not waited for)
    var last_start = -1  # (µs) the last shown frame's paint start; -1: none to measure from
    var no_raster = paced or getenv("MOJOUI_BENCH_RASTER") == "0"  # (diagnosis only: the raster check skipped, to see what it costs the rest)
    var offloaded = 0  # timed frames GTK showed through its subsurface (graphics offload, read from GTK's own state)
    var refused0 = host[].canvases[ci].offload_refused
    var fenced0 = host[].canvases[ci].offload_fenced  # (D-7575: dmabuf frames handed only after our fence signalled, and
    var unfenced0 = host[].canvases[ci].offload_unfenced  # refused ones handed without that wait: should stay 0)
    var wait_by = perf_counter_ns() + 3_000_000_000  # (from a drawn, quiet canvas)
    while (not host[].canvases_drawn() or busy() or host[].has_pending) and perf_counter_ns() < wait_by:
        pump()
    if host[].canvases[ci].on_gpu:  # (the raster below, once untimed: GTK's GL renderer builds its offscreen path on the
        # first gsk_renderer_render_texture (~196 ms, measured), a cost of this measurement, never of a frame on screen)
        raster_once(host[].canvases[ci].widget, renderer)
    var w = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
    var h = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
    var works = List[Float64]()
    var events = List[Float64]()
    var draws = List[Float64]()
    var paints = List[Float64]()
    if getenv("MOJOUI_BENCHSTATE") == "1" or getenv("MOJOUI_BENCH_PACED") == "1":  # (what the window is drawn at, as AppKit's line: a race compares it with the web's)
        var surf = external_call["gtk_native_get_surface", Int](host[].window) if host[].window != 0 else 0
        var mon = external_call["gdk_display_get_monitor_at_surface", Int](external_call["gdk_display_get_default", Int](), surf) if surf != 0 else 0
        print("BENCHSTATE: " + what + " scale=" + String(external_call["gdk_surface_get_scale", Float64](surf) if surf != 0 else 0.0)
              + " refresh=" + String(Float64(external_call["gdk_monitor_get_refresh_rate", c_int](mon)) / 1000.0 if mon != 0 else 0.0)
              + " size=" + String(Int(w + 0.5)) + "x" + String(Int(h + 0.5)), flush=True)
    var releases = List[Float64]()  # finish: the frames of each RELEASE, and of the gesture right after it
    var afters = List[Float64]()
    host[].nodes_built = 0
    host[].nodes_reused = 0
    host[].built_keys = List[String]()
    host[].built_counts = List[Int]()
    host[].appended_counts = List[Int]()
    host[].trimmed_counts = List[Int]()
    host[].layer_textures = 0
    var x = w * 0.3
    var y = h * 0.3
    var grow_keys = List[String]()
    if what == "grow":
        for t in range(count):
            grow_keys.append("Tab" if t == 0 else "Enter")
            grow_keys.append("t")
            grow_keys.append("Enter")
        grow_keys.append(" ")
        grow_keys.append(" ")
        count = len(grow_keys)
    if what == "deepzoom":  # (untimed: in to 8× around the middle, past a page-sized texture's 4096 px cap)
        host[].canvas_send(ci, ZOOM, w / 2, h / 2, 0, 0, 8.0, host_addr)
        bench_wait[A](host_addr, ci, 3_000_000_000)
        host[].nodes_built = 0
        host[].layer_textures = 0
    if what == "pan" or what == "zoom" or what == "draw" or what == "type" or what == "finish":  # (the app readies the step first: a tool, a text box…; D-7937: before the drag's press, which its tool must receive)
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + what)
        var d0 = host[].rt.refresh()
        host[].apply(d0, host_addr)
        bench_wait[A](host_addr, ci, 300_000_000)
    if what == "draw" or what == "pan" or what == "erase":  # (a drag: press, the moves, release; the app's tool decides what it does)
        host[].canvases[ci].pressure = 0.6 if what == "draw" else 0.0
        host[].canvas_send(ci, PRESS, x, y, 0, 0, 1, host_addr)
        settle()
        bench_wait[A](host_addr, ci, 200_000_000)
    var drag_x0 = x
    var drag_y0 = y
    if what == "dragone" or what == "drag40" or what == "undoredo" or what == "open" or what == "openpress" or what == "undo" or what == "redo":
        # (goal 79: Personal Note's benchmark steps) the app says where: App.spot(canvas, "bench:<what>") — an object to
        # drag (dragone), the lead of 40 it has selected (drag40), or, for undoredo and open, it prepares the step (App.bench_step)
        # (a history to walk; open: drops what it keeps of the note so each step opens it again) and answers (-1, -1)
        var sp = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + (String("open") if what == "openpress" else what))
        bench_wait[A](host_addr, ci, 500_000_000)
        if what == "dragone" or what == "drag40":
            if sp[0] < 0:
                print("FRAMEBENCH: " + kv[0] + "=" + what + " the app gave no spot", flush=True)
                return
            x = sp[0]
            y = sp[1]
            drag_x0 = x
            drag_y0 = y
            count += 2  # (D-8000: the press that lifts and the drop are timed too, as benchmark-f034's dragPath times them)
    var syncs = List[Float64]()
    var rasters = List[Float64]()
    var during = List[Float64]()  # (open, D-7944) the frames after an open's first, while it is still coming in
    var completes = List[Float64]()  # (open) request → the frame that completes it (ms, wall clock)
    var press_lats = List[Float64]()  # (paced) a press during the open to its frame painted (wall)
    var press_code_lats = List[Float64]()  # (D-8102) the same, to the end of that paint (on its own clock)
    var presses = List[Float64]()  # (openpress) the frame showing a press made during the open
    var shown = List[Float64]()  # (D-7572) each timed frame's paint end → the compositor presenting it (ms; beside the work)
    var shown_wait = List[Int]()  # (frame counter, paint end µs) pairs whose presentation time hasn't come back yet
    var clock_fb = external_call["gtk_widget_get_frame_clock", Int](host[].window)
    var works_raster = List[Float64]()  # each frame's work with the raster counted whether or not GTK composited the frame
    var display = external_call["gdk_display_get_default", Int]()
    var missed = 0
    var unchanged = 0
    var last_kind = 0
    aheads0 = host[].canvases[ci].aheads
    dropped0 = host[].canvases[ci].ahead_dropped
    for i in range(count):
        if g2d_timed:  # (nothing timed before the gesture is counted in it)
            _ = host[].gpu2d_gpu_ms(True)
        var draws0 = host[].canvases[ci].draws
        var hands0 = host[].canvases[ci].hands
        host[].canvases[ci].bench_draw_ms = 0
        host[].canvases[ci].bench_scene_ms = 0
        host[].canvases[ci].bench_batch_ms = 0
        host[].canvases[ci].bench_inframe_ms = 0
        var t0 = perf_counter_ns()
        var kind = PAN
        if what == "pan":
            var back = -1.0 if (i // 20) % 2 == 1 else 1.0  # (to and fro: what was on screen stays there)
            host[].canvas_send(ci, PAN, x, y, 7 * back, 4 * back, 1, host_addr)
        elif what == "zoom" or what == "deepzoom":
            kind = ZOOM
            host[].canvas_send(ci, ZOOM, w / 2, h / 2, 0, 0, 1.01 if i < count // 2 else 1.0 / 1.01, host_addr)
        elif what == "finish":  # (short strokes: press, three moves, release; each release adds a stroke to the page)
            var step = i % 5
            if step == 0:
                kind = PRESS
                x = w * (0.15 + 0.6 * Float64((i // 5) % 10) / 10.0)
                y = h * (0.2 + 0.6 * Float64((i // 50) % 4) / 4.0)
                host[].canvases[ci].pressure = 0.3
                host[].canvas_send(ci, PRESS, x, y, 0, 0, 1, host_addr)
            elif step < 4:
                x += 9.0
                y += 3.0 * Float64(step)
                host[].canvases[ci].pressure = 0.3 + 0.2 * Float64(step)
                host[].canvas_send(ci, PAN, x, y, 9, 3, 1, host_addr)
            else:
                kind = RELEASE
                host[].canvases[ci].pressure = 0.5
                host[].canvas_send(ci, RELEASE, x, y, 0, 0, 1, host_addr)
        elif what == "type" or what == "grow":  # (goal 74, D-7405: keystrokes into the canvas's key controller, as a typist's reach
            # it; grow (goal 75): a mind map grows by keys: Tab (the first) or Enter, "t", Enter per topic, then Space twice)
            var typed = String("native mojo is fast ")
            var ch = String(typed[byte = i % 20 : i % 20 + 1])
            if what == "grow":
                ch = grow_keys[i]
            var handled = List[c_int](length=1, fill=0)
            var sig = String("key-pressed")
            if host[].canvases[ci].keys != 0:
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].keys, sig.as_c_string_span(),
                    c_uint(gdk_keyval(ch)), c_uint(0), c_uint(0), Int(handled.unsafe_ptr()))
            _ = len(handled)
        elif what == "dragone" or what == "drag40":  # (benchmark-f034's dragPath: to +160,+90 (40: +120,+70), a sine of 40 across it)
            if i == 0:
                kind = PRESS
                host[].canvas_send(ci, PRESS, x, y, 0, 0, 1, host_addr)
            elif i == count - 1:
                kind = RELEASE
                host[].canvas_send(ci, RELEASE, x, y, 0, 0, 1, host_addr)
            else:
                var t = Float64(i) / Float64(count - 2)
                var tx = drag_x0 + (160.0 if what == "dragone" else 120.0) * t
                var ty = drag_y0 + (90.0 if what == "dragone" else 70.0) * t + sin(t * 6.283185307) * 40
                host[].canvas_send(ci, PAN, tx, ty, tx - x, ty - y, 1, host_addr)
                x = tx
                y = ty
        elif what == "undoredo" or what == "open" or what == "openpress" or what == "undo" or what == "redo":  # (undo, redo, undo…: ctrl+z / ctrl+shift+z through the key controller; undo / redo: one way each frame; open: the app reopens)
            if what == "open" or what == "openpress":
                _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:reopen")
                var d = host[].rt.refresh()
                host[].apply(d, host_addr)
            else:
                var handled = List[c_int](length=1, fill=0)
                var sig = String("key-pressed")
                if host[].canvases[ci].keys != 0:
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].keys, sig.as_c_string_span(),
                        c_uint(gdk_keyval("z")), c_uint(0), c_uint(4 if what == "undo" or (what == "undoredo" and i % 2 == 0) else 5), Int(handled.unsafe_ptr()))
                _ = len(handled)
        elif what == "erase":  # (an eraser dragged to and fro across the page: only moves that hit a stroke redraw)
            x += 4.0 if (i // 60) % 2 == 0 else -4.0
            y += 1.5 if (i // 30) % 2 == 0 else -1.5
            host[].canvas_send(ci, PAN, x, y, 4, 1.5, 1, host_addr)
        else:
            x += 3.0 + Float64(i % 5) * 0.4  # (a wandering line across the page)
            y += 2.0 * (1.0 if (i // 40) % 2 == 0 else -1.0)
            host[].canvases[ci].pressure = 0.3 + 0.6 * Float64(i % 50) / 50.0
            host[].canvas_send(ci, PAN, x, y, 3, 2, 1, host_addr)
        var ev_ms = Float64(Int(perf_counter_ns()) - Int(t0)) / 1e6
        var drew = False
        var painted = False
        var shown_in = -1  # the frame (paints_done's count) that shows the new picture
        var by = perf_counter_ns() + (150_000_000 if what == "erase" else 2_000_000_000)  # (a miss doesn't redraw)
        while perf_counter_ns() < by:  # (the redraw, then the frame that shows it, painted)
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
            if not drew and host[].canvases[ci].draws != draws0:
                drew = True
            if shown_in < 0 and host[].canvases[ci].hands != hands0:  # (handed outside a frame: the next one paints it)
                shown_in = host[].canvases[ci].shown_frame if host[].canvases[ci].shown_frame >= 0 else host[].paints_done
            if drew and shown_in >= 0 and host[].paints_done > shown_in:
                painted = True
                break
        var prev_kind = last_kind
        last_kind = kind
        if not painted:
            if what == "erase" and not drew:
                unchanged += 1
            else:
                missed += 1
                var surf = external_call["gtk_native_get_surface", Int](host[].window) if host[].window != 0 else 0
                if surf != 0 and (Int(external_call["gdk_toplevel_get_state", c_int](surf)) & (1 << 16)) != 0:
                    missed_suspended += 1  # (GDK_TOPLEVEL_STATE_SUSPENDED: the compositor isn't showing the window)
            continue
        if paced:
            var start_us = host[].paint_end_us[shown_in % 64] - Int(host[].paint_ring[shown_in % 64] * 1000)
            if last_start >= 0 and what != "open" and what != "openpress":
                gaps.append(Float64(start_us - last_start) / 1000.0)
            last_start = start_us
            lats.append(Float64(Int(perf_counter_ns()) - Int(t0)) / 1e6)
            var since_paint = Float64(Int(external_call["g_get_monotonic_time", Int64]()) - host[].paint_end_us[shown_in % 64]) / 1000.0  # (that paint's end, on its own clock)
            code_lats.append(max(lats[len(lats) - 1] - since_paint, 0.0))
            if getenv("MOJOUI_TRACE_LATS") == "1":  # (which step was late, and what of it was the app's: event, the wait for the frame, its paint)
                print("TRACELAT: " + what + " " + String(i) + " t " + String(Int(perf_counter_ns()) // 1_000_000) + " lat " + one_decimal(Float32(lats[len(lats) - 1])) + " event " + one_decimal(Float32(ev_ms)) + " draw "
                      + one_decimal(Float32(host[].canvases[ci].bench_draw_ms)) + " paint " + one_decimal(Float32(host[].paint_ring[shown_in % 64]))
                      + " to_paint " + one_decimal(Float32(Float64(start_us) / 1000.0 - Float64(Int(t0)) / 1e6)) + " gap " + one_decimal(Float32(gaps[len(gaps) - 1] if len(gaps) > 0 else 0.0)), flush=True)
        var dm = host[].canvases[ci].bench_draw_ms
        scenes.append(host[].canvases[ci].bench_scene_ms)
        batches.append(host[].canvases[ci].bench_batch_ms)
        var pm = max(host[].paint_ring[shown_in % 64] - host[].canvases[ci].bench_inframe_ms, 0.0)
        if host[].canvases[ci].shown_gpu:
            gpu_frames += 1
        shown_wait.append(host[].paint_counter[shown_in % 64])
        shown_wait.append(host[].paint_end_us[shown_in % 64])
        presented(clock_fb, shown_wait, shown)
        var was_offloaded = host[].canvases[ci].offload_paint == shown_in  # (GTK's subsurface showed this frame's picture: D-7570)
        if was_offloaded:
            offloaded += 1
        var ts = perf_counter_ns()  # (a round trip to the display: with cairo on X11 the X server draws after the paint returns)
        if not paced:
            external_call["gdk_display_sync", NoneType](display)
        var sm = Float64(Int(perf_counter_ns()) - Int(ts)) / 1e6
        # and the canvas's picture rendered whole by the same renderer, synchronously (on Xvfb the paint phase measured
        # ~0 ms with 1,000 strokes on screen: GTK redraws only damage, and cairo on X11 queues; this is the full cost)
        var tr = perf_counter_ns()
        var paintable = external_call["gtk_picture_get_paintable", Int](host[].canvases[ci].widget)
        if paintable != 0 and renderer != 0 and not no_raster:
            var snap = external_call["gtk_snapshot_new", Int]()
            external_call["gdk_paintable_snapshot", NoneType](paintable, snap, w, h)
            var root = external_call["gtk_snapshot_free_to_node", Int](snap)
            if root != 0:
                var tex = external_call["gsk_renderer_render_texture", Int](renderer, root, 0)
                if tex != 0:
                    external_call["g_object_unref", NoneType](tex)
                external_call["gsk_render_node_unref", NoneType](root)
        var rm = Float64(Int(perf_counter_ns()) - Int(tr)) / 1e6
        if g2d_timed:  # (the GPU time of every frame the canvas drew since the gesture: those dm holds the CPU time of)
            var gms = host[].gpu2d_gpu_ms(True)
            if gms >= 0:
                dm += gms
                gpus.append(gms)
        rasters.append(rm)
        works_raster.append(ev_ms + dm + pm + sm + rm)
        if not was_offloaded:  # (D-7571: an offloaded frame's picture is never composited by GTK, on screen or anywhere
            sm += rm  # else in the frame; the raster, GTK compositing it offscreen, is printed beside, not counted)
        events.append(ev_ms)
        draws.append(dm)
        paints.append(pm)
        syncs.append(sm)
        works.append(ev_ms + dm + pm + sm)
        if host[].rt.trace and (ev_ms + dm + pm + sm > 8.3 or getenv("MOJOUI_TRACE_FRAMES") == "1"):  # (a frame over the silky budget, or every frame: which one, and which part)
            print("TRACE: slow bench frame " + String(i) + " kind " + String(kind) + ": event " + one_decimal(Float32(ev_ms)) + " draw " + one_decimal(Float32(dm))
                  + " paint " + one_decimal(Float32(pm)) + " sync " + one_decimal(Float32(sm - rm)) + " raster " + one_decimal(Float32(rm)), flush=True)
        if kind == RELEASE:
            releases.append(works[len(works) - 1])
        elif prev_kind == RELEASE:
            afters.append(works[len(works) - 1])
        if what == "open" or what == "openpress":  # (D-7944) an open that comes in a slice a frame: every frame until
            # App.bench_step("bench:loading") says it's complete is timed as the other rows time theirs (review 2, D-7953): its
            # own draw (a frame drawn ahead is drawn in the interval before it shows, so each draw is logged by itself,
            # D-7560), that draw's GPU time, the paint that shows it (without a draw inside it), GTK compositing the picture
            # when it wasn't offloaded (the raster), and a display round trip; and the time from the open request to the
            # paint after the draw that completed it. openpress: on the first frame after the open's own, a press (and
            # release) where the app says (App.bench_step "bench:openspot": an object the partial board shows), timed from the
            # press to the frame that shows it: an edit during an open (the app finishes the load first)
            var last_done = perf_counter_ns()
            var give_up = perf_counter_ns() + 5_000_000_000
            host[].canvases[ci].draw_log.clear()
            host[].canvases[ci].draw_logging = True
            if g2d_timed:
                _ = host[].gpu2d_gpu_ms(True)  # (the first frame's GPU time went into its own row above)
            var frame_gpu = List[Float64]()  # per logged draw: its GPU time
            var frame_paint = List[Float64]()  # per paint: its own time, plus GTK's raster when GTK composited it
            var pd_seen = host[].paints_done
            var done_at = -1  # (paints_done when the app first said it's complete)
            var inframe_seen = host[].canvases[ci].bench_inframe_ms
            var press_draw = -1  # (openpress) the draw that shows the press, and the press's own event time
            var press_ev = 0.0
            var press_ns = 0  # (paced: when the press was made, until the paint after its draw)
            while perf_counter_ns() < give_up:
                if what == "openpress" and press_draw < 0 and len(host[].canvases[ci].draw_log) >= 1:
                    var sp = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:openspot")
                    if sp[0] >= 0:
                        press_draw = len(host[].canvases[ci].draw_log)
                        var tp = perf_counter_ns()
                        host[].canvas_send(ci, PRESS, sp[0], sp[1], 0, 0, 1, host_addr)
                        host[].canvas_send(ci, RELEASE, sp[0], sp[1], 0, 0, 1, host_addr)
                        press_ev = Float64(Int(perf_counter_ns()) - Int(tp)) / 1e6
                        press_ns = Int(tp)
                if done_at < 0 and host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:loading")[0] < 0.5:
                    done_at = host[].paints_done
                    if len(frame_paint) == 0 and len(host[].canvases[ci].draw_log) == 0 and press_draw < 0:
                        break  # (complete in the open's own frame)
                var drawn0 = len(host[].canvases[ci].draw_log)
                _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
                var drawn1 = len(host[].canvases[ci].draw_log)
                if drawn1 > drawn0:
                    var g = host[].gpu2d_gpu_ms(True) if g2d_timed else 0.0
                    for q in range(drawn0, drawn1):
                        frame_gpu.append(max(g, 0.0) if q == drawn1 - 1 else 0.0)
                if host[].paints_done != pd_seen:
                    pd_seen = host[].paints_done
                    if paced:  # (the frames shown while it comes in: gaps from the open's own frame on)
                        var start_us = host[].paint_end_us[(pd_seen - 1) % 64] - Int(host[].paint_ring[(pd_seen - 1) % 64] * 1000)
                        gaps.append(Float64(start_us - last_start) / 1000.0)
                        last_start = start_us
                    var inf = host[].canvases[ci].bench_inframe_ms  # (a draw inside the paint is the draw's, not the paint's)
                    var pm_ = max(host[].paint_ring[(pd_seen - 1) % 64] - (inf - inframe_seen), 0.0)
                    inframe_seen = inf
                    if host[].canvases[ci].offload_paint != pd_seen - 1 and not no_raster:  # (GTK composited this one)
                        var tr_ = perf_counter_ns()
                        raster_once(host[].canvases[ci].widget, renderer)
                        pm_ += Float64(Int(perf_counter_ns()) - Int(tr_)) / 1e6
                    frame_paint.append(pm_)
                    if paced and press_ns > 0 and len(host[].canvases[ci].draw_log) > press_draw:
                        press_lats.append(Float64(Int(perf_counter_ns()) - press_ns) / 1e6)
                        press_code_lats.append(max(press_lats[len(press_lats) - 1] - Float64(Int(external_call["g_get_monotonic_time", Int64]()) - host[].paint_end_us[(pd_seen - 1) % 64]) / 1000.0, 0.0))
                        press_ns = 0
                    last_done = perf_counter_ns()
                    if done_at >= 0 and pd_seen > done_at:
                        break
            host[].canvases[ci].draw_logging = False
            var fts = perf_counter_ns()
            if not paced:
                external_call["gdk_display_sync", NoneType](display)
            var fsm = Float64(Int(perf_counter_ns()) - Int(fts)) / 1e6
            for q in range(len(host[].canvases[ci].draw_log)):
                var work = host[].canvases[ci].draw_log[q] + (frame_gpu[q] if q < len(frame_gpu) else 0.0) + (frame_paint[q] if q < len(frame_paint) else pct(frame_paint, 0.5)) + fsm
                if q == press_draw:
                    presses.append(work + press_ev)
                else:
                    during.append(work)
                if getenv("MOJOUI_TRACE_FRAMES") == "1":
                    print("TRACE: open frame " + String(q) + ": draw " + one_decimal(Float32(host[].canvases[ci].draw_log[q])) + " gpu " + one_decimal(Float32(frame_gpu[q] if q < len(frame_gpu) else 0.0))
                          + " paint " + one_decimal(Float32(frame_paint[q] if q < len(frame_paint) else -1.0)) + (" press event " + one_decimal(Float32(press_ev)) if q == press_draw else String("")), flush=True)
            if what == "openpress" and press_draw >= 0 and press_draw >= len(host[].canvases[ci].draw_log):
                presses.append(-1)  # (the press never reached a frame: reported, and the row fails)
            completes.append(Float64(Int(last_done) - Int(t0)) / 1e6)
    if what == "pan" or what == "erase":
        host[].canvas_send(ci, RELEASE, x, y, 0, 0, 1, host_addr)
        settle()
    if what == "draw":
        host[].canvases[ci].pressure = 0.6
        host[].canvas_send(ci, RELEASE, x, y, 0, 0, 1, host_addr)
        settle()
    host[].canvases[ci].pressure = 0
    var counts = (" built_by_layer=" + host[].built_report(False) + " appended_by_layer=" + host[].built_report(True)
                  + " trimmed_by_layer=" + host[].built_report(False, True)
                  + " layers_built=" + String(host[].nodes_built) + " reused=" + String(host[].nodes_reused) + " textures=" + String(host[].layer_textures))
    if what == "deepzoom":  # (back out, untimed)
        host[].canvas_send(ci, ZOOM, w / 2, h / 2, 0, 0, 1.0 / 8.0, host_addr)
        bench_wait[A](host_addr, ci, 3_000_000_000)
    host[].g2d_wait = False
    if g2d_timed:
        host[].gpu2d()[].gl.timing = False
        _ = host[].gpu2d_gpu_ms()
    if host[].canvases[ci].on_gpu:
        rname = "gpu2d-GL(" + rname + ")"
    counts += " missed_suspended=" + String(missed_suspended)
    if host[].g2d != 0:
        counts += " ring_full=" + String(host[].gpu2d()[].gl.full - ring_full0)
    counts += " offload=" + String(offloaded) + " offload_refused=" + String(host[].canvases[ci].offload_refused - refused0)
    counts += " offload_fenced=" + String(host[].canvases[ci].offload_fenced - fenced0) + " offload_unfenced=" + String(host[].canvases[ci].offload_unfenced - unfenced0)
    var settle_by = perf_counter_ns() + 200_000_000  # (the last frames' presentation times come back a frame or two later)
    while len(shown_wait) > 0 and perf_counter_ns() < settle_by:
        _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
        presented(clock_fb, shown_wait, shown)
    counts += " shown_n=" + String(len(shown)) + " shown_p50=" + one_decimal(Float32(pct(shown, 0.5))) + " shown_p95=" + one_decimal(Float32(pct(shown, 0.95))) + " shown_max=" + one_decimal(Float32(pct(shown, 1.0)))
    counts += " work_raster_p95=" + one_decimal(Float32(pct(works_raster, 0.95))) + " work_raster_max=" + one_decimal(Float32(pct(works_raster, 1.0)))
    if host[].offload_why != "":
        counts += " offload_why=" + host[].offload_why.replace(" ", "_")
    counts += " gpu_frames=" + String(gpu_frames) + " ahead=" + String(host[].canvases[ci].aheads - aheads0) + " ahead_dropped=" + String(host[].canvases[ci].ahead_dropped - dropped0)
    if len(gpus) > 0:
        counts += " gpu_p95=" + one_decimal(Float32(pct(gpus, 0.95))) + " gpu_max=" + one_decimal(Float32(pct(gpus, 1.0))) + (
            " gpu_by=timer" if g2d_timed else " gpu_by=wait")
    if what == "open" or what == "openpress":
        counts += " press_n=" + String(len(presses)) + " press_p95=" + one_decimal(Float32(pct(presses, 0.95))) + " press_max=" + one_decimal(Float32(pct(presses, 1.0)))
        counts += " during_n=" + String(len(during)) + " during_p95=" + one_decimal(Float32(pct(during, 0.95))) + " during_max=" + one_decimal(Float32(pct(during, 1.0)))
        counts += " complete_p95=" + one_decimal(Float32(pct(completes, 0.95)))
        counts += " complete_p50=" + one_decimal(Float32(pct(completes, 0.5))) + " complete_max=" + one_decimal(Float32(pct(completes, 1.0)))
    if paced:
        var over = 0
        for g in gaps:
            if g > 20.0:  # (benchmark-f034's own "slow": a gap over 20 ms)
                over += 1
        counts += " gap_n=" + String(len(gaps)) + " gap_p50=" + one_decimal(Float32(pct(gaps, 0.5))) + " gap_p95=" + one_decimal(Float32(pct(gaps, 0.95))) + " gap_max=" + one_decimal(Float32(pct(gaps, 1.0))) + " gap_over20=" + String(over)
        counts += " lat_p95=" + one_decimal(Float32(pct(lats, 0.95))) + " lat_max=" + one_decimal(Float32(pct(lats, 1.0)))
        counts += " lat_code_p95=" + one_decimal(Float32(pct(code_lats, 0.95))) + " lat_code_max=" + one_decimal(Float32(pct(code_lats, 1.0)))
        counts += " press_lat_n=" + String(len(press_lats)) + " press_lat_p95=" + one_decimal(Float32(pct(press_lats, 0.95))) + " press_lat_max=" + one_decimal(Float32(pct(press_lats, 1.0)))
        counts += " press_lat_code_p95=" + one_decimal(Float32(pct(press_code_lats, 0.95))) + " press_lat_code_max=" + one_decimal(Float32(pct(press_code_lats, 1.0)))
    print("FRAMEBENCH: " + what + " n=" + String(len(works)) + " missed=" + String(missed) + " unchanged=" + String(unchanged) + " renderer=" + rname
          + " p50=" + one_decimal(Float32(pct(works, 0.5))) + " p95=" + one_decimal(Float32(pct(works, 0.95))) + " max=" + one_decimal(Float32(pct(works, 1.0)))
          + " event_p95=" + one_decimal(Float32(pct(events, 0.95))) + " draw_p95=" + one_decimal(Float32(pct(draws, 0.95)))
          + " scene_p95=" + one_decimal(Float32(pct(scenes, 0.95))) + " batch_p95=" + one_decimal(Float32(pct(batches, 0.95)))
          + " paint_p95=" + one_decimal(Float32(pct(paints, 0.95))) + " sync_p95=" + one_decimal(Float32(pct(syncs, 0.95))) + " raster_p95=" + one_decimal(Float32(pct(rasters, 0.95)))
          + " draw_max=" + one_decimal(Float32(pct(draws, 1.0))) + " raster_max=" + one_decimal(Float32(pct(rasters, 1.0)))
          + " release_p95=" + one_decimal(Float32(pct(releases, 0.95))) + " release_max=" + one_decimal(Float32(pct(releases, 1.0)))
          + " after_max=" + one_decimal(Float32(pct(afters, 1.0))) + counts, flush=True)


def presented(clock: Int, mut wait: List[Int], mut shown: List[Float64]):
    """(framebench, D-7572) For each (frame counter, paint end µs) pair waiting: once GTK's frame timings for that frame
    are complete, the time from the paint's end to the compositor presenting it (wp_presentation, as GTK reads it) goes
    into shown; a frame GTK no longer keeps timings for (16 frames back) or that has no presentation time is dropped."""
    var keep = List[Int]()
    var k = 0
    while k + 1 < len(wait):
        var t = external_call["gdk_frame_clock_get_timings", Int](clock, Int64(wait[k])) if clock != 0 and wait[k] >= 0 else 0
        if t != 0 and external_call["gdk_frame_timings_get_complete", c_int](t) == 0:
            keep.append(wait[k])
            keep.append(wait[k + 1])
        elif t != 0:
            var pt = Int(external_call["gdk_frame_timings_get_presentation_time", Int64](t))
            if pt > 0:
                shown.append(Float64(pt - wait[k + 1]) / 1000.0)
        k += 2
    wait = keep^


def raster_once(widget: Int, renderer: Int):
    """The picture's paintable rendered whole to a texture by the window's renderer (framebench's raster)."""
    var paintable = external_call["gtk_picture_get_paintable", Int](widget)
    if paintable == 0 or renderer == 0:
        return
    var w = Float64(Int(external_call["gtk_widget_get_width", c_int](widget)))
    var h = Float64(Int(external_call["gtk_widget_get_height", c_int](widget)))
    var snap = external_call["gtk_snapshot_new", Int]()
    external_call["gdk_paintable_snapshot", NoneType](paintable, snap, w, h)
    var root = external_call["gtk_snapshot_free_to_node", Int](snap)
    if root != 0:
        var tex = external_call["gsk_renderer_render_texture", Int](renderer, root, 0)
        if tex != 0:
            external_call["g_object_unref", NoneType](tex)
        external_call["gsk_render_node_unref", NoneType](root)


def app_step_bench[A: App](host_addr: Int, label: String, what: String, n: Int):
    """noteswitch:N / omnibar:N / openall: (goal 79's race): App.bench_step(first canvas, "bench:<what>") changes the app's
    state N times; each is timed from the call to the frame that shows it, painted. Prints `<LABEL>: n= p50= p95= max=`
    (ms)."""
    var host = host_at[A](host_addr)
    if len(host[].canvases) == 0:
        print(label + ": no canvas", flush=True)
        return
    var ci = 0
    var style = host[].rt.shown.nodes[host[].canvases[ci].node].style
    bench_wait[A](host_addr, ci, 500_000_000)
    var times = List[Float64]()  # the work: the app's step and view, plus the canvas's draw of the frame that shows it
    var walls = List[Float64]()  # to that frame painted (includes waiting for the frame clock): the page's "frame after"
    var code_walls = List[Float64]()  # (D-8102) to the end of that frame's own paint
    if not host[].paint_timed:
        var clock = external_call["gtk_widget_get_frame_clock", Int](host[].window)
        if clock != 0:
            connect(clock, "before-paint", on_before_paint[A], host_addr)
            connect(clock, "after-paint", on_after_paint[A], host_addr)
            host[].paint_timed = True
    for _ in range(n):
        var hands0 = host[].canvases[ci].hands
        var t0 = perf_counter_ns()
        _ = host[].rt.app.bench_step(style, "bench:" + what)
        var d = host[].rt.refresh()  # (the app's state changed outside update(): its view again, as after an event)
        host[].apply(d, host_addr)
        var ev = Float64(Int(perf_counter_ns()) - Int(t0)) / 1e6
        var by = perf_counter_ns() + 3_000_000_000
        while host[].canvases[ci].hands == hands0 and perf_counter_ns() < by:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
        if host[].canvases[ci].hands != hands0:
            var dms = host[].canvases[ci].draw_ms  # (that frame's own draw)
            var shown_in = host[].canvases[ci].shown_frame if host[].canvases[ci].shown_frame >= 0 else host[].paints_done
            while host[].paint_timed and host[].paints_done <= shown_in and perf_counter_ns() < by:
                _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
            walls.append(Float64(Int(perf_counter_ns()) - Int(t0)) / 1e6)
            code_walls.append(max(walls[len(walls) - 1] - Float64(Int(external_call["g_get_monotonic_time", Int64]()) - host[].paint_end_us[shown_in % 64]) / 1000.0, 0.0))  # (D-8102: to the end of that paint)
            times.append(ev + dms)
            if getenv("MOJOUI_TRACE_FRAMES") == "1":
                print("TRACE: " + label + " step: event " + String(round(ev, 2)) + " draw " + String(round(host[].canvases[ci].draw_ms, 2)), flush=True)
        settle()
    sort(walls)
    sort(code_walls)
    var srt = times.copy()
    sort(srt)
    var k = len(srt)
    var p50 = srt[k // 2] if k > 0 else 0.0
    var p95 = srt[min(k - 1, Int(Float64(k) * 0.95))] if k > 0 else 0.0
    var mx = srt[k - 1] if k > 0 else 0.0
    var wall95 = walls[min(len(walls) - 1, Int(Float64(len(walls)) * 0.95))] if len(walls) > 0 else 0.0
    var cw95 = code_walls[min(len(code_walls) - 1, Int(Float64(len(code_walls)) * 0.95))] if len(code_walls) > 0 else 0.0
    print(label + ": n=" + String(k) + " wall_code_p95=" + String(round(cw95, 2)) + " wall_code_max=" + String(round(code_walls[len(code_walls) - 1] if len(code_walls) > 0 else 0.0, 2)) + " wall_p95=" + String(round(wall95, 2)) + " wall_max=" + String(round(walls[len(walls) - 1] if len(walls) > 0 else 0.0, 2)) + " p50=" + String(round(p50, 2)) + " p95=" + String(round(p95, 2))
          + " max=" + String(round(mx, 2)), flush=True)


def startup_mark(what: String):
    """MOJOUI_STARTUP_TRACE=1: the process's age at a start-up milestone (goal 79: where a cold start's time goes): the
    age by /proc (10 ms steps) at the first mark, then that plus the monotonic clock since it (µs steps)."""
    if getenv("MOJOUI_STARTUP_TRACE") != "":
        var base = getenv("MOJOUI_STARTUP_BASE")
        var now = Int(perf_counter_ns())
        var age = proc_age_ms()
        if base == "":
            var b = String(now) + " " + String(age)
            var k = String("MOJOUI_STARTUP_BASE")
            _ = external_call["setenv", c_int](k.as_c_string_span(), b.as_c_string_span(), c_int(1))
        else:
            try:
                var parts = base.split(" ")
                age = Float64(String(parts[1])) + Float64(now - Int(String(parts[0]))) / 1e6
            except:
                pass
        print("STARTUP: " + what + " at " + String(round(age, 1)) + " ms", flush=True)


def bench_wait[A: App](host_addr: Int, ci: Int, ns: Int):
    """Lets the canvas redraw and GTK paint (framebench's untimed steps), at most ns."""
    var host = host_at[A](host_addr)
    var by = perf_counter_ns() + ns
    var draws0 = host[].canvases[ci].draws
    while perf_counter_ns() < by:
        _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
        if host[].canvases[ci].draws != draws0 and not busy() and not host[].has_pending:
            settle()
            break


def tex_scale(k: Float64, bw: Float64, bh: Float64) -> Float64:
    """The scale a layer's texture is rendered at for a layer scale k: k, unless its bounds (bw × bh, the layer's
    units) would pass 4096 px; then the largest that fits (a big page at a big zoom is softer: GTK textures' cap)."""
    if bw <= 0 or bh <= 0:
        return k
    return min(k, 4096.0 / bw, 4096.0 / bh)


def node_children(node: Int, mut out: List[Int]):
    """A container node's children (else the node itself) onto out, unreferenced."""
    if external_call["gsk_render_node_get_node_type", c_int](node) == 1:  # GSK_CONTAINER_NODE
        for k in range(Int(external_call["gsk_container_node_get_n_children", c_uint](node))):
            out.append(external_call["gsk_container_node_get_child", Int](node, c_uint(k)))
    else:
        out.append(node)


def trimmed_node(old: Int, prev: Scene, i: Int, gone: List[Int]) -> Int:
    """Layer i's node after ops `gone` (of prev's layer i) were taken out, made of old's children for the rest: none
    built again (D-1707). 0 when nothing is left; -1 when old's children aren't one per op (a clip, a text run, an
    op that drew nothing), so the caller builds the layer as before."""
    var r = prev.layer_range(i)
    for op in range(r[0], r[1]):
        var kind = Int(prev.kinds[op])
        if kind != OP_POLY and kind != OP_STROKE and kind != OP_RECT and kind != OP_CIRCLE and kind != OP_LINE and kind != OP_IMAGE and kind != OP_FILL:
            return -1
    var kids = List[Int]()
    node_children(old, kids)
    if len(kids) != r[1] - r[0]:
        return -1
    var keep = List[Int]()
    var g = 0
    for k in range(len(kids)):
        if g < len(gone) and gone[g] == k:
            g += 1
            continue
        keep.append(kids[k])
    if len(keep) == 0:
        return 0
    if len(keep) == 1:
        return external_call["gsk_render_node_ref", Int](keep[0])
    var node = external_call["gsk_container_node_new", Int](Int(keep.unsafe_ptr()), c_uint(len(keep)))
    _ = len(keep)
    return node


def nodes_near(node: Int, box: List[Float64], pad: Float64) -> Int:
    """A container of node's children whose bounds come within pad of box ([x0, y0, x1, y1], the node's units): what a
    mend of that box must draw (D-1707: the renderer otherwise walks every child of a thousand-stroke layer). 0 when
    node isn't a container. A new reference."""
    if node == 0 or len(box) != 4 or external_call["gsk_render_node_get_node_type", c_int](node) != 1:  # GSK_CONTAINER_NODE
        return 0
    var b = List[Float32](length=4, fill=0)
    var near = List[Int]()
    for k in range(Int(external_call["gsk_container_node_get_n_children", c_uint](node))):
        var kid = external_call["gsk_container_node_get_child", Int](node, c_uint(k))
        external_call["gsk_render_node_get_bounds", NoneType](kid, Int(b.unsafe_ptr()))
        var x0 = Float64(b[0])
        var y0 = Float64(b[1])
        if x0 <= box[2] + pad and x0 + Float64(b[2]) >= box[0] - pad and y0 <= box[3] + pad and y0 + Float64(b[3]) >= box[1] - pad:
            near.append(kid)
    _ = len(b)
    var out = external_call["gsk_container_node_new", Int](Int(near.unsafe_ptr()), c_uint(len(near)))
    _ = len(near)
    return out


def joined(kept: Int, add: Int) -> Int:
    """One flat container node: what `kept` draws, then what `add` draws (a layer that only gained ops, D-1219). Flat,
    so a page that grows by a thousand strokes isn't a thousand containers deep. A new reference."""
    var kids = List[Int]()
    node_children(kept, kids)
    node_children(add, kids)
    var node = external_call["gsk_container_node_new", Int](Int(kids.unsafe_ptr()), c_uint(len(kids)))
    _ = len(kids)
    return node


def pct(xs: List[Float64], q: Float64) -> Float64:
    """The q-th quantile of xs (0 when empty)."""
    if len(xs) == 0:
        return 0
    var v = xs.copy()
    sort(v)
    return v[min(len(v) - 1, Int(q * Float64(len(v))))]


def settle():
    """Runs pending GTK work (such as a deferred rebuild) before the next test step; at most a second of it, so a view
    that draws every frame (an island while work runs in the background) doesn't hold the steps until the work ends."""
    var by = perf_counter_ns() + 1_000_000_000
    while external_call["g_main_context_pending", c_int](0) != 0 and perf_counter_ns() < by:
        _ = external_call["g_main_context_iteration", c_int](0, c_int(0))

def install_morph_css():
    """The view transition's settle (mojoui.transition): the content starts a little smaller (mui-morph-from: no transition, so
    it is there at once) and springs back to full size when that class goes (MORPH_SETTLE_GTK: the soft spring as a cubic-bezier).
    Once per display, over every theme (priority 802: the theme's sheet is 801)."""
    if app_data("mojoui-morph-css") != 0:
        return
    var sheet = (".mui-morph-root { transform: scale(1); transition: transform " + String(MORPH_SETTLE_MS) + "ms " + String(MORPH_SETTLE_GTK) + "; }\n"
                 + ".mui-morph-root.mui-morph-from { transform: scale(" + String(MORPH_FROM_SCALE) + "); transition: none; }\n")
    var provider = external_call["gtk_css_provider_new", Int]()
    external_call["gtk_css_provider_load_from_string", NoneType](provider, sheet.as_c_string_span())
    external_call["gtk_style_context_add_provider_for_display", NoneType](external_call["gdk_display_get_default", Int](), provider, c_uint(802))
    set_app_data("mojoui-morph-css", provider)


def on_morph_settled[A: App](host_addr: Int) abi("C") -> c_int:
    """A morph's settle is over: the content root takes off mui-morph-root (no transform, no transition left on it), unless
    another morph runs or settles still (its own end comes later)."""
    var host = host_at[A](host_addr)
    if host[].morph_pic == 0 and Int(perf_counter_ns()) >= host[].settle_end_ns and host[].toast_overlay != 0:
        remove_class(host[].toast_overlay, "mui-morph-root")
    return 0  # G_SOURCE_REMOVE


def on_unref_idle(obj: Int) abi("C") -> c_int:
    external_call["g_object_unref", NoneType](obj)
    return 0  # G_SOURCE_REMOVE


def on_morph_tick[A: App](widget: Int, clock: Int, host_addr: Int) abi("C") -> c_int:
    """Each frame of a view transition (GtkHost.morph_tick); a picture a newer morph replaced stops by itself."""
    var host = host_at[A](host_addr)
    if host[].morph_pic != widget:
        return 0  # G_SOURCE_REMOVE
    return 1 if host[].morph_tick(clock) else 0


def on_reveal_tick[A: App](widget: Int, clock: Int, host_addr: Int) abi("C") -> c_int:
    """Each frame until the Board is laid out: scroll its reveal child into view, then stop."""
    return 0 if host_at[A](host_addr)[].reveal() else 1


def on_tick[A: App](widget: Int, clock: Int, host_addr: Int) abi("C") -> c_int:
    if busy():
        return 1  # G_SOURCE_CONTINUE: try again next frame
    return 1 if host_at[A](host_addr)[].tick(get_index(widget), clock, host_addr) else 0  # 0: G_SOURCE_REMOVE


# (These two only set flags and add tick callbacks, so they're safe even while the host is busy.)
def on_window_resized[A: App](window: Int, pspec: Int, host_addr: Int) abi("C"):
    host_at[A](host_addr)[].arm_all(host_addr)  # canvases redraw at their new size
    queue_resize[A](host_addr)


def on_popover_map(popover: Int, data: Int) abi("C"):
    """A popover just showed: on the next idle turn (it can't take focus while it's still mapping) its first control
    takes the keyboard, so arrows move through its choices and Return picks one, as in a native menu."""
    _ = external_call["g_object_ref", Int](popover)  # (held until the idle turn: a rebuild may drop it before then)
    _ = external_call["g_idle_add", c_uint](on_popover_focus, popover)


def on_spotlight_map(popover: Int, wide: Int) abi("C"):
    """A walkthrough's card just showed: beside the view it points at when the window has the room there (right, else
    left), so it covers neither the view nor falls below the window; else below it."""
    var anchor = external_call["gtk_widget_get_parent", Int](popover)
    var root = external_call["gtk_widget_get_root", Int](popover)
    if anchor == 0 or root == 0:
        return
    var rect = List[Float32](length=4, fill=0)
    if external_call["gtk_widget_compute_bounds", c_int](anchor, root, Int(rect.unsafe_ptr())) == 0:
        return
    var left = Int(rect[0])
    var right = Int(external_call["gtk_widget_get_width", c_int](root)) - Int(rect[0] + rect[2])
    var side = 1 if right >= wide + 24 else (0 if left >= wide + 24 else 3)  # GTK_POS_RIGHT, _LEFT, _BOTTOM
    external_call["gtk_popover_set_position", NoneType](popover, c_int(side))


def on_popover_focus(popover: Int) abi("C") -> c_int:
    if external_call["gtk_widget_get_mapped", c_int](popover) != 0:
        _ = external_call["gtk_widget_child_focus", c_int](popover, c_int(0))  # GTK_DIR_TAB_FORWARD
    external_call["g_object_unref", NoneType](popover)
    return 0


def on_popover_key(controller: Int, keyval: c_uint, keycode: c_uint, state: c_uint, popover: Int) abi("C") -> c_int:
    """Up and Down move between a popover's controls (a popover isn't a window: GTK gives it no arrow keys)."""
    if keyval == 0xff54:  # Down
        _ = external_call["gtk_widget_child_focus", c_int](popover, c_int(0))  # GTK_DIR_TAB_FORWARD
        return 1
    if keyval == 0xff52:  # Up
        _ = external_call["gtk_widget_child_focus", c_int](popover, c_int(1))  # GTK_DIR_TAB_BACKWARD
        return 1
    return 0


def on_dark_changed[A: App](styles: Int, pspec: Int, host_addr: Int) abi("C"):
    """The system went dark or light: App.appearance on the next idle turn (this signal can fire inside apply_design,
    which the host's own scheme changes cause: those it skips)."""
    if host_at[A](host_addr)[].forcing_scheme:
        return
    _ = external_call["g_idle_add", c_uint](on_idle_appearance[A], host_addr)


def on_idle_appearance[A: App](host_addr: Int) abi("C") -> c_int:
    """Tells the app the system's light or dark (App.appearance); the canvases draw again. Once (G_SOURCE_REMOVE)."""
    var host = host_at[A](host_addr)
    if busy():  # (a rebuild is under way: try again in 50 ms, rather than spinning on every idle turn)
        _ = external_call["g_timeout_add", c_uint](c_uint(50), on_idle_appearance[A], host_addr)
        return 0
    var styles = external_call["adw_style_manager_get_default", Int]()
    var dark = external_call["adw_style_manager_get_dark", c_int](styles) != 0
    if (1 if dark else 0) == host[].dark_told:  # (the app already knows: nothing to redo, no list re-bound)
        return 0
    host[].dark_told = 1 if dark else 0
    var d = host[].rt.appearance(dark)
    host[].arm_all(host_addr)
    if d.rebuild or len(d.patches) > 0:
        host[].apply(d, host_addr)
    else:
        host[].apply_design(host_addr)
        host[].theme_webviews()  # (the widgets' pages follow light/dark live)
    return 0


comptime UNMEASURED = 10000  # a measured view's clamp before fit_measures has measured it


def on_clock_layout[A: App](clock: Int, host_addr: Int) abi("C"):
    if not busy():
        host_at[A](host_addr)[].fit_tables()
        host_at[A](host_addr)[].fit_measures()


def on_surface_layout[A: App](surface: Int, width: c_int, height: c_int, host_addr: Int) abi("C"):
    host_at[A](host_addr)[].arm_all(host_addr)  # the compositor resized the window (e.g. tiling)
    queue_resize[A](host_addr)


def queue_resize[A: App](host_addr: Int):
    """Tells the app the window's new size on the next idle turn (once, however many signals came)."""
    if app_data("mojoui-resize-queued") == 0:
        set_app_data("mojoui-resize-queued", 1)
        _ = external_call["g_idle_add", c_uint](on_idle_resize[A], host_addr)


def on_idle_resize[A: App](host_addr: Int) abi("C") -> c_int:
    if busy():
        return 1  # G_SOURCE_CONTINUE: after the widgets are up
    set_app_data("mojoui-resize-queued", 0)
    host_at[A](host_addr)[].tell_size(host_addr)
    return 0


def on_gaps_tick(widget: Int, clock: Int, data: Int) abi("C") -> c_int:
    """While a gaps: measure runs, every frame asks the window for the next (GDK_FRAME_CLOCK: a redraw each frame)."""
    if app_data("mojoui-gaps-ticking") == 0:
        return 0  # G_SOURCE_REMOVE
    external_call["gtk_widget_queue_draw", NoneType](widget)
    return 1


def on_before_paint[A: App](clock: Int, host_addr: Int) abi("C"):
    host_at[A](host_addr)[].paint_t0 = Int(perf_counter_ns())
    host_at[A](host_addr)[].in_paint = True


def on_after_paint[A: App](clock: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    host[].in_paint = False
    if host[].paint_t0 > 0:
        var took = Float64(Int(perf_counter_ns()) - host[].paint_t0) / 1e6
        host[].paint_ring[host[].paints_done % 64] = took
        host[].paint_counter[host[].paints_done % 64] = Int(external_call["gdk_frame_clock_get_frame_counter", Int64](clock))
        host[].paint_end_us[host[].paints_done % 64] = Int(external_call["g_get_monotonic_time", Int64]())
        host[].paints_done += 1
        host[].frame_paints.append(took)
        host[].frame_times.append(Int(external_call["gdk_frame_clock_get_frame_time", Int64](clock)) * 1000)
        var nf = len(host[].frame_times)  # (MOJOUI_TRACE, D-1702: a skipped frame says when, and how long GTK's paint took)
        if host[].rt.trace and nf > 1 and host[].frame_times[nf - 1] - host[].frame_times[nf - 2] > 34_000_000:
            print("TRACE: frame gap " + String((host[].frame_times[nf - 1] - host[].frame_times[nf - 2]) // 1_000_000)
                  + " ms at " + String(Int(perf_counter_ns()) // 1_000_000) + " ms, paint " + one_decimal(Float32(host[].frame_paints[len(host[].frame_paints) - 1])) + " ms", flush=True)
        if len(host[].frame_times) > 4096:
            host[].frame_times = List[Int]()
        if len(host[].frame_paints) > 4096:
            host[].frame_paints = List[Float64]()


def on_ahead_after_paint[A: App](clock: Int, host_addr: Int) abi("C"):
    """After each frame's paint (once the GPU 2D renderer runs): when a canvas will draw again next frame (animating),
    an idle turn draws it now, ahead (D-7560). Idle priority: input already waiting is handled first, and goes into it."""
    var host = host_at[A](host_addr)
    host[].offload_after_paint()  # (D-7570: whether GTK's subsurface shows each canvas's dmabuf frame)
    if not host[].draw_ahead or host[].g2d_state != 1:
        return
    var ft = Int(external_call["gdk_frame_clock_get_frame_time", Int64](clock))
    var out = List[Int64](length=2, fill=0)
    external_call["gdk_frame_clock_get_refresh_info", NoneType](clock, Int64(ft), Int(out.unsafe_ptr()), Int(out.unsafe_ptr()) + 8)
    var interval = Int(out[0]) if out[0] > 0 else 16667
    _ = len(out)
    host[].ahead_interval_us = interval
    host[].ahead_due_us = ft + interval
    if host[].ahead_queued:
        return
    var any = False
    for k in range(len(host[].canvases)):
        if host[].wants_ahead(k):
            any = True
    if not any:
        return
    host[].ahead_queued = True
    _ = external_call["g_idle_add", c_uint](on_ahead_idle[A], host_addr)


def on_ahead_idle[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    host[].ahead_queued = False
    if busy() or host[].has_pending:  # (mid-change: the tick draws it as usual)
        return 0
    host[].draw_ahead_now(host_addr)
    return 0  # G_SOURCE_REMOVE


def on_window_realize[A: App](window: Int, host_addr: Int) abi("C"):
    env_taken_back("GSK_RENDERER")  # (GTK picked the window's renderer when it was realized)
    var clock = external_call["gtk_widget_get_frame_clock", Int](window)
    if clock != 0 and host_at[A](host_addr)[].rt.trace:  # (MOJOUI_TRACE: the paint phase of every frame, for bench steps)
        connect(clock, "before-paint", on_before_paint[A], host_addr)
        connect(clock, "after-paint", on_after_paint[A], host_addr)
        host_at[A](host_addr)[].paint_timed = True
    if clock != 0:  # (after each layout: tables share their width as the web's do)
        connect(clock, "layout", on_clock_layout[A], host_addr)
    var surface = external_call["gtk_native_get_surface", Int](window)
    if surface != 0:
        connect_any(surface, "layout", on_surface_layout[A], host_addr)
        connect3(surface, "notify::scale", on_window_resized[A], host_addr)  # moved to a screen with another scale


def pen_pressure(controller: Int, test_pressure: Float64) -> Float64:
    """The pressure (0–1) of the event a gesture is handling, from GDK_AXIS_PRESSURE; 0 when the device has none (a
    mouse, a touchpad). A `stroke:` test step sets test_pressure (≥ 0), as a pen would have reported it."""
    if test_pressure >= 0:
        return test_pressure
    var ev = external_call["gtk_event_controller_get_current_event", Int](controller)
    if ev == 0:
        return 0
    var v = List[Float64](length=1, fill=0)
    if external_call["gdk_event_get_axis", c_int](ev, c_int(5), Int(v.unsafe_ptr())) == 0:  # GDK_AXIS_PRESSURE
        return 0
    return min(max(v[0], 0.0), 1.0)


def on_drag_begin[A: App](drag: Int, x0: Float64, y0: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(drag)
    if ci < 0 or ci >= len(host[].canvases):
        return
    host[].commit_composition(ci, host_addr)  # (before the press reaches the app: it may end the writing)
    if ci >= len(host[].canvases):
        return
    var at = host[].at_canvas(ci, drag, x0, y0)
    var x = at[0]
    var y = at[1]
    host[].canvases[ci].pressure = pen_pressure(drag, host[].canvases[ci].test_pressure)
    host[].canvases[ci].drag_x = 0
    host[].canvases[ci].drag_y = 0
    host[].canvases[ci].start_x = x
    host[].canvases[ci].start_y = y
    host[].canvases[ci].moved = False
    if host[].canvases[ci].keys != 0:  # keys go to the canvas pressed last
        _ = external_call["gtk_widget_grab_focus", c_int](host[].canvases[ci].widget)
        host[].key_node = host[].canvases[ci].node
    if not writing():
        host[].canvas_send(ci, PRESS, x, y, Float64(mods_of(drag)), 0, 1, host_addr)  # where a drag (or a tap) starts (dx: modifiers)


def on_drag_end[A: App](drag: Int, off_x: Float64, off_y: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(drag)
    if ci < 0 or ci >= len(host[].canvases) or not host[].canvases[ci].moved:
        return  # (a plain tap: the click gesture sends TAP)
    host[].canvases[ci].pressure = pen_pressure(drag, host[].canvases[ci].test_pressure)
    host[].canvas_send(ci, RELEASE, host[].canvases[ci].start_x + off_x, host[].canvases[ci].start_y + off_y, 0, 0, 1, host_addr)


def on_drag_update[A: App](drag: Int, off_x: Float64, off_y: Float64, host_addr: Int) abi("C"):
    if writing():
        return
    var host = host_at[A](host_addr)
    var ci = get_index(drag)
    if ci < 0 or ci >= len(host[].canvases):
        return
    host[].canvases[ci].pressure = pen_pressure(drag, host[].canvases[ci].test_pressure)
    # the places the pointer was since the last frame, which GDK puts into one event (a web page's getCoalescedEvents):
    # a pen's stroke keeps its shape when frames are slow
    var ev = external_call["gtk_event_controller_get_current_event", Int](drag)
    if ev != 0:
        var n = List[c_uint](length=1, fill=0)
        var coords = external_call["gdk_event_get_history", Int](ev, Int(n.unsafe_ptr()))
        if coords != 0:
            var at = List[Float64](length=2, fill=0)
            if external_call["gdk_event_get_position", c_int](ev, Int(at.unsafe_ptr()), Int(at.unsafe_ptr()) + 8) != 0:
                for k in range(Int(n[0])):
                    var rec = coords + k * 104  # (GdkTimeCoord: time, flags, axes[12])
                    var flags = Int(Pointer[UInt32, MutUntrackedOrigin](unsafe_from_address=rec + 4)[])
                    if (flags & 6) != 6:  # (GDK_AXIS_FLAG_X | GDK_AXIS_FLAG_Y)
                        continue
                    var hx = off_x + Pointer[Float64, MutUntrackedOrigin](unsafe_from_address=rec + 8 + 8)[] - at[0]
                    var hy = off_y + Pointer[Float64, MutUntrackedOrigin](unsafe_from_address=rec + 8 + 16)[] - at[1]
                    var px = host[].canvases[ci].drag_x
                    var py = host[].canvases[ci].drag_y
                    if abs(hx - px) + abs(hy - py) < 0.5:
                        continue
                    host[].canvases[ci].drag_x = hx
                    host[].canvases[ci].drag_y = hy
                    if abs(hx) + abs(hy) > 3:
                        host[].canvases[ci].moved = True
                    host[].canvas_send(ci, PAN, host[].canvases[ci].start_x + hx, host[].canvases[ci].start_y + hy, hx - px, hy - py, 1, host_addr)
                    if writing() or ci >= len(host[].canvases):  # (while a rebuild waits canvas_send holds the points in order: goal 81)
                        external_call["g_free", NoneType](coords)
                        return
            _ = at
            external_call["g_free", NoneType](coords)
        _ = n
    var dx = off_x - host[].canvases[ci].drag_x
    var dy = off_y - host[].canvases[ci].drag_y
    host[].canvases[ci].drag_x = off_x
    host[].canvases[ci].drag_y = off_y
    if abs(off_x) + abs(off_y) > 3:
        host[].canvases[ci].moved = True
    # where the pointer is now: the drag's start plus its offset (exact, and the same in test runs)
    host[].canvas_send(ci, PAN, host[].canvases[ci].start_x + off_x, host[].canvases[ci].start_y + off_y, dx, dy, 1, host_addr)


def on_scroll[A: App](scroll: Int, dx: Float64, dy: Float64, host_addr: Int) abi("C") -> c_int:
    """Mouse wheel / touchpad scroll: zoom around the pointer (4 notches = 2×). On a Canvas(scroll_pans=True) a plain
    scroll pans instead (WHEEL: dx, dy = how far the content moves, points; a notch = 40 points) and ctrl+scroll zooms
    (a touchpad pinch arrives through the zoom gesture, on_pinch)."""
    if writing():
        return 1
    var host = host_at[A](host_addr)
    var ci = get_index(scroll)
    if ci < 0 or ci >= len(host[].canvases) or (dy == 0 and dx == 0):
        return 1
    var at = host[].pointer(ci)
    var touchpad = external_call["gtk_event_controller_scroll_get_unit", c_int](scroll) == 1  # (surface pixels, not notches)
    var node = host[].canvases[ci].node
    var pans = False  # (as the screen the canvas is on says: the one before, while a rebuild waits)
    if busy():
        pans = 0 <= node < len(host[].built.nodes) and host[].built.nodes[node].spacing == 1
    else:
        pans = 0 <= node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].spacing == 1
    if pans and not host[].canvases[ci].test_zoom and (mods_of(scroll) & CTRL) == 0:
        var step = 1.0 if touchpad else 40.0
        host[].canvas_send(ci, WHEEL, at[0], at[1], -dx * step, -dy * step, 1, host_addr)
        return 1
    if dy == 0:
        return 1
    # A mouse wheel scrolls in notches; touchpads in surface pixels (100 px = 4 notches = 2×).
    var notches = dy / 25.0 if touchpad else dy
    host[].canvas_send(ci, ZOOM, at[0], at[1], 0, 0, 2.0 ** (-notches / 4.0), host_addr)
    return 1


def on_motion[A: App](motion: Int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(motion)
    if 0 <= ci < len(host[].canvases):
        var at = host[].at_canvas(ci, motion, x, y)  # (goal 79: the pointer on the picture, not the snap box around it)
        host[].canvases[ci].ptr_x = at[0]
        host[].canvases[ci].ptr_y = at[1]
        host[].canvases[ci].ptr_seen = True
        canvas_hover[A](host, ci, at[0], at[1], host_addr)


def canvas_hover[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], ci: Int, x: Float64, y: Float64, host_addr: Int):
    """Canvas(hover=True): the pointer's place (HOVER; -1, -1 when it left), skipped while an update runs or a rebuild
    waits (the next motion carries the place on); the leaving is held then (canvas_send), never skipped."""
    var node = host[].shown_at(host[].canvases[ci].node)  # (while a rebuild waits: the old screen's numbering, goal 81)
    if node < 0 and x < 0 and busy():  # (D-8906: a leave while a full rebuild waits, when no node is known: the screen still shown
        var b = host[].canvases[ci].node  # says whether it hovers; canvas_send holds the leave, so a hover never sticks)
        if 0 <= b < len(host[].built.nodes) and host[].built.nodes[b].kind == CANVAS and host[].built.nodes[b].text == "hover":
            host[].canvas_send(ci, HOVER, x, y, 0, 0, 1, host_addr)
        return
    if node < 0 or (busy() and x >= 0):  # (a motion while busy: the next one carries the place on; a leave is held, so a hover never sticks)
        return
    ref n = host[].rt.shown.nodes[node]
    if n.kind != CANVAS or n.text != "hover":
        return
    host[].canvas_send(ci, HOVER, x, y, 0, 0, 1, host_addr)


def on_motion_leave[A: App](motion: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(motion)
    if 0 <= ci < len(host[].canvases):
        canvas_hover[A](host, ci, -1, -1, host_addr)


def on_pinch_begin[A: App](pinch: Int, sequence: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(pinch)
    if 0 <= ci < len(host[].canvases):
        host[].canvases[ci].pinch = 1


def on_pinch[A: App](pinch: Int, scale: Float64, host_addr: Int) abi("C"):
    if writing() or scale <= 0:
        return
    var host = host_at[A](host_addr)
    var ci = get_index(pinch)
    if ci < 0 or ci >= len(host[].canvases):
        return
    var factor = scale / host[].canvases[ci].pinch
    host[].canvases[ci].pinch = scale
    var xy = List[Float64](length=2, fill=0)
    if external_call["gtk_gesture_get_bounding_box_center", c_int](pinch, Int(xy.unsafe_ptr()), Int(xy.unsafe_ptr()) + 8) == 0:
        var at = host[].pointer(ci)
        xy[0] = at[0]
        xy[1] = at[1]
    else:
        var at = host[].at_canvas(ci, pinch, xy[0], xy[1])
        xy[0] = at[0]
        xy[1] = at[1]
    host[].canvas_send(ci, ZOOM, xy[0], xy[1], 0, 0, factor, host_addr)
    _ = len(xy)


comptime GDK_NAMES: List[String] = ["Down", "Up", "Left", "Right", "Return", "KP_Enter", "Escape", "Tab", "ISO_Left_Tab",
                                     "BackSpace", "Delete", "Page_Down", "Page_Up", "Home", "End"]
comptime KEY_NAMES: List[String] = ["ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "Enter", "Enter", "Escape", "Tab", "Tab",
                                    "Backspace", "Delete", "PageDown", "PageUp", "Home", "End"]


def key_name(keyval: Int) -> String:
    """A GDK key as the web names it ("ArrowDown", "Enter", …), or the character it types."""
    var gdk = c_str(external_call["gdk_keyval_name", Int](c_uint(keyval)))
    var gdk_names = materialize[GDK_NAMES]()
    var names = materialize[KEY_NAMES]()
    for i in range(len(gdk_names)):
        if gdk == gdk_names[i]:
            return names[i]
    if gdk.startswith("F") and gdk.byte_length() <= 3 and gdk != "F":
        return gdk  # F1 … F12
    var cp = Int(external_call["gdk_keyval_to_unicode", c_uint](c_uint(keyval)))
    if cp >= 32 and cp != 127:
        return chr(cp)
    return gdk  # Shift_L, Control_L, … (apps ignore them)


def gdk_keyval(name: String) -> Int:
    """The other way (test steps): a web key name or a character → a GDK keyval."""
    var gdk_names = materialize[GDK_NAMES]()
    var names = materialize[KEY_NAMES]()
    for i in range(len(names)):
        if name == names[i]:
            var g = gdk_names[i]
            return Int(external_call["gdk_keyval_from_name", c_uint](g.as_c_string_span()))
    if name.startswith("F") and name.byte_length() <= 3 and name != "F":
        var f = name
        return Int(external_call["gdk_keyval_from_name", c_uint](f.as_c_string_span()))
    var count = 0
    for _ in name.codepoint_slices():
        count += 1
    if count > 1:  # (a GDK name, "Return", "BackSpace": goal 74 found "Return" sent as "R", D-7424)
        var n = name
        var kv = Int(external_call["gdk_keyval_from_name", c_uint](n.as_c_string_span()))
        if kv != 0 and kv != 0xFFFFFF:
            return kv
    for ch in name.codepoints():
        return Int(external_call["gdk_unicode_to_keyval", c_uint](ch.to_u32()))
    return 0


def holds_keyboard(w: Int) -> Bool:
    """The window's keyboard focus is w or inside it (a GtkEntry focuses its own inner text widget)."""
    var root = external_call["gtk_widget_get_root", Int](w)
    if root == 0:
        return False
    var f = external_call["gtk_root_get_focus", Int](root)
    return f != 0 and (f == w or Int(external_call["gtk_widget_is_ancestor", c_int](f, w)) != 0)


def on_key_pressed[A: App](keys: Int, keyval: c_uint, keycode: c_uint, state: c_uint, host_addr: Int) abi("C") -> c_int:
    if writing():
        return c_int(0)
    var host = host_at[A](host_addr)
    var ci = get_index(keys)
    if ci < 0 or ci >= len(host[].canvases):
        return c_int(0)
    if host[].im_wanted(ci):
        im_place[A](host_addr, ci)  # (the candidate window at the caret as it is drawn now, before the key opens one)
    if host[].im_key(ci, keys):
        return c_int(1)
    var s = Int(state)  # (no busy() test: a key that comes while a rebuild waits is held by canvas_key, goal 81's M4; the host's own writes stopped above)
    var mods = (SHIFT if (s & 1) != 0 else 0) + (CTRL if (s & 4) != 0 else 0) + (ALT if (s & 8) != 0 else 0)
    var name = key_name(Int(keyval))
    # (goal 79) Ctrl+V on a canvas that takes pastes: the system clipboard is read for it. Decided from the screen as it is
    # before the key goes (D-8906): the key itself may start a full rebuild, and while one waits the canvas's node reads -1;
    # then the key is held with the paste and the clipboard is read when it is sent (drain_held), in its place.
    var paste = (mods & CTRL) != 0 and (name == "v" or name == "V")
    var pn = host[].shown_at(host[].canvases[ci].node)  # (while a rebuild waits: the old screen's numbering)
    var style = host[].rt.shown.nodes[pn].style if pn >= 0 else -1
    var held_paste = paste and pn < 0 and busy()
    host[].canvas_key(ci, name, mods, host_addr, held_paste)
    if paste and pn >= 0 and ci < len(host[].canvases) and host[].rt.app.takes_paste(style):
        host[].read_paste(ci, style, host_addr)
    if not busy():
        im_place[A](host_addr, ci)
    # handled (so Tab and the arrows don't move focus away), except shortcuts the window may own
    return c_int(0 if (mods & (CTRL | ALT)) != 0 and name != "Home" and name != "End" else 1)


def on_key_released[A: App](keys: Int, keyval: c_uint, keycode: c_uint, state: c_uint, host_addr: Int) abi("C"):
    """A modifier came up (mojoui.doubletap): KEY named KeyUp:Control_L …; other keys' releases aren't sent."""
    var host = host_at[A](host_addr)
    var ci = get_index(keys)
    if ci >= 0 and ci < len(host[].canvases) and host[].im_key(ci, keys):
        return
    if writing() or not host[].rt.app.hears_key_ups():  # (while a rebuild waits canvas_key holds it: goal 81)
        return
    var name = key_name(Int(keyval))
    if ci >= 0 and ci < len(host[].canvases) and (name.startswith("Control_") or name.startswith("Meta_") or name.startswith("Alt_") or name.startswith("Shift_") or name.startswith("Super_")):
        host[].canvas_key(ci, "KeyUp:" + name, 0, host_addr)


def on_canvas_focus[A: App](ctl: Int, host_addr: Int) abi("C"):
    host_at[A](host_addr)[].im_follow()


def on_canvas_unfocus[A: App](ctl: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var ci = get_index(ctl)
    if ci >= 0 and ci < len(host[].canvases):
        host[].commit_composition(ci, host_addr)
        if ci < len(host[].canvases):
            host[].im_focus(ci, False)


def on_im_commit[A: App](im: Int, text: Int, host_addr: Int) abi("C"):
    """The input method committed text: IME_COMMIT to the canvas (and the composition, if any, is over)."""
    var host = host_at[A](host_addr)
    var ci = get_index(im)
    if ci < 0 or ci >= len(host[].canvases):
        return
    var t = c_str(text)
    host[].canvases[ci].composing = ""
    host[].canvases[ci].committed = True
    host[].canvases[ci].test_preedit_on = False
    host[].canvas_words(ci, IME_COMMIT, t, host_addr)
    host[].canvas_words(ci, IME_PREEDIT, "", host_addr)


def on_im_preedit[A: App](im: Int, host_addr: Int) abi("C"):
    """The input method's composition changed: IME_PREEDIT with its text and cursor, and where the candidate window is."""
    var host = host_at[A](host_addr)
    var ci = get_index(im)
    if ci < 0 or ci >= len(host[].canvases):
        return
    var text = String("")
    var cursor = 0
    if host[].canvases[ci].test_preedit_on:
        text = host[].canvases[ci].test_preedit
        cursor = text.byte_length()
    else:
        var sp = List[Int](length=1, fill=0)
        var at = List[Int](length=1, fill=0)
        var cur = List[c_int](length=1, fill=0)
        external_call["gtk_im_context_get_preedit_string", NoneType](im, Int(sp.unsafe_ptr()), Int(at.unsafe_ptr()), Int(cur.unsafe_ptr()))
        text = c_str(sp[0])
        cursor = Int(cur[0])
        if sp[0] != 0:
            external_call["g_free", NoneType](sp[0])
        if at[0] != 0:
            external_call["pango_attr_list_unref", NoneType](at[0])
        _ = cur
    host[].canvases[ci].composing = text
    var c = host[].canvases[ci].copy()
    host[].canvas_words(ci, IME_PREEDIT, text, host_addr, Float64(c.im_x), Float64(c.im_y), Float64(c.im_w), Float64(c.im_h), Float64(cursor))


def on_paste_read[A: App](clipboard: Int, result: Int, host_addr: Int) abi("C"):
    """The system clipboard's text, read for a paste: PASTE to the canvas it was pressed in, wherever the screen has it
    now (paste_node follows rebuilds)."""
    var host = host_at[A](host_addr)
    var t = external_call["gdk_clipboard_read_text_finish", Int](clipboard, result, 0)
    if t == 0:
        host[].paste_node = -1
        return
    var text = c_str(t)
    external_call["g_free", NoneType](t)
    var ci = host[].paste_canvas()
    host[].canvas_words(ci, PASTE, text, host_addr)




def on_paste_texture[A: App](clipboard: Int, result: Int, host_addr: Int) abi("C"):
    """(goal 82) The clipboard's picture, read for a paste: written as a PNG, its path to the canvas as PASTE_FILE."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var tex = external_call["gdk_clipboard_read_texture_finish", Int](clipboard, result, Int(err.unsafe_ptr()))
    if err[0] != 0:
        external_call["g_error_free", NoneType](err[0])
    var ci = host[].paste_canvas()
    if tex == 0:
        return
    var path = paste_png_path()  # (goal 84: a private 0700 folder per user, mojoui.pastefile; the app releases it once copied)
    if path == "":
        external_call["g_object_unref", NoneType](tex)
        print("mojoui: the pasted picture couldn't be written: no private folder for it", flush=True)
        return
    var ok = external_call["gdk_texture_save_to_png", c_int](tex, path.as_c_string_span())
    external_call["g_object_unref", NoneType](tex)
    if ok == 0 or not written_paste(path):
        print("mojoui: the pasted picture couldn't be written to " + path, flush=True)
        return
    print("PASTE: picture " + path, flush=True)
    host[].canvas_words(ci, PASTE_FILE, path, host_addr)


def on_paste_files[A: App](clipboard: Int, result: Int, host_addr: Int) abi("C"):
    """(goal 82) Files copied in the file manager, read for a paste: each path to the canvas as PASTE_FILE."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var value = external_call["gdk_clipboard_read_value_finish", Int](clipboard, result, Int(err.unsafe_ptr()))
    if err[0] != 0:
        external_call["g_error_free", NoneType](err[0])
    var ci = host[].paste_canvas()
    if value == 0:
        return
    var files = external_call["g_value_get_boxed", Int](value)
    if files == 0:
        return
    var list = external_call["gdk_file_list_get_files", Int](files)
    var paths = List[String]()
    var at = list
    while at != 0:
        var file = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at)[]
        var raw = external_call["g_file_get_path", Int](file)
        if raw != 0:
            paths.append(c_str(raw))
            external_call["g_free", NoneType](raw)
        at = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=at + 8)[]
    external_call["g_slist_free", NoneType](list)
    for p in paths:
        print("PASTE: file " + p, flush=True)
        host[].canvas_words(ci, PASTE_FILE, p, host_addr)


def im_place[A: App](host_addr: Int, ci: Int):
    """Tells canvas ci's input method where the app's caret is (App.caret), so its candidate window opens there."""
    var host = host_at[A](host_addr)
    ref c = host[].canvases[ci]
    var n = host[].shown_at(c.node)  # (while a rebuild waits: the old screen's numbering)
    if c.im == 0 or n < 0:
        return
    var r = host[].rt.app.caret(host[].rt.shown.nodes[n].style)
    if r[0] < 0:
        return
    var rect = List[c_int](length=4, fill=0)
    rect[0] = c_int(Int(r[0]))
    rect[1] = c_int(Int(r[1]))
    rect[2] = c_int(max(1, Int(r[2])))
    rect[3] = c_int(max(1, Int(r[3])))
    external_call["gtk_im_context_set_cursor_location", NoneType](c.im, Int(rect.unsafe_ptr()))
    c.im_x = Int(rect[0])
    c.im_y = Int(rect[1])
    c.im_w = Int(rect[2])
    c.im_h = Int(rect[3])
    _ = rect


def on_field_key[A: App](keys: Int, keyval: c_uint, keycode: c_uint, state: c_uint, host_addr: Int) abi("C") -> c_int:
    """Escape in a field with on_cancel."""
    if writing() or key_name(Int(keyval)) != "Escape":
        return c_int(0)
    var host = host_at[A](host_addr)
    var node = get_node(keys)
    if node < 0 or node >= len(host[].widgets) or host[].widgets[node] == 0:
        return c_int(0)
    var text = c_str(external_call["gtk_editable_get_text", Int](host[].widgets[node]))
    host[].cancel_field(node, text, host_addr)
    return c_int(1)


def on_image_released[A: App](tap: Int, presses: c_int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    """A click on an Image(on_tap=…): its message, as a button's."""
    if writing():
        return
    var host = host_at[A](host_addr)
    var node = get_node(external_call["gtk_event_controller_get_widget", Int](tap))
    if node >= 0:
        host[].send(node, False, "", 0, host_addr)


def on_secondary_released[A: App](click: Int, presses: c_int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    """A right click on a canvas: SECONDARY at (x, y), where the app may open a context menu."""
    if writing():
        return
    var host = host_at[A](host_addr)
    var ci = get_index(click)
    if ci < 0 or ci >= len(host[].canvases):
        return
    var at = host[].at_canvas(ci, click, x, y)
    host[].canvas_send(ci, SECONDARY, at[0], at[1], 0, 0, 1, host_addr)


def on_item_clicked[A: App](button: Int, host_addr: Int) abi("C"):
    """A menu item: close the menu it's in, then send its message like a button."""
    if writing():
        return
    var host = host_at[A](host_addr)
    var popover = external_call["gtk_widget_get_ancestor", Int](button, external_call["gtk_popover_get_type", Int]())
    while popover != 0:  # a submenu's popover sits inside the menu's: close them all
        var outer = external_call["gtk_widget_get_parent", Int](popover)
        set_node(popover, -1)  # (closing by choosing isn't on_close)
        external_call["gtk_popover_popdown", NoneType](popover)
        popover = external_call["gtk_widget_get_ancestor", Int](outer, external_call["gtk_popover_get_type", Int]()) if outer != 0 else 0
    var node = get_node(button)
    if node >= 0:
        host[].send(node, False, "", 0, host_addr)


def on_menu_closed[A: App](popover: Int, host_addr: Int) abi("C"):
    """A context menu or popover dismissed (a click elsewhere, Escape): the app's on_close takes it out of the view."""
    if writing():
        return
    var node = get_node(popover)
    if node < 0:
        return
    var host = host_at[A](host_addr)
    if node < len(host[].kinds) and (host[].kinds[node] == MENU or host[].kinds[node] == POPOVER):
        host[].send(node, True, "", 0, host_addr)


def on_overlay_close[A: App](button: Int, host_addr: Int) abi("C"):
    """A dialog's ✕: on_close."""
    if writing():
        return
    var node = get_node(button)
    var host = host_at[A](host_addr)
    if node >= 0:
        host[].send(node, True, "", 0, host_addr)


def on_dialog_closed[A: App](dialog: Int, host_addr: Int) abi("C"):
    """A dialog closed by Escape (or its ✕): on_close, unless the screen is being replaced."""
    if writing():
        return
    var node = get_node(dialog)
    if node < 0:
        return
    var host = host_at[A](host_addr)
    if node < len(host[].kinds) and host[].kinds[node] == DIALOG:
        host[].send(node, True, "", 0, host_addr)


def on_toast_action[A: App](toast: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var node = get_node(toast)
    if node >= 0:
        host_at[A](host_addr)[].send(node, False, "", 0, host_addr)


def on_toast_dismissed[A: App](toast: Int, host_addr: Int) abi("C"):
    """The toast's time ran out (or its ✕): on_close takes it out of the view."""
    if writing():
        return
    var node = get_node(toast)
    var host = host_at[A](host_addr)
    if node >= 0 and node < len(host[].kinds) and host[].kinds[node] == TOAST:
        host[].send(node, True, "", 0, host_addr)


def shortcut_name(keyval: Int, state: Int) -> String:
    """A key press as a menu shortcut ("Ctrl+Shift+S", "F5"); "" when it's plain typing."""
    var ctrl = state & 4 != 0
    var shift = state & 1 != 0
    var alt = state & 8 != 0
    var super_ = state & (0x4000000 | 0x10000000) != 0  # GDK_SUPER_MASK, GDK_META_MASK (the Super key; goal 78's canvas keys)
    var name = key_name(keyval)
    var fkey = name.startswith("F") and name.byte_length() <= 3 and name != "F"
    if not (ctrl or alt or super_ or fkey):
        return ""
    if name.byte_length() == 1:
        name = name.upper()
    elif name == ",":
        name = ","
    return ("Super+" if super_ else "") + ("Ctrl+" if ctrl else "") + ("Shift+" if shift else "") + ("Alt+" if alt else "") + name


def on_shortcut_pressed[A: App](controller: Int, keyval: c_uint, keycode: c_uint, state: c_uint, host_addr: Int) abi("C") -> c_int:
    """A key pressed anywhere in the window: the menu item declaring it as its shortcut fires (and the key stops here)."""
    if Int(keyval) == 0xff09 or Int(keyval) == 0xfe20:  # Tab, ISO_Left_Tab (goal 34b M1b)
        var host = host_at[A](host_addr)
        var wv = webviews_at(host[].webviews)
        wv[].tab_at = Int(external_call["g_get_monotonic_time", Int64]())
        wv[].tab_back = Int(keyval) == 0xfe20 or (Int(state) & 1) != 0
        var w = external_call["gtk_root_get_focus", Int](host[].window)
        while w != 0:  # a widget's view has the keyboard: its page takes the Tab (its widget first, then its next stop or out)
            var k = wv[].slot_by(w)
            if k >= 0:
                webview_send(host[].webviews, k, '{"tab":"' + ("back" if wv[].tab_back else "forward") + '"}')
                return 1
            w = external_call["gtk_widget_get_parent", Int](w)
        return 0  # (elsewhere GTK moves the focus; a view it lands in focuses its first or last stop)
    if writing():
        return 0
    var name = shortcut_name(Int(keyval), Int(state))
    if name == "":
        return 0
    var host = host_at[A](host_addr)
    if name == "Ctrl+C" or name == "Ctrl+X" or name == "Ctrl+V" or name == "Ctrl+A" or name == "Ctrl+Z":
        var focus = external_call["gtk_root_get_focus", Int](host[].window)
        if focus != 0 and (external_call["g_type_check_instance_is_a", c_int](focus, external_call["gtk_editable_get_type", Int]()) != 0
                           or external_call["g_type_check_instance_is_a", c_int](focus, external_call["gtk_text_view_get_type", Int]()) != 0):
            return 0  # a text field's own copy, cut, paste, select all and undo
    var typed_in = external_call["gtk_root_get_focus", Int](host[].window)
    if typed_in != 0 and (external_call["g_type_check_instance_is_a", c_int](typed_in, external_call["gtk_editable_get_type", Int]()) != 0
                          or external_call["g_type_check_instance_is_a", c_int](typed_in, external_call["gtk_text_view_get_type", Int]()) != 0):
        var key = key_name(Int(keyval))
        if key.startswith("Arrow") or key == "Home" or key == "End" or key.startswith("Page") or ((Int(state) & 8) != 0 and (Int(state) & 4) == 0 and key.byte_length() == 1):
            return 0  # (a field's own word jumps and selections: never a canvas's Arrange keys, goal 78)
    return c_int(1 if host[].shortcut(name, host_addr) else 0)  # (held while a rebuild waits: goal 81)


def on_escape_pressed[A: App](controller: Int, keyval: c_uint, keycode: c_uint, state: c_uint, host_addr: Int) abi("C") -> c_int:
    """An Escape no widget took (it bubbled up to the window): the enabled menu item declaring the shortcut "Escape" fires
    (omxplorer: close the docked panel). Never from a text field (its own Escape), never while busy (goal 76)."""
    if Int(keyval) != 0xff1b or busy():
        return 0
    var host = host_at[A](host_addr)
    var focus = external_call["gtk_root_get_focus", Int](host[].window)
    if focus != 0 and (external_call["g_type_check_instance_is_a", c_int](focus, external_call["gtk_editable_get_type", Int]()) != 0
                       or external_call["g_type_check_instance_is_a", c_int](focus, external_call["gtk_text_view_get_type", Int]()) != 0):
        return 0
    for i in range(len(host[].rt.shown.nodes)):
        ref n = host[].rt.shown.nodes[i]
        if n.kind == ITEM and len(n.options) > 0 and n.options[0] == "Escape" and n.value & DISABLED == 0 and n.msg != 0:
            host[].send(i, False, "", 0, host_addr)
            return 1
    return 0


def animations_enabled() -> Bool:
    """GtkSettings' gtk-enable-animations (off when the person asked for less motion)."""
    var settings = external_call["gtk_settings_get_default", Int]()
    if settings == 0:
        return True
    var on = List[c_int](length=1, fill=1)
    var name = String("gtk-enable-animations")
    external_call["g_object_get", NoneType, num_fixed_args=2](settings, name.as_c_string_span(), Int(on.unsafe_ptr()), 0)
    var result = on[0] != 0
    _ = len(on)
    return result


def mods_of(controller: Int) -> Int:
    """SHIFT, CTRL and ALT held during the controller's current event (a Shift+click extends a selection)."""
    var st = Int(external_call["gtk_event_controller_get_current_event_state", c_uint](controller))
    return (SHIFT if (st & 1) != 0 else 0) + (CTRL if (st & 4) != 0 else 0) + (ALT if (st & 8) != 0 else 0)


def on_click_released[A: App](click: Int, presses: c_int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    if writing():
        return
    var host = host_at[A](host_addr)
    var ci = get_index(click)
    if ci < 0 or ci >= len(host[].canvases) or host[].canvases[ci].moved:
        return
    var at = host[].at_canvas(ci, click, x, y)
    host[].canvas_send(ci, DOUBLE if presses == 2 else TAP, at[0], at[1], Float64(mods_of(click)), 0, 1, host_addr)  # (the first click of a double was a TAP; dx: modifiers)


def on_release_retry[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    if not host[].release_hold:
        return 0
    if busy():
        return 1  # (again in 5 ms)
    host[].release_hold = False
    _ = end_hold[A](host, host_addr)
    return 0


def board_object[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], drag: Int) -> Int:
    """The object this board gesture is dragging (its index in host.boards), or -1."""
    var bi = get_index(drag)
    while 0 <= bi < len(host[].boards) and host[].boards[bi].drag == drag:
        if host[].boards[bi].active:
            return bi
        bi += 1
    return -1


comptime BOARD_DRAG_KEY = "mui-board-drag"


def on_board_motion[A: App](motion: Int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    """The pointer over a tiled Board: a resize cursor over a card's corner (its grip), a move cursor over its header,
    the default elsewhere (goal 56: a corner that drags but says nothing wasn't found)."""
    var host = host_at[A](host_addr)
    var key = String(BOARD_DRAG_KEY)
    var drag = external_call["g_object_get_data", Int](motion, key.as_c_string_span())
    var first = get_index(drag)
    if first < 0 or first >= len(host[].boards):
        return
    if is_free(host[].rt.shown.nodes[host[].boards[first].board].text):  # (a free canvas: each edge and corner has its own cursor)
        var hit = free_hit[A](host, drag, x, y)
        var name = handle_cursor(hit[1]) if hit[0] >= 0 else String("")
        if name == "":
            external_call["gtk_widget_set_cursor", NoneType](host[].boards[first].fixed, Int(0))
        else:
            external_call["gtk_widget_set_cursor_from_name", NoneType](host[].boards[first].fixed, name.as_c_string_span())
        return
    var cursor = String("")
    var bi = first
    while bi < len(host[].boards) and host[].boards[bi].drag == drag:
        ref b = host[].boards[bi]
        var now = host[].shown_at(b.node)
        if now < 0:
            return
        ref n = host[].rt.shown.nodes[now]
        var w = Float64(Int(external_call["gtk_widget_get_width", c_int](b.widget)))
        var h = Float64(Int(external_call["gtk_widget_get_height", c_int](b.widget)))
        var lx = x - Float64(n.x)
        var ly = y - Float64(n.y)
        if 0.0 <= lx and lx < w and 0.0 <= ly and ly < h and n.kind != FIELD:  # (an in-place editor is typed in, never dragged: drag-begin's rule)
            cursor = String("nwse-resize") if lx > w - 24 and ly > h - 24 else (String("move") if ly < 44 else String(""))
        bi += 1
    var fixed = host[].boards[first].fixed
    if cursor == "":
        external_call["gtk_widget_set_cursor", NoneType](fixed, Int(0))
    else:
        external_call["gtk_widget_set_cursor_from_name", NoneType](fixed, cursor.as_c_string_span())


def free_hit[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], drag: Int, x: Float64, y: Float64) -> Tuple[Int, Int]:
    """On a free canvas: the card under x, y (the Board's coordinates; what draws on top first: a card dragged last is
    raised) and the handle there (mojoui.freeboard.handle_at, in the card's own points); (-1, HANDLE_NONE) when none.
    An in-place editor and the snap guides are never grabbed."""
    var first = get_index(drag)
    if first < 0 or first >= len(host[].boards):
        return (-1, HANDLE_NONE)
    var fixed = host[].boards[first].fixed
    var sc = board_scale(host[].rt.shown.nodes[host[].boards[first].board])
    var cur = external_call["gtk_widget_get_last_child", Int](fixed)
    while cur != 0:
        var bi = first
        while bi < len(host[].boards) and host[].boards[bi].drag == drag:
            if host[].boards[bi].widget == cur:
                break
            bi += 1
        if bi < len(host[].boards) and host[].boards[bi].drag == drag:
            ref n = host[].rt.shown.nodes[host[].boards[bi].node]
            var w = Int(external_call["gtk_widget_get_width", c_int](cur))
            var h = Int(external_call["gtk_widget_get_height", c_int](cur))
            var lx = Int((x - Float64(n.x) * sc) / sc)
            var ly = Int((y - Float64(n.y) * sc) / sc)
            if n.name != "board-guide" and 0 <= lx < w and 0 <= ly < h:
                if n.kind == FIELD:
                    return (-1, HANDLE_NONE)
                return (bi, handle_at(w, h, lx, ly))
        cur = external_call["gtk_widget_get_prev_sibling", Int](cur)
    return (-1, HANDLE_NONE)


def free_send[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], bi: Int, kind: Int, off_x: Float64, off_y: Float64, alt: Bool, host_addr: Int, first: Bool = False):
    """A free canvas's drag to the app: a motion frame (BOARD_LIVE; `first`: the drag's first, it starts afresh) or its end
    (PAN / ZOOM), in the page's points: the gesture's offset from its base at the zoom it's measured at. A zoom mid-drag
    restarts the press where the last frame sent was, at the new zoom, as a first frame (review 3; the web does the same)."""
    var sc = board_scale(host[].rt.shown.nodes[host[].boards[bi].board])
    var restart = first
    if sc != host[].boards[bi].zscale:
        host[].boards[bi].zscale = sc
        host[].boards[bi].base_x = host[].boards[bi].sent_x
        host[].boards[bi].base_y = host[].boards[bi].sent_y
        restart = True
    var b = host[].boards[bi].copy()
    var handle = b.handle + (NO_SNAP if alt or host[].test_alt else 0) + (FIRST_FRAME if restart else 0)
    var d = host[].rt.gesture(b.board, kind, Float64(b.index), Float64(handle), (off_x - b.base_x) / b.zscale, (off_y - b.base_y) / b.zscale, 1)
    if 0 <= bi < len(host[].boards):
        host[].boards[bi].sent_x = off_x
        host[].boards[bi].sent_y = off_y
    host[].apply(d, host_addr)


def on_board_drag_begin[A: App](drag: Int, x: Float64, y: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var first = get_index(drag)
    if first < 0 or first >= len(host[].boards):
        return
    if is_free(host[].rt.shown.nodes[host[].boards[first].board].text):  # (a free canvas, mojoui.freeboard)
        var hit = free_hit[A](host, drag, x, y)
        var holds = host[].rt.shown.nodes[host[].boards[first].board].hint != ""
        host[].held = False
        host[].hold_bi = -1
        if hit[0] >= 0 and not busy():  # (a press on a card that isn't the focused one: it takes the focus, as a window manager's click)
            var pb = host[].boards[hit[0]].copy()
            if board_tone(host[].rt.shown.nodes[pb.board], pb.index) != 5:
                var d = host[].rt.gesture(pb.board, BOARD_PICK, Float64(pb.index), 0, 0, 0, 1)
                host[].apply(d, host_addr)
        if hit[0] < 0 or (hit[1] == HANDLE_NONE and not holds):
            external_call["gtk_gesture_set_state", c_int](drag, c_int(2))  # (the card's own content: it isn't ours)
            return
        ref b = host[].boards[hit[0]]
        b.handle = hit[1]
        b.live = False
        b.zscale = board_scale(host[].rt.shown.nodes[b.board])  # (offsets measured at the press's zoom, from the press)
        b.base_x = 0
        b.base_y = 0
        b.sent_x = 0
        b.sent_y = 0
        b.active = hit[1] != HANDLE_NONE
        b.resizing = hit[1] != HANDLE_NONE and hit[1] != HANDLE_MOVE
        if b.resizing:  # (an edge or a corner: claimed now, so the card's content never sees the press)
            external_call["gtk_gesture_set_state", c_int](drag, c_int(1))  # GTK_EVENT_SEQUENCE_CLAIMED
        elif holds:
            host[].hold_bi = hit[0]
            host[].hold_serial += 1
            host[].hold_x = x
            host[].hold_y = y
            host[].hold_t0 = Int(perf_counter_ns())
            _ = external_call["g_timeout_add", c_uint](c_uint(HOLD_MS), on_hold_timer[A], host_addr)
        return
    var last = first
    while last + 1 < len(host[].boards) and host[].boards[last + 1].drag == drag:
        last += 1
    var bi = last  # the topmost object under the pointer (later children draw above earlier ones)
    while bi >= first:
        ref b = host[].boards[bi]
        var now = host[].shown_at(b.node)
        var page = host[].shown_at(b.board)
        if now < 0 or page < 0:
            bi -= 1
            continue
        ref n = host[].rt.shown.nodes[now]
        var w = Float64(Int(external_call["gtk_widget_get_width", c_int](b.widget)))
        var h = Float64(Int(external_call["gtk_widget_get_height", c_int](b.widget)))
        var lx = x - Float64(n.x)
        var ly = y - Float64(n.y)
        if 0.0 <= lx and lx < w and 0.0 <= ly and ly < h:
            if n.kind == FIELD:  # an in-place editor floating on the page: it's typed in, never dragged
                external_call["gtk_gesture_set_state", c_int](drag, c_int(2))
                return
            host[].boards[bi].resizing = lx > w - 24 and ly > h - 24
            host[].boards[bi].active = host[].boards[bi].resizing or ly < 44  # the header moves it; the rest is the object's own
            var holds = host[].rt.shown.nodes[page].hint != ""  # (Board(on_hold=…): a press held still is a hold)
            host[].held = False
            host[].hold_bi = -1
            if holds and not host[].boards[bi].resizing:
                host[].hold_bi = bi
                host[].hold_serial += 1
                host[].hold_x = x
                host[].hold_y = y
                host[].hold_t0 = Int(perf_counter_ns())
                _ = external_call["g_timeout_add", c_uint](c_uint(HOLD_MS), on_hold_timer[A], host_addr)
            if not host[].boards[bi].active and not holds:
                external_call["gtk_gesture_set_state", c_int](drag, c_int(2))  # GTK_EVENT_SEQUENCE_DENIED
            return
        bi -= 1
    external_call["gtk_gesture_set_state", c_int](drag, c_int(2))  # nothing under it


def on_hold_timer[A: App](host_addr: Int) abi("C") -> c_int:
    """HOLD_MS after a press on a Board child (Board(on_hold=…)): still pressed and still: the app hears "hold"."""
    var host = host_at[A](host_addr)
    var bi = host[].hold_bi
    if bi < 0 or host[].held or bi >= len(host[].boards):
        return 0
    if Int(perf_counter_ns()) - host[].hold_t0 < (HOLD_MS - 10) * 1_000_000:  # (an earlier press's timer: this press's own comes)
        return 0
    if busy():  # (mid-update: a moment later)
        _ = external_call["g_timeout_add", c_uint](c_uint(5), on_hold_timer[A], host_addr)
        return 0
    host[].held = True
    var b = host[].boards[bi].copy()
    var d = host[].rt.gesture(b.board, PRESS, Float64(b.index), 0, host[].hold_x, host[].hold_y, 1)
    host[].apply(d, host_addr)
    return 0


def end_hold[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], host_addr: Int) -> Bool:
    """The press ended (or moved away): a hold that was sent hears "release". True when one was."""
    var bi = host[].hold_bi
    var was = host[].held
    host[].hold_bi = -1
    host[].held = False
    if not was or bi < 0 or bi >= len(host[].boards):
        return False
    var b = host[].boards[bi].copy()
    var d = host[].rt.gesture(b.board, RELEASE, Float64(b.index), 0, host[].hold_x, host[].hold_y, 1)
    host[].apply(d, host_addr)
    return True


def on_board_drag_update[A: App](drag: Int, off_x: Float64, off_y: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    if host[].hold_bi >= 0 and not host[].held and abs(off_x) + abs(off_y) > 8:  # (it moved: a drag, not a hold)
        host[].hold_bi = -1
    if busy():
        return
    var bi = board_object[A](host, drag)
    if bi < 0:
        return
    if is_free(host[].rt.shown.nodes[host[].boards[bi].board].text):  # (a free canvas: the app places the card on every frame)
        var first = not host[].boards[bi].live
        if first:
            if not host[].boards[bi].resizing and abs(off_x) + abs(off_y) < 4:  # (a press on the title band: a click until it moves)
                return
            host[].boards[bi].live = True
            external_call["gtk_gesture_set_state", c_int](drag, c_int(1))
            ref lb = host[].boards[bi]  # (the dragged card on top)
            external_call["gtk_widget_insert_before", NoneType](lb.widget, lb.fixed, Int(0))
        free_send[A](host, bi, BOARD_LIVE, off_x, off_y, (mods_of(drag) & ALT) != 0, host_addr, first)
        return
    ref b = host[].boards[bi]
    ref n = host[].rt.shown.nodes[b.node]
    if b.resizing:  # live feedback; the app decides the final size on drag-end
        external_call["gtk_widget_set_size_request", NoneType](b.widget, c_int(max(n.w + Int(off_x), 120)), c_int(max(n.h + Int(off_y), 80)))
    else:
        external_call["gtk_fixed_move", NoneType](b.fixed, b.widget, Float64(max(n.x + Int(off_x), 0)), Float64(max(n.y + Int(off_y), 0)))


def on_board_drag_end[A: App](drag: Int, off_x: Float64, off_y: Float64, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    if host[].held and busy():  # (the release still counts: a moment later, once the widgets are up)
        host[].release_hold = True
        _ = external_call["g_timeout_add", c_uint](c_uint(5), on_release_retry[A], host_addr)
        return
    var was_held = end_hold[A](host, host_addr)
    var bi = board_object[A](host, drag)
    if bi < 0:
        return
    if was_held:  # (a hold on the header: the card stays where it was)
        host[].boards[bi].active = False
        return
    if is_free(host[].rt.shown.nodes[host[].boards[bi].board].text):  # (a free canvas: the end lands where the last frame was)
        host[].boards[bi].active = False
        if host[].boards[bi].live:
            host[].boards[bi].live = False
            free_send[A](host, bi, PAN if host[].boards[bi].handle == HANDLE_MOVE else ZOOM, off_x, off_y, (mods_of(drag) & ALT) != 0, host_addr)
        return
    host[].boards[bi].active = False
    var b = host[].boards[bi].copy()
    host[].board_send(b.node, ZOOM if b.resizing else PAN, off_x, off_y, host_addr)
    if busy():  # (held, or its screen waits to be built: which puts each card where its node says)
        return
    # a clipping Board (Board(clips=True)): the app decides where the card ends, back to its node's place and size also
    # when the app changed nothing (a tiled Board snaps a card that wasn't dropped on another back into its tile)
    for k in range(len(host[].boards)):
        if (host[].boards[k].widget == b.widget and 0 <= host[].boards[k].node < len(host[].rt.shown.nodes) and not host[].board_list
                and 0 <= host[].boards[k].board < len(host[].rt.shown.nodes) and board_clips(host[].rt.shown.nodes[host[].boards[k].board])):
            ref n = host[].rt.shown.nodes[host[].boards[k].node]
            external_call["gtk_fixed_move", NoneType](host[].boards[k].fixed, b.widget, Float64(n.x), Float64(n.y))
            host[].resize_widget(host[].boards[k].node)
            break


def on_board_wheel[A: App](wheel: Int, dx: Float64, dy: Float64, host_addr: Int) abi("C") -> c_int:
    """A wheel or two-finger swipe over a free canvas: with Ctrl held, the app hears a zoom (mojoui.freeboard: a notch
    up 10 % in, down 10 % out) and the page doesn't scroll; otherwise it scrolls as any page (Shift: sideways)."""
    if (mods_of(wheel) & CTRL) == 0 or dy == 0:
        return 0
    if busy():
        return 1
    var host = host_at[A](host_addr)
    var key = String(BOARD_DRAG_KEY)
    var drag = external_call["g_object_get_data", Int](wheel, key.as_c_string_span())
    board_wheel_zoom[A](host, drag, dy, host_addr)
    return 1


def board_wheel_zoom[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], drag: Int, dy: Float64, host_addr: Int):
    var first = get_index(drag)
    if first < 0 or first >= len(host[].boards):
        return
    var factor = 1.0 / 1.1 if dy > 0 else 1.1
    var d = host[].rt.gesture(host[].boards[first].board, BOARD_ZOOM, 0, 0, 0, 0, factor)
    host[].apply(d, host_addr)


def on_board_scrolled[A: App](adj: Int, host_addr: Int) abi("C"):
    """A free canvas's page scrolled: its "view" event goes once it has stood still 120 ms."""
    var host = host_at[A](host_addr)
    host[].view_serial += 1
    _ = external_call["g_timeout_add", c_uint](c_uint(120), on_view_timer[A], host_addr)


def on_view_timer[A: App](host_addr: Int) abi("C") -> c_int:
    var host = host_at[A](host_addr)
    host[].view_serial -= 1
    if host[].view_serial > 0:  # (a later scroll's own timer comes)
        return 0
    host[].view_serial = 0
    if busy():
        host[].view_serial = 1
        _ = external_call["g_timeout_add", c_uint](c_uint(60), on_view_timer[A], host_addr)
        return 0
    send_views[A](host, host_addr)
    return 0


def send_views[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], host_addr: Int):
    """Every free canvas's visible part (BOARD_VIEW, in page points) to the app."""
    for sc in host[].board_scrollers.copy():
        if sc[0] >= len(host[].rt.shown.nodes) or not is_free(host[].rt.shown.nodes[sc[0]].text):
            continue
        var z = board_scale(host[].rt.shown.nodes[sc[0]])
        var hadj = external_call["gtk_scrolled_window_get_hadjustment", Int](sc[1])
        var vadj = external_call["gtk_scrolled_window_get_vadjustment", Int](sc[1])
        var d = host[].rt.gesture(sc[0], BOARD_VIEW, external_call["gtk_adjustment_get_value", Float64](hadj) / z, external_call["gtk_adjustment_get_value", Float64](vadj) / z,
                                  external_call["gtk_adjustment_get_page_size", Float64](hadj) / z, external_call["gtk_adjustment_get_page_size", Float64](vadj) / z, 1)
        host[].apply(d, host_addr)


def on_zoom_scroll[A: App](host_addr: Int) abi("C") -> c_int:
    """After a free canvas's zoom changed and its page was laid out again: the scroll keeps showing the same part."""
    var host = host_at[A](host_addr)
    var sw = host[].scroller_of(host[].zoom_board)
    host[].zoom_board = -1
    if sw == 0:
        return 0
    for adj in [external_call["gtk_scrolled_window_get_hadjustment", Int](sw), external_call["gtk_scrolled_window_get_vadjustment", Int](sw)]:
        external_call["gtk_adjustment_set_value", NoneType](adj, external_call["gtk_adjustment_get_value", Float64](adj) * host[].zoom_ratio)
    return 0


def on_clicked[A: App](button: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var id = id_data(button)
    if busy():
        hold(held_input()[], Held(HELD_CLICK, id))
        return
    button_clicked[A](host_addr, get_node(button))


def button_clicked[A: App](host_addr: Int, node: Int):
    """A button was clicked: its file dialog opens, or its message goes."""
    var host = host_at[A](host_addr)
    if 0 <= node < len(host[].rt.shown.nodes) and is_file_saver(host[].rt.shown.nodes[node]):  # a FileSaver: the platform's save dialog
        host[].picker_node = node
        host[].picker_msg = host[].rt.shown.nodes[node].msg2
        var sd = external_call["gtk_file_dialog_new", Int]()
        var stitle = host[].rt.shown.nodes[node].text
        external_call["gtk_file_dialog_set_title", NoneType](sd, stitle.as_c_string_span())
        var suggested = host[].rt.shown.nodes[node].options[2]
        if suggested != "":
            external_call["gtk_file_dialog_set_initial_name", NoneType](sd, suggested.as_c_string_span())
        accept_filter(sd, host[].rt.shown.nodes[node].options[0], "Files it saves")
        external_call["gtk_file_dialog_save", NoneType](sd, host[].window, 0, on_file_saved[A], host_addr)
        return
    if 0 <= node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].msg2 != 0:  # a FilePicker: the platform's file dialog
        host[].picker_node = node
        host[].picker_msg = host[].rt.shown.nodes[node].msg2
        var dialog = external_call["gtk_file_dialog_new", Int]()
        var title = host[].rt.shown.nodes[node].text
        external_call["gtk_file_dialog_set_title", NoneType](dialog, title.as_c_string_span())
        var accept = host[].rt.shown.nodes[node].options[0] if len(host[].rt.shown.nodes[node].options) > 0 else String("")
        if accept.find("folder").or_else(-1) >= 0:  # (a picker of folders: mojoui.documentset's "a folder of documents", D-1263)
            external_call["gtk_file_dialog_select_folder", NoneType](dialog, host[].window, 0, on_folder_picked[A], host_addr)
            return
        accept_filter(dialog, accept, "Files it opens")
        external_call["gtk_file_dialog_open", NoneType](dialog, host[].window, 0, on_file_picked[A], host_addr)
        return
    host[].send(node, False, "", 0, host_addr)


def accept_filter(dialog: Int, accept: String, label: String):
    """A FilePicker's or FileSaver's file types (".csv,.omx") as its dialog's default filter ("": none)."""
    if accept == "":
        return
    var filter = external_call["gtk_file_filter_new", Int]()
    var name = label + " (" + accept + ")"
    external_call["gtk_file_filter_set_name", NoneType](filter, name.as_c_string_span())
    for ext in accept.split(","):
        var suffix = String(String(ext).strip().lstrip("."))
        if suffix != "":
            external_call["gtk_file_filter_add_suffix", NoneType](filter, suffix.as_c_string_span())
    external_call["gtk_file_dialog_set_default_filter", NoneType](dialog, filter)
    external_call["g_object_unref", NoneType](filter)


def on_printed[A: App](dialog: Int, result: Int, host_addr: Int) abi("C"):
    """(goal 82) The print dialog closed: "printed" (the job went to the printer, or to a file), "cancelled", or why it failed."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var ok = external_call["gtk_print_dialog_print_file_finish", c_int](dialog, result, Int(err.unsafe_ptr()))
    var why = String("")
    if err[0] != 0:
        var m = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=err[0] + 8)[]  # (GError: domain, code, message)
        var code = Int(Pointer[Int32, MutUntrackedOrigin](unsafe_from_address=err[0] + 4)[])
        why = c_str(m) if m != 0 else String("failed")
        if code == 2 or why.find("ancel").or_else(-1) >= 0 or why.find("ismiss").or_else(-1) >= 0:  # (GTK_DIALOG_ERROR_CANCELLED / DISMISSED)
            why = "cancelled"
        external_call["g_error_free", NoneType](err[0])
    external_call["g_object_unref", NoneType](dialog)
    var said = "printed" if ok != 0 else (why if why != "" else String("cancelled"))
    print("PRINTED: " + said, flush=True)
    host[].answer(host[].print_msg, said, host_addr)


def on_file_picked[A: App](dialog: Int, result: Int, host_addr: Int) abi("C"):
    """The file dialog closed: its file's path goes to the FilePicker's on_pick (nothing if cancelled)."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var file = external_call["gtk_file_dialog_open_finish", Int](dialog, result, Int(err.unsafe_ptr()))
    if err[0] != 0:
        external_call["g_error_free", NoneType](err[0])  # (cancelled, or the dialog failed)
    external_call["g_object_unref", NoneType](dialog)
    if file == 0:
        return
    var raw = external_call["g_file_get_path", Int](file)
    var path = c_str(raw)
    external_call["g_free", NoneType](raw)
    external_call["g_object_unref", NoneType](file)
    if path != "":
        host[].answer(host[].picker_msg, path, host_addr)


def on_file_saved[A: App](dialog: Int, result: Int, host_addr: Int) abi("C"):
    """The save dialog closed: the path chosen goes to the FileSaver's on_save (nothing if cancelled); the app writes it."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var file = external_call["gtk_file_dialog_save_finish", Int](dialog, result, Int(err.unsafe_ptr()))
    if err[0] != 0:
        external_call["g_error_free", NoneType](err[0])  # (cancelled, or the dialog failed)
    external_call["g_object_unref", NoneType](dialog)
    if file == 0:
        return
    var raw = external_call["g_file_get_path", Int](file)
    var path = c_str(raw)
    external_call["g_free", NoneType](raw)
    external_call["g_object_unref", NoneType](file)
    if path != "":
        host[].answer(host[].picker_msg, path, host_addr)


def on_folder_picked[A: App](dialog: Int, result: Int, host_addr: Int) abi("C"):
    """The folder dialog closed: its folder's path goes to the FilePicker's on_pick (nothing if cancelled)."""
    var host = host_at[A](host_addr)
    var err = List[Int](length=1, fill=0)
    var file = external_call["gtk_file_dialog_select_folder_finish", Int](dialog, result, Int(err.unsafe_ptr()))
    if err[0] != 0:
        external_call["g_error_free", NoneType](err[0])
    external_call["g_object_unref", NoneType](dialog)
    if file == 0:
        return
    var raw = external_call["g_file_get_path", Int](file)
    var path = c_str(raw)
    external_call["g_free", NoneType](raw)
    external_call["g_object_unref", NoneType](file)
    if path != "":
        host[].answer(host[].picker_msg, path, host_addr)  # (by message, as on_file_picked: a rebuild may renumber nodes)


def on_field_changed[A: App](entry: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var text = c_str(external_call["gtk_editable_get_text", Int](entry))
    if busy():
        # (D-1321: gtk_editable_set_text and a paste over a selection change the text twice, "" then the new text; if
        # the first change's screen needs a rebuild, the second comes while it waits: held, and sent after)
        hold_field(entry, text)
        return
    drop_held(entry)  # (D-1703: this change is newer than any held for the field; a drain mustn't write the older back)
    host_at[A](host_addr)[].send(get_node(entry), False, text, 0, host_addr)


def held_input() -> Pointer[List[Held], MutUntrackedOrigin]:
    """The input that came while a rebuild waits, in order. On the GApplication (a heap list), not a host field: it
    arrives re-entrantly while a `mut self` method runs (see set_busy)."""
    var addr = app_data("mojoui-held-input")
    if addr == 0:
        var p = alloc(Layout[List[Held]].single()).unsafe_leak()
        p.unsafe_write(List[Held]())
        addr = Int(p)
        set_app_data("mojoui-held-input", addr)
    return Pointer[List[Held], MutUntrackedOrigin](unsafe_from_address=addr)


def id_data(widget: Int) -> Int:
    """The widget's node id (set_node), -1: none."""
    var key = String(NODE_KEY)
    return external_call["g_object_get_data", Int](widget, key.as_c_string_span()) - 1


def is_held(entry: Int) -> Bool:
    """A change of this field waits in held_input (the host mustn't write the app's older value over it)."""
    var id = id_data(entry)
    for ref h in held_input()[]:
        if h.what == HELD_FIELD and h.id == id:
            return True
    return False


def hold_field(entry: Int, text: String):
    var id = id_data(entry)
    if id >= 0:
        hold(held_input()[], Held(HELD_FIELD, id, text))


def drop_held(entry: Int):
    """Forgets the held changes of this field (a newer one is going through)."""
    var id = id_data(entry)
    var queue = held_input()
    if id < 0 or len(queue[]) == 0:
        return
    var rest = List[Held]()
    for ref h in queue[]:
        if h.what != HELD_FIELD or h.id != id:
            rest.append(h.copy())
    queue[] = rest^


def on_field_submit[A: App](entry: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var text = c_str(external_call["gtk_editable_get_text", Int](entry))
    host_at[A](host_addr)[].send(get_node(entry), True, text, 0, host_addr)


def on_toggled[A: App](check: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var on = Int(external_call["gtk_check_button_get_active", c_int](check))
    host_at[A](host_addr)[].send(get_node(check), False, "", on, host_addr)


def on_selected[A: App](dropdown: Int, pspec: Int, host_addr: Int) abi("C"):
    if writing():
        return
    host_at[A](host_addr)[].send_option(get_node(dropdown), Int(external_call["gtk_drop_down_get_selected", c_uint](dropdown)), host_addr)


def on_toggle_group[A: App](group: Int, pspec: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var at = seg_active(group)
    if at < 0:
        return  # (nothing chosen: not a choice to report)
    host_at[A](host_addr)[].send_option(get_node(group), at, host_addr)


def on_seg_button[A: App](button: Int, host_addr: Int) abi("C"):
    """A Segmented's button chosen, when it is built of linked toggle buttons (libadwaita before 1.7: toggle_groups)."""
    if writing() or external_call["gtk_toggle_button_get_active", c_int](button) == 0:
        return  # (the button being switched off also fires)
    host_at[A](host_addr)[].send_option(get_node(button), get_index(button), host_addr)


def on_radio[A: App](button: Int, host_addr: Int) abi("C"):
    if writing() or external_call["gtk_check_button_get_active", c_int](button) == 0:
        return  # (the button being switched off also fires)
    host_at[A](host_addr)[].send_option(get_node(button), get_index(button), host_addr)


def on_text_changed[A: App](buffer: Int, host_addr: Int) abi("C"):
    if writing():
        return
    if busy():
        hold_field(buffer, buffer_text(buffer))
        return
    drop_held(buffer)
    host_at[A](host_addr)[].send(get_node(buffer), False, buffer_text(buffer), 0, host_addr)


def on_alert_response[A: App](dialog: Int, response: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var host = host_at[A](host_addr)
    var node = get_node(dialog)
    if node < 0 or node >= len(host[].kinds) or host[].kinds[node] != ALERT:
        return  # (an alert the app already took away)
    var index = 0
    try:
        index = Int(c_str(response))
    except:
        return
    host[].send_option(node, index, host_addr)


def pin_key() -> String:
    return "mojoui-unpinned"


def on_pin_changed(adj: Int, data: Int) abi("C"):
    """A pinned Scroll's content (or size) changed: back to its end, unless the person scrolled up."""
    var key = pin_key()
    if external_call["g_object_get_data", Int](adj, key.as_c_string_span()) != 0:
        return
    var end = external_call["gtk_adjustment_get_upper", Float64](adj) - external_call["gtk_adjustment_get_page_size", Float64](adj)
    if external_call["gtk_adjustment_get_value", Float64](adj) != end:
        external_call["gtk_adjustment_set_value", NoneType](adj, end)


def on_pin_moved(adj: Int, data: Int) abi("C"):
    """It scrolled: away from the end it stops following; back at the end it follows again."""
    var key = pin_key()
    var end = external_call["gtk_adjustment_get_upper", Float64](adj) - external_call["gtk_adjustment_get_page_size", Float64](adj)
    var away = end - external_call["gtk_adjustment_get_value", Float64](adj) > 4.0
    external_call["g_object_set_data", NoneType](adj, key.as_c_string_span(), 1 if away else 0)


def on_day_selected[A: App](cal: Int, host_addr: Int) abi("C"):
    if writing():
        return
    host_at[A](host_addr)[].send(get_node(cal), False, calendar_date(cal), 0, host_addr)


def on_row_setup[A: App](factory: Int, item: Int, host_addr: Int) abi("C"):
    var empty = String("")
    var label = external_call["gtk_label_new", Int](empty.as_c_string_span())
    external_call["gtk_label_set_xalign", NoneType](label, Float32(0))
    external_call["gtk_widget_set_margin_start", NoneType](label, c_int(12))
    external_call["gtk_widget_set_margin_top", NoneType](label, c_int(10))
    external_call["gtk_widget_set_margin_bottom", NoneType](label, c_int(10))
    external_call["gtk_list_item_set_child", NoneType](item, label)
    count_up("mojoui-rows-built")  # a row widget was made (GTK reuses them while scrolling)


def on_row_bind[A: App](factory: Int, item: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    var node = host[].shown_at(get_node(factory))
    if node < 0:
        return
    var position = Int(external_call["gtk_list_item_get_position", c_uint](item))
    var text = host[].rt.app.row(host[].rt.shown.nodes[node].msg2, position)  # asked for on demand
    count_up("mojoui-rows-bound")
    # Track the range of rows drawn since the last refresh, per list (stored +1; 0 = none yet).
    var lo = String("mojoui-bound-lo")
    var hi = String("mojoui-bound-hi")
    var low = external_call["g_object_get_data", Int](factory, lo.as_c_string_span())
    if low == 0 or position + 1 < low:
        external_call["g_object_set_data", NoneType](factory, lo.as_c_string_span(), position + 1)
    if position + 1 > external_call["g_object_get_data", Int](factory, hi.as_c_string_span()):
        external_call["g_object_set_data", NoneType](factory, hi.as_c_string_span(), position + 1)
    if position == 0:  # (for the test report: what row 0 shows right now)
        var key = String("mojoui-row0")
        var app = external_call["g_application_get_default", Int]()
        var free_name = String("g_free")
        var g_free = external_call["dlsym", Int](0, free_name.as_c_string_span())
        external_call["g_object_set_data_full", NoneType](app, key.as_c_string_span(),
            external_call["g_strdup", Int](text.as_c_string_span()), g_free)
        var owner = String("mojoui-row0-item")
        external_call["g_object_set_data", NoneType](app, owner.as_c_string_span(), item)
    var label = external_call["gtk_list_item_get_child", Int](item)
    external_call["gtk_label_set_text", NoneType](label, text.as_c_string_span())


def on_row_unbind(factory: Int, item: Int, host_addr: Int) abi("C"):
    var owner = String("mojoui-row0-item")
    var app = external_call["g_application_get_default", Int]()
    if external_call["g_object_get_data", Int](app, owner.as_c_string_span()) == item:  # row 0's widget left
        var key = String("mojoui-row0")
        external_call["g_object_set_data", NoneType](app, key.as_c_string_span(), 0)
        external_call["g_object_set_data", NoneType](app, owner.as_c_string_span(), 0)


def on_row_activate[A: App](list: Int, position: Int, host_addr: Int) abi("C"):
    if writing():
        return
    # `position` is a C guint: only the low 32 bits of the register are defined.
    host_at[A](host_addr)[].send(get_node(list), False, "", position & 0xFFFFFFFF, host_addr)


def on_slid[A: App](scale: Int, host_addr: Int) abi("C"):
    if writing():
        return
    var value = Int(external_call["gtk_range_get_value", Float64](scale) + 0.5)
    host_at[A](host_addr)[].send(get_node(scale), False, "", value, host_addr)


# ---------- test mode ----------

def open_file[A: App](host: Pointer[GtkHost[A], MutUntrackedOrigin], name: String, host_addr: Int):
    """The open:<file> step: the first FilePicker on screen whose accept list takes the file's extension (or takes any file)
    sends on_pick with the path, as its dialog would. A relative name is looked up in $MOJOUI_DOCUMENTS when that is set,
    else passed as typed (the app resolves it as it resolves any path it is given)."""
    var dot = name.rfind(".").or_else(-1)
    var ext = String(name[byte=dot:]).lower()
    var path = name
    var docs = getenv("MOJOUI_DOCUMENTS")
    if not name.startswith("/") and docs != "":
        path = docs + "/" + name
    var picker = -1
    for i in range(len(host[].rt.shown.nodes)):
        ref n = host[].rt.shown.nodes[i]
        if n.kind != BUTTON or n.msg2 == 0 or picker >= 0:
            continue
        var accept = n.options[0].lower() if len(n.options) > 0 else String("")
        if accept == "":
            picker = i
        for a in accept.split(","):
            if String(a).strip() == ext:
                picker = i
    if picker < 0:
        print("TEST: no file picker takes", name)
        return
    host[].send(picker, True, path, 0, host_addr)


def find(host: GtkHost, kind: Int, label: String, nth: Int, by_hint: Bool = False) -> Int:
    """The nth node of `kind` whose text (or hint) is `label` ("" = any). Canvases count the content's: the island
    (window chrome, mojoui.island) is left out of the numbers and found by its tag (canvas_node)."""
    var seen = 0
    for i in range(len(host.rt.shown.nodes)):
        ref n = host.rt.shown.nodes[i]
        var name = n.hint if by_hint else n.text
        if kind == CANVAS and n.name == "island":
            continue
        if n.kind == kind and (label == "" or name == label):
            if seen == nth:
                return i
            seen += 1
    return -1


def find_field(host: GtkHost, key: String) -> Int:
    """A test step's field: the one whose hint is `key`, else the one tagged `key` (the name an agent calls it by: a hint
    may hold the step's own "=", as the Links field's does)."""
    var i = find(host, FIELD, key, 0, by_hint=True)
    if i < 0:
        for k in range(len(host.rt.shown.nodes)):
            if i < 0 and host.rt.shown.nodes[k].kind == FIELD and host.rt.shown.nodes[k].name == key:
                i = k
    return i


def canvas_index(host: GtkHost, which: String) -> Int:
    """The canvases-list index of a canvas step's target now (canvas_node), -1 when it isn't on screen."""
    var node = canvas_node(host, which)
    if node < 0:
        return -1
    for k in range(len(host.canvases)):
        if host.canvases[k].node == node:
            return k
    return -1


def canvas_node(host: GtkHost, which: String) -> Int:
    """A canvas step's target: the nth content canvas ("0", "1"…) or the canvas tagged `which` ("island")."""
    var digits = which != ""
    for c in which.codepoints():
        if c < Codepoint.ord("0") or c > Codepoint.ord("9"):
            digits = False
    if digits:
        return find(host, CANVAS, "", to_int(which))
    for i in range(len(host.rt.shown.nodes)):
        if host.rt.shown.nodes[i].kind == CANVAS and host.rt.shown.nodes[i].name == which:
            return i
    return -1


def first_label(w: Int) -> Int:
    """The first GtkLabel at or under widget w (depth first), 0 if none."""
    if w == 0:
        return 0
    if external_call["g_type_check_instance_is_a", c_int](w, external_call["gtk_label_get_type", Int]()) != 0:
        return w
    var c = external_call["gtk_widget_get_first_child", Int](w)
    while c != 0:
        var found = first_label(c)
        if found != 0:
            return found
        c = external_call["gtk_widget_get_next_sibling", Int](c)
    return 0


def report_menu_rows(host: GtkHost, menu: Int):
    """MENUROW: title height font-size for each item of an open menu (submenus included): rows must share one height and type."""
    for c in host.rt.shown.nodes[menu].children:
        ref n = host.rt.shown.nodes[c]
        if n.kind != ITEM or n.style != 0 or c >= len(host.widgets) or host.widgets[c] == 0:
            continue
        var w = host.widgets[c]
        if external_call["gtk_widget_get_mapped", c_int](w) != 0:
            var label = first_label(w)
            var size = Int(external_call["gtk_widget_get_height", c_int](label)) if label != 0 else 0  # (a label's height: its type's size and line)
            print("MENUROW: " + n.text + " " + String(Int(external_call["gtk_widget_get_height", c_int](w))) + " " + String(size))
        if len(n.children) > 0:
            report_menu_rows(host, c)


def widget_rect(host: GtkHost, widget: Int) -> List[Float64]:
    """A widget's bounds in the window's coordinates (x, y, w, h; w = 0 when it has none)."""
    var rect = List[Float32](length=4, fill=0)
    var ok = external_call["gtk_widget_compute_bounds", c_int](widget, host.window, Int(rect.unsafe_ptr())) != 0
    if not ok:  # (a widget in a window of its own, a dialog: its bounds in that window)
        var root = external_call["gtk_widget_get_root", Int](widget)
        if root != 0 and root != host.window:
            ok = external_call["gtk_widget_compute_bounds", c_int](widget, root, Int(rect.unsafe_ptr())) != 0
    var out: List[Float64] = [Float64(rect[0]), Float64(rect[1]), Float64(rect[2]), Float64(rect[3])] if ok else [0.0, 0.0, 0.0, 0.0]
    _ = len(rect)
    return out^


def regions_json(host: GtkHost, trace: Bool = False) -> String:
    """Each region's widget bounds in the window's pixels (a Board: its scroller, the part on screen; a card: clipped to
    its board's scroller, left out when scrolled away), rounded to whole pixels, as [{"name", "x", "y", "w", "h"}]."""
    var out = String("[")
    var n = 0
    for r in regions(host.rt.shown):
        var widget = host.widgets[r.node] if r.node < len(host.widgets) else 0
        var clip: List[Float64] = []
        for s in host.board_scrollers:
            if r.name == "sheet" and s[0] == r.node:
                widget = s[1]
            if r.board >= 0 and s[0] == r.board:
                clip = widget_rect(host, s[1])
        if widget == 0:
            continue
        var b = widget_rect(host, widget)
        if len(clip) == 4:
            var x0 = max(b[0], clip[0])
            var y0 = max(b[1], clip[1])
            var x1 = min(b[0] + b[2], clip[0] + clip[2])
            var y1 = min(b[1] + b[3], clip[1] + clip[3])
            b = [x0, y0, x1 - x0, y1 - y0]
        if b[2] < 1 or b[3] < 1:
            continue
        out += ("," if n > 0 else "") + "{\"name\": " + json_string(r.name) + ", \"x\": " + String(Int(b[0] + 0.5)) + ", \"y\": " + String(Int(b[1] + 0.5)) + ", \"w\": " + String(Int(b[2] + 0.5)) + ", \"h\": " + String(Int(b[3] + 0.5)) + "}"
        if trace:
            print("REGION: " + r.name + " " + String(Int(b[0] + 0.5)) + "," + String(Int(b[1] + 0.5)) + " " + String(Int(b[2] + 0.5)) + "x" + String(Int(b[3] + 0.5)))
        n += 1
    return out + "]"


def write_regions(host: GtkHost, path: String):
    """The regions step: regions_json written to `path` (and a REGION: line each)."""
    var out = regions_json(host, True) + "\n"
    try:
        with open(path, "w") as f:
            f.write(out)
    except e:
        print("TEST: can't write regions to", path, e)


def report_buttons(host: GtkHost, node: Int, tag: String):
    """BOX: tag/Title for each button inside tagged container `node` (not inside a tagged container within it): the
    checks measure tools and remove buttons without tagging them (a tag renames a button's agent tool, D-228)."""
    for c in host.rt.shown.nodes[node].children:
        ref n = host.rt.shown.nodes[c]
        if n.kind == BUTTON and c < len(host.widgets) and host.widgets[c] != 0:
            var rect = List[Float32](length=4, fill=0)
            if external_call["gtk_widget_compute_bounds", c_int](host.widgets[c], host.window, Int(rect.unsafe_ptr())) != 0 and rect[2] > 0:
                print("BOX: " + tag + "/" + n.text + " " + one_decimal(rect[0]) + " " + one_decimal(rect[1]) + " " + one_decimal(rect[2]) + " " + one_decimal(rect[3]))
            _ = len(rect)
        elif n.name == "":
            report_buttons(host, c, tag)


def find_item(host: GtkHost, menu: Int, title: String) -> Int:
    """The ITEM node titled `title` inside menu node `menu` (submenus included)."""
    for c in host.rt.shown.nodes[menu].children:
        ref n = host.rt.shown.nodes[c]
        if n.kind == ITEM and n.text == title and n.style == 0 and len(n.children) == 0:
            return c
        if len(n.children) > 0:
            var inner = find_item(host, c, title)
            if inner >= 0:
                return inner
    return -1


def split_at(s: String, sep: String) -> Tuple[String, String]:
    var i = s.find(sep).or_else(-1)
    if i < 0:
        return (s, String(""))
    return (String(s[byte=:i]), String(s[byte = i + sep.byte_length() :]))


def to_int(s: String) -> Int:
    try:
        return Int(s)
    except:
        return 0


def test_steps(steps: String) -> List[String]:
    """MOJOUI_TEST split at ";", except that a `stroke:` step keeps its points (x,y,p;x,y,p;…: parts with no ":")."""
    var out = List[String]()
    for part in steps.split(";"):
        var p = String(part)
        var number = p != "" and (p.as_bytes()[0] == 45 or p.as_bytes()[0] == 46 or (p.as_bytes()[0] >= 48 and p.as_bytes()[0] <= 57))
        if len(out) > 0 and out[len(out) - 1].startswith("stroke:") and ":" not in p and number:  # (only a point: a bare `quit` stays a step, D-7506)
            out[len(out) - 1] += ";" + p
        else:
            out.append(p)
    return out^


def to_float(s: String) -> Float64:
    try:
        return atof(s)
    except:
        return 0


def board_clip(child: Int, node: Node) -> Int:
    """A Board child's holder: exactly the node's size whatever the child's own minimum (a GtkScrolledWindow whose
    policy is EXTERNAL both ways: no scroll bars, and its size never follows the child's), so a tiled card that's
    smaller than its contents is clipped at its edges instead of spreading over its neighbours (goal 54). Over it, in
    the bottom-right corner, the resize grip: two short diagonal strokes that say the corner drags (goal 56: "I saw
    the close button, didn't see a handle to expand"); it takes no pointer, the Board's own drag does the resizing."""
    var scroller = external_call["gtk_scrolled_window_new", Int]()
    external_call["gtk_scrolled_window_set_policy", NoneType](scroller, c_int(3), c_int(3))  # GTK_POLICY_EXTERNAL
    external_call["gtk_scrolled_window_set_child", NoneType](scroller, child)
    var holder = external_call["gtk_overlay_new", Int]()
    external_call["gtk_overlay_set_child", NoneType](holder, scroller)
    var grip = external_call["gtk_box_new", Int](c_int(0), c_int(0))
    external_call["gtk_widget_set_size_request", NoneType](grip, c_int(GRIP), c_int(GRIP))
    external_call["gtk_widget_set_halign", NoneType](grip, c_int(2))  # GTK_ALIGN_END
    external_call["gtk_widget_set_valign", NoneType](grip, c_int(2))
    external_call["gtk_widget_set_can_target", NoneType](grip, c_int(0))
    add_class(grip, "mui-board-grip")
    external_call["gtk_overlay_add_overlay", NoneType](holder, grip)
    if node.w > 0 or node.h > 0:
        external_call["gtk_widget_set_size_request", NoneType](holder, c_int(node.w if node.w > 0 else -1), c_int(node.h if node.h > 0 else -1))
    external_call["gtk_widget_set_overflow", NoneType](holder, c_int(1))  # GTK_OVERFLOW_HIDDEN: the rounded corners clip too
    add_class(holder, "mui-board-clip")
    return holder


comptime GRIP = 18  # the resize grip's box (its strokes are drawn inside it by CSS); the corner that drags is 24 pt


def has_button(host: GtkHost, title: String) -> Bool:
    """A button titled `title`, or tagged so (as tap: finds one, the way an agent names it)."""
    if find(host, BUTTON, title, 0) >= 0:
        return True
    for k in range(len(host.rt.shown.nodes)):
        if host.rt.shown.nodes[k].kind == BUTTON and host.rt.shown.nodes[k].name == title:
            return True
    return False


def pump():
    """One turn of the main loop for a test's wait, never sleeping past its caller's deadline: a blocking turn waits
    for the next event, and with nothing scheduled (no timer, no frame asked for, as when the island has settled) that
    is forever, so the caller's deadline is never read again (a 15-minute hang in goal 14's save run, D-286)."""
    if external_call["g_main_context_iteration", c_int](0, c_int(0)) == 0:
        sleep(0.001)


def wait_frame(window: Int):
    """Lets the shown window's frame clock tick once (up to 300 ms), so a step's layout (a new tab
    page, a rebuilt board) is allocated before the next step or the report measures it. On X11 the
    tick is a timer, which `settle()` (pending work only) doesn't wait for."""
    var clock = external_call["gtk_widget_get_frame_clock", Int](window)
    if clock == 0:
        return
    var before = external_call["gdk_frame_clock_get_frame_counter", Int64](clock)
    external_call["gdk_frame_clock_request_phase", NoneType](clock, c_int(1 << 3))  # GDK_FRAME_CLOCK_PHASE_LAYOUT
    var deadline = perf_counter_ns() + 300_000_000
    while external_call["gdk_frame_clock_get_frame_counter", Int64](clock) == before and perf_counter_ns() < deadline:
        pump()


def wait_allocated(widget: Int):
    """Runs pending main-loop work until the widget has a size (the first step may come before the
    first layout pass). Never blocks: an unshown test window has nothing pending, so it gives up."""
    var deadline = perf_counter_ns() + 3_000_000_000
    while external_call["gtk_widget_get_width", c_int](widget) == 0 and perf_counter_ns() < deadline:
        if external_call["g_main_context_iteration", c_int](0, c_int(0)) == 0:
            return  # nothing pending: nothing will change


def show_test_window(window: Int):
    """A test window that isn't shown (no MOJOUI_SHOT) is shown, on the checks' private display, and laid out (up to
    3 s): steps that need a real window (painting, closing) then have one."""
    if external_call["gtk_widget_get_mapped", c_int](window) != 0:
        return
    external_call["gtk_window_present", NoneType](window)
    var up_by = perf_counter_ns() + 3_000_000_000
    while external_call["gtk_widget_get_width", c_int](window) == 0 and perf_counter_ns() < up_by:
        pump()


def burst[A: App](host_addr: Int, line: String):
    """The burst: step. A canvas's value: kX = the key X, iX = its input method commits X, wN = the wheel N points down, p = a press, v = Ctrl+V,
    l = the pointer leaves it; ^Ctrl+F (no tag): the window's shortcut; a field's value "!" = Return; a Board's card's "drop" = dragged and let go.
    Each item that goes while a full rebuild waits prints "BURST: full <item>" (goal 82 integration's tests of what is held then, D-8906)."""
    var host = host_at[A](host_addr)
    var what = List[Tuple[Int, Int, String]]()  # (kind, widget, value), found before any of them goes
    for item in line.split("~"):
        var kv = split_at(String(item), "=")
        if kv[0].startswith("^"):
            what.append((-1, 0, String(kv[0][byte=1:])))
            continue
        var found = -1
        for i in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[i].name == kv[0]:
                found = i
        if found < 0 or host[].widgets[found] == 0:
            print("TEST: no view tagged", kv[0])
            continue
        var w = host[].widgets[found]
        var kind = host[].rt.shown.nodes[found].kind
        if kv[1] == "drop":  # (a Board's card, dragged and let go)
            kind = BOARD
            w = host[].outers[found]
        if kind == CANVAS:
            var ci = host[].canvas_at(found)
            w = host[].canvases[ci].keys if (kv[1].startswith("k") or kv[1] == "v") else (host[].canvases[ci].scroll if kv[1].startswith("w") else (host[].canvases[ci].im if kv[1].startswith("i") else (host[].canvases[ci].motion_ctl if kv[1] == "l" else host[].canvases[ci].drag)))
        _ = external_call["g_object_ref", Int](w)
        what.append((kind, w, kv[1]))
    for ref item in what:
        var kind = item[0]
        var w = item[1]
        var value = item[2]
        if host[].full_waits:
            print("BURST: full " + value, flush=True)
        if kind == -1:
            run_step[A](host_addr, "shortcut:" + value)
        elif kind == BUTTON:
            var sig = String("clicked")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span())
        elif kind == BOARD:
            for k in range(len(host[].boards)):
                if host[].boards[k].widget == w:
                    host[].boards[k].active = True
                    host[].boards[k].resizing = False
                    var sig = String("drag-end")
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].boards[k].drag, sig.as_c_string_span(), Float64(12), Float64(7))
                    break
        elif kind == FIELD and value == "!":
            var sig = String("activate")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span())
        elif kind == FIELD:
            external_call["gtk_editable_set_text", NoneType](w, value.as_c_string_span())
        elif kind == TEXTAREA:
            external_call["gtk_text_buffer_set_text", NoneType](external_call["gtk_text_view_get_buffer", Int](w), value.as_c_string_span(), c_int(-1))
        elif kind == TOGGLE:
            external_call["gtk_check_button_set_active", NoneType](w, c_int(1 - Int(external_call["gtk_check_button_get_active", c_int](w))))
        elif kind == DROPDOWN:
            external_call["gtk_drop_down_set_selected", NoneType](w, c_uint(to_int(value)))
        elif kind == SLIDER:
            external_call["gtk_range_set_value", NoneType](w, Float64(to_int(value)))
        elif kind == SEGMENTED:
            seg_set_active(w, to_int(value))
        elif kind == RADIO:
            var b = external_call["gtk_widget_get_first_child", Int](w)
            for _ in range(to_int(value)):
                b = external_call["gtk_widget_get_next_sibling", Int](b)
            external_call["gtk_check_button_set_active", NoneType](b, c_int(1))
        elif kind == LAZYLIST:
            var sig = String("activate")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), c_uint(to_int(value)))
        elif kind == CANVAS and value.startswith("k"):
            var sig = String("key-pressed")
            var handled = List[c_int](length=1, fill=0)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), c_uint(gdk_keyval(String(value[byte=1:]))), c_uint(0), c_uint(0), Int(handled.unsafe_ptr()))
            _ = len(handled)
        elif kind == CANVAS and value == "v":  # (Ctrl+V: the key with its modifier, as GTK hands it; the paste's clipboard read follows)
            var sig = String("key-pressed")
            var handled = List[c_int](length=1, fill=0)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), c_uint(gdk_keyval("v")), c_uint(0), c_uint(4), Int(handled.unsafe_ptr()))
            _ = len(handled)
        elif kind == CANVAS and value == "l":  # (the pointer leaves the canvas: its motion controller's own leave)
            var sig = String("leave")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span())
        elif kind == CANVAS and value.startswith("i"):  # (the input method commits X: words held like keys while a rebuild waits; the merge of goals 79 and 81)
            var sig = String("commit")
            var text = String(value[byte=1:])
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), text.as_c_string_span())
        elif kind == CANVAS and value.startswith("w"):
            var sig = String("scroll")
            var handled = List[c_int](length=1, fill=0)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), Float64(0), Float64(to_int(String(value[byte=1:]))), Int(handled.unsafe_ptr()))
            _ = len(handled)
        elif kind == CANVAS:
            var sig = String("drag-begin")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](w, sig.as_c_string_span(), Float64(5), Float64(5))
    for ref item in what:
        if item[1] != 0:
            external_call["g_object_unref", NoneType](item[1])


def run_step[A: App](host_addr: Int, step: String):
    var host = host_at[A](host_addr)
    var verb_rest = split_at(step, ":")
    var verb = verb_rest[0]
    var rest = verb_rest[1]
    if verb == "tap":
        var t = split_at(rest, "@")
        var i = find(host[], BUTTON, t[0], to_int(t[1]))
        if i < 0:  # (no button with that title: the one tagged so, as an agent names it)
            for k in range(len(host[].rt.shown.nodes)):
                if i < 0 and host[].rt.shown.nodes[k].kind == BUTTON and host[].rt.shown.nodes[k].name == t[0]:
                    i = k
        if i < 0:  # (an Image(on_tap=…) tagged so: its message, as its click gesture sends it)
            for k in range(len(host[].rt.shown.nodes)):
                ref nk = host[].rt.shown.nodes[k]
                if i < 0 and nk.kind == IMAGE and nk.msg != 0 and nk.name == t[0]:
                    host[].send(k, False, "", 0, host_addr)
                    return
        if i < 0:
            print("TEST: no button", rest)
            return
        var s = String("clicked")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], s.as_c_string_span())
    elif verb == "act":  # act:name {json}: an action call posted as a host's own ways in post one (goal 101, mojoui.actions), then App.jobs_message
        var nr = split_at(rest, " ")
        var id = post_action(nr[0], nr[1], "Test")
        if host[].rt.app.jobs_message() != 0:
            _ = host[].jobs_now(host_addr)
        var r = action_reply(id)
        print("ACT: " + nr[0] + " -> " + (r.value().wire() if r else String("(answered later)")), flush=True)
    elif verb == "pick":  # pick:Title=/path: a FilePicker's dialog returning that file (a native dialog can't be driven)
        var kv = split_at(rest, "=")
        var i = find(host[], BUTTON, kv[0], 0)
        if i < 0 or host[].rt.shown.nodes[i].msg2 == 0:
            print("TEST: no file picker", kv[0])
            return
        host[].send(i, True, kv[1], 0, host_addr)
    elif verb == "quit":  # quit: close the window as the window manager's close button does (close-request, then App.closing)
        show_test_window(host[].window)  # (GTK ignores a close of a window that was never realized)
        external_call["gtk_window_close", NoneType](host[].window)
        if host[].closed or host[].hidden:
            print("QUIT: window closed" + (" (background mode: the app keeps running)" if host[].hidden else ""), flush=True)
    elif verb == "waitopen":  # waitopen:N: background mode: run the main loop until the window is open again (the tray's Activate), N ms at most
        var until = Int(perf_counter_ns()) + to_int(rest) * 1_000_000
        while host[].hidden and not host[].closed and Int(perf_counter_ns()) < until:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(1))
        if host[].hidden:
            print("TEST: the window didn't open again in " + rest + " ms")
    elif verb == "watch":  # watch:First|Last=N (goal 48's benchmark): run the main loop until a button or text Last exists (N ms at most);
        # prints WATCH: first=<ms until a text First showed> last=<ms> stalls=<main-loop turns over 16.7 ms> worst=<ms> turns=<n> peak_mb=<VmHWM>
        var kv = split_at(rest, "=")
        var names = split_at(kv[0], "|")
        var t0 = Int(perf_counter_ns())
        var until = t0 + to_int(kv[1]) * 1_000_000
        var first = -1
        var last = -1
        var stalls = 0
        var worst = 0
        var turns = 0
        while not host[].closed and Int(perf_counter_ns()) < until:
            var a = Int(perf_counter_ns())
            pump()
            var d = Int(perf_counter_ns()) - a
            turns += 1
            if d > 16_700_000:
                stalls += 1
            worst = max(worst, d)
            if first < 0 and find(host[], TEXT, names[0], 0) >= 0:
                first = (Int(perf_counter_ns()) - t0) // 1000
            if find(host[], TEXT, names[1], 0) >= 0 or find(host[], BUTTON, names[1], 0) >= 0:
                last = (Int(perf_counter_ns()) - t0) // 1000
                break
        var peak = 0
        try:
            with open("/proc/self/status", "r") as f:
                for line in f.read().split("\n"):
                    if String(line).startswith("VmHWM:"):
                        peak = to_int(String(String(line)[byte = 6 :].strip().split(" ")[0])) // 1024
        except:
            pass
        print("WATCH: first=" + String(Float64(first) / 1000.0) + " last=" + String(Float64(last) / 1000.0) + " stalls=" + String(stalls)
              + " worst=" + String(Float64(worst // 1000) / 1000.0) + " turns=" + String(turns) + " peak_mb=" + String(peak), flush=True)
    elif verb == "waitfor":  # waitfor:Title=N: run the main loop until a button titled Title (or a text saying it) exists (a job's result landed), N ms at most
        # (probe fixes, D-1701: a fixed pause before a tap races the job's run time, which follows the machine's load; goal
        # 30 M1's "no button Create table". Never blocks inside the loop: the deadline is read every turn)
        var kv = split_at(rest, "=")
        var t0 = Int(perf_counter_ns())
        var until = t0 + to_int(kv[1]) * 1_000_000
        while not has_button(host[], kv[0]) and find(host[], TEXT, kv[0], 0) < 0 and not host[].closed and Int(perf_counter_ns()) < until:
            pump()  # (sleeps 1 ms when a turn did nothing: no core spun while the job it waits for needs the CPU)
        if not has_button(host[], kv[0]) and find(host[], TEXT, kv[0], 0) < 0:
            print("TEST: no button " + kv[0] + " after " + kv[1] + " ms")
        else:
            print("WAITED: " + kv[0] + " after " + String((Int(perf_counter_ns()) - t0) // 1_000_000) + " ms", flush=True)
    elif verb == "save":  # save:Title=/path: a FileSaver's dialog answering that path (a native dialog can't be driven)
        var kv = split_at(rest, "=")
        var i = find(host[], BUTTON, kv[0], 0)
        if i < 0 or not is_file_saver(host[].rt.shown.nodes[i]):
            print("TEST: no file saver", kv[0])
            return
        host[].send(i, True, kv[1], 0, host_addr)
    elif verb == "dropfile":  # dropfile:Tag=/path[,/path…]: those files dropped on the DropTarget tagged Tag, through its GtkDropTarget's own drop signal
        var kv = split_at(rest, "=")
        var i = -1
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].kind == DROP and host[].rt.shown.nodes[k].name == kv[0]:
                i = k
        var fkey = String(DROP_FILES_KEY)
        var target = external_call["g_object_get_data", Int](host[].widgets[i], fkey.as_c_string_span()) if i >= 0 else 0
        if target == 0:
            print("TEST: no file drop target", kv[0])
            return
        var list = 0
        var made = List[Int]()
        for p in kv[1].split(","):
            var path = String(p)
            made.append(external_call["g_file_new_for_path", Int](path.as_c_string_span()))
            list = external_call["g_slist_append", Int](list, made[len(made) - 1])
        var flist = external_call["gdk_file_list_new_from_list", Int](list)  # (copies the list and refs the files)
        external_call["g_slist_free", NoneType](list)
        for f in made:
            external_call["g_object_unref", NoneType](f)
        var gv = List[Int](length=3, fill=0)  # (a GValue holding the GdkFileList, as GTK hands a real drop)
        _ = external_call["g_value_init", Int](Int(gv.unsafe_ptr()), external_call["gdk_file_list_get_type", Int]())
        external_call["g_value_take_boxed", NoneType](Int(gv.unsafe_ptr()), flist)
        var ret = List[Int](length=1, fill=0)
        var sig = String("drop")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](target, sig.as_c_string_span(), Int(gv.unsafe_ptr()), Float64(10), Float64(10), Int(ret.unsafe_ptr()))
        external_call["g_value_unset", NoneType](Int(gv.unsafe_ptr()))
        _ = gv[0]
        _ = ret[0]
    elif verb == "type" or verb == "submit" or verb == "enter":
        var kv = split_at(rest, "=")
        var i = find_field(host[], kv[0])
        if i < 0:
            print("TEST: no field", kv[0])
            return
        if verb == "type" or verb == "enter":
            var t = kv[1]
            external_call["gtk_editable_set_text", NoneType](host[].widgets[i], t.as_c_string_span())
        if verb == "submit" or verb == "enter":  # "enter": Return straight after typing
            var s = String("activate")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], s.as_c_string_span())
    elif verb == "holdtext":  # holdtext:Field=text: a change of that field held as if it came during a rebuild (D-1703: the queue's own test)
        var kv = split_at(rest, "=")
        var i = find_field(host[], kv[0])
        if i < 0:
            print("TEST: no field", kv[0])
            return
        hold_field(host[].widgets[i], kv[1])
    elif verb == "link":  # link:Text: a Paragraph's link of that text, through the label's own activate-link signal (as a click sends it)
        var found = False
        for i in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[i].kind != PARAGRAPH:
                continue
            var runs = runs_of(host[].rt.shown.nodes[i])
            for k in range(len(runs)):
                if runs[k].href != "" and runs[k].text == rest and not found:
                    found = True
                    var s = String("activate-link")
                    var uri = String(k)
                    var ret = List[c_int](length=1, fill=0)
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], s.as_c_string_span(), uri.as_c_string_span(), Int(ret.unsafe_ptr()))
                    _ = len(ret)
        if not found:
            print("TEST: no link", rest)
    elif verb == "tick":  # tick:TAG: the tick box tagged TAG (a table's row has no label to find it by)
        var i = -1
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].kind == TOGGLE and host[].rt.shown.nodes[k].name == rest:
                i = k
                break
        if i < 0:
            print("TEST: no tick box", rest)
            return
        var w = host[].widgets[i]
        var on = external_call["gtk_check_button_get_active", c_int](w)
        external_call["gtk_check_button_set_active", NoneType](w, c_int(1) - on)
    elif verb == "dragto":  # dragto:SRC=DST: the Draggable tagged SRC's content (read from its GtkDragSource) dropped on the
        var kv = split_at(rest, "=")  # DropTarget tagged DST through its GtkDropTarget's drop handler (a pointer drag can't be driven headless)
        var si = -1
        var di = -1
        for k in range(len(host[].rt.shown.nodes)):
            ref n = host[].rt.shown.nodes[k]
            if n.kind == DRAG and n.name == kv[0]:
                si = k
            if n.kind == DROP and n.name == kv[1]:
                di = k
        if si < 0 or di < 0:
            print("TEST: no draggable", kv[0], "or drop target", kv[1])
            return
        var key = String(DRAG_KEY)
        var src = external_call["g_object_get_data", Int](host[].widgets[si], key.as_c_string_span())
        var dkey = String(DROP_KEY)
        var target = external_call["g_object_get_data", Int](host[].widgets[di], dkey.as_c_string_span())
        var gv = List[Int](length=3, fill=0)
        _ = external_call["g_value_init", Int](Int(gv.unsafe_ptr()), Int(G_TYPE_STRING))
        var provider = external_call["gtk_drag_source_get_content", Int](src)
        if src == 0 or target == 0 or external_call["gdk_content_provider_get_value", c_int](provider, Int(gv.unsafe_ptr()), Int(0)) == 0:
            print("TEST: the drag source holds no text")
            return
        _ = on_drop[A](target, Int(gv.unsafe_ptr()), 0, 0, host_addr)
        external_call["g_value_unset", NoneType](Int(gv.unsafe_ptr()))
        _ = gv[0]  # (keeps the GValue's memory alive through the calls above)
    elif verb == "toggle":
        var i = find(host[], TOGGLE, rest, 0)
        if i < 0:
            print("TEST: no toggle", rest)
            return
        var w = host[].widgets[i]
        var on = external_call["gtk_check_button_get_active", c_int](w)
        external_call["gtk_check_button_set_active", NoneType](w, c_int(1) - on)
    elif verb == "select":
        var kv = split_at(rest, "=")
        var i = find(host[], DROPDOWN, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no dropdown", kv[0])
            return
        var index = -1
        ref opts = host[].rt.shown.nodes[i].options
        for j in range(len(opts)):
            if opts[j] == kv[1]:
                index = j
        if index < 0:
            print("TEST: no option", kv[1])
            return
        external_call["gtk_drop_down_set_selected", NoneType](host[].widgets[i], c_uint(index))
    elif verb == "slide":
        var kv = split_at(rest, "=")
        var i = find(host[], SLIDER, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no slider", kv[0])
            return
        external_call["gtk_range_set_value", NoneType](host[].widgets[i], Float64(to_int(kv[1])))
    elif verb == "segment" or verb == "tab" or verb == "radio":
        var kv = split_at(rest, "=")
        var kind = SEGMENTED if verb == "segment" else (TABS if verb == "tab" else RADIO)
        var i = find(host[], kind, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no", verb, kv[0])
            return
        var index = -1
        ref opts = host[].rt.shown.nodes[i].options
        for j in range(len(opts)):
            if opts[j] == kv[1]:
                index = j
        if index < 0:
            print("TEST: no option", kv[1])
            return
        if kind == RADIO:
            var b = external_call["gtk_widget_get_first_child", Int](host[].widgets[i])
            for _ in range(index):
                b = external_call["gtk_widget_get_next_sibling", Int](b)
            external_call["gtk_check_button_set_active", NoneType](b, c_int(1))
        else:
            seg_set_active(host[].widgets[i], index)
    elif verb == "textarea":
        var kv = split_at(rest, "=")
        var i = find(host[], TEXTAREA, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no textarea", kv[0])
            return
        var t = kv[1].replace("\\n", "\n")
        var buffer = external_call["gtk_text_view_get_buffer", Int](host[].widgets[i])
        external_call["gtk_text_buffer_set_text", NoneType](buffer, t.as_c_string_span(), c_int(-1))
    elif verb == "menu":  # menu:File>Save: the bar's File menu's Save item; menu:>Item: the open context menu's item
        var t = split_at(rest, ">")
        var menu = -1
        for k in range(len(host[].rt.shown.nodes)):
            ref n = host[].rt.shown.nodes[k]
            if n.kind == MENU and ((t[0] == "" and n.style == 1) or (t[0] != "" and n.style == 0 and n.text == t[0])):
                menu = k
        if menu < 0:
            print("TEST: no menu", t[0])
            return
        var item = find_item(host[], menu, t[1])
        if item < 0:
            print("TEST: no menu item", t[1])
            return
        var s = String("clicked")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[item], s.as_c_string_span())
    elif verb == "glide":  # glide:Down: a key on the grid (the first canvas that takes keys), then frames until its ring settles
        var gi = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].keys != 0:
                gi = k
                break
        if gi < 0:
            print("TEST: no canvas takes keys")
            return
        var name = "Arrow" + rest if rest == "Down" or rest == "Up" or rest == "Left" or rest == "Right" else rest
        var ready_by = perf_counter_ns() + 1_000_000_000  # (the ring must be on screen before it can glide)
        while host[].canvases[gi].drawn != host[].rt.shown.nodes[host[].canvases[gi].node].value and perf_counter_ns() < ready_by:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
            sleep(0.002)
        host[].canvas_key(gi, name, 0, host_addr)
        var before = host[].key_draws
        var worst = 0.0
        var until = perf_counter_ns() + 2_000_000_000
        var last = before
        while Int(perf_counter_ns()) < until:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
            if host[].key_draws != last:
                last = host[].key_draws
                worst = max(worst, host[].key_draw_ms)
            var settled = True
            for ref cv in host[].canvases:
                if cv.keys != 0 and cv.drawn != host[].rt.shown.nodes[cv.node].value:
                    settled = False
            if settled and last > before:
                break
            sleep(0.002)
        var done = True
        for ref cv in host[].canvases:
            if cv.keys != 0 and cv.drawn != host[].rt.shown.nodes[cv.node].value:
                done = False
        print("GLIDE: frames " + String(host[].key_draws - before) + " max_ms " + one_decimal(Float32(worst)) + " settled " + ("yes" if done else "no"))
    elif verb == "bench":  # bench:scroll=60 / bench:glide=10: the grid scrolls 3 rows a frame (or moves the selection) that many times; percentiles of the costs
        var kv = split_at(rest, "=")
        var count = to_int(kv[1])
        var gi = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].keys != 0:
                gi = k
        if gi < 0:
            print("TEST: no canvas takes keys")
            return
        var ready_by = perf_counter_ns() + 2_000_000_000
        while perf_counter_ns() < ready_by:  # (from a quiet window: the grid drawn, and no canvas still moving, such as the
            var quiet = host[].canvases[gi].drawn == host[].rt.shown.nodes[host[].canvases[gi].node].value  # island's morph to the
            for ref cv in host[].canvases:  # document after Create table, whose frames would count as the bench's uploads)
                if cv.armed:
                    quiet = False
            if quiet:
                break
            pump()
        var paints = List[Float64]()
        var uploads = List[Float64]()
        host[].frame_paints = List[Float64]()
        host[].frame_times = List[Int]()
        var draws0 = host[].canvases[gi].draws
        host[].nodes_built = 0
        host[].nodes_reused = 0
        host[].cells_built = 0
        host[].uploads = 0
        var t_start = perf_counter_ns()
        for _ in range(count):
            var before = host[].canvases[gi].draws
            if kv[0] == "scroll":
                var w = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[gi].widget)))
                host[].canvas_send(gi, PAN, w / 2, 200, 0, -3 * 26, 1, host_addr)
            else:
                host[].canvas_key(gi, "ArrowDown", 0, host_addr)
            var by = perf_counter_ns() + 1_000_000_000
            while perf_counter_ns() < by:  # (until it has drawn and settled: a glide draws several frames)
                _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
                if host[].canvases[gi].draws != before:
                    paints.append(host[].canvases[gi].paint_ms)
                    uploads.append(host[].canvases[gi].upload_ms)
                    before = host[].canvases[gi].draws
                if host[].canvases[gi].drawn == host[].rt.shown.nodes[host[].canvases[gi].node].value and not host[].canvases[gi].armed:
                    break
        var secs = Float64(Int(perf_counter_ns() - t_start)) / 1e9
        var c = host[].canvases[gi].copy()
        print("BENCH: " + kv[0] + " " + String(count) + " at " + String(c.wpx) + "x" + String(c.hpx) + " px draws " + String(c.draws - draws0)
              + " paint p50 " + one_decimal(Float32(pct(paints, 0.5))) + " p95 " + one_decimal(Float32(pct(paints, 0.95)))
              + " upload p50 " + one_decimal(Float32(pct(uploads, 0.5))) + " p95 " + one_decimal(Float32(pct(uploads, 0.95)))
              + " frame-paint p50 " + one_decimal(Float32(pct(host[].frame_paints, 0.5))) + " p95 " + one_decimal(Float32(pct(host[].frame_paints, 0.95)))
              + " interval p50 " + one_decimal(Float32(pct(intervals(host[].frame_times), 0.5))) + " p99 " + one_decimal(Float32(pct(intervals(host[].frame_times), 0.99)))
              + " within-9.5ms " + one_decimal(Float32(share_within(intervals(host[].frame_times), 9.5))) + "%"
              + " cells built " + String(host[].cells_built) + " uploads " + String(host[].uploads)
              + " layers built " + String(host[].nodes_built) + " reused " + String(host[].nodes_reused) + " seconds " + one_decimal(Float32(secs)))
    elif verb == "imepreedit" or verb == "imecommit":  # imepreedit:K=text / imecommit:K=text: the canvas's own GtkIMContext emits preedit-changed (reporting text) / commit
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node and host[].canvases[k].im != 0:
                im_place[A](host_addr, k)
                if verb == "imepreedit":
                    host[].canvases[k].test_preedit = kv[1]
                    host[].canvases[k].test_preedit_on = True
                    var sig = String("preedit-changed")
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[k].im, sig.as_c_string_span())
                else:
                    var sig = String("commit")
                    var t = kv[1]
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[k].im, sig.as_c_string_span(), t.as_c_string_span())
                    _ = t
    elif verb == "clipboardimage":  # clipboardimage:/path.png: the system clipboard holds that picture (as a screenshot tool's copy would; goal 82)
        var display = external_call["gdk_display_get_default", Int]()
        var path = rest
        var err = List[Int](length=1, fill=0)
        var tex = external_call["gdk_texture_new_from_filename", Int](path.as_c_string_span(), Int(err.unsafe_ptr()))
        if err[0] != 0:  # (read after the call: the buffer lives through it)
            external_call["g_error_free", NoneType](err[0])
        if tex == 0:
            print("TEST: clipboardimage: can't read " + path, flush=True)
            return
        external_call["gdk_clipboard_set_texture", NoneType](external_call["gdk_display_get_clipboard", Int](display), tex)
        external_call["g_object_unref", NoneType](tex)
        for _ in range(10):
            settle()
    elif verb == "answer":  # answer:<text>: the last system ask answered as its dialog would (a path; "" for cancel: nothing; goal 82)
        if rest != "":
            host[].answer(host[].ask_msg, rest, host_addr)
        for _ in range(5):
            settle()
    elif verb == "windows":  # windows: the process's toplevel windows' titles ("WINDOWS: Pnote | Print"; goal 82: a dialog is proven open)
        var list = external_call["gtk_window_get_toplevels", Int]()
        var n = Int(external_call["g_list_model_get_n_items", c_uint](list))
        var titles = List[String]()
        for k in range(n):
            var w = external_call["g_list_model_get_item", Int](list, c_uint(k))
            var t = external_call["gtk_window_get_title", Int](w)
            if external_call["gtk_widget_get_visible", c_int](w) != 0:
                titles.append(c_str(t) if t != 0 else String("(untitled)"))
            external_call["g_object_unref", NoneType](w)
        print("WINDOWS: " + " | ".join(titles), flush=True)
    elif verb == "closedialogs":  # closedialogs: every visible toplevel but the app's window closed, as its close button would (goal 82)
        var list = external_call["gtk_window_get_toplevels", Int]()
        var n = Int(external_call["g_list_model_get_n_items", c_uint](list))
        var shut = List[Int]()
        for k in range(n):
            var w = external_call["g_list_model_get_item", Int](list, c_uint(k))
            if w != host[].window and external_call["gtk_widget_get_visible", c_int](w) != 0:
                shut.append(w)
            else:
                external_call["g_object_unref", NoneType](w)
        for w in shut:
            external_call["gtk_window_close", NoneType](w)
            external_call["g_object_unref", NoneType](w)
        for _ in range(20):
            settle()
        print("CLOSED: " + String(len(shut)), flush=True)
    elif verb == "clipboard":  # clipboard:text: the system clipboard holds text (as another app's copy would)
        var display = external_call["gdk_display_get_default", Int]()
        var t = rest
        external_call["gdk_clipboard_set_text", NoneType](external_call["gdk_display_get_clipboard", Int](display), t.as_c_string_span())
        _ = t
        for _ in range(10):
            settle()
    elif verb == "env":  # env:NAME: prints `ENV NAME=<value>` as this process (and so a program it launches) has it now
        print("ENV " + rest + "=" + getenv(rest), flush=True)
    elif verb == "firstscreen":  # firstscreen: how long after the process started its first canvas picture was handed to GTK (goal 79's race)
        print("FIRSTSCREEN: " + String(round(host[].first_hand_age_ms, 1)), flush=True)
    elif verb == "noteswitch":  # noteswitch:N: App.bench_step("bench:switch") N times, each to its painted frame
        app_step_bench[A](host_addr, "NOTESWITCH", "switch", max(to_int(rest), 1))
    elif verb == "omnibar":  # omnibar:N: App.bench_step("bench:omnibar") (open, close, …) N times, each to its painted frame
        app_step_bench[A](host_addr, "OMNIBAR", "omnibar", max(to_int(rest), 1))
    elif verb == "openall":  # openall: App.bench_step("bench:openall") (a note of each kind opened in turn), to the frame
        app_step_bench[A](host_addr, "OPENALL", "openall", 3)
    elif verb == "rss":  # rss: this process's resident memory (MB), as /proc says
        print("RSS: " + String(round(rss_mb(), 1)), flush=True)
    elif verb == "framebench":  # framebench:K=pan|zoom|draw,N: N gestures on canvas K, one frame each; percentiles of the frame's work
        frame_bench[A](host_addr, rest)
    elif verb == "appbench":  # appbench:K=<name>: the app readies a bench step on canvas K (App.bench_step "bench:<name>": a zoom, a note), untimed (goal 79, D-7929)
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        var ci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node:
                ci = k
        if ci < 0:
            print("TEST: no canvas", kv[0])
            return
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + kv[1])
        var d = host[].rt.refresh()
        host[].apply(d, host_addr)
        bench_wait[A](host_addr, ci, 500_000_000)
        print("APPBENCH: " + kv[1], flush=True)
    elif verb == "gpushot":  # gpushot:K=path: the GPU frame canvas K shows now (the picture GTK holds, rendered as GTK composites it), as a PNG (goal 79)
        var kv = split_at(rest, "=")
        gpu_shot[A](host_addr, kv[0], kv[1])
    elif verb == "gpucheck":  # gpucheck:K: canvas K's picture as GTK's renderer composites it vs gpu2d's CPU executor (D-7575)
        gl_check[A](host_addr, rest)
    elif verb == "webjs":  # webjs:<tag>#<id>=<expression>: its value (awaited) in that widget's page, printed as JS: <json>
        var kv = split_at(rest, "=")
        var key = split_at(kv[0], "#")
        var wv = webviews_at(host[].webviews)
        var k = wv[].slot_of(key[0], to_int(key[1])) if wv[].state == 1 else -1
        if k < 0:
            print("TEST: no web view", kv[0])
            return
        webview_probe(host[].webviews, k, kv[1])
        var by = perf_counter_ns() + 10_000_000_000
        while not webviews_at(host[].webviews)[].probe_done and perf_counter_ns() < by:
            pump()
        print("JS: " + (webviews_at(host[].webviews)[].probe_result if webviews_at(host[].webviews)[].probe_done else String('"timed out"')))
    elif verb == "webkill":  # webkill:<tag>#<id>: ends that widget's web process, as a crash would (then waits for the reload)
        var key = split_at(rest, "#")
        var wv = webviews_at(host[].webviews)
        var k = wv[].slot_of(key[0], to_int(key[1])) if wv[].state == 1 else -1
        if k < 0:
            print("TEST: no web view", rest)
            return
        webview_kill(host[].webviews, k)
        var by = perf_counter_ns() + 15_000_000_000
        while perf_counter_ns() < by:
            pump()
            var s = webviews_at(host[].webviews)[].slots[k].copy()
            if s.gone or (s.crashes > 0 and s.loaded and s.mounts >= 1):
                break
    elif verb == "inspect":  # inspect:<tag>#<id>: WebKit's inspector for that widget's view (debug builds; release refuses)
        var key = split_at(rest, "#")
        print("INSPECTOR: " + webview_inspect(host[].webviews, key[0], to_int(key[1])))
        pump()
    elif verb == "scheme":  # scheme:dark / scheme:light: the system's colour scheme switches, live (App.appearance, the widgets' tokens)
        var styles = external_call["adw_style_manager_get_default", Int]()
        external_call["adw_style_manager_set_color_scheme", NoneType](styles, c_int(4 if rest == "dark" else 1))  # ADW_COLOR_SCHEME_FORCE_DARK / FORCE_LIGHT
        var want = 1 if rest == "dark" else 0
        var by = perf_counter_ns() + 5_000_000_000
        while (host[].dark_told != want or busy() or host[].has_pending) and perf_counter_ns() < by:
            pump()
        var until = perf_counter_ns() + 400_000_000  # (the widgets' pages restyle from their new tokens)
        while Int(perf_counter_ns()) < until:
            pump()
    elif verb == "logmark":  # logmark:/path: a line MARK at the end of that file (a test's app writes its events there)
        try:
            var f = open(rest, "a")
            f.write("MARK\n")
            f^.close()
        except:
            print("TEST: can't write", rest)
    elif verb == "burst":  # burst:tag=value~tag=value…: each on the view tagged so as it is on screen now, one after another in a single turn (no main loop between: input that comes while a rebuild waits, goal 81 M4)
        burst[A](host_addr, rest)
    elif verb == "rows":  # rows:K: the words the K-th list's row widgets show now, and where it is scrolled to (goal 81)
        var i = find(host[], LAZYLIST, "", to_int(rest))
        if i < 0:
            print("TEST: no list", rest)
            return
        var words = String("")
        var row = external_call["gtk_widget_get_first_child", Int](host[].widgets[i])
        while row != 0:
            var label = external_call["gtk_widget_get_first_child", Int](row)
            if label != 0 and external_call["gtk_widget_get_child_visible", c_int](row) != 0 and external_call["gtk_widget_get_visible", c_int](row) != 0:
                words += "|" + c_str(external_call["gtk_label_get_text", Int](label))
            row = external_call["gtk_widget_get_next_sibling", Int](row)
        var adj = external_call["gtk_scrolled_window_get_vadjustment", Int](external_call["gtk_widget_get_parent", Int](host[].widgets[i]))
        print("ROWS: " + rest + " at " + String(Int(external_call["gtk_adjustment_get_value", Float64](adj))) + " " + words)
    elif verb == "treedump":  # treedump:name: every widget's properties (mojoui.hosts.gtktree), appended to $MOJOUI_TREE
        var words = "SCREEN " + rest + "\n" + tree_words(host[].page)
        var path = getenv("MOJOUI_TREE")
        try:
            var f = open(path, "a")
            f.write(words)
            f^.close()
        except:
            print("TEST: can't write", path)
    elif verb == "shot":  # shot:/path.png: a picture now, mid-run (goal 48: an agent's UI caught while it streams)
        save_png(host[].window, rest)
    elif verb == "pause" or verb == "wait":  # pause:3000 (or wait:3000): keep the main loop running that long (a screen grab of the display can catch popovers; a video plays)
        var until = perf_counter_ns() + to_int(rest) * 1_000_000
        while Int(perf_counter_ns()) < until and not host[].closed:  # (a quit from the tray menu ends it too)
            pump()  # (D-1702: sleeps only when a turn found nothing to do; a 10 ms sleep after every turn starved frames:
            # several sources are due each frame, so a busy window skipped frames, goal 30 M1's 50-83 ms cancel gaps)
    elif verb == "open":  # open:Format, open:Format>Text colour: pops the bar's menu (or its submenu) up and leaves it open, for screenshots
        var t = split_at(rest, ">")
        var menu = -1
        for k in range(len(host[].rt.shown.nodes)):
            ref n = host[].rt.shown.nodes[k]
            if n.kind == MENU and n.style == 0 and n.text == t[0]:
                menu = k
        if menu < 0 and rest.find(".").or_else(-1) > 0:  # open:clip.mp4: a file, opened the way a person would: a file picker on screen that
            open_file(host, rest, host_addr)  # accepts it returns it (a relative name: from $MOJOUI_DOCUMENTS when set)
            return
        if menu < 0:
            print("TEST: no menu", t[0])
            return
        var target = menu
        if t[1] != "":
            target = -1
            for c in host[].rt.shown.nodes[menu].children:
                if host[].rt.shown.nodes[c].text == t[1] and len(host[].rt.shown.nodes[c].children) > 0:
                    target = c
        if target < 0:
            print("TEST: no menu item", t[1])
            return
        external_call["gtk_menu_button_popup", NoneType](host[].widgets[target])
    elif verb == "toast":  # toast:Undo: the toast's button, through its own signal
        var i = find(host[], TOAST, "", 0)
        if i < 0 or host[].toast == 0 or len(host[].rt.shown.nodes[i].options) == 0 or host[].rt.shown.nodes[i].options[0] != rest:
            print("TEST: no toast with", rest)
            return
        var s = String("button-clicked")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].toast, s.as_c_string_span())
    elif verb == "dismiss":  # dismiss: Escape on what floats: a popover or context menu closes, else the dialog
        var done = False
        var floating = List[Int]()  # (closing one sends on_close, which replaces the screen: collect first)
        for k in range(len(host[].rt.shown.nodes)):
            ref n = host[].rt.shown.nodes[k]
            if (n.kind == POPOVER or (n.kind == MENU and n.style == 1)) and k < len(host[].widgets) and host[].widgets[k] != 0:
                floating.append(host[].widgets[k])
        for pop in floating:
            external_call["gtk_popover_popdown", NoneType](pop)
            done = True
        if not done and host[].dialog != 0:
            _ = external_call["adw_dialog_close", c_int](host[].dialog)
            done = True
        if not done:
            print("TEST: nothing to dismiss")
    elif verb == "shortcut":  # shortcut:Ctrl+S: the window's key controller's own signal, as a real press sends it
        var name = rest
        var state = 0
        while True:
            if name.startswith("Super+"):
                state |= 0x4000000
                var cut = String(name[byte=6:])
                name = cut
            elif name.startswith("Ctrl+"):
                state |= 4
                var cut = String(name[byte=5:])
                name = cut
            elif name.startswith("Shift+"):
                state |= 1
                var cut = String(name[byte=6:])
                name = cut
            elif name.startswith("Alt+"):
                state |= 8
                var cut = String(name[byte=4:])
                name = cut
            else:
                break
        var keyval = gdk_keyval(name.lower() if name.byte_length() == 1 else name)
        var handled = List[c_int](length=1, fill=0)
        var signal = String("key-pressed")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].shortcut_keys, signal.as_c_string_span(), c_uint(keyval), c_uint(0), c_uint(state), Int(handled.unsafe_ptr()))
        if handled[0] == 0:
            print("TEST: no item with shortcut", rest)
        _ = len(handled)
    elif verb == "focusfield":  # focusfield:<tag>: the first text field inside the view tagged <tag> takes the keyboard, as a click in it does
        var target = -1
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].name == rest:
                target = first_field_in(host[].rt.shown, k)
                break
        if target < 0 or host[].widgets[target] == 0:
            print("TEST: no field in", rest)
            return
        _ = external_call["gtk_widget_grab_focus", c_int](host[].widgets[target])
        pump()
    elif verb == "trykey":  # trykey:Alt+ArrowRight: as shortcut:, but not firing is an answer ("KEY: name fired|passed"), not a failure
        var name = rest
        var state = 0
        while True:
            if name.startswith("Super+"):
                state |= 0x4000000
                var cut = String(name[byte=6:])
                name = cut
            elif name.startswith("Ctrl+"):
                state |= 4
                var cut = String(name[byte=5:])
                name = cut
            elif name.startswith("Shift+"):
                state |= 1
                var cut = String(name[byte=6:])
                name = cut
            elif name.startswith("Alt+"):
                state |= 8
                var cut = String(name[byte=4:])
                name = cut
            else:
                break
        var keyval = gdk_keyval(name.lower() if name.byte_length() == 1 else name)
        var handled = List[c_int](length=1, fill=0)
        var signal = String("key-pressed")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].shortcut_keys, signal.as_c_string_span(), c_uint(keyval), c_uint(0), c_uint(state), Int(handled.unsafe_ptr()))
        print("KEY: " + rest + (" fired" if handled[0] != 0 else " passed"), flush=True)
        _ = len(handled)
    elif verb == "escape":  # escape: an Escape that reached the window (the last-chance controller's own signal, goal 76)
        var handled = List[c_int](length=1, fill=0)
        var signal = String("key-pressed")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].escape_keys, signal.as_c_string_span(), c_uint(0xff1b), c_uint(0), c_uint(0), Int(handled.unsafe_ptr()))
        if handled[0] == 0:
            print("TEST: escape: no enabled item with shortcut Escape")
        _ = len(handled)
    elif verb == "rightclick":  # rightclick:K=fx,fy: the right button's click gesture's own signal at (x, y) thousandths
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        var ci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node:
                ci = k
        if ci < 0:
            print("TEST: no canvas", kv[0])
            return
        var xy = split_at(kv[1], ",")
        var cw = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
        var chh = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
        var released = String("released")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].secondary, released.as_c_string_span(), c_int(1),
            Float64(to_int(xy[0])) / 1000.0 * cw, Float64(to_int(xy[1])) / 1000.0 * chh)
    elif verb == "alert":
        var i = find(host[], ALERT, "", 0)
        if i < 0:
            print("TEST: no alert")
            return
        var index = -1
        ref opts = host[].rt.shown.nodes[i].options
        for j in range(len(opts)):
            if opts[j] == rest:
                index = j
        var id = String(index)
        if rest == "Escape":  # what AdwAlertDialog sends on Escape: its close response
            id = c_str(external_call["adw_alert_dialog_get_close_response", Int](host[].widgets[i]))
        elif index < 0:
            print("TEST: no alert button", rest)
            return
        var signal = String("response")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], signal.as_c_string_span(), id.as_c_string_span())
    elif verb == "back":
        var i = find(host[], NAVBAR, "", 0)
        if i < 0:
            print("TEST: no navbar")
            return
        var back = external_call["gtk_widget_get_first_child", Int](host[].widgets[i])
        if host[].rt.shown.nodes[i].msg == 0 or back == external_call["gtk_widget_get_last_child", Int](host[].widgets[i]):
            print("TEST: no back button")
            return
        var s = String("clicked")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](back, s.as_c_string_span())
    elif verb == "date":
        var kv = split_at(rest, "=")
        var i = find(host[], DATE, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no date picker", kv[0])
            return
        calendar_select(host[].widgets[i], kv[1])
        if calendar_date(host[].widgets[i]) == kv[1] and host[].rt.shown.nodes[i].text != kv[1]:
            var s = String("day-selected")  # make sure the selection is reported like a click
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], s.as_c_string_span())
    elif verb == "scroll" or verb == "row":
        var kv = split_at(rest, "=")
        var i = find(host[], LAZYLIST, "", to_int(kv[0]))
        if i < 0:
            print("TEST: no list", kv[0])
            return
        var position = to_int(kv[1])
        if verb == "scroll":
            external_call["gtk_list_view_scroll_to", NoneType](host[].widgets[i], c_uint(position), c_int(0), 0)
        else:
            var s = String("activate")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[i], s.as_c_string_span(), c_uint(position))
    elif verb == "key" or verb == "typekeys":  # the key controller's own signal, as a real key press sends it
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        var ci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node:
                ci = k
        if ci < 0:
            print("TEST: no canvas", kv[0])
            return
        var presses = List[String]()
        var state = 0
        if verb == "typekeys":  # typekeys:K=text: one press per character
            for ch in kv[1].codepoint_slices():
                var c = String(ch)
                presses.append("Enter" if c == "⏎" else ("Escape" if c == "⎋" else c))  # (⏎ Enter, ⎋ Escape, as in drive.py)
        else:  # key:K=shift+ctrl+Name
            var name = kv[1]
            while True:
                if name.startswith("shift+"):
                    state |= 1
                    var cut = String(name[byte=6:])
                    name = cut
                elif name.startswith("ctrl+"):
                    state |= 4
                    var cut = String(name[byte=5:])
                    name = cut
                elif name.startswith("alt+"):
                    state |= 8
                    var cut = String(name[byte=4:])
                    name = cut
                else:
                    break
            presses.append(name)
        var signal = String("key-pressed")
        for p in presses:
            # a typist's next key comes after the screen has caught up: wait out a rebuild (up to 3 s), whose idle turn waits
            # behind every frame while the island moves; a key sent while busy is dropped by the handlers (D-288)
            var free_by = perf_counter_ns() + 3_000_000_000
            while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                pump()
            if busy() or host[].has_pending:
                print("TEST: " + p + " pressed while the window was still rebuilding (it would be dropped)")
            var editor = -1  # an in-place editor open: it has the keyboard, as it would for a person
            for k in range(len(host[].rt.shown.nodes)):
                if host[].rt.shown.nodes[k].kind == FIELD and host[].rt.shown.nodes[k].value >= 1 and k < len(host[].widgets) and host[].widgets[k] != 0:
                    editor = k
            var handled = List[c_int](length=1, fill=0)
            # a person's keys go where the focus is: the editor if it has it, else the canvas (say so if neither)
            if editor >= 0 and host[].rt.shown.nodes[editor].value == 3:
                editor = -1  # (an editor that echoes the canvas's typing: the canvas has the keyboard)
            var canvas_w = 0
            for k in range(len(host[].canvases)):
                if host[].canvases[k].node == node:
                    canvas_w = host[].canvases[k].widget
            if editor >= 0 and not holds_keyboard(host[].widgets[editor]):
                print("TEST: " + p + " pressed, but the editor doesn't have the keyboard")
            elif editor < 0 and (canvas_w == 0 or not holds_keyboard(canvas_w)):
                print("TEST: " + p + " pressed, but canvas " + kv[0] + " doesn't have the keyboard")
            if editor >= 0 and p == "Enter":
                var activate = String("activate")
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].widgets[editor], activate.as_c_string_span())
            elif editor >= 0 and p == "Escape":
                if host[].editor_keys != 0:
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].editor_keys, signal.as_c_string_span(),
                        c_uint(gdk_keyval(p)), c_uint(0), c_uint(state), Int(handled.unsafe_ptr()))
            elif editor >= 0:  # a character typed into the editor where a person's would go: over the selection, at the caret
                var ed = host[].widgets[editor]
                _ = external_call["gtk_editable_delete_selection", NoneType](ed)
                var pos = List[c_int](length=1, fill=external_call["gtk_editable_get_position", c_int](ed))
                var ch = p
                external_call["gtk_editable_insert_text", NoneType](ed, ch.as_c_string_span(), c_int(ch.byte_length()), Int(pos.unsafe_ptr()))
                external_call["gtk_editable_set_position", NoneType](ed, pos[0])
                _ = len(pos)
            else:
                var cs = ci
                for k in range(len(host[].canvases)):  # (the canvas list is rebuilt when the screen's shape changes)
                    if host[].canvases[k].node == node:
                        cs = k
                if host[].im_wanted(cs) and state & 12 == 0 and typed_text(p):  # (as a real key goes: through the input method where words are being written, and only there)
                    var commit = String("commit")
                    var ch = p
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[cs].im, commit.as_c_string_span(), ch.as_c_string_span())
                    _ = ch
                elif host[].canvases[cs].keys != 0:
                    external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[cs].keys, signal.as_c_string_span(),
                        c_uint(gdk_keyval(p)), c_uint(0), c_uint(state), Int(handled.unsafe_ptr()))
            _ = len(handled)
            settle()
    elif verb == "tapspot" or verb == "hoverspot":  # tapspot:<canvas>=<name>: a click where App.spot says <name> is drawn ("clip@3": the clip
        # column's third row on screen); hoverspot: the pointer resting there (Canvas(hover=True): HOVER), then "HOVER: canvas cursor | tip"
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        var ci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node:
                ci = k
        if ci < 0:
            print("TEST: no canvas", kv[0])
            return
        wait_allocated(host[].canvases[ci].widget)
        var at = host[].rt.app.spot(host[].rt.shown.nodes[node].style, kv[1])
        if at[0] < 0:
            print("TEST: no spot", kv[1], "on", kv[0])
            return
        if verb == "hoverspot":
            canvas_hover[A](host, ci, at[0], at[1], host_addr)
            settle()
            pump()
            var n2 = canvas_node(host[], kv[0])
            if n2 >= 0:
                print("HOVER: " + kv[0] + " " + kv[1] + " cursor=" + host[].rt.shown.nodes[n2].cursor + " | tip=" + host[].rt.shown.nodes[n2].tip, flush=True)
        else:
            var released = String("released")
            var pressed = String("drag-begin")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, pressed.as_c_string_span(), at[0], at[1])
            host[].canvases[ci].moved = False
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].click, released.as_c_string_span(), c_int(1), at[0], at[1])
    elif verb == "tapbox":  # tapbox:K=Name: the app's named box (App.bench_step(canvas, "box:Name") → its centre, px), clicked as tapat: (goal 101 review 5)
        var bkv = split_at(rest, "=")
        var bnode = canvas_node(host[], bkv[0])
        var bci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == bnode:
                bci = k
        if bci < 0:
            print("TEST: no canvas", bkv[0])
            return
        wait_allocated(host[].canvases[bci].widget)  # (review 6: laid out and drawn once before the box is read, as tapat: waits)
        var bdrawn_by = perf_counter_ns() + 3_000_000_000  # (a tapbox: run shows its window (shoots), so the canvas will draw: wait for it, as framebench does)
        while (host[].has_pending or busy() or not host[].canvases_drawn()) and perf_counter_ns() < bdrawn_by:  # (review 8: pending work first: a rebuild in flight renumbers nodes)
            pump()
        if host[].has_pending or busy():  # (review 9: the screen is still being rebuilt after 3 s: don't pair new node numbers with old canvases)
            print("TEST: tapbox", bkv[1], "gave up: the screen was still being rebuilt")
            return
        bnode = canvas_node(host[], bkv[0])  # (review 8: looked up again: the wait may have rebuilt the screen)
        bci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == bnode:
                bci = k
        if bci < 0:
            print("TEST: no canvas", bkv[0])
            return
        var pt = host[].rt.app.bench_step(host[].rt.shown.nodes[bnode].style, "box:" + bkv[1])
        if pt[0] < 0:
            print("TEST: no box", bkv[1])
            return
        var bw = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[bci].widget)))
        var bh = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[bci].widget)))
        if bw <= 0 or bh <= 0:
            print("TEST: canvas", bkv[0], "has no size yet")
            return
        run_step[A](host_addr, "tapat:" + bkv[0] + "=" + String(Int(pt[0] / bw * 1000.0 + 0.5)) + "," + String(Int(pt[1] / bh * 1000.0 + 0.5)))
    elif verb == "drag" or verb == "dragat" or verb == "doubletap" or verb == "zoom" or verb == "wheel" or verb == "frames" or verb == "tapat" or verb == "holdat" or verb == "pressat" or verb == "liftat" or verb == "stroke" or verb == "render":
        var kv = split_at(rest, "=")
        var node = canvas_node(host[], kv[0])
        var ci = -1
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == node:
                ci = k
        if ci < 0:
            print("TEST: no canvas", kv[0])
            return
        wait_allocated(host[].canvases[ci].widget)
        var drawn_by = perf_counter_ns() + 3_000_000_000  # and drawn once: a person can't tap what isn't on screen yet
        while not host[].canvases_drawn() and perf_counter_ns() < drawn_by:
            if external_call["g_main_context_iteration", c_int](0, c_int(0)) == 0 and getenv("MOJOUI_SHOT") == "":
                break  # unshown window: it will never draw
        if verb == "tapat":  # a click at (x, y) thousandths of the canvas: the click gesture's own signal
            var xy = split_at(kv[1], ",")
            var cw = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
            var chh = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
            var released = String("released")
            var pressed = String("drag-begin")  # a real click presses first (the drag gesture begins: PRESS)
            if host[].canvases[ci].motion_ctl != 0:  # (and the pointer got there first: its motion, goal 79's hover)
                var moved = String("motion")
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].motion_ctl, moved.as_c_string_span(),
                    Float64(to_int(xy[0])) / 1000.0 * cw, Float64(to_int(xy[1])) / 1000.0 * chh)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, pressed.as_c_string_span(),
                Float64(to_int(xy[0])) / 1000.0 * cw, Float64(to_int(xy[1])) / 1000.0 * chh)
            host[].canvases[ci].moved = False
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].click, released.as_c_string_span(), c_int(1),
                Float64(to_int(xy[0])) / 1000.0 * cw, Float64(to_int(xy[1])) / 1000.0 * chh)
        elif verb == "holdat":  # holdat:K=fx,fy,ms: a press at (x, y) thousandths held ms milliseconds (the main loop runs: frames, timers), then lifted without moving (TAP), as a finger's press-and-hold (Soak Mission × omxcode)
            var a = split_at(kv[1], ",")
            var b = split_at(a[1], ",")
            var hx_ = Float64(to_int(a[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
            var hy_ = Float64(to_int(b[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
            var pressed = String("drag-begin")
            var released = String("released")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, pressed.as_c_string_span(), hx_, hy_)
            host[].canvases[ci].moved = False
            var until = perf_counter_ns() + to_int(b[1]) * 1_000_000
            while perf_counter_ns() < until:
                _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
            ci = canvas_index(host[], kv[0])  # (a rebuild while held renumbers the canvases: found again by its tag)
            if ci < 0:
                print("HOLD: the canvas went while held (the hold completed it)", kv[0])
                return
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].click, released.as_c_string_span(), c_int(1), hx_, hy_)
        elif verb == "pressat" or verb == "liftat":  # pressat:K=fx,fy … liftat:K=fx,fy: a finger down, other steps (wait:, shot:) while it's held, then lifted without moving (TAP) (Soak Mission × omxcode)
            var a = split_at(kv[1], ",")
            var px_ = Float64(to_int(a[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
            var py_ = Float64(to_int(a[1])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
            if verb == "pressat":
                var pressed = String("drag-begin")
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, pressed.as_c_string_span(), px_, py_)
                host[].canvases[ci].moved = False
            else:
                var released = String("released")
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].click, released.as_c_string_span(), c_int(1), px_, py_)
        elif verb == "doubletap":  # a double click at (x, y) thousandths: press, click 1, press, click 2
            var xy = split_at(kv[1], ",")
            var px = Float64(to_int(xy[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
            var py = Float64(to_int(xy[1])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
            var released = String("released")
            var pressed = String("drag-begin")
            for n_press in range(1, 3):
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, pressed.as_c_string_span(), px, py)
                host[].canvases[ci].moved = False
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].click, released.as_c_string_span(), c_int(n_press), px, py)
                settle()
        elif verb == "drag" or verb == "dragat":  # the drag gesture's own signals, as a real drag sends them
            var sx = 10.0
            var sy = 10.0
            var rest2 = kv[1]
            if verb == "dragat":  # dragat:K=fx,fy,dx,dy: start at (fx, fy) thousandths of the canvas
                var a = split_at(rest2, ",")
                var b = split_at(a[1], ",")
                sx = Float64(to_int(a[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_width", c_int](host[].canvases[ci].widget)))
                sy = Float64(to_int(b[0])) / 1000.0 * Float64(Int(external_call["gtk_widget_get_height", c_int](host[].canvases[ci].widget)))
                rest2 = b[1]
            var xy = split_at(rest2, ",")
            var dx = Float64(to_int(xy[0]))
            var dy = Float64(to_int(xy[1]))
            var begin = String("drag-begin")
            var update = String("drag-update")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, begin.as_c_string_span(), sx, sy)
            # a hand's moves come after the screen has caught up with its press: the handlers drop a move sent while a
            # rebuild runs, so the test's moves were lost and its drag selected one cell (the Mac's: 3 × 3; D-304)
            for half in range(2):
                var free_by = perf_counter_ns() + 3_000_000_000
                while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                    pump()
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, update.as_c_string_span(), dx * Float64(half + 1) / 2, dy * Float64(half + 1) / 2)
        elif verb == "render":  # render:K=path: canvas K painted by the app's draw() (pixels: the SurfacePainter reference) into a PNG
            ref cv = host[].canvases[ci]
            var wpx = cv.wpx if cv.wpx > 0 else Int(external_call["gtk_widget_get_width", c_int](cv.widget))
            var hpx = cv.hpx if cv.hpx > 0 else Int(external_call["gtk_widget_get_height", c_int](cv.widget))
            var px = List[UInt32](length=wpx * hpx, fill=0)
            var surface = Surface(Int(px.unsafe_ptr()), wpx, hpx, cv.scale if cv.scale > 0 else 1.0)
            surface.still = True
            var d = host[].rt.draw(node, surface)
            host[].apply(d, host_addr)
            var png = encode_png(px, wpx, hpx)
            try:
                with open(kv[1], "w") as f:
                    f.write_bytes(Span(png))
                print("RENDER: " + kv[0] + " " + String(wpx) + "x" + String(hpx) + " " + kv[1])
            except:
                print("TEST: can't write " + kv[1])
        elif verb == "stroke":  # stroke:K=x,y,p;x,y,p;…: a pen's press, moves and release (canvas points), each carrying its pressure
            var pts = List[Tuple[Float64, Float64, Float64]]()
            for part in kv[1].split(";"):
                var a = split_at(String(part), ",")
                var b = split_at(a[1], ",")
                pts.append((to_float(a[0]), to_float(b[0]), to_float(b[1])))
            if len(pts) == 0:
                print("TEST: an empty stroke")
                return
            var begin = String("drag-begin")
            var update = String("drag-update")
            var end = String("drag-end")
            ref cv = host[].canvases[ci]
            cv.test_pressure = pts[0][2]
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](cv.drag, begin.as_c_string_span(), pts[0][0], pts[0][1])
            # (pump() runs pending rebuilds, which renumber or replace the canvases: the canvas is found again by its tag after
            # each one, never written through an index from before it, D-7876)
            for k in range(1, len(pts)):
                var free_by = perf_counter_ns() + 3_000_000_000  # (as drag: a move sent mid-rebuild is dropped, D-304)
                while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                    pump()
                ci = canvas_index(host[], kv[0])
                if ci < 0:
                    print("TEST: the canvas went mid-stroke", kv[0])
                    return
                host[].canvases[ci].test_pressure = pts[k][2]
                external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, update.as_c_string_span(),
                    pts[k][0] - pts[0][0], pts[k][1] - pts[0][1])
            var free_by = perf_counter_ns() + 3_000_000_000
            while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                pump()
            ci = canvas_index(host[], kv[0])
            if ci < 0:
                print("TEST: the canvas went mid-stroke", kv[0])
                return
            var last = pts[len(pts) - 1]
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, end.as_c_string_span(),
                last[0] - pts[0][0], last[1] - pts[0][1])
            if ci < len(host[].canvases):
                host[].canvases[ci].test_pressure = -1
        elif verb == "zoom":  # the scroll controller's signal: 4 notches up = 2×
            var factor = Float64(to_int(kv[1]))
            var handled = List[c_int](length=1, fill=0)
            var signal = String("scroll")
            host[].canvases[ci].test_zoom = True  # (a zoom: ctrl held, on a canvas whose plain scroll pans)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].scroll, signal.as_c_string_span(), Float64(0), -4.0 * log2(factor), Int(handled.unsafe_ptr()))
            host[].canvases[ci].test_zoom = False
            _ = len(handled)
        elif verb == "wheel":  # wheel:K=dx,dy: the canvas's scroll controller's signal, in wheel notches, no modifier (D-1218)
            var d = split_at(kv[1], ",")
            var handled = List[c_int](length=1, fill=0)
            var signal = String("scroll")
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].scroll, signal.as_c_string_span(), to_float(d[0]), to_float(d[1]), Int(handled.unsafe_ptr()))
            _ = len(handled)
        else:  # frames: let the display run n frames, then report the rate
            var n = to_int(kv[1])
            var start = host[].canvases[ci].frames
            var draws = host[].canvases[ci].draws
            var first = 0
            var deadline = perf_counter_ns() + 20_000_000_000
            while perf_counter_ns() < deadline:
                pump()
                if ci >= len(host[].canvases):
                    break
                var done = host[].canvases[ci].frames - start
                if done == 1 and first == 0:
                    first = host[].canvases[ci].last_us
                    draws = host[].canvases[ci].draws
                if done > n:
                    break
            var ms = Float64(host[].canvases[ci].last_us - first) / 1000.0
            var got = host[].canvases[ci].frames - start - 1
            var fps = Float64(got) / (ms / 1000.0) if ms > 0 else 0.0
            print("FRAMES: " + String(got) + " in " + one_decimal(Float32(ms)) + " ms = " + one_decimal(Float32(fps)) + " fps, draws " + String(host[].canvases[ci].draws - draws))
    elif verb == "a11y":  # a11y: what a screen reader can't name on this screen (mojoui.a11y.audit), and every label the host set, as GTK reports it (GTK_A11Y=test)
        var unnamed = audit(host[].rt.shown)
        print("A11Y: " + String(len(unnamed)) + " unnamed")
        for line in unnamed:
            print("A11Y UNNAMED: " + line)
        for k in range(len(host[].rt.shown.nodes)):  # (GTK agrees those have no label of their own: the check can fail)
            if needs_name(host[].rt.shown.nodes[k]) and accessible_name(host[].rt.shown.nodes[k]) == "" and k < len(host[].widgets) and host[].widgets[k] != 0:
                var has = external_call["gtk_test_accessible_has_property", c_int](host[].widgets[k], c_int(GTK_ACCESSIBLE_PROPERTY_LABEL))
                print("A11Y GTK LABEL: #" + String(k) + " " + ("set" if has != 0 else "none"), flush=True)
        for k in range(len(host[].rt.shown.nodes)):
            var want = explicit_name(host[].rt.shown.nodes[k])
            if want == "" or k >= len(host[].widgets) or host[].widgets[k] == 0:
                continue
            var got = accessible_label_is(host[].widgets[k], want)
            print("A11Y LABEL: #" + String(k) + " " + host[].rt.shown.nodes[k].name + " = " + want + (" (ok)" if got == "" else " (GTK: " + got + ")"))
    elif verb == "boards":  # boards:<step>: every Board's size and its children's places now ("BOARDS: step WxH", then BOARD: lines)
        pump()
        for i in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[i].kind == BOARD and not host[].board_list:
                var room = String("")
                var scroller = host[].outers[i]
                if scroller != 0:  # (the room the page gives the Board: its scroller's size; bigger content would scroll)
                    room = " in " + String(Int(external_call["gtk_widget_get_width", c_int](scroller))) + "x" + String(Int(external_call["gtk_widget_get_height", c_int](scroller)))
                var zs = board_scale(host[].rt.shown.nodes[i])
                print("BOARDS: " + rest + " " + String(host[].rt.shown.nodes[i].spacing) + "x" + String(host[].rt.shown.nodes[i].size) + room
                      + (" zoom " + String(Int(zs * 100 + 0.5)) if zs != 1.0 else ""))
                for c in host[].rt.shown.nodes[i].children:  # (the widget as GTK allocated it, not the node's wish)
                    ref ch = host[].rt.shown.nodes[c]
                    if ch.name == "":
                        continue
                    var kk = 0
                    for cc in host[].rt.shown.nodes[i].children:
                        if cc == c:
                            break
                        kk += 1
                    if board_tone(host[].rt.shown.nodes[i], kk) == 5:  # (a free canvas's focused card: "BOARDFOCUS: tag")
                        print("BOARDFOCUS: " + ch.name)
                    if ch.name == "board-guide":  # (a free canvas's snap line: "GUIDE: x,y wxh" while one shows)
                        if ch.x >= 0:
                            print("GUIDE: " + String(ch.x) + "," + String(ch.y) + " " + String(ch.w) + "x" + String(ch.h))
                        continue
                    var ax = ch.x
                    var ay = ch.y
                    var aw = ch.w
                    var ah = ch.h
                    for ref b in host[].boards:
                        if b.node == c:  # (its border box in the Board's coordinates)
                            var rect = List[Float32](length=4, fill=0)
                            if external_call["gtk_widget_compute_bounds", c_int](b.widget, b.fixed, Int(rect.unsafe_ptr())) != 0:
                                ax = Int(rect[0] + 0.5)
                                ay = Int(rect[1] + 0.5)
                                aw = Int(rect[2] + 0.5)
                                ah = Int(rect[3] + 0.5)
                    print("BOARD: " + ch.name + " at " + String(ax) + "," + String(ay) + " " + String(aw) + "x" + String(ah)
                          + ("" if aw == ch.w and ah == ch.h and ax == ch.x and ay == ch.y else " (asked " + String(ch.x) + "," + String(ch.y) + " " + String(ch.w) + "x" + String(ch.h) + ")"))
    elif verb == "boardscroll":  # boardscroll:<points|end|now>: the Board's page scrolled down that far (now: left where it is) ("BOARDSCROLL: value of upper, page")
        pump()
        for sc in host[].board_scrollers:
            if sc[0] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[sc[0]].kind == BOARD:
                var adj = external_call["gtk_scrolled_window_get_vadjustment", Int](sc[1])
                var upper = external_call["gtk_adjustment_get_upper", Float64](adj)
                var page = external_call["gtk_adjustment_get_page_size", Float64](adj)
                if rest != "now":
                    external_call["gtk_adjustment_set_value", NoneType](adj, upper if rest == "end" else Float64(to_int(rest)))
                    pump()
                var value = external_call["gtk_adjustment_get_value", Float64](adj)
                print("BOARDSCROLL: " + String(Int(value + 0.5)) + " of " + String(Int(upper + 0.5)) + ", " + String(Int(page + 0.5)))
                break
    elif verb == "focus":  # focus:<title or tag>: that button given keyboard focus, as Tab would ("FOCUS: name at x,y wxh" in the window)
        pump()
        var i = find(host[], BUTTON, rest, 0)
        if i < 0:
            for k in range(len(host[].rt.shown.nodes)):
                if host[].rt.shown.nodes[k].kind == BUTTON and host[].rt.shown.nodes[k].name == rest:
                    i = k
                    break
        if i < 0 or i >= len(host[].widgets) or host[].widgets[i] == 0:
            print("TEST: no button", rest)
            return
        external_call["gtk_window_set_focus_visible", NoneType](host[].window, c_int(1))
        _ = external_call["gtk_widget_grab_focus", c_int](host[].widgets[i])
        pump()
        var rect = List[Float32](length=4, fill=0)
        _ = external_call["gtk_widget_compute_bounds", c_int](host[].widgets[i], host[].window, Int(rect.unsafe_ptr()))
        print("FOCUS: " + rest + " at " + String(Int(rect[0] + 0.5)) + "," + String(Int(rect[1] + 0.5)) + " " + String(Int(rect[2] + 0.5)) + "x" + String(Int(rect[3] + 0.5)))
    elif verb == "measure":  # measure:<words>: the first label showing them, as wide and high as GTK drew it ("MEASURE: words WxH")
        pump()
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].kind == TEXT and host[].rt.shown.nodes[k].text == rest and k < len(host[].widgets) and host[].widgets[k] != 0:
                var w = host[].widgets[k]
                if Int(external_call["g_type_check_instance_is_a", c_int](w, external_call["gtk_label_get_type", Int]())) == 0:
                    continue  # (a label inside a box of its own: the box isn't the words)
                var size = List[c_int](length=2, fill=0)  # (the words' own size: a label can be stretched wider than them)
                var layout = external_call["gtk_label_get_layout", Int](w)
                external_call["pango_layout_get_pixel_size", NoneType](layout, Int(size.unsafe_ptr()), Int(size.unsafe_ptr()) + 4)
                print("MEASURE: " + rest + " " + String(Int(size[0])) + "x" + String(Int(size[1])))
                return
        print("TEST: no label", rest)
    elif verb == "window":  # window:WxH: the window resized, as a person drags its edge
        var wh = split_at(rest, "x")
        external_call["gtk_window_set_default_size", NoneType](host[].window, c_int(to_int(wh[0])), c_int(to_int(wh[1])))
        pump()
    elif verb == "regions":  # regions:/path.json: the window's regions (mojoui.regions) in the window's pixels, as [{"name", "x", "y", "w", "h"}]
        write_regions(host[], rest)
    elif verb == "tags":  # tags: (or tags:PREFIX) every tagged view's bounds in the window, `TAG: <tag> x,y wxh` (goal 84: the web and UIKit print the same)
        pump()
        for k in range(min(len(host[].rt.shown.nodes), len(host[].widgets))):
            var name = host[].rt.shown.nodes[k].name
            if name == "" or not name.startswith(rest) or host[].widgets[k] == 0:
                continue
            var b = widget_rect(host[], host[].widgets[k])
            print("TAG: " + name + " " + String(Int(b[0] + 0.5)) + "," + String(Int(b[1] + 0.5)) + " " + String(Int(b[2] + 0.5)) + "x" + String(Int(b[3] + 0.5)), flush=True)
    elif verb == "say":  # say:TAG[@n]: what the n-th view tagged TAG says now (@-1: the last): its tooltip, else its words
        var ts = split_at(rest, "@")
        var tag = ts[0]
        var want = to_int(ts[1]) if ts[1] != "" else 0
        var hits = List[Int]()
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].name == tag:
                hits.append(k)
        var at = want if want >= 0 else len(hits) + want
        if at >= 0 and at < len(hits):
            ref n = host[].rt.shown.nodes[hits[at]]
            print("SAYS: " + rest + " = " + (n.tip if n.tip != "" else n.text), flush=True)
        else:
            print("TEST: nothing tagged " + rest, flush=True)
    elif verb == "words":  # words:TAG: the words every text inside the first view tagged TAG shows, in order, as the labels hold them (`WORDS: TAG = a | b`; goal 106 M4: a chat's transcript read back)
        pump()
        var top = -1
        for k in range(len(host[].rt.shown.nodes)):
            if top < 0 and host[].rt.shown.nodes[k].name == rest:
                top = k
        if top < 0:
            print("TEST: nothing tagged " + rest, flush=True)
        else:
            var said = String("")
            var stack = List[Int]()
            stack.append(top)
            while len(stack) > 0:
                var k = stack.pop()
                ref n = host[].rt.shown.nodes[k]
                if (n.kind == TEXT or n.kind == PARAGRAPH) and k < len(host[].widgets) and host[].widgets[k] != 0:
                    var shown = plain_words(c_str(external_call["gtk_label_get_text", Int](host[].widgets[k])))
                    if shown != "":
                        said += (" | " if said != "" else "") + shown
                for c in range(len(n.children) - 1, -1, -1):  # (first child on top: the views in reading order)
                    stack.append(n.children[c])
            print("WORDS: " + rest + " = " + said, flush=True)
    elif verb == "gaps":  # gaps:start forgets the frames painted so far; gaps:N runs the main loop N ms, then prints the longest gap between painted frames
        # (a freeze detector, D-1309: gaps:start shows the window if a test hasn't, listens to its paints as MOJOUI_TRACE
        # does, and asks for a redraw on every frame until gaps:N ends, so a window with nothing moving still paints at the
        # display's rate and only a busy UI thread makes a gap). Under MOJOUI_TRACE (paints already timed: goal 30's runs)
        # it only forgets the frames so far, as before D-1309: the gaps are between the app's own paints (D-1324)
        if rest == "start":
            show_test_window(host[].window)
            var force = False
            if not host[].paint_timed:
                var clock = external_call["gtk_widget_get_frame_clock", Int](host[].window)
                if clock != 0:
                    connect(clock, "before-paint", on_before_paint[A], host_addr)
                    connect(clock, "after-paint", on_after_paint[A], host_addr)
                    host[].paint_timed = True
                    force = True
            elif app_data("mojoui-gaps-forced") != 0:
                force = True
            set_app_data("mojoui-gaps-forced", 1 if force else 0)
            if force and app_data("mojoui-gaps-ticking") == 0:
                set_app_data("mojoui-gaps-ticking", 1)
                _ = external_call["gtk_widget_add_tick_callback", c_uint](host[].window, on_gaps_tick, 0, 0)
            host[].frame_times = List[Int]()
            print("GAPS: start", flush=True)
            return
        var until = Int(perf_counter_ns()) + to_int(rest) * 1_000_000
        while Int(perf_counter_ns()) < until:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
        set_app_data("mojoui-gaps-ticking", 0)
        var worst = 0.0  # (every gap, the long ones too: intervals() leaves out a bench's pauses, which is what this looks for)
        for k in range(1, len(host[].frame_times)):
            worst = max(worst, Float64(host[].frame_times[k] - host[].frame_times[k - 1]) / 1e6)
        print("GAPS: " + String(len(host[].frame_times)) + " frames, longest " + one_decimal(Float32(worst)) + " ms")
    elif verb == "move" or verb == "resize" or verb == "dragcard":  # a board object dragged by its header (or its corner), as a real drag sends it
        # (dragcard:<a>=<b>: a's header dragged until a's middle is over b's middle)
        var kv = split_at(rest, "=")
        var bi = -1
        for k in range(len(host[].boards)):
            if host[].rt.shown.nodes[host[].boards[k].node].name == kv[0]:
                bi = k
        if bi < 0:
            print("TEST: no board object", kv[0])
            return
        var dx = 0.0
        var dy = 0.0
        if verb == "dragcard":
            var ti = -1
            for k in range(len(host[].boards)):
                if host[].rt.shown.nodes[host[].boards[k].node].name == kv[1]:
                    ti = k
            if ti < 0:
                print("TEST: no board object", kv[1])
                return
            ref a = host[].rt.shown.nodes[host[].boards[bi].node]
            ref t = host[].rt.shown.nodes[host[].boards[ti].node]
            dx = Float64((t.x + t.w // 2) - (a.x + a.w // 2))
            dy = Float64((t.y + t.h // 2) - (a.y + a.h // 2))
        else:
            var xy = split_at(kv[1], ",")
            dx = Float64(to_int(xy[0]))
            dy = Float64(to_int(xy[1]))
        wait_allocated(host[].boards[bi].widget)
        var w = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].boards[bi].widget)))
        var h = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].boards[bi].widget)))
        ref n = host[].rt.shown.nodes[host[].boards[bi].node]
        var sx = Float64(n.x) + (w - 8 if verb == "resize" else 20.0)  # in the board's coordinates
        var sy = Float64(n.y) + (h - 8 if verb == "resize" else 16.0)
        var begin = String("drag-begin")
        var update = String("drag-update")
        var end = String("drag-end")
        var g = host[].boards[bi].drag
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, begin.as_c_string_span(), sx, sy)
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, update.as_c_string_span(), dx / 2, dy / 2)
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, update.as_c_string_span(), dx, dy)
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, end.as_c_string_span(), dx, dy)
    elif verb == "freedrag":  # freedrag:<tag>=<handle>,dx,dy[,steps[,alt]]: a free canvas's card grabbed by a handle (n, s, e, w, ne, nw, sw,
        # se, move) as a hand does (drag-begin where that handle is; `steps` motion frames, each printed as GTK laid it out:
        # "LIVE: tag k/steps x,y wxh" in page points; the cursor there first: "CURSOR: tag handle name"), then let go
        var kv = split_at(rest, "=")
        var parts = List[String]()
        var spec_text = kv[1]
        for piece in spec_text.split(","):
            parts.append(String(piece))
        var bi = -1
        for k in range(len(host[].boards)):
            if host[].rt.shown.nodes[host[].boards[k].node].name == kv[0]:
                bi = k
        if bi < 0 or len(parts) < 3:
            print("TEST: no board object", kv[0])
            return
        var handle = handle_of(parts[0])
        var dx = Float64(to_int(parts[1]))
        var dy = Float64(to_int(parts[2]))
        var steps = to_int(parts[3]) if len(parts) > 3 else 6
        host[].test_alt = len(parts) > 4 and parts[4].startswith("alt")
        var mid_view = len(parts) > 4 and parts[4].endswith("view")
        var mid_zoom = len(parts) > 4 and parts[4].endswith("zoom")  # (…,alt+zoom: half way, a Ctrl+wheel notch out through the host's own zoom, the button held)  # (…,alt+view: half way, the page scrolls and the app hears "view", as 120 ms after a real scroll)
        wait_allocated(host[].boards[bi].widget)
        var g = host[].boards[bi].drag
        var board = host[].boards[bi].board
        var sc = board_scale(host[].rt.shown.nodes[board])
        var w = Int(external_call["gtk_widget_get_width", c_int](host[].boards[bi].widget))
        var h = Int(external_call["gtk_widget_get_height", c_int](host[].boards[bi].widget))
        var pt = handle_point(handle, w, h)
        ref n0 = host[].rt.shown.nodes[host[].boards[bi].node]
        var sx = (Float64(n0.x) + Float64(pt[0])) * sc
        var sy = (Float64(n0.y) + Float64(pt[1])) * sc
        var hit = free_hit[A](host, g, sx, sy)
        print("CURSOR: " + kv[0] + " " + handle_name(handle) + " " + (handle_cursor(hit[1]) if hit[0] == bi else String("(another card: " + String(hit[0]) + ")")), flush=True)
        var begin = String("drag-begin")
        var update = String("drag-update")
        var end = String("drag-end")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, begin.as_c_string_span(), sx, sy)
        var tag = kv[0]
        for k in range(1, steps + 1):
            var free_by = perf_counter_ns() + 3_000_000_000
            while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                pump()
            var f = Float64(k) / Float64(steps)
            var draws0 = 0
            for ref cv in host[].canvases:
                draws0 += cv.draws
            var t0 = perf_counter_ns()
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, update.as_c_string_span(), dx * f * sc, dy * f * sc)
            var t1 = perf_counter_ns()  # (the app's update, view, diff and the patches applied)
            settle()
            pump()
            wait_frame(host[].window)  # (laid out: what a person sees on this frame)
            var t2 = perf_counter_ns()
            var draws1 = 0
            for ref cv in host[].canvases:
                draws1 += cv.draws
            print("LIVEMS: " + kv[0] + " " + String(k) + " update " + one_decimal(Float32(Float64(t1 - t0) / 1e6)) + " frame "
                  + one_decimal(Float32(Float64(t2 - t0) / 1e6)) + " draws " + String(draws1 - draws0) + " of " + String(len(host[].canvases)), flush=True)
            var scn = board_scale(host[].rt.shown.nodes[board]) if 0 <= board < len(host[].rt.shown.nodes) else sc  # (the zoom now)
            for ref b in host[].boards:  # (the card as GTK laid it out on this frame, in page points)
                if host[].rt.shown.nodes[b.node].name == tag:
                    var rect = List[Float32](length=4, fill=0)
                    if external_call["gtk_widget_compute_bounds", c_int](b.widget, b.fixed, Int(rect.unsafe_ptr())) != 0:
                        print("LIVE: " + tag + " " + String(k) + "/" + String(steps) + " " + String(Int(Float64(rect[0]) / scn + 0.5)) + "," + String(Int(Float64(rect[1]) / scn + 0.5))
                              + " " + String(Int(Float64(rect[2]) / scn + 0.5)) + "x" + String(Int(Float64(rect[3]) / scn + 0.5)), flush=True)
                    _ = len(rect)
                    break
            if 0 <= board < len(host[].rt.shown.nodes):  # (the snap guides showing on this frame: "LIVEGUIDE: k x,y wxh")
                for c in host[].rt.shown.nodes[board].children:
                    ref gn = host[].rt.shown.nodes[c]
                    if gn.name == "board-guide" and gn.x >= 0:
                        print("LIVEGUIDE: " + String(k) + " " + String(gn.x) + "," + String(gn.y) + " " + String(gn.w) + "x" + String(gn.h), flush=True)
            if k == steps // 2 and mid_zoom:
                board_wheel_zoom[A](host, g, 1, host_addr)
                settle()
                pump()
                wait_frame(host[].window)
                print("LIVEZOOM: " + tag + " after frame " + String(k) + " zoom " + String(Int(board_scale(host[].rt.shown.nodes[board]) * 100 + 0.5)), flush=True)
            if k == steps // 2 and mid_view:
                for sc2 in host[].board_scrollers:
                    if sc2[0] == board:
                        var vadj = external_call["gtk_scrolled_window_get_vadjustment", Int](sc2[1])
                        external_call["gtk_adjustment_set_value", NoneType](vadj, external_call["gtk_adjustment_get_value", Float64](vadj) + 40)
                pump()
                send_views[A](host, host_addr)
                settle()
                print("LIVEVIEW: " + tag + " after frame " + String(k), flush=True)
            if k == steps // 2 and getenv("MOJOUI_SHOTS_EACH") != "":  # (the drag itself, half way)
                wait_frame(host[].window)
                save_png(host[].window, getenv("MOJOUI_SHOTS_EACH") + "-" + two_digits(host[].step_no) + "a.png")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](g, end.as_c_string_span(), dx * sc, dy * sc)
        host[].test_alt = False
    elif verb == "boardcursor":  # boardcursor:<tag>=<handle>: the cursor GTK shows over that handle ("CURSOR: tag handle name")
        var kv = split_at(rest, "=")
        for k in range(len(host[].boards)):
            if host[].rt.shown.nodes[host[].boards[k].node].name == kv[0]:
                var handle = handle_of(kv[1])
                var sc = board_scale(host[].rt.shown.nodes[host[].boards[k].board])
                var w = Int(external_call["gtk_widget_get_width", c_int](host[].boards[k].widget))
                var h = Int(external_call["gtk_widget_get_height", c_int](host[].boards[k].widget))
                var pt = handle_point(handle, w, h)
                ref n0 = host[].rt.shown.nodes[host[].boards[k].node]
                var hit = free_hit[A](host, host[].boards[k].drag, (Float64(n0.x) + Float64(pt[0])) * sc, (Float64(n0.y) + Float64(pt[1])) * sc)
                print("CURSOR: " + kv[0] + " " + kv[1] + " " + (handle_cursor(hit[1]) if hit[0] == k else String("(another card)")), flush=True)
                break
    elif verb == "ctrlwheel":  # ctrlwheel:<dy>: a Ctrl+wheel notch over the free canvas (dy > 0: out), through the host's own zoom
        for k in range(len(host[].boards)):
            if is_free(host[].rt.shown.nodes[host[].boards[k].board].text):
                board_wheel_zoom[A](host, host[].boards[k].drag, Float64(to_int(rest)), host_addr)
                break
    elif verb == "pagescroll":  # pagescroll:<points|now>: the first Scroll's page moved down that far (now: left where it is) (goal 92: "SCROLL: at <keep name> y=<value> max=<upper - page>")
        var si = -1
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].kind == SCROLL and (si < 0 or (host[].rt.shown.nodes[si].hint == "" and host[].rt.shown.nodes[k].hint != "")):
                si = k
        if si < 0 or host[].widgets[si] == 0:
            print("SCROLL: none", flush=True)
            return
        var adj = external_call["gtk_scrolled_window_get_vadjustment", Int](host[].widgets[si])
        if rest != "now":
            external_call["gtk_adjustment_set_value", NoneType](adj, Float64(to_int(rest)))
            for _ in range(10):
                settle()
        var top = external_call["gtk_adjustment_get_upper", Float64](adj) - external_call["gtk_adjustment_get_page_size", Float64](adj)
        print("SCROLL: at " + host[].rt.shown.nodes[si].hint + " y=" + String(Int(external_call["gtk_adjustment_get_value", Float64](adj) + 0.5)) + " max=" + String(Int(top + 0.5)), flush=True)
    elif verb == "boardscrollx":  # boardscrollx:<points|end|now>: the Board's page scrolled sideways ("BOARDSCROLLX: value of upper, page")
        pump()
        for sc in host[].board_scrollers:
            if sc[0] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[sc[0]].kind == BOARD:
                var adj = external_call["gtk_scrolled_window_get_hadjustment", Int](sc[1])
                var upper = external_call["gtk_adjustment_get_upper", Float64](adj)
                var page = external_call["gtk_adjustment_get_page_size", Float64](adj)
                if rest != "now":
                    external_call["gtk_adjustment_set_value", NoneType](adj, upper if rest == "end" else Float64(to_int(rest)))
                    pump()
                var value = external_call["gtk_adjustment_get_value", Float64](adj)
                print("BOARDSCROLLX: " + String(Int(value + 0.5)) + " of " + String(Int(upper + 0.5)) + ", " + String(Int(page + 0.5)))
                break
    elif verb == "hold":  # hold:<card>=ms: a press on the Board card titled <card>, held still that long (left pressed: release: lets go)
        var kv = split_at(rest, "=")
        var bi = board_card(host[], kv[0])
        if bi < 0:
            print("TEST: no card", kv[0])
            return
        wait_allocated(host[].boards[bi].widget)
        ref n = host[].rt.shown.nodes[host[].boards[bi].node]
        var w = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].boards[bi].widget)))
        var h = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].boards[bi].widget)))
        var begin = String("drag-begin")
        host[].test_drag = host[].boards[bi].drag
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].test_drag, begin.as_c_string_span(), Float64(n.x) + w / 2, Float64(n.y) + h / 2)
        var until = Int(perf_counter_ns()) + to_int(kv[1]) * 1_000_000
        while Int(perf_counter_ns()) < until:
            _ = external_call["g_main_context_iteration", c_int](0, c_int(0))
    elif verb == "release":  # release: lets go of what hold: pressed
        if host[].test_drag == 0:
            print("TEST: nothing held")
            return
        var end = String("drag-end")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].test_drag, end.as_c_string_span(), Float64(0), Float64(0))
        host[].test_drag = 0
    elif verb == "timelink":  # timelink:<card>.<column>=<video>@<seconds>: that column dragged onto the video, the panel's offset set, Link
        var kv = split_at(rest, "@")
        run_step[A](host_addr, "linkdrag:" + kv[0])
        settle()
        run_step[A](host_addr, "enter:seconds=" + kv[1])
        settle()
        run_step[A](host_addr, "tap:Link")
    elif verb == "linkdrag":  # linkdrag:<card>.<column>=<card>: the column's header (App.spot) dragged onto the other card, as a hand does
        var kv = split_at(rest, "=")
        var dot = kv[0].rfind(".").or_else(-1)
        if dot <= 0:
            print("TEST: linkdrag wants card.column=card", rest)
            return
        var src = String(kv[0][byte=0:dot])
        var column = String(kv[0][byte = dot + 1 :])
        var bi = board_card(host[], src)
        var ti = board_card(host[], kv[1])
        if bi < 0 or ti < 0:
            print("TEST: no card", src if bi < 0 else kv[1])
            return
        var ci = -1  # the source card's first canvas (its grid)
        var cnode = first_canvas_in(host[].rt.shown, host[].boards[bi].node)
        for k in range(len(host[].canvases)):
            if host[].canvases[k].node == cnode:
                ci = k
        if ci < 0:
            print("TEST: no canvas in", src)
            return
        wait_allocated(host[].canvases[ci].widget)
        var at = host[].rt.app.spot(host[].rt.shown.nodes[cnode].style, column)
        if at[0] < 0:
            print("TEST: no column", column, "in", src)
            return
        var cr = widget_rect(host[], host[].canvases[ci].widget)
        var fr = widget_rect(host[], host[].boards[ti].fixed)
        ref tn = host[].rt.shown.nodes[host[].boards[ti].node]
        var tw = Float64(Int(external_call["gtk_widget_get_width", c_int](host[].boards[ti].widget)))
        var th = Float64(Int(external_call["gtk_widget_get_height", c_int](host[].boards[ti].widget)))
        var x0 = fr[0] + Float64(tn.x)  # the target in the window, clipped to its board's scroller: a hand drops it where it shows
        var y0 = fr[1] + Float64(tn.y)
        var x1 = x0 + tw
        var y1 = y0 + th
        for sc in host[].board_scrollers:
            if sc[0] == host[].boards[ti].board:
                var vr = widget_rect(host[], sc[1])
                x0 = max(x0, vr[0])
                y0 = max(y0, vr[1])
                x1 = min(x1, vr[0] + vr[2])
                y1 = min(y1, vr[1] + vr[3])
        var to_x = (x0 + x1) / 2 - cr[0]  # the target's middle in view, in the canvas's coordinates
        var to_y = y0 + (y1 - y0) * 0.4 - cr[1]
        var dx = to_x - at[0]
        var dy = to_y - at[1]
        var begin = String("drag-begin")
        var update = String("drag-update")
        var end = String("drag-end")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, begin.as_c_string_span(), at[0], at[1])
        comptime STEPS = 8
        for k in range(1, STEPS + 1):
            var free_by = perf_counter_ns() + 3_000_000_000
            while (busy() or host[].has_pending) and perf_counter_ns() < free_by:
                pump()
            var f = Float64(k) / Float64(STEPS)
            external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, update.as_c_string_span(), dx * f, dy * f)
            settle()
            if k == STEPS - 1 and getenv("MOJOUI_SHOTS_EACH") != "":  # (the drag itself, before the drop)
                wait_frame(host[].window)
                save_png(host[].window, getenv("MOJOUI_SHOTS_EACH") + "-" + two_digits(host[].step_no) + "a.png")
        external_call["g_signal_emit_by_name", NoneType, num_fixed_args=2](host[].canvases[ci].drag, end.as_c_string_span(), dx, dy)
    else:
        print("TEST: unknown step", step)


def two_digits(n: Int) -> String:
    return ("0" if n < 10 else "") + String(n)


def board_card(host: GtkHost, title: String) -> Int:
    """The Board child (its index in host.boards) whose card is titled `title` (its first headline: mojoui.regions)."""
    for k in range(len(host.boards)):
        if headline_in(host.rt.shown, host.boards[k].node) == title:
            return k
    return -1


def first_field_in(v: View, i: Int) -> Int:
    """The first text field inside node i (depth first), else -1."""
    if v.nodes[i].kind == FIELD:
        return i
    for c in v.nodes[i].children:
        var f = first_field_in(v, c)
        if f >= 0:
            return f
    return -1


def first_canvas_in(v: View, i: Int) -> Int:
    """The first Canvas node inside node i (depth first), else -1."""
    if v.nodes[i].kind == CANVAS:
        return i
    for c in v.nodes[i].children:
        var f = first_canvas_in(v, c)
        if f >= 0:
            return f
    return -1


def wait_webviews[A: App](host_addr: Int):
    """(Test runs) Until every WebComponent's page has loaded and its widget mounted and measured (up to 20 s): steps
    and the report then see the widgets, as the web's checks wait for theirs."""
    var host = host_at[A](host_addr)
    var by = perf_counter_ns() + 20_000_000_000
    while perf_counter_ns() < by:
        var wv = webviews_at(host[].webviews)
        var waiting = False
        for ref slot in wv[].slots:
            if not slot.gone and (not slot.loaded or slot.mounts < 1 or slot.height < 0):
                waiting = True
        if not waiting:
            break
        pump()
    settle()


def report[A: App](host_addr: Int):
    """Prints every widget's state as GTK reports it, in screen order (alerts last,
    since they float above the page on every host)."""
    report_pass[A](host_addr, False)
    report_pass[A](host_addr, True)
    print("FOCUS: " + focus_label[A](host_addr))
    print("DEVTOOLS: " + ("on" if DEVTOOLS else "off"))


def focus_label[A: App](host_addr: Int) -> String:
    """What has the keyboard: a widget's key (<tag>#<id>) when it is inside a WebComponent's view, "button:<title>" for a
    button, else the node's kind; "none" (scripts/check M1b reads it for the Tab order)."""
    var host = host_at[A](host_addr)
    var w = external_call["gtk_root_get_focus", Int](host[].window) if host[].window != 0 else 0
    var wv = webviews_at(host[].webviews)
    while w != 0:
        var k = wv[].slot_by(w)
        if k >= 0:
            return wv[].slots[k].key()
        var node = get_node(w)
        if 0 <= node < len(host[].rt.shown.nodes):
            ref n = host[].rt.shown.nodes[node]
            return ("button:" + n.text) if n.kind == BUTTON else ("kind:" + String(n.kind))
        w = external_call["gtk_widget_get_parent", Int](w)
    return "none"


def report_pass[A: App](host_addr: Int, alerts: Bool):
    var host = host_at[A](host_addr)
    if not alerts:
        print("NATIVE: GTK " + String(external_call["gtk_get_major_version", c_int]()) + "." + String(external_call["gtk_get_minor_version", c_int]()))
        if host[].window != 0 and external_call["gtk_window_get_icon_name", Int](host[].window) != 0:
            print("WINDOW-ICON: " + c_str(external_call["gtk_window_get_icon_name", Int](host[].window)))
        var theme = host[].rt.app.theme()
        if theme.id != "":
            print("DESIGN: " + theme.id)
        print("THEME: " + (theme.id if theme.id != "" else "none") + " sheet=" + ("none" if host[].skin_provider == 0 else String(theme.gtk_css.byte_length()) + " bytes"))  # (what the host loaded, not what it was told)
        if theme.paint_native and host[].fonts:  # (a theme that sets the app's own fonts on native controls)
            print("FONT: Inter, JetBrains Mono (the app's own)")
        if external_call["gtk_widget_get_mapped", c_int](host[].window) != 0:  # laid out, so measurable
            for i in range(len(host[].rt.shown.nodes)):
                if host[].rt.shown.nodes[i].name != "":
                    var rect = List[Float32](length=4, fill=0)  # graphene_rect_t: x, y, width, height
                    var measured = host[].widgets[i]
                    if i == 0 and (host[].rt.shown.nodes[0].grows or host[].rt.shown.nodes[0].fills) and host[].page != 0:
                        # a screen that fills the window: its box is the page it fills, what the window shows (the web's
                        # root is the window high and a taller screen overflows it, scrolling the page; GTK's root is as
                        # tall as its content inside the page scroller: models 716 for the web's 640, D-551)
                        measured = host[].page
                    var ok = external_call["gtk_widget_compute_bounds", c_int](measured, host[].window, Int(rect.unsafe_ptr()))
                    if ok != 0:
                        print("BOX: " + host[].rt.shown.nodes[i].name + " " + one_decimal(rect[0]) + " " + one_decimal(rect[1])
                              + " " + one_decimal(rect[2]) + " " + one_decimal(rect[3]))
                    _ = len(rect)
                    report_buttons(host[], i, host[].rt.shown.nodes[i].name)
    if not alerts:  # each WebComponent's view, as the host saw it, and the widget's own line (the web's WIDGET:)
        var wv = webviews_at(host[].webviews)
        for ref slot in wv[].slots:
            var ready = slot.loaded and slot.mounts >= 1
            var state = " gone" if slot.gone else (" ready" if ready else " loading")
            print("WEBVIEW: " + slot.key() + state + " mounts=" + String(slot.mounts) + " csp=" + String(slot.csp)
                  + " refused=" + String(slot.refused) + " blocked=" + String(slot.blocked) + " h=" + String(slot.height)
                  + " crashes=" + String(slot.crashes))
            print("WIDGET: " + slot.key() + ": " + slot.describe)
    for i in range(len(host[].rt.shown.nodes)):
        if host[].rt.shown.nodes[i].kind == BOARD and not alerts:
            print("LAYOUT: " + ("list" if host[].board_list else "board"))
            for c in host[].rt.shown.nodes[i].children:
                ref ch = host[].rt.shown.nodes[c]
                if not host[].board_list:
                    print("BOARD: " + ch.name + " at " + String(ch.x) + "," + String(ch.y) + " " + String(ch.w) + "x" + String(ch.h))
            if not host[].board_list and getenv("MOJOUI_SHOT") != "":  # (only a shown window has a visible part)
                var seen = host[].in_view(i)
                var line = String("INVIEW: ")
                for k in range(len(seen)):
                    line += (", " if k > 0 else "") + seen[k]
                print(line)
    for i in range(len(host[].rt.shown.nodes)):
        ref n = host[].rt.shown.nodes[i]
        var w = host[].widgets[i]
        if (n.kind == ALERT) != alerts:
            continue
        if n.kind == PARAGRAPH:  # its words as the label shows them (markup parsed), then each run's (as the web reports them)
            var links = 0
            for r in runs_of(n):
                links += 1 if r.href != "" else 0
            var said = plain_words(c_str(external_call["gtk_label_get_text", Int](w)))
            print("PARAGRAPH: " + said + " (" + String(len(runs_of(n))) + " runs, " + String(links) + " links)")
            print("LABEL: " + said)  # (its words whole, then each run's when it has several, as the web reports them)
            if len(runs_of(n)) > 1:
                for r in runs_of(n):
                    print("LABEL: " + r.text)
        elif n.kind == TEXT:
            # (the app's words when the label shows them, its end spaces included, as the web's report reads its text:
            # D-549 drops them only from what's drawn; "row 1,000,001 · " read differently on the two hosts)
            var shown = plain_words(c_str(external_call["gtk_label_get_text", Int](w)))
            var said = n.text if shown == plain_words(label_words(host[].rt.shown.nodes, i)) else shown
            print("LABEL: " + said)
            var tone = tone_of(w)
            if tone != "":
                print("TONE: " + said + " = " + tone)
        elif n.kind == BUTTON:
            if n.style == TOOL or n.style == TOOL_ON or n.style == TOOL_INLINE or n.style == TOOL_INLINE_ON:
                print("BUTTON: " + c_str(external_call["gtk_label_get_text", Int](external_call["gtk_widget_get_last_child", Int](external_call["gtk_button_get_child", Int](w)))))
            elif n.hint != "" and (n.style == ICON_ONLY or n.style == ICON_ON):
                print("BUTTON: " + n.text)  # (only its icon shows; its own tooltip, when it has one, replaces the title there)
            elif n.hint != "":
                print("BUTTON: " + c_str(external_call["adw_button_content_get_label", Int](external_call["gtk_button_get_child", Int](w))))
            else:
                print("BUTTON: " + c_str(external_call["gtk_button_get_label", Int](w)))
            if n.tip != "":
                print("TIP: " + n.text + " = " + n.tip)
        elif n.kind == FIELD and n.style == FIELD_SECRET:  # (never its contents: how many characters, and whether GTK masks them)
            var masked = external_call["gtk_entry_get_visibility", c_int](w) == 0
            print("FIELD: (secret, " + String(c_str(external_call["gtk_editable_get_text", Int](w)).byte_length()) + " characters, "
                  + ("masked" if masked else "SHOWN") + ")")
        elif n.kind == FIELD:
            print("FIELD: " + c_str(external_call["gtk_editable_get_text", Int](w)))
        elif n.kind == TOGGLE:
            var on = external_call["gtk_check_button_get_active", c_int](w) != 0
            print(("CHECK: " if n.style == 1 else "TOGGLE: ") + c_str(external_call["gtk_check_button_get_label", Int](w)) + ("=on" if on else "=off"))
        elif n.kind == DROPDOWN:
            var model = external_call["gtk_drop_down_get_model", Int](w)
            var sel = external_call["gtk_drop_down_get_selected", c_uint](w)
            print("DROPDOWN: " + c_str(external_call["gtk_string_list_get_string", Int](model, sel)))
        elif n.kind == SLIDER:
            print("SLIDER: " + String(Int(external_call["gtk_range_get_value", Float64](w) + 0.5)))
        elif n.kind == PROGRESS:
            print("PROGRESS: " + String(Int(external_call["gtk_progress_bar_get_fraction", Float64](w) * 100.0 + 0.5)))
        elif n.kind == SEGMENTED or n.kind == TABS:
            print(("SEGMENTED: " if n.kind == SEGMENTED else "TABS: ") + seg_label(w, seg_active(w)))
        elif n.kind == RADIO:
            var b = external_call["gtk_widget_get_first_child", Int](w)
            while b != 0:
                if external_call["gtk_check_button_get_active", c_int](b) != 0:
                    print("RADIO: " + c_str(external_call["gtk_check_button_get_label", Int](b)))
                b = external_call["gtk_widget_get_next_sibling", Int](b)
        elif n.kind == TEXTAREA:
            print("TEXTAREA: " + escape_newlines(buffer_text(external_call["gtk_text_view_get_buffer", Int](w))))
        if n.kind == ALERT:
            var line = c_str(external_call["adw_alert_dialog_get_heading", Int](w)) + " | " + c_str(external_call["adw_alert_dialog_get_body", Int](w)) + " | "
            for j in range(len(n.options)):
                var id = String(j)
                line += (", " if j > 0 else "") + c_str(external_call["adw_alert_dialog_get_response_label", Int](w, id.as_c_string_span()))
            print("ALERT: " + line)
            if getenv("MOJOUI_SHOT") != "":
                print("ALERTSHOWN: " + ("yes" if external_call["gtk_widget_get_mapped", c_int](w) != 0 else "no"))
        elif n.kind == DIALOG:
            print("DIALOG: " + n.text)
            if getenv("MOJOUI_SHOT") != "":
                print("DIALOGSHOWN: " + ("yes" if external_call["gtk_widget_get_mapped", c_int](w) != 0 else "no"))
        elif n.kind == ROUTE:
            print("ROUTE: " + (n.text if n.text != "" else String("/")))
        elif n.kind == TABLE:
            var cols = max(n.value, 1)
            var rows = (len(n.children) - cols) // cols
            var picked = 0
            for k in range(min(rows, n.text.byte_length())):
                if String(n.text[byte=k]) == "1":
                    picked += 1
            print("TABLE: " + n.name + " " + String(rows) + " rows, " + String(cols) + " columns, " + String(picked) + " selected")
        elif n.kind == SCROLL and n.value == 1:
            var adj = external_call["gtk_scrolled_window_get_vadjustment", Int](w)
            var end = external_call["gtk_adjustment_get_upper", Float64](adj) - external_call["gtk_adjustment_get_page_size", Float64](adj)
            print("PINNED: " + (n.name if n.name != "" else String("?")) + (" at end" if end - external_call["gtk_adjustment_get_value", Float64](adj) <= 4.0 else " not at end"))
        elif n.kind == CLIPBOARD:
            if host[].clip_version > 0:
                print("CLIPBOARD: " + host[].clip_text.replace("\t", "\\t").replace("\n", "\\n"))
        elif n.kind == TOAST:
            print("TOAST: " + n.text + (" | " + n.options[0] if len(n.options) > 0 else ""))
        elif n.kind == POPOVER:
            print("POPOVER: " + n.hint)
            if getenv("MOJOUI_SHOT") != "":
                print("POPOVERSHOWN: " + ("yes" if external_call["gtk_widget_get_mapped", c_int](w) != 0 else "no"))
        elif n.kind == MENU:
            print("MENU: " + ("context" if n.style == 1 else n.text) + ": " + items_text(host[].rt.shown, i))
            report_menu_rows(host[], i)
            if n.style == 1 and getenv("MOJOUI_SHOT") != "":  # (a popover is its own surface: not in the window's screenshot)
                print("MENUSHOWN: " + ("yes" if external_call["gtk_widget_get_mapped", c_int](w) != 0 else "no"))
        elif n.kind == NAVBAR:
            var title = external_call["gtk_widget_get_last_child", Int](w)
            var has_back = external_call["gtk_widget_get_first_child", Int](w) != title
            print("NAV: " + c_str(external_call["gtk_label_get_text", Int](title)) + (" (back)" if has_back else ""))
        elif n.kind == DATE:
            print("DATE: " + calendar_date(w))
        elif n.kind == ICON:
            print("ICON: " + mojo_icon(c_str(external_call["gtk_image_get_icon_name", Int](w))))
        elif n.kind == GRID:
            var count = 0
            var c = external_call["gtk_widget_get_first_child", Int](w)
            while c != 0:
                count += 1
                c = external_call["gtk_widget_get_next_sibling", Int](c)
            print("GRID: " + String(n.value) + " columns, " + String(count) + " items")
        elif n.kind == LAZYLIST:
            var selection = external_call["gtk_list_view_get_model", Int](w)
            print("LIST: " + String(external_call["g_list_model_get_n_items", c_uint](selection)) + " rows")
            print("LISTBUILT: " + String(counter("mojoui-rows-built")))
            print("LISTBOUND: " + String(counter("mojoui-rows-bound")))
            var key = String("mojoui-row0")
            var app = external_call["g_application_get_default", Int]()
            var row0 = external_call["g_object_get_data", Int](app, key.as_c_string_span())
            if row0 != 0:  # only while row 0 is on screen (as on the web)
                print("LISTROW: " + c_str(row0))
        elif n.kind == CANVAS:
            for ref c in host[].canvases:
                if c.node == i and c.wpx > 0:
                    print("CANVAS: " + String(Int(external_call["gtk_widget_get_width", c_int](w))) + "x" + String(Int(external_call["gtk_widget_get_height", c_int](w)))
                          + " pt " + String(c.wpx) + "x" + String(c.hpx) + " px scale " + one_decimal(Float32(c.scale)) + " colours "
                          + String(colours(c.pixels)) + " draws " + String(c.draws) + " painted " + String(painted(c.pixels)))
            if n.tip != "":  # (a drawn view's words: its tooltip, which is also its accessible name)
                print("TIP: " + n.name + " = " + n.tip)
        elif n.kind == IMAGE:
            var paintable = external_call["gtk_picture_get_paintable", Int](w)
            print("IMAGE: " + String(external_call["gdk_texture_get_width", c_int](paintable)) + "x" + String(external_call["gdk_texture_get_height", c_int](paintable)))
            if n.msg != 0 and n.tip != "":  # (a tappable picture's words: what tapping it does, goal 71)
                print("TIP: " + n.name + " = " + n.tip)


def colours(pixels: List[UInt32]) -> Int:
    """How many different colours a sample of the pixels has (to tell a picture from a blank)."""
    var sample = List[UInt32]()
    var step = max(len(pixels) // 20000, 1)
    for i in range(0, len(pixels), step):
        sample.append(pixels[i])
    sort(sample)
    var n = 0
    for i in range(len(sample)):
        if i == 0 or sample[i] != sample[i - 1]:
            n += 1
    return n


def painted(pixels: List[UInt32]) -> Int:
    """The share (percent) of a sample of the pixels that differ clearly from the most common colour,
    the background: a blank canvas is ~0, a drawn map or chart tens of percent (goal 7's measure, D-70).
    Colour counts depend on the renderer's antialiasing; this doesn't."""
    var sample = List[UInt32]()
    var step = max(len(pixels) // 20000, 1)
    for i in range(0, len(pixels), step):
        sample.append(pixels[i])
    if len(sample) == 0:
        return 0
    var sorted_ = sample.copy()
    sort(sorted_)
    var background = sorted_[0]
    var best = 0
    var run_start = 0
    for i in range(1, len(sorted_) + 1):
        if i == len(sorted_) or sorted_[i] != sorted_[run_start]:
            if i - run_start > best:
                best = i - run_start
                background = sorted_[run_start]
            run_start = i
    var n = 0
    for px in sample:
        var d = 0
        for shift in [0, 8, 16]:
            d += abs(Int((px >> UInt32(shift)) & 0xFF) - Int((background >> UInt32(shift)) & 0xFF))
        if d > 30:
            n += 1
    return n * 100 // len(sample)


def save_png(window: Int, path: String):
    """Asks GTK to render the window (as drawn on screen) into a PNG file."""
    var by = perf_counter_ns() + 5_000_000_000  # wait until the window is on screen (up to 5 s: a loaded display)
    while external_call["gtk_widget_get_mapped", c_int](window) == 0 and perf_counter_ns() < by:
        pump()
    for _ in range(60):  # let layout and drawing settle (~300 ms of frames)
        settle()
        external_call["g_usleep", NoneType](c_uint(5000))
    # The window's paintable is its last drawn frame, and there is none while a redraw is queued (a widget's web view
    # sizing itself, full_page() letting the page grow, a dialog's first frame): so ask the frame clock for a paint and
    # take the picture straight after that frame is drawn, again until one is there (up to 10 s; never skipped).
    var paintable = external_call["gtk_widget_paintable_new", Int](window)
    var clock = external_call["gtk_widget_get_frame_clock", Int](window)
    var node = 0
    var tries = 0
    var give_up = perf_counter_ns() + 10_000_000_000
    while True:
        var w = external_call["gtk_widget_get_width", c_int](window)
        var h = external_call["gtk_widget_get_height", c_int](window)
        var snap = external_call["gtk_snapshot_new", Int]()
        external_call["gdk_paintable_snapshot", NoneType](paintable, snap, Float64(Int(w)), Float64(Int(h)))
        node = external_call["gtk_snapshot_free_to_node", Int](snap)
        tries += 1
        if node != 0 or perf_counter_ns() > give_up or clock == 0:
            break
        var before = external_call["gdk_frame_clock_get_frame_counter", Int64](clock)
        external_call["gtk_widget_queue_draw", NoneType](window)
        external_call["gdk_frame_clock_request_phase", NoneType](clock, c_int(1 << 4))  # GDK_FRAME_CLOCK_PHASE_PAINT
        var frame_by = perf_counter_ns() + 1_000_000_000
        while external_call["gdk_frame_clock_get_frame_counter", Int64](clock) == before and perf_counter_ns() < frame_by:
            pump()  # (never blocks: the deadline is read every turn)
            external_call["g_usleep", NoneType](c_uint(1000))
        pump()  # (the frame's after-paint: its render node is kept)
    if node == 0:
        print("SHOT: failed (no drawn frame in 10 s, " + String(tries) + " tries: the window never finished a paint)")
        return
    if tries > 1:
        print("SHOT: waited for a drawn frame (" + String(tries) + " tries)")
    var renderer = external_call["gtk_native_get_renderer", Int](window)
    var texture = external_call["gsk_renderer_render_texture", Int](renderer, node, 0)
    var p = path
    var ok = external_call["gdk_texture_save_to_png", c_int](texture, p.as_c_string_span())
    print("SHOT:", path if ok != 0 else "failed")


def on_activate[A: App](gapp: Int, host_addr: Int) abi("C"):
    var host = host_at[A](host_addr)
    if host[].window != 0:  # (activated again: a background app launched a second time hands over here; its window opens)
        on_tray_activate[A](host_addr)
        return
    startup_mark("activate")
    env_taken_back("GDK_DISABLE")  # (GDK read it when the display opened)
    host[].window = external_call["gtk_application_window_new", Int](gapp)
    var title = host[].rt.app.title()
    external_call["gtk_window_set_title", NoneType](host[].window, title.as_c_string_span())
    host[].install_fonts()
    startup_mark("fonts installed")
    host[].apply_design(host_addr)
    host[].shortcut_keys = external_call["gtk_event_controller_key_new", Int]()  # menu shortcuts, before anything else sees the key
    external_call["gtk_event_controller_set_propagation_phase", NoneType](host[].shortcut_keys, c_int(1))  # GTK_PHASE_CAPTURE
    connect_any(host[].shortcut_keys, "key-pressed", on_shortcut_pressed[A], host_addr)
    external_call["gtk_widget_add_controller", NoneType](host[].window, host[].shortcut_keys)
    host[].escape_keys = external_call["gtk_event_controller_key_new", Int]()  # Escape after every widget had its turn (a cell editor's cancel first)
    external_call["gtk_event_controller_set_propagation_phase", NoneType](host[].escape_keys, c_int(3))  # GTK_PHASE_BUBBLE
    connect_any(host[].escape_keys, "key-pressed", on_escape_pressed[A], host_addr)
    external_call["gtk_widget_add_controller", NoneType](host[].window, host[].escape_keys)
    var size = host[].rt.app.window_size()
    var forced = getenv("MOJOUI_WINDOW")  # tests: "1280x800" checks a smaller laptop screen
    if forced != "":
        var wh = split_at(forced, "x")
        size = (to_int(wh[0]), to_int(wh[1]))
    external_call["gtk_window_set_default_size", NoneType](host[].window, c_int(size[0]), c_int(size[1]))
    host[].window_w = size[0]
    host[].want_w = size[0]
    host[].want_h = size[1]
    startup_mark("window made")
    host[].rt.app.resize(size[0], size[1])  # (its real size follows once the window is laid out: App.resize again)
    var styles = external_call["adw_style_manager_get_default", Int]()
    host[].dark_told = 1 if external_call["adw_style_manager_get_dark", c_int](styles) != 0 else 0
    host[].rt.app.appearance(host[].dark_told == 1)  # (and again when the person switches)
    startup_mark("app told size and appearance")
    connect3(styles, "notify::dark", on_dark_changed[A], host_addr)
    host[].rt.shown = host[].rt.view()  # (its spacing tokens in the theme's points)
    startup_mark("first view")
    gpu2d_renderer(host[].rt.shown.nodes, A.GPU_2D)  # (before the window is realized: GTK picks its renderer then)
    for prop in ["notify::default-width", "notify::default-height", "notify::maximized", "notify::fullscreened"]:
        connect3(host[].window, prop, on_window_resized[A], host_addr)
    connect(host[].window, "realize", on_window_realize[A], host_addr)
    connect_any(host[].window, "close-request", on_close_request[A], host_addr)  # (App.closing before the window goes)
    if host[].rt.app.background():  # (App.background: a tray item opens the window again; the app outlives its window)
        host[].tray = TrayItem(host[].rt.app.title().lower().replace(" ", "-"), host[].rt.app.title(), "folder-saved-search")
        var on_tray = on_tray_activate[A]
        var on_quit = on_tray_quit[A]
        try:
            host[].tray.publish(Pointer(to=on_tray).unsafe_bitcast[Int]()[], Pointer(to=on_quit).unsafe_bitcast[Int]()[], host_addr)
        except e:
            print("mojoui: no tray item (" + String(e) + "): closing the window will end the app", flush=True)
    var link_path = getenv("MOJOUI_AGENT_SOCKET")  # an agent host may attach here (docs/agent.md: the agent link)
    if link_path != "":
        var lfd = listen_unix(link_path)
        if lfd < 0:
            print("mojoui: no agent link at " + link_path + " (a path under 108 bytes in a folder you can write)")
        else:
            _ = external_call["g_unix_fd_add", c_uint](c_int(lfd), c_uint(1), on_link_accept[A], host_addr)
            print("mojoui: agent link at " + link_path, flush=True)
    var rect_fn = host_rect_of[A]  # (mojoui.geometry.rect_of: the app may ask where a tagged view is)
    register_rects(Pointer(to=rect_fn).unsafe_bitcast[Int]()[], host_addr)
    var wake = wake_pipe()
    var wake_on = getenv("MOJOUI_JOB_WAKE") != "0"  # (0: frames alone pick finished jobs up, to compare)
    if host[].rt.app.jobs_message() != 0 and wake >= 0 and wake_on:  # (a background job ended: update() at once, App.jobs_message)
        _ = external_call["g_unix_fd_add_full", c_uint](c_int(G_PRIORITY_DEFAULT), c_int(wake), c_uint(1 | 8 | 16), on_jobs_woken[A], host_addr, Int(0))
    comptime if A.HTTP:
        var fx_fd = fx_wake_pipe()
        if fx_fd >= 0:  # (HTTP/SSE wake at idle priority so flooding streams yield to GTK redraws, D-323)
            _ = external_call["g_unix_fd_add_full", c_uint](c_int(G_PRIORITY_DEFAULT_IDLE), c_int(fx_fd), c_uint(1 | 8 | 16), on_fx_woken[A], host_addr, Int(0))
    if host[].rt.app.input_lines() != 0:  # (a driver steps the app through stdin: App.input_lines)
        _ = external_call["g_unix_fd_add", c_uint](c_int(0), c_uint(1 | 8 | 16), on_input_read[A], host_addr)  # G_IO_IN | ERR | HUP
    if getenv("MOJOUI_LIVE_REPORT") != "":  # (scripts/live.py: SIGUSR1 prints the widgets' state, as a test run's end does)
        _ = external_call["g_unix_signal_add", c_uint](c_int(10), on_live_report[A], host_addr)
    host[].show(host_addr)
    startup_mark("widgets built")
    host[].schedule_effects(host_addr)  # (what the starting state asked for)
    var steps = getenv("MOJOUI_TEST")
    var testing = is_set("MOJOUI_TEST")  # set, even to "": report the widgets' state
    var shot = getenv("MOJOUI_SHOT")
    if testing:
        # Test windows ignore the real keyboard and mouse: the checks drive the widgets
        # themselves, and someone working at the desktop mustn't type into them by accident.
        # On the checks' private display (scripts/headless.py) nobody types, so the keyboard focus is real
        # there: key steps check that the canvas or editor they press keys into really has it.
        if getenv("MOJOUI_PRIVATE_DISPLAY") != "1":
            external_call["gtk_widget_set_can_focus", NoneType](host[].window, c_int(0))
        external_call["gtk_widget_set_can_target", NoneType](host[].window, c_int(0))
        # A fixed size, so measurements don't depend on how the desktop tiles windows.
        external_call["gtk_window_set_resizable", NoneType](host[].window, c_int(0))
        var title = String("mojoui test window (closes by itself)")
        external_call["gtk_window_set_title", NoneType](host[].window, title.as_c_string_span())
    var shoots = shot != "" or getenv("MOJOUI_TEST").find("shot:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("framebench:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("render:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("gpushot:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("firstscreen:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("noteswitch:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("omnibar:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("tags:").or_else(-1) >= 0 or getenv("MOJOUI_TEST").find("tapbox:").or_else(-1) >= 0  # (tags: bounds exist only on a shown window, goal 84) (render:/gpushot:/the race's steps: a canvas draws only once shown, goal 79) (a picture mid-run, or frames to time (D-7425), need a shown window)
    if not testing or shoots:
        startup_mark("present")
        external_call["gtk_window_present", NoneType](host[].window)
        startup_mark("presented")
    if testing and shoots:
        # On X11 (the headless display) the first layout waits for the server's map event, which
        # isn't pending yet: block for it, up to 3 s, so steps and measurements see a laid-out window.
        var up_by = perf_counter_ns() + 3_000_000_000
        while external_call["gtk_widget_get_width", c_int](host[].window) == 0 and perf_counter_ns() < up_by:
            pump()
        settle()
    if testing:
        wait_webviews[A](host_addr)
        var each = getenv("MOJOUI_SHOTS_EACH")  # a picture after every step but the waits: <prefix>-NN.png
        for step in test_steps(steps):
            if host[].closed:
                break
            host[].step_no += 1
            if step != "":
                run_step[A](host_addr, step)
            if host[].closed:  # (the `quit` step: the window is gone, as after a person closed it)
                break
            settle()
            if shot != "":
                wait_frame(host[].window)
                var by = perf_counter_ns() + 1_000_000_000
                while host[].reveal_pending >= 0 and perf_counter_ns() < by:  # a scroll into view waits for layout
                    pump()
            var verb = split_at(String(step), ":")[0]
            if each != "" and String(step) != "" and verb != "wait" and verb != "pause" and verb != "gaps":
                wait_frame(host[].window)
                save_png(host[].window, each + "-" + two_digits(host[].step_no) + ".png")
        if shot != "" and len(host[].canvases) > 0:  # on screen: let canvases draw what they show now
            var deadline = perf_counter_ns() + 5_000_000_000
            while not host[].canvases_drawn() and perf_counter_ns() < deadline:
                pump()
            settle()
        if not host[].closed:
            report[A](host_addr)
    if shot != "" and not host[].closed:
        host[].full_page()
        save_png(host[].window, shot)
    if testing or shot != "":
        external_call["g_application_quit", NoneType](gapp)


def gdk_skip_vulkan(declared: Bool):
    """(D-7948) An app that declares App.GPU_2D gets GTK's GL renderer (gpu2d_renderer); GDK is then told not to start
    Vulkan at all (GDK_DISABLE=vulkan, unless GDK_DISABLE, GSK_RENDERER or MOJOUI_GPU2D=0 is set): its first dmabuf
    texture otherwise probes the formats through a Vulkan device too, 194 ms of a 510 ms cold start (measured on the
    hidden test screen, GTK 4.24, RTX 3090). GDK reads it when the display opens, so this runs before the application
    starts. Nothing of ours uses Vulkan: frames go as dmabufs (EGL-exported) or GL textures."""
    if not declared or getenv("GDK_DISABLE") != "" or getenv("GSK_RENDERER") != "" or getenv("MOJOUI_GPU2D") == "0":
        return
    _ = os_setenv("GDK_DISABLE", "vulkan", True)  # (set but empty counts as unset)
    _ = os_setenv("MOJOUI_SET_GDK_DISABLE", "1", True)  # (ours: taken back once GDK has read it, review 2: launched programs
    # don't inherit it: env_taken_back)


def env_taken_back(name: String):
    """(review 2, D-7954) A variable the host set for GTK (GDK_DISABLE, GSK_RENDERER) unset once GTK has read it, so
    programs the app launches (xdg-open, a browser) start with the person's own environment."""
    if getenv("MOJOUI_SET_" + name) == "1":
        var n = name
        _ = external_call["unsetenv", c_int](n.as_c_string_span())
        var mark = String("MOJOUI_SET_") + name
        _ = external_call["unsetenv", c_int](mark.as_c_string_span())


def gpu2d_renderer(nodes: List[Node], declared: Bool):
    """An app that declares App.GPU_2D, or whose first screen has a Canvas(…).gpu(), gets GTK's GL renderer
    (GSK_RENDERER=gl, unless set, or MOJOUI_GPU2D=0): it samples the GPU 2D renderer's GL textures as they are, where
    GTK's Vulkan renderer copies each one through the CPU on NVIDIA (D-737; ~30 ms a frame at 1699×1384, measured for
    goal 75). GTK picks a window's renderer when it is realized and keeps it, so this is decided here, at start (D-7562).
    Apps with neither keep GTK's default renderer and an untouched environment (D-752)."""
    if getenv("GSK_RENDERER") != "" or getenv("MOJOUI_GPU2D") == "0":
        return
    if declared:
        var k = String("GSK_RENDERER")
        var v = String("gl")
        _ = external_call["setenv", c_int](k.as_c_string_span(), v.as_c_string_span(), c_int(0))
        _ = os_setenv("MOJOUI_SET_GSK_RENDERER", "1", True)
        return
    for ref n in nodes:
        if n.kind == CANVAS and n.hint == "gpu":
            var k = String("GSK_RENDERER")
            var v = String("gl")
            _ = external_call["setenv", c_int](k.as_c_string_span(), v.as_c_string_span(), c_int(0))
            _ = os_setenv("MOJOUI_SET_GSK_RENDERER", "1", True)
            return


# ---------- graphics offload (goal 75, D-7570): a .gpu() canvas's frames go to the compositor as a subsurface ----------


def hex_rgb(v: UInt32) -> String:
    """#rrggbb of one of our colours (0xAABBGGRR); "none" for 0."""
    if v == 0:
        return "none"
    comptime digits = "0123456789abcdef"
    var out = String("#")
    for sh in [0, 8, 16]:
        var b = Int((v >> UInt32(sh)) & 0xFF)
        out += String(digits[byte=b >> 4]) + String(digits[byte=b & 15])
    return out


def scene_background(sc: Scene) -> UInt32:
    """The colour a scene fills its canvas with (its first opaque OP_FILL), 0 when it has none: what the snap box's strip
    shows (D-7577)."""
    for op in range(len(sc.kinds)):
        if Int(sc.kinds[op]) == OP_FILL and (sc.colors[op] >> 24) == 0xFF:
            return sc.colors[op]
    return 0


def offload_unavailable() -> String:
    """'' when a .gpu() canvas's picture can be offloaded (GTK hands it to the compositor as a Wayland subsurface, so GTK
    neither composites it nor waits on its fence), else why not: MOJOUI_OFFLOAD=0, not Wayland (X11, Xvfb: the canvas
    shows as before), GTK older than 4.14."""
    if getenv("MOJOUI_OFFLOAD") == "0":
        return "turned off (MOJOUI_OFFLOAD=0)"
    if Int(external_call["gtk_get_major_version", c_uint]()) != 4 or Int(external_call["gtk_get_minor_version", c_uint]()) < 14:
        return "GTK older than 4.14 has no graphics offload"
    var display = external_call["gdk_display_get_default", Int]()
    if display == 0:
        return "no display"
    var name = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](display)))
    if name.find("Wayland").or_else(-1) < 0:
        return "not a Wayland display (" + name + ")"
    return ""


def snap_step(scale: Float64) -> Int:
    """The smallest whole number of logical pixels that is also a whole number of device pixels at this scale (1 at
    1× and 2×, 2 at 1.5×, 5 at 1.6×, 4 at 1.25×; 1 when there is none under 120, the fractional-scale protocol's unit)."""
    for q in range(1, 121):
        var d = Float64(q) * scale
        if abs(d - Float64(Int(d + 0.5))) < 1e-4:
            return q
    return 1


def snap_rect(widget: Int, width: Int, height: Int) -> List[Int]:
    """Where a child of `widget` (width × height) lands on whole logical and device pixels of its window's surface:
    [dx, dy, w, h] inside it (GTK offloads a texture only at such a rectangle, D-7570); [0, 0, width, height] when the
    widget isn't in a window yet."""
    var native = external_call["gtk_widget_get_native", Int](widget)
    if native == 0:
        return [0, 0, width, height]
    var surface = external_call["gtk_native_get_surface", Int](native)
    if surface == 0:
        return [0, 0, width, height]
    var pin = List[Float32](length=2, fill=0)
    var pout = List[Float32](length=2, fill=0)
    if external_call["gtk_widget_compute_point", c_int](widget, native, Int(pin.unsafe_ptr()), Int(pout.unsafe_ptr())) == 0:
        return [0, 0, width, height]
    var st = List[Float64](length=2, fill=0)
    external_call["gtk_native_get_surface_transform", NoneType](native, Int(st.unsafe_ptr()), Int(st.unsafe_ptr()) + 8)
    var x = Float64(pout[0]) + st[0]
    var y = Float64(pout[1]) + st[1]
    _ = len(pin)
    var q = Float64(snap_step(external_call["gdk_surface_get_scale", Float64](surface)))
    var x0 = ceil(x / q - 1e-4) * q
    var y0 = ceil(y / q - 1e-4) * q
    var x1 = floor((x + Float64(width)) / q + 1e-4) * q
    var y1 = floor((y + Float64(height)) / q + 1e-4) * q
    if x1 <= x0 or y1 <= y0:
        return [0, 0, width, height]
    return [Int(x0 - x + 0.5), Int(y0 - y + 0.5), Int(x1 - x0 + 0.5), Int(y1 - y0 + 0.5)]


def on_snap_measure(widget: Int, orientation: c_int, for_size: c_int, minimum: Int, natural: Int, min_base: Int, nat_base: Int) abi("C"):
    """The snapping box asks for no size (as the scrolled window around a canvas: its size comes from the layout)."""
    Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=minimum)[] = 0
    Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=natural)[] = 0
    if min_base != 0:
        Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=min_base)[] = -1
    if nat_base != 0:
        Pointer[c_int, MutUntrackedOrigin](unsafe_from_address=nat_base)[] = -1


def on_snap_allocate(widget: Int, width: c_int, height: c_int, baseline: c_int) abi("C"):
    """The snapping box places its child (the GtkGraphicsOffload) on whole logical and device pixels inside itself:
    at most snap_step − 1 logical pixels in from each edge (D-7570; up to 4 at 1.6×, D-7577); its whole size while the
    canvas's frames can't be offloaded (stepped aside, D-7577)."""
    var child = external_call["gtk_widget_get_first_child", Int](widget)
    if child == 0:
        return
    var key = String("mojoui-aside")
    var aside = external_call["g_object_get_data", Int](widget, key.as_c_string_span()) != 0  # (D-7577: no snapping)
    var r = [0, 0, Int(width), Int(height)] if aside else snap_rect(widget, Int(width), Int(height))
    var pt = List[Float32](length=2, fill=0)
    pt[0] = Float32(r[0])
    pt[1] = Float32(r[1])
    var xf = external_call["gsk_transform_translate", Int](0, Int(pt.unsafe_ptr())) if r[0] != 0 or r[1] != 0 else 0
    _ = len(pt)
    external_call["gtk_widget_allocate", NoneType](child, c_int(r[2]), c_int(r[3]), c_int(-1), xf)


def offload_texture(offload: Int, child: Int) -> Int:
    """The texture GTK's own subsurface for a GtkGraphicsOffload shows now (0: none, i.e. GTK composites the picture
    itself), or -1 when it can't be read. GTK has no public getter, so this reads GTK 4.14–4.24's own state: the widget's
    subsurface (GtkGraphicsOffload {GtkWidget; child; subsurface}: checked by the child pointer and the subsurface's type
    name) and the texture its class's get_texture returns (GdkSubsurfaceClass {GObjectClass; attach; detach; get_texture})."""
    if offload == 0 or Int(external_call["gtk_get_minor_version", c_uint]()) > 24:
        return -1
    if Pointer[Int, MutUntrackedOrigin](unsafe_from_address=offload + 32)[] != child:
        return -1
    var sub = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=offload + 40)[]
    if sub == 0:
        return 0
    var name = String(unsafe_from_utf8_ptr=Pointer[c_char, MutUntrackedOrigin](unsafe_from_address=external_call["g_type_name_from_instance", Int](sub)))
    if name != "GdkWaylandSubsurface":
        return -1
    var klass = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=sub)[]
    var get_texture = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=klass + 136 + 16)[]
    if get_texture == 0:
        return -1
    return fcall[Int](get_texture, sub)


def on_gl_texture_released(flag: Int) abi("C"):
    """GTK let go of a GdkGLTexture: its ring slot may be drawn into again (mojoui/present.mojo)."""
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=flag)[] = 0


def probe_gpu_canvases[A: App](pres: Int) -> Int:
    """Before the app starts (its GPU objects pick their device): can GPU canvas pictures go to the screen on the GPU?
    Needs a GDK GL context whose GPU CUDA can reach. Returns the GL context (0: no; the Presenter says why). When yes,
    GTK's GL renderer is asked for (its Vulkan renderer copies GL textures through the CPU on NVIDIA, D-737) and the
    app's GPU work goes to the display's GPU (MOJOUI_GPU_DEVICE), unless either was set already."""
    var pr = Pointer[Presenter, MutUntrackedOrigin](unsafe_from_address=pres)
    comptime if not GPU_BUILD:
        pr[].why = "no GPU in this build"
        return 0
    if not gpu_canvas_gate(A.GPU_CANVAS, pr[]):  # (apps without a GPU canvas: no probe, no renderer or env change)
        return 0
    if external_call["gtk_init_check", c_int]() == 0:
        pr[].why = "no display"
        return 0
    var display = external_call["gdk_display_get_default", Int]()
    var err = List[Int](length=1, fill=0)
    var ctx = external_call["gdk_display_create_gl_context", Int](display, Int(err.unsafe_ptr())) if display != 0 else 0
    if ctx == 0 or external_call["gdk_gl_context_realize", c_int](ctx, Int(err.unsafe_ptr())) == 0:
        var msg = c_str(Pointer[Int, MutUntrackedOrigin](unsafe_from_address=err[0] + 8)[]) if err[0] != 0 else String("")
        pr[].why = "no GL on this display" + (" (" + msg + ")" if msg != "" else String(""))
        if ctx != 0:
            external_call["g_object_unref", NoneType](ctx)
        _ = len(err)
        return 0
    _ = len(err)
    external_call["gdk_gl_context_make_current", NoneType](ctx)
    var ok = pr[].start()
    external_call["gdk_gl_context_clear_current", NoneType]()
    if not ok:
        external_call["g_object_unref", NoneType](ctx)
        return 0
    var k1 = String("GSK_RENDERER")
    var v1 = String("gl")
    _ = external_call["setenv", c_int](k1.as_c_string_span(), v1.as_c_string_span(), c_int(0))
    var k2 = String("MOJOUI_GPU_DEVICE")
    var v2 = String(pr[].device)
    _ = external_call["setenv", c_int](k2.as_c_string_span(), v2.as_c_string_span(), c_int(0))
    return ctx


def on_close_request[A: App](window: Int, host_addr: Int) abi("C") -> c_int:
    """The window is asked to close (its close button, Ctrl+W, the window manager, the `quit` step): App.closing finishes
    what must be kept, then the window closes (FALSE: nothing stops it)."""
    var host = host_at[A](host_addr)
    if host[].rt.app.background():
        if host[].tray.registered():  # (the window only hides: the app keeps running, a panel's tray item opens it again)
            external_call["gtk_widget_set_visible", NoneType](window, c_int(0))
            if not host[].hidden:
                external_call["g_application_hold", NoneType](external_call["g_application_get_default", Int]())
            host[].hidden = True
            host[].rt.app.window_shown(False)
            return 1  # TRUE: GTK doesn't destroy it
        print("mojoui: no tray to come back from (no StatusNotifierWatcher took the item): closing ends the app", flush=True)
    if not host[].rt.closed and not host[].rt.app.may_close():  # (something would be lost: the app says what)
        var d = host[].rt.refresh()
        host[].apply(d, host_addr)
        print("WINDOW: kept open", flush=True)
        return 1  # TRUE: GTK doesn't destroy it
    host[].rt.closing()  # (what must not be lost first; its pictures after)
    if host[].rt.app.draws_after_closing():
        host[].keep_views(host_addr)
    host[].closed = True
    return 0


def on_tray_activate[A: App](host_addr: Int) abi("C"):
    """The tray item was clicked (mojoui.tray's Activate): the window opens again, as it was."""
    var host = host_at[A](host_addr)
    if host[].closed:
        return
    var was_hidden = host[].hidden
    host[].hidden = False
    external_call["gtk_window_present", NoneType](host[].window)
    if was_hidden:
        external_call["g_application_release", NoneType](external_call["g_application_get_default", Int]())
        host[].rt.app.window_shown(True)
    print("WINDOW: open", flush=True)


def on_tray_quit[A: App](host_addr: Int) abi("C"):
    """The tray menu's Quit: the app ends as if its last window closed (App.closing, then the process exits), with the
    window open or hidden."""
    var host = host_at[A](host_addr)
    print("WINDOW: quit from the tray", flush=True)
    if not host[].closed:
        host[].rt.closing()
        host[].closed = True
    external_call["g_application_quit", NoneType](external_call["g_application_get_default", Int]())


def on_app_shutdown[A: App](gapp: Int, host_addr: Int) abi("C"):
    """The app is closing: App.closing if the window didn't already tell it (a quit with the window open: Ctrl+Q, the end
    of a test run); then release the GPU canvases' CUDA and GL objects in their GL context, then the context
    (review item 4)."""
    var host = host_at[A](host_addr)
    host[].rt.closing()
    if host[].g2d != 0 and host[].g2d_ctx != 0:  # (the GPU 2D renderer's GL objects, in their context, then the context)
        external_call["gdk_gl_context_make_current", NoneType](host[].g2d_ctx)
        host[].gpu2d()[].gl.close()
        external_call["gdk_gl_context_clear_current", NoneType]()
        external_call["g_object_unref", NoneType](host[].g2d_ctx)
        host[].g2d_ctx = 0
        host[].g2d_state = -1
    if host[].pres == 0 or host[].gl_ctx == 0:
        return
    external_call["gdk_gl_context_make_current", NoneType](host[].gl_ctx)
    host[].presenter()[].close()
    external_call["gdk_gl_context_clear_current", NoneType]()
    external_call["g_object_unref", NoneType](host[].gl_ctx)
    host[].gl_ctx = 0


def on_exit_stats[A: App]() abi("C"):
    """MOJOUI_PRESENT_STATS=1: how this run's GPU canvas pictures reached the screen (scripts/present_smoke.py)."""
    var key = String("mojoui-host")
    var app = external_call["g_application_get_default", Int]()
    if app == 0:
        return
    var addr = external_call["g_object_get_data", Int](app, key.as_c_string_span())
    if addr == 0:
        return
    var host = host_at[A](addr)
    var shown = host[].gpu_blended + host[].gpu_copied
    var mean = Float64(host[].present_ns) / Float64(max(shown, 1)) / 1e6
    var copy_mean = 0.0
    var paint_mean = 0.0
    if host[].pres != 0:
        copy_mean = Float64(host[].presenter()[].copy_ns) / Float64(max(host[].presenter()[].copies, 1)) / 1e6
        paint_mean = Float64(host[].presenter()[].paint_ns) / Float64(max(host[].presenter()[].painted, 1)) / 1e6
    print("mojoui: present stats: gpu_blended " + String(host[].gpu_blended) + ", gpu_copied " + String(host[].gpu_copied)
          + ", cpu_copied " + String(host[].cpu_copied) + ", hand-over ms " + String(mean) + ", gpu copy ms " + String(copy_mean)
          + ", blend ms " + String(paint_mean) + ", gpu device '" + getenv("MOJOUI_GPU_DEVICE") + "', why '"
          + (host[].presenter()[].why if host[].pres != 0 else String("")) + "', renderer " + getenv("GSK_RENDERER"), flush=True)


def run[A: App]() -> Int:
    """Opens the app in a native GTK window and runs until it's closed."""
    var command = A.command_line(arguments())  # (goal 102: `pnote --mcp`, `pnote do …`: no display, no window)
    if command >= 0:
        exit_with(command)  # (the entry points drop run's result; a command's exit code is its answer to a script)
        return command
    # One instance (App.one_instance, D-1706): register on the session bus first; if the app is already running, hand
    # over (activate opens its window) and exit before anything is built: no App, no shared data, no GPU probe.
    var id = String("dev.mojoui.App")
    var flags = G_APPLICATION_NON_UNIQUE
    var name = A.one_instance()
    if name != "":
        id = "dev.mojoui.bg."
        for c in name.lower().codepoint_slices():
            if (c >= "a" and c <= "z") or (c >= "0" and c <= "9"):
                id += c
        flags = 0
    gdk_skip_vulkan(A.GPU_2D)
    var gapp = external_call["adw_application_new", Int](id.as_c_string_span(), c_int(flags))
    if flags == 0:
        var err = List[Int](length=1, fill=0)
        if Int(external_call["g_application_register", c_int](gapp, 0, Int(err.unsafe_ptr()))) == 0:
            print("mojoui: can't register as the one " + name + " (no session bus?): running on its own", flush=True)
            external_call["g_object_unref", NoneType](gapp)
            id = "dev.mojoui.App"
            gapp = external_call["adw_application_new", Int](id.as_c_string_span(), c_int(G_APPLICATION_NON_UNIQUE))
        elif Int(external_call["g_application_get_is_remote", c_int](gapp)) != 0:
            print("mojoui: " + name + " is already running: opening its window", flush=True)
            return Int(external_call["g_application_run", c_int](gapp, c_int(0), 0))  # (sends activate to the running one)
        _ = len(err)
    startup_mark("application")
    var host = alloc(Layout[GtkHost[A]].single()).unsafe_leak()  # lives as long as the app
    var pres = alloc(Layout[Presenter].single()).unsafe_leak()  # (the GPU canvases' textures: a fixed address too)
    pres.unsafe_write(Presenter())
    ensure_shared()
    var gl_ctx = probe_gpu_canvases[A](Int(pres))  # (before the app makes its GPU objects: they pick the display's GPU)
    startup_mark("gpu probe")
    A.init_shared()
    _ = wake_pipe()  # (before the app exists: the jobs it starts in __init__ wake the UI too; App.jobs_message)
    comptime if A.HTTP:
        _ = fx_wake_pipe()  # (before Runtime.__init__: requests started from the initial state capture the FX wake fd too)
    var app = A()
    startup_mark("app made")
    host.unsafe_write(GtkHost[A](app^))
    startup_mark("host made")
    host[].pres = Int(pres)
    host[].gl_ctx = gl_ctx
    host[].rt.marks = hang_watch()
    if host[].rt.marks != 0:
        set_app_data("mojoui-marks", host[].rt.marks)
        external_call["g_main_context_set_poll_func", NoneType](Int(0), on_loop_poll)
    if getenv("MOJOUI_PRESENT_STATS") == "1":
        var key = String("mojoui-host")
        external_call["g_object_set_data", NoneType](gapp, key.as_c_string_span(), Int(host))
        _ = external_call["atexit", c_int](on_exit_stats[A])
    connect(gapp, "activate", on_activate[A], Int(host))
    connect(gapp, "shutdown", on_app_shutdown[A], Int(host))
    return Int(external_call["g_application_run", c_int](gapp, c_int(0), 0))
