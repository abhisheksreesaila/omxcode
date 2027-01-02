# Mac host: draws a mojoui View with real AppKit controls.
#
# Events: every control's tag packs the host's address and the node index
# ((host << 16) | node), and its target is one MojoTarget object whose methods
# (tap:, submit:, toggle:, select:, slide:, controlTextDidChange:) are Mojo
# functions. AppKit doesn't send actions when we set values ourselves, so there's
# no echo to guard against (unlike GTK).

from std.ffi import c_int, external_call
from std.memory import Pointer
from std.memory.alloc import alloc, Layout
from std.collections import Set

from mojoui.pastefile import paste_png_path, written_paste
from mojoui.browser import open_url as browser_open_url
from mojoui.graphemes import typed_text
from mojoui.view import FIELD_SECRET, IME_COMMIT, IME_PREEDIT, PASTE, HOVER
from mojoui.view import PASTE_FILE
from mojoui import libc
from mojoui.systemask import SystemAsk, ASK_PICK, ASK_SAVE, ASK_PRINT, ASK_SHARE, ASK_FULLSCREEN, ASK_LOCATE, ASK_OPEN_URL, ASK_COPY, ASK_NOTIFY, ASK_UNNOTIFY, maps_link
from mojoui.shared import put_shared, get_shared, ensure_shared, arguments, exit_with

comptime SLOT_MAC_FONTS = 250  # (D-10717) mojoui.shared slot: look_font's fonts made so far, an NSMutableDictionary (0: none yet)
comptime SLOT_MAC_IME = 238  # (D-7979) mojoui.shared slot: 1 when the canvas class is an NSTextInputClient (bridge/mac_ime.m)
from mojoui.view import (
    TEXT, BUTTON, VSTACK, HSTACK, SPACER, FIELD, TOGGLE, DROPDOWN, SLIDER, PROGRESS, DIVIDER, SCROLL, IMAGE,
    SEGMENTED, RADIO, TEXTAREA, ALERT, TABS, NAVBAR, DATE, ICON, GRID, LAZYLIST, CANVAS, BOARD, OVERLAY,
    MENUBAR, MENU, ITEM, DIALOG, TOAST, POPOVER, CLIPBOARD, TABLE, ROUTE, DRAG, DROP, EMBED, WEBCOMP, PARAGRAPH, PAN, ZOOM, TAP, PRESS, RELEASE, DOUBLE, SECONDARY, KEY, WHEEL,
    START, CENTER, END, STRETCH, BETWEEN, Node, View, NO_MSG,
    TITLE, HEADLINE, CAPTION, PROMINENT, DESTRUCTIVE, SUBTLE, ICON_ONLY, ICON_ON, TOOL, TOOL_ON, TOOL_INLINE, TOOL_INLINE_ON, TOKEN, TOKEN_LIT,
    TONE_WARN, TONE_GOOD, TONE_STRONG, TONE_ACCENT, CARD, CARD_WARN, CARD_GOOD,
)
from mojoui.menus import CHECKED, DISABLED, DANGER
from mojoui.view import DIVIDER_VERTICAL, BUTTON_DISABLED
from mojoui.theme import BUTTON_ICON, Palette, Theme, mix
from mojoui.theme import Look, build_surface_index
from mojoui.look import text_only
from mojoui.linebreak import css_breaks, label_words, plain_words, WJ
from mojoui.paragraph import Run, runs_of, link_href
from mojoui.embed import is_web_url
from mojoui.icons_data import lucide_svg
from mojoui.a11y import explicit_name
from mojoui.diff import Diff, Patch, SET_TEXT, SET_VALUE, SET_IMAGE, SET_PLACE, SET_SIZE
from mojoui.png import encode_png
from mojoui.app import App, Event, Runtime, budget_from_env, PanPoint
from mojoui.clock import now_ns
from std.math import sin
from mojoui.canvas import Surface, MAC_GPU
from mojoui.gpu2d import fill_batches, execute_cpu
from mojoui.gpu2d_metal import MetalCanvas2D, metal_device_name, read_iosurface
from mojoui.gpu2d_backend import set_backend_name
from mojoui.hosts.apple_canvas import CGPoint, CGRect, cfunc, cg_image, io_surface, AppleCanvas, MISSES  # (RTLD_DEFAULT from objc: both sides imported it, the merge of goals 79 and 81)
from mojoui.hosts.hangwatch import hang_watch, loop_wakes, loop_waits
from mojoui.wake import fx_clear_pending
from mojoui.hosts.mac_report import MacReport, MAX_SHOTS, pts
from mojoui.hosts.appkit_webview import (
    MacWebViews, mac_at, start as webviews_start, new_view as webview_new, send as webview_send, drop as webview_drop,
    show_instead as webview_instead, report_lines as webview_report, probe as webview_probe, kill as webview_kill,
    type_text as webview_type, click as webview_click, step_busy as webview_busy, pages_ready as webviews_ready,
    shoot as webview_shoot, arm_inbox as webview_arm,
)
from mojoui.hosts.gtk_webview import Inbound, IN_EVENT, IN_REPLY, theme_message
from mojoui.webcomponent import is_widget_tag
from mojoui.json import json_string
from mojoui.actions import post_action, action_reply
from mojoui.macactivity import InputActivity
from mojoui.hosts.framewatch import FrameWatch
from mojoui.hosts.objc import (
    cls, sel, msg, new, ns_string, ns_data, ns_array, ns_number, ns_date, date_text, sf_symbol, from_ns, constrain, prefer,
    new_class, add_method, add_protocol, register_class, pool_push, fn_address, RTLD_DEFAULT, common_modes_constant, layer_fade,
)

comptime NODE_BITS = 16
comptime NO_NODE = 1 << NODE_BITS  # (node_of: a tag whose node went; never a node: a screen has fewer)
comptime HOLD_SIZE = Float32(990)  # the window keeps its size over its content's pulls (hugs 740-751, resistance 760; under a table column's 999 and required minimums)
comptime PROF_POLL = 0  # (MOJOUI_PROFILE: the watch step's per-turn phases) the runtime's poll: update, view, diff
comptime PROF_SHOW = 1  # a whole rebuild (show)
comptime PROF_BUILD = 2  # its views made (build)
comptime PROF_FIT = 3  # its fit_tables and fit_wraps (each lays the content out)
comptime PROF_PATCH = 4  # patches applied
comptime PROF_REBUILDS = 5  # how many rebuilds
comptime PROF_PATCHES = 6  # how many patches
comptime PROF_PARTIALS = 7  # how many of the rebuilds were partial (update_part: only the new views built)
comptime PROF_N = 8
comptime HOLD_LIVE = Float32(490)  # while the person drags an edge: under AppKit's drag (510), so the drag moves it
comptime LINGER_NS = 250_000_000  # (D-8060) how long the frame clock keeps ticking with nothing to draw: the next event of a gesture meets a running one
comptime MASK_SHIFT = 1 << 17  # NSEventModifierFlags
comptime MASK_OPTION = 1 << 19
comptime MASK_COMMAND = 1 << 20


def tag_for(host_addr: Int, node: Int) -> Int:
    return (host_addr << NODE_BITS) | node


def ns_color(c: UInt32) -> Int:
    """An NSColor from a palette colour (R in the low byte)."""
    return msg(cls("NSColor"), "colorWithSRGBRed:green:blue:alpha:", Float64(Int(c & 255)) / 255.0, Float64(Int((c >> 8) & 255)) / 255.0,
               Float64(Int((c >> 16) & 255)) / 255.0, Float64(1))


def ns_rgba(c: UInt32) -> Int:
    """An NSColor with the colour's own alpha (a look's glass: white at 62 %)."""
    return msg(cls("NSColor"), "colorWithSRGBRed:green:blue:alpha:", Float64(Int(c & 255)) / 255.0, Float64(Int((c >> 8) & 255)) / 255.0,
               Float64(Int((c >> 16) & 255)) / 255.0, Float64(Int((c >> 24) & 255)) / 255.0)


# What AppKit leaves between a button's image and its title on its own (read from run 40423006656's pictures: about 2 pt
# where the web's role gap is 7), so a role's gap is opened by the difference (D-561)
comptime APPKIT_IMAGE_GAP = 2.0
comptime ICON_GAP_MARK = "\u200a"  # a hair space: the room before a role button's words, kerned to its gap


comptime QUIET_KEY = "mojoQuietLabel"  # (an associated object's key, a selector's stable address: set while a label's
# words change without changing its size, MojoLabel then skips the intrinsic-size invalidation, D-7582)


def born_quiet(w: Int):
    """A new label becomes a MojoLabel (the subclass adds no storage, only the three gated methods). Only at birth: a
    stack observes its views' "hidden", and AppKit files an observer under the view's class, so a label whose class
    changed later could not be taken out of its stack again (NSRangeException: the app aborted when a model's state
    changed beside a label that had changed its words, 2027-01-01)."""
    if cls("MojoLabel") != 0 and cfunc("object_getClass", w) == cls("NSTextField"):
        _ = cfunc("object_setClass", w, cls("MojoLabel"))


def quiet_label(w: Int) -> Bool:
    """Label w can take words without invalidating its size: it's a MojoLabel (born_quiet). False for any other class
    (its own setter is used)."""
    var c = cls("MojoLabel")
    return c != 0 and cfunc("object_getClass", w) == c


def on_label_invalidate(view: Int, cmd: Int) abi("C"):
    """MojoLabel's invalidateIntrinsicContentSize: NSTextField's own, unless its words are changing in place."""
    if cfunc("objc_getAssociatedObject", view, sel(QUIET_KEY)) != 0:
        return
    var parent = List[Int](length=2, fill=0)  # struct objc_super { receiver, super_class }
    parent[0] = view
    parent[1] = cls("NSTextField")
    cfunc[NoneType]("objc_msgSendSuper", Int(parent.unsafe_ptr()), cmd)
    _ = len(parent)


def on_label_invalidate_cell(view: Int, cmd: Int, cell: Int) abi("C"):
    """MojoLabel's invalidateIntrinsicContentSizeForCell: (NSControl calls it when its cell's value changes): the
    same rule."""
    if cfunc("objc_getAssociatedObject", view, sel(QUIET_KEY)) != 0:
        return
    var parent = List[Int](length=2, fill=0)
    parent[0] = view
    parent[1] = cls("NSTextField")
    cfunc[NoneType]("objc_msgSendSuper", Int(parent.unsafe_ptr()), cmd, cell)
    _ = len(parent)


def on_label_needs_layout(view: Int, cmd: Int, flag: Int8) abi("C"):
    """MojoLabel's setNeedsLayout: (NSTextField's setter asks for its own layout too; with its size unchanged that
    layout changes nothing): the same rule."""
    if flag != 0 and cfunc("objc_getAssociatedObject", view, sel(QUIET_KEY)) != 0:
        return
    var parent = List[Int](length=2, fill=0)
    parent[0] = view
    parent[1] = cls("NSTextField")
    cfunc[NoneType]("objc_msgSendSuper", Int(parent.unsafe_ptr()), cmd, flag)
    _ = len(parent)


def same_room(w: Int, had: Int, words: Int) -> Bool:
    """Label w's new attributed words need exactly the room its old ones had (D-7582): the same one-line size in whole
    points, and, for a label that wraps, both fit its frame's width on one line (so neither wraps)."""
    var a = msg[CGPoint](had, "size")  # (an NSSize: width, height)
    var b = msg[CGPoint](words, "size")
    if up(a.x) != up(b.x) or up(a.y) != up(b.y):
        return False
    var cell = msg(w, "cell")
    if cell != 0 and (msg(cell, "wraps") & 0xFF) != 0:
        var room = msg[CGRect](w, "frame").width - 4  # (the cell's own inset, 2 pt a side)
        return b.x <= room and a.x <= room
    return True


def up(v: Float64) -> Int:
    """v rounded up to a whole point."""
    var i = Int(v)
    return i + 1 if Float64(i) < v else i


def cut_with_ellipsis(w: Int):
    """Label w on one line, cut at its end with "…" where it doesn't fit (the web's text-overflow: ellipsis). The cell's
    mode alone isn't enough: a label whose words carry a paragraph style (the look's line height) breaks by that style's
    mode, word wrapping, and was cut bare at a break ("sentence-transformers/all-"), so the style's mode is set too and
    kept by later text patches, which reuse the words' attributes."""
    _ = msg(w, "setLineBreakMode:", 4)  # NSLineBreakByTruncatingTail
    _ = msg(w, "setMaximumNumberOfLines:", 1)
    var said = msg(w, "attributedStringValue")
    if said == 0 or msg(said, "length") == 0:
        return
    var style = msg(said, "attribute:atIndex:effectiveRange:", ns_string("NSParagraphStyle"), 0, 0)
    if style == 0:
        return  # (no style of its own: the cell's mode holds)
    var cut = msg(style, "mutableCopy")
    _ = msg(cut, "setLineBreakMode:", 4)
    var words = msg(said, "mutableCopy")
    _ = msg(words, "addAttribute:value:range:", ns_string("NSParagraphStyle"), cut, 0, msg(words, "length"))  # (NSRange in two registers)
    _ = msg(w, "setAttributedStringValue:", words)


def svg_icon(name: String, size: Float64, lead: Float64 = 0) -> Int:
    """A Lucide icon, the same drawing GTK and the web show, as a template NSImage (tinted like a symbol; NSImage reads
    SVG itself on macOS 14+); 0 if the name isn't one of mojoui's icons. lead: empty points before it, part of the image."""
    var svg = lucide_svg(name)
    if svg == "":
        return 0
    if lead > 0:
        var room = lead * 24 / size  # (in the drawing's 24 units)
        svg = svg.replace("viewBox='0 0 24 24'", "viewBox='" + String(-room) + " 0 " + String(24 + room) + " 24'").replace(
            "width='24' height='24'", "width='" + String(24 + room) + "' height='24'")
    var bytes = List[UInt8](svg.replace("currentColor", "#000000").as_bytes())
    var image = msg(msg(cls("NSImage"), "alloc"), "initWithData:", ns_data(bytes))
    if image == 0:
        return 0
    _ = msg(image, "setSize:", size + lead, size)
    _ = msg(image, "setTemplate:", 1)
    return image


comptime TOOL_PAD = 10  # points each side of a ribbon tool's title (Liquid's GTK sheet: 8, and the button's border)


def look_font(family: String, weight: Int, size: Float64, tabular: Bool = False) -> Int:
    """A look's font by family and weight: the faces the app registered (Inter Regular, Medium, SemiBold; JetBrains Mono
    Regular, Bold), the nearest one for a weight between. Made once per family, weight, size and figures, then kept
    (D-10717: a variable face's descriptor took ~0.5 ms a label, most of a label's build)."""
    var cache = get_shared(SLOT_MAC_FONTS)
    if cache == 0:
        cache = new("NSMutableDictionary")  # (kept for the process)
        put_shared(SLOT_MAC_FONTS, cache)
    var key = ns_string(family + "|" + String(weight) + "|" + String(size) + ("|t" if tabular else ""))
    var known = msg(cache, "objectForKey:", key)
    if known != 0:
        return known
    var f = made_font(family, weight, size, tabular)
    if f != 0:
        _ = msg(cache, "setObject:forKey:", f, key)
    return f


def made_font(family: String, weight: Int, size: Float64, tabular: Bool) -> Int:
    """look_font's font, made."""
    if family == "JetBrains Mono":
        return skin_font("JetBrainsMono-Bold" if weight >= 600 else "JetBrainsMono-Regular", size)
    if family == "Geist" or family == "Geist Mono":  # (variable faces: the weight itself on the wght axis, as CSS asks)
        return variable_font("GeistMono-Regular" if family == "Geist Mono" else "Geist-Regular", weight if weight > 0 else 400, size, tabular)
    return skin_font("Inter-SemiBold" if weight >= 600 else ("Inter-Medium" if weight >= 500 else "Inter-Regular"), size, tabular)


def variable_font(name: String, weight: Int, size: Float64, tabular: Bool = False) -> Int:
    """A registered variable font (Geist) at `weight` on its wght axis; the system font if it isn't there."""
    var f = skin_font(name, size, tabular)
    if weight == 400 or msg(f, "fontName") == 0:
        return f
    var axes = new("NSMutableDictionary")
    _ = msg(axes, "setObject:forKey:", ns_number(weight), ns_number(0x77676874))  # 'wght'
    var attrs = new("NSMutableDictionary")
    _ = msg(attrs, "setObject:forKey:", axes, ns_string("NSCTFontVariationAttribute"))
    var desc = msg(msg(f, "fontDescriptor"), "fontDescriptorByAddingAttributes:", attrs)
    var v = msg(cls("NSFont"), "fontWithDescriptor:size:", desc, size)
    return v if v != 0 else f


def skin_font(name: String, size: Float64, tabular: Bool = False) -> Int:
    """The app's own font if it was registered (Inter, JetBrains Mono), else the system font; with tabular figures
    when the look asks (TypeScale.tabular: the web's font-feature-settings "tnum")."""
    var f = msg(cls("NSFont"), "fontWithName:size:", ns_string(name), size)
    if f == 0:
        f = msg(cls("NSFont"), "systemFontOfSize:", size)
    elif tabular:  # kNumberSpacingType (6) · kMonospacedNumbersSelector (0)
        var feature = new("NSMutableDictionary")
        _ = msg(feature, "setObject:forKey:", ns_number(6), ns_string("CTFeatureTypeIdentifier"))
        _ = msg(feature, "setObject:forKey:", ns_number(0), ns_string("CTFeatureSelectorIdentifier"))
        var features = new("NSMutableArray")
        _ = msg(features, "addObject:", feature)
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", features, ns_string("NSCTFontFeatureSettingsAttribute"))
        var desc = msg(msg(f, "fontDescriptor"), "fontDescriptorByAddingAttributes:", attrs)
        var tab = msg(cls("NSFont"), "fontWithDescriptor:size:", desc, size)
        if tab != 0:
            f = tab
    return f


def key_equivalent(shortcut: String) -> Tuple[String, Int]:
    """"Ctrl+Shift+S" → ("s", ⌘⇧): Ctrl means ⌘ on a Mac (D-159). Arrows become their NSMenuItem characters."""
    var name = shortcut
    var mask = 0
    if name == "Escape":  # (a window-level Escape item, goal 76: no key equivalent on a Mac, where a menu's Esc would beat a field's own)
        return (String(""), 0)
    while True:
        if name.startswith("Ctrl+"):
            mask |= MASK_COMMAND
            var cut = String(name[byte=5:])
            name = cut
        elif name.startswith("Shift+"):
            mask |= MASK_SHIFT
            var cut = String(name[byte=6:])
            name = cut
        elif name.startswith("Alt+"):
            mask |= MASK_OPTION
            var cut = String(name[byte=4:])
            name = cut
        else:
            break
    if mask & MASK_OPTION != 0 and mask & MASK_COMMAND == 0:  # (⌥ alone types ƒ, † … and moves by words in a field: never a key
        return (String(""), 0)                                  # equivalent; goal 78's Alt bindings are the Super/Alt scheme's, not the Mac's)
    if name == "↑":
        return (String(chr(0xF700)), mask)  # NSUpArrowFunctionKey
    if name == "↓":
        return (String(chr(0xF701)), mask)
    if name == "←":
        return (String(chr(0xF702)), mask)
    if name == "→":
        return (String(chr(0xF703)), mask)
    if name.startswith("F") and name.byte_length() <= 3 and name != "F":
        try:
            return (String(chr(0xF704 + Int(String(name[byte=1:])) - 1)), mask)  # NSF1FunctionKey…
        except:
            return (String(""), mask)
    if name.byte_length() == 1:
        return (name.lower(), mask)
    return (String(""), mask)


def key_name_of(event: Int) -> String:
    """An NSEvent key press → the web's key names (what the GTK and web hosts send)."""
    var code = msg(event, "keyCode") & 0xFFFF
    if code == 123: return "ArrowLeft"
    if code == 124: return "ArrowRight"
    if code == 125: return "ArrowDown"
    if code == 126: return "ArrowUp"
    if code == 36 or code == 76: return "Enter"
    if code == 53: return "Escape"
    if code == 48: return "Tab"
    if code == 51: return "Backspace"
    if code == 117: return "Delete"
    if code == 115: return "Home"
    if code == 119: return "End"
    if code == 116: return "PageUp"
    if code == 121: return "PageDown"
    if code == 122: return "F1"
    if code == 120: return "F2"
    if code == 99: return "F3"
    if code == 118: return "F4"
    if code == 96: return "F5"
    return from_ns(msg(event, "charactersIgnoringModifiers"))


struct AppKitHost[A: App](Movable):
    var rt: Runtime[Self.A]
    var window: Int
    var asks_pending: List[SystemAsk]  # (goal 82) system dialogs waiting for the next run-loop turn (systemAsk:)
    var ask_msg: Int  # the last ask's answer message (the test step answer: answers it)
    var target: Int  # MojoTarget object that receives every event
    var widgets: List[Int]
    var outers: List[Int]  # per node: the view its parent holds (build's result: the widget, or its padding, margin or role box)
    var ids: List[Int]  # per node: its id, what its views' tags carry (tag_for): a partial rebuild renumbers nodes, a kept view keeps its id
    var id_node: List[Int]  # per id: its node on the screen now (-1: gone); node_of reads it
    var free_ids: List[Int]  # (D-10751) ids freed by earlier partial rebuilds, for new nodes (never one freed in the same turn)
    var partial_ok: Bool  # (D-10716) a change of shape below the root rebuilds only what changed (MOJOUI_NO_PARTIAL=1: every rebuild whole)
    var relaying: Bool  # update_part is laying a kept stack's children out again: a child with a view (outers) keeps it
    var last_partial: Bool  # the last rebuild was partial: its fits covered only the new views (resized() fits them all)
    var partials: Int  # partial rebuilds so far (the report)
    var partial_trace: Bool  # MOJOUI_PARTIAL_TRACE=1: each rebuild says whether it was partial (what it built) or whole (why)
    var unfit: List[Int]  # labels whose words changed by a patch since the last fit (a partial rebuild fits them again)
    var blank_attrs: List[Tuple[Int, Int]]  # (D-10732) labels built with no words, and their words' attributes (an empty string keeps none)
    var shells: List[Int]  # per node: the box a control is drawn in when it isn't the control (a field's rounded frame); 0: none
    var objects: List[Int]  # per node: a Board object's box when it wears its content's role (the table's card); 0: none
    var boxed: Int  # the Board child being built inside its role's box (the box wears the role; the child doesn't, as on GTK)
    var dashes: List[Tuple[Int, Int, Int, Int]]  # (view, its dashed outline's shape layer, corner radius, width): paths follow the layout (dash_paths)
    var rounds: List[Tuple[Int, Int]]  # (view, its look's corner radius): at most half its laid-out size (dash_paths; a layer draws a star past that)
    var tick_boxes: List[Int]  # drawn tick boxes (D-510): the button, its look role, its width and height constraints
    var tick_k: List[Int]
    var tick_cw: List[Int]
    var tick_ch: List[Int]
    var tcells: List[Tuple[Int, Int, Int, Int, Int]]  # a Table's cells: (table, cell, its width constraint (0: the last column's), column, child node): fit_tables
    var focus: Int  # text field to keep focused across the next rebuild (-1: none)
    var canvases: List[AppleCanvas]
    var link: Int  # what ticks every canvas, once a frame (0 = stopped): the screen's own clock (a CADisplayLink), else an NSTimer at 60 Hz
    var link_is_screen: Bool
    var backup: Int  # the NSTimer that stands in while the screen's clock doesn't tick (0: none)
    var link_ticks: Int  # ticks the clock itself gave (a prompt tick after input isn't one)
    var link_seen: Int  # link_ticks at the last look (frameCheck:)
    var idle_from: Int  # when the canvases went idle with the clock running (ns; 0: they aren't): it stops LINGER_NS later
    var check_due: Bool  # a look at the screen's clock is on its way
    var prompt_due: Bool  # a tick right after this event is on its way
    var common_modes: Int  # NSRunLoopCommonModes itself (Core Foundation knows it by address: a string that only reads the same is a mode of its own, never run)
    var activity: InputActivity
    var watch: FrameWatch
    var seen_on_screen: Bool  # (goal 81) the window has been on screen: from then on no frames while it's hidden or covered (not in test runs)
    var clock_mode: String  # (goal 81) "" the screen's clock; "timer" the 60 Hz timer alone (MOJOUI_FRAME_CLOCK=timer, unshown windows); "dead" a screen's clock that never ticks (tests of the stand-in); "early" occlusion notices read as not shown yet (D-8905's test)
    var clock_log: Bool  # MOJOUI_FRAME_LOG=1
    var test_run: Bool  # MOJOUI_TEST: steps run, frames keep coming while the window can't be seen (the timer stands in)
    var hidden_watch: Bool  # (goal 81, b9250c55) a look at a hidden window is due (watch_hidden)
    var fx_due: Int  # when the runtime's effects (HTTP replies, timers) are next polled (µs; -1: nothing asked for)
    var resize_pending: Bool  # a new window size waits for the next run-loop turn (never rebuilt inside AppKit's layout)
    var pan_mode: Int  # a tiled Board's card being dragged: 1 by its header (moves), 2 by its corner (resizes), 0 none
    var pan_frame: CGRect  # its frame when the drag began
    var asked_w: Int  # a size the host itself set (a test's resize:, a window too big for its screen): asked once more after
    var asked_h: Int  # the app lays out to what it got, when the old screen's minimum stopped it short (0: none)
    var hold_w: Int  # the content view's width and height held at the window's size (HOLD_SIZE; 0: none yet), so a row
    var hold_h: Int  # hugging its views at 750 can't shrink the window to them (AppKit's window gives way at 500)
    var live_resize: Bool  # the person is dragging an edge (the holds wait at HOLD_LIVE)
    var prof: List[Int]  # (MOJOUI_PROFILE=1, the watch: step) a turn's phases in ns: PROF_* below
    var drew_tick_ns: Int  # when the last tick that drew a canvas began (the paced bench's gaps)
    var ticks: Int  # ticks so far (the Mac report logs the first)
    var last_frame: Float64  # the link's last timestamp (seconds)
    var theme_key: String  # the app's theme (Theme.key); its palette's colours and Inter when it paints native controls (a skin, D-149, D-260)
    var pal: Palette
    var skinned: Bool
    var look: Look  # the theme's type, control sizes and surfaces (mojoui/look.mojo): what GTK and the web write their rules from
    var look_roles: Dict[String, Int]  # O(1) role→surface index for self.look
    var popover: Int  # the NSPopover showing (a Popover node, or a context menu's items), and its node
    var popover_node: Int
    var sheet: Int  # the sheet window showing (a Dialog node), and its node
    var sheet_node: Int
    var toast: Int  # the toast view showing, if any
    var clip_version: Int  # the Clipboard view's version last copied (unverified on hardware)
    var embed_version: Int  # the WebFrame's version last opened in the browser (unverified on hardware)
    var pinned: List[Int]  # Scroll nodes pinned to their end (follow_ends)
    var pin_away: List[Int]  # pinned Scrolls the person scrolled away from their end: they don't follow it (note_pins)
    var toast_text: String
    var toast_claimed: Bool
    var has_menubar: Bool  # the screen put its own menus in the system menu bar (D-150)
    var ime_on: Bool  # (D-7979) bridge/mac_ime.m is linked in: the canvas is an NSTextInputClient
    var ime_text: String  # the composition (marked text) in progress, on canvas node ime_node
    var ime_node: Int
    var ime_key: String  # the keyDown: being offered to the input context (a doCommandBySelector: sends it as a KEY)
    var ime_mods: Int
    var report: MacReport  # Debug → Record: pictures and view dumps on the Desktop (mojoui/hosts/mac_report.mojo)
    var size_w: List[Int]  # per node: its fixed-width and fixed-height constraints (0: none), so a new size is a patch
    var size_h: List[Int]
    var sized: List[Tuple[Int, Int, Int, Int]]  # per node: the w, h, min_w, max_w it was built with
    var wraps: List[Int]  # a column's labels: they wrap to the width they're given (fit_wraps), as GTK's labels do
    var wrap_keeps: List[Tuple[Int, Int]]  # fit_wraps' "at least its room" constraints on labels that wrap (D-540): (label, constraint)
    var wrap_buttons: List[Tuple[Int, Int, Float64, Float64, Float64]]  # role buttons whose words wrap when squeezed: (button, its height constraint, its line, its padding down, across), D-537
    var parents: List[Int]  # per node: its stack's node, or -1 (worked out once per build)
    var rebuilds: Int  # whole-window rebuilds since the last report snapshot (its log line says how many)
    var resized_in_place: Int
    var steps: List[String]  # MOJOUI_TEST: steps run one by one, a report recording each (the GitHub Mac runner, 2026-10-23)
    var step_at: Int
    var webviews: Int  # the WebComponents' WKWebViews (mojoui/hosts/appkit_webview.mojo), on the heap: its address
    var web_focus: Int  # a WKWebView that had the keyboard when a rebuild moved it (it gets it back), or 0
    var shots_taken: Bool  # the web views' pictures for the next snapshot have arrived
    var step_wait_from: Int  # (test steps) when the next step started waiting for the pages (ns; 0: not waiting)
    var wait_title: String  # (test steps) waitfor:Title=N: the button being waited for ("" when none)
    var wait_until: Int  # (test steps) its deadline (now_ns)
    var step_began: List[Int]  # (test steps) when each step ran (now_ns): watch: times from the step before it (the tap on Send)
    var probe_pending: Bool  # (test steps) a webjs: step's answer is still to be written in the log
    var dark_told: Int  # the system's light (0) or dark (1) mode as the app last heard it (App.appearance); -1: not yet
    # goal 75 M3: Canvas(…).gpu() canvases whose app draws a Scene are drawn by mojoui.gpu2d on Metal (gpu2d_metal)
    var g2d: Int  # the MetalCanvas2D on the heap (made at the first such draw), 0: not yet
    var g2d_why: String  # "": Metal is here (probed at start); else why those canvases stay on the CPU path
    var g2d_force: Bool  # MOJOUI_GPU2D=1: every canvas whose app draws a Scene takes the GPU path, .gpu() or not (testing)
    var g2d_frames: Int  # pictures Metal drew so far (framebench's renderer=)
    var g2d_defer: Bool  # (set by tick and framebench around their draws) a GPU frame is committed, not waited for: see finish_gpu2d
    var g2d_defer_on: Bool  # MOJOUI_GPU2D_DEFER=0: every GPU frame is waited for at once, as before D-7555 (to compare)
    var g2d_keep: Int  # GPU frames left in flight at the end of a frame (MOJOUI_GPU2D_INFLIGHT − 1)
    var label_inplace: Bool  # a label's new words of the same fitted size don't invalidate its size: no layout (D-7582; MOJOUI_LABEL_INPLACE=0: off)
    var labels_in_place: Int  # label changes made in place (the report)
    var labels_relaid: Int  # label changes that changed the label's size (laid out again)
    # committed GPU frames not yet shown, oldest first: canvas, ring slot, IOSurface, and what the CPU fallback needs
    var g2d_pk: List[Int]
    var g2d_pat: List[Int]
    var g2d_ps: List[Int]
    var g2d_pw: List[Int]
    var g2d_ph: List[Int]
    var g2d_pscale: List[Float64]
    var g2d_pb: List[CGRect]
    var g2d_pt: List[Int]  # (and when each was committed, ns)
    var g2d_shown_ms: List[Float64]  # commit → handed to Core Animation, per frame shown that way (framebench reads and clears it)
    var shown_any: Bool  # (MOJOUI_START_LOG) a GPU frame has been handed to Core Animation
    var first_draw_age_ms: Float64  # (D-7988) the process's age when its first canvas picture was drawn (firstscreen:)
    var g2d_done: List[Float64]  # the GPU time of each completed frame, in commit order (framebench reads and clears it)
    var g2d_notify: Bool  # the renderer calls on_gpu2d_done when a committed frame completes
    var g2d_failed: Int  # committed GPU frames the GPU didn't complete (counted as GPU frames when committed: framebench moves them to cpu_frames)
    var g2d_parts: List[Float64]  # the last GPU frame's parts (ms): the app's Scene, the batches, Metal (encode + GPU), the GPU alone;
    # then layers rebuilt, kept, grown, polygon groups planned and drawn (on the canvas)

    def __init__(out self):
        ensure_shared()
        Self.A.init_shared()
        var g2d_why = gpu2d_probe()  # (before the app is made: it may ask which backend it has, mojoui.gpu2d_backend)
        self.rt = Runtime(Self.A())
        self.rt.watch(budget_from_env())  # MOJOUI_BUDGET_MS: the slow-frame watchdog (SLOW: lines on stdout)
        self.window = 0
        self.asks_pending = List[SystemAsk]()
        self.ask_msg = 0
        self.target = 0
        self.widgets = List[Int]()
        self.outers = List[Int]()
        self.ids = List[Int]()
        self.id_node = List[Int]()
        self.free_ids = List[Int]()
        self.partial_ok = env("MOJOUI_NO_PARTIAL") == ""
        self.relaying = False
        self.last_partial = False
        self.partials = 0
        self.partial_trace = env("MOJOUI_PARTIAL_TRACE") == "1"
        self.unfit = List[Int]()
        self.blank_attrs = List[Tuple[Int, Int]]()
        self.shells = List[Int]()
        self.objects = List[Int]()
        self.boxed = -1
        self.dashes = List[Tuple[Int, Int, Int, Int]]()
        self.rounds = List[Tuple[Int, Int]]()
        self.tcells = List[Tuple[Int, Int, Int, Int, Int]]()
        self.tick_boxes = List[Int]()
        self.tick_k = List[Int]()
        self.tick_cw = List[Int]()
        self.tick_ch = List[Int]()
        self.focus = -1
        self.canvases = List[AppleCanvas]()
        self.link = 0
        self.link_is_screen = False
        self.backup = 0
        self.link_ticks = 0
        self.link_seen = 0
        self.idle_from = 0
        self.check_due = False
        self.prompt_due = False
        self.common_modes = 0
        self.activity = InputActivity()
        self.watch = FrameWatch(env("MOJOUI_FRAME_WATCH") == "1")
        self.seen_on_screen = False
        self.clock_mode = env("MOJOUI_FRAME_CLOCK")
        if self.clock_mode == "" and env("MOJOUI_OFFSCREEN") == "1":  # (the merge of goals 79 and 81: a test run alone keeps the screen's clock, D-8201)
            self.clock_mode = "timer"
        self.clock_log = env("MOJOUI_FRAME_LOG") == "1"
        self.test_run = env("MOJOUI_TEST") != ""
        self.hidden_watch = False
        self.fx_due = -1
        self.resize_pending = False
        self.asked_w = 0
        self.asked_h = 0
        self.hold_w = 0
        self.hold_h = 0
        self.live_resize = False
        self.prof = List[Int](length=PROF_N, fill=0)
        self.pan_mode = 0
        self.pan_frame = CGRect(0, 0, 0, 0)
        self.last_frame = 0
        self.ticks = 0
        self.drew_tick_ns = -1
        var theme = self.rt.app.theme()
        self.theme_key = theme.key()
        self.pal = theme.palette.copy()
        self.skinned = theme.paint_native
        self.look = theme.look.copy()
        self.look_roles = build_surface_index(self.look)
        self.popover = 0
        self.popover_node = -1
        self.sheet = 0
        self.sheet_node = -1
        self.toast = 0
        self.clip_version = 0
        self.embed_version = 0
        self.pinned = List[Int]()
        self.pin_away = List[Int]()
        self.toast_text = ""
        self.toast_claimed = False
        self.has_menubar = False
        self.report = MacReport()
        self.ime_on = False
        self.ime_text = ""
        self.ime_node = -1
        self.ime_key = ""
        self.ime_mods = 0
        self.steps = List[String]()
        self.step_at = 0
        var wv = alloc(Layout[MacWebViews].single()).unsafe_leak()  # (lives as long as the window: WebKit's callbacks hold its address)
        wv.unsafe_write(MacWebViews())
        self.webviews = Int(wv)
        self.web_focus = 0
        self.shots_taken = False
        self.step_wait_from = 0
        self.wait_title = ""
        self.wait_until = 0
        self.step_began = List[Int]()
        self.probe_pending = False
        self.dark_told = -1
        self.g2d = 0
        self.g2d_why = g2d_why
        self.g2d_force = env("MOJOUI_GPU2D") == "1"
        self.g2d_frames = 0
        self.g2d_defer = False
        self.g2d_defer_on = env("MOJOUI_GPU2D_DEFER") != "0"
        var inflight = env("MOJOUI_GPU2D_INFLIGHT")
        self.g2d_keep = 1 if inflight == "" else max(to_int(inflight) - 1, 0)
        self.label_inplace = env("MOJOUI_LABEL_INPLACE") != "0"
        self.labels_in_place = 0
        self.labels_relaid = 0
        self.g2d_pk = List[Int]()
        self.g2d_pat = List[Int]()
        self.g2d_ps = List[Int]()
        self.g2d_pw = List[Int]()
        self.g2d_ph = List[Int]()
        self.g2d_pscale = List[Float64]()
        self.g2d_pb = List[CGRect]()
        self.g2d_pt = List[Int]()
        self.g2d_shown_ms = List[Float64]()
        self.g2d_done = List[Float64]()
        self.shown_any = False
        self.first_draw_age_ms = -1
        self.g2d_notify = False
        self.g2d_failed = 0
        self.g2d_parts = List[Float64](length=13, fill=0)
        self.size_w = List[Int]()
        self.size_h = List[Int]()
        self.wraps = List[Int]()
        self.wrap_buttons = List[Tuple[Int, Int, Float64, Float64, Float64]]()
        self.wrap_keeps = List[Tuple[Int, Int]]()
        self.parents = List[Int]()
        self.rebuilds = 0
        self.resized_in_place = 0
        self.sized = List[Tuple[Int, Int, Int, Int]]()

    def surface_at(self, role: String) -> Int:
        return self.look_roles.get(role, -1) if role != "" else -1

    def tag(self, self_addr: Int, i: Int) -> Int:
        """Node i's views' tag: the host and the node's id (node_of turns it back into the node it is now)."""
        return tag_for(self_addr, self.ids[i] if 0 <= i < len(self.ids) else i)

    def ink(self) -> Int:
        return ns_color(self.pal.ink) if self.skinned else msg(cls("NSColor"), "labelColor")

    def accent(self) -> Int:
        return ns_color(self.pal.accent) if self.skinned else msg(cls("NSColor"), "controlAccentColor")

    def ns_menu(self, title: String, children: List[Int], self_addr: Int) -> Int:
        """An NSMenu from ITEM nodes: items with ⌘ shortcuts, checkmarks, disabled and red (danger) ones, separators,
        section labels and submenus. Each item's tag is its node, so one action serves them all."""
        var menu = msg(msg(msg(cls("NSMenu"), "alloc"), "initWithTitle:", ns_string(title)), "autorelease")
        _ = msg(menu, "setAutoenablesItems:", 0)
        for c in children:
            ref n = self.rt.shown.nodes[c]
            if n.kind != ITEM:
                continue
            if n.style == 1:
                _ = msg(menu, "addItem:", msg(cls("NSMenuItem"), "separatorItem"))
                continue
            if n.style == 2:
                var head = msg(menu, "addItemWithTitle:action:keyEquivalent:", ns_string(n.text), 0, ns_string(""))
                _ = msg(head, "setEnabled:", 0)
                continue
            var key = key_equivalent(n.options[0]) if len(n.options) > 0 else (String(""), 0)
            var item = msg(menu, "addItemWithTitle:action:keyEquivalent:", ns_string(n.text), sel("menuItem:") if len(n.children) == 0 else 0, ns_string(key[0]))
            if key[1] != 0:
                _ = msg(item, "setKeyEquivalentModifierMask:", key[1])
            _ = msg(item, "setTarget:", self.target)
            _ = msg(item, "setTag:", self.tag(self_addr, c))
            if n.value & CHECKED != 0:
                _ = msg(item, "setState:", 1)
            if n.value & DISABLED != 0 or (len(n.children) == 0 and n.msg == 0):
                _ = msg(item, "setEnabled:", 0)
            if n.hint != "":
                var image = msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string(sf_symbol(n.hint)), 0)
                if image != 0:
                    _ = msg(item, "setImage:", image)
            if n.value & DANGER != 0:
                var red = msg(cls("NSMutableDictionary"), "dictionary")
                _ = msg(red, "setObject:forKey:", msg(cls("NSColor"), "systemRedColor"), ns_string("NSColor"))
                var attributed = msg(msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(n.text), red), "autorelease")
                _ = msg(item, "setAttributedTitle:", attributed)
            if len(n.children) > 0:
                _ = msg(item, "setSubmenu:", self.ns_menu(n.text, n.children, self_addr))
        return menu

    def install_menubar(self, bar_node: Int, self_addr: Int):
        """The app's MenuBar becomes the system menu bar: the app menu (About, Quit), then its menus (D-150)."""
        var app = msg(cls("NSApplication"), "sharedApplication")
        var bar = new("NSMenu")
        var app_item = new("NSMenuItem")
        _ = msg(bar, "addItem:", app_item)
        var app_menu = new("NSMenu")
        var title = self.rt.app.title()
        _ = msg(app_menu, "addItemWithTitle:action:keyEquivalent:", ns_string("About " + title), sel("orderFrontStandardAboutPanel:"), ns_string(""))
        _ = msg(app_menu, "addItem:", msg(cls("NSMenuItem"), "separatorItem"))
        _ = msg(app_menu, "addItemWithTitle:action:keyEquivalent:", ns_string("Hide " + title), sel("hide:"), ns_string("h"))
        _ = msg(app_menu, "addItemWithTitle:action:keyEquivalent:", ns_string("Quit " + title), sel("terminate:"), ns_string("q"))
        _ = msg(app_item, "setSubmenu:", app_menu)
        var has_edit = False
        for c in self.rt.shown.nodes[bar_node].children:
            ref m = self.rt.shown.nodes[c]
            if m.kind != MENU:
                continue
            has_edit = has_edit or m.text == "Edit"
            var item = new("NSMenuItem")
            _ = msg(bar, "addItem:", item)
            _ = msg(item, "setSubmenu:", self.ns_menu(m.text, m.children, self_addr))
        if not has_edit:  # text fields keep their Cut/Copy/Paste shortcuts
            var edit_item = new("NSMenuItem")
            _ = msg(bar, "addItem:", edit_item)
            var edit = msg(msg(cls("NSMenu"), "alloc"), "initWithTitle:", ns_string("Edit"))
            _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Cut"), sel("cut:"), ns_string("x"))
            _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Copy"), sel("copy:"), ns_string("c"))
            _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Paste"), sel("paste:"), ns_string("v"))
            _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Select All"), sel("selectAll:"), ns_string("a"))
            _ = msg(edit_item, "setSubmenu:", edit)
        _ = msg(app, "setMainMenu:", bar)

    def anchor_view(self, name: String) -> Int:
        for k in range(len(self.rt.shown.nodes)):
            if name != "" and self.rt.shown.nodes[k].name == name and k < len(self.widgets) and self.widgets[k] != 0:  # ("": no anchor)
                return self.widgets[k]
        return msg(self.window, "contentView")

    def show_popover(mut self, i: Int, content: Int, self_addr: Int):
        """An NSPopover with `content` for node i, below its anchor (a Popover) or at a point in it (a context menu);
        shown on the next run-loop turn; a click elsewhere closes it, which is on_close."""
        var vc = new("NSViewController")
        var holder = new("NSStackView")
        _ = msg(holder, "setOrientation:", 1)
        _ = msg(holder, "setAlignment:", 5)  # leading
        _ = msg(holder, "setEdgeInsets:", Float64(12), Float64(14), Float64(12), Float64(14))  # (the web's .popover: padding 12px 14px)
        _ = msg(holder, "addArrangedSubview:", content)
        _ = msg(vc, "setView:", holder)
        # at least 260 wide, as the web's; its text wraps at the content's own max width (or 260 less the padding).
        # Before, fit_wraps measured these labels before the popover was laid out and gave them almost no width: the
        # sentence's choices read squeezed (the owner's Mac, 2026-10-23)
        var wrap_at = Float64(232)
        ref n = self.rt.shown.nodes[i]
        if len(n.children) > 0 and self.rt.shown.nodes[n.children[0]].max_w > 0:
            wrap_at = Float64(self.rt.shown.nodes[n.children[0]].max_w)
        _ = msg(msg(msg(holder, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(260)), "setActive:", 1)
        for l in self.wraps:
            if (msg(l, "isDescendantOf:", holder) & 0xFF) != 0:
                _ = msg(l, "setPreferredMaxLayoutWidth:", wrap_at)
        var popover = new("NSPopover")
        _ = msg(popover, "setContentViewController:", vc)
        _ = msg(popover, "setBehavior:", 1)  # transient: a click outside closes it
        _ = msg(popover, "setDelegate:", self.target)  # popoverDidClose:
        _ = msg(holder, "setIdentifier:", ns_string(String(self.tag(self_addr, i))))
        self.popover = popover
        self.popover_node = i
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("showPopover:"), ns_number(self.tag(self_addr, i)), Float64(0))

    def show_sheet(mut self, i: Int, content: Int, self_addr: Int):
        """A Dialog as a sheet on the window: its title bar with ✕ (on_close), then its content."""
        ref node = self.rt.shown.nodes[i]
        var width = Float64(node.w if node.w > 0 else 560)
        var sheet = msg(msg(cls("NSWindow"), "alloc"), "initWithContentRect:styleMask:backing:defer:",
                        Float64(0), Float64(0), width, Float64(360), 1, 2, 0)  # titled; the content sizes it
        _ = msg(sheet, "setReleasedWhenClosed:", 0)
        _ = msg(sheet, "setTitle:", ns_string(node.text))
        var column = new("NSStackView")
        _ = msg(column, "setOrientation:", 1)
        _ = msg(column, "setAlignment:", 5)
        _ = msg(column, "setSpacing:", Float64(12))
        _ = msg(column, "setEdgeInsets:", Float64(16), Float64(20), Float64(16), Float64(20))
        var head = new("NSStackView")
        _ = msg(head, "setOrientation:", 0)
        var title = msg(cls("NSTextField"), "labelWithString:", ns_string(node.text))
        _ = msg(title, "setFont:", msg(cls("NSFont"), "boldSystemFontOfSize:", Float64(15)))
        _ = msg(head, "addArrangedSubview:", title)
        _ = msg(head, "addArrangedSubview:", flexible_spacer(False))
        var close = msg(cls("NSButton"), "buttonWithImage:target:action:", msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string("xmark"), ns_string("Close")), self.target, sel("closeOverlay:"))
        _ = msg(close, "setBordered:", 0)
        _ = msg(close, "setTag:", self.tag(self_addr, i))
        _ = msg(head, "addArrangedSubview:", close)
        _ = msg(column, "addArrangedSubview:", head)
        _ = msg(column, "addArrangedSubview:", content)
        _ = msg(msg(msg(column, "widthAnchor"), "constraintEqualToConstant:", width), "setActive:", 1)
        for l in self.wraps:  # (its labels wrap at the sheet's width less its padding: fit_wraps sees the window only)
            if (msg(l, "isDescendantOf:", column) & 0xFF) != 0:
                _ = msg(l, "setPreferredMaxLayoutWidth:", width - 40)
        _ = msg(sheet, "setContentView:", column)
        if self.skinned:
            _ = msg(sheet, "setBackgroundColor:", ns_color(self.pal.card))
        self.sheet = sheet
        self.sheet_node = i
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("showSheet:"), ns_number(self.tag(self_addr, i)), Float64(0))

    def item_rows(mut self, children: List[Int], self_addr: Int) -> Int:
        """A context menu's items as a column of borderless buttons (an NSPopover shows them, like the other hosts)."""
        var column = new("NSStackView")
        _ = msg(column, "setOrientation:", 1)
        _ = msg(column, "setAlignment:", 5)
        _ = msg(column, "setSpacing:", Float64(2))
        for c in children:
            ref n = self.rt.shown.nodes[c]
            if n.kind != ITEM:
                continue
            if n.style == 1:
                var sep = new("NSBox")
                _ = msg(sep, "setBoxType:", 2)
                _ = msg(column, "addArrangedSubview:", sep)
                continue
            if n.style == 2:
                var head = msg(cls("NSTextField"), "labelWithString:", ns_string(n.text))
                _ = msg(head, "setFont:", msg(cls("NSFont"), "systemFontOfSize:", Float64(11)))
                _ = msg(head, "setTextColor:", msg(cls("NSColor"), "secondaryLabelColor"))
                _ = msg(column, "addArrangedSubview:", head)
                continue
            var b = msg(cls("NSButton"), "buttonWithTitle:target:action:", ns_string(n.text + ("   " + n.options[0] if len(n.options) > 0 else "")), self.target, sel("tap:"))
            _ = msg(b, "setBordered:", 0)
            _ = msg(b, "setTag:", self.tag(self_addr, c))
            if n.hint != "" or n.value & CHECKED != 0:
                var image = msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string("checkmark" if n.value & CHECKED != 0 else sf_symbol(n.hint)), 0)
                _ = msg(b, "setImage:", image)
                _ = msg(b, "setImagePosition:", 2)  # NSImageLeft (3 is NSImageRight: the icon came after the title)
            if n.value & DANGER != 0:
                _ = msg(b, "setContentTintColor:", msg(cls("NSColor"), "systemRedColor"))
            if n.value & DISABLED != 0:
                _ = msg(b, "setEnabled:", 0)
            if len(n.children) > 0:  # a submenu: a pull-down of its items
                var pull = msg(msg(cls("NSPopUpButton"), "alloc"), "initWithFrame:pullsDown:", Float64(0), Float64(0), Float64(200), Float64(28), 1)
                _ = msg(pull, "setMenu:", self.ns_menu(n.text, n.children, self_addr))
                _ = msg(msg(pull, "menu"), "insertItemWithTitle:action:keyEquivalent:atIndex:", ns_string(n.text), 0, ns_string(""), 0)
                _ = msg(pull, "setBordered:", 0)
                _ = msg(column, "addArrangedSubview:", pull)
                continue
            self.widgets[c] = b
            _ = msg(column, "addArrangedSubview:", b)
        return column

    def submit_field_shown(self) -> Bool:
        """Whether a text field handles Return itself (then no button may also claim it)."""
        for n in self.rt.shown.nodes:
            if n.kind == FIELD and n.msg2 != 0:
                return True
        return False

    def wire(self, w: Int, i: Int, self_addr: Int, action: String):
        _ = msg(w, "setTag:", self.tag(self_addr, i))
        _ = msg(w, "setTarget:", self.target)
        _ = msg(w, "setAction:", sel(action))

    def build(mut self, i: Int, self_addr: Int) -> Int:
        var node = self.rt.shown.nodes[i].copy()  # copy: building children mutates self
        var sized = node.sized_width()  # the app's layout decides this view's width
        var w: Int
        if node.kind == PARAGRAPH:  # one wrapping label: the runs as an attributed string, AppKit breaks the lines (D-470)
            w = msg(cls("NSTextField"), "wrappingLabelWithString:", ns_string(""))
            _ = msg(w, "setAttributedStringValue:", self.paragraph_string(i))
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            var role = self.surface_at(node.name) if node.name != "" else -1
            if role >= 0 and self.look.surfaces[role].max_chars > 0:  # the role's measure: that many "0"s of its font (CSS's ch)
                var most = self.measure_of(role)  # (the paragraph's own font, as CSS's ch: its first run's could be inline code, D-522)
                _ = msg(msg(msg(w, "widthAnchor"), "constraintLessThanOrEqualToConstant:", most), "setActive:", 1)
                _ = msg(w, "setPreferredMaxLayoutWidth:", most)
            # its lines wrap at the width its column gives it, as the browser's and Pango's: 490 keeps one line unless a
            # real limit squeezes it, and fit_wraps tells it that width (a wrapping label is otherwise as wide as its one
            # line: the notebook's lines ran 1039 pt wide in a 914 pt column, D-521)
            _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(490), 0)
            self.wraps.append(w)
            # a link's tap: the click's place in the words names the run (paragraphTap:); always attached so a Paragraph patched with links later still handles clicks
            var r = msg(msg(cls("NSClickGestureRecognizer"), "alloc"), "initWithTarget:action:", self.target, sel("paragraphTap:"))
            _ = msg(w, "addGestureRecognizer:", r)
        elif node.kind == TEXT:
            var shown = label_words(self.rt.shown.nodes, i)  # (the browser's line breaks and ends, D-548, D-549)
            w = msg(cls("NSTextField"), "labelWithString:", ns_string(shown))
            born_quiet(w)
            _ = msg(w, "setAlignment:", 1)  # NSTextAlignmentCenter (1 on Apple Silicon; 2 is right)
            var size = Float64(13)
            var bold = False
            if node.style == TITLE:
                size, bold = Float64(26), True
            elif node.style == HEADLINE:
                size, bold = Float64(15), True
            elif node.style == CAPTION:
                size = Float64(11)
                _ = msg(w, "setTextColor:", msg(cls("NSColor"), "secondaryLabelColor"))
            _ = msg(w, "setFont:", msg(cls("NSFont"), "boldSystemFontOfSize:" if bold else "systemFontOfSize:", size))
            if self.skinned:
                ref ts = self.look.type
                var sized_by = ts.title if node.style == TITLE else (ts.headline if bold else (ts.caption if node.style == CAPTION else ts.body))  # (the look's type scale: GTK's label.title-1, .title-4, .caption)
                _ = msg(w, "setFont:", look_font(self.look.type.family, 600 if bold else 400, sized_by, self.look.type.tabular))
                _ = msg(w, "setTextColor:", ns_color(self.look.type.ink_of(self.pal, node.style == CAPTION)))  # (the look's inks: omxqua's ink and ink2, as its sheets, D-676)
            var tl = self.text_look(i)
            if tl >= 0:  # a surface's own type (the status bar's figures: one theme's Inter 12, another's JetBrains Mono)
                ref sf = self.look.surfaces[tl]
                var inh = self.inherited_size(i)
                if sf.font != "" or sf.font_size > 0 or sf.font_weight > 0 or inh > 0:  # (no size of its own: the one it inherits, else its style's, a caption's 12)
                    _ = msg(w, "setFont:", look_font(sf.font if sf.font != "" else self.look.type.family, sf.font_weight, sf.font_size if sf.font_size > 0 else (inh if inh > 0 else msg[Float64](msg(w, "font"), "pointSize")), self.look.type.tabular))
                var up_ink = self.ancestor_role(i, 3) if sf.ink == 0 else -1  # (no ink of its own: the role around it, as CSS's color inherits; a bubble's words, D-7894)
                if sf.ink != 0:
                    _ = msg(w, "setTextColor:", ns_rgba(sf.ink))
                elif up_ink >= 0:
                    _ = msg(w, "setTextColor:", ns_rgba(self.look.surfaces[up_ink].ink))
                pass  # (sf.tracking is applied once below with any line-height attributes to avoid building NSAttributedString twice)
            elif self.skinned and self.inherited_size(i) > 0:  # (no role of its own with type: a table cell's words at the cell's size)
                _ = msg(w, "setFont:", look_font(self.look.type.family, 400, self.inherited_size(i), self.look.type.tabular))
            if node.value == TONE_WARN:
                _ = msg(w, "setTextColor:", ns_color(self.pal.warn) if self.skinned else msg(cls("NSColor"), "systemOrangeColor"))
            elif node.value == TONE_GOOD:
                _ = msg(w, "setTextColor:", ns_color(self.pal.good) if self.skinned else msg(cls("NSColor"), "systemGreenColor"))
            elif node.value == TONE_ACCENT:
                _ = msg(w, "setTextColor:", self.accent())
            elif node.value == TONE_STRONG:
                _ = msg(w, "setTextColor:", self.ink())
                _ = msg(w, "setFont:", look_font(self.look.type.family, 600, Float64(13), self.look.type.tabular) if self.skinned else msg(cls("NSFont"), "boldSystemFontOfSize:", Float64(13)))
            if self.skinned:  # the look's line height (CSS's: omxqua's body 14px/1.45), half the extra above and below (D-444)
                var font = msg(w, "font")
                var lh = Float64(0)
                if tl >= 0 and self.look.surfaces[tl].line_height > 0:
                    lh = self.look.surfaces[tl].line_height
                elif tl >= 0 and self.look.surfaces[tl].line_height < 0 and self.look.type.line > 0:
                    # the font's own line (CSS's normal: its ascender, descender and line gap), not the look's body line:
                    # a mono line at 11.5 pt was 17 high for the web's 15 (D-509)
                    lh = msg[Float64](font, "ascender") - msg[Float64](font, "descender") + msg[Float64](font, "leading")
                elif self.look.type.line > 0:  # (its style's own: a title's 1.1, not the body's 1.45, D-669)
                    lh = msg[Float64](font, "pointSize") * self.look.type.line_of(node.style == TITLE, bold and node.style != TITLE, node.style == CAPTION)
                if lh > 0:
                    var para = new("NSMutableParagraphStyle")
                    _ = msg(para, "setMinimumLineHeight:", lh)
                    _ = msg(para, "setMaximumLineHeight:", lh)
                    var attrs = new("NSMutableDictionary")
                    _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
                    _ = msg(attrs, "setObject:forKey:", msg(w, "textColor"), ns_string("NSColor"))
                    _ = msg(attrs, "setObject:forKey:", para, ns_string("NSParagraphStyle"))
                    var natural = msg[Float64](font, "ascender") - msg[Float64](font, "descender")
                    _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", (lh - natural) / 2), ns_string("NSBaselineOffset"))
                    if tl >= 0 and self.look.surfaces[tl].tracking != 0:
                        _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", self.look.surfaces[tl].tracking), ns_string("NSKern"))
                    _ = msg(w, "setAttributedStringValue:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(shown), attrs))
                    self.keep_blank(w, shown, attrs)
                    # (a one-line label's cell sizes to its font, not its paragraph's lines: a line high at least)
                    _ = msg(msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(Int(lh + 0.5))), "setActive:", 1)
                elif tl >= 0 and self.look.surfaces[tl].tracking != 0:
                    var attrs = new("NSMutableDictionary")
                    _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
                    _ = msg(attrs, "setObject:forKey:", msg(w, "textColor"), ns_string("NSColor"))
                    _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", self.look.surfaces[tl].tracking), ns_string("NSKern"))
                    _ = msg(w, "setAttributedStringValue:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(shown), attrs))
                    self.keep_blank(w, shown, attrs)
            elif tl >= 0 and self.look.surfaces[tl].tracking != 0:
                var attrs = new("NSMutableDictionary")
                _ = msg(attrs, "setObject:forKey:", msg(w, "font"), ns_string("NSFont"))
                _ = msg(attrs, "setObject:forKey:", msg(w, "textColor"), ns_string("NSColor"))
                _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", self.look.surfaces[tl].tracking), ns_string("NSKern"))
                _ = msg(w, "setAttributedStringValue:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(shown), attrs))
                self.keep_blank(w, shown, attrs)
            var p = self.parents[i] if i < len(self.parents) else -1
            if node.w > 0 or (p >= 0 and self.rt.shown.nodes[p].kind == VSTACK and self.rt.shown.nodes[p].align_items == START):
                _ = msg(w, "setAlignment:", 0)  # a leading column's lines (or a table's cell) read from the leading edge, as on GTK
            var own = self.surface_at(node.name) if node.name != "" else -1
            if own >= 0 and self.look.surfaces[own].one_line:  # the look's one-line words: cut with an ellipsis where they don't fit
                cut_with_ellipsis(w)
                _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(490), 0)
            elif node.max_w == 0 and node.w == 0 and not self.in_row(i):  # a column's label: one line, wrapping when squeezed
                _ = msg(w, "setLineBreakMode:", 0)  # NSLineBreakByWordWrapping
                _ = msg(w, "setMaximumNumberOfLines:", 0)
                # 490: it keeps its one line unless a real limit squeezes it (a scroll view's width, 495; a fixed width):
                # at 250 a grid's labels collapsed to a letter wide (maccheck's column stats)
                _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(490), 0)
                self.wraps.append(w)
        elif node.kind == BUTTON:
            var c = self.look.controls.copy()
            var icon_only = (node.style == ICON_ONLY or node.style == ICON_ON) and node.hint != ""
            var inline = node.style == TOOL_INLINE or node.style == TOOL_INLINE_ON
            var tool = node.style == TOOL or node.style == TOOL_ON
            var on = node.style == ICON_ON or node.style == TOOL_ON or node.style == TOOL_INLINE_ON
            var glyph = Float64(c.glyph if c.glyph > 0 else 16)
            # the icon: mojoui's Lucide drawing (what GTK and the web show); an SF Symbol for a name it doesn't have
            var image = svg_icon(node.hint, glyph) if node.hint != "" else 0
            var symbol = image == 0 and node.hint != ""
            if symbol:
                image = msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string(sf_symbol(node.hint)), ns_string(node.text))
            if icon_only:
                w = msg(cls("NSButton"), "buttonWithImage:target:action:", image, self.target, sel("tap:"))
                _ = msg(w, "setBordered:", 0)
                _ = msg(w, "setAccessibilityLabel:", ns_string(node.text))  # (the title is the name a screen reader says)
                if symbol:  # 15 pt symbols, as GTK's 16 px icons: AppKit's default (the label's 13 pt) read tiny in a toolbar (Mac, 2026-10-23)
                    _ = msg(w, "setSymbolConfiguration:", msg(cls("NSImageSymbolConfiguration"), "configurationWithPointSize:weight:", Float64(15), Float64(0)))
                if c.icon > 0:  # the look's icon button: its side high, as wide as its sheet draws it (icon_w, D-558), its corners rounded (GTK: min-width/min-height)
                    constrain(w, "widthAnchor", Float64(c.icon_w if c.icon_w > 0 else c.icon))
                    constrain(w, "heightAnchor", Float64(c.icon))
            else:
                w = msg(cls("NSButton"), "buttonWithTitle:target:action:", ns_string(node.text), self.target, sel("tap:"))
                if image != 0:
                    _ = msg(w, "setImage:", image)
                    # NSCellImagePosition: 2 left, 5 above, 7 leading (3 is right and 1 image only: the sheet tabs' icons came after
                    # their names, and a tool's title was hidden; Mac, 2026-10-25)
                    _ = msg(w, "setImagePosition:", 5 if tool else (7 if inline else 2))  # NSImageAbove / NSImageLeading / NSImageLeft
                    _ = msg(w, "setImageHugsTitle:", 1)
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            var token = node.style == TOKEN or node.style == TOKEN_LIT
            var drawn = self.drawn_controls() and not tool and not inline and not icon_only and not token
            if drawn:
                self.draw_button(w, node.style, node.text, i)
            elif token:  # a sentence's word: the chart's colour, underlined, the sentence's type (its line's look), no fill
                _ = msg(w, "setBordered:", 0)
                var k = self.surface_at("sentence-line")
                var size = self.look.surfaces[k].font_size if k >= 0 and self.look.surfaces[k].font_size > 0 else self.look.type.headline
                var weight = self.look.surfaces[k].font_weight if k >= 0 else 600
                var attrs = new("NSMutableDictionary")
                _ = msg(attrs, "setObject:forKey:", look_font(self.look.type.family, weight, size, self.look.type.tabular), ns_string("NSFont"))
                _ = msg(attrs, "setObject:forKey:", ns_color(self.pal.data(0)), ns_string("NSColor"))
                _ = msg(attrs, "setObject:forKey:", ns_number(0x0101), ns_string("NSUnderline"))  # single, dotted (the web's)
                _ = msg(attrs, "setObject:forKey:", ns_color(mix(self.pal.card, self.pal.data(0), 0.45)), ns_string("NSUnderlineColor"))
                var said = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(node.text), attrs)
                _ = msg(w, "setAttributedTitle:", said)
                var spans = msg[CGPoint](said, "size")  # (its text and 1 pt each side, as GTK's padding: 0 1px; a bare button pads 6)
                constrain(w, "widthAnchor", spans.x + 2)
                constrain(w, "heightAnchor", spans.y)
            if node.style == PROMINENT:
                if not self.submit_field_shown():  # else Return would fire the field and the button
                    _ = msg(w, "setKeyEquivalent:", ns_string("\r"))  # the blue default button; Return taps it
                if not drawn:
                    _ = msg(w, "setControlSize:", 3)  # NSControlSizeLarge
                    _ = msg(w, "setBezelColor:", self.accent())
            elif node.style == DESTRUCTIVE:
                _ = msg(w, "setHasDestructiveAction:", 1)
                if not drawn:
                    _ = msg(w, "setContentTintColor:", msg(cls("NSColor"), "systemRedColor"))
            elif drawn:
                pass
            elif node.style == SUBTLE or tool or inline:
                _ = msg(w, "setBordered:", 0)
                if tool:
                    _ = msg(w, "setFont:", look_font(self.look.type.family, 500, c.tool_font, self.look.type.tabular) if self.skinned else msg(cls("NSFont"), "systemFontOfSize:", Float64(11)))
                    # its words and room each side, as GTK's and the web's padding: a bare button is as wide as its words,
                    # and a ribbon's titles ran together (the look's tool_w is only the least it is)
                    var words = Int(msg[CGPoint](msg(w, "attributedTitle"), "size").x + 0.999)
                    _ = msg(msg(msg(w, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(max(words + 2 * TOOL_PAD, c.tool_w))), "setActive:", 1)
                    if c.tool_w > 0:
                        _ = msg(msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(c.tool_h)), "setActive:", 1)
                elif inline:  # the icon, then the title, one line, the look's height and side padding (GTK: padding 0 10px)
                    _ = msg(w, "setFont:", look_font(self.look.type.family, 500, c.inline_font, self.look.type.tabular) if self.skinned else msg(cls("NSFont"), "systemFontOfSize:", Float64(12)))
                    # its words, the web's icon room and 6 between them, its padding, as the web's flex button measures them
                    # (the button's own fitting size added its cell's insets: Save 77 for the web's 74, D-558)
                    var words = msg[CGPoint](msg(w, "attributedTitle"), "size")
                    constrain(w, "widthAnchor", Float64(Int(words.x + 0.999)) + Float64((BUTTON_ICON + 6 if image != 0 else 0) + 2 * c.inline_pad))
                    if c.inline_h > 0:
                        constrain(w, "heightAnchor", Float64(c.inline_h))
            if (tool or inline or icon_only) and (c.inline_radius > 0 or c.icon_radius > 0):  # a soft square behind it when on
                _ = msg(w, "setWantsLayer:", 1)
                _ = msg(msg(w, "layer"), "setCornerRadius:", Float64(c.icon_radius if icon_only else (c.tool_radius if tool else c.inline_radius)))
            if on:  # (the on state: the accent on a wash, as GTK's mui-tool-on)
                _ = msg(w, "setContentTintColor:", self.accent())
                _ = msg(w, "setState:", 1)
                if self.skinned:
                    _ = msg(w, "setWantsLayer:", 1)
                    _ = msg(msg(w, "layer"), "setBackgroundColor:", msg(ns_color(self.pal.accent_wash), "CGColor"))
            elif self.skinned and node.style != DESTRUCTIVE and node.style != PROMINENT and not drawn and not token:
                _ = msg(w, "setContentTintColor:", ns_color(self.pal.ink2) if (tool or inline or icon_only) else self.ink())
            # a button keeps its title whole: at the default 750 a row of them lost to a column's width at the same
            # priority, squeezing one to 11 pt (maccheck's Controls page, GitHub's Mac and the owner's, 2026-10-23)
            _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(760), 0)
            if drawn and node.name != "" and self.surface_at(node.name) >= 0:  # (a role's button is its words and padding wide,
                # as CSS measures it: draw_button's required minimum keeps its title whole, and NSButton's own title inset
                # no longer widens it past the width it prefers: a name link 88 for 83, a link 80 for 75, D-536)
                _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(470), 0)
            if node.align_items == START and not icon_only:  # its content at the leading edge (a sidebar row)
                _ = msg(w, "setAlignment:", 0)  # NSTextAlignmentLeft
                if node.hint != "":
                    _ = msg(w, "setImagePosition:", 7)  # NSImageLeading: icon, then title, from the leading edge
                    if drawn and self.surface_at(node.name) < 0 and image != 0 and not symbol:  # (inside the pill's own padding: the cell put it on its edge)
                        _ = msg(w, "setImage:", svg_icon(node.hint, glyph, Float64(max(c.button_pad - 2, 0))))
        elif node.kind == FIELD:
            # (.secret(): NSSecureTextField, AppKit's masked field, which also keeps the text off the pasteboard)
            w = msg(cls(String("NSSecureTextField") if node.style == FIELD_SECRET else String("NSTextField")), "textFieldWithString:", ns_string(node.text))
            _ = msg(w, "setPlaceholderString:", ns_string(node.hint))
            _ = msg(w, "setDelegate:", self.target)  # controlTextDidChange: as you type
            self.wire(w, i, self_addr, "submit:")  # the action fires on Return
            if self.drawn_controls():  # the look's box around a borderless field (GTK's entry, the web's input)
                _ = msg(w, "setBezeled:", 0)
                _ = msg(w, "setBordered:", 0)
                _ = msg(w, "setDrawsBackground:", 0)
                _ = msg(w, "setFocusRingType:", 1)  # NSFocusRingTypeNone (the box is the field)
                _ = msg(w, "setFont:", look_font(self.look.type.family, 400, self.look.type.body, self.look.type.tabular))
                _ = msg(w, "setTextColor:", self.ink())
                w = self.shell(i, w)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(220))
        elif node.kind == TOGGLE:
            w = msg(cls("NSButton"), "checkboxWithTitle:target:action:", ns_string(node.text), self.target, sel("toggle:"))
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            _ = msg(w, "setState:", node.value)  # NSControlStateValueOn = 1
            if self.skinned:  # (ticked in the theme's accent, as GTK's check:checked)
                _ = msg(w, "setBezelColor:", self.accent())
                _ = msg(w, "setContentTintColor:", self.accent())
            if self.skinned and node.text == "" and self.surface_at("tick-box") >= 0:  # a tick box with no words: the look's (D-510)
                self.draw_tick(w, self.surface_at("tick-box"), node.value != 0)
        elif node.kind == DROPDOWN:
            w = msg(
                msg(cls("NSPopUpButton"), "alloc"),
                "initWithFrame:pullsDown:",
                Float64(0), Float64(0), Float64(160), Float64(28),  # rect as 4 floats (arm64)
                0,  # pop-up, not pull-down
            )
            for o in node.options:
                _ = msg(w, "addItemWithTitle:", ns_string(o))
            _ = msg(w, "selectItemAtIndex:", node.value)
            self.wire(w, i, self_addr, "select:")
            if self.drawn_controls():  # the look's box (GTK's dropdown button, the web's select), its arrows inside
                _ = msg(w, "setBordered:", 0)
                _ = msg(w, "setFont:", look_font(self.look.type.family, 400, self.look.type.body, self.look.type.tabular))
                w = self.shell(i, w)
        elif node.kind == SLIDER:
            w = msg(
                cls("NSSlider"), "sliderWithValue:minValue:maxValue:target:action:",
                Float64(node.value), Float64(0), Float64(100), self.target, sel("slide:"),
            )
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            _ = msg(w, "setContinuous:", 1)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(240))
        elif node.kind == PROGRESS:
            w = new("NSProgressIndicator")
            _ = msg(w, "setStyle:", 0)  # bar
            _ = msg(w, "setIndeterminate:", 0)
            _ = msg(w, "setMinValue:", Float64(0))
            _ = msg(w, "setMaxValue:", Float64(100))
            _ = msg(w, "setDoubleValue:", Float64(node.value))
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(240))
        elif node.kind == DIVIDER:
            w = new("NSBox")
            _ = msg(w, "setBoxType:", 2)  # NSBoxSeparator
            if (self.in_row(i) and not sized) or node.value == DIVIDER_VERTICAL:  # between a row's groups (a toolbar): a 1 pt line across the row, as Mac toolbars have
                # (or Divider(vertical=True) anywhere: it stands up, goal 106 C7)
                # (a 280 pt line each: four of them made omxplorer's window at least 1,554 pt wide, GitHub's Mac, 2026-10-23)
                if not node.sized_width():  # (an upright line the app gave a width keeps it)
                    constrain(w, "widthAnchor", Float64(1))
                if not node.sized_height():  # a control high (the web's .hstack > hr: 28)
                    constrain(w, "heightAnchor", Float64(28))
            else:
                if not sized:  # (the app sized it: its settings decide)
                    prefer(w, "widthAnchor", Float64(280))
                if not node.sized_height():
                    constrain(w, "heightAnchor", Float64(1))
        elif node.kind == CANVAS:
            # A MojoCanvas (an NSImageView whose scrollWheel: is Mojo) showing the app's pixels;
            # pan, pinch and click recognisers call back into it.
            w = msg(msg(cls("MojoPassCanvas" if node.size == 2 else "MojoCanvas"), "alloc"), "initWithFrame:", Float64(0), Float64(0), Float64(320), Float64(240))  # (.passthrough(): presses go under it;
            # .see_through(), size 3: a MojoCanvas, which as an NSImageView keeps the picture's alpha anyway; not run)
            _ = msg(w, "setImageScaling:", 1)  # NSImageScaleAxesIndependently: the pixels fill the view
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            for orientation in range(2):  # its size comes from the layout, never from its picture
                _ = msg(w, "setContentHuggingPriority:forOrientation:", Float32(1), orientation)
                _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(1), orientation)
            if not sized:
                prefer(w, "widthAnchor", Float64(320))
            if not node.sized_height() and self.in_row(i) and self.given_height(self.parents[i]) and (node.fills or self.rt.shown.nodes[self.parents[i]].align_items == STRETCH):
                # stretched down its row it is as tall as the row; the default only counts where nothing else gives a
                # height (at prefer's 480 the 8 pt handle beside omxplorer's Queries pulled the page down to its least
                # height, 351, over the 251 by which the ribbon above keeps its own: 2026-12-31)
                var least = msg(msg(w, "heightAnchor"), "constraintEqualToConstant:", Float64(240))
                _ = msg(least, "setPriority:", Float32(200))
                _ = msg(least, "setActive:", 1)
            elif not node.sized_height():
                prefer(w, "heightAnchor", Float64(240))
            # presses, drags and clicks come from mouseDown:/mouseDragged:/mouseUp: (on_canvas_mouse_*): a pan
            # recognizer began only after the pointer had moved, and pressed where it had moved to, so a drag-select
            # needed a hard press (the owner's Mac, 2026-10-23); pinches and right clicks keep their recognizers
            for kind in [("NSMagnificationGestureRecognizer", "canvasPinch:"), ("NSClickGestureRecognizer", "canvasSecondary:")]:
                var r = msg(msg(cls(kind[0]), "alloc"), "initWithTarget:action:", w, sel(kind[1]))
                if kind[1] == "canvasSecondary:":
                    _ = msg(r, "setButtonMask:", 2)  # the right button: SECONDARY (a context menu)
                _ = msg(w, "addGestureRecognizer:", r)
            # A new size (window resized) wakes the display link.
            _ = msg(w, "setPostsFrameChangedNotifications:", 1)
            _ = msg(msg(cls("NSNotificationCenter"), "defaultCenter"), "addObserver:selector:name:object:", w, sel("canvasResized:"), ns_string("NSViewFrameDidChangeNotification"), w)
            _ = msg(msg(cls("NSNotificationCenter"), "defaultCenter"), "addObserver:selector:name:object:", w, sel("canvasResized:"), ns_string("NSWindowDidChangeBackingPropertiesNotification"), 0)  # another screen scale
            self.canvases.append(AppleCanvas(i, w))
        elif node.kind == IMAGE:
            w = msg(cls("NSImageView"), "imageViewWithImage:", ns_image(node.pixels, node.spacing, node.size))
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(node.spacing))
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
        elif (node.kind == SEGMENTED or node.kind == TABS) and self.skinned and self.look.segments.h > 0:
            w = self.segment_track(i, node.options, node.value, self_addr)
        elif node.kind == SEGMENTED or node.kind == TABS:
            w = msg(cls("NSSegmentedControl"), "segmentedControlWithLabels:trackingMode:target:action:",
                    ns_array(node.options), 0, self.target, sel("segment:"))  # 0 = select one
            _ = msg(w, "setTag:", self.tag(self_addr, i))
            _ = msg(w, "setSelectedSegment:", node.value if node.value >= 0 else -1)  # (-1: no segment selected, goal 106 C7)
            if node.kind == TABS:
                _ = msg(w, "setControlSize:", 3)  # large
        elif node.kind == RADIO:
            w = new("NSStackView")
            _ = msg(w, "setOrientation:", 1)
            _ = msg(w, "setAlignment:", 1)  # leading
            for j in range(len(node.options)):
                var b = msg(cls("NSButton"), "radioButtonWithTitle:target:action:", ns_string(node.options[j]), self.target, sel("radio:"))
                _ = msg(b, "setTag:", self.tag(self_addr, i))
                _ = msg(b, "setState:", 1 if j == node.value else 0)
                _ = msg(w, "addArrangedSubview:", b)
        elif node.kind == TEXTAREA:
            w = msg(cls("NSTextView"), "scrollableTextView")
            var text = msg(w, "documentView")
            _ = msg(text, "setString:", ns_string(node.text))
            _ = msg(text, "setFont:", msg(cls("NSFont"), "systemFontOfSize:", Float64(13)))
            _ = msg(text, "setRichText:", 0)
            _ = msg(text, "setIdentifier:", ns_string(String(self.tag(self_addr, i))))  # NSTextView has no tag
            _ = msg(text, "setDelegate:", self.target)  # textDidChange:
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(320))
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
            self.widgets[i] = text
        elif node.kind == ALERT:
            # Shown on the next run-loop turn (not inside the event that asked for it).
            _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("showAlert:"), ns_number(self.tag(self_addr, i)), Float64(0))
            w = new("NSView")  # nothing in the layout itself
        elif node.kind == NAVBAR:
            w = new("NSStackView")
            _ = msg(w, "setOrientation:", 0)
            _ = msg(w, "setSpacing:", Float64(8))
            if node.msg != 0:
                var back = msg(cls("NSButton"), "buttonWithTitle:target:action:", ns_string("‹ Back"), self.target, sel("tap:"))
                _ = msg(back, "setTag:", self.tag(self_addr, i))
                _ = msg(w, "addArrangedSubview:", back)
            var title = msg(cls("NSTextField"), "labelWithString:", ns_string(node.text))
            _ = msg(title, "setFont:", msg(cls("NSFont"), "boldSystemFontOfSize:", Float64(17)))
            _ = msg(w, "addArrangedSubview:", title)
        elif node.kind == DATE:
            w = new("NSDatePicker")
            _ = msg(w, "setDatePickerStyle:", 0)  # text field and stepper
            _ = msg(w, "setDatePickerElements:", 0x00E0)  # year, month, day
            _ = msg(w, "setDateValue:", ns_date(node.text))
            self.wire(w, i, self_addr, "date:")
        elif node.kind == ICON and node.text == "app-logo" and self.rt.app.logo() != "":
            # the app's mark: NSImage reads SVG itself (macOS 14+); a symbol stands in if it can't
            var svg = self.rt.app.logo()
            var bytes = List[UInt8](svg.as_bytes())
            var logo = msg(msg(cls("NSImage"), "alloc"), "initWithData:", ns_data(bytes))
            if logo == 0:
                self.report.note("app-logo: NSImage can't read the SVG")
                logo = msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string("square.grid.2x2"), 0)
            _ = msg(logo, "setSize:", Float64(node.size), Float64(node.size))
            w = msg(cls("NSImageView"), "imageViewWithImage:", logo)
            constrain(w, "widthAnchor", Float64(node.size))
            constrain(w, "heightAnchor", Float64(node.size))
        elif node.kind == ICON:
            # mojoui's Lucide drawing (what GTK and the web show) in a box its size; an SF Symbol for a name it hasn't
            var drawing = svg_icon(node.text, Float64(node.size)) if node.size > 0 else 0
            if drawing != 0:
                w = msg(cls("NSImageView"), "imageViewWithImage:", drawing)
                constrain(w, "widthAnchor", Float64(node.size))
                constrain(w, "heightAnchor", Float64(node.size))
            else:
                var image = msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string(sf_symbol(node.text)), 0)
                w = msg(cls("NSImageView"), "imageViewWithImage:", image)
                var config = msg(cls("NSImageSymbolConfiguration"), "configurationWithPointSize:weight:", Float64(node.size), Float64(0))
                _ = msg(w, "setSymbolConfiguration:", config)
            _ = msg(w, "setContentTintColor:", msg(cls("NSColor"), "controlAccentColor"))
        elif node.kind == GRID:
            w = new("NSStackView")
            _ = msg(w, "setOrientation:", 1)
            _ = msg(w, "setSpacing:", Float64(node.spacing))
            self.grid_items(i, w, 0, self_addr)
        elif node.kind == LAZYLIST:
            var table = new("NSTableView")
            var column = msg(msg(cls("NSTableColumn"), "alloc"), "initWithIdentifier:", ns_string("rows"))
            _ = msg(column, "setWidth:", Float64(320))
            _ = msg(table, "addTableColumn:", column)
            _ = msg(table, "setHeaderView:", 0)
            _ = msg(table, "setRowHeight:", Float64(node.spacing - 4))
            _ = msg(table, "setUsesAlternatingRowBackgroundColors:", 1)
            _ = msg(table, "setTag:", self.tag(self_addr, i))
            _ = msg(table, "setDataSource:", self.target)  # rows are asked for as they scroll into view
            _ = msg(table, "setTarget:", self.target)
            _ = msg(table, "setAction:", sel("rowTap:"))
            w = new("NSScrollView")
            _ = msg(w, "setHasVerticalScroller:", 1)
            _ = msg(w, "setDocumentView:", table)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(340))
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
            self.widgets[i] = table
        elif node.kind == BOARD:
            # A scroll view over a flipped content view (y runs down, as on every other host) where each child sits
            # at its own place; a child drags by a pan (the Board's on_move).
            w = top_scroll_view(True)
            _ = msg(w, "setDrawsBackground:", 0)
            var content = msg(msg(cls("MojoBoardView"), "alloc"), "initWithFrame:", Float64(0), Float64(0), Float64(node.spacing), Float64(node.size))
            _ = msg(w, "setDocumentView:", content)
            for k in range(len(node.children)):
                var c = node.children[k]
                var cn = self.rt.shown.nodes[c].copy()  # (copy: building the child mutates self)
                var look_at = self.surface_at(cn.name) if cn.name != "" else -1
                var boxed = look_at >= 0 and self.look.surfaces[look_at].pad_top >= 0
                self.boxed = c if boxed else -1
                var child = self.build(c, self_addr)
                self.boxed = -1
                _ = msg(child, "setTranslatesAutoresizingMaskIntoConstraints:", 1)
                var placed = child
                if boxed:
                    # a Board's object wears its content's tag, as on GTK and the web: the role's box at the object's
                    # place, its content inside the role's padding (the web's .object[data-tag=table] and its view)
                    var sf = self.look.surfaces[look_at].copy()
                    placed = new("MojoBoardView")
                    # its size first: the clip and the content follow the box's size changes, and grown from 0 × 0 they
                    # came out twice the box (the table's content 2144 × 694 in a 1084 × 358 box; Mac, 2026-10-25)
                    _ = msg(placed, "setFrame:", Float64(cn.x), Float64(cn.y), Float64(cn.w), Float64(cn.h))
                    self.paint_surface(placed, look_at, False)
                    var clip = new("MojoBoardView")  # (the object clips its content, as the web's .object: overflow hidden; its shadow stays)
                    _ = msg(clip, "setFrame:", Float64(0), Float64(0), Float64(cn.w), Float64(cn.h))
                    _ = msg(clip, "setAutoresizingMask:", 18)  # width and height follow the box
                    _ = msg(clip, "setWantsLayer:", 1)
                    _ = msg(msg(clip, "layer"), "setMasksToBounds:", 1)
                    _ = msg(msg(clip, "layer"), "setCornerRadius:", Float64(max(sf.radius_top, 0)))
                    # inside the role's padding, filling what's left (it ran 12 pt past the box's right edge, cut there)
                    _ = msg(child, "setFrame:", Float64(sf.pad_x), Float64(sf.pad_top), Float64(cn.w - 2 * sf.pad_x), Float64(cn.h - sf.pad_top - sf.pad_bottom))
                    _ = msg(child, "setAutoresizingMask:", 18)
                    _ = msg(clip, "addSubview:", child)
                    _ = msg(placed, "addSubview:", clip)
                    _ = msg(placed, "setTranslatesAutoresizingMaskIntoConstraints:", 1)
                    self.objects[c] = placed
                _ = msg(placed, "setFrame:", Float64(cn.x), Float64(cn.y), Float64(cn.w), Float64(cn.h))
                if node.text.startswith("clips"):  # (a tiled Board or a free canvas, goal 78: the resize grip in the corner that drags, as GTK's and the web's)
                    _ = msg(placed, "addSubview:", make_grip(cn.w, cn.h, self.pal.ink3, (msg(placed, "isFlipped") & 0xFF) != 0))
                _ = msg(placed, "setIdentifier:", ns_string(String(self.tag(self_addr, c))))
                _ = msg(content, "addSubview:", placed)
                if node.msg != 0:  # on_move: drag it (by anywhere on it; the title strip in practice)
                    var pan = msg(msg(cls("NSPanGestureRecognizer"), "alloc"), "initWithTarget:action:", self.target, sel("boardPan:"))
                    _ = msg(placed, "addGestureRecognizer:", pan)
            if not sized:
                prefer(w, "widthAnchor", Float64(min(node.spacing, 760)))
            if not node.sized_height():
                prefer(w, "heightAnchor", Float64(min(node.size, 480)))
        elif node.kind == OVERLAY:
            w = new("NSView")
            for k in range(len(node.children)):
                var c = node.children[k]
                var child = self.build(c, self_addr)
                _ = msg(child, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
                _ = msg(w, "addSubview:", child)
                if k == 0:  # the base fills the overlay
                    for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                elif self.rt.shown.nodes[c].fills and self.rt.shown.nodes[c].grows:  # a layer that covers the whole overlay (.fill().grow(): the Stage's TV box, mojoui.orb.RimView, the cloud frame), as GTK's (D-7893)
                    for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                elif self.rt.shown.nodes[c].x == STRETCH:  # a band (.pin(STRETCH, START or END)): the whole width at an edge, no margin (mojoui.stage's TV, D-6711)
                    for anchor in ["leadingAnchor", "trailingAnchor", "bottomAnchor" if self.rt.shown.nodes[c].y == END else "topAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                else:  # an island: pinned to an edge or corner, 12 pt in (AppKit's y runs up: END is the bottom)
                    var pin = self.rt.shown.nodes[c].copy()
                    if self.skinned:
                        _ = msg(child, "setWantsLayer:", 1)
                        _ = msg(msg(child, "layer"), "setBackgroundColor:", msg(ns_color(self.pal.card), "CGColor"))
                        _ = msg(msg(child, "layer"), "setCornerRadius:", Float64(6))
                    if pin.x == START:
                        _ = msg(msg(msg(child, "leadingAnchor"), "constraintEqualToAnchor:constant:", msg(w, "leadingAnchor"), Float64(12)), "setActive:", 1)
                    elif pin.x == END:
                        _ = msg(msg(msg(child, "trailingAnchor"), "constraintEqualToAnchor:constant:", msg(w, "trailingAnchor"), Float64(-12)), "setActive:", 1)
                    else:
                        _ = msg(msg(msg(child, "centerXAnchor"), "constraintEqualToAnchor:", msg(w, "centerXAnchor")), "setActive:", 1)
                    if pin.y == END:
                        _ = msg(msg(msg(child, "bottomAnchor"), "constraintEqualToAnchor:constant:", msg(w, "bottomAnchor"), Float64(-12)), "setActive:", 1)
                    else:
                        _ = msg(msg(msg(child, "topAnchor"), "constraintEqualToAnchor:constant:", msg(w, "topAnchor"), Float64(12)), "setActive:", 1)
            if not sized:
                prefer(w, "widthAnchor", Float64(320))
            if not node.sized_height():
                prefer(w, "heightAnchor", Float64(240))
        elif node.kind == MENUBAR:
            self.install_menubar(i, self_addr)  # the system menu bar (D-150); nothing in the layout
            self.has_menubar = True
            w = new("NSView")
            for c in node.children:  # (menus and items keep their nodes; nothing to lay out)
                self.widgets[c] = 0
        elif node.kind == MENU and node.style == 0:
            w = new("NSView")  # (lives in the menu bar: see MENUBAR)
        elif node.kind == MENU:  # a context menu: a popover of its items at the right-click point
            self.show_popover(i, self.item_rows(node.children, self_addr), self_addr)
            w = new("NSView")
        elif node.kind == ITEM:
            w = new("NSView")
        elif node.kind == POPOVER:
            var column = new("NSStackView")
            _ = msg(column, "setOrientation:", 1)
            _ = msg(column, "setAlignment:", 5)
            _ = msg(column, "setSpacing:", Float64(8))
            if node.hint != "":
                var head = msg(cls("NSTextField"), "labelWithString:", ns_string(node.hint))
                _ = msg(head, "setFont:", look_font(self.look.type.family, 600, self.look.type.body, self.look.type.tabular) if self.skinned else msg(cls("NSFont"), "boldSystemFontOfSize:", Float64(13)))  # (the web's .popover-title: 13, 600)
                if self.skinned:
                    _ = msg(head, "setTextColor:", self.ink())
                _ = msg(column, "addArrangedSubview:", head)
            for c in node.children:
                _ = msg(column, "addArrangedSubview:", self.build(c, self_addr))
            self.show_popover(i, column, self_addr)
            w = new("NSView")
        elif node.kind == DIALOG:
            var content = new("NSStackView")
            _ = msg(content, "setOrientation:", 1)
            _ = msg(content, "setAlignment:", 5)
            for c in node.children:
                _ = msg(content, "addArrangedSubview:", self.build(c, self_addr))
            self.show_sheet(i, content, self_addr)
            w = new("NSView")
        elif node.kind == TOAST:
            if self.toast != 0 and self.toast_text == node.text:  # the same toast, still up: keep it
                _ = msg(self.toast, "setIdentifier:", ns_string(String(self.tag(self_addr, i))))
            else:
                if self.toast != 0:
                    _ = msg(self.toast, "removeFromSuperview")
                self.toast = make_toast(node.text, node.options[0] if len(node.options) > 0 else String(""), self.tag(self_addr, i), self.target, self.pal)
                self.toast_text = node.text
                _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("toastTimeout:"), ns_number(self.tag(self_addr, i)), Float64(node.size if node.size > 0 else 6))
            self.toast_claimed = True
            self.widgets[i] = self.toast
            w = new("NSView")
        elif node.kind == SPACER or node.kind == ROUTE:  # (a Route is state here: no URL)
            w = new("NSView")
        elif node.kind == TABLE:  # rows of cells wearing the look's table roles; fit_tables() shares the width as the web's <table> does
            w = new("NSStackView")
            _ = msg(w, "setOrientation:", 1)
            _ = msg(w, "setSpacing:", Float64(0))
            _ = msg(w, "setAlignment:", 5)  # leading
            var cols = max(node.value, 1)
            var row = 0
            for k in range(len(node.children)):
                var r = k // cols
                var col = k % cols
                if col == 0:
                    row = new("NSStackView")
                    _ = msg(row, "setOrientation:", 0)
                    _ = msg(row, "setSpacing:", Float64(0))
                    _ = msg(row, "setAlignment:", 3)  # top: each cell is the row's height
                    _ = msg(w, "addArrangedSubview:", row)
                    _ = msg(msg(msg(row, "widthAnchor"), "constraintEqualToAnchor:", msg(w, "widthAnchor")), "setActive:", 1)
                var c = node.children[k]
                var child = self.build(c, self_addr)
                var num = col < node.hint.byte_length() and String(node.hint[byte=col]) == "R"
                var ck = self.rt.shown.nodes[c].kind
                if ck == TOGGLE and self.rt.shown.nodes[c].text == "" and self.skinned:  # (a table's tick box: the table's size, D-510)
                    var tk = self.surface_at("tick-box-table-compact" if node.style == 2 else "tick-box-table")
                    if tk >= 0 and self.widgets[c] != 0:
                        self.draw_tick(self.widgets[c], tk, self.rt.shown.nodes[c].value != 0)
                var cell = new("NSStackView")
                _ = msg(cell, "setOrientation:", 0)
                _ = msg(cell, "setSpacing:", Float64(0))
                _ = msg(cell, "setAlignment:", 10)  # centre Y
                _ = msg(cell, "setDistribution:", 0)  # fill: the cell's view across it (a block in a <td>); gravity areas left a name its own width (run 40288990159)
                var keeps = ck == BUTTON or ck == TOGGLE  # (a button or a tick box keeps its width at its side; the rest fill, as a block in a <td>)
                if keeps and num:
                    _ = msg(cell, "addArrangedSubview:", flexible_spacer(False))
                _ = msg(cell, "addArrangedSubview:", child)
                if keeps and not num:
                    _ = msg(cell, "addArrangedSubview:", flexible_spacer(False))
                if ck == VSTACK or ck == DRAG or ck == DROP:  # (a column in a cell is its own height, centred, as a block in a <td>: the cell's 250 pins
                    hug(child, Float32(750), True)  # stood a model's name cell 44 high for 37, D-542)
                if not keeps:
                    hug(child, Float32(1), False)
                var role = String("table-head") if r == 0 else String("table-cell")
                var sk = self.surface_at(role)
                if r > 0 and r - 1 < node.text.byte_length() and String(node.text[byte = r - 1]) == "1" and self.surface_at("table-selected") >= 0:
                    sk = self.surface_at("table-selected")
                # a dense table's cells wear the dense roles over it, as the web's: their padding and rules (on a phone the
                # compact ones; a snug column's cells table-dense-snug); their words on one line, cut, but in a column that
                # wraps ("W") (D-493)
                var lim = node.options[col] if col < len(node.options) else String("")
                var dense = node.style == 1 or node.style == 2
                var over = -1
                if dense:
                    var compact = node.style == 2
                    var snug = r > 0 and not lim.startswith("T") and lim.endswith("S")
                    var name = ("table-dense-compact-" if compact else "table-dense-") + ("head" if r == 0 else ("snug" if snug else "cell"))
                    over = self.surface_at(name)
                    if over < 0:
                        over = self.surface_at("table-dense-head" if r == 0 else ("table-dense-snug" if snug else "table-dense-cell"))
                    if lim != "W":
                        self.one_line_words(c)
                if sk >= 0:
                    self.paint_surface(cell, sk, True, over)
                else:
                    _ = msg(cell, "setEdgeInsets:", Float64(9), Float64(16), Float64(9), Float64(16))
                if ck == TEXT and (msg(child, "isKindOfClass:", cls("NSTextField")) & 0xFF) != 0:
                    if self.rt.shown.nodes[c].name == "":  # (its words in the role's type: the head's caps, a figure's mono)
                        var tk = self.surface_at("table-num") if num and r > 0 and self.surface_at("table-num") >= 0 else self.surface_at(role)
                        if tk >= 0:
                            self.restyle_label(child, self.label_text(c, self.rt.shown.nodes[c].text), tk)
                    _ = msg(child, "setAlignment:", 2 if num else 0)  # NSTextAlignmentRight / Left
                _ = msg(row, "addArrangedSubview:", cell)
                hold_insets(cell)
                _ = msg(msg(msg(cell, "heightAnchor"), "constraintEqualToAnchor:", msg(row, "heightAnchor")), "setActive:", 1)
                var wc = 0
                if col < cols - 1:
                    wc = msg(msg(cell, "widthAnchor"), "constraintEqualToConstant:", Float64(80))
                    _ = msg(wc, "setPriority:", Float32(999))
                    _ = msg(wc, "setActive:", 1)
                else:
                    hug(cell, Float32(1), False)
                self.tcells.append((w, cell, wc, col, c))
        elif node.kind == SCROLL:
            w = top_scroll_view(False)
            _ = msg(w, "setDrawsBackground:", 0)
            var content = self.build(node.children[0], self_addr)
            _ = msg(content, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            var clip = msg(w, "contentView")
            ref inner = self.rt.shown.nodes[node.children[0]]
            # a content narrower than the clip (a column at its widest) sits in its middle, as the web's .scroll centres
            # it (align-items: center): in a document view as wide as the clip (the clip scrolls to its document's
            # origin, so a centred document sat at the left again, run 40294665922), the content centred in it (D-504)
            var doc = content
            if inner.max_w != 0 or inner.w != 0:
                doc = new("NSView")
                _ = msg(doc, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
                _ = msg(doc, "addSubview:", content)
                for anchor in ["topAnchor", "bottomAnchor", "centerXAnchor"]:
                    _ = msg(msg(msg(content, anchor), "constraintEqualToAnchor:", msg(doc, anchor)), "setActive:", 1)
                _ = msg(msg(msg(content, "widthAnchor"), "constraintLessThanOrEqualToAnchor:", msg(doc, "widthAnchor")), "setActive:", 1)
                var full = msg(msg(content, "widthAnchor"), "constraintEqualToAnchor:", msg(doc, "widthAnchor"))
                _ = msg(full, "setPriority:", Float32(494))  # (up to its widest: its own max-width is required)
                _ = msg(full, "setActive:", 1)
            var own = self.surface_at(node.name) if node.name != "" else -1
            if doc == content and own >= 0 and self.look.surfaces[own].pad_top >= 0:  # its role's padding inside what scrolls,
                ref sf = self.look.surfaces[own]  # as the web's padding on a scrolling element (the notebook's aside, D-528)
                doc = new("NSView")
                _ = msg(doc, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
                _ = msg(doc, "addSubview:", content)
                var left = Float64(sf.pad_left if sf.pad_left >= 0 else sf.pad_x)
                var right = Float64(sf.pad_right if sf.pad_right >= 0 else sf.pad_x)
                _ = msg(msg(msg(content, "topAnchor"), "constraintEqualToAnchor:constant:", msg(doc, "topAnchor"), Float64(sf.pad_top)), "setActive:", 1)
                _ = msg(msg(msg(content, "leadingAnchor"), "constraintEqualToAnchor:constant:", msg(doc, "leadingAnchor"), left), "setActive:", 1)
                _ = msg(msg(msg(doc, "trailingAnchor"), "constraintEqualToAnchor:constant:", msg(content, "trailingAnchor"), right), "setActive:", 1)
                _ = msg(msg(msg(doc, "bottomAnchor"), "constraintEqualToAnchor:constant:", msg(content, "bottomAnchor"), Float64(max(sf.pad_bottom, 0))), "setActive:", 1)
            _ = msg(w, "setDocumentView:", doc)
            for anchor in ["topAnchor", "leadingAnchor", "widthAnchor"]:
                var pin = msg(msg(doc, anchor), "constraintEqualToAnchor:", msg(clip, anchor))
                if anchor == "widthAnchor":  # (content the app made wider is cut off at the edge: it never widens the window)
                    _ = msg(pin, "setPriority:", Float32(495))  # below NSLayoutPriorityWindowSizeStayPut (500), above a wrapping label (490)
                _ = msg(pin, "setActive:", 1)
            if not node.sized_height() and node.size > 0:
                constrain(w, "heightAnchor", Float64(node.size))
            elif not node.sized_height() and not self.in_row(i):  # height 0, not growing down: as tall as its content, as the web's .scroll with no
                # max-height (a required 0 collapsed the notebook's document layout to nothing: run 40299704650, D-508);
                # above a column's 750 hugging, below what the window holds
                var tall = msg(msg(w, "heightAnchor"), "constraintEqualToAnchor:", msg(doc, "heightAnchor"))
                _ = msg(tall, "setPriority:", Float32(751))
                _ = msg(tall, "setActive:", 1)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(320))
            if node.value == 1:
                self.pinned.append(i)
        else:  # (a Draggable and a WebFrame show their one child; a DropTarget with on_file takes files from Finder, D-8908)
            var takes_files = node.kind == DROP and node.msg2 != 0
            w = new("MojoDrop") if takes_files else new("NSStackView")
            if takes_files:
                drop_setup(w, self_addr)
            var vertical = node.kind == VSTACK or node.kind == DRAG or node.kind == DROP or node.kind == EMBED or node.kind == WEBCOMP
            _ = msg(w, "setOrientation:", 1 if vertical else 0)
            # across its axis a stack is as wide (tall) as its widest view: it hugs loosely, so a row of buttons is never
            # squeezed to a narrower row's width (maccheck's Delete button, 11 pt, GitHub's Mac, 2026-10-23)
            _ = msg(w, "setHuggingPriority:forOrientation:", Float32(250), 0 if vertical else 1)
            # along it, its views' own length, as a GTK box that isn't told to expand (a growing stack: hug() sets 1)
            _ = msg(w, "setHuggingPriority:forOrientation:", Float32(750), 1 if vertical else 0)
            _ = msg(w, "setSpacing:", Float64(node.spacing))
            if node.pad_v != 0 or node.pad_h != 0:  # padding = the stack's own edge insets
                _ = msg(w, "setEdgeInsets:", Float64(node.pad_v), Float64(node.pad_h), Float64(node.pad_v), Float64(node.pad_h))
            if vertical and node.style != 0:  # a Card: a raised panel (tinted for a warning or a success)
                var tint = self.pal.card if self.skinned else UInt32(0)
                if node.style == CARD_WARN:
                    tint = mix(self.pal.card, self.pal.warn, 0.09)
                elif node.style == CARD_GOOD:
                    tint = mix(self.pal.card, self.pal.good, 0.08)
                _ = msg(w, "setWantsLayer:", 1)
                _ = msg(msg(w, "layer"), "setBackgroundColor:", msg(ns_color(tint) if self.skinned else msg(cls("NSColor"), "controlBackgroundColor"), "CGColor"))
                _ = msg(msg(w, "layer"), "setCornerRadius:", Float64(6 if self.skinned else 10))
                # (a Card pads 16 unless the app says otherwise: Card.padding(0) has no insets, as GTK's .card, and its stretched
                # views span it; its old 12 | 14 here left them 28 pt wider than its inside, D-10705, D-10730)
            var look_at = self.surface_at(node.name) if node.name != "" and i != self.boxed else -1  # (a boxed Board child: its box wears it)
            var insets = self.stack_insets(i, look_at)
            if look_at >= 0:  # a framework role the theme's look shapes (the toolbar's island, the inspector's panel)
                var own_pad = node.pad_v == 0 and node.pad_h == 0
                self.paint_surface(w, look_at, own_pad)
                if node.w > 0 and node.h > 0:  # a fixed size (a dot): its corners at most half of it now
                    var r = max(self.look.surfaces[look_at].radius_top, self.look.surfaces[look_at].radius_bottom)
                    _ = msg(msg(w, "layer"), "setCornerRadius:", min(Float64(r), Float64(min(node.w, node.h)) / 2))
            elif self.skinned and (node.name == "toolbar" or node.name == "status-bar" or node.name == "menubar"):  # the chrome band
                _ = msg(w, "setWantsLayer:", 1)
                _ = msg(msg(w, "layer"), "setBackgroundColor:", msg(ns_color(self.pal.chrome), "CGColor"))
            self.stack_children(i, w, vertical, look_at, insets[0], insets[1], self_addr)
        if node.kind == WEBCOMP:  # its widget in a WKWebView of its own (kept across rebuilds), else `instead`
            self.place_webview(i, w, self_addr)
        if self.widgets[i] == 0:  # (some branches already stored an inner control)
            self.widgets[i] = w
        var outer = self.apply_layout(i, w)
        if i < len(self.outers):
            self.outers[i] = outer
        return outer

    def grid_items(mut self, i: Int, w: Int, start: Int, self_addr: Int):
        """Grid node i's items from `start` on into its column w (rows of NSStackViews): a whole build gives 0; a partial
        rebuild whose grid only gained items at its end gives the count it had (D-10716): those stay where they are."""
        var node = self.rt.shown.nodes[i].copy()  # (copy: building items mutates self)
        var row = 0
        var fitted = node.style == 1
        var col_gap = node.spacing
        var gk = self.surface_at(node.name) if node.name != "" else -1
        if gk >= 0 and self.look.surfaces[gk].column_gap >= 0:  # (a role's column gap, the web's column-gap: D-495)
            col_gap = self.look.surfaces[gk].column_gap
        var firsts = List[Int]()  # (fitted: the first row's holders, one per column)
        var shares = List[Float64]()  # (column shares, Grid(shares=[52, 48]): the web's fr columns, D-535)
        var share_sum = Float64(0)
        if not fitted:
            for v in node.options:
                var f = Float64(1)
                try:
                    f = Float64(max(Int(v), 1))
                except:
                    f = 1
                shares.append(f)
                share_sum += f
        var shared = len(shares) == node.value and share_sum > 0
        if start > 0:  # (items added after the ones it has: the last row goes on, a fitted grid's first row sets the columns)
            var rows = msg(w, "arrangedSubviews")
            var nrows = msg(rows, "count")
            if nrows > 0 and start % node.value != 0:
                row = msg(rows, "lastObject")
            if fitted and nrows > 0:
                var holders = msg(msg(rows, "objectAtIndex:", 0), "arrangedSubviews")
                for q in range(min(msg(holders, "count"), node.value - 1)):
                    firsts.append(msg(holders, "objectAtIndex:", q))
        for k in range(start, len(node.children)):
            if k % node.value == 0:
                row = new("NSStackView")
                _ = msg(row, "setOrientation:", 0)
                _ = msg(row, "setDistribution:", 0 if fitted or shared else 1)  # fitted, shared: by the constraints below; else fill equally
                _ = msg(row, "setSpacing:", Float64(col_gap))
                _ = msg(w, "addArrangedSubview:", row)
                # every row spans the grid, its columns equal (as GTK's homogeneous grid): a row of its own size sat
                # centred, so the Report's chart tile was half as wide as the tiles above it (GitHub's Mac, 2026-10-23)
                # (priority 999: strictly above HOLD_SIZE=990 and hugging/resistance 740-760, avoids Cassowary required-equality pivots)
                var rw = msg(msg(row, "widthAnchor"), "constraintEqualToAnchor:", msg(w, "widthAnchor"))
                _ = msg(rw, "setPriority:", Float32(999))
                _ = msg(rw, "setActive:", 1)
            var c = node.children[k]
            var item = self.outers[c] if self.relaying and c < len(self.outers) and self.outers[c] != 0 else self.build(c, self_addr)  # (a kept item put back as it is)
            if not fitted:
                _ = msg(row, "addArrangedSubview:", item)
                if shared:  # (each column its share of the row less the gaps; the last the rest, as fit_shares on GTK)
                    var col_k = k % node.value
                    if col_k < node.value - 1:
                        var part = shares[col_k] / share_sum
                        var c3 = msg(msg(item, "widthAnchor"), "constraintEqualToAnchor:multiplier:constant:", msg(row, "widthAnchor"), part, -Float64(col_gap * (node.value - 1)) * part)
                        _ = msg(c3, "setActive:", 1)
                    else:
                        hug(item, Float32(1), False)
                    # (its cells as tall as their row, as a table's: a value beside a key on two lines, D-538)
                    _ = msg(msg(msg(item, "heightAnchor"), "constraintEqualToAnchor:", msg(row, "heightAnchor")), "setActive:", 1)
                continue
            # fitted (a definition list): every column but the last as wide as its widest item, the last the rest;
            # each item its own width from the column's start, centred down (the web's grid-template-columns:
            # max-content … minmax(0, 1fr), justify-items: start, align-items: center; GTK's place_in_grid, D-495)
            var col = k % node.value
            var holder = new("NSStackView")
            _ = msg(holder, "setOrientation:", 0)
            _ = msg(holder, "setSpacing:", Float64(0))
            _ = msg(holder, "setAlignment:", 10)  # centre Y
            var at_end = node.hint == "E" and col == node.value - 1  # (Grid(end=True): the last column's items at its trailing edge, D-535)
            if at_end and not self.rt.shown.nodes[node.children[k]].fills:
                _ = msg(holder, "addArrangedSubview:", flexible_spacer(False))
            _ = msg(holder, "addArrangedSubview:", item)
            if self.rt.shown.nodes[node.children[k]].fills:
                hug(item, Float32(1), False)
            elif not at_end:
                _ = msg(holder, "addArrangedSubview:", flexible_spacer(False))
            _ = msg(row, "addArrangedSubview:", holder)
            if col == node.value - 1:
                hug(holder, Float32(1), False)  # (the last column takes the rest)
                continue
            if self.rt.shown.nodes[node.children[k]].kind == TEXT:  # (a key column is as wide as its widest words, never
                # wrapped: the web's max-content, GTK's D-484; a wrapping label's 490 lost to the holder's 740, D-538)
                _ = msg(item, "setContentCompressionResistancePriority:forOrientation:", Float32(750), 0)
                for q in range(len(self.wraps)):
                    if self.wraps[q] == item:
                        self.wraps[q] = 0
                _ = msg(item, "setMaximumNumberOfLines:", 1)
            hug(holder, Float32(740), False)  # (tight round its widest item: below a label's 750 resistance)
            if col >= len(firsts):
                firsts.append(holder)
            else:
                _ = msg(msg(msg(holder, "widthAnchor"), "constraintEqualToAnchor:", msg(firsts[col], "widthAnchor")), "setActive:", 1)

    def stack_insets(self, i: Int, look_at: Int) -> Tuple[Int, Int]:
        """What a filling child of stack node i leaves across and down, both sides together: the view's padding, or its
        look role's (look_at) when it has none of its own."""
        ref node = self.rt.shown.nodes[i]
        if look_at >= 0 and node.pad_v == 0 and node.pad_h == 0 and self.look.surfaces[look_at].pad_top >= 0:
            ref ps = self.look.surfaces[look_at]
            return ((ps.pad_left if ps.pad_left >= 0 else ps.pad_x) + (ps.pad_right if ps.pad_right >= 0 else ps.pad_x), ps.pad_top + ps.pad_bottom)
        return (2 * node.pad_h, 2 * node.pad_v)

    def stack_children(mut self, i: Int, w: Int, vertical: Bool, look_at: Int, inset_x: Int, inset_y: Int, self_addr: Int):
        """Stack node i's children into its NSStackView w, with what their places need (justify, growing, spacers, a
        Divider's room, stretch). Its own look is already on w (build). While relaying (update_part), a child that kept its
        view (outers) is put back instead of built again, and its own constraints aren't added twice."""
        var node = self.rt.shown.nodes[i].copy()  # (copy: building children mutates self)
        var taken = List[Int]()  # (relaying: the views the stack had, kept alive until they're back in it or let go)
        if self.relaying:
            # every view out of the stack (with them go the constraints between them and the stack, and between them);
            # what the children need is added again below, the kept ones put back as they are (D-10716)
            var views = msg(w, "arrangedSubviews")
            for k in range(msg(views, "count")):
                taken.append(msg(msg(views, "objectAtIndex:", k), "retain"))
            for v in taken:
                _ = msg(w, "removeArrangedSubview:", v)  # (a hidden view is arranged but not a subview: both)
                _ = msg(v, "removeFromSuperview")
            _ = msg(w, "setDistribution:", -1)  # NSStackViewDistributionGravityAreas, the default: the children decide again
        # align → NSStackView alignment (NSLayoutAttribute); STRETCH = per-child constraints below
        var align = 9 if vertical else 10  # centre X / centre Y
        if node.align_items == START:
            align = 5 if vertical else 3  # leading / top
        elif node.align_items == END:
            align = 6 if vertical else 4  # trailing / bottom
        elif node.align_items == STRETCH:  # every view is stretched below; placed from the leading (top) inset, as
            # NSStackView centres a stretched view in its whole bounds: a frame padded 0 above and 14 below put its
            # card 7 pt low and everything under it (D-505)
            var centred = False  # (a view held to its widest is centred on the stack: keep the centre then)
            for c in node.children:
                if self.rt.shown.nodes[c].max_w != 0:
                    centred = True
            if not centred:
                align = 5 if vertical else 3
        _ = msg(w, "setAlignment:", align)
        # justify → distribution (BETWEEN) or flexible spacers (START, CENTER, END), all native
        var grows = False
        var spacers = False  # a Spacer takes the free space along its stack, as GTK's expanding one (it sat 0 pt tall
        for c in node.children:  # and the status bar floated mid-window, GitHub's Mac, 2026-10-23)
            grows = grows or self.rt.shown.nodes[c].grows or (not vertical and self.rt.shown.nodes[c].kind == TABLE)
            spacers = spacers or self.rt.shown.nodes[c].kind == SPACER
        if node.justify_items == BETWEEN:
            _ = msg(w, "setDistribution:", 3)  # NSStackViewDistributionEqualSpacing
        elif grows or spacers or node.justify_items != 0:
            _ = msg(w, "setDistribution:", 0)  # fill: the lowest-hugging view takes the free space
        var lead = 0
        if (node.justify_items == CENTER or node.justify_items == END) and not grows and not spacers:  # a growing child (or a Spacer) takes it all
            lead = flexible_spacer(vertical)
            _ = msg(w, "addArrangedSubview:", lead)
        var first_spacer = 0
        var all_grow = not vertical and len(node.children) > 1  # a row whose views all grow shares its width equally
        for c in node.children:  # (the web's flex: 1 1 0, GTK's homogeneous box, D-447; the Mac gave each its content, D-506)
            all_grow = all_grow and self.rt.shown.nodes[c].grows and self.rt.shown.nodes[c].w == 0
        var first_grow = 0
        var before = lead  # (the view before this one in the stack: a Divider's room goes after it)
        var built = List[Int]()
        var ended = False  # (a view at the row's end took the free room before it: no room after the views)
        var again_at = List[Bool]()  # (per child: a kept view put back, not built)
        for c in node.children:
            var again = self.relaying and c < len(self.outers) and self.outers[c] != 0
            var child = self.outers[c] if again else self.build(c, self_addr)
            again_at.append(again)
            built.append(child if self.rt.shown.nodes[c].kind != SPACER else 0)
            var end_role = self.surface_at(self.rt.shown.nodes[c].name) if self.rt.shown.nodes[c].name != "" else -1
            if not vertical and not grows and not spacers and end_role >= 0 and self.look.surfaces[end_role].ends_row:
                # (the room before it: the web's margin-left auto, GTK's hexpand + END, D-529)
                ended = True
                var room_before = flexible_spacer(False)
                _ = msg(w, "setDistribution:", 0)
                _ = msg(w, "addArrangedSubview:", room_before)
                _ = msg(w, "setCustomSpacing:afterView:", Float64(0), room_before)
            _ = msg(w, "addArrangedSubview:", child)
            ref cn = self.rt.shown.nodes[c]
            if cn.kind == DIVIDER and not (cn.sized_width() if not vertical else cn.sized_height()):
                # a Divider keeps its room each side, as the web's hr: the look's (D-490: below 0 none), else 4 pt above and below
                # in a column, 6 pt beside it in a row (D-440)
                var own = self.look.controls.divider_gap if vertical else self.look.controls.divider_side
                var room = Float64(node.spacing + (max(own, 0) if own != 0 else (4 if vertical else 6)))
                if before != 0:
                    _ = msg(w, "setCustomSpacing:afterView:", room, before)
                _ = msg(w, "setCustomSpacing:afterView:", room, child)
            before = child
            if all_grow:
                if first_grow == 0:
                    first_grow = child
                else:
                    _ = msg(msg(msg(child, "widthAnchor"), "constraintEqualToAnchor:", msg(first_grow, "widthAnchor")), "setActive:", 1)
            first_spacer = self.child_fit(i, w, c, child, vertical, grows, spacers, look_at, inset_x, inset_y, first_spacer, again)
        if not vertical:  # a row's padding holds above and below its tallest view (centred, a stack keeps its insets only loosely)
            var ins = msg[CGRect](w, "edgeInsets")  # (top, left, bottom, right)
            if ins.x + ins.width > 0:
                for v in built:
                    if v != 0:
                        var held = msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToAnchor:constant:", msg(v, "heightAnchor"), ins.x + ins.width)
                        if node.h > 0:  # (a row given its own height keeps it; a taller view stands out of it, as the web's overflow, D-559)
                            _ = msg(held, "setPriority:", Float32(742))
                        _ = msg(held, "setActive:", 1)
        if node.justify_items == BETWEEN and not vertical and len(built) == len(node.children) and len(built) > 1:
            # (a row's labels stretch across their share of it, their words centred: the first text reads from the
            # leading edge, the last from the trailing one, as GTK and the web push them to the ends; giving them
            # hugging either shrank the row or lost to its fill, D-5728)
            var first = node.children[0]
            var last = node.children[len(node.children) - 1]
            # (the label itself, never a padding or margin holder: those don't take setAlignment:)
            var first_w = self.widgets[first] if first < len(self.widgets) else 0
            var last_w = self.widgets[last] if last < len(self.widgets) else 0
            if self.rt.shown.nodes[first].kind == TEXT and first_w != 0:
                _ = msg(first_w, "setAlignment:", 0)  # NSTextAlignmentLeft
            if self.rt.shown.nodes[last].kind == TEXT and last_w != 0:
                _ = msg(last_w, "setAlignment:", 2)  # NSTextAlignmentRight (2 on Apple Silicon)
        if node.justify_items == CENTER and not grows and not spacers:
            var trail = flexible_spacer(vertical)
            _ = msg(w, "addArrangedSubview:", trail)
            var side = "heightAnchor" if vertical else "widthAnchor"
            _ = msg(msg(msg(trail, side), "constraintEqualToAnchor:", msg(lead, side)), "setActive:", 1)
        elif (node.justify_items == START or (node.justify_items == 0 and (vertical or node.fills))) and not grows and not spacers and not ended:
            # (a filled row's default too: the web's flex-start; without the room its lone label took the row, a
            # model's repo line 211 for 179, D-552)
            # its views from the start, the free room after them (a column's default too, as the web's flex-start):
            # stretched taller than its views, a column stood one of them as tall as the rest (an overview panel's
            # foot 133 high for 15, D-514); no spacing before that room
            var last = 0
            for b in built:
                if b != 0:
                    last = b
            if last != 0:
                _ = msg(w, "setCustomSpacing:afterView:", Float64(0), last)
            var room = flexible_spacer(vertical)
            _ = msg(w, "addArrangedSubview:", room)
            if vertical:  # (a column's own stacks keep their content's height, so the free room is the room's, as the
                # web's flex-start: a stack has no size of its own, and the widgets app's header stood 155 high for its
                # 64, D-668. 251: over the room's nothing, under a label's 750 resistance and a default's 480)
                for q in range(len(node.children)):
                    ref cq = self.rt.shown.nodes[node.children[q]]
                    if built[q] != 0 and cq.kind == VSTACK and not cq.grows and cq.h == 0:
                        weak_zero(built[q], True, again_at[q])
            if not vertical and not (node.fills or (i < len(self.parents) and self.parents[i] >= 0 and self.rt.shown.nodes[self.parents[i]].align_items == STRETCH)):
                # (a row nothing stretches has no free room: none at 251, over its column's 250 leading pins, so the row
                # is its views wide, as a web flex row in a shrink-to-fit place: filter chips 940 for 220, D-539. Tried
                # and not kept: a room after every row's views (a row's default justify too) at 251 or 485 + depth:
                # labels hug at 250, so words took the room; runs 40340434761, 40343522058)
                var none = msg(msg(room, "widthAnchor"), "constraintEqualToConstant:", Float64(0))  # (a spacer has no size of its own to hug)
                _ = msg(none, "setPriority:", Float32(251))
                _ = msg(none, "setActive:", 1)
        hold_insets(w, Float32(742) if node.kind == HSTACK and node.h > 0 else Float32(1000))  # (a row given a height: its views may stand out of it, D-559)
        if node.align_items == CENTER or node.align_items == 0:
            # centred between its insets, not in its whole bounds: NSStackView centres at 260 ('NSStackView.Align'),
            # so a header padded 10 above and 0 below had its words 5 pt high (D-517)
            var ins = msg[CGRect](w, "edgeInsets")  # (top, left, bottom, right)
            var shift = (ins.x - ins.width) / 2 if not vertical else (ins.y - ins.height) / 2
            if shift != 0:
                var axis = "centerYAnchor" if not vertical else "centerXAnchor"
                var views = msg(w, "arrangedSubviews")
                for j in range(msg(views, "count")):
                    var v = msg(views, "objectAtIndex:", j)
                    var c = msg(msg(v, axis), "constraintEqualToAnchor:constant:", msg(w, axis), shift)
                    _ = msg(c, "setPriority:", Float32(270))
                    _ = msg(c, "setActive:", 1)
        for v in taken:  # (a kept view is back in the stack; one that went is let go once this turn is over)
            _ = msg(v, "autorelease")
        if self.relaying and self.partial_trace and len(taken) > 0:
            print("PARTIAL: node " + String(i) + " " + kind_name(node.kind) + " laid out again with all its " + String(len(node.children)) + " views", flush=True)

    def child_fit(mut self, i: Int, w: Int, c: Int, child: Int, vertical: Bool, grows: Bool, spacers: Bool, look_at: Int, inset_x: Int,
                  inset_y: Int, first_spacer_in: Int, again: Bool) -> Int:
        """What child c's view needs from its place in stack node i (w): how firmly it keeps its size along and across,
        stretching across. grows, spacers: stack_flags'. Returns the stack's first Spacer view so far (spacers share the
        free room). again: a kept view put back (its own constraints aren't added twice)."""
        var node = self.rt.shown.nodes[i].copy()
        var cn = self.rt.shown.nodes[c].copy()
        var first_spacer = first_spacer_in
        if cn.grows:  # flex-grow: lowest hugging priority along the stack
            # (words that grow in a row nothing stretches take only the room the row was given: the row hugs them in
            # its column, whose leading pins pull at 250, as the web's flex item in a shrink-to-fit row; a list
            # item's words stood the column's 650 pt for 162, D-532)
            var given = node.fills or (i < len(self.parents) and self.parents[i] >= 0 and self.rt.shown.nodes[self.parents[i]].align_items == STRETCH)
            var words = cn.kind == TEXT or cn.kind == PARAGRAPH
            hug(child, Float32(251 if (not vertical and words and not given) else 1), vertical, again)
        elif cn.kind == MENUBAR:  # (it lives in the system menu bar: its empty view took the column's whole height, or in
            # a row, a ribbon's head, half its free width: the tabs stood mid-window)
            _ = msg(child, "setHidden:", 1)
        elif cn.kind == ROUTE or cn.kind == CLIPBOARD:  # (state, not a picture: a plain view has no size to keep, so in
            # the console's root column it took the free height and a model's page stood 0 high, 2027-01-01)
            _ = msg(child, "setHidden:", 1)
        elif cn.kind == SPACER:  # (a growing view first, if there is one)
            hug(child, Float32(2 if grows else 1), vertical, again)
            if first_spacer != 0:  # spacers share the free space equally, as GTK's expanding ones (a toolbar's
                var along = "heightAnchor" if vertical else "widthAnchor"  # middle tools sit centred)
                _ = msg(msg(msg(child, along), "constraintEqualToAnchor:", msg(first_spacer, along)), "setActive:", 1)
            else:
                first_spacer = child
        elif grows or spacers:  # beside a growing view, keep to its own size (a chevron took a row's spare room, Mac)
            var wrapping = False  # (a wrapping button's own size is its wrapped one: it keeps its line by D-537's 491 instead)
            for wb in self.wrap_buttons:
                if wb[0] == child:
                    wrapping = True
            hug(child, Float32(490 if wrapping and not vertical else 750), vertical, again)
        if not vertical and not cn.fills and node.align_items != STRETCH and cn.h == 0:  # in a row not told to stretch: its own height (a trail in a 60 pt bar stood 60 high)
            hug(child, Float32(740), True, again)  # (740: at 750 a model page's head stood 81 high, run 40263008055; a column's 750 squeezed wrapping words)
        if not vertical and self.given_height(i) and cn.kind == VSTACK and cn.h == 0 and (cn.fills or node.align_items == STRETCH):
            # (a column stretched down a row that grows is as tall as the row, not as its views: at its own 750 it held the
            # row to them as firmly as the ribbon over it kept its height, and the ribbon took the free room: 2026-12-31.
            # 200: under the 251 by which that ribbon shrinks to fit)
            for v in [child, self.widgets[c] if c < len(self.widgets) else 0]:  # (child may be a plain view holding the stack: a margin's)
                if v != 0 and (msg(v, "respondsToSelector:", sel("setHuggingPriority:forOrientation:")) & 0xFF) != 0:
                    _ = msg(v, "setHuggingPriority:forOrientation:", Float32(200), 1)
        var wrapper = node.kind == DRAG or node.kind == DROP or node.kind == EMBED or node.kind == WEBCOMP  # (its one view across it: the web's align-items: stretch, D-494)
        var spans = vertical and (cn.kind == SCROLL or cn.kind == TABLE)  # (a Scroll spans its column: the web's .scroll { width: 100% }, D-502; a Table too: table.table { width: 100% })
        if not vertical and cn.kind == TABLE and not cn.grows:  # (in a row, a Table takes the row: its width 100 %, a side-scroll's flex: 1 0 auto)
            hug(child, Float32(1), False, again)
        if vertical and (cn.kind == TEXT or cn.kind == PARAGRAPH) and look_at >= 0 and self.look.surfaces[look_at].block_flow:
            # (words in block flow: a block as wide as the column up to their max width, from its leading edge: under
            # the column's 250 leading pins they stretch; an equality pulled the cards to the words, D-529)
            hug(self.widgets[c] if c < len(self.widgets) and self.widgets[c] != 0 else child, Float32(249), False, again)  # (the words, not a margin's holder)
        if vertical and (cn.kind == VSTACK or cn.kind == HSTACK) and len(cn.children) == 0 and cn.w == 0 and not cn.fills and node.align_items != STRETCH:
            # (an empty view in a column is as wide as its content, nothing, as the web's: the column's 250
            # leading pins stood a markdown gap 668 wide, D-541)
            weak_zero(child, False, again)
        var rule = vertical and cn.kind == DIVIDER and cn.value != DIVIDER_VERTICAL and not cn.sized_width()  # (a column's line spans it, as GTK's and the web's hr; it stood 280 pt in an A2UI card, goal 106)
        if cn.fills or node.align_items == STRETCH or wrapper or spans or rule:  # stretch across: match the stack minus its insets
            var side = "widthAnchor" if vertical else "heightAnchor"
            var inset = Float64(inset_x if vertical else inset_y)
            var c2 = msg(msg(child, side), "constraintEqualToAnchor:constant:", msg(w, side), -inset)
            if vertical and cn.max_w != 0:  # (up to its widest, centred: the web's max-width with auto margins, GTK's clamp)
                _ = msg(c2, "setPriority:", Float32(495))
                if node.align_items != START and node.align_items != END:  # (in a START or END column it keeps the column's edge, as its other views: a rule's max width centred it, D-10705, D-10729)
                    _ = msg(msg(msg(child, "centerXAnchor"), "constraintEqualToAnchor:", msg(w, "centerXAnchor")), "setActive:", 1)
            else:  # (priority 999: strictly above HOLD_SIZE=990 and hugging/resistance 740-760, avoids Cassowary required-equality pivots across large stacks)
                _ = msg(c2, "setPriority:", Float32(999))
            _ = msg(c2, "setActive:", 1)
        return first_spacer

    def stack_flags(self, v: View, i: Int) -> Tuple[Bool, Bool, Bool, Bool, Bool]:
        """What stack node i of view v (the shown one or the one before) decides from all its children at once: (a child
        grows, a Spacer, every view grows (a row's equal shares), a view ends the row, a STRETCH column centred by a
        view's max width). The same before and after: a partial rebuild adds and removes views in place (relay_in_place)."""
        ref node = v.nodes[i]
        var vertical = node.kind == VSTACK
        var grows = False
        var spacers = False
        var all_grow = not vertical and len(node.children) > 1
        var ended = False
        var centred = False
        for c in node.children:
            ref cn = v.nodes[c]
            grows = grows or cn.grows or (not vertical and cn.kind == TABLE)
            spacers = spacers or cn.kind == SPACER
            all_grow = all_grow and cn.grows and cn.w == 0
            var end_role = self.surface_at(cn.name) if cn.name != "" else -1
            ended = ended or (not vertical and end_role >= 0 and self.look.surfaces[end_role].ends_row)
            centred = centred or cn.max_w != 0
        return (grows, spacers, all_grow, ended, centred and node.align_items == STRETCH)

    def relay_in_place(mut self, i: Int, o: Int, w: Int, gone_views: List[Int], look_at: Int, inset_x: Int, inset_y: Int, self_addr: Int) -> Bool:
        """(D-10716) Stack node i (old node o) lays out its changed children in place: the views of children that went
        come out, new children are built and put at their places, and only they get what their place needs
        (stack_children's per-child part: child_fit); the kept views aren't touched (taking a big one out of the window
        and back cost ~1 ms per view: AppKit takes its whole subtree's constraints out of the window's layout and puts them
        back). False when the change alters what the stack decides from all its children (stack_flags): the caller lays
        all of them out again (stack_children, relaying)."""
        var now = self.stack_flags(self.rt.shown, i)
        var was = self.stack_flags(self.rt.before, o)
        if now[0] != was[0] or now[1] or was[1] or now[2] or was[2] or now[3] or was[3] or now[4] != was[4]:
            return False
        var node = self.rt.shown.nodes[i].copy()  # (copy: building children mutates self)
        var vertical = node.kind == VSTACK
        var grows = now[0]
        var taken = List[Int]()
        for v in gone_views:  # (let go once this turn is over: one may be the control whose action made this change)
            taken.append(msg(v, "retain"))
            _ = msg(w, "removeArrangedSubview:", v)
            _ = msg(v, "removeFromSuperview")
        var pos = 0
        var fresh = List[Tuple[Int, Int]]()  # (child node, its view)
        for c in node.children:
            if self.outers[c] != 0:
                var at = msg(msg(w, "arrangedSubviews"), "indexOfObject:", self.outers[c])
                if at >= 0 and at < (1 << 40):  # (NSNotFound is NSIntegerMax)
                    pos = at + 1
                continue
            var child = self.build(c, self_addr)
            _ = msg(w, "insertArrangedSubview:atIndex:", child, pos)
            pos += 1
            fresh.append((c, child))
        for f in fresh:
            _ = self.child_fit(i, w, f[0], f[1], vertical, grows, False, look_at, inset_x, inset_y, 0, False)
        # The room after each view: a Divider's each side, none before the free room at a column's end, else the stack's.
        var start_room = (node.justify_items == START or (node.justify_items == 0 and (vertical or node.fills))) and not grows
        var own = self.look.controls.divider_gap if vertical else self.look.controls.divider_side
        var room = Float64(node.spacing + (max(own, 0) if own != 0 else (4 if vertical else 6)))
        var n_kids = len(node.children)
        for q in range(n_kids):
            var view = self.outers[node.children[q]]
            var want = Float64(3.4028234663852886e38)  # NSStackViewSpacingUseDefault (FLT_MAX)
            if start_room and q == n_kids - 1:
                want = 0
            elif self.divides(node.children[q], vertical) or (q + 1 < n_kids and self.divides(node.children[q + 1], vertical)):
                want = room
            var has = msg[Float64](w, "customSpacingAfterView:", view)
            if (want > 1e30 and has < 1e30) or (want < 1e30 and has != want):
                _ = msg(w, "setCustomSpacing:afterView:", want, view)
        # What the stack holds for each new view (stack_children's loops after the children, one view at a time).
        var ins = msg[CGRect](w, "edgeInsets")  # (top, left, bottom, right)
        var hold_pad = (ins.y + ins.height) if vertical else (ins.x + ins.width)
        var shift = (ins.x - ins.width) / 2 if not vertical else (ins.y - ins.height) / 2
        var centre = (node.align_items == CENTER or node.align_items == 0) and shift != 0
        for f in fresh:
            var c = f[0]
            var v = f[1]
            if not vertical and ins.x + ins.width > 0:
                var held = msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToAnchor:constant:", msg(v, "heightAnchor"), ins.x + ins.width)
                if node.h > 0:
                    _ = msg(held, "setPriority:", Float32(742))
                _ = msg(held, "setActive:", 1)
            ref cq = self.rt.shown.nodes[c]
            if start_room and vertical and cq.kind == VSTACK and not cq.grows and cq.h == 0:
                weak_zero(v, True, False)
            if hold_pad > 0:
                hold_inset(w, v, vertical, hold_pad, Float32(742) if node.kind == HSTACK and node.h > 0 else Float32(1000))
            if centre:
                var axis = "centerYAnchor" if not vertical else "centerXAnchor"
                var cc = msg(msg(v, axis), "constraintEqualToAnchor:constant:", msg(w, axis), shift)
                _ = msg(cc, "setPriority:", Float32(270))
                _ = msg(cc, "setActive:", 1)
        for v in taken:
            _ = msg(v, "autorelease")
        return True

    def divides(self, c: Int, vertical: Bool) -> Bool:
        """Node c is a Divider that keeps its room each side in a column (vertical) or a row (stack_children)."""
        ref cn = self.rt.shown.nodes[c]
        return cn.kind == DIVIDER and not (cn.sized_width() if not vertical else cn.sized_height())

    def segment_track(mut self, i: Int, options: List[String], value: Int, self_addr: Int) -> Int:
        """A segmented control in the look's shape (GTK's toggle-group, the web's .segmented): a track of borderless
        buttons, the chosen one filled; a click sends the node's message with the segment's index (segmentPick:)."""
        ref sg = self.look.segments
        var track = new("NSStackView")
        _ = msg(track, "setOrientation:", 0)
        _ = msg(track, "setSpacing:", Float64(0))
        _ = msg(track, "setDistribution:", 1)  # NSStackViewDistributionFillEqually (GTK's homogeneous group)
        _ = msg(track, "setEdgeInsets:", Float64(sg.track_pad), Float64(sg.track_pad), Float64(sg.track_pad), Float64(sg.track_pad))
        _ = msg(track, "setWantsLayer:", 1)
        var layer = msg(track, "layer")
        if sg.track != 0:
            _ = msg(layer, "setBackgroundColor:", msg(ns_rgba(sg.track), "CGColor"))
        if sg.ring != 0:
            _ = msg(layer, "setBorderWidth:", Float64(1))
            _ = msg(layer, "setBorderColor:", msg(ns_color(sg.ring), "CGColor"))
        _ = msg(layer, "setCornerRadius:", Float64(min(sg.track_radius, (sg.h + 2 * sg.track_pad) // 2)))
        _ = msg(layer, "setMasksToBounds:", 0 if sg.on_shadow else 1)
        for j in range(len(options)):
            var b = msg(cls("NSButton"), "buttonWithTitle:target:action:", ns_string(options[j]), self.target, sel("segmentPick:"))
            _ = msg(b, "setBordered:", 0)
            _ = msg(b, "setTag:", self.tag(self_addr, i))
            _ = msg(b, "setWantsLayer:", 1)
            constrain(b, "heightAnchor", Float64(sg.h))
            self.style_segment(b, j == value)
            var fit = msg[CGPoint](b, "fittingSize")
            _ = msg(msg(msg(b, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", fit.x + Float64(2 * sg.pad)), "setActive:", 1)
            _ = msg(track, "addArrangedSubview:", b)
        constrain(track, "heightAnchor", Float64(sg.h + 2 * sg.track_pad))  # (in a row it came out 24 pt, its insets lost: GitHub's macOS 26)
        return track

    def style_segment(self, b: Int, on: Bool):
        """One segment, chosen or not: its fill, title colour and weight, corners, and the chosen one's soft shadow."""
        ref sg = self.look.segments
        var layer = msg(b, "layer")
        _ = msg(layer, "setCornerRadius:", Float64(min(sg.radius, sg.h // 2)))
        _ = msg(layer, "setBackgroundColor:", msg(ns_color(sg.on_fill) if on else msg(cls("NSColor"), "clearColor"), "CGColor"))
        _ = msg(layer, "setShadowOpacity:", Float32(0.12 if on and sg.on_shadow else 0.0))
        _ = msg(layer, "setShadowRadius:", Float64(1.5))
        _ = msg(layer, "setShadowOffset:", Float64(0), Float64(-1))
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", look_font(self.look.type.family, sg.on_weight if on else sg.weight, sg.font_size, self.look.type.tabular), ns_string("NSFont"))
        _ = msg(attrs, "setObject:forKey:", ns_color(sg.on_ink if on else sg.ink), ns_string("NSColor"))
        _ = msg(b, "setAttributedTitle:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", msg(b, "title"), attrs))
        _ = msg(b, "setState:", 1 if on else 0)

    def drawn_controls(self) -> Bool:
        """Push buttons, fields and dropdowns drawn from the look (its height, corners, hairline), not AppKit's bezels."""
        return self.skinned and self.look.controls.control_h > 0

    def shell(mut self, i: Int, control: Int) -> Int:
        """A field's or a dropdown's box, as GTK's and the web's: the look's height and corners, the card's fill, a hairline;
        the control sits inside it, borderless, the look's padding from its sides. Returns the box (what the layout places)."""
        var c = self.look.controls.copy()
        var box = new("NSView")
        _ = msg(box, "setWantsLayer:", 1)
        var layer = msg(box, "layer")
        _ = msg(layer, "setBackgroundColor:", msg(ns_color(self.pal.card), "CGColor"))
        _ = msg(layer, "setBorderWidth:", Float64(1))
        _ = msg(layer, "setBorderColor:", msg(ns_color(self.pal.line_strong), "CGColor"))
        _ = msg(layer, "setCornerRadius:", Float64(min(c.field_radius, c.control_h // 2)))
        _ = msg(control, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
        _ = msg(box, "addSubview:", control)
        _ = msg(msg(msg(control, "leadingAnchor"), "constraintEqualToAnchor:constant:", msg(box, "leadingAnchor"), Float64(c.field_pad)), "setActive:", 1)
        _ = msg(msg(msg(control, "trailingAnchor"), "constraintEqualToAnchor:constant:", msg(box, "trailingAnchor"), -Float64(c.field_pad)), "setActive:", 1)
        _ = msg(msg(msg(control, "centerYAnchor"), "constraintEqualToAnchor:", msg(box, "centerYAnchor")), "setActive:", 1)
        constrain(box, "heightAnchor", Float64(c.control_h))
        _ = msg(box, "setContentHuggingPriority:forOrientation:", Float32(250), 0)
        self.widgets[i] = control  # (patches and reads go to the control; the dump and the layout see the box)
        self.shells[i] = box
        return box

    def draw_tick(mut self, w: Int, k: Int, on: Bool):
        """A tick box drawn from the look's role k (its size, corners and ring; ticked: the accent with a white tick),
        not AppKit's 16 pt check box: a theme's 22 pt table box is 22 here too, as on GTK and the web (D-510)."""
        ref sf = self.look.surfaces[k]
        _ = msg(w, "setButtonType:", 1)  # NSButtonTypePushOnPushOff: it keeps its state; the app's update says the rest
        _ = msg(w, "setBordered:", 0)
        _ = msg(w, "setImage:", 0)
        _ = msg(w, "setWantsLayer:", 1)
        var layer = msg(w, "layer")
        _ = msg(layer, "setCornerRadius:", Float64(max(sf.radius_top, 0)))
        _ = msg(layer, "setBorderWidth:", Float64(0) if on else Float64(max(sf.outline_w, 1)) * 1.5)
        _ = msg(layer, "setBorderColor:", msg(ns_rgba(sf.outline), "CGColor"))
        _ = msg(layer, "setBackgroundColor:", msg(self.accent() if on else msg(cls("NSColor"), "clearColor"), "CGColor"))
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", look_font(self.look.type.family, 700, Float64(sf.width) * 0.6, False), ns_string("NSFont"))
        _ = msg(attrs, "setObject:forKey:", ns_color(self.pal.accent_ink), ns_string("NSColor"))
        _ = msg(w, "setAttributedTitle:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string("✓" if on else ""), attrs))
        _ = msg(w, "setState:", 1 if on else 0)
        for q in range(len(self.tick_boxes)):  # (sized once; a table's box takes the table's size: the same constraints)
            if self.tick_boxes[q] == w:
                self.tick_k[q] = k
                _ = msg(self.tick_cw[q], "setConstant:", Float64(sf.width))
                _ = msg(self.tick_ch[q], "setConstant:", Float64(sf.height))
                return
        var cw = msg(msg(w, "widthAnchor"), "constraintEqualToConstant:", Float64(sf.width))
        var ch = msg(msg(w, "heightAnchor"), "constraintEqualToConstant:", Float64(sf.height))
        _ = msg(cw, "setActive:", 1)
        _ = msg(ch, "setActive:", 1)
        self.tick_boxes.append(w)
        self.tick_k.append(k)
        self.tick_cw.append(cw)
        self.tick_ch.append(ch)

    def icon_spaced(self, w: Int, said: Int, k: Int) -> Int:
        """A drawn button's title as shown beside its icon: its role's gap between them (the web's 6 pt unless the role
        names one), where AppKit leaves only its own ~2 pt (the console's Restart, its tabs). A hair space kerned by the
        difference opens it (a word joiner's kern was dropped: run 40425105160); `said` (no joiner) stays what the width is measured from (D-552, D-561)."""
        if msg(w, "image") == 0 or msg(said, "length") == 0:
            return said
        var gap = Float64(self.look.surfaces[k].gap) if k >= 0 and self.look.surfaces[k].gap >= 0 else Float64(6)
        var spaced = msg(msg(cls("NSMutableAttributedString"), "alloc"), "initWithString:attributes:", ns_string(ICON_GAP_MARK),
                         msg(said, "attributesAtIndex:effectiveRange:", 0, 0))
        var hair = msg[CGPoint](spaced, "size").x  # (the hair space's own width counts toward the gap)
        _ = msg(spaced, "addAttribute:value:range:", ns_string("NSKern"), msg(cls("NSNumber"), "numberWithDouble:", max(gap - APPKIT_IMAGE_GAP - hair, Float64(0))), 0, 1)
        _ = msg(spaced, "appendAttributedString:", said)
        return spaced

    def draw_button(mut self, w: Int, style: Int, title: String, i: Int = -1):
        """A push button in the look's shape: its fill, hairline and corners on a layer, its title in the look's family,
        the look's height and padding (GTK's `button`, the web's). A button wearing a role (node i's tag) takes the role's
        fill, corners, side padding, height at least, type and ink, as GTK's and the web's role rules do (D-445)."""
        var c = self.look.controls.copy()
        var fill = self.pal.card
        var ink = self.pal.ink
        var line = self.pal.line_strong
        var weight = c.button_weight if c.button_weight > 0 else 500
        if style == PROMINENT:
            fill, ink, line, weight = self.pal.accent, self.pal.accent_ink, UInt32(0), c.button_weight if c.button_weight > 0 else 600
        elif style == DESTRUCTIVE:
            fill, ink, line, weight = self.pal.bad, UInt32(0xFFFFFFFF), UInt32(0), c.button_weight if c.button_weight > 0 else 600
        elif style == SUBTLE:
            fill, ink, line = UInt32(0), self.pal.ink2, UInt32(0)
        var radius = min(c.button_radius, c.control_h // 2)
        var pad = c.button_pad
        var high = c.control_h
        var size = c.button_font if c.button_font > 0 else self.look.type.body
        var family = self.look.type.family
        var k = self.surface_at(self.rt.shown.nodes[i].name) if i >= 0 and self.rt.shown.nodes[i].name != "" else -1
        if k < 0 and i >= 0 and style != SUBTLE and style != PROMINENT and style != DESTRUCTIVE:
            k = self.on_role(i)  # (a strip's highlighted button: its "<strip>-button-on" role, as GTK's `.mui-tag-<strip> button:not(.flat)`)
        if k >= 0:
            ref sf = self.look.surfaces[k]
            if not text_only(sf):  # (a box rule: its own fill, or none)
                fill, line = sf.fill, sf.outline
                if sf.radius_top >= 0:
                    radius = sf.radius_top
                if sf.pad_top >= 0:
                    pad = sf.pad_x
                high = max(high, sf.min_height)
            if sf.font_size > 0:
                size = sf.font_size
            elif i >= 0 and self.inherited_size(i) > 0:  # (its words at the size around it, as the web's button { font: inherit })
                size = self.inherited_size(i)
            if sf.font_weight > 0:
                weight = sf.font_weight
            if sf.font != "":
                family = sf.font
            if sf.ink != 0:
                ink = sf.ink
        if i >= 0 and self.rt.shown.nodes[i].h > 0:  # (the app's height: exactly that, as GTK's mui-fixed-h and the web)
            high = self.rt.shown.nodes[i].h
        _ = msg(w, "setBordered:", 0)
        _ = msg(w, "setWantsLayer:", 1)
        var layer = msg(w, "layer")
        _ = msg(layer, "setBackgroundColor:", msg(ns_rgba(fill) if fill != 0 else msg(cls("NSColor"), "clearColor"), "CGColor"))
        if line != 0:
            _ = msg(layer, "setBorderWidth:", Float64(1))
            _ = msg(layer, "setBorderColor:", msg(ns_rgba(line), "CGColor"))
        _ = msg(layer, "setCornerRadius:", Float64(min(radius, high // 2)))
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", look_font(family, weight, size, self.look.type.tabular), ns_string("NSFont"))
        _ = msg(attrs, "setObject:forKey:", ns_rgba(ink), ns_string("NSColor"))
        if k >= 0 and self.look.surfaces[k].tracking != 0:  # (its letter spacing, as the web's: the brand's -.02em, D-509)
            _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", self.look.surfaces[k].tracking), ns_string("NSKern"))
        var said = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(title), attrs)
        _ = msg(w, "setAttributedTitle:", self.icon_spaced(w, said, k))
        _ = msg(w, "setContentTintColor:", ns_rgba(ink))
        var fit = msg[CGPoint](w, "fittingSize")
        var wraps = False  # (a role's words-only button with its line's height: its words wrap when squeezed, as the web's and GTK's, D-537)
        var line_h = Float64(0)
        if k >= 0:  # (a role's button: its words, an icon and its gap (the web's 6 pt unless the role says), the role's padding, as CSS measures it; a bare cell adds its own 6)
            var words = msg[CGPoint](said, "size")
            var glyph = self.look.surfaces[k].icon_size if self.look.surfaces[k].icon_size > 0 else (c.glyph if c.glyph > 0 else 16)
            var gap = Float64(self.look.surfaces[k].gap) if self.look.surfaces[k].gap >= 0 else Float64(6)  # (the role's own gap, as the web's: tag-add's + against its word, 79 for 73, D-552)
            fit.x = Float64(Int(words.x + 0.999)) + (Float64(glyph) + gap if msg(w, "image") != 0 else 0)
            ref hs = self.look.surfaces[k]
            if hs.height == -2 and (i < 0 or self.rt.shown.nodes[i].h == 0):  # HEIGHT_AUTO: its line and its padding, no control height (the web's
                # height: auto; min-height: 0: a sidebar row's name, a link in a table's cell, D-498)
                var line = Float64(hs.line_height) if hs.line_height > 0 else (size * self.look.type.line if hs.line_height == 0 and self.look.type.line > 0 else words.y)
                high = Int(line + 0.5) + max(hs.pad_top, 0) + max(hs.pad_bottom, 0)
                if not hs.one_line and msg(w, "image") == 0 and title.find(" ").or_else(-1) >= 0:
                    wraps, line_h = True, line
                    var widest = Float64(0)
                    for word in title.split(" "):
                        var one = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(String(word)), attrs)
                        widest = max(widest, msg[CGPoint](one, "size").x)
                    fit.x = Float64(Int(widest + 0.999))  # (at least its widest word: below that it can't wrap)
                    var cell = msg(w, "cell")
                    _ = msg(cell, "setWraps:", 1)
                    _ = msg(cell, "setLineBreakMode:", 0)  # NSLineBreakByWordWrapping
                    if line > 0:  # (its lines at the line's height, as the web's)
                        var para = new("NSMutableParagraphStyle")
                        _ = msg(para, "setMinimumLineHeight:", line)
                        _ = msg(para, "setMaximumLineHeight:", line)
                        _ = msg(para, "setLineBreakMode:", 0)
                        _ = msg(para, "setAlignment:", 0 if i >= 0 and self.rt.shown.nodes[i].align_items == START else 1)
                        _ = msg(attrs, "setObject:forKey:", para, ns_string("NSParagraphStyle"))
                        said = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(title), attrs)
                        _ = msg(w, "setAttributedTitle:", self.icon_spaced(w, said, k))
        # its title's width is the least it takes and the width it prefers, not a fixed one: a filling button (an
        # inspector row's title) stretches, as on GTK and the web; held to its fit, it held the Report inspector's
        # column to 117 pt through the rows' equal widths (Mac, 2026-10-24)
        _ = msg(msg(msg(w, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", fit.x + Float64(2 * pad)), "setActive:", 1)
        if wraps:  # (it prefers its one line; fit_wraps gives it the lines its width needs)
            var one_line = Float64(Int(msg[CGPoint](said, "size").x + 0.999)) + Float64(2 * pad)
            prefer(w, "widthAnchor", one_line)
            # (and keeps it over a wrapping label's 490: it wraps only where its row can't give it room, a chapter in its
            # outline column, not a text action beside a head, which wrapped to 65 x 40 for 76 x 24, D-537)
            var keep = msg(msg(w, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", one_line)
            _ = msg(keep, "setPriority:", Float32(491))
            _ = msg(keep, "setActive:", 1)
        else:
            prefer(w, "widthAnchor", fit.x + Float64(2 * pad))
        if i < 0 or self.rt.shown.nodes[i].h == 0:  # (apply_layout pins the app's own height)
            var hc = msg(msg(w, "heightAnchor"), "constraintEqualToConstant:", Float64(high))
            _ = msg(hc, "setActive:", 1)
            if wraps:
                self.wrap_buttons.append((w, hc, line_h, Float64(high) - Float64(Int(line_h + 0.5)), Float64(2 * pad)))

    def box_inset(self, i: Int, name: String) -> Tuple[Int, Int]:
        """What a Board object's role box takes from its content's size: the role's padding, across and down."""
        var k = self.surface_at(name)
        if k < 0 or self.look.surfaces[k].pad_top < 0:
            return (0, 0)
        return (2 * self.look.surfaces[k].pad_x, self.look.surfaces[k].pad_top + self.look.surfaces[k].pad_bottom)

    def paint_surface(mut self, w: Int, k: Int, pad: Bool, pad_from: Int = -1):
        """A look's surface on a stack's layer (mojoui/look.mojo; GTK and the web write the same values as CSS): its fill,
        corners (top and bottom apart), its rim as the layer's border, its widest shadow as the layer's shadow (a layer
        has one), hairlines along its edges, its padding unless the component set its own (as on the web, where the
        view's own padding wins over the sheet's)."""
        var sf = self.look.surfaces[k].copy()
        if pad_from >= 0:  # (its padding and hairlines from another role worn over it: a dense table's cells, D-493)
            ref o = self.look.surfaces[pad_from]
            sf.pad_top, sf.pad_bottom, sf.pad_x, sf.pad_left, sf.pad_right = o.pad_top, o.pad_bottom, o.pad_x, o.pad_left, o.pad_right
            if o.line_bottom != 0:
                sf.line_bottom = o.line_bottom
            if o.line_top != 0:
                sf.line_top = o.line_top
        _ = msg(w, "setWantsLayer:", 1)
        var layer = msg(w, "layer")
        _ = msg(layer, "setBackgroundColor:", msg(ns_rgba(sf.fill) if sf.fill != 0 else msg(cls("NSColor"), "clearColor"), "CGColor"))
        var flipped = (msg(w, "isFlipped") & 0xFF) != 0
        var radius = max(sf.radius_top, sf.radius_bottom)
        if radius > 0:
            _ = msg(layer, "setCornerRadius:", Float64(radius))
            if radius > 6:  # (a pill's or a dot's 999: half its size once it's laid out, as CSS clamps it)
                self.rounds.append((w, radius))
            if sf.radius_top != sf.radius_bottom:  # kCALayer{MinX,MaxX}{MinY,MaxY}Corner: MaxY is the top unless the view is flipped
                var top = 12 if not flipped else 3
                var bottom = 3 if not flipped else 12
                _ = msg(layer, "setMaskedCorners:", (top if sf.radius_top > 0 else 0) | (bottom if sf.radius_bottom > 0 else 0))
        var blur = -1
        for sh in sf.shadows:
            if sh.inset and not (sh.blur == 0 and sh.spread > 0):  # (a highlight inside the top edge: no layer equivalent)
                continue
            if sh.blur == 0 and sh.spread > 0:  # a ring (outside or inside the edge): the layer's border
                _ = msg(layer, "setBorderWidth:", Float64(sh.spread))
                _ = msg(layer, "setBorderColor:", msg(ns_rgba(sh.color), "CGColor"))
            elif sh.blur > blur:
                blur = sh.blur
                _ = msg(layer, "setShadowColor:", msg(ns_color(sh.color), "CGColor"))
                _ = msg(layer, "setShadowOpacity:", Float32(Float64(Int((sh.color >> 24) & 255)) / 255.0))
                _ = msg(layer, "setShadowRadius:", Float64(sh.blur) / 2.0)  # (CSS blur is about twice a layer's radius)
                _ = msg(layer, "setShadowOffset:", Float64(0), Float64(sh.y) if flipped else -Float64(sh.y))
        if blur >= 0:
            _ = msg(layer, "setMasksToBounds:", 0)
        for edge in range(2):
            var color = sf.line_top if edge == 0 else sf.line_bottom
            if color == 0:
                continue
            var line = new("NSView")
            _ = msg(line, "setWantsLayer:", 1)
            _ = msg(msg(line, "layer"), "setBackgroundColor:", msg(ns_rgba(color), "CGColor"))
            _ = msg(line, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(w, "addSubview:", line)
            for anchor in [String("leadingAnchor"), String("trailingAnchor"), String("topAnchor") if edge == 0 else String("bottomAnchor")]:
                _ = msg(msg(msg(line, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
            constrain(line, "heightAnchor", Float64(1))
        if sf.outline != 0 and not sf.dashed:
            _ = msg(layer, "setBorderWidth:", Float64(sf.outline_w))
            _ = msg(layer, "setBorderColor:", msg(ns_rgba(sf.outline), "CGColor"))
        elif sf.outline != 0:  # dashes: a shape layer whose path follows the view's size (dash_paths, after each layout)
            var shape = new("CAShapeLayer")
            _ = msg(shape, "setStrokeColor:", msg(ns_rgba(sf.outline), "CGColor"))
            _ = msg(shape, "setFillColor:", msg(msg(cls("NSColor"), "clearColor"), "CGColor"))
            _ = msg(shape, "setLineWidth:", Float64(sf.outline_w))
            var pattern = new("NSMutableArray")
            _ = msg(pattern, "addObject:", ns_number(6))
            _ = msg(pattern, "addObject:", ns_number(4))
            _ = msg(shape, "setLineDashPattern:", pattern)
            _ = msg(layer, "addSublayer:", shape)
            self.dashes.append((w, shape, max(sf.radius_top, 0), sf.outline_w))
        if pad and sf.pad_top >= 0:  # (leading and trailing apart when the role says so: the page frame's 2 | 14, D-499)
            _ = msg(w, "setEdgeInsets:", Float64(sf.pad_top), Float64(sf.pad_left if sf.pad_left >= 0 else sf.pad_x), Float64(sf.pad_bottom),
                    Float64(sf.pad_right if sf.pad_right >= 0 else sf.pad_x))
        if sf.min_height > 0:
            _ = msg(msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(sf.min_height)), "setActive:", 1)

    def ancestor_role(self, i: Int, field: Int) -> Int:
        """The nearest role above node i that sets a type field its words inherit, as CSS's inherited properties
        (0: font_size, 1: line_height, 2: font, 3: ink); -1: none."""
        var p = self.parents[i] if i < len(self.parents) else -1
        while p >= 0:
            ref n = self.rt.shown.nodes[p]
            if n.name != "":
                var k = self.surface_at(n.name)
                if k >= 0:
                    ref sf = self.look.surfaces[k]
                    if (field == 0 and sf.font_size > 0) or (field == 1 and sf.line_height != 0) or (field == 2 and sf.font != "") or (field == 3 and sf.ink != 0):
                        return k
            p = self.parents[p] if p < len(self.parents) else -1
        return -1

    def on_role(self, i: Int) -> Int:
        """The look's "<strip>-button-on" surface for a plain button among subtle ones, where <strip> is the nearest tagged view
        around button i (the sheet's bottom tabs: the selected tab is plain, the others subtle; GTK and the web scope
        their rule to the strip, `.mui-tag-sheet-tabs button:not(.flat)`, owner 2026-11-22). -1: the look has none."""
        var p = self.parents[i] if i < len(self.parents) else -1
        while p >= 0:
            if self.rt.shown.nodes[p].name != "":
                return self.surface_at(self.rt.shown.nodes[p].name + "-button-on")  # (not "-on": list-row-on, tab-on… are rows' own roles)
            p = self.parents[p] if p < len(self.parents) else -1
        return -1

    def inherited_size(self, i: Int) -> Float64:
        """The type size node i's words inherit, as CSS's font-size does: its own role's, else the nearest role above it
        with a size, a table's cells their head's or cell's (a label tagged mono in a table cell was the body's 14 pt for
        the cell's 12.88, 2 pt taller and wider; a name link 90 wide for 83, D-516). 0: none."""
        if self.rt.shown.nodes[i].name != "":
            var own = self.surface_at(self.rt.shown.nodes[i].name)
            if own >= 0 and self.look.surfaces[own].font_size > 0:
                return self.look.surfaces[own].font_size
        var c = i
        var p = self.parents[i] if i < len(self.parents) else -1
        while p >= 0:
            ref n = self.rt.shown.nodes[p]
            if n.kind == TABLE:
                var row = 0
                for q in range(len(n.children)):
                    if n.children[q] == c:
                        row = q // max(n.value, 1)
                var k = self.surface_at("table-head" if row == 0 else "table-cell")
                if k >= 0 and self.look.surfaces[k].font_size > 0:
                    return self.look.surfaces[k].font_size
            elif n.name != "":
                var k = self.surface_at(n.name)
                if k >= 0 and self.look.surfaces[k].font_size > 0:
                    return self.look.surfaces[k].font_size
            c = p
            p = self.parents[p] if p < len(self.parents) else -1
        return 0

    def text_look(self, i: Int) -> Int:
        """The surface whose text a label at node i wears (its own role, else the nearest tagged stack above it with a font,
        size or ink), -1 if none."""
        if self.rt.shown.nodes[i].name != "":
            var own = self.surface_at(self.rt.shown.nodes[i].name)
            if own >= 0 and (self.look.surfaces[own].font != "" or self.look.surfaces[own].font_size > 0 or self.look.surfaces[own].ink != 0
                             or self.look.surfaces[own].font_weight > 0):
                return own
        var p = self.parents[i] if i < len(self.parents) else -1
        while p >= 0:
            ref n = self.rt.shown.nodes[p]
            if n.name != "":
                var k = self.surface_at(n.name)
                if k >= 0 and (self.look.surfaces[k].font != "" or self.look.surfaces[k].font_size > 0 or self.look.surfaces[k].ink != 0
                               or self.look.surfaces[k].font_weight > 0):
                    return k
            p = self.parents[p] if p < len(self.parents) else -1
        return -1

    def apply_layout(mut self, i: Int, w: Int) -> Int:
        """Maps node i's own sizes (and, for non-stacks, padding) onto Auto Layout; returns what goes in the parent."""
        var node = self.rt.shown.nodes[i].copy()
        var outer = w
        if node.hidden:  # (.hidden(): in the tree, not drawn; a stack detaches a hidden view, D-7601)
            _ = msg(w, "setHidden:", 1)
        if node.tip != "":
            _ = msg(w, "setToolTip:", ns_string(node.tip))
        var spoken = explicit_name(node)  # (mojoui.a11y: what VoiceOver says when the control's own words don't)
        if spoken != "":
            _ = msg(self.widgets[i] if self.widgets[i] != 0 else w, "setAccessibilityLabel:", ns_string(spoken))
        var is_stack = node.kind == VSTACK or node.kind == HSTACK
        if (node.pad_v != 0 or node.pad_h != 0) and not is_stack:  # wrap a leaf in a padded stack
            outer = new("NSStackView")
            _ = msg(outer, "setEdgeInsets:", Float64(node.pad_v), Float64(node.pad_h), Float64(node.pad_v), Float64(node.pad_h))
            _ = msg(outer, "addArrangedSubview:", w)
        var chip_at = self.surface_at(node.name) if node.name != "" and not is_stack and node.kind == TEXT else -1
        if chip_at >= 0 and (self.look.surfaces[chip_at].fill != 0 or len(self.look.surfaces[chip_at].shadows) > 0
                             or self.look.surfaces[chip_at].pad_top > 0 or self.look.surfaces[chip_at].pad_x > 0 or self.look.surfaces[chip_at].pad_bottom > 0
                             or self.look.surfaces[chip_at].line_bottom != 0 or self.look.surfaces[chip_at].line_top != 0):  # (or its padding, its rules: a group head's)
            # a label wearing a shaped role (a KPI's note chip): the shape around it, the role's padding inside
            if outer == w:
                outer = new("NSStackView")
                _ = msg(outer, "addArrangedSubview:", w)
            for orientation in range(2):  # (the shape hugs its words and padding, as the label would)
                hug(outer, Float32(750), orientation == 1)
            self.paint_surface(outer, chip_at, node.pad_v == 0 and node.pad_h == 0)
            hold_insets(outer, Float32(742) if node.kind == HSTACK and node.h > 0 else Float32(1000))  # (its padding, required: painted after hug() read no insets, so a caps head lost its 4 | 8, D-515; a row given a height lets a taller view stand out of it, D-559)
            var r = max(self.look.surfaces[chip_at].radius_top, 0)
            if r >= 999:  # (a pill: half its height, which a layer can't say ahead of the layout)
                _ = msg(msg(outer, "layer"), "setCornerRadius:", Float64(10))
            if i < len(self.shells):
                self.shells[i] = outer
        if i < len(self.sized):
            self.sized[i] = (node.w, node.h, node.min_w, node.max_w)
        var inset = self.box_inset(i, node.name) if i == self.boxed else (0, 0)  # (a boxed Board child fills its box's inside)
        if node.w != 0:
            var cw = msg(msg(outer, "widthAnchor"), "constraintEqualToConstant:", Float64(node.w - inset[0]))
            _ = msg(cw, "setActive:", 1)
            if i < len(self.size_w):
                self.size_w[i] = cw
        if node.h != 0:
            var ch = msg(msg(outer, "heightAnchor"), "constraintEqualToConstant:", Float64(node.h - inset[1]))
            if is_stack and len(node.children) > 0:  # (a stack given a height holds it unless its content needs more: GTK's minimum; squeezed, its words went to 0 pt)
                _ = msg(ch, "setPriority:", Float32(745))
                # at least that, required (GTK's size request): at 745 alone the stack around it hugged it smaller (its
                # hugging is 750: the console's 60 pt app bar stood 46 high, run 40286965370, D-500)
                _ = msg(msg(msg(outer, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(node.h - inset[1])), "setActive:", 1)
                if node.kind == HSTACK and (msg(w, "isKindOfClass:", cls("NSStackView")) & 0xFF) != 0:
                    # a row keeps the height it was given and lets a taller view stand out of it, as the web's flex row
                    # (overflow visible): NSStackView resists clipping its views at 1000 and grew omxplorer's 38 pt app
                    # bar to hold its 40 pt island (44, goal 32 M2). Below the height's 745, above a row child's 740 (D-559)
                    _ = msg(w, "setClippingResistancePriority:forOrientation:", Float32(742), 1)
            _ = msg(ch, "setActive:", 1)
            if i < len(self.size_h):
                self.size_h[i] = ch
        if node.min_w != 0:
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(node.min_w)), "setActive:", 1)
        if node.max_w != 0:
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintLessThanOrEqualToConstant:", Float64(node.max_w)), "setActive:", 1)
            if node.kind == TEXT:  # labels are single-line by default: let it wrap within the width
                _ = msg(w, "setMaximumNumberOfLines:", 0)
                _ = msg(w, "setLineBreakMode:", 0)  # word wrapping
                _ = msg(w, "setPreferredMaxLayoutWidth:", Float64(node.max_w - 2 * node.pad_h))
        var look_at = self.surface_at(node.name) if node.name != "" and is_stack else -1
        if look_at >= 0 and self.look.surfaces[look_at].max_chars > 0:  # a measured box (md-ul): at most its measure, as the web's max-width in ch (D-526)
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintLessThanOrEqualToConstant:", self.measure_of(look_at)), "setActive:", 1)
        var words_at = self.surface_at(node.name) if node.name != "" and (node.kind == TEXT or node.kind == PARAGRAPH) else -1
        if words_at >= 0 and self.look.surfaces[words_at].margin_top >= 0:  # (words with a margin of their own, a note's 10 above it in a flowing body, D-534)
            look_at = words_at
        if look_at >= 0 and self.look.surfaces[look_at].margin_top >= 0:  # the look's margin: the surface floats inside a holder
            ref sf = self.look.surfaces[look_at]
            var holder = new("NSView")
            _ = msg(outer, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(holder, "addSubview:", outer)
            _ = msg(msg(msg(outer, "topAnchor"), "constraintEqualToAnchor:constant:", msg(holder, "topAnchor"), Float64(sf.margin_top)), "setActive:", 1)
            _ = msg(msg(msg(outer, "bottomAnchor"), "constraintEqualToAnchor:constant:", msg(holder, "bottomAnchor"), -Float64(sf.margin_bottom)), "setActive:", 1)
            _ = msg(msg(msg(outer, "leadingAnchor"), "constraintEqualToAnchor:constant:", msg(holder, "leadingAnchor"), Float64(sf.margin_x)), "setActive:", 1)
            _ = msg(msg(msg(outer, "trailingAnchor"), "constraintEqualToAnchor:constant:", msg(holder, "trailingAnchor"), -Float64(sf.margin_x)), "setActive:", 1)
            outer = holder
        if node.hidden and outer != w:
            _ = msg(outer, "setHidden:", 1)
        if node.kind == BUTTON and node.value == BUTTON_DISABLED and w != 0 and msg[Int8](w, "respondsToSelector:", sel("setEnabled:")) != 0:
            _ = msg(w, "setEnabled:", 0)  # (View.disabled(): greyed, sends no tap:, goal 106 C7; unverified on a Mac)
        return outer

    def show(mut self, self_addr: Int):
        # Old controls are deliberately never released: that keeps a control alive
        # while its window content is replaced in the middle of its own action.
        # (Adding `release` later means delaying it until the handler returns.)
        if self.popover != 0:  # the previous screen's popover or context menu goes with it
            var old = self.popover
            self.popover = 0
            self.popover_node = -1
            _ = msg(old, "close")
        if self.sheet != 0:
            var old_sheet = self.sheet
            self.sheet = 0
            self.sheet_node = -1
            _ = msg(self.window, "endSheet:", old_sheet)
            _ = msg(old_sheet, "orderOut:", 0)
        self.widgets = List[Int](length=len(self.rt.shown.nodes), fill=0)  # 0 = nil: patches become no-ops
        self.outers = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.ids = List[Int](capacity=len(self.rt.shown.nodes))  # (a whole rebuild: each node's id is its number)
        for k in range(len(self.rt.shown.nodes)):
            self.ids.append(k)
        self.id_node = self.ids.copy()
        self.free_ids = List[Int]()
        self.relaying = False
        self.last_partial = False
        self.unfit = List[Int]()
        self.forget_blanks(True)
        self.shells = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.objects = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.dashes = List[Tuple[Int, Int, Int, Int]]()
        self.rounds = List[Tuple[Int, Int]]()
        self.tcells = List[Tuple[Int, Int, Int, Int, Int]]()
        self.tick_boxes = List[Int]()
        self.tick_k = List[Int]()
        self.tick_cw = List[Int]()
        self.tick_ch = List[Int]()
        self.size_w = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.wraps = List[Int]()
        self.wrap_buttons = List[Tuple[Int, Int, Float64, Float64, Float64]]()
        self.wrap_keeps = List[Tuple[Int, Int]]()
        self.parents = List[Int](length=len(self.rt.shown.nodes), fill=-1)
        for k in range(len(self.rt.shown.nodes)):
            var kk = self.rt.shown.nodes[k].kind
            if kk == HSTACK or kk == VSTACK or kk == TABLE or kk == DRAG or kk == DROP or kk == EMBED or kk == WEBCOMP:  # (a table's cells and a
                for c in self.rt.shown.nodes[k].children:  # wrapper's view: their words inherit through them too, D-516)
                    self.parents[c] = k
        self.size_h = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.sized = List[Tuple[Int, Int, Int, Int]](length=len(self.rt.shown.nodes), fill=(0, 0, 0, 0))
        self.finish_gpu2d(0)  # (frames still on the GPU complete before their IOSurfaces go)
        for ref c in self.canvases:
            c.drop_surfaces()
        self.canvases = List[AppleCanvas]()
        self.stop_frames()
        var theme = self.rt.app.theme()
        if theme.key() != self.theme_key:  # Settings → Appearance: the skin switches live (D-156)
            self.theme_key = theme.key()
            self.pal = theme.palette.copy()
            self.skinned = theme.paint_native
            self.look = theme.look.copy()
            self.look_roles = build_surface_index(self.look)
        if self.skinned and self.window != 0:
            _ = msg(self.window, "setBackgroundColor:", ns_color(self.pal.page))
            _ = msg(self.window, "setAppearance:", msg(cls("NSAppearance"), "appearanceNamed:", ns_string("NSAppearanceNameDarkAqua" if self.pal.dark else "NSAppearanceNameAqua")))
        self.has_menubar = False
        if len(self.rt.shown.nodes) >= (1 << NODE_BITS):
            var note = msg(cls("NSTextField"), "labelWithString:", ns_string("Too many items to show (limit 65,535)."))
            _ = msg(self.window, "setContentView:", note)  # no stale controls left to use
            self.hold_size()
            return
        var built_at = Int(now_ns())
        self.pinned = List[Int]()  # (the new screen's pinned Scrolls: build() lists them)
        var root = self.build(0, self_addr)
        self.prof[PROF_BUILD] += Int(now_ns()) - built_at
        if not self.has_menubar:
            make_menu(msg(cls("NSApplication"), "sharedApplication"), self.rt.app.title())
        if self.toast != 0 and not self.toast_claimed:  # the new screen has no toast: the old one goes
            _ = msg(self.toast, "removeFromSuperview")
            self.toast = 0
            self.toast_text = ""
        self.toast_claimed = False
        _ = msg(root, "setWantsLayer:", 1)  # an opaque page under everything: without it, a label's old text stayed on screen under its new text (Mac, 2026-10-22)
        if self.skinned:
            _ = msg(msg(root, "layer"), "setBackgroundColor:", msg(ns_color(self.pal.page), "CGColor"))
        else:
            _ = msg(msg(root, "layer"), "setBackgroundColor:", msg(msg(cls("NSColor"), "windowBackgroundColor"), "CGColor"))
        if self.rt.shown.nodes[0].grows or self.rt.shown.nodes[0].fills:  # the screen fills the window
            # in a page that scrolls: a screen taller than the window scrolls, as the web's page does, instead of its
            # words being squeezed to nothing (GTK's page scroller; D-440); across, it is the window's width
            var page = top_scroll_view(False)
            _ = msg(page, "setDrawsBackground:", 0)
            _ = msg(root, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(page, "setDocumentView:", root)
            var clip = msg(page, "contentView")
            for anchor in ["topAnchor", "leadingAnchor", "widthAnchor"]:
                _ = msg(msg(msg(root, anchor), "constraintEqualToAnchor:", msg(clip, anchor)), "setActive:", 1)
            _ = msg(msg(msg(root, "heightAnchor"), "constraintGreaterThanOrEqualToAnchor:", msg(clip, "heightAnchor")), "setActive:", 1)
            var fill = msg(msg(root, "heightAnchor"), "constraintEqualToAnchor:", msg(clip, "heightAnchor"))
            _ = msg(fill, "setPriority:", Float32(490))  # (fills a short screen; a taller one's words hold at 750)
            _ = msg(fill, "setActive:", 1)
            _ = msg(self.window, "setContentView:", page)
            self.hold_size()
        else:
            var holder = new("NSStackView")  # centres the app's root in the window
            _ = msg(holder, "setOrientation:", 1)
            _ = msg(holder, "setAlignment:", 9)
            _ = msg(holder, "setEdgeInsets:", Float64(32), Float64(32), Float64(32), Float64(32))
            _ = msg(holder, "addArrangedSubview:", root)
            _ = msg(self.window, "setContentView:", holder)
            self.hold_size()
        self.attach_toast()
        var fit_at = Int(now_ns())
        self.fit_tables()
        self.fit_wraps()
        self.prof[PROF_FIT] += Int(now_ns()) - fit_at
        self.dash_paths()
        self.start_frames()
        if 0 <= self.focus < len(self.widgets) and self.rt.shown.nodes[self.focus].kind == FIELD:
            # Keep typing in the new field, on the next run-loop turn (after AppKit has
            # finished ending the old field's edit), with the cursor at the end.
            _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("focusField:"), self.widgets[self.focus], Float64(0))
        self.focus = -1
        self.add_debug_menu(self_addr)
        self.sync_webviews(self_addr)

    def whole(self, why: String) -> Bool:
        """update_part can't: the window is rebuilt whole (MOJOUI_PARTIAL_TRACE=1 says why). Always False."""
        if self.partial_trace:
            print("PARTIAL: whole (" + why + ")", flush=True)
        return False

    def update_part(mut self, d: Diff, self_addr: Int) -> Bool:
        """(D-10716) A partial rebuild (Diff.partial), as GTK's update_part: the views the diff kept stay as they are (their
        scroll, focus, hover, drawn pictures and constraints); only the new parts are built, only the stacks whose
        children changed lay them out again (stack_children, relaying), only the new labels (and those whose words a patch
        changed) are fitted. A kept view keeps its tag: its node's id (ids) stays with it while the nodes are renumbered.
        False when it can't (a grid's columns or a Board's children changed, a popover, sheet, alert, toast, menu or menu
        bar came or went): the caller rebuilds the whole window (show). MOJOUI_NO_PARTIAL=1 turns it off."""
        var t0 = Int(now_ns())
        var n = len(self.rt.shown.nodes)
        var old_n = len(self.widgets)
        if not self.partial_ok or not d.partial or self.window == 0:
            return self.whole("off" if not self.partial_ok else "not partial")
        if (old_n == 0 or len(d.kept) != n or len(self.rt.before.nodes) != old_n or len(self.outers) != old_n or len(self.ids) != old_n
                or n >= (1 << NODE_BITS) or n == 0 or d.kept[0] != 0):
            return self.whole("the views aren't the screen before")
        var new_of_old = List[Int](length=old_n, fill=-1)
        for j in range(n):
            var o = d.kept[j]
            if o >= old_n:
                return self.whole("a kept node past the old screen")
            if o >= 0:
                new_of_old[o] = j
        for j in d.resync:
            var kind = self.rt.shown.nodes[j].kind
            var o = d.kept[j]
            if o < 0 or self.widgets[o] == 0 or msg(self.widgets[o], "window") != self.window:  # (a popover's or a sheet's stack: its labels are fitted where it's made)
                return self.whole("a stack outside the window")
            if kind == GRID:  # (a grid whose items changed only from some item on: those go, the new ones are added after the rest)
                if self.grid_from(d, j) < 0:
                    return self.whole("a Grid's columns changed")
            elif kind != VSTACK and kind != HSTACK:
                return self.whole("a " + kind_name(kind) + "'s children changed")
            else:
                # (what a stack decides from all its children at once changed (a Spacer or a growing view came or went):
                # its kept views hold what their old places gave them on themselves (a hug, a shrink-to-fit), so the
                # window is built again, D-10756)
                var f_now = self.stack_flags(self.rt.shown, j)
                var f_was = self.stack_flags(self.rt.before, o)
                if f_now[0] != f_was[0] or f_now[1] != f_was[1] or f_now[2] != f_was[2] or f_now[3] != f_was[3] or f_now[4] != f_was[4]:
                    return self.whole("a stack's Spacers or growing views changed")
        var fresh = 0
        for j in range(n):
            if d.kept[j] < 0:
                fresh += 1
                if self.own_window(self.rt.shown.nodes[j].kind):
                    return self.whole("a " + kind_name(self.rt.shown.nodes[j].kind) + " came")
        var gone = 0
        for o in range(old_n):
            if new_of_old[o] < 0:
                gone += 1
                if self.own_window(self.rt.before.nodes[o].kind):
                    return self.whole("a " + kind_name(self.rt.before.nodes[o].kind) + " went")
        if len(self.id_node) + max(fresh - len(self.free_ids), 0) >= (1 << NODE_BITS):
            return self.whole("ids used up")
        for p in d.patches:
            if p.op == SET_SIZE and (d.kept[p.node] < 0 or not self.size_fits(p.node, d.kept[p.node])):
                return self.whole("a size it wasn't built with")
        # The view with the keyboard (a field being edited answers through its field editor): a kept one taken out of
        # its stack and put back loses it, and gets it back below.
        var responder = msg(self.window, "firstResponder")
        var typing = 0
        if responder != 0 and (msg(responder, "isKindOfClass:", cls("NSView")) & 0xFF) != 0:
            typing = responder
            if (msg(responder, "isKindOfClass:", cls("NSTextView")) & 0xFF) != 0 and (msg(responder, "isFieldEditor") & 0xFF) != 0:
                typing = msg(responder, "delegate")
        var typing_node = -1  # (its node before this turn, from its tag: a stream's or a timer's turn has no self.focus, D-10765)
        if typing != 0:
            var tt = msg(typing, "tag")
            var tid = tt & ((1 << NODE_BITS) - 1)
            if (tt >> NODE_BITS) == self_addr and tid < len(self.id_node) and 0 <= self.id_node[tid] < old_n:
                typing_node = self.id_node[tid]
        # The views of each changed stack's children that went (taken out of it in place: relay_in_place).
        var gone_views = List[List[Int]]()  # (a grid's: every item's from the first that changed on, kept ones too: grid_trim)
        for j in d.resync:
            var out = List[Int]()
            var from_item = self.grid_from(d, j) if self.rt.shown.nodes[j].kind == GRID else NO_NODE
            ref old_kids = self.rt.before.nodes[d.kept[j]].children
            for k in range(len(old_kids)):
                var oc = old_kids[k]
                if (new_of_old[oc] < 0 or k >= from_item) and self.outers[oc] != 0:
                    out.append(self.outers[oc])
            gone_views.append(out^)
        # Ids: the kept nodes keep theirs (their views' tags stay right); the rest take the ids of nodes that went, or new ones.
        # (an id freed now isn't handed out in this turn: the gone view lives until the turn ends, and an event already on
        # its way to it would reach the new node; a late event from a view out of the window is dropped too: node_tag,
        # D-10751. Ids freed in earlier turns are reused, so add and remove turns never use them up)
        var freed = List[Int]()
        for o in range(old_n):
            if new_of_old[o] < 0 and 0 <= self.ids[o] < len(self.id_node):
                self.id_node[self.ids[o]] = -1
                freed.append(self.ids[o])
        var ids = List[Int](length=n, fill=-1)
        for j in range(n):
            if d.kept[j] >= 0:
                ids[j] = self.ids[d.kept[j]]
                self.id_node[ids[j]] = j
            elif len(self.free_ids) > 0:
                ids[j] = self.free_ids.pop()
                self.id_node[ids[j]] = j
            else:
                ids[j] = len(self.id_node)
                self.id_node.append(j)
        self.ids = ids^
        for f in freed:
            self.free_ids.append(f)
        # The per-node lists, renumbered (a new node's 0 until it's built).
        var widgets = List[Int](length=n, fill=0)
        var outers = List[Int](length=n, fill=0)
        var shells = List[Int](length=n, fill=0)
        var objects = List[Int](length=n, fill=0)
        var size_w = List[Int](length=n, fill=0)
        var size_h = List[Int](length=n, fill=0)
        var sized = List[Tuple[Int, Int, Int, Int]](length=n, fill=(0, 0, 0, 0))
        for j in range(n):
            var o = d.kept[j]
            if o < 0:
                continue
            widgets[j] = self.widgets[o]
            outers[j] = self.outers[o]
            if o < len(self.shells):
                shells[j] = self.shells[o]
            if o < len(self.objects):
                objects[j] = self.objects[o]
            if o < len(self.size_w):
                size_w[j] = self.size_w[o]
            if o < len(self.size_h):
                size_h[j] = self.size_h[o]
            if o < len(self.sized):
                sized[j] = self.sized[o]
        self.widgets = widgets^
        self.outers = outers^
        self.shells = shells^
        self.objects = objects^
        self.size_w = size_w^
        self.size_h = size_h^
        self.sized = sized^
        self.parents = List[Int](length=n, fill=-1)
        for k in range(n):
            var kk = self.rt.shown.nodes[k].kind
            if kk == HSTACK or kk == VSTACK or kk == TABLE or kk == DRAG or kk == DROP or kk == EMBED or kk == WEBCOMP:
                for c in self.rt.shown.nodes[k].children:
                    self.parents[c] = k
        # Canvases that stay are renumbered; those that went let their surfaces go (frames on the GPU finish first).
        var canvas_gone = False
        for c in self.canvases:
            if c.node < 0 or c.node >= old_n or new_of_old[c.node] < 0:
                canvas_gone = True
        if canvas_gone:
            self.finish_gpu2d(0)
            self.stop_frames()  # (its clock may tick on a canvas that went: started again below)
            var k = len(self.canvases) - 1
            while k >= 0:
                var cn = self.canvases[k].node
                if cn < 0 or cn >= old_n or new_of_old[cn] < 0:
                    self.canvases[k].drop_surfaces()
                    _ = self.canvases.pop(k)
                k -= 1
        for ref c in self.canvases:
            c.node = new_of_old[c.node]
        var kept_canvases = len(self.canvases)
        # (the Field being typed in, in the new numbering: kept, its node now; rebuilt, the node at its place through the
        # diff (place_now), as show() gives the keyboard back by self.focus, D-10757, D-10765)
        var focus_now = -1
        var focus_was = self.focus if 0 <= self.focus < old_n else typing_node
        if 0 <= focus_was < old_n:
            focus_now = new_of_old[focus_was] if new_of_old[focus_was] >= 0 else self.place_now(d, new_of_old, focus_was)
        self.focus = -1
        self.popover_node = new_of_old[self.popover_node] if 0 <= self.popover_node < old_n else -1
        self.sheet_node = new_of_old[self.sheet_node] if 0 <= self.sheet_node < old_n else -1
        self.ime_node = new_of_old[self.ime_node] if 0 <= self.ime_node < old_n else -1
        if self.ime_node < 0:
            self.ime_text = ""
        var pins = List[Int]()
        for i in self.pinned:
            if 0 <= i < old_n and new_of_old[i] >= 0:
                pins.append(new_of_old[i])
        self.pinned = pins^
        var cells = List[Tuple[Int, Int, Int, Int, Int]]()
        for t in self.tcells:
            if 0 <= t[4] < old_n and new_of_old[t[4]] >= 0:
                cells.append((t[0], t[1], t[2], t[3], new_of_old[t[4]]))
        self.tcells = cells^
        # The stacks whose children changed: new children built, kept ones put back, in order.
        var wraps_at = len(self.wraps)
        var buttons_at = len(self.wrap_buttons)
        var cells_at = len(self.tcells)
        var built_at = Int(now_ns())
        self.boxed = -1
        self.relaying = True
        var whole_stacks = 0
        for r in range(len(d.resync)):
            var j = d.resync[r]
            if self.rt.shown.nodes[j].kind == GRID:
                var start = self.grid_from(d, j)
                self.grid_trim(j, self.widgets[j], start, gone_views[r])
                self.grid_items(j, self.widgets[j], start, self_addr)
                continue
            var name = self.rt.shown.nodes[j].name
            var look_at = self.surface_at(name) if name != "" and self.objects[j] == 0 else -1  # (a boxed Board child: its box wears it)
            var insets = self.stack_insets(j, look_at)
            if not self.relay_in_place(j, d.kept[j], self.widgets[j], gone_views[r], look_at, insets[0], insets[1], self_addr):
                whole_stacks += 1  # (what it decides from all its children changed: all of them out and back)
                self.stack_children(j, self.widgets[j], self.rt.shown.nodes[j].kind == VSTACK, look_at, insets[0], insets[1], self_addr)
        self.relaying = False
        # A kept stack that became empty, or stopped being empty, in a column: an empty one is as wide as its nothing
        # (child_fit's weak shrink-to-fit, D-541), one with views isn't (D-10756).
        for j in d.resync:
            ref sn = self.rt.shown.nodes[j]
            var pj = self.parents[j]
            if (sn.kind != VSTACK and sn.kind != HSTACK) or pj < 0 or self.outers[j] == 0:
                continue
            ref pn = self.rt.shown.nodes[pj]
            if pn.kind != VSTACK or sn.w != 0 or sn.fills or pn.align_items == STRETCH:
                continue
            var was_empty = len(self.rt.before.nodes[d.kept[j]].children) == 0
            var now_empty = len(sn.children) == 0
            if was_empty and not now_empty:
                drop_weak_zero(self.outers[j], False)
            elif now_empty and not was_empty:
                weak_zero(self.outers[j], False, True)
        self.prof[PROF_BUILD] += Int(now_ns()) - built_at
        # Views that went out of the window leave the lists that follow views (they go once this turn is over).
        var fresh_labels = List[Int]()
        for k in range(wraps_at, len(self.wraps)):
            if self.wraps[k] != 0:
                fresh_labels.append(self.wraps[k])
        var wraps = List[Int]()
        var wrap_set = Set[Int]()
        for k in range(len(self.wraps)):
            var l = self.wraps[k]
            if l != 0 and (k >= wraps_at or msg(l, "window") != 0):
                wraps.append(l)
                wrap_set.add(l)
        self.wraps = wraps^
        var keeps = List[Tuple[Int, Int]]()
        for c in self.wrap_keeps:
            if c[0] in wrap_set:
                keeps.append(c)
        self.wrap_keeps = keeps^
        var buttons = List[Tuple[Int, Int, Float64, Float64, Float64]]()
        var fresh_buttons = List[Tuple[Int, Int, Float64, Float64, Float64]]()
        for k in range(len(self.wrap_buttons)):
            if k >= buttons_at:
                fresh_buttons.append(self.wrap_buttons[k])
            if k >= buttons_at or msg(self.wrap_buttons[k][0], "window") != 0:
                buttons.append(self.wrap_buttons[k])
        self.wrap_buttons = buttons^
        var tb = List[Int]()
        var tk = List[Int]()
        var tcw = List[Int]()
        var tch = List[Int]()
        for k in range(len(self.tick_boxes)):
            if msg(self.tick_boxes[k], "window") != 0:
                tb.append(self.tick_boxes[k])
                tk.append(self.tick_k[k])
                tcw.append(self.tick_cw[k])
                tch.append(self.tick_ch[k])
        self.tick_boxes = tb^
        self.tick_k = tk^
        self.tick_cw = tcw^
        self.tick_ch = tch^
        var dashes = List[Tuple[Int, Int, Int, Int]]()
        for x in self.dashes:
            if msg(x[0], "window") != 0:
                dashes.append(x)
        self.dashes = dashes^
        var rounds = List[Tuple[Int, Int]]()
        for x in self.rounds:
            if msg(x[0], "window") != 0:
                rounds.append(x)
        self.rounds = rounds^
        self.forget_blanks(False)
        var table_cells = List[Tuple[Int, Int, Int, Int, Int]]()
        for k in range(len(self.tcells)):
            if k >= cells_at or msg(self.tcells[k][1], "window") != 0:
                table_cells.append(self.tcells[k])
        var new_cells = len(self.tcells) > cells_at
        self.tcells = table_cells^
        # The kept views' small changes (a new size onto the constraints it was built with), then the fits.
        var rest = List[Patch]()
        for p in d.patches:
            if p.op == SET_SIZE:
                self.set_size(p.node)
            else:
                rest.append(p.copy())
        self.apply_patches(rest)
        for k in range(n):  # (a kept long list's rows: asked for again, as after patches)
            if self.rt.shown.nodes[k].kind == LAZYLIST and self.widgets[k] != 0 and d.kept[k] >= 0:
                _ = msg(self.widgets[k], "reloadData")
        var fit_at = Int(now_ns())
        for l in self.unfit:  # (words a patch changed since their fit)
            if l in wrap_set:
                fresh_labels.append(l)
        self.unfit = List[Int]()
        if new_cells:
            self.fit_tables()
        self.fit_wraps_of(fresh_labels, fresh_buttons, False)
        self.prof[PROF_FIT] += Int(now_ns()) - fit_at
        self.dash_paths()
        if canvas_gone or len(self.canvases) > kept_canvases:
            self.start_frames()
        if typing != 0 and msg(self.window, "firstResponder") != responder and msg(typing, "window") == self.window:
            if (msg(typing, "isKindOfClass:", cls("NSTextField")) & 0xFF) != 0:  # (the caret at the end, as after a whole rebuild)
                _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("focusField:"), typing, Float64(0))
            else:
                _ = msg(self.window, "makeFirstResponder:", typing)
        elif (typing != 0 and msg(typing, "window") != self.window and 0 <= focus_now < n and self.rt.shown.nodes[focus_now].kind == FIELD
              and self.widgets[focus_now] != 0 and msg(self.widgets[focus_now], "window") == self.window):
            # (the field being typed in was built again: the keyboard goes to the new one, D-10757)
            _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("focusField:"), self.widgets[focus_now], Float64(0))
        self.sync_webviews(self_addr)
        self.wake()
        self.last_partial = True
        if self.partial_trace:
            var kinds = String("")
            for j in range(n):
                if d.kept[j] < 0 and (self.parents[j] < 0 or d.kept[self.parents[j]] >= 0):
                    kinds += " " + kind_name(self.rt.shown.nodes[j].kind)
            print("PARTIAL: new" + kinds)
            print("PARTIAL: " + String(fresh) + " of " + String(n) + " views built, " + String(gone) + " gone, " + String(len(d.resync)) + " stacks laid out again (" + String(whole_stacks) + " all their views) in "
                  + String(Float64((Int(now_ns()) - t0) // 1000) / 1000.0) + " ms", flush=True)
        return True

    def grid_from(self, d: Diff, j: Int) -> Int:
        """Grid node j (new numbering; the diff's kept says its old one): the first item from which its items changed (every
        item before it kept its place; from it on, items are taken out and added again, kept ones as they are). -1: the
        columns changed."""
        ref now = self.rt.shown.nodes[j]
        ref was = self.rt.before.nodes[d.kept[j]]
        if was.value != now.value or was.value < 1:
            return -1
        var p = 0
        while p < len(now.children) and p < len(was.children) and d.kept[now.children[p]] == was.children[p]:
            p += 1
        return p

    def grid_trim(mut self, j: Int, w: Int, start: Int, gone_views: List[Int]):
        """Grid node j's items from item `start` on (their views: gone_views, kept ones too) out of their rows, then the
        rows with nothing left (grid_items puts the items from `start` on after the rest, the kept ones as they are)."""
        var fitted = self.rt.shown.nodes[j].style == 1
        var cols = max(self.rt.shown.nodes[j].value, 1)
        var taken = List[Int]()
        for v in gone_views:
            var piece = msg(v, "superview") if fitted else v  # (a fitted grid's item sits in its column's holder)
            var row = msg(piece, "superview")
            if piece == 0 or row == 0:
                continue
            taken.append(msg(piece, "retain"))
            _ = msg(row, "removeArrangedSubview:", piece)
            _ = msg(piece, "removeFromSuperview")
            if piece != v:  # (the item out of its holder too: a kept one goes into a new one)
                taken.append(msg(v, "retain"))
                _ = msg(piece, "removeArrangedSubview:", v)
                _ = msg(v, "removeFromSuperview")
        var keep_rows = (start + cols - 1) // cols
        var rows = msg(w, "arrangedSubviews")
        var k = msg(rows, "count") - 1
        while k >= keep_rows:
            var row = msg(rows, "objectAtIndex:", k)
            taken.append(msg(row, "retain"))
            _ = msg(w, "removeArrangedSubview:", row)
            _ = msg(row, "removeFromSuperview")
            k -= 1
        for v in taken:
            _ = msg(v, "autorelease")

    def own_window(self, kind: Int) -> Bool:
        """Views shown in a window, menu or layer of their own (a popover, a sheet, an alert, a toast, the menu bar, a
        context menu): one that comes or goes rebuilds the whole window (update_part)."""
        return kind == POPOVER or kind == DIALOG or kind == ALERT or kind == TOAST or kind == MENUBAR or kind == MENU

    def pinned_scroll(self, i: Int) -> Int:
        """Node i's scroll view when it's a pinned Scroll that's built (0: not one)."""
        if i < len(self.widgets) and i < len(self.rt.shown.nodes) and self.rt.shown.nodes[i].kind == SCROLL and self.rt.shown.nodes[i].value == 1:
            return self.widgets[i]
        return 0

    def note_pins(mut self):
        """Before a change: the pinned Scrolls the person scrolled away from their end (more than 4 pt, GTK's on_pin_moved)
        stop following it; back at the end they follow again."""
        var away = List[Int]()
        for i in self.pinned:
            var w = self.pinned_scroll(i)
            if w != 0 and scroll_from_end(w) > 4.0 and i not in away:
                away.append(i)
        self.pin_away = away^

    def remap_pins(mut self, d: Diff):
        """After a rebuild: the Scrolls the person had scrolled away from keep that, by the nodes the diff kept (a full
        rebuild keeps none: every pinned Scroll follows its end again). The theme switch's rebuild takes it too (review C2:
        node numbers from before a shape change matched unrelated nodes)."""
        if d.partial:
            var away = List[Int]()
            for j in range(len(d.kept)):
                if d.kept[j] >= 0 and d.kept[j] in self.pin_away:
                    away.append(j)
            self.pin_away = away^
        else:
            self.pin_away = List[Int]()

    def follow_ends(mut self):
        """After a change (patches, a rebuild, a new size): each pinned Scroll (a log, a chat's transcript) back at its end,
        as GTK's on_pin_changed does when its content or size changes, unless the person had scrolled away from it
        (note_pins). The window is laid out first, once, so the content's new height is known. (It ran before the change
        once, and a rebuilt Scroll was left at its top: goal 106's Mac race shots showed the transcript's top.)"""
        var laid = False
        var keep = List[Int]()
        for i in self.pinned:
            var w = self.pinned_scroll(i)
            if w == 0 or i in keep:
                continue
            keep.append(i)
            if i in self.pin_away:
                continue
            if not laid and self.window != 0:
                _ = msg(msg(self.window, "contentView"), "layoutSubtreeIfNeeded")
                laid = True
            scroll_to_end(w)
        self.pinned = keep^

    def copy_if_asked(mut self):
        """A Clipboard view whose version moved on: its text goes on the general pasteboard as plain text (in test mode the
        private one paste_board() reads, so a test never replaces what the person copied: goal 102, D-12008)."""
        for ref n in self.rt.shown.nodes:
            if n.kind == CLIPBOARD and n.value > 0 and n.value != self.clip_version:
                self.clip_version = n.value
                var board = paste_board()
                _ = msg(board, "clearContents")
                _ = msg(board, "setString:forType:", ns_string(n.text), ns_string("public.utf8-plain-text"))

    def open_if_asked(mut self):
        """A WebFrame whose version moved on: its page opens in the browser (NSWorkspace openURL:)."""
        for ref n in self.rt.shown.nodes:
            if n.kind == EMBED and n.value > 0 and n.value != self.embed_version:
                self.embed_version = n.value
                var url = n.hint if n.hint != "" else n.text
                if is_web_url(url):  # (http and https only, D-576)
                    _ = msg(msg(cls("NSWorkspace"), "sharedWorkspace"), "openURL:", msg(cls("NSURL"), "URLWithString:", ns_string(url)))

    def schedule_effects(mut self, self_addr: Int):
        """One delayed call (effectsDue:) for when the runtime next has a reply or a tick to hand over (Runtime.wake_in);
        an earlier need cancels a later one."""
        var now = now_ns() // 1000
        var w = self.rt.wake_in(now)
        if w < 0 or (self.fx_due >= 0 and self.fx_due <= now + w):
            return
        if self.fx_due >= 0:
            _ = msg(cls("NSObject"), "cancelPreviousPerformRequestsWithTarget:selector:object:", self.target, sel("effectsDue:"), ns_number(self_addr))
        self.fx_due = now + w
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("effectsDue:"), ns_number(self_addr), Float64(w) / 1e6)

    def apply(mut self, d: Diff, self_addr: Int):
        var morph = self.rt.take_transition()
        if morph > 0 and self.window != 0:  # (a view transition: the content's layer crossfades into what this change makes)
            var content = msg(self.window, "contentView")
            _ = msg(content, "setWantsLayer:", 1)
            layer_fade(msg(content, "layer"), morph)
        self.schedule_effects(self_addr)  # (every event comes through here: what it asked for gets its poll)
        self.copy_if_asked()
        self.open_if_asked()
        self.note_pins()  # (followed after the change below: follow_ends)
        if self.window != 0 and self.rt.app.theme().key() != self.theme_key:
            # the theme switched (light/dark, a skin) with or without new views: native views and drawn canvases carry
            # its colours, so the screen is built again (the widgets' views are kept and get the new tokens, D-673)
            self.queue_snapshot(self_addr)
            self.rebuilds += 1
            self.show(self_addr)
            if d.rebuild:  # (new views on the same tick: the scrolled-away Scrolls by the nodes the diff kept, as below)
                self.remap_pins(d)
            self.follow_ends()
            return
        if d.rebuild or len(d.patches) > 0:
            self.queue_snapshot(self_addr)
        if d.rebuild and self.resize_in_place(d):
            self.resized_in_place += 1
        elif d.rebuild:
            self.rebuilds += 1
            var shown_at = Int(now_ns())
            if self.update_part(d, self_addr):  # (only what changed, D-10716; else the whole window)
                self.partials += 1
                self.prof[PROF_PARTIALS] += 1
            else:
                self.show(self_addr)
            self.prof[PROF_SHOW] += Int(now_ns()) - shown_at
            self.prof[PROF_REBUILDS] += 1
            self.remap_pins(d)
            self.follow_ends()
            return
        var patched_at = Int(now_ns())
        self.prof[PROF_PATCHES] += len(d.patches)
        self.apply_patches(d.patches)
        self.refit_grown()
        # Ask for the visible rows of every long list again: row text isn't part of the view.
        for k in range(len(self.rt.shown.nodes)):
            if self.rt.shown.nodes[k].kind == LAZYLIST and self.widgets[k] != 0:
                _ = msg(self.widgets[k], "reloadData")
        self.sync_webviews(self_addr)
        self.wake()
        self.prof[PROF_PATCH] += Int(now_ns()) - patched_at
        if len(d.patches) > 0 or d.rebuild:
            self.follow_ends()

    def apply_patches(mut self, patches: List[Patch]):
        """The diff's small changes onto the views (node numbers of the new screen). SET_SIZE is resize_in_place's (and
        update_part's); SET_MSG needs nothing: events look the message up in rt.shown."""
        for p in patches:
            var w = self.widgets[p.node]
            var kind = self.rt.shown.nodes[p.node].kind
            if kind == WEBCOMP:  # (new props: sync_webviews hands them to its page)
                continue
            if p.op == SET_TEXT and kind == ICON:  # (its new picture, as GTK's goal 81 fix: setTitle: on its NSImageView threw, and the rest of the turn never ran: pnote's New map hung its run, D-10733)
                if w != 0 and self.rt.shown.nodes[p.node].text != "app-logo":
                    var drawing = svg_icon(p.text, Float64(self.rt.shown.nodes[p.node].size)) if self.rt.shown.nodes[p.node].size > 0 else 0
                    _ = msg(w, "setImage:", drawing if drawing != 0 else msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string(sf_symbol(p.text)), 0))
            elif p.op == SET_TEXT and kind != TEXTAREA and kind != DATE and kind != NAVBAR:
                if kind == PARAGRAPH:  # styled runs in place (no widget rebuild on streamed markdown chunks)
                    _ = msg(w, "setAttributedStringValue:", self.paragraph_string(p.node))
                    if w not in self.unfit:
                        self.unfit.append(w)
                elif kind == TEXT:  # (in the words' own attributes: the look's line height, letter spacing)
                    var had = msg(w, "attributedStringValue")
                    var blank = self.blank_of(w) if had == 0 or msg(had, "length") == 0 else 0
                    if blank != 0:  # (built with no words: the attributes it was built with, its line height and letter spacing, D-10732;
                        var now = msg(msg(blank, "mutableCopy"), "autorelease")  # its font and ink as they ended up, a tone set after them, D-10750)
                        if msg(w, "font") != 0:  # (nil into a dictionary throws)
                            _ = msg(now, "setObject:forKey:", msg(w, "font"), ns_string("NSFont"))
                        if msg(w, "textColor") != 0:
                            _ = msg(now, "setObject:forKey:", msg(w, "textColor"), ns_string("NSColor"))
                        var first = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(self.label_text(p.node, p.text)), now)
                        _ = msg(w, "setAttributedStringValue:", first)
                        _ = msg(first, "release")
                    elif had != 0 and msg(had, "length") > 0:
                        var attrs = msg(had, "attributesAtIndex:effectiveRange:", 0, 0)
                        var words = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(self.label_text(p.node, p.text)), attrs)
                        self.set_label(w, had, words)
                        _ = msg(words, "release")
                    else:
                        _ = msg(w, "setStringValue:", ns_string(self.label_text(p.node, p.text)))
                    if w not in self.unfit:  # (its fit, if it wraps, is redone: refit_grown, or the next partial rebuild; an empty label's too: told
                        self.unfit.append(w)  # its no words' 4 pt, "Updated just now" stood a letter wide, D-10731)
                elif kind == FIELD:
                    if from_ns(msg(w, "stringValue")) != p.text:  # don't fight the typist
                        _ = msg(w, "setStringValue:", ns_string(p.text))
                elif kind == BUTTON or kind == TOGGLE or (w != 0 and msg[Int8](w, "respondsToSelector:", sel("setTitle:")) != 0):  # buttons and
                    # checkboxes (a drawn button's title keeps its type and ink); any other view with a title. A kind with none (a
                    # Clipboard's words, a Route's path) takes nothing here: setTitle: on it raised and unwound apply() (goal 102, D-12009)
                    var had = msg(w, "attributedTitle") if kind == BUTTON else 0
                    if had != 0 and msg(had, "length") > 0:
                        var attrs = msg(had, "attributesAtIndex:effectiveRange:", msg(had, "length") - 1, 0)  # (its words' own, not an icon gap's joiner, D-561)
                        var said = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(p.text), attrs)
                        if from_ns(msg(had, "string")).startswith(ICON_GAP_MARK):  # (only a title that had the gap: a tool's icon is over its words)
                            said = self.icon_spaced(w, said, self.surface_at(self.rt.shown.nodes[p.node].name) if self.rt.shown.nodes[p.node].name != "" else -1)
                        if self.rt.shown.nodes[p.node].w == 0:
                            self.retitle_width(w, up(msg[CGPoint](said, "size").x) - up(msg[CGPoint](had, "size").x))
                        _ = msg(w, "setAttributedTitle:", said)
                    elif w != 0 and msg[Int8](w, "respondsToSelector:", sel("setTitle:")) != 0:  # (a view with no title: an exception here ended the turn, D-10733)
                        _ = msg(w, "setTitle:", ns_string(p.text))
            elif p.op == SET_VALUE and (kind == TOGGLE or kind == DROPDOWN or kind == SLIDER or kind == PROGRESS):
                # (only these: a bare SET_VALUE here kept Segmented, Tabs and Radio below from ever being updated, review S3)
                if kind == TOGGLE:
                    _ = msg(w, "setState:", p.number)
                    for q in range(len(self.tick_boxes)):  # (a drawn tick box: its fill and tick again)
                        if self.tick_boxes[q] == w:
                            self.draw_tick(w, self.tick_k[q], p.number != 0)
                elif kind == DROPDOWN:
                    _ = msg(w, "selectItemAtIndex:", p.number)
                elif kind == SLIDER or kind == PROGRESS:
                    _ = msg(w, "setDoubleValue:", Float64(p.number))
            elif p.op == SET_VALUE and (kind == SEGMENTED or kind == TABS):
                if (msg(w, "isKindOfClass:", cls("NSSegmentedControl")) & 0xFF) != 0:
                    _ = msg(w, "setSelectedSegment:", p.number)
                else:  # (the look's track: restyle its buttons)
                    var buttons = msg(w, "arrangedSubviews")
                    for j in range(msg(buttons, "count")):
                        self.style_segment(msg(buttons, "objectAtIndex:", j), j == p.number)
            elif p.op == SET_VALUE and kind == RADIO:
                var buttons = msg(w, "arrangedSubviews")
                for j in range(msg(buttons, "count")):
                    _ = msg(msg(buttons, "objectAtIndex:", j), "setState:", 1 if j == p.number else 0)
            elif p.op == SET_TEXT and kind == TEXTAREA:
                if from_ns(msg(w, "string")) != p.text:  # don't fight the typist
                    _ = msg(w, "setString:", ns_string(p.text))
            elif p.op == SET_TEXT and kind == DATE:
                if date_text(msg(w, "dateValue")) != p.text:  # don't fight someone mid-edit
                    _ = msg(w, "setDateValue:", ns_date(p.text))
            elif p.op == SET_TEXT and kind == NAVBAR:
                var views = msg(w, "arrangedSubviews")
                _ = msg(msg(views, "lastObject"), "setStringValue:", ns_string(p.text))
            elif p.op == SET_IMAGE:
                ref img = self.rt.shown.nodes[p.node]
                _ = msg(w, "setImage:", ns_image(img.pixels, img.spacing, img.size))
            elif p.op == SET_PLACE and w != 0:  # a Board child moved or resized
                ref moved = self.rt.shown.nodes[p.node]
                var box = self.objects[p.node] if p.node < len(self.objects) else 0
                if box != 0:  # (an object in its role's box: the box moves, the content keeps its place inside)
                    _ = msg(box, "setFrame:", Float64(moved.x), Float64(moved.y), Float64(moved.w), Float64(moved.h))
                else:
                    _ = msg(w, "setFrame:", Float64(moved.x), Float64(moved.y), Float64(moved.w), Float64(moved.h))
            # SET_MSG needs nothing: events look the message up in rt.shown.

    def retitle_width(self, w: Int, by: Int):
        """Button w's new title is `by` points wider than its old one: the widths style_button held it to from that title
        move with it (they stayed at the first title's, so a search's results were cut to the names before them: "z-lab/Qwen3…"
        with the row empty beside it, 2027-01-01). A wrapping button's least width is its widest word's: left as it is."""
        if by == 0 or not self.drawn_controls():
            return
        var wrapping = False
        for wb in self.wrap_buttons:
            wrapping = wrapping or wb[0] == w
        var held = msg(w, "constraints")
        for j in range(msg(held, "count")):
            var c = msg(held, "objectAtIndex:", j)
            # (its own width against a number, NSLayoutAttributeWidth; never NSButton's content size ones)
            if msg(c, "firstAttribute") != 7 or msg(c, "secondItem") != 0 or msg(c, "firstItem") != w or cfunc("object_getClass", c) != cls("NSLayoutConstraint"):
                continue
            if wrapping and msg[Float32](c, "priority") >= Float32(1000):
                continue
            _ = msg(c, "setConstant:", msg[Float64](c, "constant") + Float64(by))

    def attach_toast(self):
        """The toast floats over the window's content, near its bottom. Attached once the new screen is the content: built
        into the old content, it went with it (the toast never showed on the Mac, 2026-10-23)."""
        if self.toast == 0 or self.window == 0:
            return
        var content = msg(self.window, "contentView")
        if content == 0 or msg(self.toast, "superview") == content:
            return
        _ = msg(self.toast, "removeFromSuperview")
        _ = msg(content, "addSubview:positioned:relativeTo:", self.toast, 1, 0)  # NSWindowAbove: over everything
        _ = msg(msg(msg(self.toast, "centerXAnchor"), "constraintEqualToAnchor:", msg(content, "centerXAnchor")), "setActive:", 1)
        _ = msg(msg(msg(self.toast, "bottomAnchor"), "constraintEqualToAnchor:constant:", msg(content, "bottomAnchor"), Float64(-24)), "setActive:", 1)

    def in_row(self, i: Int) -> Bool:
        """Whether node i sits in an HStack."""
        return i < len(self.parents) and self.parents[i] >= 0 and self.rt.shown.nodes[self.parents[i]].kind == HSTACK

    def given_height(self, i: Int) -> Bool:
        """Whether row i's height comes from the room it's given, not from its views: it grows down its column, or it is
        stretched down a row that does (omxplorer's side panel: a handle and a column in a row, in the page's row)."""
        var at = i
        while self.in_row(at):
            if not self.rt.shown.nodes[at].fills and self.rt.shown.nodes[self.parents[at]].align_items != STRETCH:
                return False
            at = self.parents[at]
        return self.rt.shown.nodes[at].grows and self.rt.shown.nodes[at].h == 0

    def measure_of(self, role: Int) -> Float64:
        """A role's measure (Surface.max_chars) in points: that many "0"s of the role's own font, as CSS's ch."""
        ref sf = self.look.surfaces[role]
        var size = sf.font_size if sf.font_size > 0 else (self.look.type.body if self.skinned else Float64(13))
        var font = look_font(sf.font if sf.font != "" else self.look.type.family, sf.font_weight if sf.font_weight > 0 else 400, size, self.look.type.tabular)
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
        var zero = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string("0"), attrs)
        return msg[CGPoint](zero, "size").x * Float64(sf.max_chars)

    def paragraph_string(self, i: Int) -> Int:
        """A Paragraph's runs as one attributed string: the paragraph's role gives the type and line height, each run's
        role its own (font, size, weight, ink, a fill behind it); bold, italic (slanted: Geist has no italic face, as the
        browser synthesises it), mono for code, a link underlined."""
        ref node = self.rt.shown.nodes[i]
        var family = self.look.type.family
        var size = self.look.type.body if self.skinned else Float64(13)
        var weight = 400
        var ink = self.pal.ink2 if self.skinned else UInt32(0)
        var lh = size * self.look.type.line if self.skinned else Float64(0)
        var tracking = Float64(0)
        var own = self.surface_at(node.name) if node.name != "" else -1
        # (what its role doesn't set it inherits from the roles around it, as CSS's font and line-height: a card foot's
        # words wear the foot's 11.5 mono and its font-own line, D-531)
        var up_size, up_line, up_font, up_ink = self.ancestor_role(i, 0), self.ancestor_role(i, 1), self.ancestor_role(i, 2), self.ancestor_role(i, 3)
        if up_font >= 0:
            family = self.look.surfaces[up_font].font
        if up_size >= 0:
            size = self.look.surfaces[up_size].font_size
            lh = size * self.look.type.line if self.skinned else Float64(0)
        if up_ink >= 0:
            ink = self.look.surfaces[up_ink].ink
        if up_line >= 0:
            var ul = self.look.surfaces[up_line].line_height
            lh = ul if ul > 0 else Float64(0)
        if own >= 0:
            ref sf = self.look.surfaces[own]
            family = sf.font if sf.font != "" else family
            size = sf.font_size if sf.font_size > 0 else size
            weight = sf.font_weight if sf.font_weight > 0 else weight
            ink = sf.ink if sf.ink != 0 else ink
            if sf.line_height != 0 or sf.font_size > 0:  # (below 0: the font's own line, as a label's, D-509, D-529; none: as inherited)
                lh = sf.line_height if sf.line_height > 0 else (Float64(0) if sf.line_height < 0 or (up_line >= 0 and self.look.surfaces[up_line].line_height < 0) else size * self.look.type.line)
            tracking = sf.tracking
        var para = new("NSMutableParagraphStyle")
        if lh > 0:
            _ = msg(para, "setMinimumLineHeight:", lh)
            _ = msg(para, "setMaximumLineHeight:", lh)
        var out = new("NSMutableAttributedString")
        for r in runs_of(node):
            var rf, rs, rw, rink, fill = family, size, weight, ink, UInt32(0)
            var kern = tracking
            var mono = r.code
            if r.role != "" and r.role != node.name:
                var k = self.surface_at(r.role)
                if k >= 0:
                    ref sf = self.look.surfaces[k]
                    if sf.font != "":
                        rf, mono = sf.font, False
                    rs = sf.font_size if sf.font_size > 0 else rs
                    rw = sf.font_weight if sf.font_weight > 0 else rw
                    rink = sf.ink if sf.ink != 0 else rink
                    fill = sf.fill
                    kern = sf.tracking if sf.tracking != 0 else kern
            if r.bold and rw < 600:
                rw = 700
            var font: Int
            if mono:
                font = look_font(self.look.type.mono, rw, rs) if self.skinned and self.look.type.mono != "" else msg(cls("NSFont"), "monospacedSystemFontOfSize:weight:", rs, Float64(0))
            else:
                font = look_font(rf, rw, rs, self.look.type.tabular) if self.skinned else msg(cls("NSFont"), "boldSystemFontOfSize:" if rw >= 600 else "systemFontOfSize:", rs)
            var attrs = new("NSMutableDictionary")
            _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
            _ = msg(attrs, "setObject:forKey:", ns_rgba(rink) if rink != 0 else msg(cls("NSColor"), "labelColor"), ns_string("NSColor"))
            _ = msg(attrs, "setObject:forKey:", para, ns_string("NSParagraphStyle"))
            if fill != 0:
                _ = msg(attrs, "setObject:forKey:", ns_rgba(fill), ns_string("NSBackgroundColor"))
            if r.italic:
                _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", Float64(0.2)), ns_string("NSObliqueness"))
            if r.href != "":
                _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithInteger:", 1), ns_string("NSUnderline"))
            if kern != 0:  # (the role's letter spacing, as the web's: a heading's tighter tracking, D-526)
                _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", kern), ns_string("NSKern"))
            var piece = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(css_breaks(r.text)), attrs)
            _ = msg(out, "appendAttributedString:", piece)
            _ = msg(piece, "release")
            _ = msg(attrs, "release")
        _ = msg(para, "release")
        return msg(out, "autorelease")

    def set_label(mut self, w: Int, had: Int, words: Int):
        """Label w shows `words` (it showed `had`). When the new words take the same room (their one-line size, rounded
        up to whole points as AppKit's intrinsic size is, the same as the old words'; a wrapping label's also fitting its
        frame on one line), the label's intrinsic size isn't invalidated: NSControl's setter does that for every change,
        which marks the label for constraints and layout (a window layout pass, D-7581); the label is drawn again and
        nothing else is touched. Words that need other room go through the plain setter and lay out (D-7582)."""
        if self.label_inplace and same_room(w, had, words) and quiet_label(w):
            # (its own setter, with the intrinsic-size invalidation it makes skipped for this call: the cell takes the
            # words and the label is marked for drawing; nothing else changes)
            cfunc[NoneType]("objc_setAssociatedObject", w, sel(QUIET_KEY), w, 0)  # OBJC_ASSOCIATION_ASSIGN
            _ = msg(w, "setAttributedStringValue:", words)
            cfunc[NoneType]("objc_setAssociatedObject", w, sel(QUIET_KEY), 0, 0)
            self.labels_in_place += 1
            return
        _ = msg(w, "setAttributedStringValue:", words)
        self.labels_relaid += 1

    def label_text(self, n: Int, text: String) -> String:
        """What TEXT node n's label shows for `text`: its words as the browser lays them out (label_words, D-548, D-549)."""
        return label_words(self.rt.shown.nodes, n) if self.rt.shown.nodes[n].text == text else css_breaks(text)

    def restyle_label(self, w: Int, text: String, k: Int):
        """A label in surface k's type: its font, ink, letter spacing and line height (a table's head and figures)."""
        ref sf = self.look.surfaces[k]
        var font = look_font(sf.font if sf.font != "" else self.look.type.family, sf.font_weight if sf.font_weight > 0 else 400,
                             sf.font_size if sf.font_size > 0 else msg[Float64](msg(w, "font"), "pointSize"), self.look.type.tabular)
        _ = msg(w, "setFont:", font)
        if sf.ink != 0:
            _ = msg(w, "setTextColor:", ns_rgba(sf.ink))
        var attrs = new("NSMutableDictionary")
        _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
        _ = msg(attrs, "setObject:forKey:", msg(w, "textColor"), ns_string("NSColor"))
        if sf.tracking != 0:
            _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", sf.tracking), ns_string("NSKern"))
        var lh = sf.line_height if sf.line_height > 0 else msg[Float64](font, "pointSize") * self.look.type.line
        if lh > 0:
            var para = new("NSMutableParagraphStyle")
            _ = msg(para, "setMinimumLineHeight:", lh)
            _ = msg(para, "setMaximumLineHeight:", lh)
            _ = msg(attrs, "setObject:forKey:", para, ns_string("NSParagraphStyle"))
            var natural = msg[Float64](font, "ascender") - msg[Float64](font, "descender")
            _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", (lh - natural) / 2), ns_string("NSBaselineOffset"))
            _ = msg(msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(Int(lh + 0.5))), "setActive:", 1)
        _ = msg(w, "setAttributedStringValue:", msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(text), attrs))

    def cell_widths(self, child: Int, node: Int) -> Tuple[Float64, Float64]:
        """A table cell's content: (its narrowest: the longest word; its widest: one line), as CSS's min- and max-content."""
        if self.rt.shown.nodes[node].kind != TEXT or (msg(child, "isKindOfClass:", cls("NSTextField")) & 0xFF) == 0:
            var fit = msg[CGPoint](child, "fittingSize")
            return (fit.x, fit.x)
        var said = msg(child, "attributedStringValue")
        if said == 0 or msg(said, "length") == 0:
            return (Float64(0), Float64(0))
        var attrs = msg(said, "attributesAtIndex:effectiveRange:", 0, 0)
        var widest = msg[CGPoint](said, "size").x
        var narrow = Float64(0)
        for word in self.rt.shown.nodes[node].text.split(" "):
            var one = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(String(word)), attrs)
            narrow = max(narrow, msg[CGPoint](one, "size").x)
        return (Float64(Int(narrow + 0.999)), Float64(Int(widest + 0.999)))

    def one_line_words(mut self, n: Int):
        """The words in view n (and in its views) on one line, cut with an ellipsis: a dense table's cell (the web's
        table.dense td .text: nowrap, overflow hidden, text-overflow ellipsis)."""
        if n < 0 or n >= len(self.rt.shown.nodes) or n >= len(self.widgets):
            return
        var kids = self.rt.shown.nodes[n].children.copy()
        var w = self.widgets[n]
        if self.rt.shown.nodes[n].kind == TEXT and w != 0 and (msg(w, "isKindOfClass:", cls("NSTextField")) & 0xFF) != 0:
            cut_with_ellipsis(w)
            _ = msg(w, "setContentCompressionResistancePriority:forOrientation:", Float32(490), 0)
            for k in range(len(self.wraps)):
                if self.wraps[k] == w:
                    self.wraps[k] = 0  # (fit_wraps leaves it alone)
        for c in kids:
            self.one_line_words(c)

    def fit_tables(self):
        """Each Table's columns share its width as a browser's automatic table layout does (GTK's fit_tables): at least
        each column's narrowest, the room up to its widest shared by how much each wants, more room by the widest (D-442)."""
        if len(self.tcells) == 0 or self.window == 0:
            return
        _ = msg(msg(self.window, "contentView"), "layoutSubtreeIfNeeded")
        var start = 0
        while start < len(self.tcells):
            var table = self.tcells[start][0]
            var end = start
            var cols = 0
            while end < len(self.tcells) and self.tcells[end][0] == table:
                cols = max(cols, self.tcells[end][3] + 1)
                end += 1
            var room = msg[CGRect](table, "bounds").width
            var lo = List[Float64](length=cols, fill=0)
            var hi = List[Float64](length=cols, fill=0)
            var tn = -1  # (the Table's node: parents lists stacks only)
            for q in range(len(self.rt.shown.nodes)):
                if self.rt.shown.nodes[q].kind == TABLE and self.tcells[start][4] in self.rt.shown.nodes[q].children:
                    tn = q
                    break
            var dense = tn >= 0 and (self.rt.shown.nodes[tn].style == 1 or self.rt.shown.nodes[tn].style == 2)
            var lims = self.rt.shown.nodes[tn].options.copy() if tn >= 0 else List[String]()
            var caps = List[Int](length=cols, fill=0)  # (a cut column's widest: the web's td max-width, border-box)
            var fixed = List[Int](length=cols, fill=0)  # (a tick column's width: the web's th width)
            for c in range(min(cols, len(lims))):
                var lim = lims[c]
                var digits = String(lim[byte = 1:]) if lim.startswith("T") else (String(lim[byte = 0 : lim.byte_length() - 1]) if lim.endswith("S") else lim)
                var v = 0
                try:
                    v = Int(digits) if digits != "" and lim != "W" else 0
                except:
                    v = 0
                if lim.startswith("T"):
                    fixed[c] = max(v, 1)
                elif dense:
                    caps[c] = v
            for t in range(start, end):
                var cell = self.tcells[t][1]
                var ins = msg[CGRect](cell, "edgeInsets")  # (NSEdgeInsets: top, left, bottom, right)
                var views = msg(cell, "arrangedSubviews")
                var child = 0
                for j in range(msg(views, "count")):
                    var v = msg(views, "objectAtIndex:", j)
                    if (msg(v, "isMemberOfClass:", cls("NSView")) & 0xFF) == 0:  # (not a spacer)
                        child = v
                if child == 0:
                    continue
                var wh = self.cell_widths(child, self.tcells[t][4])
                var col = self.tcells[t][3]
                var a, b = wh[0] + ins.y + ins.height, wh[1] + ins.y + ins.height
                var lim = lims[col] if col < len(lims) else String("")
                if dense and lim != "W" and not lim.startswith("T"):  # (one-line words: the narrowest is the widest, as the browser's
                    a = b                                             # nowrap; a cut column's cells at most its width, the head not: D-493)
                    if (t - start) // cols > 0 and caps[col] > 0:
                        a, b = min(a, Float64(caps[col])), min(b, Float64(caps[col]))
                lo[col] = max(lo[col], a)
                hi[col] = max(hi[col], b)
            var sum_lo = Float64(0)
            var sum_hi = Float64(0)
            var free_hi = Float64(0)
            for c in range(cols):
                if fixed[c] > 0:  # the tick column: the theme's width overall, its box when wider; no share of more room
                    lo[c] = max(lo[c], Float64(fixed[c]))
                    hi[c] = lo[c]
                else:
                    free_hi += hi[c]
                sum_lo += lo[c]
                sum_hi += hi[c]
            if free_hi <= 0:
                free_hi = sum_hi
            # Each column's exact share, then whole points by rounding where each column ends (its edge is the
            # browser's to half a point): each cut to a whole point left the remainder, up to a point a column, to the
            # last one, and the models table's ACCESS column stood 5 pt wide of the web's (D-550, GTK's fit_tables).
            var widths = List[Float64](length=cols, fill=0)
            var exact = Float64(0)
            var edge = 0
            for c in range(cols):
                var v = lo[c]
                if room >= sum_hi and sum_hi > 0:
                    v = hi[c] + ((room - sum_hi) * hi[c] / free_hi if fixed[c] == 0 else Float64(0))
                elif room > sum_lo and sum_hi > sum_lo:
                    v = lo[c] + (room - sum_lo) * (hi[c] - lo[c]) / (sum_hi - sum_lo)
                exact += v
                var next = Int(exact + 0.5)
                widths[c] = Float64(next - edge)
                edge = next
            for t in range(start, end):
                var col = self.tcells[t][3]
                if self.tcells[t][2] == 0 or room <= 0:
                    continue
                _ = msg(self.tcells[t][2], "setConstant:", widths[col])
            start = end
        _ = msg(msg(self.window, "contentView"), "layoutSubtreeIfNeeded")

    def dash_paths(self):
        """Each dashed outline traced around its view's laid-out bounds (the add tile's dashes); each rounded surface's
        corners at most half its size."""
        if len(self.rounds) > 0 and self.window != 0:
            _ = msg(msg(self.window, "contentView"), "layoutSubtreeIfNeeded")
        for rd in self.rounds:
            var rb = msg[CGRect](rd[0], "bounds")
            var half_size = min(rb.width, rb.height) / 2
            if half_size > 0:
                _ = msg(msg(rd[0], "layer"), "setCornerRadius:", min(Float64(rd[1]), half_size))
        for d in self.dashes:
            var b = msg[CGRect](d[0], "bounds")
            var half = Float64(d[3]) / 2
            _ = msg(d[1], "setFrame:", b.x, b.y, b.width, b.height)
            var path = msg(cls("NSBezierPath"), "bezierPathWithRoundedRect:xRadius:yRadius:", b.x + half, b.y + half, b.width - 2 * half, b.height - 2 * half,
                           Float64(d[2]), Float64(d[2]))
            _ = msg(d[1], "setPath:", msg(path, "CGPath"))

    def place_now(self, d: Diff, new_of_old: List[Int], o: Int) -> Int:
        """(D-10765) The node at old node o's place in the new tree when o itself was built again: up from o to its nearest
        kept ancestor, across from the kept sibling before it (nodes put in or taken out above move it) among the new
        siblings up to the next kept one, then down the same children to a node of o's kind (the one as many rebuilt
        siblings on as o was first). -1 when there's no such place."""
        ref before = self.rt.before.nodes
        ref shown = self.rt.shown.nodes
        var path = List[Int]()  # (the child indices below the first rebuilt ancestor, deepest first)
        var cur = o
        var par = -1
        var at = -1
        while True:
            par = -1
            for q in range(len(before)):
                for k in range(len(before[q].children)):
                    if before[q].children[k] == cur:
                        par = q
                        at = k
            if par < 0:
                return -1
            if new_of_old[par] >= 0:
                break
            path.append(at)
            cur = par
        ref old_kids = before[par].children
        var skipped = 0  # (rebuilt siblings between the kept one before it and it)
        var k = at - 1
        while k >= 0 and new_of_old[old_kids[k]] < 0:
            skipped += 1
            k -= 1
        ref new_kids = shown[new_of_old[par]].children
        var start = 0
        if k >= 0:
            start = -1
            for q in range(len(new_kids)):
                if new_kids[q] == new_of_old[old_kids[k]]:
                    start = q + 1
            if start < 0:
                return -1
        var end = start
        while end < len(new_kids) and d.kept[new_kids[end]] < 0:
            end += 1
        var tries = List[Int]()  # (new siblings between the kept ones: o's own count on first, then the rest in order)
        if start + skipped < end:
            tries.append(start + skipped)
        for c in range(start, end):
            if c != start + skipped:
                tries.append(c)
        for c in tries:
            var now = new_kids[c]
            var q = len(path) - 1
            while q >= 0 and path[q] < len(shown[now].children):
                now = shown[now].children[path[q]]
                q -= 1
            if q < 0 and shown[now].kind == before[o].kind:
                return now
        return -1

    def keep_blank(mut self, w: Int, shown: String, attrs: Int):
        """(D-10732) A label built with no words keeps its words' attributes (retained) for its first words: an empty
        attributed string keeps none, so a patch gave them the plain font (a streamed card's name stood 20 pt high, not 21)."""
        if shown != "":
            return
        for k in range(len(self.blank_attrs)):  # (one entry a label: a later call has the fuller attributes, a role's letter
            if self.blank_attrs[k][0] == w:  # spacing first, then its line height and tone, D-10750)
                _ = msg(self.blank_attrs[k][1], "release")
                self.blank_attrs[k] = (w, msg(attrs, "retain"))
                return
        self.blank_attrs.append((msg(w, "retain"), msg(attrs, "retain")))  # (the label retained too while it's listed: one in a popover goes when the popover does)

    def blank_of(mut self, w: Int) -> Int:
        """Label w's kept attributes (autoreleased, no longer kept) if it was built with no words, else 0."""
        for k in range(len(self.blank_attrs)):
            if self.blank_attrs[k][0] == w:
                var b = self.blank_attrs.pop(k)
                _ = msg(b[0], "autorelease")
                return msg(b[1], "autorelease")
        return 0

    def forget_blanks(mut self, every: Bool):
        """Lets the kept attributes of labels go: every one (a whole rebuild), else those whose label left the window."""
        var keep = List[Tuple[Int, Int]]()
        for b in self.blank_attrs:
            if not every and msg(b[0], "window") != 0:
                keep.append(b)
            else:
                _ = msg(b[0], "autorelease")  # (autorelease: a whole rebuild may be running inside one of its views' actions)
                _ = msg(b[1], "release")
        self.blank_attrs = keep^

    def refit_grown(mut self):
        """(D-10731) Words a patch changed in a turn with no rebuild: a wrapping label told the width of its old line (or of
        no words: 4 pt) would wrap its new, longer line at that width until a rebuild refits it (none may come: the stream's
        last words); one whose new line is wider than it was told is fitted now. One a keep holds to its room already wraps
        there, and shorter words fit inside the old width: those wait for the next partial rebuild (unfit)."""
        if len(self.unfit) == 0 or self.window == 0:
            return
        var held = Set[Int]()
        for c in self.wrap_keeps:
            held.add(c[0])
        var wrapping = Set[Int]()
        for l in self.wraps:
            wrapping.add(l)
        var grown = List[Int]()
        var rest = List[Int]()
        for l in self.unfit:
            if l not in wrapping:  # (a label that doesn't wrap has no fit to redo: it leaves the list, D-10758)
                continue
            if l not in held:
                var said = msg(l, "attributedStringValue")
                var line = msg[CGPoint](said, "size").x if said != 0 else 0.0
                if line > msg[Float64](l, "preferredMaxLayoutWidth") + 1:
                    grown.append(l)
                    continue
            rest.append(l)
        self.unfit = rest^
        if len(grown) == 0:
            return
        var fit_at = Int(now_ns())
        self.fit_wraps_of(grown, List[Tuple[Int, Int, Float64, Float64, Float64]](), False)
        self.prof[PROF_FIT] += Int(now_ns()) - fit_at

    def fit_wraps(mut self):
        """Each column label wraps at the width the layout gave it: an NSTextField only wraps at a width it's told, so
        lay out, tell each label its width, lay out again (a long inspector line ran past the panel, GitHub's Mac)."""
        self.unfit = List[Int]()
        self.fit_wraps_of(self.wraps.copy(), self.wrap_buttons.copy(), True)

    def fit_wraps_of(mut self, labels: List[Int], buttons: List[Tuple[Int, Int, Float64, Float64, Float64]], every: Bool):
        """fit_wraps for these labels and wrapping buttons (every: all of them; else a partial rebuild's new ones and the
        ones whose words changed, D-10716: the others keep their fit)."""
        if (len(labels) == 0 and len(buttons) == 0) or self.window == 0:
            return
        var content = msg(self.window, "contentView")
        if len(buttons) > 0:  # (a wrapping button as high as the lines its width needs, D-537)
            _ = msg(content, "layoutSubtreeIfNeeded")
            for wb in buttons:
                var bw = msg[CGRect](wb[0], "frame").width - wb[4]
                if bw <= 0 or wb[2] <= 0:
                    continue
                var r = msg[CGRect](msg(wb[0], "attributedTitle"), "boundingRectWithSize:options:", bw, Float64(100000), 1)  # NSStringDrawingUsesLineFragmentOrigin
                var lines = max(Int(r.height / wb[2] + 0.5), 1)
                _ = msg(wb[1], "setConstant:", Float64(Int(Float64(lines) * wb[2] + 0.5)) + wb[3])
            if len(labels) == 0:
                _ = msg(content, "layoutSubtreeIfNeeded")
                return
        var here = List[Int]()  # (a popover's or a sheet's labels are in their own window: show_popover sets theirs)
        var refit = Set[Int]()
        for l in labels:
            if l != 0 and (msg(l, "isDescendantOf:", content) & 0xFF) != 0 and l not in refit:
                here.append(l)
                refit.add(l)
        var others = List[Tuple[Int, Int]]()
        for c in self.wrap_keeps:
            if every or c[0] in refit:
                _ = msg(c[1], "setActive:", 0)
            else:
                others.append(c)
        self.wrap_keeps = others^
        for l in here:  # one line again, the width the layout allows now: 0 meant "the frame's width" to AppKit, and inside
            _ = msg(l, "setPreferredMaxLayoutWidth:", Float64(100000))  # a scroll view that frame started tiny, so the column shrank to 117 pt (the Report's inspector, 2026-10-24)
        _ = msg(content, "layoutSubtreeIfNeeded")
        for l in here:  # (at most its one line, as CSS's shrink-to-fit min(max-content, room): a short list item told its
            # column's width hugged that width, so a list that should hug its items took the whole column, D-528)
            var room = msg[CGRect](l, "frame").width
            var said = msg(l, "attributedStringValue")
            var line = msg[CGPoint](said, "size").x if said != 0 and msg(said, "length") > 0 else room
            _ = msg(l, "setPreferredMaxLayoutWidth:", min(room, Float64(Int(line + 0.999))))
            if line > room + 1:  # (words that wrap keep the room they wrap in, CSS's min(max-content, room) = room; an
                # NSTextField hugs its widest line, so a long list item stood 612 for the web's 646, D-540)
                var keep = msg(msg(l, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", room)
                _ = msg(keep, "setPriority:", Float32(252))
                _ = msg(keep, "setActive:", 1)
                self.wrap_keeps.append((l, keep))
        _ = msg(content, "layoutSubtreeIfNeeded")

    def resize_in_place(mut self, d: Diff) -> Bool:
        """A partial rebuild whose only change of shape is a view's new width or height (the island morphing, 60 times a
        second): the view's size constraints take the new numbers and every view stays. Rebuilding the window for it
        threw the charts' drawn pictures away each frame (the GitHub Mac runner, 2026-10-23). False: rebuild."""
        if not d.partial or len(d.resync) != 0 or len(d.kept) != len(self.rt.shown.nodes) or len(self.sized) != len(d.kept):
            return False
        for k in range(len(d.kept)):
            if d.kept[k] != k:
                return False
        for p in d.patches:
            if p.op == SET_SIZE and not self.size_fits(p.node, p.node):
                return False  # a size it wasn't built with (or none to change): rebuild
        for p in d.patches:
            if p.op == SET_SIZE:
                self.set_size(p.node)
        return True

    def size_fits(self, node: Int, o: Int) -> Bool:
        """Node `node`'s new size (in the shown view) goes onto the size constraints its view was built with (as old node o):
        no new minimum or maximum, a fixed width or height it had (to change) and still has."""
        ref n = self.rt.shown.nodes[node]
        var was = self.sized[o]
        if n.min_w != was[2] or n.max_w != was[3] or (n.w != was[0] and self.size_w[o] == 0) or (n.h != was[1] and self.size_h[o] == 0):
            return False
        return not ((n.w == 0 and was[0] != 0) or (n.h == 0 and was[1] != 0))

    def set_size(mut self, node: Int):
        """Node `node`'s view takes its new width and height (size_fits said it can)."""
        ref n = self.rt.shown.nodes[node]
        var inset = self.box_inset(node, n.name) if node < len(self.objects) and self.objects[node] != 0 else (0, 0)
        if n.w != self.sized[node][0]:
            _ = msg(self.size_w[node], "setConstant:", Float64(n.w - inset[0]))
        if n.h != self.sized[node][1]:
            _ = msg(self.size_h[node], "setConstant:", Float64(n.h - inset[1]))
        if node < len(self.objects) and self.objects[node] != 0:  # (a boxed object resized: its box too, as SET_PLACE does)
            _ = msg(self.objects[node], "setFrame:", Float64(n.x), Float64(n.y), Float64(n.w), Float64(n.h))
        self.sized[node] = (n.w, n.h, n.min_w, n.max_w)

    # ---------- the Mac report (Debug menu) ----------

    def add_debug_menu(self, self_addr: Int):
        """Debug in the menu bar (whichever menus the screen put there): record a report, take one picture, open its folder."""
        var bar = msg(msg(cls("NSApplication"), "sharedApplication"), "mainMenu")
        if bar == 0 or msg(bar, "itemWithTitle:", ns_string("Debug")) != 0:
            return
        var item = new("NSMenuItem")
        _ = msg(item, "setTitle:", ns_string("Debug"))
        var menu = msg(msg(cls("NSMenu"), "alloc"), "initWithTitle:", ns_string("Debug"))
        _ = msg(menu, "setAutoenablesItems:", 0)
        var actions: List[Tuple[String, String, String]] = [("Record a report", "debugRecord:", "r"), ("Take a snapshot", "debugSnapshot:", "s"),
                                                            ("Open the report folder", "debugOpen:", "")]
        for a in actions:
            var it = msg(menu, "addItemWithTitle:action:keyEquivalent:", ns_string(a[0]), sel(a[1]), ns_string(a[2]))
            _ = msg(it, "setKeyEquivalentModifierMask:", (1 << 20) | (1 << 19))  # ⌘⌥
            _ = msg(it, "setTarget:", self.target)
            _ = msg(it, "setTag:", self_addr)
            if a[1] == "debugRecord:" and self.report.on:
                _ = msg(it, "setState:", 1)
        _ = msg(item, "setSubmenu:", menu)
        _ = msg(bar, "addItem:", item)

    def start_report(mut self):
        if self.report.on:
            return
        self.report.start(self.rt.app.title(), self.window)
        var b = msg[CGRect](msg(self.window, "contentView"), "bounds")
        self.report.note("content: " + pts(b.width) + " x " + pts(b.height) + " pt (told to the app as its size)")
        var bar = msg(msg(cls("NSApplication"), "sharedApplication"), "mainMenu")
        var debug = msg(bar, "itemWithTitle:", ns_string("Debug")) if bar != 0 else 0
        if debug != 0:
            _ = msg(msg(msg(debug, "submenu"), "itemAtIndex:", 0), "setState:", 1)

    def queue_snapshot(mut self, self_addr: Int):
        """A picture once the screen settles (0.4 s after the first change; changes in between share it)."""
        if not self.report.on or self.report.quiet or self.report.pending or self.report.count >= MAX_SHOTS:
            return
        self.report.pending = True
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("debugQueued:"), ns_number(self_addr), Float64(0.4))

    def snapshot(mut self):
        if self.report.quiet:  # (asked for before the measured step began: not inside it)
            self.report.pending = False
            return
        if self.report.on and self.report.count < MAX_SHOTS and self.window != 0 and not self.shots_taken:
            # (a WKWebView draws out of process: cacheDisplayInRect: leaves it blank, so WebKit pictures each first and
            # the last picture to arrive calls this again)
            if webview_shoot(self.webviews) > 0:
                self.shots_taken = True
                return
        self.shots_taken = False
        self.report.pending = False
        if not self.report.on or self.report.count >= MAX_SHOTS or self.window == 0:
            return
        var name = self.report.next_name()
        var content = msg(self.window, "contentView")
        var whole = content
        if (msg(content, "isKindOfClass:", cls("NSScrollView")) & 0xFF) != 0:
            # a screen taller than the window: the whole page, as the web's full-page screenshot and GTK's picture (D-461)
            var doc = msg(content, "documentView")
            if doc != 0 and msg[CGRect](doc, "bounds").height > msg[CGRect](content, "bounds").height + 0.5:
                whole = doc
        var pictured = self.report.save_png(whole, name + ".png", self.webviews)
        var problems = List[String]()
        var dump = self.dump_views(problems)
        self.report.write(name + ".txt", dump)
        var line = "snapshot " + name + ("" if pictured else " (no picture)")
        if self.popover != 0:  # (its own window: drawn into a picture of its own, NNN-popover.png)
            var pv = msg(msg(self.popover, "contentViewController"), "view")
            _ = msg(pv, "layoutSubtreeIfNeeded")
            if msg[CGRect](pv, "bounds").width < 1:  # (not on screen yet, or a runner's popover never shown: drawn at its own size)
                var fit = msg[CGPoint](pv, "fittingSize")
                _ = msg(pv, "setFrameSize:", fit.x, fit.y)
                _ = msg(pv, "layoutSubtreeIfNeeded")
            var shown = self.report.save_png(pv, name + "-popover.png")
            line += " · a popover is open (" + ("in " + name + "-popover.png" if shown else String("no picture")) + ")"
        if self.sheet != 0:
            var shown = self.report.save_png(msg(self.sheet, "contentView"), name + "-dialog.png")
            line += " · a dialog is open (" + ("in " + name + "-dialog.png" if shown else String("no picture")) + ")"
        line += " · " + String(self.rebuilds) + " rebuilds, " + String(self.resized_in_place) + " resized in place since the last"
        self.rebuilds = 0
        self.resized_in_place = 0
        self.report.note(line + " · " + String(len(problems)) + " problems")
        for k in range(min(len(problems), 12)):
            self.report.note("  " + problems[k])
        self.report.cause = "change"

    def node_box(self, i: Int) -> Tuple[Bool, CGRect]:
        """Where node i's view is in the window, in points from the top left (as dump_views measures it: a field's box, a
        label's own words without AppKit's 2 pt each side); False when it has no view."""
        var w = self.widgets[i] if i < len(self.widgets) else 0
        if i < len(self.shells) and self.shells[i] != 0:
            w = self.shells[i]
        if w == 0 or (msg(w, "isKindOfClass:", cls("NSView")) & 0xFF) == 0:
            return (False, CGRect(0, 0, 0, 0))
        var cb = msg[CGRect](msg(self.window, "contentView"), "bounds")
        var b = msg[CGRect](w, "bounds")
        var r = msg[CGRect](w, "convertRect:toView:", b.x, b.y, b.width, b.height, 0)
        ref n = self.rt.shown.nodes[i]
        if (n.kind == TEXT or n.kind == PARAGRAPH) and (i >= len(self.shells) or self.shells[i] == 0):
            var inset = msg[CGRect](w, "alignmentRectInsets")
            r.x += inset.y
            r.width -= inset.y + inset.height
        return (True, CGRect(r.x, cb.height - (r.y + r.height), r.width, r.height))

    def print_tags(self, prefix: String):
        """`TAG: <tag> x,y wxh` for every tagged view whose tag starts with prefix (the tags: step)."""
        _ = msg(msg(self.window, "contentView"), "layoutSubtreeIfNeeded")
        for k in range(len(self.rt.shown.nodes)):
            var name = self.rt.shown.nodes[k].name
            if name == "" or not name.startswith(prefix):
                continue
            var box = self.node_box(k)
            if not box[0]:
                continue
            var r = box[1].copy()
            print("TAG: " + name + " " + pts(r.x) + "," + pts(r.y) + " " + pts(r.width) + "x" + pts(r.height), flush=True)

    def print_words(self, tag: String):
        """`WORDS: TAG = a | b`: the words of every text inside the first view tagged TAG, in reading order (the words: step)."""
        var top = -1
        for k in range(len(self.rt.shown.nodes)):
            if top < 0 and self.rt.shown.nodes[k].name == tag:
                top = k
        if top < 0:
            print("TEST: nothing tagged " + tag, flush=True)
            return
        var said = String("")
        var stack = List[Int]()
        stack.append(top)
        while len(stack) > 0:
            var k = stack.pop()
            ref n = self.rt.shown.nodes[k]
            if (n.kind == TEXT or n.kind == PARAGRAPH) and k < len(self.widgets) and self.widgets[k] != 0:
                var shown = plain_words(from_ns(msg(self.widgets[k], "stringValue")))
                if shown != "":
                    said += (" | " if said != "" else "") + shown
            for c in range(len(n.children) - 1, -1, -1):  # (first child on top: the views in reading order)
                stack.append(n.children[c])
        print("WORDS: " + tag + " = " + said, flush=True)

    def dump_views(self, mut problems: List[String]) -> String:
        """Every node of the screen, indented as the view tree: its kind, text, what it asked for and where AppKit put it."""
        var content = msg(self.window, "contentView")
        var cb = msg[CGRect](content, "bounds")
        var out = String("window content " + pts(cb.width) + " x " + pts(cb.height) + " pt · x, y from the top left\n")
        var watch = env("MOJOUI_CONSTRAINTS")
        out += "kind 'text' [asked] @ x,y w x h  flags\n\n"
        var stack: List[Tuple[Int, Int]] = [(0, 0)]
        while len(stack) > 0:
            var top = stack.pop()
            var i = top[0]
            var depth = top[1]
            ref n = self.rt.shown.nodes[i]
            var line = String("")
            for _ in range(depth):
                line += "  "
            var box = self.objects[i] if i < len(self.objects) else 0
            if box != 0:  # (a Board object's box, then its content: the web lists its .object and its view, both tagged)
                var bb = msg[CGRect](box, "bounds")
                var br = msg[CGRect](box, "convertRect:toView:", bb.x, bb.y, bb.width, bb.height, 0)
                out += line + "Object #" + n.name + " @ " + pts(br.x) + "," + pts(cb.height - (br.y + br.height)) + " " + pts(br.width) + "x" + pts(br.height) + "\n"
                line += "  "
            line += kind_name(n.kind)
            if n.text != "" and n.kind != IMAGE:
                var t = n.text
                if n.text.byte_length() > 60:
                    var cut = 57
                    while cut > 0 and (Int(n.text.as_bytes()[cut]) & 0xC0) == 0x80:  # (not inside a character: "×" at byte 56 crashed it)
                        cut -= 1
                    t = String(n.text[byte=:cut]) + "..."
                line += " '" + t + "'"
            var asked = String("")
            if n.w != 0:
                asked += " w" + String(n.w)
            if n.h != 0:
                asked += " h" + String(n.h)
            if n.grows:
                asked += " grow"
            if n.fills:
                asked += " fill"
            if asked != "":
                line += " [" + String(asked[byte=1:]) + "]"  # (ascii: after the space put there above)
            if n.name != "":
                line += " #" + n.name  # (its tag: scripts/parity.py matches it to the web's data-tag)
            var w = self.widgets[i] if i < len(self.widgets) else 0
            if i < len(self.shells) and self.shells[i] != 0:
                w = self.shells[i]  # (a field's box: what the person sees, and what GTK and the web measure)
            if i == 0 and (n.grows or n.fills) and w != 0:
                # a screen that fills the window: its box is the page it fills, what the window shows (the web's root is
                # the window high and a taller screen overflows it, scrolling the page; the Mac's root is as tall as its
                # content in the page's scroll view: models 710 for the web's 640, D-551)
                w = content
            if w == 0:
                if n.kind != ITEM and n.kind != MENU and n.kind != CLIPBOARD and n.kind != ROUTE and n.kind != DIALOG and n.kind != POPOVER and n.kind != TOAST and n.kind != SPACER:
                    line += "  (no view)"
            elif (msg(w, "isKindOfClass:", cls("NSView")) & 0xFF) != 0:
                var b = msg[CGRect](w, "bounds")
                var r = msg[CGRect](w, "convertRect:toView:", b.x, b.y, b.width, b.height, 0)
                if (n.kind == TEXT or n.kind == PARAGRAPH) and (i >= len(self.shells) or self.shells[i] == 0):  # the text's own box: a label's frame has 2 pt each side (a Paragraph's too, D-536)
                    var inset = msg[CGRect](w, "alignmentRectInsets")  # (NSEdgeInsets: top, left, bottom, right) that GTK's and the web's labels don't
                    r.x += inset.y
                    r.width -= inset.y + inset.height
                var top_y = cb.height - (r.y + r.height)
                line += " @ " + pts(r.x) + "," + pts(top_y) + " " + pts(r.width) + "x" + pts(r.height)
                var flags = String("")
                if (msg(w, "isHiddenOrHasHiddenAncestor") & 0xFF) != 0:
                    flags += " hidden"
                if r.width < 1 or r.height < 1:
                    flags += " ZERO-SIZE"
                    problems.append(kind_name(n.kind) + " '" + n.text + "' (node " + String(i) + ") has no size: " + pts(r.width) + "x" + pts(r.height))
                elif r.x + r.width < 1 or top_y + r.height < 1 or r.x > cb.width - 1 or top_y > cb.height - 1:
                    flags += " OFF-WINDOW"
                    problems.append(kind_name(n.kind) + " '" + n.text + "' (node " + String(i) + ") is outside the window")
                if n.kind == CANVAS:
                    var k = self.canvas_at(i)
                    if k >= 0:
                        flags += " canvas " + String(self.canvases[k].wpx) + "x" + String(self.canvases[k].hpx) + " px drawn v" + String(self.canvases[k].drawn) + " of v" + String(n.value)
                        if self.canvases[k].gpu_frames > 0:
                            flags += " iosurface " + String(self.canvases[k].gpu_frames)
                        if self.canvases[k].wpx == 0:
                            problems.append("canvas node " + String(i) + " (id " + String(n.style) + ") was never drawn")
                if n.kind == CANVAS and n.tip != "":  # (a drawn view's words aren't views: what it says, as VoiceOver reads it)
                    flags += " says '" + n.tip + "'"
                if (n.kind == SCROLL or n.kind == BOARD) and (msg(w, "respondsToSelector:", sel("contentView")) & 0xFF) != 0:
                    # its clip (what the content gets), its bars' style (0 legacy, 1 overlay), the vertical bar's width and
                    # whether it shows, and its content insets (top, left, bottom, right): where a narrow clip's points went
                    var clip = msg[CGRect](msg(w, "contentView"), "frame")
                    var bar = msg(w, "verticalScroller")
                    var ins = msg[CGRect](w, "contentInsets")
                    flags += (" clip " + pts(clip.width) + "x" + pts(clip.height) + " bars " + String(msg(w, "scrollerStyle"))
                              + " vbar " + (pts(msg[CGRect](bar, "frame").width) + ("" if (msg(bar, "isHidden") & 0xFF) == 0 else " unshown") if bar != 0 else "none")  # ("unshown": parity.py skips a line saying " hidden", a hidden view; a hidden bar isn't one, D-518)
                              + " insets " + pts(ins.x) + "," + pts(ins.y) + "," + pts(ins.width) + "," + pts(ins.height))
                if n.kind == ICON or ((n.kind == BUTTON) and n.hint != ""):
                    var name = n.text if n.kind == ICON else n.hint
                    if sf_symbol(name) == "questionmark.square.dashed" and name != "app-logo":
                        flags += " NO-SYMBOL(" + name + ")"
                        problems.append("icon '" + name + "' has no SF Symbol")
                line += flags
            out += line + "\n"
            if n.name != "" and w != 0 and ("," + watch + ",").find("," + n.name + ",").or_else(-1) >= 0:
                # MOJOUI_CONSTRAINTS (tags, comma-separated): what lays this view out vertically, for the report (its
                # hugging and resistance, then every constraint AppKit says affects its height: a row's views standing
                # the row's height on the Mac, D-507). Lines start "~" (scripts/parity.py reads only "@ x,y wxh")
                var axis = 0 if env("MOJOUI_CONSTRAINTS_AXIS") == "h" else 1  # (h: what lays it out across, its width)
                var an = String("h") if axis == 0 else String("v")
                out += line[byte=0 : depth * 2] + "  ~ hug " + an + " " + String(Int(msg[Float32](w, "contentHuggingPriorityForOrientation:", axis)))
                out += " resist " + an + " " + String(Int(msg[Float32](w, "contentCompressionResistancePriorityForOrientation:", axis)))
                if (msg(w, "isKindOfClass:", cls("NSStackView")) & 0xFF) != 0:
                    out += " stack-hug v " + String(Int(msg[Float32](w, "huggingPriorityForOrientation:", 1))) + " h " + String(Int(msg[Float32](w, "huggingPriorityForOrientation:", 0)))
                    out += " align " + String(msg(w, "alignment")) + " dist " + String(msg(w, "distribution"))
                out += "\n"
                var cs = msg(w, "constraintsAffectingLayoutForOrientation:", axis)
                for q in range(min(msg(cs, "count"), 40)):
                    var c = msg(cs, "objectAtIndex:", q)
                    out += line[byte=0 : depth * 2] + "  ~ " + String(Int(msg[Float32](c, "priority"))) + " " + from_ns(msg(c, "description")).replace("\n", " ") + "\n"
                # and what it and the views around it hold weakly there but don't get (AppKit's list leaves out what lost)
                var up = w
                for level in range(6):
                    if up == 0:
                        break
                    var own_cs = msg(up, "constraints")
                    for q in range(msg(own_cs, "count")):
                        var c = msg(own_cs, "objectAtIndex:", q)
                        var pr = msg[Float32](c, "priority")
                        var attr = msg(c, "firstAttribute")  # (3 top, 4 bottom, 8 height, 10 centre Y)
                        if pr < Float32(999) and (attr == 3 or attr == 4 or attr == 8 or attr == 10) == (axis == 1):
                            out += line[byte=0 : depth * 2] + "  ~ up" + String(level) + " " + String(Int(pr)) + " " + from_ns(msg(c, "description")).replace("\n", " ") + "\n"
                    up = msg(up, "superview")
            var kids = n.children.copy()
            var j = len(kids) - 1
            while j >= 0:
                stack.append((kids[j], depth + 1))
                j -= 1
        if mac_at(self.webviews)[].core.state == 1:  # each WebComponent's view, as the host saw it (GTK's WEBVIEW:/WIDGET: lines)
            out += "\n" + webview_report(self.webviews)
        return out^

    def hold_size(mut self):
        """The window's new content view held at the window's content size (HOLD_SIZE). AppKit lets any constraint above
        NSLayoutPriorityWindowSizeStayPut (500) resize a window, and a stack hugs its views along its axis at 750 (hug()):
        a row stretched across the window (root width == the page's clip == the window, required) pulled the window in to
        its own views, 1,100 pt to 771 at the first layout and to 435 when agentchat's reply came (goal 106's Mac race,
        agent A's C2 shots). GTK's window keeps the size it was given or dragged to, and only a minimum grows it: so here.
        Its constants follow every resize (follow_size, from windowDidResize:); a drag relaxes them (live_resize)."""
        var content = msg(self.window, "contentView")
        if content == 0:
            return
        var b = msg[CGRect](content, "bounds")
        self.hold_w = msg(msg(content, "widthAnchor"), "constraintEqualToConstant:", b.width)
        self.hold_h = msg(msg(content, "heightAnchor"), "constraintEqualToConstant:", b.height)
        for c in [self.hold_w, self.hold_h]:
            _ = msg(c, "setPriority:", HOLD_LIVE if self.live_resize else HOLD_SIZE)
            _ = msg(c, "setActive:", 1)

    def follow_size(mut self):
        """The holds take the window's content size now (windowDidResize:, sent from inside the resize, before the next
        layout pass reads them: a test's resize:, the zoom button, a window fitted to its screen, the end of a drag)."""
        if self.hold_w == 0 or self.window == 0:
            return
        var b = msg[CGRect](msg(self.window, "contentView"), "bounds")
        _ = msg(self.hold_w, "setConstant:", b.width)
        _ = msg(self.hold_h, "setConstant:", b.height)

    def live_resizing(mut self, on: Bool):
        """A drag of the window's edge began or ended: the holds step under AppKit's drag (510), then hold the new size."""
        self.live_resize = on
        if not on:
            self.follow_size()
        if self.hold_w != 0:
            for c in [self.hold_w, self.hold_h]:
                _ = msg(c, "setPriority:", HOLD_LIVE if on else HOLD_SIZE)

    def queue_resize(mut self, self_addr: Int):
        """The window says its size changed, often from inside AppKit's own layout pass: the app lays out to the new
        size on the next run-loop turn. Rebuilding there replaced the menu bar mid-layout, and macOS 26 aborts on that
        (the owner's crash report, 2026-10-23: setMainMenu: from windowDidResize: inside layoutIfNeeded). One pending
        turn takes every size a burst of resizes gives."""
        if self.resize_pending:
            return
        self.resize_pending = True
        var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())  # (live: also while an edge is dragged; by the constant, as goal 81 found: the merge, D-8215)
        _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("windowResizeLater:"), ns_number(self_addr), Float64(0), modes)

    def resized(mut self, self_addr: Int):
        """The window's content area changed size: the app lays out to it (App.resize), as on GTK and the web."""
        self.resize_pending = False
        var b = msg[CGRect](msg(self.window, "contentView"), "bounds")
        var w = Int(b.width + 0.5)
        var h = Int(b.height + 0.5)
        if w <= 0 or h <= 0:
            return
        var in_place = self.resized_in_place
        var d = self.rt.resize(w, h)
        self.apply(d, self_addr)
        if not d.rebuild or self.resized_in_place > in_place or self.last_partial:  # (a whole rebuild fitted them already; a partial one only its new views)
            self.fit_tables()
            self.fit_wraps()
        self.dash_paths()
        if self.asked_w > 0 and (w != self.asked_w or h != self.asked_h):
            # the old screen's minimum stopped the window short (omxplorer's labelled ribbon at 1,920 held a jump to 1,440
            # at 1,529): the app has laid out to what it got, maybe to a smaller minimum; the size asked again, once
            var aw = self.asked_w
            var ah = self.asked_h
            self.asked_w = 0
            self.asked_h = 0
            _ = msg(self.window, "setContentSize:", Float64(aw), Float64(ah))
        else:
            self.asked_w = 0
            self.asked_h = 0

    # ---------- canvases ----------

    def canvas_at(self, node: Int) -> Int:
        for k in range(len(self.canvases)):
            if self.canvases[k].node == node:
                return k
        return -1

    def input_activity(mut self, self_addr: Int):
        """(D-8023) Input came: macOS told that someone waits (mojoui.macactivity; off unless MOJOUI_ACTIVITY is set)."""
        if self.activity.touch():
            _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("activityDue:"), ns_number(self_addr), self.activity.due_in())

    def canvas_send(mut self, node: Int, kind: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, zoom: Float64, self_addr: Int,
                    pressure: Float64 = 0):
        if node < 0 or node >= len(self.rt.shown.nodes):
            return  # (its node went)
        if self.report.on and kind != PAN and kind != ZOOM and kind != WHEEL:
            self.report.cause = "canvas " + gesture_name(kind)
            self.report.note("event: canvas node " + String(node) + " " + gesture_name(kind) + " at " + pts(x) + ", " + pts(y))
        self.gpu_input(node)
        self.input_activity(self_addr)
        var d = self.rt.gesture(node, kind, x, y, dx, dy, zoom, pressure)
        self.apply(d, self_addr)
        if kind == PRESS or kind == RELEASE:
            self.prompt_tick()

    def queue_pan(mut self, node: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, pressure: Float64):
        """A drag's point: kept until the next frame, where the app gets every one of them and the screen is worked out once
        (Runtime.queue_pan, D-8063). Anything else that happens comes after them."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return
        self.gpu_input(node)
        self.rt.queue_pan(node, PanPoint(x, y, dx, dy, pressure))
        self.wake()

    def flush_pans(mut self, self_addr: Int):
        if len(self.rt.pan_points) == 0:
            return
        self.input_activity(self_addr)
        var d = self.rt.take_pans()
        self.apply(d, self_addr)

    def ime_caret(self, node: Int) -> Tuple[Float64, Float64, Float64, Float64]:
        """(D-7979) The app's caret on canvas node `node` (canvas points from the top left; x < 0: none)."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return (-1.0, 0.0, 0.0, 0.0)
        return self.rt.app.caret(self.rt.shown.nodes[node].style)

    def takes_text(self, node: Int) -> Bool:
        """Words are being written on canvas `node` (App.takes_text): its keys are the input method's first."""
        return node >= 0 and node < len(self.rt.shown.nodes) and self.rt.shown.nodes[node].kind == CANVAS and self.rt.app.takes_text(self.rt.shown.nodes[node].style)

    def ime_preedit(mut self, node: Int, text: String, self_addr: Int):
        """The composition on canvas `node` is now `text` ("": over): IME_PREEDIT with the caret, as GTK's preedit."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return  # (a late call from a canvas a rebuild took out: what's composed elsewhere stays, D-10767)
        self.ime_text = text
        self.ime_node = node if text != "" else -1
        var r = self.ime_caret(node)
        if env("MOJOUI_IME_TRACE") == "1":
            print("IME: node=" + String(node) + " kind=" + String(self.rt.shown.nodes[node].kind if node >= 0 and node < len(self.rt.shown.nodes) else -1) + " caret=" + String(r[0]) + "," + String(r[1]), flush=True)
        var d = self.rt.text_event(node, IME_PREEDIT, text, r[0], r[1], r[2], r[3], Float64(text.byte_length()))
        self.apply(d, self_addr)

    def ime_commit(mut self, node: Int, text: String, self_addr: Int):
        """Text the input method committed on canvas `node`: IME_COMMIT, and the composition is over."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return  # (as ime_preedit, D-10767)
        var had = self.ime_text != ""
        self.ime_text = ""
        self.ime_node = -1
        if self.rt.trace:
            print("TRACE: event text " + text + " 0 nodes " + String(len(self.rt.shown.nodes)), flush=True)
        var d = self.rt.commit(node, text)
        self.apply(d, self_addr)
        if had:
            var d2 = self.rt.text_event(node, IME_PREEDIT, "")
            self.apply(d2, self_addr)

    def canvas_key(mut self, node: Int, name: String, mods: Int, self_addr: Int):
        """A KEY on canvas node `node` (keyDown, and the test steps that stand for it)."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return
        self.gpu_input(node)
        if self.rt.trace:
            print("TRACE: event key " + name + " 0 nodes " + String(len(self.rt.shown.nodes)), flush=True)
        var d = self.rt.key(node, name, mods)
        self.apply(d, self_addr)
        self.prompt_tick()
        if (mods & 2) != 0 and (name == "v" or name == "V") and node < len(self.rt.shown.nodes) and self.rt.app.takes_paste(self.rt.shown.nodes[node].style):  # (D-7979) a paste: the pasteboard's text for the canvas, as GTK's
            # (goal 82) files copied in Finder, or a picture (a screenshot, an image copied in another app): PASTE_FILE in place of the text
            var files_ok = self.rt.app.takes_paste_files(self.rt.shown.nodes[node].style)
            var files = pasted_files() if files_ok else List[String]()
            if len(files) > 0:
                for f in files:
                    print("PASTE: file " + f, flush=True)
                    var df = self.rt.text_event(node, PASTE_FILE, f)
                    self.apply(df, self_addr)
                return
            var png = pasted_picture() if files_ok else String("")
            if png != "":
                print("PASTE: picture " + png, flush=True)
                var dp = self.rt.text_event(node, PASTE_FILE, png)
                self.apply(dp, self_addr)
                return
            var text = from_ns(msg(paste_board(), "stringForType:", ns_string("public.utf8-plain-text")))
            if text != "":
                var d2 = self.rt.text_event(node, PASTE, text)
                self.apply(d2, self_addr)

    def gpu_input(mut self, node: Int):
        """Input reached canvas node `node`: when it's drawn by gpu2d on Metal, the GPU is woken now if it's idle (it's
        about to draw a frame; D-7540)."""
        if self.g2d == 0 or node < 0 or node >= len(self.rt.shown.nodes):
            return
        if self.rt.shown.nodes[node].hint == "gpu" or self.g2d_force:
            Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)[].metal.wake()

    def tick(mut self, seconds: Float64, self_addr: Int):
        """Every display frame: frame events for canvases that asked, then redraws."""
        self.ticks += 1
        var began = Int(now_ns())
        var frames0 = self.g2d_frames
        if self.ticks == 1:
            self.report.note("frames: first tick")
            start_log("the main loop is running")
        var micro = Int((seconds - self.last_frame) * 1e6) if self.last_frame > 0 and seconds - self.last_frame < 0.25 else 16667
        self.last_frame = seconds
        self.flush_pans(self_addr)
        var k = 0
        self.g2d_defer = True  # (GPU frames are committed, not waited for: shown when they complete, D-7555)
        while k < len(self.canvases):
            var node = self.canvases[k].node
            if self.rt.shown.nodes[node].msg2 != 0:
                var d = self.rt.frame(node, micro)
                self.apply(d, self_addr)
                if d.rebuild:
                    self.g2d_defer = False
                    self.finish_frame()
                    return
            var was = self.canvases[k].drawn
            self.draw_canvas(k, self_addr)
            if k < len(self.canvases) and self.canvases[k].drawn != was:
                self.drew_tick_ns = began
            k += 1
        self.g2d_defer = False
        if self.g2d_frames != frames0:
            self.drew_tick_ns = began
        self.finish_frame()
        self.watch.ticked(began, self.g2d_frames != frames0)
        if not self.idle():
            self.idle_from = 0
        elif self.link != 0:  # nothing to animate or redraw: stop waking up, but not between two events of one gesture (each would wait for a clock to start: D-8060)
            if self.idle_from == 0:
                self.idle_from = Int(now_ns())
            elif Int(now_ns()) - self.idle_from > LINGER_NS:
                self.finish_gpu2d(0)  # (the last frame is shown now: no tick follows)
                self.stop_frames()
        if self.link != 0 and not self.link_is_screen and self.ticks % 30 == 0 and self.clock_mode != "timer" and self.on_screen():  # (the window can be seen again: the screen's clock)
            self.stop_frames()
            self.start_frames()

    def draw_first(mut self, self_addr: Int):
        """The first picture, before the main loop: [NSApp run] first finishes launching (it loads AppKit's Writing Tools
        library, 60 ms or more on an M4), and the window would stand empty until then. Only the drawing: no frame event, and
        the linger isn't counted yet; both begin with the main loop's first tick, which draws whatever this left undrawn."""
        if len(self.canvases) == 0 or self.window == 0:
            return
        _ = msg(self.window, "layoutIfNeeded")  # (the canvases' real bounds)
        self.g2d_defer = True
        var screens = self.rebuilds + self.resized_in_place
        var whole = len(self.canvases) > 0
        var k = 0
        while k < len(self.canvases):
            self.draw_canvas(k, self_addr)
            if self.rebuilds + self.resized_in_place != screens:  # (its draw changed the screen: new views, not laid out; the first tick draws them)
                whole = False
                break
            whole = whole and self.canvases[k].wpx != 0
            k += 1
        self.g2d_defer = False
        self.finish_gpu2d(0)  # (shown now: the next tick is a launch away)
        _ = msg(self.window, "displayIfNeeded")
        _ = msg(cls("CATransaction"), "flush")
        if whole:
            start_log("the first picture is with the window server")

    def finish_frame(mut self):
        """After a frame's draws: the window draws and commits its own views, then GPU frames are shown oldest first,
        leaving g2d_keep of them in flight (the next frame shows them; tick shows the last when it stops) (D-7555)."""
        self.finish_ready()
        if len(self.g2d_pk) <= self.g2d_keep:
            return
        if self.window != 0:
            _ = msg(self.window, "displayIfNeeded")
            _ = msg(cls("CATransaction"), "flush")  # (layer-backed views draw into their layers when it commits: now)
        self.finish_gpu2d(self.g2d_keep)

    def idle(self) -> Bool:
        for ref c in self.canvases:
            if self.rt.shown.nodes[c.node].msg2 != 0 or c.drawn != self.rt.shown.nodes[c.node].value or c.wpx == 0:
                return False
        return True

    def wake(mut self):
        """Something may need drawing (a new version, frames, a new size): tick again."""
        self.start_frames()

    def prompt_tick(mut self):
        """(c31) A key or a press: its frame is drawn right after the event, not at the clock's next tick, also while the
        clock runs (measured on the Mac at 144 Hz: the wait for the next tick was 0–5.7 ms of a key's 8–17). Moves and
        scrolls keep to the clock (a stream draws at the screen's rate); the tick that follows finds nothing new and
        draws nothing. MOJOUI_PROMPT_INPUT=0: as before (A/B)."""
        if len(self.canvases) == 0 or self.prompt_due or env("MOJOUI_PROMPT_INPUT") == "0":
            return
        self.prompt_due = True
        var modes = msg(cls("NSArray"), "arrayWithObject:", self.common_modes if self.common_modes != 0 else common_modes_constant())  # (never the look-alike string: D-8060, D-8215)
        _ = msg(self.canvases[0].view, "performSelector:withObject:afterDelay:inModes:", sel("canvasFrame:"), 0, Float64(0), modes)

    def on_screen(self) -> Bool:
        """Whether any of the window shows (not hidden, covered whole, minimized, or on a locked screen)."""
        return self.window != 0 and (msg(self.window, "occlusionState") & 2) != 0  # NSWindowOcclusionStateVisible

    def stop_frames(mut self):
        if self.link == 0:
            return
        _ = msg(self.link, "invalidate")
        if self.link_is_screen:
            _ = msg(self.link, "release")
        self.link = 0
        self.idle_from = 0
        self.drop_backup()
        if self.clock_log:
            print("FRAMES: stopped at " + String(self.ticks) + " ticks", flush=True)

    def drop_backup(mut self):
        if self.backup != 0:
            _ = msg(self.backup, "invalidate")
            self.backup = 0

    def start_frames(mut self):
        """Ticks every canvas once a frame, by the clock of the screen the window is on, until they have been idle for a while;
        when no clock was running, a first tick comes right after the event that asked (D-8060). A screen's clock that doesn't
        tick (a window that can't be seen, a locked screen) is replaced by the 60 Hz NSTimer (frameCheck:). Both in the common
        run-loop modes: they keep ticking while a slider or a menu tracks the mouse."""
        if len(self.canvases) == 0:
            return
        self.idle_from = 0
        if self.link != 0:
            return
        if self.common_modes == 0:
            self.common_modes = common_modes_constant()
        var screen = self.clock_mode != "timer"
        if screen:  # (goal 81: no frames while a window that was seen can't be seen; windowDidChangeOcclusionState: starts them again)
            if self.on_screen():
                self.seen_on_screen = True
            elif self.seen_on_screen and not self.test_run:
                self.watch_hidden()  # (windowDidChangeOcclusionState: starts them again; a look every half second in case it came early)
                return
            else:
                screen = False  # (not up yet, or a locked screen from the start: the timer; the first frames don't wait for a screen)
        if screen:
            self.link = msg(self.window, "displayLinkWithTarget:selector:", self.canvases[0].view, sel("canvasFrame:"))
            if self.link != 0:
                self.link = msg(self.link, "retain")
                self.link_is_screen = True
                if self.clock_mode != "dead":  # (dead: made and never run, so the stand-in is tested: goal 81 M7)
                    _ = msg(self.link, "addToRunLoop:forMode:", msg(cls("NSRunLoop"), "mainRunLoop"), self.common_modes)
                self.link_seen = self.link_ticks
                self.check_frames()
        if self.link == 0:
            self.link_is_screen = False
            self.link = self.frame_timer()
        self.watch.started()
        if self.clock_log:
            print("FRAMES: started " + ("screen" if self.link_is_screen else "timer") + " at " + String(self.ticks) + " ticks", flush=True)
        if not self.prompt_due:
            self.prompt_due = True
            var modes = msg(cls("NSArray"), "arrayWithObject:", self.common_modes)
            _ = msg(self.canvases[0].view, "performSelector:withObject:afterDelay:inModes:", sel("canvasFrame:"), 0, Float64(0), modes)
        if self.ticks == 0:
            self.report.note("frames: " + ("the screen's clock" if self.link_is_screen else "timer") + " started for " + String(len(self.canvases)) + " canvases (" + ("ok" if self.link != 0 else "NO CLOCK") + ")")

    def frame_timer(self) -> Int:
        var t = msg(cls("NSTimer"), "timerWithTimeInterval:target:selector:userInfo:repeats:", Float64(1.0 / 60.0), self.canvases[0].view, sel("canvasFrame:"), 0, 1)
        _ = msg(msg(cls("NSRunLoop"), "mainRunLoop"), "addTimer:forMode:", t, self.common_modes)
        return t

    def check_frames(mut self):
        """Looks at the screen's clock again in 0.1 s (frameCheck:); one look is on its way at a time."""
        if self.check_due:
            return
        self.check_due = True
        var modes = msg(cls("NSArray"), "arrayWithObject:", self.common_modes)
        _ = msg(self.canvases[0].view, "performSelector:withObject:afterDelay:inModes:", sel("frameCheck:"), 0, Float64(0.1), modes)

    def frames_checked(mut self):
        """0.1 s later: the screen's clock has ticked, or the timer takes its place."""
        self.check_due = False
        if self.link == 0 or not self.link_is_screen or len(self.canvases) == 0:
            return
        if self.seen_on_screen and not self.test_run and not self.on_screen():  # (goal 81: it can't be seen: no frames, not the timer's)
            self.finish_gpu2d(0)
            self.stop_frames()
            if not self.idle():  # (D-8905, the merge-79-81 review: something animates, so look again until it is seen; macOS's
                self.watch_hidden()  # notice of its return can come before it counts as visible, and nothing else would start them)
            return
        self.check_frames()
        if self.link_ticks != self.link_seen:
            self.link_seen = self.link_ticks
        elif self.backup == 0:  # (until the screen's clock ticks: ticked_by)
            self.backup = self.frame_timer()
            if self.watch.on:
                print("FRAMEWATCH: the screen's clock doesn't tick: timer", flush=True)
            if self.clock_log:
                print("FRAMES: the screen's clock doesn't tick: timer", flush=True)
            self.report.note("frames: the screen's clock doesn't tick, the timer stands in")

    def watch_hidden(mut self):
        """(goal 81, b9250c55) Frames wait for the window to be seen again: looked at every half second (macOS's notice can
        come before the window counts as visible), until it is or nothing needs drawing."""
        if self.hidden_watch or len(self.canvases) == 0:
            return
        self.hidden_watch = True
        var modes = msg(cls("NSArray"), "arrayWithObject:", self.common_modes)
        _ = msg(self.canvases[0].view, "performSelector:withObject:afterDelay:inModes:", sel("hiddenCheck:"), 0, Float64(0.5), modes)

    def hidden_checked(mut self):
        """Half a second later: seen again yet?"""
        self.hidden_watch = False
        if self.link != 0 or self.idle():
            return
        if self.on_screen():
            self.wake()
        else:
            self.watch_hidden()

    def occlusion_changed(mut self):
        """(goal 81) The window came on screen, or nothing of it shows any more. MOJOUI_FRAME_CLOCK=early (a test): every notice
        reads the window as not shown yet, as macOS's notice of a return sometimes does (D-8905)."""
        if self.clock_mode == "timer":
            return
        if self.on_screen() and self.clock_mode != "early":
            self.seen_on_screen = True
            if self.link != 0 and not self.link_is_screen:  # (the first frames' timer: the screen's clock now)
                self.stop_frames()
            self.wake()
        elif self.seen_on_screen and not self.test_run:
            self.finish_gpu2d(0)
            self.stop_frames()
            if not self.idle():  # (D-8905: an animating window restored from the Dock would stay frozen when this notice came early)
                self.watch_hidden()

    def ticked_by(mut self, clock: Int):
        """Which clock this tick is from (0: the one right after the event that started it). A tick right after an input draws
        lean (c32: the tiles' background work waits for the clock's next tick; MOJOUI_INPUT_LEAN=0: as before)."""
        if self.g2d != 0:
            Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)[].tiles.lean = clock == 0 and env("MOJOUI_INPUT_LEAN") != "0"
        if clock == 0:
            self.prompt_due = False
        elif clock == self.link:
            self.link_ticks += 1
            if self.link_is_screen:
                self.drop_backup()

    def keep_views(mut self, self_addr: Int):
        """(D-8016) The window is closing: a tiled canvas whose view is settled but not kept yet (a note opened and left
        within a second) is drawn up to three times more, now, so the next open shows it."""
        if self.g2d == 0:
            return
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)
        if not g[].tiles.keeping_due():
            return
        var t0 = Int(now_ns())
        g[].tiles.hurry = True
        for k in range(len(self.canvases)):
            for _ in range(3):
                if Int(now_ns()) - t0 > 200_000_000:
                    break
                self.canvases[k].drawn = -1
                self.draw_canvas(k, self_addr)
                if not g[].more:
                    break
        g[].tiles.hurry = False
        if env("MOJOUI_SNAP_LOG") == "1":
            print("SNAP: closing: kept in " + one_decimal(Float64(Int(now_ns()) - t0) / 1e6) + " ms", flush=True)

    def draw_canvas(mut self, k: Int, self_addr: Int):
        """Asks the app to paint canvas k at its real pixel size (if its size or version changed); the first picture
        drawn notes the process's age (firstscreen:, D-7988)."""
        var drawn0 = self.canvases[k].drawn
        var g0 = self.g2d_frames
        self._draw_canvas(k, self_addr)
        if self.first_draw_age_ms < 0 and k < len(self.canvases) and (self.canvases[k].drawn != drawn0 or self.g2d_frames != g0):
            self.first_draw_age_ms = process_age_ms()
            start_log("the first picture")

    def _draw_canvas(mut self, k: Int, self_addr: Int):
        """Asks the app to paint canvas k at its real pixel size (if its size or version changed)."""
        var view = self.canvases[k].view
        var node = self.canvases[k].node
        var bounds = msg[CGRect](view, "bounds")
        var scale = msg[Float64](self.window, "backingScaleFactor") if self.window != 0 else 2.0
        var wpx = Int(bounds.width * scale + 0.5)
        var hpx = Int(bounds.height * scale + 0.5)
        var version = self.rt.shown.nodes[node].value
        if wpx <= 0 or hpx <= 0 or (wpx == self.canvases[k].wpx and hpx == self.canvases[k].hpx and version == self.canvases[k].drawn):
            return
        if self.g2d_why == "" and (self.rt.shown.nodes[node].hint == "gpu" or self.g2d_force):
            if self.draw_gpu2d(k, wpx, hpx, scale, bounds, version, self_addr):
                return
        if len(self.canvases[k].pixels) != wpx * hpx:
            self.canvases[k].pixels = List[UInt32](length=wpx * hpx, fill=0)
        var surface = Surface(Int(self.canvases[k].pixels.unsafe_ptr()), wpx, hpx, scale)
        comptime if MAC_GPU:
            self.offer_iosurface(k, wpx, hpx, surface)
        var d = self.rt.draw(node, surface)
        if wpx != self.canvases[k].wpx or hpx != self.canvases[k].hpx:
            self.report.note("canvas node " + String(node) + " (id " + String(self.rt.shown.nodes[node].style) + ") drew " + String(wpx) + "x" + String(hpx) + " px, "
                             + pts(bounds.width) + "x" + pts(bounds.height) + " pt")
        var on_gpu = False
        comptime if MAC_GPU:
            on_gpu = self.show_iosurface(k, surface, bounds)
        if not on_gpu and not self.show_pixels(k, wpx, hpx, bounds):
            return
        self.canvases[k].wpx = wpx
        self.canvases[k].hpx = hpx
        self.canvases[k].drawn = version if not surface.again else -1  # mid-animation (the draw asked for another frame: the word card's letters, D-7894): drawn again next tick, as GTK's
        self.apply(d, self_addr)

    def show_pixels(mut self, k: Int, wpx: Int, hpx: Int, bounds: CGRect) -> Bool:
        """The canvas's CPU pixels into its image view (a CGImage copy). False: no CGImage could be made."""
        var image = cg_image(self.canvases[k].pixels, wpx, hpx)
        if image == 0:
            self.report.note("canvas node " + String(self.canvases[k].node) + ": no CGImage from its pixels")
            return False
        var picture = msg(msg(cls("NSImage"), "alloc"), "initWithCGImage:size:", image, bounds.width, bounds.height)
        _ = msg(self.canvases[k].view, "setImage:", picture)
        _ = msg(picture, "release")
        cfunc[NoneType]("CGImageRelease", image)
        return True

    def gpu2d(mut self) -> Int:
        """The Metal renderer for .gpu() canvases (made the first time one draws: the shaders compile once, the pipelines
        and stencil states are built once), or 0 when Metal can't be set up: g2d_why says why, the backend name says
        cpu from then on, and those canvases take the CPU path."""
        if self.g2d == 0 and self.g2d_why == "":
            var t0 = Int(now_ns())
            var p = alloc(Layout[MetalCanvas2D].single()).unsafe_leak()  # (lives as long as the app)
            p.unsafe_write(MetalCanvas2D())
            if not p[].metal.ok:
                self.g2d_why = p[].metal.why
                set_backend_name("cpu (" + self.g2d_why + ")")
                print("mojoui: gpu2d: no Metal path (" + self.g2d_why + "); GPU canvases are drawn on the CPU", flush=True)
                self.report.note("gpu2d: no Metal path (" + self.g2d_why + ")")
                return 0
            self.g2d = Int(p)
            var ms = Float64(Int(now_ns()) - t0) / 1e6
            # the main thread draws these frames: it asks for the interactive class (a user is dragging), as an app's main
            # thread launched by the Finder has; one started from a shell inherits the shell's (D-7539)
            var qos0 = cfunc[UInt32]("qos_class_self")
            if env("MOJOUI_QOS") != "0":
                _ = cfunc[Int32]("pthread_set_qos_class_self_np", UInt32(0x21), Int32(0))  # QOS_CLASS_USER_INTERACTIVE
            var qos1 = cfunc[UInt32]("qos_class_self")
            print("mojoui: gpu2d on Metal (" + p[].metal.name + "): GPU canvases are drawn by our renderer, set up in " + one_decimal(ms) + " ms; main thread QoS "
                  + String(Int(qos0)) + " → " + String(Int(qos1)) + " (33 interactive, 25 initiated, 21 default, 0 unspecified)", flush=True)
            self.report.note("gpu2d: Metal on " + p[].metal.name + " (set up in " + one_decimal(ms) + " ms)")
        return self.g2d

    def ring_pick(mut self, k: Int, wpx: Int, hpx: Int, mtl: Int) -> Int:
        """An IOSurface of canvas k's ring (wpx × hpx) that Core Animation isn't showing, made when the size changes; the
        ring grows past three (to six) rather than tear or copy when the window server holds them all. -1: none.
        (Not a CAMetalLayer: presenting drawables let the system pace the app to the display and lower its clocks
        until each frame took ~8.5 ms, D-7535.)"""
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=mtl)
        ref c = self.canvases[k]
        if c.sw != wpx or c.sh != hpx:
            for s in c.surfaces:  # (the old size's: released below, their wraps first)
                c.retired.append(s)
            c.surfaces.clear()
            for _ in range(3):
                var s = io_surface(wpx, hpx)
                if s == 0:
                    break
                c.surfaces.append(s)
            c.sw = wpx
            c.sh = hpx
            c.next = 0
            if len(c.surfaces) == 0:
                self.report.note("canvas node " + String(c.node) + ": no IOSurface of " + String(wpx) + "x" + String(hpx) + " px")
        for x in c.retired:  # (forget drains every frame in flight first, D-7555: nothing still uses them)
            g[].metal.forget(x)
            cfunc[NoneType]("CFRelease", x)
        c.retired.clear()
        var n = len(c.surfaces)
        for j in range(n):
            var at = (c.next + j) % n
            var flying = False  # (committed, not yet shown: Core Animation doesn't hold it yet, the GPU does)
            for x in self.g2d_ps:
                if x == c.surfaces[at]:
                    flying = True
            if not flying and cfunc[UInt8]("IOSurfaceIsInUse", c.surfaces[at]) == 0:
                return at
        if n > 0 and n < 6:
            var s = io_surface(wpx, hpx)
            if s != 0:
                c.surfaces.append(s)
                return n
        return -1

    def layer_show(mut self, k: Int, s: Int, bounds: CGRect):
        """A sublayer of canvas k's view shows IOSurface s as its contents (Core Animation reads that memory: no copy)."""
        ref c = self.canvases[k]
        if c.layer == 0:
            _ = msg(c.view, "setWantsLayer:", 1)
            _ = msg(c.view, "setImage:", 0)
            c.layer = msg(msg(cls("CALayer"), "alloc"), "init")
            _ = msg(c.layer, "setContentsGravity:", ns_string("resize"))
            _ = msg(msg(c.view, "layer"), "addSublayer:", c.layer)
        _ = msg(cls("CATransaction"), "begin")
        _ = msg(cls("CATransaction"), "setDisableActions:", 1)  # (no implicit fade between frames)
        _ = msg(c.layer, "setFrame:", Float64(0), Float64(0), bounds.width, bounds.height)
        _ = msg(c.layer, "setContents:", s)
        _ = msg(c.layer, "setHidden:", 0)
        _ = msg(cls("CATransaction"), "commit")

    def draw_gpu2d(mut self, k: Int, wpx: Int, hpx: Int, scale: Float64, bounds: CGRect, version: Int, self_addr: Int) -> Bool:
        """Canvas k on the GPU (goal 75 M3): the app's Scene (draw_scene) → gpu2d's batches, layer by layer (unchanged
        layers keep theirs, D-7533) → Metal into a free IOSurface of the canvas's ring (one no frame in flight holds)
        and handed to Core Animation as a layer's contents (no copy) once the GPU completed it: at once, or, inside tick
        and framebench (g2d_defer), when the frame's completed handler says so or a later frame needs the slot, never
        blocking on the frame just committed (D-7555). When Metal can't take the frame (no free IOSurface, a failed
        command buffer) the same batches are drawn by gpu2d's CPU executor and shown as before. False: the app draws no
        Scene (the host's usual path draws it)."""
        var addr = self.gpu2d()
        if addr == 0:
            return False
        if len(self.g2d_pk) > 0 and not self.g2d_defer:  # (a waited-for draw: whatever is in flight is shown first)
            self.finish_gpu2d(0)
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=addr)
        if not self.g2d_notify:  # (frames committed without waiting are shown from the main queue when they complete)
            g[].metal.notify(self_addr, fn_address(on_gpu2d_done[Self.A]))
            self.g2d_notify = True
        var node = self.canvases[k].node
        var t0 = Int(now_ns())
        g[].scene.reset(wpx, hpx, scale)
        var r = self.rt.draw_scene(node, g[].scene)
        if not r[0]:
            return False
        var t1 = Int(now_ns())
        if len(self.g2d_pk) > self.g2d_keep:  # (no more than g2d_keep + 1 frames in flight)
            self.finish_gpu2d(self.g2d_keep)
        var at = self.ring_pick(k, wpx, hpx, addr)
        var on_gpu = False
        var pending = False
        if at >= 0:
            var s = self.canvases[k].surfaces[at]
            var defer = self.g2d_defer and self.g2d_defer_on
            on_gpu = g[].render_scene(node, s, wpx, hpx, 0, not defer)
            self.g2d_parts[0] = Float64(t1 - t0) / 1e6
            self.g2d_parts[1] = g[].build_ms
            self.g2d_parts[2] = Float64(Int(now_ns()) - t1) / 1e6 - g[].build_ms
            self.g2d_parts[4] = Float64(g[].rebuilt)
            self.g2d_parts[5] = Float64(g[].kept)
            self.g2d_parts[6] = Float64(g[].grown)
            self.g2d_parts[7] = Float64(g[].groups)
            self.g2d_parts[8] = Float64(g[].metal.drawn_groups)
            self.g2d_parts[11] = g[].metal.idle_ms
            self.g2d_parts[12] = Float64(g[].metal.woken)
            if on_gpu and defer:  # (committed: shown when it completes, finish_ready / show_oldest)
                pending = True
                self.g2d_pk.append(k)
                self.g2d_pat.append(at)
                self.g2d_ps.append(s)
                self.g2d_pw.append(wpx)
                self.g2d_ph.append(hpx)
                self.g2d_pscale.append(scale)
                self.g2d_pb.append(bounds.copy())
                self.g2d_pt.append(Int(now_ns()))
                self.canvases[k].next = (at + 1) % len(self.canvases[k].surfaces)
                self.canvases[k].gpu_frames += 1
                self.g2d_frames += 1
            elif on_gpu:
                self.g2d_done.append(g[].metal.gpu_ms)
                self.gpu2d_shown(k, at, bounds, True)
        if not on_gpu:
            self.gpu2d_cpu(k, wpx, hpx, scale, bounds, False)
        if wpx != self.canvases[k].wpx or hpx != self.canvases[k].hpx:
            self.report.note("canvas node " + String(node) + " (id " + String(self.rt.shown.nodes[node].style) + ") drew " + String(wpx) + "x" + String(hpx)
                             + " px on the " + ("GPU (gpu2d, Metal)" if on_gpu else "CPU (gpu2d's executor)") + (" (committed, shown when it completes)" if pending else ""))
        self.canvases[k].wpx = wpx
        self.canvases[k].hpx = hpx
        self.canvases[k].drawn = version if not (g[].scene.again or g[].more) else -1  # (mid-animation, or tiles still to raster (D-7993): drawn again next frame, as GTK)
        g[].end_frame()
        self.apply(r[1], self_addr)
        return True

    def gpu2d_shown(mut self, k: Int, at: Int, bounds: CGRect, count: Bool):
        """Canvas k's GPU frame is complete in ring slot `at`: Core Animation shows it (`count`: it's counted now, not
        when it was committed)."""
        ref c = self.canvases[k]
        if c.gpu_frames == 0 or (not count and c.gpu_frames == 1):
            self.report.note("canvas node " + String(c.node) + ": drawn by gpu2d on Metal into an IOSurface, shown without a copy")
        self.layer_show(k, c.surfaces[at], bounds)
        if not self.shown_any:
            self.shown_any = True
            start_log("the first picture is shown")
        if count:
            self.canvases[k].next = (at + 1) % len(self.canvases[k].surfaces)
            self.canvases[k].gpu_frames += 1
            self.g2d_frames += 1

    def gpu2d_cpu(mut self, k: Int, wpx: Int, hpx: Int, scale: Float64, bounds: CGRect, drawn: Bool):
        """Canvas k's frame by gpu2d's CPU executor (Metal couldn't take it or didn't complete it), shown as pixels; the
        frame's Scene is the renderer's `scene`, or `prev` once end_frame ran (`drawn`)."""
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)
        if len(self.canvases[k].pixels) != wpx * hpx:
            self.canvases[k].pixels = List[UInt32](length=wpx * hpx, fill=0)
        else:
            for i in range(wpx * hpx):
                self.canvases[k].pixels[i] = 0
        var surface = Surface(Int(self.canvases[k].pixels.unsafe_ptr()), wpx, hpx, scale)
        if drawn:
            fill_batches(g[].frame, g[].prev, g[].atlas, g[].font)
        else:
            fill_batches(g[].frame, g[].scene, g[].atlas, g[].font)
        execute_cpu(g[].frame, g[].atlas, surface)
        if self.canvases[k].layer != 0:
            _ = msg(self.canvases[k].layer, "setHidden:", 1)
        _ = self.show_pixels(k, wpx, hpx, bounds)

    def finish_ready(mut self):
        """Shows the committed GPU frames the GPU has completed, oldest first, without waiting (the renderer's completed
        handler calls this on the main queue; a frame's end calls it too)."""
        if self.g2d == 0:
            return
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)
        while len(self.g2d_pk) > 0 and g[].metal.oldest_done():
            self.show_oldest()

    def finish_gpu2d(mut self, keep: Int):
        """GPU frames draw_gpu2d committed (g2d_defer) are waited for, oldest first, and handed to Core Animation until
        `keep` are left in flight (the picture is whole when CA gets it, D-7532; the main thread never waits for a frame
        it just committed, D-7555)."""
        if self.g2d == 0:
            return
        while len(self.g2d_pk) > keep:
            self.show_oldest()

    def show_oldest(mut self):
        """The oldest committed GPU frame, waited for if it's still on the GPU, into Core Animation. A frame the GPU
        didn't complete is drawn by the CPU executor instead when it's the newest."""
        var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=self.g2d)
        var k = self.g2d_pk.pop(0)
        var at = self.g2d_pat.pop(0)
        var s = self.g2d_ps.pop(0)
        var w = self.g2d_pw.pop(0)
        var h = self.g2d_ph.pop(0)
        var scale = self.g2d_pscale.pop(0)
        var bounds = self.g2d_pb.pop(0)
        var t_commit = self.g2d_pt.pop(0)
        var ok = g[].metal.complete_oldest()
        if ok:
            self.g2d_done.append(g[].metal.gpu_ms)
        else:
            self.g2d_failed += 1
            self.g2d_done.append(0.0)  # (its place in commit order kept)
        var same = k < len(self.canvases) and at < len(self.canvases[k].surfaces) and self.canvases[k].surfaces[at] == s
        if not same:  # (the screen was rebuilt in between: that canvas is drawn again from scratch)
            return
        if ok:
            self.gpu2d_shown(k, at, bounds, False)
            self.g2d_shown_ms.append(Float64(Int(now_ns()) - t_commit) / 1e6)
        elif len(self.g2d_pk) == 0:
            self.gpu2d_cpu(k, w, h, scale, bounds, True)

    def offer_iosurface(mut self, k: Int, wpx: Int, hpx: Int, mut surface: Surface):
        """The Mac with its GPU (D-5311): offers this draw an IOSurface to draw into (surface.shared_*), the first of the
        canvas's three that Core Animation isn't showing, locked until show_iosurface. MOJOUI_CANVAS_GPU=0: never."""
        if env("MOJOUI_CANVAS_GPU") == "0" or self.canvases[k].cpu_only:
            return
        ref c = self.canvases[k]
        if c.sw != wpx or c.sh != hpx:
            for s in c.surfaces:  # (released after this draw: the GPU may still hold them, Gpu.draw lets go first)
                c.retired.append(s)
            c.surfaces.clear()
            for _ in range(3):
                var s = io_surface(wpx, hpx)
                if s == 0:
                    break
                c.surfaces.append(s)
            c.sw = wpx
            c.sh = hpx
            c.next = 0
            if len(c.surfaces) < 3:
                self.report.note("canvas node " + String(c.node) + ": no IOSurface of " + String(wpx) + "x" + String(hpx) + " px (the picture is copied)")
                for s in c.surfaces:
                    cfunc[NoneType]("CFRelease", s)
                c.surfaces.clear()
                return
        var pick = -1
        for j in range(3):
            var at = (c.next + j) % 3
            if cfunc[UInt8]("IOSurfaceIsInUse", c.surfaces[at]) == 0:
                pick = at
                break
        if pick < 0:  # (all three still with Core Animation: this frame is copied rather than torn)
            return
        var s = c.surfaces[pick]
        _ = cfunc[Int32]("IOSurfaceLock", s, UInt32(0), 0)
        c.locked = pick
        surface.shared_address = cfunc("IOSurfaceGetBaseAddress", s)
        surface.shared_bytes = cfunc("IOSurfaceGetAllocSize", s)
        surface.shared_row = cfunc("IOSurfaceGetBytesPerRow", s) // 4
        surface.shared_id = Int(cfunc[UInt32]("IOSurfaceGetID", s))

    def show_iosurface(mut self, k: Int, surface: Surface, bounds: CGRect) -> Bool:
        """After the app drew: if its drawing code wrote the picture into the offered IOSurface, a sublayer of the canvas
        view shows that IOSurface as its contents (no copy: Core Animation reads the same memory the GPU wrote). False:
        it wasn't offered or wasn't used, and the host shows the pixels as before."""
        ref c = self.canvases[k]
        for x in c.retired:  # (the old size's: this draw's Gpu.draw has let go of their wraps)
            cfunc[NoneType]("CFRelease", x)
        c.retired.clear()
        if c.locked < 0:
            return False
        var s = c.surfaces[c.locked]
        _ = cfunc[Int32]("IOSurfaceUnlock", s, UInt32(0), 0)
        var at = c.locked
        c.locked = -1
        if surface.gpu_address == 0 or surface.gpu_address != surface.shared_address:
            if c.layer != 0:
                _ = msg(c.layer, "setHidden:", 1)
            elif c.gpu_frames == 0:  # (never drawn on the GPU yet: its IOSurfaces go now, made again if offered again;
                c.misses += 1  # after MISSES such draws it counts as a CPU canvas and isn't offered any more)
                c.cpu_only = c.misses >= MISSES
                for x in c.surfaces:
                    cfunc[NoneType]("CFRelease", x)
                c.surfaces.clear()
                c.sw = 0
                c.sh = 0
            return False
        if c.layer == 0:
            self.report.note("canvas node " + String(c.node) + ": its GPU picture is shown from an IOSurface (Metal, no copy)")
            print("mojoui: GPU canvas pictures go to the screen without a copy (Metal draws into an IOSurface; Core Animation shows it)", flush=True)
        self.layer_show(k, s, bounds)
        self.canvases[k].next = (at + 1) % 3
        self.canvases[k].gpu_frames += 1
        return True

    def ask(mut self, a: SystemAsk, self_addr: Int):
        """(goal 82) A system ask (mojoui.systemask) with the Mac's own: NSOpenPanel, NSSavePanel, PDFKit's print operation (the
        print panel, its PDF button), NSSharingServicePicker, the window's full screen. Run on the next run-loop turn (a modal
        panel must not run inside update's patching). Prints `ASK: <kind> <title>`; MOJOUI_ASK_DRY=1 opens nothing."""
        print("ASK: " + a.line(), flush=True)
        if a.msg != 0:
            self.ask_msg = a.msg
        if a.kind == ASK_LOCATE:  # (goal 89: CoreLocation is built for the iPhone; the Mac's isn't yet: the app hears why)
            self.ask_answer(a.msg, "no location on the Mac yet", self_addr)
            return
        if env("MOJOUI_ASK_DRY") == "1" and a.kind != ASK_FULLSCREEN and a.kind != ASK_COPY and a.kind != ASK_NOTIFY and a.kind != ASK_UNNOTIFY and a.kind != ASK_OPEN_URL:
            return
        self.asks_pending.append(a.copy())
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("systemAsk:"), ns_number(self_addr), Float64(0))

    def files_dropped(mut self, view: Int, paths: List[String], self_addr: Int) -> Bool:
        """(D-8908) Files from Finder let go over a DropTarget with on_file (the MojoDrop view `view`): its on_file once per file,
        event.text = the path, as GTK's on_drop_files. The message is read once, first: the first file's screen may renumber."""
        var m = 0
        for k in range(min(len(self.widgets), len(self.rt.shown.nodes))):
            if self.widgets[k] == view and self.rt.shown.nodes[k].kind == DROP:
                m = self.rt.shown.nodes[k].msg2
        if m == 0:
            return False
        for p in paths:
            print("DROP: file " + p, flush=True)
            self.ask_answer(m, p, self_addr)
        return len(paths) > 0

    def ask_answer(mut self, message: Int, text: String, self_addr: Int):
        if message == 0:
            return
        var d = self.rt.dispatch(Event(message, text, 0))
        self.apply(d, self_addr)

    def run_ask(mut self, self_addr: Int):
        """The first pending ask, now (systemAsk:). A test (MOJOUI_ASK_CLOSE_MS) has the panel looked at and closed after that long
        (askWatch:: the modal window's title printed, then abortModal), as no test step runs while a panel is modal."""
        if len(self.asks_pending) == 0:
            return
        var a = self.asks_pending.pop(0)
        if a.kind == ASK_COPY:  # (goal 92: the general pasteboard, as a string)
            var board = msg(cls("NSPasteboard"), "generalPasteboard")
            _ = msg(board, "clearContents")
            var ok = msg[Int8](board, "setString:forType:", ns_string(a.title), ns_string("public.utf8-plain-text")) != 0
            self.ask_answer(a.msg, "copied" if ok else "the pasteboard refused it", self_addr)
            return
        if a.kind == ASK_NOTIFY or a.kind == ASK_UNNOTIFY:  # (goal 92: reminders are the phone's: built for UIKit and Android)
            self.ask_answer(a.msg, "not kept on the Mac yet: the phone app schedules reminders", self_addr)
            return
        if a.kind == ASK_OPEN_URL:  # (goal 92: NSWorkspace, the Mac's own opener; a geo: link opens Apple Maps)
            var link = maps_link(a.title, True)
            if env("MOJOUI_ASK_DRY") == "1":
                print("OPEN_URL: dry " + link, flush=True)
                self.ask_answer(a.msg, "opened (dry run)", self_addr)
                return
            var url = msg(cls("NSURL"), "URLWithString:", ns_string(link))
            var opened = url != 0 and msg[Int8](msg(cls("NSWorkspace"), "sharedWorkspace"), "openURL:", url) != 0
            print("OPEN_URL: " + ("opened " if opened else "nothing opened ") + link, flush=True)
            self.ask_answer(a.msg, "opened" if opened else "nothing on this Mac opens it", self_addr)
            return
        var close_ms = env("MOJOUI_ASK_CLOSE_MS")
        if close_ms != "" and a.kind != ASK_FULLSCREEN and a.kind != ASK_SHARE:
            var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
            try:
                _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("askWatch:"), ns_number(self_addr), Float64(Int(close_ms)) / 1000.0, modes)
            except:
                pass
        if a.kind == ASK_FULLSCREEN:
            var full = (msg(self.window, "styleMask") & (1 << 14)) != 0  # (NSWindowStyleMaskFullScreen)
            if full != (a.accept == "1"):
                _ = msg(self.window, "toggleFullScreen:", 0)
            return
        if a.kind == ASK_PICK:
            var panel = msg(cls("NSOpenPanel"), "openPanel")
            _ = msg(panel, "setMessage:", ns_string(a.title))
            _ = msg(panel, "setCanChooseFiles:", 1)
            _ = msg(panel, "setCanChooseDirectories:", 0)
            _ = msg(panel, "setAllowsMultipleSelection:", 1)
            if a.accept != "":
                var exts = List[String]()
                for e in a.accept.split(","):
                    var x = String(String(e).strip().lstrip("."))
                    if x != "":
                        exts.append(x)
                _ = msg(panel, "setAllowedFileTypes:", ns_array(exts))
            if msg(panel, "runModal") == 1:  # (NSModalResponseOK)
                var urls = msg(panel, "URLs")
                var paths = List[String]()
                for k in range(msg(urls, "count")):
                    paths.append(from_ns(msg(msg(urls, "objectAtIndex:", k), "path")))
                for p in paths:
                    self.ask_answer(a.msg, p, self_addr)
            return
        if a.kind == ASK_SAVE:
            var panel = msg(cls("NSSavePanel"), "savePanel")
            _ = msg(panel, "setMessage:", ns_string(a.title))
            if a.path != "":
                _ = msg(panel, "setNameFieldStringValue:", ns_string(a.path))
            if msg(panel, "runModal") == 1:
                self.ask_answer(a.msg, from_ns(msg(msg(panel, "URL"), "path")), self_addr)
            return
        if a.kind == ASK_PRINT:
            var fw = String("/System/Library/Frameworks/PDFKit.framework/PDFKit")
            _ = cfunc("dlopen", Int(fw.as_c_string_span().ptr()), Int32(2 | 8))  # (through dlsym: other modules declare dlopen with their own signature)
            _ = fw.byte_length()
            var url = msg(cls("NSURL"), "fileURLWithPath:", ns_string(a.path))
            var doc = msg(msg(cls("PDFDocument"), "alloc"), "initWithURL:", url)
            if doc == 0:
                self.ask_answer(a.msg, "the PDF couldn't be read", self_addr)
                return
            var info = msg(cls("NSPrintInfo"), "sharedPrintInfo")
            var op = msg(doc, "printOperationForPrintInfo:scalingMode:autoRotate:", info, 2, 1)  # (kPDFPrintPageScaleDownToFit, turned to fit)
            _ = msg(op, "setJobTitle:", ns_string(a.title))
            _ = msg(op, "setShowsPrintPanel:", 1)
            var ok = msg(op, "runOperation") & 0xFF
            _ = msg(doc, "release")
            print("PRINTED: " + ("printed" if ok != 0 else "cancelled"), flush=True)
            self.ask_answer(a.msg, "printed" if ok != 0 else "cancelled", self_addr)
            return
        if a.kind == ASK_SHARE:
            var url = msg(cls("NSURL"), "fileURLWithPath:", ns_string(a.path))
            var items = msg(cls("NSArray"), "arrayWithObject:", url)
            var picker = msg(msg(cls("NSSharingServicePicker"), "alloc"), "initWithItems:", items)
            var view = msg(self.window, "contentView")
            var b = msg[CGRect](view, "bounds")
            # (a CGRect argument on arm64 goes in d0–d3, as four doubles do: no struct crosses the call)
            _ = msg(picker, "showRelativeToRect:ofView:preferredEdge:", b.x + b.width / 2 - 1, b.y + b.height - 60, Float64(2), Float64(2), view, 1)
            print("SHARE: shown", flush=True)
            self.ask_answer(a.msg, "shown", self_addr)

    def send(mut self, node: Int, second: Bool, text: String, number: Int, self_addr: Int):
        """A control changed: build the event, run update(), patch the controls."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return  # (its node went: a view left over from an older screen)
        ref n = self.rt.shown.nodes[node]
        var message = n.msg2 if second else n.msg
        if message == 0:
            return
        self.focus = node if n.kind == FIELD else -1
        if self.report.on:
            self.report.cause = kind_name(n.kind) + " " + n.text
            self.report.note("event: " + kind_name(n.kind) + " '" + n.text + "' (node " + String(node) + ")" + (" text '" + text + "'" if text != "" else "") + (" number " + String(number) if number != 0 else ""))
        var d = self.rt.dispatch(Event(message, text, number))
        self.apply(d, self_addr)

    # ---------- WebComponents (goal 34b M2: mojoui/hosts/appkit_webview.mojo) ----------

    def place_webview(mut self, i: Int, box: Int, self_addr: Int):
        """WebComponent node i's WKWebView into its box: the one its key (tag, id) already has (moved from the old
        screen's box: it is never loaded again), or a new one. Without WebKit the box keeps its `instead` view."""
        ref n = self.rt.shown.nodes[i]
        if not is_widget_tag(n.hint) or not webviews_start(self.webviews, Self.A.web_assets(), self.target, self_addr):
            return
        var mw = mac_at(self.webviews)
        var k = mw[].core.slot_of(n.hint, n.value)
        if k < 0:
            k = webview_new(self.webviews, n.hint, n.value)
        var view = mw[].core.slots[k].view
        var parent = msg(view, "superview")
        if parent != box:
            if parent != 0:
                var fr = msg(self.window, "firstResponder") if self.window != 0 else 0
                if fr != 0 and (fr == view or ((msg(fr, "isKindOfClass:", cls("NSView")) & 0xFF) != 0 and (msg(fr, "isDescendantOf:", view) & 0xFF) != 0)):
                    self.web_focus = view  # (someone is typing in it: the keyboard follows it into the new screen)
                _ = msg(view, "removeFromSuperview")
            _ = msg(box, "setDetachesHiddenViews:", 1)
            _ = msg(box, "addArrangedSubview:", view)
            _ = msg(msg(msg(view, "widthAnchor"), "constraintEqualToAnchor:", msg(box, "widthAnchor")), "setActive:", 1)
        if mw[].core.slots[k].gone:  # (its web process ended twice: the stand-in shows, D-621)
            webview_instead(view)
            return
        _ = msg(view, "setHidden:", 0)
        var views = msg(box, "arrangedSubviews")
        for j in range(msg(views, "count")):  # (the stand-in stays built, hidden)
            var v = msg(views, "objectAtIndex:", j)
            if v != view:
                _ = msg(v, "setHidden:", 1)

    def system_dark(self) -> Bool:
        """Whether the system (or the app's NSApp appearance, which a test step sets) is in dark mode."""
        var app = msg(cls("NSApplication"), "sharedApplication")
        var look = msg(app, "effectiveAppearance")
        return look != 0 and "Dark" in from_ns(msg(look, "name"))

    def follow_appearance(mut self, self_addr: Int, said: Int = -1):
        """The system's light/dark mode, told to the app (App.appearance) when the window opens and whenever it changes
        (a run-loop turn after the system says so, never inside its notification); the screen follows (apply). `said`
        (1 dark, 0 light): the mode just set, which effectiveAppearance only reports a run-loop turn later."""
        var dark = self.system_dark() if said < 0 else said == 1
        if (1 if dark else 0) == self.dark_told:
            return
        var first = self.dark_told < 0
        self.dark_told = 1 if dark else 0
        var d = self.rt.appearance(dark)
        if not first:
            if self.report.on:
                self.report.cause = "appearance " + ("dark" if dark else "light")
            self.apply(d, self_addr)

    def sync_webviews(mut self, self_addr: Int):
        """After a build or patches: each shown WebComponent's page gets the theme and its props when they changed (JSON,
        through mojoui.native.receive: the widget's update(), never a remount); views whose key left go; commands go out."""
        var mw = mac_at(self.webviews)
        if mw[].core.state != 1:
            self.send_commands(self_addr)
            return
        for ref slot in mw[].core.slots:
            slot.seen = False
        var theme_key = String("")
        var theme_msg = String("")
        for i in range(len(self.rt.shown.nodes)):
            ref n = self.rt.shown.nodes[i]
            if n.kind != WEBCOMP:
                continue
            var k = mw[].core.slot_of(n.hint, n.value)
            if k < 0:
                continue
            mw[].core.slots[k].seen = True
            if theme_msg == "":
                var t = self.rt.app.theme()
                theme_key = t.key()
                theme_msg = theme_message(t)
            if mw[].core.slots[k].theme != theme_key:
                mw[].core.slots[k].theme = theme_key
                webview_send(self.webviews, k, theme_msg)
            if mw[].core.slots[k].props != n.text:
                mw[].core.slots[k].props = n.text
                webview_send(self.webviews, k, '{"widget":{"tag":' + json_string(n.hint) + ',"id":' + String(n.value) + ',"props":' + json_string(n.text) + "}}")
        var k = len(mw[].core.slots) - 1
        while k >= 0:
            if not mw[].core.slots[k].seen:
                if mw[].core.slots[k].view == self.web_focus:
                    self.web_focus = 0
                webview_drop(self.webviews, k)
            k -= 1
        if self.web_focus != 0 and msg(self.web_focus, "window") != 0:
            _ = msg(msg(self.web_focus, "window"), "makeFirstResponder:", self.web_focus)
            self.web_focus = 0
        self.send_commands(self_addr)

    def send_commands(mut self, self_addr: Int):
        """The widget commands the app asked for, each to its widget's page; one whose widget isn't on the screen is
        answered with an error (through the inbox, on the next run-loop turn, as a page's reply is)."""
        for url in self.rt.take_opens():  # (pages the app asked for: mojoui.browser)
            _ = browser_open_url(url)
        for a in self.rt.take_asks():  # (goal 82: the system's dialogs the app asked for)
            self.ask(a, self_addr)
        var commands = self.rt.take_commands()
        if len(commands) == 0:
            return
        var mw = mac_at(self.webviews)
        for c in commands:
            var k = mw[].core.slot_of(c.tag, c.widget) if mw[].core.state == 1 else -1
            if k >= 0:
                if c.reply != NO_MSG or c.name == "mojoui.set":  # (an agent's set: its answer is taken, then dropped by the runtime, D-636)
                    mw[].core.sent_to(c.seq, c.tag, c.widget)  # (only this widget's page may answer it, D-620)
                webview_send(self.webviews, k, '{"commands":[' + c.json() + "]}")
            elif c.reply != NO_MSG:
                var why = "no widget " + c.tag + "#" + String(c.widget) + " on the screen" + ("" if mw[].core.state == 1 else " (no WebKit)")
                mw[].core.inbox.append(Inbound(IN_REPLY, c.tag, c.widget, "", "null", c.seq, why))
                mw[].target = self.target
                mw[].host_addr = self_addr
                webview_arm(self.webviews)

    def webview_inbox(mut self, self_addr: Int):
        """Hands the pages' events and replies to update(), in order (by key, not node number: the screen may have been
        rebuilt since, D-595)."""
        var mw = mac_at(self.webviews)
        mw[].core.armed = False
        while len(mw[].core.inbox) > 0:
            var m = mw[].core.inbox.pop(0)
            if m.kind == IN_EVENT:
                for i in range(len(self.rt.shown.nodes)):
                    if self.rt.shown.nodes[i].kind == WEBCOMP and self.rt.shown.nodes[i].hint == m.tag and self.rt.shown.nodes[i].value == m.id:
                        if self.report.on:
                            self.report.cause = "widget " + m.tag + " " + m.name
                        self.apply(self.rt.widget_event(i, m.name, m.data), self_addr)
                        break
            elif self.rt.knows_reply(m.seq):
                if self.report.on:
                    self.report.cause = "reply " + m.tag
                self.apply(self.rt.reply(m.seq, m.data, m.error), self_addr)


def kind_name(kind: Int) -> String:
    """A node's kind, for the report."""
    var names: List[Tuple[Int, String]] = [(TEXT, "Text"), (BUTTON, "Button"), (VSTACK, "VStack"), (HSTACK, "HStack"), (SPACER, "Spacer"), (FIELD, "TextField"),
        (TOGGLE, "Toggle"), (DROPDOWN, "Dropdown"), (SLIDER, "Slider"), (PROGRESS, "Progress"), (DIVIDER, "Divider"), (SCROLL, "Scroll"), (IMAGE, "Image"),
        (SEGMENTED, "Segmented"), (RADIO, "Radio"), (TEXTAREA, "TextArea"), (ALERT, "Alert"), (TABS, "Tabs"), (NAVBAR, "NavBar"), (DATE, "Date"),
        (ICON, "Icon"), (GRID, "Grid"), (LAZYLIST, "LazyList"), (CANVAS, "Canvas"), (BOARD, "Board"), (OVERLAY, "Overlay"), (MENUBAR, "MenuBar"),
        (MENU, "Menu"), (ITEM, "Item"), (DIALOG, "Dialog"), (TOAST, "Toast"), (POPOVER, "Popover"), (CLIPBOARD, "Clipboard"), (TABLE, "Table"), (ROUTE, "Route"), (WEBCOMP, "WebComponent")]
    for p in names:
        if p[0] == kind:
            return p[1]
    return "kind" + String(kind)


def gesture_name(kind: Int) -> String:
    if kind == TAP: return "tap"
    if kind == DOUBLE: return "double-tap"
    if kind == PRESS: return "press"
    if kind == RELEASE: return "release"
    if kind == SECONDARY: return "right-click"
    if kind == KEY: return "key"
    if kind == WHEEL: return "wheel"
    return "gesture" + String(kind)


def has_weak_zero(view: Int, vertical: Bool) -> Bool:
    """Whether view already holds a weak shrink-to-fit of its own (its height, or width, equal to 0 at 251: hug's and
    stack_children's): a kept view put back into its stack by a partial rebuild keeps the constraints on itself, so
    they aren't added twice (D-10716)."""
    var attr = 8 if vertical else 7  # NSLayoutAttributeHeight / NSLayoutAttributeWidth
    var cs = msg(view, "constraints")
    for j in range(msg(cs, "count")):
        var c = msg(cs, "objectAtIndex:", j)
        if (msg(c, "firstItem") == view and msg(c, "secondItem") == 0 and msg(c, "firstAttribute") == attr
                and msg[Float32](c, "priority") == Float32(251) and msg[Float64](c, "constant") == 0):
            return True
    return False


def drop_weak_zero(view: Int, vertical: Bool):
    """(D-10756) Takes view's weak shrink-to-fit (has_weak_zero's) off: a kept empty stack that gained views."""
    var attr = 8 if vertical else 7
    var cs = msg(view, "constraints")
    var off = List[Int]()
    for j in range(msg(cs, "count")):
        var c = msg(cs, "objectAtIndex:", j)
        if (msg(c, "firstItem") == view and msg(c, "secondItem") == 0 and msg(c, "firstAttribute") == attr
                and msg[Float32](c, "priority") == Float32(251) and msg[Float64](c, "constant") == 0):
            off.append(c)
    for c in off:
        _ = msg(c, "setActive:", 0)


def weak_zero(view: Int, vertical: Bool, again: Bool):
    """View's own height (vertical) or width equal to 0 at 251: a shrink-to-fit over a Spacer's 1 and a column's 250
    pins, under a label's 750 resistance. again: a kept view being put back (update_part), which may hold it already."""
    if again and has_weak_zero(view, vertical):
        return
    var fit = msg(msg(view, "heightAnchor" if vertical else "widthAnchor"), "constraintEqualToConstant:", Float64(0))
    _ = msg(fit, "setPriority:", Float32(251))
    _ = msg(fit, "setActive:", 1)


def hug(view: Int, priority: Float32, vertical: Bool, again: Bool = False):
    """How firmly a view keeps its own size along a stack; a stack view (a padded leaf's wrapper too) hugs its views
    by a priority of its own. again: a kept view put back into its stack (update_part): the constraints it holds on
    itself from the first time aren't added twice."""
    var orientation = 1 if vertical else 0
    _ = msg(view, "setContentHuggingPriority:forOrientation:", priority, orientation)
    if msg[Int8](view, "respondsToSelector:", sel("setHuggingPriority:forOrientation:")) != 0:
        if Int(msg(view, "orientation")) == orientation:  # along its own axis: it hugs its first and last views
            _ = msg(view, "setHuggingPriority:forOrientation:", priority, orientation)
            if priority > Float32(250):  # and keeps its own length by a weak shrink-to-fit: a stack has no intrinsic size, so
                # a row's fill distribution gave the console's crumbs (82 pt of words) the bar's free 650 pt and its Spacer
                # none (D-513); 251: over a Spacer's 1, under a label's 750 resistance
                weak_zero(view, vertical, again)
        else:
            # across its axis a stack's hugging pins every view's two edges to its own (NSStackView.Edge.Min, at that
            # priority): above a view's own resistance it stands each view as tall as the tallest (the console's app bar
            # at 750 stood brand, crumbs and the beacon slot 60 high: run 40299704650's constraint dump). So across, it
            # pulls at most 250 and keeps its own size by a weak shrink-to-fit instead, just above that pull (D-507)
            _ = msg(view, "setHuggingPriority:forOrientation:", min(priority, Float32(250)), orientation)
            if priority > Float32(250) and not (again and has_weak_zero(view, vertical)):  # (put back: it has them all)
                var side = "heightAnchor" if vertical else "widthAnchor"
                weak_zero(view, vertical, False)
                # its insets hold across, required (they were the Edge.Min pins' only: a padded chip lost its padding)
                var ins = msg[CGRect](view, "edgeInsets")  # (top, left, bottom, right)
                var pad = (ins.x + ins.width) if vertical else (ins.y + ins.height)
                var views = msg(view, "arrangedSubviews")
                for j in range(msg(views, "count")):
                    var v = msg(views, "objectAtIndex:", j)
                    _ = msg(msg(msg(view, side), "constraintGreaterThanOrEqualToAnchor:constant:", msg(v, side), pad), "setActive:", 1)


def hold_insets(stack: Int, priority: Float32 = Float32(999)):
    """A stack's edge insets across its axis (priority 999 by default, above HOLD_SIZE=990 and hugging/resistance; avoids Cassowary required-constraint pivots): NSStackView keeps them only by its hugging's Edge.Min pins (250
    across), so any weak shrink above that, an ancestor's, took a padded cell's padding away (run 40308229281: a dense
    table's head row 22 high for 38, D-515)."""
    var ins = msg[CGRect](stack, "edgeInsets")  # (top, left, bottom, right)
    var vertical_stack = Int(msg(stack, "orientation")) == 1
    var pad = (ins.y + ins.height) if vertical_stack else (ins.x + ins.width)
    if pad <= 0:
        return
    var views = msg(stack, "arrangedSubviews")
    for j in range(msg(views, "count")):
        hold_inset(stack, msg(views, "objectAtIndex:", j), vertical_stack, pad, priority)


def hold_inset(stack: Int, v: Int, vertical_stack: Bool, pad: Float64, priority: Float32):
    """hold_insets for one of the stack's views (a partial rebuild's new one, relay_in_place)."""
    var side = "widthAnchor" if vertical_stack else "heightAnchor"
    var held = msg(msg(stack, side), "constraintGreaterThanOrEqualToAnchor:constant:", msg(v, side), pad)
    # (cap at 999: strictly above HOLD_SIZE=990 and hugging/resistance, avoids Cassowary required-constraint pivots)
    _ = msg(held, "setPriority:", Float32(999) if priority >= 1000 else priority)
    _ = msg(held, "setActive:", 1)


def flexible_spacer(vertical: Bool) -> Int:
    """An empty view that soaks up free space along a stack (for justify)."""
    var v = new("NSView")
    _ = msg(v, "setContentHuggingPriority:forOrientation:", Float32(1), 1 if vertical else 0)
    return v


def ns_image(pixels: List[UInt32], width: Int, height: Int) -> Int:
    """An NSImage from RGBA pixels, via PNG bytes made in Mojo (mojoui/png.mojo)."""
    var data = ns_data(encode_png(pixels, width, height))
    return msg(msg(msg(cls("NSImage"), "alloc"), "initWithData:", data), "autorelease")


def on_focus_field(target: Int, cmd: Int, field: Int) abi("C"):
    """Focuses a text field and puts the cursor at the end (not select-all)."""
    var window = msg(field, "window")
    if window == 0:
        return
    _ = msg(window, "makeFirstResponder:", field)
    var editor = msg(field, "currentEditor")
    if editor != 0:
        var length = msg(msg(field, "stringValue"), "length")
        _ = msg(editor, "setSelectedRange:", length, 0)  # NSRange {location, length} in two registers


def from_tag(control: Int) -> Tuple[Int, Int]:
    """A view's tag as (host address, node id): the id, not the node (node_tag says which node it is now)."""
    var tag = msg(control, "tag")
    return (tag >> NODE_BITS, tag & ((1 << NODE_BITS) - 1))


def node_of[A: App](tag: Int) -> Tuple[Int, Int]:
    """A tag (tag_for) as (host address, the node its id names on the screen now): a partial rebuild renumbers the nodes,
    and a kept view keeps its tag, so the tag carries the node's id (AppKitHost.ids). NO_NODE: its node went."""
    var addr = tag >> NODE_BITS
    var id = tag & ((1 << NODE_BITS) - 1)
    if addr <= 0:
        return (addr, NO_NODE)
    var host = host_at[A](addr)
    if id < len(host[].id_node) and host[].id_node[id] >= 0:
        return (addr, host[].id_node[id])
    return (addr, NO_NODE)


def node_tag[A: App](control: Int) -> Tuple[Int, Int]:
    """A control's tag as (host address, its node now): node_of; NO_NODE from a view out of every window (out_of_window)."""
    var t = node_of[A](msg(control, "tag"))
    if t[0] != 0 and host_at[A](t[0])[].partial_trace and out_of_window(control):  # (the probe's proof: who the late event was for)
        print("PARTIAL: an event from a view out of the window dropped (its id leads to " + ("no node" if t[1] == NO_NODE else "node " + String(t[1])) + ")", flush=True)
    if t[1] != NO_NODE and out_of_window(control):
        return (t[0], NO_NODE)
    return t


def out_of_window(sender: Int) -> Bool:
    """(D-10751) A view (or a gesture recognizer's view) a rebuild took out of the window: an event that still reaches it
    (a field's end-of-editing action, a recognizer's last state, a call already queued; macOS 27's window itself drops a
    press's drag and release to a removed view, the probe saw) is for a node that went, and its id may now name a new
    node (the probe's new Canvas got the old one's PAN, PAN and RELEASE)."""
    var v = sender
    if v == 0:
        return False
    if (msg(v, "isKindOfClass:", cls("NSGestureRecognizer")) & 0xFF) != 0:
        v = msg(v, "view")
    if v == 0 or (msg(v, "isKindOfClass:", cls("NSView")) & 0xFF) == 0:
        return False
    return msg(v, "window") == 0


def host_at[A: App](addr: Int) -> Pointer[AppKitHost[A], MutUntrackedOrigin]:
    return Pointer[AppKitHost[A], MutUntrackedOrigin](unsafe_from_address=addr)


# ---------- MojoTarget methods (AppKit calls these) ----------

# ---------- MojoCanvas methods (self is the canvas view; its tag says host + node) ----------

def in_view(view: Int, p: CGPoint) -> CGPoint:
    """AppKit's y runs upwards; canvases count from the top-left."""
    return CGPoint(p.x, msg[CGRect](view, "bounds").height - p.y)


def on_gpu2d_done[A: App](host_addr: Int) abi("C"):
    """On the main queue: a GPU frame committed without waiting has completed; it's shown now (D-7555)."""
    host_at[A](host_addr)[].finish_ready()


def on_occlusion[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    host_at[A](msg(msg(msg(notification, "object"), "identifier"), "longLongValue"))[].occlusion_changed()


def on_run_loop(observer: Int, activity: Int, marks: Int) abi("C"):
    """The main run loop is about to wait, or has woken (the hang monitor, goal 81 M5)."""
    if (activity & 32) != 0:  # kCFRunLoopBeforeWaiting
        loop_waits(marks)
    else:
        loop_wakes(marks)


def watch_hangs() -> Int:
    """Starts the hang monitor around the main run loop: its marks (0: off)."""
    var marks = hang_watch()
    if marks == 0:
        return 0
    var create = String("CFRunLoopObserverCreate")
    var add = String("CFRunLoopAddObserver")
    var main = String("CFRunLoopGetMain")
    var fc = external_call["dlsym", Int](RTLD_DEFAULT, create.as_c_string_span())
    var fa = external_call["dlsym", Int](RTLD_DEFAULT, add.as_c_string_span())
    var fm = external_call["dlsym", Int](RTLD_DEFAULT, main.as_c_string_span())
    if fc == 0 or fa == 0 or fm == 0:
        return 0
    var context = List[Int](length=5, fill=0)  # CFRunLoopObserverContext {version, info, retain, release, copyDescription}
    context[1] = marks
    var rc = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=fc)
    var ra = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=fa)
    var rm = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=fm)
    var observer = Pointer(to=rc).unsafe_bitcast[def(Int, Int, UInt8, Int, Int, Int) thin abi("C") -> Int]()[](
        0, 32 | 64, 1, 0, fn_address(on_run_loop), Int(context.unsafe_ptr()))  # kCFRunLoopBeforeWaiting | AfterWaiting, repeats
    _ = len(context)
    if observer == 0:
        return 0
    var loop = Pointer(to=rm).unsafe_bitcast[def() thin abi("C") -> Int]()[]()
    Pointer(to=ra).unsafe_bitcast[def(Int, Int, Int) thin abi("C") -> None]()[](loop, observer, common_modes_constant())  # (by address: the string only reads the same, the merge of goals 79 and 81)
    return marks


def on_canvas_frame[A: App](view: Int, cmd: Int, timer: Int) abi("C"):
    var t = node_tag[A](view)
    host_at[A](t[0])[].ticked_by(timer)
    host_at[A](t[0])[].tick(msg[Float64](msg(cls("NSProcessInfo"), "processInfo"), "systemUptime"), t[0])


def on_frame_check[A: App](view: Int, cmd: Int, nothing: Int) abi("C"):
    host_at[A](from_tag(view)[0])[].frames_checked()


def on_hidden_check[A: App](view: Int, cmd: Int, nothing: Int) abi("C"):
    host_at[A](from_tag(view)[0])[].hidden_checked()


def on_vsync_seen[A: App](view: Int, cmd: Int, link: Int) abi("C"):
    """MOJOUI_FRAME_WATCH's own display link: which surface the window server holds now."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var holding = 0
    if len(host[].canvases) > 0:
        for j in range(len(host[].canvases[0].surfaces)):
            if cfunc[UInt8]("IOSurfaceIsInUse", host[].canvases[0].surfaces[j]) != 0:
                holding |= 1 << j
    host[].watch.refreshed(holding)


def on_canvas_resized[A: App](view: Int, cmd: Int, notification: Int) abi("C"):
    var t = node_tag[A](view)
    host_at[A](t[0])[].wake()


def on_canvas_pan[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    """A drag: PRESS where it starts, PANs while it moves, RELEASE where it ends (as GTK sends them)."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var state = msg(recognizer, "state")
    var at = in_view(view, msg[CGPoint](recognizer, "locationInView:", view))
    var k = host[].canvas_at(t[1])
    if state == 1:  # began
        _ = msg(msg(view, "window"), "makeFirstResponder:", view)  # the keyboard, too
        if k >= 0:
            host[].canvases[k].moved = False
        host[].canvas_send(t[1], PRESS, at.x, at.y, 0, 0, 1, t[0])
        return
    if state == 3 or state == 4:  # ended or cancelled
        if k < 0 or host[].canvases[k].moved:
            host[].canvas_send(t[1], RELEASE, at.x, at.y, 0, 0, 1, t[0])
        return
    var moved = msg[CGPoint](recognizer, "translationInView:", view)
    _ = msg(recognizer, "setTranslation:inView:", Float64(0), Float64(0), view)  # deltas from here on
    if k >= 0 and abs(moved.x) + abs(moved.y) > 0:
        host[].canvases[k].moved = True
    host[].canvas_send(t[1], PAN, at.x, at.y, moved.x, -moved.y, 1, t[0])


def event_point(view: Int, event: Int) -> CGPoint:
    """A mouse event's point in a canvas, from its top-left."""
    var w = msg[CGPoint](event, "locationInWindow")
    return in_view(view, msg[CGPoint](view, "convertPoint:fromView:", w.x, w.y, 0))


def pen_pressure(event: Int) -> Float64:
    """A tablet pen's pressure (0–1) on a mouse event; 0 for a mouse or trackpad (their pressure is 0 or 1, not a
    pressure): only NSEventSubtypeTabletPoint (1) events carry one. Goal 40; built, not run on a Mac yet."""
    if msg(event, "subtype") != 1:
        return 0
    return min(max(Float64(msg[Float32](event, "pressure")), 0.0), 1.0)


def on_canvas_mouse_moved[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """(goal 79) The pointer moved over a Canvas(hover=True), no button held: HOVER there (apps draw hover states), as GTK's
    motion; -1, -1 once it is outside."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if t[1] < 0 or t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].text != "hover":  # (Canvas(hover=True) only, as GTK and the web: the merge with main, D-8211)
        return
    var at = event_point(view, event)
    var b = msg[CGRect](view, "bounds")
    if at.x < 0 or at.y < 0 or at.x > b.width or at.y > b.height:
        host[].canvas_send(t[1], HOVER, -1, -1, 0, 0, 1, t[0])
        return
    host[].canvas_send(t[1], HOVER, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_mouse_down[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """The button goes down: PRESS there at once (GTK's drag-begin), or DOUBLE on a second click."""
    _ = msg(cls("NSEvent"), "setMouseCoalescingEnabled:", 0)  # (every point of a stroke, not one a frame, while the button is down: D-8054)
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    _ = msg(msg(view, "window"), "makeFirstResponder:", view)  # the keyboard, too
    if host[].ime_text != "" and host[].ime_node == t[1]:  # (a press elsewhere: what was being composed is the text, as in a browser's field)
        var text = String(host[].ime_text)
        _ = msg(msg(view, "inputContext"), "discardMarkedText")
        if host[].ime_text != "":  # (the input context doesn't say so itself)
            host[].ime_commit(t[1], text, t[0])
    var at = event_point(view, event)
    var k = host[].canvas_at(t[1])
    if k >= 0:
        host[].canvases[k].moved = False
        host[].canvases[k].last_x = at.x
        host[].canvases[k].last_y = at.y
    if msg(event, "clickCount") >= 2:
        host[].canvas_send(t[1], DOUBLE, at.x, at.y, 0, 0, 1, t[0])
        return
    host[].canvas_send(t[1], PRESS, at.x, at.y, 0, 0, 1, t[0], pen_pressure(event))


def on_canvas_mouse_dragged[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """The pointer moves with the button down: PAN by how far it moved since the last event."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var at = event_point(view, event)
    var k = host[].canvas_at(t[1])
    if k < 0:
        return
    var dx = at.x - host[].canvases[k].last_x
    var dy = at.y - host[].canvases[k].last_y
    if dx == 0 and dy == 0:
        return
    host[].canvases[k].moved = True
    host[].canvases[k].last_x = at.x
    host[].canvases[k].last_y = at.y
    host[].queue_pan(t[1], at.x, at.y, dx, dy, pen_pressure(event))


def on_canvas_mouse_up[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """The button comes up: RELEASE after a drag, TAP after a click (as GTK's click gesture's released)."""
    _ = msg(cls("NSEvent"), "setMouseCoalescingEnabled:", 1)
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var at = event_point(view, event)
    var k = host[].canvas_at(t[1])
    if k >= 0 and host[].canvases[k].moved:
        host[].canvas_send(t[1], RELEASE, at.x, at.y, 0, 0, 1, t[0], pen_pressure(event))
    elif msg(event, "clickCount") < 2:
        host[].canvas_send(t[1], TAP, at.x, at.y, 0, 0, 1, t[0])


def accepts_first_mouse(view: Int, cmd: Int, event: Int) abi("C") -> Int8:
    return 1  # the first click on a window in the background reaches the canvas too (a select, not just a focus)


def on_canvas_double[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = node_tag[A](view)
    var at = in_view(view, msg[CGPoint](recognizer, "locationInView:", view))
    host_at[A](t[0])[].canvas_send(t[1], DOUBLE, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_secondary[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    """A right click: SECONDARY, where a context menu opens."""
    var t = node_tag[A](view)
    var at = in_view(view, msg[CGPoint](recognizer, "locationInView:", view))
    host_at[A](t[0])[].canvas_send(t[1], SECONDARY, at.x, at.y, 0, 0, 1, t[0])


def accepts_first_responder(view: Int, cmd: Int) abi("C") -> Int8:
    return 1  # a canvas takes the keyboard once clicked


def on_canvas_key[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """keyDown: on a canvas → KEY (the web's key names, GTK's modifier bits)."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].size != 1:
        return
    var flags = msg(event, "modifierFlags")
    var mods = (1 if flags & MASK_SHIFT != 0 else 0) + (2 if flags & (MASK_COMMAND | (1 << 18)) != 0 else 0) + (4 if flags & MASK_OPTION != 0 else 0)
    var name = key_name_of(event)
    if name == "" or name.byte_length() > 32:
        return
    # (D-7979) a text caret on this canvas: the keystroke goes to the input context first (an input method composes or
    # inserts text through the NSTextInputClient methods; keys it doesn't take come back as doCommandBySelector:)
    if get_shared(SLOT_MAC_IME) != 0 and mods & 2 == 0 and host[].takes_text(t[1]) and host[].ime_caret(t[1])[0] >= 0:
        host[].ime_key = name
        host[].ime_mods = mods
        var took = shim_call2("mojoui_ime_key", view, event)
        host[].ime_key = ""
        if took != 0:
            return
    host[].canvas_key(t[1], name, mods, t[0])


def on_canvas_flags[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """flagsChanged: a modifier went down or came up on a canvas (mojoui.doubletap): KEY named as GTK names it, KeyUp:… when it
    came up."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].size != 1 or not host[].rt.app.hears_key_ups():
        return
    var code = Int(msg(event, "keyCode")) & 0xFFFF
    var flags = msg(event, "modifierFlags")
    var name = String("")
    var down = False
    if code == 55 or code == 54:
        name = "Meta_L" if code == 55 else "Meta_R"
        down = flags & MASK_COMMAND != 0
    elif code == 59 or code == 62:
        name = "Control_L" if code == 59 else "Control_R"
        down = flags & (1 << 18) != 0
    elif code == 56 or code == 60:
        name = "Shift_L" if code == 56 else "Shift_R"
        down = flags & MASK_SHIFT != 0
    elif code == 58 or code == 61:
        name = "Alt_L" if code == 58 else "Alt_R"
        down = flags & MASK_OPTION != 0
    if name != "":
        host[].canvas_key(t[1], name if down else "KeyUp:" + name, 0, t[0])


# ---------- (D-7979) the input methods: bridge/mac_ime.m calls these with scalars only ----------

# ---------- (D-8908) files dragged in from Finder: a DropTarget with on_file is a MojoDrop (an NSStackView taking file URLs) ----------

def drop_setup(view: Int, host_addr: Int):
    """A MojoDrop knows its host (an associated object) and takes file URLs (public.file-url) dragged over it."""
    _ = external_call["objc_setAssociatedObject", Int](view, sel("mojoDropHost"), ns_number(host_addr), 1)  # (OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    _ = msg(view, "registerForDraggedTypes:", ns_array(["public.file-url"]))


def board_files(pb: Int) -> List[String]:
    """The file URLs on a pasteboard, as paths (Finder's copy, or a drag's)."""
    var out = List[String]()
    var types = msg(pb, "types") if pb != 0 else 0
    if types == 0 or (msg(types, "containsObject:", ns_string("public.file-url")) & 0xFF) == 0:
        return out^
    var urls = msg(pb, "readObjectsForClasses:options:", msg(cls("NSArray"), "arrayWithObject:", cls("NSURL")), 0)
    if urls == 0:
        return out^
    for k in range(msg(urls, "count")):
        var u = msg(urls, "objectAtIndex:", k)
        if (msg(u, "isFileURL") & 0xFF) != 0:
            out.append(from_ns(msg(u, "path")))
    return out^


def on_drag_entered(view: Int, cmd: Int, info: Int) abi("C") -> Int:
    """draggingEntered: / draggingUpdated:: a copy when files are dragged (NSDragOperationCopy), else nothing."""
    return 1 if len(board_files(msg(info, "draggingPasteboard"))) > 0 else 0


def on_drag_perform[A: App](view: Int, cmd: Int, info: Int) abi("C") -> Int8:
    """performDragOperation:: the files to the DropTarget's on_file (AppKitHost.files_dropped)."""
    var v = external_call["objc_getAssociatedObject", Int](view, sel("mojoDropHost"))
    if v == 0:
        return 0
    var addr = msg(v, "longValue")
    var paths = board_files(msg(info, "draggingPasteboard"))
    return 1 if host_at[A](addr)[].files_dropped(view, paths, addr) else 0


def fake_drag_board(view: Int, cmd: Int) abi("C") -> Int:
    """(tests) MojoFakeDrag's draggingPasteboard: the private board the dropfile: step wrote."""
    return msg(cls("NSPasteboard"), "pasteboardWithName:", ns_string("mojoui.drop"))


def paste_board() -> Int:
    """The pasteboard a paste reads: the general one; in test mode a private one (mojoui.test), so a test's clipboard:
    step never replaces what the person copied."""
    if env("MOJOUI_TEST") != "":
        return msg(cls("NSPasteboard"), "pasteboardWithName:", ns_string("mojoui.test"))
    return msg(cls("NSPasteboard"), "generalPasteboard")


def pasted_files() -> List[String]:
    """(goal 82) Files copied in Finder (file URLs on the pasteboard), as paths."""
    return board_files(paste_board())


def pasted_picture() -> String:
    """(goal 82) A picture on the pasteboard (PNG, else TIFF made PNG) written to a file of its own: its path ("": none)."""
    var pb = paste_board()
    var data = msg(pb, "dataForType:", ns_string("public.png"))
    if data == 0:
        var tiff = msg(pb, "dataForType:", ns_string("public.tiff"))
        if tiff == 0:
            return ""
        var rep = msg(cls("NSBitmapImageRep"), "imageRepWithData:", tiff)
        if rep == 0:
            return ""
        data = msg(rep, "representationUsingType:properties:", 4, msg(cls("NSDictionary"), "dictionary"))  # (NSBitmapImageFileTypePNG)
        if data == 0:
            return ""
    var path = paste_png_path()  # (goal 84: a private 0700 folder per user, mojoui.pastefile; the app releases it once copied)
    if path == "":
        return ""
    if (msg(data, "writeToFile:atomically:", ns_string(path), 1) & 0xFF) == 0 or not written_paste(path):
        return ""
    return path


def shim_sym(name: String) -> Int:
    """A function of the linked shim (bridge/mac_ime.m) by name; 0 when the build has none."""
    var n = name
    return external_call["dlsym", Int](Int(-2), n.as_c_string_span())  # (RTLD_DEFAULT)


def shim_call2(name: String, a: Int, b: Int) -> Int:
    var f = shim_sym(name)
    if f == 0:
        return 0
    return Pointer(to=f).unsafe_bitcast[def(Int, Int) thin abi("C") -> Int]()[](a, b)


def utf16_len(s: String) -> Int:
    var n = 0
    for cp in s.codepoints():
        n += 2 if Int(cp.to_u32()) > 0xFFFF else 1
    return n


def ime_text_of(utf8: Int, n: Int) -> String:
    var b = List[UInt8](length=n, fill=0)
    if n > 0:
        _ = external_call["memcpy", Int](Int(b.unsafe_ptr()), utf8, n)
    return String(from_utf8_lossy=Span(b))


def ime_marked_cb[A: App](view: Int, utf8: Int, n: Int, sel_loc: Int, sel_len: Int) abi("C"):
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var text = ime_text_of(utf8, n)
    print("IME: marked=\"" + text + "\" selected=" + String(sel_loc) + "," + String(sel_len), flush=True)
    host[].ime_preedit(t[1], text, t[0])


def ime_insert_cb[A: App](view: Int, utf8: Int, n: Int, a: Int, b: Int) abi("C"):
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var text = ime_text_of(utf8, n)
    if host[].ime_key != "" and host[].ime_text == "" and text.byte_length() == 1 and Int(text.as_bytes()[0]) < 32:
        host[].canvas_key(t[1], host[].ime_key, host[].ime_mods, t[0])  # (a control character: the key itself)
        return
    print("IME: insert=\"" + text + "\"", flush=True)
    host[].ime_commit(t[1], text, t[0])


def ime_unmark_cb[A: App](view: Int) abi("C"):
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if host[].ime_text != "":
        var text = host[].ime_text
        host[].ime_commit(t[1], text, t[0])  # (the composition, as it stands, is the text)


def ime_marked_range_cb[A: App](view: Int, loc: Int, len: Int) abi("C") -> Int:
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if host[].ime_text == "" or host[].ime_node != t[1]:
        return 0
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=loc)[] = 0
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=len)[] = utf16_len(host[].ime_text)
    return 1


def ime_selected_range_cb[A: App](view: Int, loc: Int, len: Int) abi("C") -> Int:
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=loc)[] = utf16_len(host[].ime_text) if host[].ime_node == t[1] else 0
    Pointer[Int, MutUntrackedOrigin](unsafe_from_address=len)[] = 0
    return 1


def ime_rect_cb[A: App](view: Int, loc: Int, len: Int, xywh: Int) abi("C"):
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var r = host[].ime_caret(t[1])
    var out = Pointer[Float64, MutUntrackedOrigin](unsafe_from_address=xywh)
    out[] = max(r[0], 0.0)
    (out + 1)[] = r[1]
    (out + 2)[] = max(r[2], 1.0)
    (out + 3)[] = max(r[3], 1.0)


def ime_command_cb[A: App](view: Int, selector: Int) abi("C"):
    """doCommandBySelector: the keystroke the input method didn't take (Return, arrows, delete…): the KEY it is."""
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    if host[].ime_key != "":
        host[].canvas_key(t[1], host[].ime_key, host[].ime_mods, t[0])


def ime_install[A: App](canvas_class: Int) -> Bool:
    """The canvas class becomes an NSTextInputClient (bridge/mac_ime.m) when the shim is linked in."""
    var f = shim_sym("mojoui_ime_install")
    if f == 0:
        return False
    var call = Pointer(to=f).unsafe_bitcast[def(Int, Int, Int, Int, Int, Int, Int, Int) thin abi("C")]()[]
    call(canvas_class, fn_address(ime_marked_cb[A]), fn_address(ime_insert_cb[A]), fn_address(ime_unmark_cb[A]),
         fn_address(ime_marked_range_cb[A]), fn_address(ime_selected_range_cb[A]), fn_address(ime_rect_cb[A]), fn_address(ime_command_cb[A]))
    return True


def process_age_ms() -> Float64:
    """How long ago this process started (ms): its start time from proc_pidinfo (PROC_PIDTBSDINFO's pbi_start_tvsec and
    _tvusec at bytes 120 and 128 of struct proc_bsdinfo) against the wall clock; -1 when it can't be read."""
    var buf = List[UInt64](length=17, fill=0)  # (136 bytes)
    var n = libc.proc_pidinfo(libc.getpid(), 3, UInt64(0), Int(buf.unsafe_ptr()), 136)
    if Int(n) < 136:
        return -1.0
    var tv = List[Int](length=2, fill=0)
    _ = external_call["gettimeofday", c_int](Int(tv.unsafe_ptr()), 0)
    var start_us = Int(buf[15]) * 1_000_000 + Int(buf[16])
    var now_us = tv[0] * 1_000_000 + (tv[1] & 0xFFFFFFFF)
    return Float64(now_us - start_us) / 1000.0


def rss_mb() -> Float64:
    """This process's resident memory (MB): proc_pidinfo's PROC_PIDTASKINFO (pti_resident_size, bytes 8–16)."""
    var buf = List[UInt64](length=12, fill=0)  # (struct proc_taskinfo: 96 bytes)
    var n = libc.proc_pidinfo(libc.getpid(), 4, UInt64(0), Int(buf.unsafe_ptr()), 96)
    if Int(n) < 96:
        return -1.0
    return Float64(Int(buf[1])) / 1048576.0


def place_on_screen(window: Int):
    """(tests) MOJOUI_SCREENS=1 prints the screens there are; MOJOUI_SCREEN=<a screen's number, or part of its name> opens the
    window in the middle of that one, as a person would drag it there."""
    var want = env("MOJOUI_SCREEN")
    if want == "" and env("MOJOUI_SCREENS") != "1":
        return
    var screens = msg(cls("NSScreen"), "screens")
    var main = msg[CGRect](msg(screens, "objectAtIndex:", 0), "frame")
    for i in range(msg(screens, "count")):
        var s = msg(screens, "objectAtIndex:", i)
        var name = from_ns(msg(s, "localizedName"))
        var f = msg[CGRect](s, "visibleFrame")
        var whole = msg[CGRect](s, "frame")
        # (at: its corner as other programs count it, from the main screen's top left)
        print("SCREEN: " + String(i) + " at=" + String(Int(whole.x)) + "," + String(Int(main.height - whole.y - whole.height)) + " size=" + String(Int(whole.width)) + "x" + String(Int(whole.height))
              + " scale=" + String(msg[Float64](s, "backingScaleFactor")) + " refresh=" + String(msg(s, "maximumFramesPerSecond")) + " name=" + name, flush=True)
        if want != "" and (want == String(i) or name.find(want).or_else(-1) >= 0):
            var w = msg[CGRect](window, "frame")
            _ = msg(window, "setFrameOrigin:", f.x + max((f.width - w.width) / 2, 0), f.y + max((f.height - w.height) / 2, 0))
            want = ""


def canvas_size_text[A: App](host: AppKitHost[A]) -> String:
    """The first canvas's size in points ("0x0": none)."""
    if len(host.canvases) == 0:
        return "0x0"
    var b = msg[CGRect](host.canvases[0].view, "bounds")
    return String(Int(b.width + 0.5)) + "x" + String(Int(b.height + 0.5))


def print_bench_state[A: App](host_addr: Int, what: String):
    """What macOS thinks of the app while it is measured (MOJOUI_BENCHSTATE=1): is it active, is its window key, is the
    screen locked (-1: not known), is an activity held (D-8023)."""
    var host = host_at[A](host_addr)
    var app = msg(cls("NSApplication"), "sharedApplication")
    var locked = -1
    var name = String("CGSessionCopyCurrentDictionary")
    var found = external_call["dlsym", Int](RTLD_DEFAULT, name.as_c_string_span())  # RTLD_DEFAULT
    if found != 0:
        var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=found)
        var d = Pointer(to=raw).unsafe_bitcast[def() thin abi("C") -> Int]()[]()
        if d != 0:
            var v = msg(d, "objectForKey:", ns_string("CGSSessionScreenIsLocked"))
            locked = msg(v, "intValue") if v != 0 else 0
            _ = msg(d, "release")
    print("BENCHSTATE: " + what + " active=" + String(Int(msg[Int8](app, "isActive"))) + " key=" + String(Int(msg[Int8](host[].window, "isKeyWindow")) if host[].window != 0 else -1)
          + " locked=" + String(locked) + " scale=" + (String(msg[Float64](host[].window, "backingScaleFactor")) if host[].window != 0 else String("0"))
          + " refresh=" + (String(msg(msg(host[].window, "screen"), "maximumFramesPerSecond")) if host[].window != 0 and msg(host[].window, "screen") != 0 else String("0"))
          + " size=" + canvas_size_text(host[]) + " activity=" + String(host[].activity.mode) + (" held" if host[].activity.token != 0 else " not held"), flush=True)


def app_step_bench[A: App](host_addr: Int, label: String, what: String, n: Int):
    """noteswitch:N / omnibar:N / openall: as GTK's (D-7988): App.bench_step(first canvas, "bench:<what>") changes the app's
    state N times; each is timed from the call through its frame: the app's step and view, the canvas drawn as the tick
    draws it, AppKit's display and commit, and the GPU's time on it. Prints `<LABEL>: n= p50= p95= max=` (ms)."""
    var host = host_at[A](host_addr)
    if len(host[].canvases) == 0:
        print(label + ": no canvas", flush=True)
        return
    if env("MOJOUI_BENCHSTATE") == "1":
        print_bench_state[A](host_addr, label)
    bench_settle[A](host_addr, 500_000_000)
    if env("MOJOUI_BENCH_PACED") == "1":  # (the step to its picture handed over, drawn by the app's own tick: as GTK's wall_*)
        print_bench_state[A](host_addr, label)
        var walls = List[Float64]()
        var code_walls = List[Float64]()  # (D-8102) the step to its frame committed
        for _ in range(n):
            var code_seen = False
            var shown0 = len(host[].g2d_shown_ms) + len(host[].g2d_pk)
            var frames0 = host[].g2d_frames
            var t0 = Int(now_ns())
            host[].input_activity(host_addr)
            _ = host[].rt.app.bench_step(host[].rt.shown.nodes[host[].canvases[0].node].style, "bench:" + what)
            var d = host[].rt.refresh()
            host[].apply(d, host_addr)
            host[].wake()
            var by = t0 + 3_000_000_000
            while Int(now_ns()) < by:
                pump_run_loop(0.0005)
                if host[].g2d_frames != frames0 and not code_seen:
                    code_walls.append(Float64(Int(now_ns()) - t0) / 1e6)
                    code_seen = True
                if host[].g2d_frames != frames0 and len(host[].g2d_shown_ms) > shown0:
                    walls.append(Float64(Int(now_ns()) - t0) / 1e6)
                    break
            bench_settle[A](host_addr, 300_000_000)
        print(label + ": n=" + String(len(walls)) + " wall_p95=" + one_decimal(pct(walls, 0.95)) + " wall_max=" + one_decimal(pct(walls, 1.0))
              + " wall_code_p95=" + one_decimal(pct(code_walls, 0.95)) + " wall_code_max=" + one_decimal(pct(code_walls, 1.0)), flush=True)
        return
    var times = List[Float64]()
    for _ in range(n):
        var node = host[].canvases[0].node
        var t0 = Int(now_ns())
        host[].input_activity(host_addr)  # (the click or key the step stands for)
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + what)
        var d = host[].rt.refresh()
        host[].apply(d, host_addr)
        var ev = Float64(Int(now_ns()) - t0) / 1e6
        var done0 = len(host[].g2d_done)
        var t1 = Int(now_ns())
        var s0 = slept_ms(host[].g2d)
        if len(host[].canvases) > 0:
            host[].g2d_defer = True
            host[].draw_canvas(0, host_addr)
            host[].g2d_defer = False
        _ = msg(host[].window, "layoutIfNeeded")
        _ = msg(host[].window, "displayIfNeeded")
        host[].finish_frame()
        _ = msg(cls("CATransaction"), "flush")
        var dm = Float64(Int(now_ns()) - t1) / 1e6 - (slept_ms(host[].g2d) - s0)
        host[].finish_gpu2d(0)
        var gms = 0.0
        while len(host[].g2d_done) > done0:
            gms += host[].g2d_done.pop()
        times.append(ev + dm + gms)
        if env("MOJOUI_TRACE_FRAMES") == "1":  # (as GTK's: where a step's time goes)
            print("TRACE: " + label + " step: event " + one_decimal(ev) + " draw " + one_decimal(dm) + " gpu " + one_decimal(gms) + " scene " + one_decimal(host[].g2d_parts[0])
                  + " batch " + one_decimal(host[].g2d_parts[1]) + " rest " + one_decimal(host[].g2d_parts[2]), flush=True)
        bench_settle[A](host_addr, 300_000_000)
    print(label + ": n=" + String(len(times)) + " p50=" + one_decimal(pct(times, 0.5)) + " p95=" + one_decimal(pct(times, 0.95))
          + " max=" + one_decimal(pct(times, 1.0)), flush=True)


def bench_settle[A: App](host_addr: Int, ns: Int):
    """A bench step's preparation lands: the run loop turns until the host is idle (or ns pass)."""
    var host = host_at[A](host_addr)
    var by = Int(now_ns()) + ns
    while Int(now_ns()) < by:
        pump_run_loop(0.005)
        if host[].idle():
            break


def hit_nothing(view: Int, cmd: Int, x: Float64, y: Float64) abi("C") -> Int:
    return 0  # (hitTest: answers nil: a pass-through canvas is never the view a press lands on; the views under it are)


def is_flipped(view: Int, cmd: Int) abi("C") -> Int8:
    return 1  # a Board's content and a scroll view's clip count y from the top, like every other host


def scroll_from_end(scroll: Int) -> Float64:
    """How far (pt) a scroll view's visible part is from its content's end: its clip's place against the content's height
    (a MojoTopClipView counts y from the top; AppKit's own clip, from the bottom)."""
    var clip = msg(scroll, "contentView")
    var doc = msg(scroll, "documentView")
    if clip == 0 or doc == 0:
        return 0
    var at = msg[CGRect](clip, "bounds")
    var end = max(msg[CGRect](doc, "frame").height - at.height, 0)
    return (end - at.y) if msg[Int8](clip, "isFlipped") != 0 else at.y


def scroll_to_end(scroll: Int):
    """A scroll view's visible part at its content's end (the last line at the bottom), its scroll bar told."""
    var clip = msg(scroll, "contentView")
    var doc = msg(scroll, "documentView")
    if clip == 0 or doc == 0:
        return
    var at = msg[CGRect](clip, "bounds")
    var y = max(msg[CGRect](doc, "frame").height - at.height, 0) if msg[Int8](clip, "isFlipped") != 0 else Float64(0)
    if abs(at.y - y) < 0.5:
        return
    _ = msg(clip, "scrollToPoint:", at.x, y)
    _ = msg(scroll, "reflectScrolledClipView:", clip)


def top_scroll_view(across: Bool) -> Int:
    """A scroll view whose clip view counts y from the top: content shorter than the view sits at its top, as on every
    other host (AppKit's own clip view keeps it at the bottom: the owner's Report and inspector pages, 2026-10-23)."""
    var w = new("NSScrollView")
    _ = msg(w, "setContentView:", new("MojoTopClipView"))
    # Overlay scroll bars, whatever the system setting: a Mac with a mouse (GitHub's Macs) shows legacy bars that take
    # 15 pt beside the content; the app sizes the content to its window, so AppKit widened the window by those points,
    # the app filled the new width, and the window grew without end (2026-10-23).
    # (AppKit keeps the person's own choice over this: with "Show scroll bars: Always", or a mouse and "Automatically",
    # the bars are legacy and take 17 pt from the clip whatever is set here; the dump's "bars 0", 2026-10-25. Bars that
    # hide while the content fits leave no white corner where two would meet.)
    _ = msg(w, "setHasVerticalScroller:", 1)
    if across:
        _ = msg(w, "setHasHorizontalScroller:", 1)
    _ = msg(w, "setAutohidesScrollers:", 1)
    _ = msg(w, "setScrollerStyle:", 1)  # NSScrollerStyleOverlay
    return w


def on_canvas_pinch[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = node_tag[A](view)
    var host = host_at[A](t[0])
    var k = host[].canvas_at(t[1])
    if k < 0:
        return
    var m = msg[Float64](recognizer, "magnification")  # 0 at the start of each pinch
    if msg(recognizer, "state") == 1:  # began
        host[].canvases[k].pinch = 0
    var factor = (1 + m) / (1 + host[].canvases[k].pinch)
    host[].canvases[k].pinch = m
    var at = in_view(view, msg[CGPoint](recognizer, "locationInView:", view))
    host[].canvas_send(t[1], ZOOM, at.x, at.y, 0, 0, factor, t[0])


def on_canvas_tap[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = node_tag[A](view)
    var at = in_view(view, msg[CGPoint](recognizer, "locationInView:", view))
    host_at[A](t[0])[].canvas_send(t[1], TAP, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_scroll[A: App](view: Int, cmd: Int, event: Int) abi("C"):
    """Mouse wheel (4 notches = 2×) or trackpad scroll (pixels): zoom around the pointer. On a Canvas(scroll_pans=True)
    a plain scroll pans (WHEEL: AppKit's scrolling deltas already say how the content moves; a line = 40 points) and
    Command/Control+scroll zooms (built, not run: goal 40)."""
    var t = node_tag[A](view)
    var dy = msg[Float64](event, "scrollingDeltaY")
    var precise = (msg(event, "hasPreciseScrollingDeltas") & 0xFF) != 0
    var window_point = msg[CGPoint](event, "locationInWindow")
    var at = in_view(view, msg[CGPoint](view, "convertPoint:fromView:", window_point.x, window_point.y, 0))
    var host = host_at[A](t[0])
    var flags = msg(event, "modifierFlags")
    if t[1] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[t[1]].spacing == 2:  # (goal 92: Canvas(taps=True): the page that holds it scrolls)
        _ = msg(msg(view, "nextResponder"), "scrollWheel:", event)
        return
    if t[1] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[t[1]].spacing == 1 and flags & (MASK_COMMAND | (1 << 18)) == 0:
        var step = 1.0 if precise else 40.0
        host[].canvas_send(t[1], WHEEL, at.x, at.y, msg[Float64](event, "scrollingDeltaX") * step, dy * step, 1, t[0])
        return
    var notches = dy / 100.0 * 4.0 if precise else dy
    host_at[A](t[0])[].canvas_send(t[1], ZOOM, at.x, at.y, 0, 0, 2.0 ** (notches / 4.0), t[0])


def on_tap[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    host_at[A](t[0])[].send(t[1], False, "", 0, t[0])


def on_paragraph_tap[A: App](target: Int, cmd: Int, recognizer: Int) abi("C"):
    """A click on a Paragraph: the character under it (the label's words laid out again in its width, as its cell lays
    them: 2 pt in), the run holding it; a link's run sends on_link (event.number = the run, event.text = its href), or
    opens the href when the app doesn't listen."""
    var label = msg(recognizer, "view")
    var t = node_tag[A](label)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].kind != PARAGRAPH:
        return
    var at = in_view(label, msg[CGPoint](recognizer, "locationInView:", label))
    var bounds = msg[CGRect](label, "bounds")
    var storage = msg(msg(cls("NSTextStorage"), "alloc"), "initWithAttributedString:", msg(label, "attributedStringValue"))
    var layout = new("NSLayoutManager")
    var box = msg(msg(cls("NSTextContainer"), "alloc"), "initWithSize:", bounds.width - 4, Float64(100000))
    _ = msg(box, "setLineFragmentPadding:", Float64(0))
    _ = msg(layout, "addTextContainer:", box)
    _ = msg(storage, "addLayoutManager:", layout)
    var glyph = msg(layout, "glyphIndexForPoint:inTextContainer:", at.x - 2, at.y, box)
    var index = msg(layout, "characterIndexForGlyphAtIndex:", glyph)
    var runs = runs_of(host[].rt.shown.nodes[t[1]])
    var start = 0
    for k in range(len(runs)):
        var n = msg(ns_string(runs[k].text), "length")  # (UTF-16 units, as the string counts)
        if index < start + n:
            var href = link_href(host[].rt.shown.nodes[t[1]], k)
            if href == "":
                return
            if host[].rt.shown.nodes[t[1]].msg == 0:
                if is_web_url(href):  # (http and https only, D-576)
                    _ = msg(msg(cls("NSWorkspace"), "sharedWorkspace"), "openURL:", msg(cls("NSURL"), "URLWithString:", ns_string(href)))
                return
            host[].send(t[1], False, href, k, t[0])
            return
        start += n


def on_menu_item[A: App](target: Int, cmd: Int, item: Int) abi("C"):
    """A menu bar item (or its ⌘ shortcut): the ITEM node its tag names."""
    var t = node_tag[A](item)
    var host = host_at[A](t[0])
    if t[1] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[t[1]].kind == ITEM:
        host[].send(t[1], False, "", 0, t[0])


def on_debug_record[A: App](target: Int, cmd: Int, item: Int) abi("C"):
    """Debug → Record a report: from now on, a picture and a view dump after every change."""
    var host = host_at[A](msg(item, "tag"))
    host[].start_report()
    host[].report.cause = "record"
    host[].snapshot()


def on_debug_snapshot[A: App](target: Int, cmd: Int, item: Int) abi("C"):
    var host = host_at[A](msg(item, "tag"))
    host[].start_report()
    host[].report.cause = "snapshot"
    host[].snapshot()


def on_debug_open[A: App](target: Int, cmd: Int, item: Int) abi("C"):
    var host = host_at[A](msg(item, "tag"))
    host[].start_report()
    _ = msg(msg(cls("NSWorkspace"), "sharedWorkspace"), "openURL:", msg(cls("NSURL"), "fileURLWithPath:", ns_string(host[].report.dir)))


def on_activity_due[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var addr = msg(number, "longLongValue")
    if host_at[A](addr)[].activity.due():
        _ = msg(target, "performSelector:withObject:afterDelay:", sel("activityDue:"), number, host_at[A](addr)[].activity.due_in())


def on_effects_due[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """The runtime's effects are due: replies and ticks go to update(), the screen catches up, the next call is set."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    host[].fx_due = -1
    var polled_at = Int(now_ns())
    var d = host[].rt.poll(now_ns() // 1000)
    host[].prof[PROF_POLL] += Int(now_ns()) - polled_at
    host[].apply(d, addr)


def on_debug_queued[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    host_at[A](msg(number, "longLongValue"))[].snapshot()


def env(name: String) -> String:
    var n = name
    var p = external_call["getenv", Int](n.as_c_string_span())
    if p == 0:
        return ""
    return from_ns(msg(cls("NSString"), "stringWithUTF8String:", p))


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


def to_float(s: String) -> Float64:
    try:
        return atof(s)
    except:
        return 0


def web_key(name: String) -> String:
    """A test step's key name as the web names it (what keyDown: sends): GDK's names (Return, BackSpace, Down…) mapped
    as GTK's gdk_keyval and key_name map them; web names and characters pass through."""
    var gdk: List[String] = ["Down", "Up", "Left", "Right", "Return", "KP_Enter", "Escape", "Tab", "ISO_Left_Tab",
                             "BackSpace", "Delete", "Page_Down", "Page_Up", "Home", "End", "space"]
    var web: List[String] = ["ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "Enter", "Enter", "Escape", "Tab", "Tab",
                             "Backspace", "Delete", "PageDown", "PageUp", "Home", "End", " "]
    for i in range(len(gdk)):
        if name == gdk[i]:
            return web[i]
    return name


def canvas_key_step[A: App](host_addr: Int, which: String, name: String, mods: Int):
    """One key on the canvas tagged `which`, as keyDown: sends it (the canvas looked up again: a key may rebuild): where words are
    being written what it types is the input method's, text; else a KEY."""
    var host = host_at[A](host_addr)
    var node = canvas_node_at(host[], which)
    if node < 0:
        return
    if host[].takes_text(node) and mods & 6 == 0 and typed_text(name) and host[].ime_caret(node)[0] >= 0 and get_shared(SLOT_MAC_IME) != 0:
        host[].ime_commit(node, name, host_addr)
        return
    host[].canvas_key(node, name, mods, host_addr)


def real_key_step[A: App](host_addr: Int, which: String, name: String):
    """realkey:K=a (or Enter, Escape, Space, ArrowDown): a key press as the system makes one (a CGEvent's NSEvent), handed to the
    canvas's own keyDown:, so that what a person's keyboard goes through is gone through (the key: step isn't given an event)."""
    var host = host_at[A](host_addr)
    var node = canvas_node_at(host[], which)
    var k = host[].canvas_at(node) if node >= 0 else -1
    var make = shim_sym("CGEventCreateKeyboardEvent")
    var put = shim_sym("CGEventKeyboardSetUnicodeString")
    if k < 0 or make == 0 or put == 0:
        print("TEST: no canvas " + which + " or no CGEvent", flush=True)
        return
    var code = 0
    var text = name
    if name == "Enter":
        code = 36
        text = "\r"
    elif name == "Escape":
        code = 53
        text = "\x1b"
    elif name == "ArrowDown":
        code = 125
        text = ""
    elif name == "Space":
        code = 49
        text = " "
    var ev = Pointer(to=make).unsafe_bitcast[def(Int, UInt16, UInt8) thin abi("C") -> Int]()[](0, UInt16(code), UInt8(1))
    var units = List[UInt16]()
    for cp in text.codepoints():
        var c = Int(cp.to_u32())
        if c > 0xFFFF:
            units.append(UInt16(0xD800 + ((c - 0x10000) >> 10)))
            units.append(UInt16(0xDC00 + ((c - 0x10000) & 0x3FF)))
        else:
            units.append(UInt16(c))
    if len(units) > 0:
        Pointer(to=put).unsafe_bitcast[def(Int, Int, Int) thin abi("C")]()[](ev, len(units), Int(units.unsafe_ptr()))
    _ = len(units)
    var ns = msg(cls("NSEvent"), "eventWithCGEvent:", ev)
    if ns != 0:
        _ = msg(host[].canvases[k].view, "keyDown:", ns)
    var let_go = shim_sym("CFRelease")
    Pointer(to=let_go).unsafe_bitcast[def(Int) thin abi("C")]()[](ev)


def pct(xs: List[Float64], q: Float64) -> Float64:
    """The q-th quantile of xs (0 when empty), as GTK's framebench takes it."""
    if len(xs) == 0:
        return 0
    var v = xs.copy()
    sort(v)
    return v[min(len(v) - 1, Int(q * Float64(len(v))))]


def one_decimal(v: Float64) -> String:
    var tenths = Int(v * 10 + (0.5 if v >= 0 else -0.5))
    var sign = "-" if tenths < 0 else ""
    tenths = abs(tenths)
    return sign + String(tenths // 10) + "." + String(tenths % 10)


def pump_run_loop(seconds: Float64):
    """Lets the run loop handle what's due (the window server's events, timers) for at most `seconds`."""
    _ = msg(msg(cls("NSRunLoop"), "currentRunLoop"), "runMode:beforeDate:", ns_string("kCFRunLoopDefaultMode"),
            msg(cls("NSDate"), "dateWithTimeIntervalSinceNow:", seconds))


def bench_gesture[A: App](host_addr: Int, node: Int, k: Int, what: String, i: Int, count: Int, mut x: Float64, mut y: Float64, drag_x0: Float64, drag_y0: Float64,
                          w: Float64, h: Float64, grow_keys: List[String]):
    """framebench's gesture i of a step (GTK's recipes), as the window server's events would arrive."""
    var host = host_at[A](host_addr)
    if what == "pan":
        var back = -1.0 if (i // 20) % 2 == 1 else 1.0  # (to and fro: what was on screen stays there)
        host[].canvas_send(node, PAN, x, y, 7 * back, 4 * back, 1, host_addr)
    elif what == "zoom":
        host[].canvas_send(node, ZOOM, w / 2, h / 2, 0, 0, 1.01 if i < count // 2 else 1.0 / 1.01, host_addr)
    elif what == "finish":  # (short strokes: press, three moves, release; each release adds a stroke to the page)
        var step = i % 5
        if step == 0:
            x = w * (0.15 + 0.6 * Float64((i // 5) % 10) / 10.0)
            y = h * (0.2 + 0.6 * Float64((i // 50) % 4) / 4.0)
            host[].canvases[k].moved = False
            host[].canvas_send(node, PRESS, x, y, 0, 0, 1, host_addr, 0.3)
        elif step < 4:
            x += 9.0
            y += 3.0 * Float64(step)
            host[].canvases[k].moved = True
            host[].canvas_send(node, PAN, x, y, 9, 3, 1, host_addr, 0.3 + 0.2 * Float64(step))
        else:
            host[].canvas_send(node, RELEASE, x, y, 0, 0, 1, host_addr, 0.5)
    elif what == "dragone" or what == "drag40":  # (benchmark-f034's dragPath, as GTK's: to +160,+90 (40: +120,+70), a sine of 40 across it)
        if i == 0:
            host[].canvases[k].moved = False
            host[].canvas_send(node, PRESS, x, y, 0, 0, 1, host_addr)
        elif i == count - 1:
            host[].canvas_send(node, RELEASE, x, y, 0, 0, 1, host_addr)
        else:
            host[].canvases[k].moved = True
            var t = Float64(i) / Float64(count - 2)
            var tx = drag_x0 + (160.0 if what == "dragone" else 120.0) * t
            var ty = drag_y0 + (90.0 if what == "dragone" else 70.0) * t + sin(t * 6.283185307) * 40
            host[].canvas_send(node, PAN, tx, ty, tx - x, ty - y, 1, host_addr)
            x = tx
            y = ty
    elif what == "undo" or what == "redo" or what == "undoredo":  # (⌘Z / ⇧⌘Z: one step back or forth each frame; undoredo alternates)
        host[].canvas_key(node, "z", 2 if what == "undo" or (what == "undoredo" and i % 2 == 0) else 3, host_addr)
    elif what == "open" or what == "openpress":  # (the app reopens the note, cold: its first frame is this frame's)
        host[].input_activity(host_addr)  # (the click the open stands for)
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:reopen")
        var dro = host[].rt.refresh()
        host[].apply(dro, host_addr)
    elif what == "type" or what == "grow":
        var typed = String("native mojo is fast ")
        var ch = String(typed[byte = i % 20 : i % 20 + 1])
        if what == "grow":
            ch = grow_keys[i]
        host[].canvas_key(node, ch, 0, host_addr)
    else:  # draw: a wandering line across the page
        x += 3.0 + Float64(i % 5) * 0.4
        y += 2.0 * (1.0 if (i // 40) % 2 == 0 else -1.0)
        host[].canvas_send(node, PAN, x, y, 3, 2, 1, host_addr, 0.3 + 0.6 * Float64(i % 50) / 50.0)


def frame_bench_paced[A: App](host_addr: Int, rest: String):
    """framebench with MOJOUI_BENCH_PACED=1 (GTK's, D-8026): the app's own 60 Hz tick draws every frame, nothing is measured inside
    one, and the next gesture is given once a tick has drawn the last. Printed: gap_* (from one drawing tick to the next, as a
    page's requestAnimationFrame gaps) and lat_* (the gesture to its picture handed to Core Animation); open: the open to its
    first picture, the gaps of the frames it comes in, complete_*; openpress: press_lat_*. Like-for-like only with the screen
    unlocked and the app in front (BENCHSTATE, printed before each step)."""
    var host = host_at[A](host_addr)
    var kv = split_at(rest, "=")
    var spec = split_at(kv[1], ",")
    var what = spec[0] if spec[0] != "typing" else String("type")
    var count = max(to_int(spec[1]), 1)
    var tag = kv[0]
    bench_settle[A](host_addr, 3_000_000_000)
    var node = canvas_node_at(host[], tag)
    var k = host[].canvas_at(node) if node >= 0 else -1
    if k < 0:
        print("TEST: no canvas", tag, flush=True)
        return
    print_bench_state[A](host_addr, what)
    var b = msg[CGRect](host[].canvases[k].view, "bounds")
    var w = b.width
    var h = b.height
    var x = w * 0.3
    var y = h * 0.3
    var drag_x0 = x
    var drag_y0 = y
    var sp = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + (String("open") if what == "openpress" else what))
    var d0 = host[].rt.refresh()
    host[].apply(d0, host_addr)
    bench_settle[A](host_addr, 500_000_000)
    if what == "dragone" or what == "drag40":
        if sp[0] < 0:
            print("FRAMEBENCH: " + tag + "=" + what + " the app gave no spot", flush=True)
            return
        x = sp[0]
        y = sp[1]
        drag_x0 = x
        drag_y0 = y
        count += 2
    if what == "draw" or what == "pan":
        host[].canvases[k].moved = False
        host[].canvas_send(node, PRESS, x, y, 0, 0, 1, host_addr, 0.6 if what == "draw" else 0.0)
        host[].canvases[k].moved = True
        bench_settle[A](host_addr, 300_000_000)
    var opens = what == "open" or what == "openpress"
    if host[].watch.on:
        if host[].watch.link == 0 and host[].window != 0:
            host[].watch.link = msg(msg(host[].window, "displayLinkWithTarget:selector:", host[].canvases[k].view, sel("vsyncSeen:")), "retain")
            _ = msg(host[].watch.link, "addToRunLoop:forMode:", msg(cls("NSRunLoop"), "mainRunLoop"), host[].common_modes)
        var scr = msg(host[].window, "screen")
        print("FRAMEWATCH: screen maximumFramesPerSecond=" + String(msg(scr, "maximumFramesPerSecond") if scr != 0 else -1) + " backingScale=" + one_decimal(msg[Float64](host[].window, "backingScaleFactor"))
              + " occlusion=" + String(msg(host[].window, "occlusionState")) + " canvas " + one_decimal(w) + "x" + one_decimal(h), flush=True)
        bench_settle[A](host_addr, 200_000_000)
        host[].watch.clear()
    var gaps = List[Float64]()
    var lats = List[Float64]()
    var press_lats = List[Float64]()
    var press_code_lats = List[Float64]()  # (D-8102) the press to its frame committed
    var press_code_seen = False
    var completes = List[Float64]()
    var missed = 0
    var on_gpu = 0
    var on_cpu = 0
    var last = -1
    var keys = List[String]()
    var split = env("MOJOUI_BENCH_SPLIT") == "1"  # (c31, diagnostic: each step's time split; and to the web's end point, the frame's own code done)
    var cpu_lats = List[Float64]()
    for i in range(count):
        node = canvas_node_at(host[], tag)
        k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            missed += 1
            continue
        var frames0 = host[].g2d_frames
        var shown0 = len(host[].g2d_shown_ms) + len(host[].g2d_pk)  # (the pictures still on their way are earlier gestures')
        var drawn0 = host[].canvases[k].drawn
        var t0 = Int(now_ns())
        bench_gesture[A](host_addr, node, k, what, i, count, x, y, drag_x0, drag_y0, w, h, keys)
        var t_ev = Int(now_ns())
        if split:
            print("STEPSTART: " + what + " " + String(i), flush=True)
        host[].wake()
        var by = t0 + 2_000_000_000
        var drew = False
        var seen = False
        var t_drew = 0
        var tick_at = 0
        var parts = (0.0, 0.0, 0.0)
        while Int(now_ns()) < by:  # (the tick that draws it; then its picture handed over, which the next tick may do)
            pump_run_loop(0.0005)
            node = canvas_node_at(host[], tag)
            k = host[].canvas_at(node) if node >= 0 else -1
            if not drew and (host[].g2d_frames != frames0 or (k >= 0 and host[].canvases[k].drawn != drawn0)):
                drew = True
                t_drew = Int(now_ns())
                tick_at = host[].drew_tick_ns  # (now: a later tick, the background work a lean frame left, would move it)
                parts = (host[].g2d_parts[0], host[].g2d_parts[1], host[].g2d_parts[2])
                if host[].g2d_frames != frames0:
                    on_gpu += 1
                else:
                    on_cpu += 1
                if last >= 0 and not opens:
                    gaps.append(Float64(host[].drew_tick_ns - last) / 1e6)
                last = host[].drew_tick_ns
            if drew and (len(host[].g2d_shown_ms) > shown0 or host[].g2d_frames == frames0):
                seen = True
                break
            if drew and not opens and (what == "pan" or what == "zoom" or what == "draw" or what == "dragone" or what == "drag40" or what == "type") and i < count - 1:
                break  # (a stream: the next gesture meets the next tick; the pictures keep coming a frame behind)
        if not drew:
            missed += 1
            continue
        if seen:
            lats.append(Float64(Int(now_ns()) - t0) / 1e6)
        if seen and drew:
            cpu_lats.append(Float64(t_drew - t0) / 1e6)  # (D-8101: the gesture to its frame committed: the frame begun, the app's own code done)
        if split and drew:
            var t_seen = Int(now_ns())
            var gms = host[].g2d_done[len(host[].g2d_done) - 1] if len(host[].g2d_done) > 0 else 0.0
            print("SPLIT: " + what + " " + String(i) + " event " + one_decimal(Float64(t_ev - t0) / 1e6) + " to_tick " + one_decimal(Float64(tick_at - t_ev) / 1e6)
                  + " frame " + one_decimal(Float64(t_drew - tick_at) / 1e6) + " (scene " + one_decimal(parts[0]) + " batch " + one_decimal(parts[1]) + " encode " + one_decimal(parts[2])
                  + ") gpu " + one_decimal(gms) + " to_shown " + one_decimal(Float64(t_seen - t_drew) / 1e6) + " total " + one_decimal(Float64(t_seen - t0) / 1e6), flush=True)
        if opens:
            var pressed = False
            var press_ns = 0
            var press_shown = 0
            var press_frames = 0
            var done_by = Int(now_ns()) + 5_000_000_000
            var tick_seen = last
            var done_shown = -1  # (the app said it's complete: the picture drawn after that, handed over, ends the open)
            var done_frames = 0
            while Int(now_ns()) < done_by:
                pump_run_loop(0.0005)
                node = canvas_node_at(host[], tag)
                k = host[].canvas_at(node) if node >= 0 else -1
                if k < 0:
                    break
                if host[].drew_tick_ns != tick_seen:
                    gaps.append(Float64(host[].drew_tick_ns - tick_seen) / 1e6)
                    tick_seen = host[].drew_tick_ns
                if what == "openpress" and not pressed:
                    var at = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:openspot")
                    if at[0] >= 0:
                        pressed = True
                        press_ns = Int(now_ns())
                        press_shown = len(host[].g2d_shown_ms) + len(host[].g2d_pk)  # (the pictures still on their way are the frames before it)
                        press_frames = host[].g2d_frames
                        host[].canvas_send(node, PRESS, at[0], at[1], 0, 0, 1, host_addr)
                        host[].canvas_send(node, RELEASE, at[0], at[1], 0, 0, 1, host_addr)
                        host[].wake()
                if press_ns > 0 and host[].g2d_frames != press_frames and not press_code_seen:
                    press_code_lats.append(Float64(Int(now_ns()) - press_ns) / 1e6)
                    press_code_seen = True
                if press_ns > 0 and host[].g2d_frames != press_frames and len(host[].g2d_shown_ms) > press_shown:
                    press_lats.append(Float64(Int(now_ns()) - press_ns) / 1e6)
                    press_ns = 0
                    press_code_seen = False
                if done_shown < 0 and host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:loading")[0] < 0.5:
                    done_shown = len(host[].g2d_shown_ms) + len(host[].g2d_pk)
                    done_frames = host[].g2d_frames
                    if len(gaps) == 0 and len(host[].g2d_pk) == 0:
                        break  # (complete in the open's own frame)
                if done_shown >= 0 and press_ns == 0 and ((host[].g2d_frames > done_frames and len(host[].g2d_shown_ms) > done_shown) or (host[].idle() and len(host[].g2d_pk) == 0)):
                    break
            completes.append(Float64(Int(now_ns()) - t0) / 1e6)
            bench_settle[A](host_addr, 300_000_000)
            last = -1
    if host[].watch.on:
        print("FRAMEWATCH: " + what + host[].watch.line(), flush=True)
    node = canvas_node_at(host[], tag)
    if node >= 0 and (what == "pan" or what == "draw"):
        host[].canvas_send(node, RELEASE, x, y, 0, 0, 1, host_addr, 0.6 if what == "draw" else 0.0)
    bench_settle[A](host_addr, 1_000_000_000)
    var over = 0
    for g in gaps:
        if g > 20.0:
            over += 1
    var n = on_gpu + on_cpu
    if split:
        print("SPLITSUM: " + what + " to_code_done_p95=" + one_decimal(pct(cpu_lats, 0.95)) + " to_code_done_max=" + one_decimal(pct(cpu_lats, 1.0)), flush=True)
    print("FRAMEBENCH: " + what + " n=" + String(n) + " missed=" + String(missed) + " unchanged=0 renderer=" + ("gpu2d-Metal" if on_cpu == 0 else "mixed") + " p95=0.0 max=0.0 gpu_frames=" + String(on_gpu)
          + " cpu_frames=" + String(on_cpu) + " gap_n=" + String(len(gaps)) + " gap_p50=" + one_decimal(pct(gaps, 0.5)) + " gap_p95=" + one_decimal(pct(gaps, 0.95)) + " gap_max=" + one_decimal(pct(gaps, 1.0))
          + " gap_over20=" + String(over) + " lat_p95=" + one_decimal(pct(lats, 0.95)) + " lat_max=" + one_decimal(pct(lats, 1.0))
          + " lat_code_p95=" + one_decimal(pct(cpu_lats, 0.95)) + " lat_code_max=" + one_decimal(pct(cpu_lats, 1.0)) + " press_lat_n=" + String(len(press_lats))
          + " press_lat_p95=" + one_decimal(pct(press_lats, 0.95)) + " press_lat_max=" + one_decimal(pct(press_lats, 1.0))
          + " press_lat_code_p95=" + one_decimal(pct(press_code_lats, 0.95)) + " press_lat_code_max=" + one_decimal(pct(press_code_lats, 1.0))
          + ((" during_n=" + String(len(gaps)) + " complete_p95=" + one_decimal(pct(completes, 0.95)) + " complete_p50=" + one_decimal(pct(completes, 0.5)) + " complete_max=" + one_decimal(pct(completes, 1.0))) if opens else String("")), flush=True)


def frame_bench[A: App](host_addr: Int, rest: String):
    """framebench:K=pan|zoom|draw|finish|type|grow,N (goal 75, GTK's recipes): N gestures on canvas K, one at a time
    (PAN by 7,4 points, to and fro every 20; ZOOM by 1.01× around the middle, in then out; draw: one pen stroke of N
    moves; finish: short strokes, press, three moves, release; type: N characters of "native mojo is fast "; grow: per
    topic Tab (the first) or Enter, "t", Enter, then Space twice), each followed by the frame that shows it, done
    synchronously. A frame's work = the gesture's handling (update and the diff, plus a frame event when the canvas asks
    for them, as the tick sends) + the canvas's draw (the app's draw() into its pixels or the offered IOSurface, and the
    picture handed to AppKit: a CGImage in the image view, or the IOSurface as a layer's contents) + the paint (the
    window's displayIfNeeded and a CATransaction flush: the layer tree committed to the render server). The window
    server's compositing after the commit isn't in it. The 60 Hz timer is stopped while it runs (its tick would draw
    outside the timing). Prints GTK's FRAMEBENCH line; renderer= AppKit-IOSurface (every frame on the GPU's
    IOSurface), AppKit-CPU (every frame a CGImage of the CPU's pixels) or AppKit-mixed."""
    if env("MOJOUI_BENCH_PACED") == "1":
        frame_bench_paced[A](host_addr, rest)
        return
    var host = host_at[A](host_addr)
    var kv = split_at(rest, "=")
    var spec = split_at(kv[1], ",")
    var what = spec[0] if spec[0] != "typing" else String("type")  # (GTK's name for the same step)
    var count = max(to_int(spec[1]), 1)
    var tag = kv[0]
    var node = canvas_node_at(host[], tag)
    var k = host[].canvas_at(node) if node >= 0 else -1
    if k < 0:
        print("TEST: no canvas", tag, flush=True)
        return
    var wait_by = Int(now_ns()) + 3_000_000_000  # (from a drawn, quiet canvas)
    while not host[].idle() and Int(now_ns()) < wait_by:
        pump_run_loop(0.005)
    host[].stop_frames()
    node = canvas_node_at(host[], tag)
    k = host[].canvas_at(node) if node >= 0 else -1
    if k < 0:
        print("TEST: no canvas", tag, flush=True)
        return
    var b = msg[CGRect](host[].canvases[k].view, "bounds")
    var w = b.width
    var h = b.height
    var grow_keys = List[String]()
    if what == "grow":
        for t in range(count):
            grow_keys.append("Tab" if t == 0 else "Enter")
            grow_keys.append("t")
            grow_keys.append("Enter")
        grow_keys.append(" ")
        grow_keys.append(" ")
        count = len(grow_keys)
    var works = List[Float64]()
    var events = List[Float64]()
    var draws = List[Float64]()
    var paints = List[Float64]()
    var x = w * 0.3
    var y = h * 0.3
    var missed = 0
    var on_gpu = 0
    var on_cpu = 0
    var on_g2d = 0
    var g_scene = List[Float64]()
    var g_batch = List[Float64]()
    var g_metal = List[Float64]()
    var g_gpu = List[Float64]()
    var g_layers = List[String]()
    var diag = List[String]()  # (per frame: event, paint, layout, slept, wall: FRAMES)
    var g2d_at = List[Int]()  # (per frame: which gpu2d frame of this step it is, -1: none)
    var walls = List[Float64]()  # (each frame's wall time, the GPU waits included)  # (per GPU frame: layers rebuilt/kept/grown, polygon groups)
    # (D-7984) the app readies the step first, as on GTK (a tool, a text box: App.bench_step "bench:<what>"), and for Personal
    # Note's own steps says where (an object to drag, the lead of 40 it selected) or prepares them (a history, a reopen)
    var drag_x0 = x
    var drag_y0 = y
    if what == "pan" or what == "zoom" or what == "draw" or what == "type" or what == "finish":
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + what)
        var d0 = host[].rt.refresh()
        host[].apply(d0, host_addr)
        bench_settle[A](host_addr, 300_000_000)
    if what == "dragone" or what == "drag40" or what == "undoredo" or what == "open" or what == "openpress" or what == "undo" or what == "redo":
        var sp = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + (String("open") if what == "openpress" else what))
        var d0 = host[].rt.refresh()
        host[].apply(d0, host_addr)
        bench_settle[A](host_addr, 500_000_000)
        if what == "dragone" or what == "drag40":
            if sp[0] < 0:
                print("FRAMEBENCH: " + tag + "=" + what + " the app gave no spot", flush=True)
                return
            x = sp[0]
            y = sp[1]
            drag_x0 = x
            drag_y0 = y
            count += 2  # (D-8000: the press that lifts and the drop are timed too, as on GTK)
    if what == "draw" or what == "pan":  # (a drag: press, the moves, release; the app's tool decides what it does)
        host[].canvases[k].moved = False
        host[].canvas_send(node, PRESS, x, y, 0, 0, 1, host_addr, 0.6 if what == "draw" else 0.0)
        host[].canvases[k].moved = True
        host[].draw_canvas(k, host_addr)
    var window = host[].window
    host[].finish_gpu2d(0)
    host[].g2d_done.clear()
    host[].g2d_shown_ms.clear()
    var failed0 = host[].g2d_failed
    var inplace0 = host[].labels_in_place
    var trace_dirty = env("MOJOUI_FRAMEBENCH_DIRTY") == "1"  # (diagnosis: which views ask for layout or constraints, frames 0–2)
    var relaid0 = host[].labels_relaid
    var during = List[Float64]()  # (open/openpress, D-7944 as on GTK: each frame after the open's own until it's complete)
    var presses = List[Float64]()  # (openpress: the press during the open, to the frame that shows it)
    var completes = List[Float64]()  # (the open request to the frame that completed it)
    for i in range(count):
        node = canvas_node_at(host[], tag)  # (a rebuild may have renumbered the screen)
        k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            missed += 1
            continue
        var drawn0 = host[].canvases[k].drawn
        var gpu0 = host[].canvases[k].gpu_frames
        var g2d0 = host[].g2d_frames
        take_waits(host[].g2d)  # (the waits before this frame aren't its own)
        var c0 = thread_cpu_ns()
        var ru0 = usage()
        var t0 = Int(now_ns())
        bench_gesture[A](host_addr, node, k, what, i, count, x, y, drag_x0, drag_y0, w, h, grow_keys)
        node = canvas_node_at(host[], tag)
        k = host[].canvas_at(node) if node >= 0 else -1
        if k >= 0 and host[].rt.shown.nodes[node].msg2 != 0:  # (the frame event the tick would send first)
            var d = host[].rt.frame(node, 16667)
            host[].apply(d, host_addr)
            node = canvas_node_at(host[], tag)
            k = host[].canvas_at(node) if node >= 0 else -1
        var s0 = slept_ms(host[].g2d)
        var t1 = Int(now_ns())
        var drew = False
        if k >= 0:
            if host[].canvases[k].drawn != drawn0:  # (a rebuild made a new canvas: its picture is drawn from scratch)
                drawn0 = -1
            host[].g2d_defer = True  # (as tick: a GPU frame is committed, not waited for, D-7555)
            host[].draw_canvas(k, host_addr)
            host[].g2d_defer = False
        var s1 = slept_ms(host[].g2d)
        if trace_dirty and i < 3:  # (diagnosis only: its time lands in the frame's draw)
            print("DIRTY " + what + " f" + String(i) + ": " + dirty_views(msg(msg(window, "contentView"), "superview"), 0), flush=True)
        var t2 = Int(now_ns())
        var c2 = thread_cpu_ns()
        var need_l = msg(window, "contentView") != 0 and (msg(msg(window, "contentView"), "needsLayout") & 0xFF) != 0
        _ = msg(window, "layoutIfNeeded")  # (displayIfNeeded's first part, timed apart: FRAMES' L)
        var t2l = Int(now_ns())
        var c2l = thread_cpu_ns()
        _ = msg(window, "displayIfNeeded")
        var t2d = Int(now_ns())
        var sf0 = slept_ms(host[].g2d)
        host[].finish_frame()  # (as tick: completed frames shown, at most g2d_keep left in flight)
        var sf1 = slept_ms(host[].g2d)
        var t2f = Int(now_ns())
        _ = msg(cls("CATransaction"), "flush")
        var t3 = Int(now_ns())
        var c3 = thread_cpu_ns()
        var ru1 = usage()
        var s2 = slept_ms(host[].g2d)
        node = canvas_node_at(host[], tag)
        k = host[].canvas_at(node) if node >= 0 else -1
        if k >= 0:  # (a GPU frame counts even when the version reads the same: mid-animation it stays -1, drawn every frame)
            drew = host[].canvases[k].drawn != drawn0 or host[].g2d_frames != g2d0
        # (a gpu2d frame's work: its CPU time and the GPU's time on it, not the time the thread slept while the GPU
        # queued it or woke up: GTK's rule, D-7528, D-7541; the GPU's time is added below, once the frame completed. The
        # wall time is printed too, and on the Mac it must pass as well, D-7554; GPU times as frames complete, D-7556)
        if not drew:
            missed += 1
        else:
            var is_g2d = host[].g2d_frames != g2d0
            if is_g2d:
                on_g2d += 1
                g_scene.append(host[].g2d_parts[0])
                g_batch.append(host[].g2d_parts[1])
                g_metal.append(host[].g2d_parts[2])
                g_layers.append(String(Int(host[].g2d_parts[4])) + "/" + String(Int(host[].g2d_parts[5])) + "/" + String(Int(host[].g2d_parts[6])) + "/" + String(Int(host[].g2d_parts[8])) + ":" + String(Int(host[].g2d_parts[7]))
                                + " i" + one_decimal(host[].g2d_parts[11]) + " k" + String(Int(host[].g2d_parts[12])))
            if host[].canvases[k].gpu_frames != gpu0:
                on_gpu += 1
            else:
                on_cpu += 1
            var ev = Float64(t1 - t0) / 1e6
            var dm = Float64(t2 - t1) / 1e6 - (s1 - s0)  # (CPU only: the GPU's time is added when it's known)
            var pm = Float64(t3 - t2) / 1e6 - (s2 - s1)
            events.append(ev)
            draws.append(dm)
            paints.append(pm)
            works.append(ev + dm + pm)
            walls.append(Float64(t3 - t0) / 1e6)
            g2d_at.append(on_g2d - 1 if is_g2d else -1)
            # (the wall breakdown, D-7584: E event, D our draw (CPU, its sleeps out), L AppKit's layout (* = the content
            # view asked for one), P AppKit's display, F showing completed GPU frames, C the CATransaction commit; s the
            # GPU waits, c the main thread's CPU time (cp: in L–C), o off the CPU without our waits (the OS ran something
            # else, or a call blocked: wall − CPU − s); pf major/minor page faults and cs voluntary/involuntary context
            # switches in the frame (the process's, when any); then each GPU wait: d(rain) or w(ait for a frame)
            # slept/commit→start/GPU. The frame with the longest wall prints it on the FRAMEBENCH line as wall_worst)
            var wall = Float64(t3 - t0) / 1e6
            var cpu = Float64(c3 - c0) / 1e6
            var why = String(" e") + one_decimal(ev) + " d" + one_decimal(dm) + " L" + one_decimal(Float64(t2l - t2) / 1e6) + ("*" if need_l else "") + "/" + one_decimal(Float64(c2l - c2) / 1e6)
            why += " P" + one_decimal(Float64(t2d - t2l) / 1e6) + " F" + one_decimal(Float64(t2f - t2d) / 1e6 - (sf1 - sf0)) + " C" + one_decimal(Float64(t3 - t2f) / 1e6)
            why += " s" + one_decimal(s2 - s0) + " c" + one_decimal(cpu) + " cp" + one_decimal(Float64(c3 - c2) / 1e6) + " o" + one_decimal(max(wall - cpu - (s2 - s0), 0.0)) + " W" + one_decimal(wall)
            if ru1[0] != ru0[0] or ru1[1] != ru0[1]:  # (page faults in the frame: major = read from disk, minor)
                why += " pf" + String(ru1[1] - ru0[1]) + "/" + String(ru1[0] - ru0[0])
            if ru1[2] != ru0[2] or ru1[3] != ru0[3]:  # (context switches in the frame: voluntary/involuntary (preempted))
                why += " cs" + String(ru1[2] - ru0[2]) + "/" + String(ru1[3] - ru0[3])
            why += take_waits(host[].g2d)
            diag.append(why)
        if what == "open" or what == "openpress":  # (D-7984) the progressive open's later frames, each timed as one
            host[].finish_gpu2d(0)  # (the open's own frame's GPU time lands in its place first)
            var give_up = Int(now_ns()) + 5_000_000_000
            var pressed = False
            var last_done = Int(now_ns())
            while Int(now_ns()) < give_up:
                node = canvas_node_at(host[], tag)
                k = host[].canvas_at(node) if node >= 0 else -1
                if k < 0:
                    break
                var press_ev = 0.0
                var is_press = False
                if what == "openpress" and not pressed:  # (a press where the partial board shows an object: an edit during the open)
                    var sp = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:openspot")
                    if sp[0] >= 0:
                        pressed = True
                        is_press = True
                        var tp = Int(now_ns())
                        host[].canvas_send(node, PRESS, sp[0], sp[1], 0, 0, 1, host_addr)
                        host[].canvas_send(node, RELEASE, sp[0], sp[1], 0, 0, 1, host_addr)
                        press_ev = Float64(Int(now_ns()) - tp) / 1e6
                if not is_press and host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:loading")[0] < 0.5:
                    break
                var work = open_tail_frame[A](host_addr, tag)
                last_done = Int(now_ns())
                if is_press:
                    presses.append(work + press_ev)
                    if env("MOJOUI_FRAMEBENCH_FRAMES") == "1":  # (where a press during an open goes: its handling, then its frame)
                        print("PRESS: event " + one_decimal(press_ev) + " frame " + one_decimal(work) + " scene " + one_decimal(host[].g2d_parts[0]) + " batch " + one_decimal(host[].g2d_parts[1])
                              + " rest " + one_decimal(host[].g2d_parts[2]), flush=True)
                elif work >= 0:
                    during.append(work)
            if what == "openpress" and not pressed:
                presses.append(-1)  # (the press never reached a frame: reported, and the row fails)
            completes.append(Float64(last_done - t0) / 1e6)
        pump_run_loop(0)  # (the window server's events, untimed)
    node = canvas_node_at(host[], tag)
    if node >= 0 and (what == "pan" or what == "draw"):
        host[].canvas_send(node, RELEASE, x, y, 0, 0, 1, host_addr, 0.6 if what == "draw" else 0.0)
    host[].finish_gpu2d(0)  # (the step's last frames: shown, their GPU times known)
    var failed = host[].g2d_failed - failed0  # (committed, but the GPU didn't complete them: the CPU executor drew what was shown)
    on_gpu -= failed
    on_cpu += failed
    for i in range(len(works)):  # (each gpu2d frame's GPU time, in commit order, into its draw and its work)
        var j = g2d_at[i]
        var gms = host[].g2d_done[j] if j >= 0 and j < len(host[].g2d_done) else 0.0
        draws[i] += gms
        works[i] += gms
        if j >= 0:
            g_gpu.append(gms)
    host[].wake()
    if env("MOJOUI_FRAMEBENCH_FRAMES") == "1":  # (every frame's work and its GPU parts, in order: where the slow ones fall)
        var line = String("FRAMES: ") + what
        for i in range(len(works)):
            line += " " + one_decimal(works[i])
            if i < len(g_scene):
                line += "(" + one_decimal(g_scene[i]) + "/" + one_decimal(g_batch[i]) + "/" + one_decimal(g_metal[i]) + "/" + one_decimal(g_gpu[i]) + " " + g_layers[i] + diag[i] + ")"
        print(line, flush=True)
    var worst = 0  # (the frame with the longest wall time: its breakdown on the FRAMEBENCH line, so a spike names its cause)
    for i in range(len(walls)):
        if walls[i] > walls[worst]:
            worst = i
    var wall_why = String("")
    if worst < len(diag):
        wall_why = " wall_worst=f" + String(worst) + ":" + String(diag[worst].strip()).replace(" ", ",")
        if worst < len(works):
            wall_why += ",work" + one_decimal(works[worst])
    var renderer = String("AppKit-IOSurface") if on_cpu == 0 and on_gpu > 0 else (String("AppKit-CPU") if on_gpu == 0 else String("AppKit-mixed"))
    if on_g2d > 0:  # (goal 75 M3: our renderer on Metal drew them; each frame's GPU work is in its draw time)
        renderer = String("gpu2d-Metal") if on_g2d == len(works) else String("gpu2d-Metal-mixed")
    var scale = msg[Float64](window, "backingScaleFactor") if window != 0 else 0.0
    if env("MOJOUI_BENCHSTATE") == "1":
        print_bench_state[A](host_addr, what)
    print("FRAMEBENCH: " + what + " n=" + String(len(works)) + " missed=" + String(missed) + " unchanged=0 renderer=" + renderer
          + " labels_in_place=" + String(host[].labels_in_place - inplace0) + " labels_relaid=" + String(host[].labels_relaid - relaid0)
          + " p50=" + one_decimal(pct(works, 0.5)) + " p95=" + one_decimal(pct(works, 0.95)) + " max=" + one_decimal(pct(works, 1.0))
          + " event_p95=" + one_decimal(pct(events, 0.95)) + " draw_p95=" + one_decimal(pct(draws, 0.95))
          + " paint_p95=" + one_decimal(pct(paints, 0.95)) + " draw_max=" + one_decimal(pct(draws, 1.0))
          + " paint_max=" + one_decimal(pct(paints, 1.0)) + " wall_p95=" + one_decimal(pct(walls, 0.95)) + " wall_max=" + one_decimal(pct(walls, 1.0)) + " gpu_frames=" + String(on_gpu) + " cpu_frames=" + String(on_cpu) + " gpu2d_frames=" + String(on_g2d)
          + " canvas=" + String(Int(w)) + "x" + String(Int(h)) + "pt@" + one_decimal(scale) + "x"
          + ((" scene_p95=" + one_decimal(pct(g_scene, 0.95)) + " batch_p95=" + one_decimal(pct(g_batch, 0.95)) + " metal_p95=" + one_decimal(pct(g_metal, 0.95))
              + " gpu_p50=" + one_decimal(pct(g_gpu, 0.5)) + " gpu_p95=" + one_decimal(pct(g_gpu, 0.95)) + " scene_max=" + one_decimal(pct(g_scene, 1.0))
              + " metal_max=" + one_decimal(pct(g_metal, 1.0)) + " gpu_max=" + one_decimal(pct(g_gpu, 1.0))
              + " shown=" + String(len(host[].g2d_shown_ms)) + " shown_p50=" + one_decimal(pct(host[].g2d_shown_ms, 0.5)) + " shown_p95=" + one_decimal(pct(host[].g2d_shown_ms, 0.95))
              + " shown_max=" + one_decimal(pct(host[].g2d_shown_ms, 1.0))) if on_g2d > 0 else String(""))
          + ((" during_n=" + String(len(during)) + " during_p95=" + one_decimal(pct(during, 0.95)) + " during_max=" + one_decimal(pct(during, 1.0))
              + " complete_p50=" + one_decimal(pct(completes, 0.5)) + " complete_max=" + one_decimal(pct(completes, 1.0))) if what == "open" or what == "openpress" else String(""))
          + ((" press_n=" + String(len(presses)) + " press_p95=" + one_decimal(pct(presses, 0.95)) + " press_max=" + one_decimal(pct(presses, 1.0))) if what == "openpress" else String(""))
          + wall_why, flush=True)


def open_tail_frame[A: App](host_addr: Int, tag: String) -> Float64:
    """One frame of a progressive open after its first, drawn as the tick draws it and timed as framebench times its own
    (the frame event, the draw's CPU time without its GPU waits, AppKit's display and commit, then the GPU's time on it
    once complete); -1 when nothing was drawn. Its GPU times are taken out of g2d_done so framebench's order holds."""
    var host = host_at[A](host_addr)
    var node = canvas_node_at(host[], tag)
    var k = host[].canvas_at(node) if node >= 0 else -1
    if k < 0:
        return -1.0
    var drawn0 = host[].canvases[k].drawn
    var g2d0 = host[].g2d_frames
    var done0 = len(host[].g2d_done)
    var t0 = Int(now_ns())
    if host[].rt.shown.nodes[node].msg2 != 0:
        var d = host[].rt.frame(node, 16667)
        host[].apply(d, host_addr)
        node = canvas_node_at(host[], tag)
        k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            return -1.0
    var s0 = slept_ms(host[].g2d)
    host[].g2d_defer = True
    host[].draw_canvas(k, host_addr)
    host[].g2d_defer = False
    var window = host[].window
    _ = msg(window, "layoutIfNeeded")
    _ = msg(window, "displayIfNeeded")
    host[].finish_frame()
    _ = msg(cls("CATransaction"), "flush")
    var t1 = Int(now_ns())
    var s1 = slept_ms(host[].g2d)
    var drew = host[].canvases[k].drawn != drawn0 or host[].g2d_frames != g2d0
    host[].finish_gpu2d(0)
    var gms = 0.0
    while len(host[].g2d_done) > done0:
        gms += host[].g2d_done.pop()
    pump_run_loop(0)
    if not drew:
        return -1.0
    return Float64(t1 - t0) / 1e6 - (s1 - s0) + gms


def dirty_views(v: Int, depth: Int) -> String:
    """Diagnosis (MOJOUI_FRAMEBENCH_DIRTY=1): the views under v that need layout (L), constraints (U), display (D) or their layer redrawn (Y)."""
    if v == 0 or depth > 40:
        return ""
    var out = String("")
    var l = (msg(v, "needsLayout") & 0xFF) != 0
    var u = (msg(v, "needsUpdateConstraints") & 0xFF) != 0
    var d = (msg(v, "needsDisplay") & 0xFF) != 0
    var ld = msg(v, "layer") != 0 and (msg(msg(v, "layer"), "needsDisplay") & 0xFF) != 0
    if l or u or d or ld:
        out += " " + from_ns(msg(msg(v, "className"), "description")) + "@" + String(depth) + ":" + ("L" if l else "") + ("U" if u else "") + ("D" if d else "") + ("Y" if ld else "")
        if (msg(v, "isKindOfClass:", cls("NSTextField")) & 0xFF) != 0:
            out += "'" + from_ns(msg(v, "stringValue")) + "'"
    var subs = msg(v, "subviews")
    for j in range(msg(subs, "count")):
        out += dirty_views(msg(subs, "objectAtIndex:", j), depth + 1)
    return out


def usage() -> List[Int]:
    """The process's minor and major page faults and voluntary and involuntary context switches so far (getrusage;
    macOS's struct rusage: two timevals, then longs), for framebench's wall breakdown (D-7584)."""
    var ru = List[Int](length=18, fill=0)
    _ = external_call["getrusage", c_int](c_int(0), Int(ru.unsafe_ptr()))  # RUSAGE_SELF
    return [ru[8], ru[9], ru[16], ru[17]]  # ru_minflt, ru_majflt, ru_nvcsw, ru_nivcsw


def thread_cpu_ns() -> Int:
    """The calling thread's CPU time (CLOCK_THREAD_CPUTIME_ID, 16 on macOS), for framebench's wall breakdown."""
    return Int(external_call["clock_gettime_nsec_np", UInt64](c_int(16)))


def take_waits(g2d: Int) -> String:
    """gpu2d's GPU waits since the last call, as framebench's breakdown shows them (D-7584), and forgets them."""
    if g2d == 0:
        return ""
    var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=g2d)
    var out = String("")
    var i = 0
    while i + 3 < len(g[].metal.wait_log):
        ref lg = g[].metal.wait_log
        out += (" d" if lg[i] == 1.0 else " w") + one_decimal(lg[i + 1])
        if lg[i + 2] >= 0:
            out += "/" + one_decimal(lg[i + 2]) + "/" + one_decimal(lg[i + 3])
        i += 4
    g[].metal.wait_log.clear()
    return out


def slept_ms(g2d: Int) -> Float64:
    """How long the main thread has slept waiting for gpu2d's GPU frames so far (0 without the Metal renderer)."""
    if g2d == 0:
        return 0.0
    return Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=g2d)[].metal.slept_ms


def gpu2d_probe() -> String:
    """At start, before the app is made: whether Canvas(…).gpu() canvases can be drawn by gpu2d on Metal ("": yes), told
    to the app through mojoui.gpu2d_backend ("gpu2d-Metal", or "cpu (why)"). MOJOUI_GPU2D=0: never (the CPU path)."""
    if env("MOJOUI_GPU2D") == "0":
        set_backend_name("cpu (MOJOUI_GPU2D=0)")
        return "MOJOUI_GPU2D=0"
    if metal_device_name() == "":
        set_backend_name("cpu (no Metal device)")
        return "no Metal device"
    set_backend_name("gpu2d-Metal")
    return ""


def gpu_check[A: App](host_addr: Int, which: String):
    """gpucheck:K (goal 75 M3): canvas K's current Scene drawn twice, by Metal (read back from an IOSurface) and by
    gpu2d's CPU executor, and compared as M1's bounds say (mean ≤ 1.5 levels, ≤ 0.5 % of pixels with a channel more than
    40 levels off). Prints `GPU2D METAL CHECK: … mean=… far=…% ok|FAIL`."""
    var host = host_at[A](host_addr)
    var node = canvas_node_at(host[], which)
    var k = host[].canvas_at(node) if node >= 0 else -1
    if k < 0:
        print("GPU2D METAL CHECK: no canvas " + which, flush=True)
        return
    var addr = host[].gpu2d()
    if addr == 0:
        print("GPU2D METAL CHECK: no Metal (" + host[].g2d_why + ")", flush=True)
        return
    var g = Pointer[MetalCanvas2D, MutUntrackedOrigin](unsafe_from_address=addr)
    var b = msg[CGRect](host[].canvases[k].view, "bounds")
    var scale = msg[Float64](host[].window, "backingScaleFactor") if host[].window != 0 else 2.0
    var w = Int(b.width * scale + 0.5)
    var h = Int(b.height * scale + 0.5)
    g[].scene.reset(w, h, scale)
    var r = host[].rt.draw_scene(node, g[].scene)
    if not r[0] or w <= 0 or h <= 0:
        print("GPU2D METAL CHECK: canvas " + which + " draws no Scene", flush=True)
        return
    fill_batches(g[].frame, g[].scene, g[].atlas, g[].font)
    var want = List[UInt32](length=w * h, fill=0)
    var surface = Surface(Int(want.unsafe_ptr()), w, h, scale)
    execute_cpu(g[].frame, g[].atlas, surface)
    # the whole frame at once (render), then the path the screen takes (render_scene: layers kept from last frame where
    # they didn't change, the rest built alone): both must match the CPU executor
    var whole = metal_vs_cpu(g, want, w, h, False, node)
    var layered = metal_vs_cpu(g, want, w, h, True, node)
    g[].end_frame()
    var ok = whole[0] <= 1.5 and whole[1] <= 0.5 and layered[0] <= 1.5 and layered[1] <= 0.5
    print("GPU2D METAL CHECK: canvas=" + which + " " + String(w) + "x" + String(h) + " ops=" + String(g[].prev.ops()) + " mean=" + String(round(whole[0], 4))
          + " far=" + String(round(whole[1], 4)) + "% differ=" + String(Int(whole[2])) + " layers_mean=" + String(round(layered[0], 4)) + " layers_far="
          + String(round(layered[1], 4)) + "% gpu_ms=" + String(round(g[].metal.gpu_ms, 3)) + (" ok" if ok else " FAIL"), flush=True)
    host[].canvases[k].drawn = -1  # (drawn again by the next tick: the check's Scene replaced nothing on screen)
    host[].apply(r[1], host_addr)


def metal_vs_cpu(g: Pointer[MetalCanvas2D, MutUntrackedOrigin], want: List[UInt32], w: Int, h: Int, layered: Bool, owner: Int) -> Tuple[Float64, Float64, Float64]:
    """g's current Scene drawn by Metal into a fresh IOSurface (the whole frame, or layer by layer as the screen does),
    read back and compared with `want`: (mean levels off, % of pixels with a channel more than 40 off, pixels that
    differ at all); (999, 100, w·h) when Metal didn't draw it."""
    var io = io_surface(w, h)
    var drew = False
    if io != 0:
        drew = g[].render_scene(owner, io, w, h) if layered else g[].metal.render(g[].frame, io, w, h)
    var got = read_iosurface(io, w, h) if drew else List[UInt32](length=w * h, fill=0)
    if io != 0:
        g[].metal.forget(io)
        cfunc[NoneType]("CFRelease", io)
    if not drew:
        return (999.0, 100.0, Float64(w * h))
    var total = 0
    var far = 0
    var differ = 0
    for i in range(w * h):
        var worst = 0
        for c in range(3):
            var d = abs(Int((want[i] >> UInt32(8 * c)) & 0xFF) - Int((got[i] >> UInt32(8 * c)) & 0xFF))
            total += d
            worst = max(worst, d)
        if worst > 40:
            far += 1
        if worst > 0:
            differ += 1
    return (Float64(total) / Float64(3 * w * h), 100.0 * Float64(far) / Float64(w * h), Float64(differ))


def find_node[A: App](host: AppKitHost[A], kind: Int, label: String, nth: Int, by_hint: Bool = False) -> Int:
    """The nth node of `kind` whose text (or hint) is `label` ("" = any), as the GTK host's test steps find it."""
    var seen = 0
    for i in range(len(host.rt.shown.nodes)):
        ref n = host.rt.shown.nodes[i]
        if n.kind == kind and (label == "" or (n.hint if by_hint else n.text) == label):
            if seen == nth:
                return i
            seen += 1
    if label != "" and nth == 0 and not by_hint:  # (no text matched: the node tagged so, as GTK's steps find a button by its tag)
        for i in range(len(host.rt.shown.nodes)):
            ref n = host.rt.shown.nodes[i]
            if n.kind == kind and n.name == label:
                return i
    return -1


def find_menu_item[A: App](host: AppKitHost[A], under: Int, title: String) -> Int:
    """The ITEM titled `title` anywhere under node `under` (submenus too)."""
    for c in host.rt.shown.nodes[under].children:
        ref n = host.rt.shown.nodes[c]
        if n.kind == ITEM and n.text == title:
            return c
        var deeper = find_menu_item(host, c, title)
        if deeper >= 0:
            return deeper
    return -1


def option_index[A: App](host: AppKitHost[A], i: Int, option: String) -> Int:
    ref opts = host.rt.shown.nodes[i].options
    for j in range(len(opts)):
        if opts[j] == option:
            return j
    return -1


def canvas_node_at[A: App](host: AppKitHost[A], which: String) -> Int:
    """A canvas step's target: the nth canvas ("0", "1"…) or the canvas tagged `which` ("grid"), as GTK's canvas_node."""
    var digits = which != ""
    for c in which.codepoints():
        if c < Codepoint.ord("0") or c > Codepoint.ord("9"):
            digits = False
    var seen = 0
    for i in range(len(host.rt.shown.nodes)):
        if host.rt.shown.nodes[i].kind != CANVAS:
            continue
        if (digits and seen == to_int(which)) or (not digits and host.rt.shown.nodes[i].name == which):
            return i
        seen += 1
    return -1


def run_step[A: App](host_addr: Int, step: String):
    """One MOJOUI_TEST step, in the GTK host's words (tap:Label[@n], type/submit/enter:Hint=text, select:n=Option,
    segment/tab/radio:n=Option, toggle:Label, menu:File>Item, pick:Title=/path) plus resize:WxH (the window's content)."""
    var host = host_at[A](host_addr)
    var vr = split_at(step, ":")
    var verb = vr[0]
    var rest = vr[1]
    var kv = split_at(rest, "=")
    if verb == "tap":
        var t = split_at(rest, "@")
        var i = find_node(host[], BUTTON, t[0], to_int(t[1]))
        if i < 0:
            host[].report.note("TEST: no button " + rest)
            return
        var w = host[].widgets[i] if i < len(host[].widgets) else 0
        if w != 0 and msg[Int8](w, "respondsToSelector:", sel("performClick:")) != 0:
            _ = msg(w, "performClick:", 0)  # AppKit's own click: the button's target and action, as a real click
        else:
            host[].send(i, False, "", 0, host_addr)
    elif verb == "tapnow":  # (the tap before a watch:) the button's message at once, as GTK's step emits "clicked": no
        # performClick: highlight (~110 ms on the M4 before the action fires), which no person's click waits for
        var t = split_at(rest, "@")
        var i = find_node(host[], BUTTON, t[0], to_int(t[1]))
        if i < 0:
            host[].report.note("TEST: no button " + rest)
            return
        host[].send(i, False, "", 0, host_addr)
    elif verb == "act":  # act:name {json}: an action call posted as the host's own ways in post one (goal 101, mojoui.actions), then App.jobs_message
        var nr = split_at(rest, " ")
        var id = post_action(nr[0], nr[1], "Test")
        var jm = host[].rt.app.jobs_message()
        if jm != 0:
            var d = host[].rt.dispatch(Event(jm, String(""), 0))
            host[].apply(d, host_addr)
        var r = action_reply(id)
        print("ACT: " + nr[0] + " -> " + (r.value().wire() if r else String("(answered later)")), flush=True)
    elif verb == "activity":  # activity:<type> <id>: the app delegate continues a user activity as the system does for a Spotlight result (type com.apple.corespotlightitem) or Handoff (goal 101)
        var tr = split_at(rest, " ")
        var act = msg(msg(msg(cls("NSUserActivity"), "alloc"), "initWithActivityType:", ns_string(tr[0])), "autorelease")
        var key = "kCSSearchableItemActivityIdentifier" if tr[0] == "com.apple.corespotlightitem" else "id"
        _ = msg(act, "setUserInfo:", msg(cls("NSDictionary"), "dictionaryWithObject:forKey:", ns_string(tr[1]), ns_string(key)))
        var ok = msg[Int8](host[].target, "application:continueUserActivity:restorationHandler:", msg(cls("NSApplication"), "sharedApplication"), act, 0)
        print("ACTIVITY: " + tr[0] + " " + tr[1] + " -> " + ("handled" if ok != 0 else "not handled"), flush=True)
    elif verb == "service":  # service:<user data>=<text>: the Services menu's call, as the system makes it, with the text on a pasteboard of its own (goal 101)
        var pb = msg(cls("NSPasteboard"), "pasteboardWithUniqueName")
        _ = msg(pb, "clearContents")
        _ = msg(pb, "setString:forType:", ns_string(kv[1]), ns_string("public.utf8-plain-text"))
        _ = msg(host[].target, "omxService:userData:error:", pb, ns_string(kv[0]), 0)
        _ = msg(pb, "releaseGlobally")
        print("SERVICE: sent " + kv[0], flush=True)
    elif verb == "dock":  # dock:<n>: the Dock menu as the system asks for it (applicationDockMenu:), its item n chosen (goal 101)
        var menu = msg(host[].target, "applicationDockMenu:", msg(cls("NSApplication"), "sharedApplication"))
        var n = to_int(rest)
        if menu == 0 or n >= msg(menu, "numberOfItems"):
            print("DOCK: no item " + rest, flush=True)
            return
        var it = msg(menu, "itemAtIndex:", n)
        print("DOCK: " + from_ns(msg(it, "title")) + " of " + String(msg(menu, "numberOfItems")), flush=True)
        _ = msg(msg(cls("NSApplication"), "sharedApplication"), "sendAction:to:from:", msg(it, "action"), msg(it, "target"), it)
    elif verb == "pick":  # a FilePicker returning that file (a native dialog can't be driven)
        var i = find_node(host[], BUTTON, kv[0], 0)
        if i < 0:
            host[].report.note("TEST: no file picker " + kv[0])
            return
        host[].send(i, True, kv[1], 0, host_addr)
    elif verb == "type" or verb == "submit" or verb == "enter":
        var i = find_node(host[], FIELD, kv[0], 0, by_hint=True)
        if i < 0:
            host[].report.note("TEST: no field " + kv[0])
            return
        var w = host[].widgets[i] if i < len(host[].widgets) else 0
        var text = kv[1]
        if verb == "submit" and w != 0:
            text = from_ns(msg(w, "stringValue"))
        if w != 0:
            _ = msg(w, "setStringValue:", ns_string(text))
        if verb == "type" or verb == "enter":
            host[].send(i, False, text, 0, host_addr)
        if verb == "submit" or verb == "enter":
            host[].send(i, True, text, 0, host_addr)
    elif verb == "focus":  # focus:Hint: the keyboard to the field with that placeholder, as a click into it
        var i = find_node(host[], FIELD, rest, 0, by_hint=True)
        if i < 0 or host[].widgets[i] == 0:
            host[].report.note("TEST: no field " + rest)
            return
        on_focus_field(0, 0, host[].widgets[i])
    elif verb == "focused":  # focused: which view has the keyboard: `FOCUSED: node N <kind> <placeholder>` (none: `FOCUSED: none`)
        var r = msg(host[].window, "firstResponder")
        if r != 0 and (msg(r, "isKindOfClass:", cls("NSTextView")) & 0xFF) != 0 and (msg(r, "isFieldEditor") & 0xFF) != 0:
            r = msg(r, "delegate")
        var t = node_tag[A](r) if r != 0 and (msg(r, "isKindOfClass:", cls("NSView")) & 0xFF) != 0 else (host_addr, NO_NODE)
        if t[0] != host_addr or t[1] >= len(host[].rt.shown.nodes):
            print("FOCUSED: none", flush=True)
        else:
            ref fnode = host[].rt.shown.nodes[t[1]]
            print("FOCUSED: node " + String(t[1]) + " " + kind_name(fnode.kind) + " " + fnode.hint, flush=True)
    elif verb == "toggle":
        var i = find_node(host[], TOGGLE, rest, 0)
        if i < 0:
            host[].report.note("TEST: no toggle " + rest)
            return
        var w = host[].widgets[i] if i < len(host[].widgets) else 0
        if w != 0 and msg[Int8](w, "respondsToSelector:", sel("performClick:")) != 0:
            _ = msg(w, "performClick:", 0)
        else:
            host[].send(i, False, "", 0 if host[].rt.shown.nodes[i].value != 0 else 1, host_addr)
    elif verb == "select" or verb == "segment" or verb == "tab" or verb == "radio":
        var kind = DROPDOWN if verb == "select" else (SEGMENTED if verb == "segment" else (TABS if verb == "tab" else RADIO))
        var i = find_node(host[], kind, "", to_int(kv[0]))
        if i < 0:
            host[].report.note("TEST: no " + verb + " " + kv[0])
            return
        var index = option_index(host[], i, kv[1])
        if index < 0:
            host[].report.note("TEST: no option " + kv[1])
            return
        host[].send(i, False, kv[1], index, host_addr)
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
    elif verb == "tags":  # tags: (or tags:PREFIX) every tagged view's box in the window, `TAG: <tag> x,y wxh` in points from the top left (GTK's, UIKit's and the web's step; goal 106 C2)
        host[].print_tags(rest)
    elif verb == "words":  # words:TAG: the words every text inside the first view tagged TAG shows, in order (`WORDS: TAG = a | b`, GTK's step; goal 106 C2: a chat's transcript read back)
        host[].print_words(rest)
    elif verb == "shot":  # shot:/path.png: the window's content as AppKit draws it, now (GTK's step); `SHOT: <path> <w>x<h> px <w>x<h> pt` (tags: are in points)
        var content = msg(host[].window, "contentView")
        _ = msg(content, "layoutSubtreeIfNeeded")
        var wh = host[].report.save_png_at(content, rest, host[].webviews)
        if wh[0] > 0:
            var cb = msg[CGRect](content, "bounds")
            print("SHOT: " + rest + " " + String(wh[0]) + "x" + String(wh[1]) + " px " + pts(cb.width) + "x" + pts(cb.height) + " pt", flush=True)
        else:
            host[].report.note("TEST: can't write " + rest)
    elif verb == "menu":  # menu:File>Save: the bar's File menu's Save item
        var t = split_at(rest, ">")
        var menu = -1
        for k in range(len(host[].rt.shown.nodes)):
            ref n = host[].rt.shown.nodes[k]
            if n.kind == MENU and n.text == t[0]:
                menu = k
        var item = find_menu_item(host[], menu, t[1]) if menu >= 0 else -1
        if item < 0:
            host[].report.note("TEST: no menu item " + rest)
            return
        host[].send(item, False, "", 0, host_addr)
    elif verb == "tapbox":  # tapbox:K=Name: the app's named box (App.bench_step(canvas, "box:Name") → its centre, points), clicked as tapat: (goal 101 review 5)
        var bnode = canvas_node_at(host[], kv[0])
        var bk = host[].canvas_at(bnode) if bnode >= 0 else -1
        if bk < 0:
            host[].report.note("TEST: no canvas " + kv[0])
            return
        bench_settle[A](host_addr, 3_000_000_000)  # (review 7: laid out and drawn at its current version before its boxes are read)
        bnode = canvas_node_at(host[], kv[0])  # (review 8: looked up again: settling may have rebuilt the screen)
        bk = host[].canvas_at(bnode) if bnode >= 0 else -1
        if bk < 0:
            print("TEST: no canvas " + kv[0], flush=True)
            host[].report.note("TEST: no canvas " + kv[0])
            return
        var pt = host[].rt.app.bench_step(host[].rt.shown.nodes[bnode].style, "box:" + kv[1])
        if pt[0] < 0:
            print("TEST: no box " + kv[1], flush=True)  # (stdout, where checks read it, and the report)
            host[].report.note("TEST: no box " + kv[1])
            return
        var bb = msg[CGRect](host[].canvases[bk].view, "bounds")
        if bb.width <= 0 or bb.height <= 0:
            print("TEST: canvas " + kv[0] + " has no size yet", flush=True)
            host[].report.note("TEST: canvas " + kv[0] + " has no size yet")
            return
        run_step[A](host_addr, "tapat:" + kv[0] + "=" + String(Int(pt[0] / bb.width * 1000.0 + 0.5)) + "," + String(Int(pt[1] / bb.height * 1000.0 + 0.5)))
    elif verb == "tapat" or verb == "dragat" or verb == "drag":  # a canvas's click or drag, in GTK's words (K: the nth canvas, or its tag)
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            host[].report.note("TEST: no canvas " + kv[0])
            return
        var b = msg[CGRect](host[].canvases[k].view, "bounds")
        var nums = List[Float64]()
        var left = kv[1]
        while left != "":
            var cut = split_at(left, ",")
            nums.append(Float64(to_int(cut[0])))
            left = cut[1]
        if verb == "tapat" and len(nums) >= 2:  # tapat:K=x,y thousandths: press, then the click (GTK: drag-begin, released)
            var x = nums[0] / 1000.0 * b.width
            var y = nums[1] / 1000.0 * b.height
            host[].canvases[k].moved = False
            if host[].rt.shown.nodes[node].text == "hover":
                host[].canvas_send(node, HOVER, x, y, 0, 0, 1, host_addr)  # (the pointer got there first, as GTK's tapat: hover states)
            host[].canvas_send(node, PRESS, x, y, 0, 0, 1, host_addr)
            host[].canvas_send(node, TAP, x, y, 0, 0, 1, host_addr)
        elif len(nums) >= 2:  # drag:K=dx,dy from (10, 10); dragat:K=fx,fy,dx,dy from (fx, fy) thousandths: press, two moves (GTK's)
            var sx = 10.0
            var sy = 10.0
            var at = 0
            if verb == "dragat" and len(nums) >= 4:
                sx, sy, at = nums[0] / 1000.0 * b.width, nums[1] / 1000.0 * b.height, 2
            var dx = nums[at]
            var dy = nums[at + 1]
            host[].canvas_send(node, PRESS, sx, sy, 0, 0, 1, host_addr)
            host[].canvases[k].moved = True
            host[].canvas_send(node, PAN, sx + dx / 2, sy + dy / 2, dx / 2, dy / 2, 1, host_addr)
            host[].canvas_send(node, PAN, sx + dx, sy + dy, dx / 2, dy / 2, 1, host_addr)
    elif verb == "mousedrag":  # mousedrag:K=fx,fy,dx,dy[,1]: a real press, two drags and a release (NSEvents through the window's
        # sendEvent:, as the mouse's); with ,1 the drags and the release also go straight to the view the press went to, as a
        # late delivery to a view the press's turn took out (macOS 27's window drops them itself; the probe of D-10751)
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            host[].report.note("TEST: no canvas " + kv[0])
            return
        var view = host[].canvases[k].view
        var b = msg[CGRect](view, "bounds")
        var nums = List[Float64]()
        var left = kv[1]
        while left != "":
            var cut = split_at(left, ",")
            nums.append(Float64(to_int(cut[0])))
            left = cut[1]
        if len(nums) < 4:
            host[].report.note("TEST: mousedrag:K=fx,fy,dx,dy")
            return
        var at = msg[CGPoint](view, "convertPoint:toView:", nums[0] / 1000.0 * b.width, nums[1] / 1000.0 * b.height, 0)  # (in the window)
        var number = msg(host[].window, "windowNumber")
        var kinds: List[Int] = [1, 6, 6, 2]  # NSEventTypeLeftMouseDown, LeftMouseDragged ×2, LeftMouseUp
        var steps: List[Float64] = [0.0, 0.5, 1.0, 1.0]
        var late = len(nums) >= 5 and nums[4] == 1
        _ = msg(view, "retain")  # (the press may take it out of the window)
        for q in range(4):
            var e = msg(cls("NSEvent"), "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
                        kinds[q], at.x + nums[2] * steps[q], at.y - nums[3] * steps[q], 0, Float64(Int(now_ns())) / 1e9, number, 0, q, 1, Float32(1.0 if q < 3 else 0.0))
            _ = msg(host[].window, "sendEvent:", e)
            if late and q > 0 and msg(view, "window") == 0:
                _ = msg(view, "mouseDragged:" if kinds[q] == 6 else "mouseUp:", e)
        _ = msg(view, "release")
    elif verb == "webjs" or verb == "webkill" or verb == "webtype" or verb == "webclick":
        # webjs:<tag>#<id>=<expression>: its value (awaited) in that widget's page, in the log as JS: <json>;
        # webkill:<tag>#<id>: ends its web process, as a crash would; webtype:<tag>#<id>=<text>: a click into the view,
        # then real key events; webclick:<tag>#<id>=<CSS selector>: a real click on that element (the next step waits)
        var key = split_at(kv[0], "#")
        var mw = mac_at(host[].webviews)
        var k = mw[].core.slot_of(key[0], to_int(key[1])) if mw[].core.state == 1 else -1
        if k < 0:
            host[].report.note("TEST: no web view " + kv[0])
            if verb == "webjs":
                host[].report.note('JS: "no web view"')
            return
        if verb == "webjs":
            host[].probe_pending = True
            webview_probe(host[].webviews, k, kv[1])
        elif verb == "webkill":
            webview_kill(host[].webviews, k)
        elif verb == "webtype":
            webview_type(host[].webviews, k, kv[1])
        else:
            webview_click(host[].webviews, k, kv[1])
    elif verb == "scheme":  # scheme:dark / scheme:light: the app's appearance switches, as the system's would (GTK's word)
        var app = msg(cls("NSApplication"), "sharedApplication")
        _ = msg(app, "setAppearance:", msg(cls("NSAppearance"), "appearanceNamed:", ns_string("NSAppearanceNameDarkAqua" if rest == "dark" else "NSAppearanceNameAqua")))
        host[].follow_appearance(host_addr, 1 if rest == "dark" else 0)
    elif verb == "set":  # set:<tag>#<id>.<field>=<JSON>: what an agent's set does (Runtime.set_widget → "mojoui.set" to the page)
        var key = split_at(kv[0], "#")
        var at = split_at(key[1], ".")
        if not host[].rt.set_widget(key[0], to_int(at[0]), at[1], kv[1]):
            host[].report.note("TEST: no widget " + kv[0] + " on the screen, or a value that isn't JSON")
        host[].send_commands(host_addr)
    elif (verb == "resize" and "=" in rest) or verb == "dragcard":
        # resize:<card>=dx,dy: a tiled card's corner dragged that far; dragcard:<a>=<b>: a's header dragged until its
        # middle is over b's middle; the app hears what tiled_pan sends when such a drag ends (GTK's words for both)
        var board = -1
        var index = -1
        var other = -1
        for b in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[b].kind == BOARD:
                for k in range(len(host[].rt.shown.nodes[b].children)):
                    var c = host[].rt.shown.nodes[b].children[k]
                    if host[].rt.shown.nodes[c].name == kv[0]:
                        board = b
                        index = k
                    elif host[].rt.shown.nodes[c].name == kv[1]:
                        other = c
        if board < 0:
            host[].report.note("TEST: no card " + kv[0])
            return
        var dx = 0.0
        var dy = 0.0
        if verb == "dragcard":
            if other < 0:
                host[].report.note("TEST: no card " + kv[1])
                return
            ref a = host[].rt.shown.nodes[host[].rt.shown.nodes[board].children[index]]
            ref t = host[].rt.shown.nodes[other]
            dx = Float64((t.x + t.w // 2) - (a.x + a.w // 2))
            dy = Float64((t.y + t.h // 2) - (a.y + a.h // 2))
        else:
            var xy = split_at(kv[1], ",")
            dx = Float64(to_int(xy[0]))
            dy = Float64(to_int(xy[1]))
        end_tiled_drag[A](host_addr, board, index, verb == "resize", dx, dy)  # (what tiled_pan does when a drag ends)
    elif verb == "key" or verb == "typekeys":  # key:K=shift+ctrl+alt+Name, typekeys:K=text (⏎ Enter, ⎋ Escape): canvas K's KEY gestures (GTK's words)
        var node = canvas_node_at(host[], kv[0])
        if node < 0:
            print("TEST: no canvas", kv[0], flush=True)
            return
        if host[].rt.shown.nodes[node].size != 1:
            print("TEST: canvas " + kv[0] + " doesn't take keys", flush=True)
            return
        var presses = List[String]()
        var mods = 0
        if verb == "typekeys":
            for ch in kv[1].codepoint_slices():
                var c = String(ch)
                presses.append("Enter" if c == "⏎" else ("Escape" if c == "⎋" else c))
        else:
            var name = kv[1]
            while True:  # (GTK's step bits shift, ctrl, alt → the app's SHIFT 1, CTRL 2, ALT 4, as keyDown: sends them)
                if name.startswith("shift+"):
                    mods |= 1
                    var cut = String(name[byte=6:])
                    name = cut
                elif name.startswith("ctrl+"):
                    mods |= 2
                    var cut = String(name[byte=5:])
                    name = cut
                elif name.startswith("alt+"):
                    mods |= 4
                    var cut = String(name[byte=4:])
                    name = cut
                else:
                    break
            presses.append(web_key(name))
        for p in presses:
            canvas_key_step[A](host_addr, kv[0], p, mods)
    elif verb == "realkey" or verb == "realkeys":  # realkey:K=name / realkeys:K=text: as the system's keyboard does
        if verb == "realkey":
            real_key_step[A](host_addr, kv[0], kv[1])
        else:
            for ch in kv[1].codepoint_slices():
                real_key_step[A](host_addr, kv[0], String(ch))
    elif verb == "clipboardimage":  # clipboardimage:/path.png: the paste board holds that picture (as a screenshot's copy would; goal 82)
        var board = paste_board()
        var data = msg(cls("NSData"), "dataWithContentsOfFile:", ns_string(rest))
        _ = msg(board, "clearContents")
        if data != 0:
            _ = msg(board, "setData:forType:", data, ns_string("public.png"))
        else:
            host[].report.note("TEST: clipboardimage can't read " + rest)
    elif verb == "dropfile":  # dropfile:Tag=/path[,/path…]: those files dragged from Finder onto the DropTarget tagged Tag, through its MojoDrop's own
        # draggingEntered: and performDragOperation: (a stand-in dragging info whose pasteboard holds the file URLs; D-8908, GTK's word)
        var kv = split_at(rest, "=")
        var i = -1
        for k in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[k].kind == DROP and host[].rt.shown.nodes[k].name == kv[0]:
                i = k
        var view = host[].widgets[i] if 0 <= i < len(host[].widgets) else 0
        var types = msg(view, "registeredDraggedTypes") if view != 0 else 0
        if types == 0 or (msg(types, "containsObject:", ns_string("public.file-url")) & 0xFF) == 0:
            print("TEST: no file drop target", kv[0], flush=True)
            return
        var urls = msg(cls("NSMutableArray"), "array")
        for p in kv[1].split(","):
            _ = msg(urls, "addObject:", msg(cls("NSURL"), "fileURLWithPath:", ns_string(String(p))))
        var board = msg(cls("NSPasteboard"), "pasteboardWithName:", ns_string("mojoui.drop"))
        _ = msg(board, "clearContents")
        _ = msg(board, "writeObjects:", urls)
        var fake = new("MojoFakeDrag")
        var op = msg(view, "draggingEntered:", fake)
        var done = msg(view, "performDragOperation:", fake) & 0xFF
        print("DROPSTEP: " + kv[0] + " operation " + String(op) + " performed " + String(done), flush=True)
    elif verb == "answer":  # answer:<text>: the last system ask answered as its panel would (goal 82)
        if rest != "":
            host[].ask_answer(host[].ask_msg, rest, host_addr)
    elif verb == "clipboard":  # clipboard:text: the paste board holds text (as another app's copy would; in test mode the private one)
        var board = paste_board()
        _ = msg(board, "clearContents")
        _ = msg(board, "setString:forType:", ns_string(rest), ns_string("public.utf8-plain-text"))
    elif verb == "imemarked" or verb == "imefirstrect" or verb == "imeinsert":  # (D-7979) the real NSTextInputClient methods on the real view, as an input method calls them
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        var f = shim_sym("mojoui_ime_drive")
        if k < 0 or f == 0:
            host[].report.note("TEST: no canvas " + kv[0] + " or no input-method shim")
            return
        var drive = Pointer(to=f).unsafe_bitcast[def(Int, Int, Int, Int) thin abi("C")]()[]
        var text = kv[1]
        var out = List[Float64](length=8, fill=0)
        var kind = 0 if verb == "imemarked" else (1 if verb == "imefirstrect" else 2)
        drive(host[].canvases[k].view, kind, Int(text.as_c_string_span().ptr()), Int(out.unsafe_ptr()))
        if kind == 1:
            print("IME: firstRect=" + String(out[0]) + "," + String(out[1]) + "," + String(out[2]) + "," + String(out[3]) + " markedRange=" + String(Int(out[4])) + ","
                  + String(Int(out[5])) + " selectedRange=" + String(Int(out[6])) + " hasMarkedText=" + String(Int(out[7])), flush=True)
        _ = len(out)
        _ = text.byte_length()
    elif verb == "render":  # render:K=path: canvas K painted by the app's draw() (the CPU painter, at the window's backing scale) into a PNG, as GTK's
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            host[].report.note("TEST: no canvas " + kv[0])
            return
        var b = msg[CGRect](host[].canvases[k].view, "bounds")
        var scale = msg[Float64](host[].window, "backingScaleFactor") if host[].window != 0 else 2.0
        if env("MOJOUI_RENDER_SCALE") != "":  # (offscreen at a scale of its own, whatever the screen's: the app at 2× on a 1× screen)
            try:
                scale = Float64(env("MOJOUI_RENDER_SCALE"))
            except:
                pass
        var wpx = Int(b.width * scale + 0.5)
        var hpx = Int(b.height * scale + 0.5)
        var px = List[UInt32](length=wpx * hpx, fill=0)
        var surface = Surface(Int(px.unsafe_ptr()), wpx, hpx, scale)
        surface.still = True
        var d = host[].rt.draw(node, surface)
        host[].apply(d, host_addr)
        var png = encode_png(px, wpx, hpx)
        try:
            with open(kv[1], "w") as f:
                f.write_bytes(Span(png))
            print("RENDER: " + kv[0] + " " + String(wpx) + "x" + String(hpx) + " " + kv[1], flush=True)
        except:
            host[].report.note("TEST: can't write " + kv[1])
    elif verb == "stroke":  # stroke:K=x,y,p;x,y,p;…: a pen's press, moves and release (canvas points), each carrying its pressure
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            print("TEST: no canvas", kv[0], flush=True)
            return
        var pts = List[Tuple[Float64, Float64, Float64]]()
        for part in kv[1].split(";"):
            var a = split_at(String(part), ",")
            var b = split_at(a[1], ",")
            pts.append((to_float(a[0]), to_float(b[0]), to_float(b[1])))
        if len(pts) == 0 or kv[1] == "":
            print("TEST: an empty stroke", flush=True)
            return
        host[].canvases[k].moved = False
        host[].canvas_send(node, PRESS, pts[0][0], pts[0][1], 0, 0, 1, host_addr, pts[0][2])
        for j in range(1, len(pts)):
            node = canvas_node_at(host[], kv[0])  # (a rebuild may have renumbered the screen)
            k = host[].canvas_at(node) if node >= 0 else -1
            if k < 0:
                return
            host[].canvases[k].moved = True
            host[].canvas_send(node, PAN, pts[j][0], pts[j][1], pts[j][0] - pts[j - 1][0], pts[j][1] - pts[j - 1][1], 1, host_addr, pts[j][2])
        var last = pts[len(pts) - 1]
        node = canvas_node_at(host[], kv[0])
        if node >= 0:
            host[].canvas_send(node, RELEASE, last[0], last[1], 0, 0, 1, host_addr, last[2])
    elif verb == "zoom" or verb == "wheel":  # zoom:K=f: ZOOM by f around the middle; wheel:K=dx,dy notches: WHEEL (a canvas whose scroll pans) or ZOOM (GTK's)
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0:
            print("TEST: no canvas", kv[0], flush=True)
            return
        var b = msg[CGRect](host[].canvases[k].view, "bounds")
        if verb == "zoom":
            host[].canvas_send(node, ZOOM, b.width / 2, b.height / 2, 0, 0, to_float(kv[1]), host_addr)
        else:
            var d = split_at(kv[1], ",")
            var dx = to_float(d[0])
            var dy = to_float(d[1])
            if host[].rt.shown.nodes[node].spacing == 1:  # (a notch = 40 points; dx, dy = how far the content moves)
                host[].canvas_send(node, WHEEL, b.width / 2, b.height / 2, -dx * 40.0, -dy * 40.0, 1, host_addr)
            else:
                host[].canvas_send(node, ZOOM, b.width / 2, b.height / 2, 0, 0, 2.0 ** (-dy / 4.0), host_addr)
    elif verb == "firstscreen":  # firstscreen: the process's age when its first canvas picture was drawn and shown (as GTK's, D-7988)
        print("FIRSTSCREEN: " + String(round(host[].first_draw_age_ms, 1)), flush=True)
    elif verb == "noteswitch":  # noteswitch:N: App.bench_step("bench:switch") N times, each to its drawn frame
        host_at[A](host_addr)[].report.measure(True)
        app_step_bench[A](host_addr, "NOTESWITCH", "switch", max(to_int(rest), 1))
        host_at[A](host_addr)[].report.measure(False)
    elif verb == "omnibar":  # omnibar:N: App.bench_step("bench:omnibar") N times, each to its drawn frame
        host_at[A](host_addr)[].report.measure(True)
        app_step_bench[A](host_addr, "OMNIBAR", "omnibar", max(to_int(rest), 1))
        host_at[A](host_addr)[].report.measure(False)
    elif verb == "openall":  # openall: App.bench_step("bench:openall") (a note of each kind in turn), to the frame
        host_at[A](host_addr)[].report.measure(True)
        app_step_bench[A](host_addr, "OPENALL", "openall", 3)
        host_at[A](host_addr)[].report.measure(False)
    elif verb == "rss":  # rss: this process's resident memory (MB), as the kernel reports it (proc_pidinfo)
        print("RSS: " + String(round(rss_mb(), 1)), flush=True)
    elif verb == "appbench":  # appbench:K=<name>: the app readies a bench step on canvas K (App.bench_step "bench:<name>"), untimed, as GTK's (D-7984)
        var node = canvas_node_at(host[], kv[0])
        if node < 0:
            host[].report.note("TEST: no canvas " + kv[0])
            return
        _ = host[].rt.app.bench_step(host[].rt.shown.nodes[node].style, "bench:" + kv[1])
        var d = host[].rt.refresh()
        host[].apply(d, host_addr)
        bench_settle[A](host_addr, 500_000_000)
        print("APPBENCH: " + kv[1], flush=True)
    elif verb == "framebench":  # framebench:K=pan|zoom|draw|finish|type|grow,N: N gestures on canvas K, one frame each; percentiles of a frame's work
        host_at[A](host_addr)[].report.measure(True)
        frame_bench[A](host_addr, rest)
        host_at[A](host_addr)[].report.measure(False)
    elif verb == "gpushot":  # gpushot:K=path: the picture canvas K shows now (its layer's IOSurface, every frame in flight done), as a PNG (D-7993)
        var node = canvas_node_at(host[], kv[0])
        var k = host[].canvas_at(node) if node >= 0 else -1
        if k < 0 or host[].canvases[k].layer == 0:
            host[].report.note("TEST: no GPU picture on " + kv[0])
            return
        host[].finish_gpu2d(0)
        var io = msg(host[].canvases[k].layer, "contents")
        var w = host[].canvases[k].sw
        var h = host[].canvases[k].sh
        if io == 0 or w <= 0 or h <= 0:
            host[].report.note("TEST: no GPU picture on " + kv[0])
            return
        var px = read_iosurface(io, w, h)
        var png = encode_png(px, w, h)
        try:
            with open(kv[1], "w") as f:
                f.write_bytes(Span(png))
            print("GPUSHOT: " + kv[0] + " " + String(w) + "x" + String(h) + " " + kv[1], flush=True)
        except:
            host[].report.note("TEST: couldn't write " + kv[1])
    elif verb == "gpucheck":  # gpucheck:K: canvas K's Scene drawn by Metal and by gpu2d's CPU executor, compared (goal 75 M3)
        gpu_check[A](host_addr, rest)
    elif verb == "quit":  # quit: the run ends after this step (GTK's word; the app's closing() runs on terminate)
        host[].step_at = len(host[].steps)
    elif verb == "resize" or verb == "window":  # resize:900x700 (window:WxH, GTK's word): the window's content size, as a drag of its edge ends
        var wh = split_at(rest, "x")
        host[].asked_w = to_int(wh[0])
        host[].asked_h = to_int(wh[1])
        _ = msg(host[].window, "setContentSize:", Float64(to_int(wh[0])), Float64(to_int(wh[1])))
    elif verb == "watch":  # watch:First|Last=N (GTK's step, goal 48's benchmark; goal 106 C6 on the Mac): run the run loop
        # until a button or text Last exists (N ms at most), timing each turn as GTK's does; prints the same line:
        # WATCH: first=<ms until a text First showed> last=<ms> stalls=<run-loop turns over 16.7 ms> worst=<ms> turns=<n> peak_mb=<peak RSS>
        # (a turn: pump_run_loop(0.001), which fires due timers (the runtime's effects: HTTP replies) and AppKit's display
        # observers, waiting at most 1 ms when idle: GTK's pump(), one non-blocking iteration, sleeps 1 ms when idle)
        var names = split_at(kv[0], "|")
        host[].report.measure(True)  # (a measured step: no report picture or log write inside it, as framebench's)
        var start = Int(now_ns())
        # (the clock starts when the step before it began, the tap on Send (run as tapnow:, in this same run-loop turn);
        # lead= is the tap's own time. GTK's starts after its tap and settle(); the web runners', at the click)
        var nb = len(host[].step_began)
        var t0 = host[].step_began[nb - 2] if nb >= 2 else start
        var until = start + to_int(kv[1]) * 1_000_000
        var first = -1
        var last = -1
        var stalls = 0
        var worst = 0
        var turns = 0
        var profile = env("MOJOUI_PROFILE") == "1"
        var total = List[Int](length=PROF_N + 1, fill=0)  # (the phases summed over every turn; [PROF_N]: AppKit's own, the rest)
        while Int(now_ns()) < until:
            for k in range(PROF_N):
                host[].prof[k] = 0
            var a = Int(now_ns())
            pump_run_loop(0.001)
            var d = Int(now_ns()) - a
            turns += 1
            var ours = host[].prof[PROF_POLL] + host[].prof[PROF_SHOW] + host[].prof[PROF_PATCH]
            for k in range(PROF_N):
                total[k] += host[].prof[k]
            total[PROF_N] += max(d - ours, 0)
            if profile and d > 16_700_000:  # (a slow turn: where its time went, ms; other = AppKit's layout, display, timers)
                ref f = host[].prof
                print("PROF: turn=" + String(Float64(d // 1000) / 1000.0) + " poll=" + String(Float64(f[PROF_POLL] // 1000) / 1000.0)
                      + " show=" + String(Float64(f[PROF_SHOW] // 1000) / 1000.0) + " build=" + String(Float64(f[PROF_BUILD] // 1000) / 1000.0)
                      + " fit=" + String(Float64(f[PROF_FIT] // 1000) / 1000.0) + " patch=" + String(Float64(f[PROF_PATCH] // 1000) / 1000.0)
                      + " rebuilds=" + String(f[PROF_REBUILDS]) + " partials=" + String(f[PROF_PARTIALS]) + " patches=" + String(f[PROF_PATCHES])
                      + " other=" + String(Float64(max(d - ours, 0) // 1000) / 1000.0), flush=True)
            if d > 16_700_000:
                stalls += 1
            worst = max(worst, d)
            if first < 0 and find_node(host[], TEXT, names[0], 0) >= 0:
                first = (Int(now_ns()) - t0) // 1000
            if find_node(host[], TEXT, names[1], 0) >= 0 or find_node(host[], BUTTON, names[1], 0) >= 0:
                last = (Int(now_ns()) - t0) // 1000
                break
        var ru = List[Int](length=18, fill=0)  # (macOS's struct rusage: two timevals, then longs; ru_maxrss in bytes)
        _ = external_call["getrusage", c_int](c_int(0), Int(ru.unsafe_ptr()))  # RUSAGE_SELF
        var peak = ru[4] // (1024 * 1024)  # (MiB, as GTK's VmHWM kB // 1024)
        host[].report.measure(False)
        print("WATCH: first=" + String(Float64(first) / 1000.0) + " last=" + String(Float64(last) / 1000.0) + " stalls=" + String(stalls)
              + " worst=" + String(Float64(worst // 1000) / 1000.0) + " turns=" + String(turns) + " peak_mb=" + String(peak)
              + " lead=" + String(Float64((start - t0) // 1000) / 1000.0), flush=True)
        if profile:
            print("PROFTOTAL: poll=" + String(total[PROF_POLL] // 1_000_000) + " show=" + String(total[PROF_SHOW] // 1_000_000) + " build="
                  + String(total[PROF_BUILD] // 1_000_000) + " fit=" + String(total[PROF_FIT] // 1_000_000) + " patch=" + String(total[PROF_PATCH] // 1_000_000)
                  + " rebuilds=" + String(total[PROF_REBUILDS]) + " partials=" + String(total[PROF_PARTIALS]) + " patches=" + String(total[PROF_PATCHES]) + " other=" + String(total[PROF_N] // 1_000_000)
                  + " (ms)", flush=True)
    elif verb != "wait" and verb != "pause" and verb != "waitfor":  # (pause:ms as GTK's and the web's; wait:ms the Mac's older word)
        host[].report.note("TEST: unknown step " + step)


def on_test_step[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """The next MOJOUI_TEST step, then a picture once the screen settles; after the last, quit."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    # (web views: the first step waits for every page to load and its widget to mount, as GTK's runs do (20 s at
    # most); a web step's probe, click or crash finishes before the next (15 s at most))
    var waits = (host[].step_at == 0 and not webviews_ready(host[].webviews)) or webview_busy(host[].webviews)
    if waits:
        if host[].step_wait_from == 0:
            host[].step_wait_from = Int(now_ns())
        if Int(now_ns()) - host[].step_wait_from < (20_000_000_000 if host[].step_at == 0 else 15_000_000_000):
            _ = msg(host[].target, "performSelector:withObject:afterDelay:", sel("testStep:"), ns_number(addr), Float64(0.05))
            return
        host[].report.note("TEST: the web views didn't settle in time")
    host[].step_wait_from = 0
    mac_at(host[].webviews)[].busy = False
    if host[].probe_pending:
        host[].probe_pending = False
        var mw = mac_at(host[].webviews)
        host[].report.note("JS: " + (mw[].core.probe_result if mw[].core.probe_done else String('"timed out"')))
    if host[].wait_title != "":  # waitfor:Title=N: until a button titled Title (or a text saying it) is on the screen, N ms at most (GTK's step)
        var found = find_node(host[], BUTTON, host[].wait_title, 0) >= 0 or find_node(host[], TEXT, host[].wait_title, 0) >= 0
        if not found and Int(now_ns()) < host[].wait_until:
            _ = msg(host[].target, "performSelector:withObject:afterDelay:", sel("testStep:"), ns_number(addr), Float64(0.1))
            return
        host[].report.note(("WAITED: " if found else "TEST: no button ") + host[].wait_title)
        host[].wait_title = ""
    if host[].step_at >= len(host[].steps):
        host[].report.note("TEST: done, " + String(len(host[].steps)) + " steps")
        if host[].sheet != 0:  # (an open sheet refuses terminate: the Settings run hung until the runner killed it, 2026-10-24)
            _ = msg(host[].window, "endSheet:", host[].sheet)
            _ = msg(host[].sheet, "orderOut:", 0)
            host[].sheet = 0
        if host[].popover != 0:
            _ = msg(host[].popover, "close")
            host[].popover = 0
        _ = msg(msg(cls("NSApplication"), "sharedApplication"), "terminate:", 0)
        return
    var step = host[].steps[host[].step_at]
    host[].step_at += 1
    host[].report.note("step " + String(host[].step_at) + ": " + step)
    if step.startswith("waitfor:"):
        var kw = split_at(split_at(step, ":")[1], "=")
        host[].wait_title = kw[0]
        host[].wait_until = Int(now_ns()) + to_int(kw[1]) * 1_000_000
        _ = msg(host[].target, "performSelector:withObject:afterDelay:", sel("testStep:"), ns_number(addr), Float64(0.1))
        return
    host[].step_began.append(Int(now_ns()))
    var then_watch = host[].step_at < len(host[].steps) and host[].steps[host[].step_at].startswith("watch:")
    if then_watch and step.startswith("tap:"):
        run_step[A](addr, "tapnow:" + split_at(step, ":")[1])
    else:
        run_step[A](addr, step)
    if then_watch:  # (GTK runs the two back to back: the watch begins in this same turn, so no turn after the tap goes untimed)
        var w = host[].steps[host[].step_at]
        host[].step_at += 1
        host[].report.note("step " + String(host[].step_at) + ": " + w)
        host[].step_began.append(Int(now_ns()))
        run_step[A](addr, w)
    host[].report.cause = "step-" + String(host[].step_at)
    host[].queue_snapshot(addr)
    var wait = 1.5
    if step.startswith("wait:") or step.startswith("pause:"):
        wait = Float64(to_int(split_at(step, ":")[1])) / 1000.0
    _ = msg(host[].target, "performSelector:withObject:afterDelay:", sel("testStep:"), ns_number(addr), wait)


def on_web_inbox[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """The pages' events and replies, on a run-loop turn of their own (never inside WebKit's callback)."""
    var addr = msg(number, "longLongValue")
    host_at[A](addr)[].webview_inbox(addr)


def on_system_appearance[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    """The system switched light/dark: only queued (NSApp's appearance settles a moment later; never rebuild inside a
    notification, docs/lessons.md)."""
    var addr = 0
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):  # (the host's window: its delegate is this target, its identifier the host's address)
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            addr = msg(msg(w, "identifier"), "longLongValue")
    if addr != 0:
        _ = msg(target, "performSelector:withObject:afterDelay:", sel("appearanceLater:"), ns_number(addr), Float64(0.1))


def on_appearance_later[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var addr = msg(number, "longLongValue")
    host_at[A](addr)[].follow_appearance(addr)


def on_jobs_ended[A: App](target: Int, cmd: Int, nothing: Int) abi("C"):
    """mojoui.uijobs: a background job ended (or Swift bridge / Mac action posted): App.jobs_message on this turn."""
    var addr = 0
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):  # (the host's window: its delegate is this target, its identifier the host's address)
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            addr = msg(msg(w, "identifier"), "longLongValue")
    if addr == 0:
        return
    var host = host_at[A](addr)
    var m = host[].rt.app.jobs_message()
    if m != 0:
        var d = host[].rt.dispatch(Event(m, String(""), 0))
        host[].apply(d, addr)


def on_fx_ready[A: App](target: Int, cmd: Int, nothing: Int) abi("C"):
    """Dedicated coalesced HTTP/SSE wake (mojoui.wake.FxWaker): clears pending flag then polls Runtime immediately."""
    fx_clear_pending()
    var addr = 0
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            addr = msg(msg(w, "identifier"), "longLongValue")
    if addr == 0:
        return
    var host = host_at[A](addr)
    if host[].fx_due >= 0:
        _ = msg(cls("NSObject"), "cancelPreviousPerformRequestsWithTarget:selector:object:", host[].target, sel("effectsDue:"), ns_number(addr))
        host[].fx_due = -1
    var polled_at = Int(now_ns())
    var d = host[].rt.poll(now_ns() // 1000)
    host[].prof[PROF_POLL] += Int(now_ns()) - polled_at
    host[].apply(d, addr)


def host_of_target(target: Int) -> Int:
    """The host whose window has this delegate (its identifier is the host's address); 0 when no window is open yet."""
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            return msg(msg(w, "identifier"), "longLongValue")
    return 0


def post_and_wake(target: Int, name: String, args: String, source: String):
    """(goal 101) A call of the app's action from one of the Mac's own ways in, into mojoui.actions' inbox; the app takes it on
    the next run-loop turn's App.jobs_message (never inside the system's callback: lesson of D-47)."""
    var id = post_action(name, args, source)
    print("MAC ACTION: " + source + " " + name + " #" + String(id), flush=True)
    _ = msg(target, "performSelector:withObject:afterDelay:", sel("jobsEnded:"), 0, Float64(0))


def on_dock_menu[A: App](target: Int, cmd: Int, app: Int) abi("C") -> Int:
    """applicationDockMenu:: the app's Dock actions (Action.in_dock) above the system's own items."""
    var addr = host_of_target(target)
    if addr == 0:
        return 0
    var reg = host_at[A](addr)[].rt.app.actions()
    var items = reg.dock_items()
    if len(items) == 0:
        return 0
    var menu = msg(msg(msg(cls("NSMenu"), "alloc"), "initWithTitle:", ns_string("")), "autorelease")
    for i in items:
        var it = msg(msg(cls("NSMenuItem"), "alloc"), "initWithTitle:action:keyEquivalent:", ns_string(reg.list[i].title), sel("dockItem:"), ns_string(""))
        _ = msg(it, "setTarget:", target)
        _ = msg(it, "setTag:", i)
        _ = msg(menu, "addItem:", it)
        _ = msg(it, "release")
    return menu


def on_dock_item[A: App](target: Int, cmd: Int, item: Int) abi("C"):
    var addr = host_of_target(target)
    if addr == 0:
        return
    var reg = host_at[A](addr)[].rt.app.actions()
    var i = msg(item, "tag")
    if i >= 0 and i < len(reg.list) and reg.list[i].dock:
        post_and_wake(target, reg.list[i].name, "{}", "Dock")


def on_service[A: App](target: Int, cmd: Int, pboard: Int, user_data: Int, error: Int) abi("C"):
    """The Services menu's item (NSServices' NSMessage omxService): the selected text to the action NSUserData names, which
    must be the app's selection action (Actions.selection)."""
    var addr = host_of_target(target)
    if addr == 0:
        return
    var reg = host_at[A](addr)[].rt.app.actions()
    var name = from_ns(user_data)
    var text = from_ns(msg(pboard, "stringForType:", ns_string("public.utf8-plain-text")))
    if text == "":
        text = from_ns(msg(pboard, "stringForType:", ns_string("NSStringPboardType")))
    if name == "" or name != reg.selection or String(text.strip()) == "":
        print("MAC ACTION: Services refused '" + name + "' (" + String(text.byte_length()) + " bytes)", flush=True)
        return
    post_and_wake(target, name, reg.selection_args(text), "Services")


def will_continue_activity(target: Int, cmd: Int, app: Int, kind: Int) abi("C") -> Int8:
    return 1  # (YES: the app shows the activity itself, no system progress window)


def on_continue_activity[A: App](target: Int, cmd: Int, app: Int, activity: Int, handler: Int) abi("C") -> Int8:
    """A Spotlight result of the app's (Core Spotlight: the item's identifier) or a Handoff activity (its userInfo "id"):
    the app's opener action (Actions.opener) with that id."""
    var addr = host_of_target(target)
    if addr == 0:
        return 0
    var reg = host_at[A](addr)[].rt.app.actions()
    var kind = from_ns(msg(activity, "activityType"))
    var info = msg(activity, "userInfo")
    var id = String("")
    if info != 0:
        var v = msg(info, "objectForKey:", ns_string("kCSSearchableItemActivityIdentifier"))
        if v == 0:
            v = msg(info, "objectForKey:", ns_string("id"))
        if v != 0:
            id = from_ns(v) if msg[Int8](v, "isKindOfClass:", cls("NSString")) != 0 else from_ns(msg(v, "stringValue"))
    if reg.opener == "" or id == "":
        print("MAC ACTION: activity " + kind + " with no id for the app", flush=True)
        return 0
    post_and_wake(target, reg.opener, reg.open_args(id), "Spotlight" if kind == "com.apple.corespotlightitem" else "Handoff")
    return 1


def on_window_resized[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    var window = msg(notification, "object")
    var addr = msg(msg(window, "identifier"), "longLongValue")
    host_at[A](addr)[].follow_size()  # (now, inside the resize: the holds keep the new size, not the old)
    host_at[A](addr)[].queue_resize(addr)


def on_live_resize_start[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    var addr = msg(msg(msg(notification, "object"), "identifier"), "longLongValue")
    host_at[A](addr)[].live_resizing(True)


def on_live_resize_end[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    var addr = msg(msg(msg(notification, "object"), "identifier"), "longLongValue")
    host_at[A](addr)[].live_resizing(False)


def on_window_resize_later[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var addr = msg(number, "longLongValue")
    host_at[A](addr)[].resized(addr)


def on_close_overlay[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    """A dialog's or toast's ✕: on_close."""
    var t = node_tag[A](sender)
    host_at[A](t[0])[].send(t[1], True, "", 0, t[0])


def on_show_popover[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """Shows the popover built for a node: below its anchor, or at a point in it for a context menu."""
    var tag = msg(number, "longValue")
    var host_addr, node = node_of[A](tag)
    var host = host_at[A](host_addr)
    if host[].popover == 0 or host[].popover_node != node or node >= len(host[].rt.shown.nodes):
        return  # the screen changed before it could be shown
    var n = host[].rt.shown.nodes[node].copy()
    var anchor = host[].anchor_view(n.text)
    var b = msg[CGRect](anchor, "bounds")
    if n.kind == MENU or n.x != 0 or n.y != 0:  # at a point (y from the top, as the app counts)
        var flipped = msg[Int8](anchor, "isFlipped") != 0
        var y = Float64(n.y) if flipped else b.height - Float64(n.y)
        _ = msg(host[].popover, "showRelativeToRect:ofView:preferredEdge:", Float64(n.x), y, Float64(1), Float64(1), anchor, 2)  # NSRectEdgeMaxX
    else:
        _ = msg(host[].popover, "showRelativeToRect:ofView:preferredEdge:", b.x, b.y, b.width, b.height, anchor, 1)  # NSRectEdgeMinY: below


def on_popover_closed[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    """popoverDidClose: a click elsewhere or Escape: on_close (unless the screen already replaced it)."""
    var popover = msg(notification, "object")
    var holder = msg(msg(popover, "contentViewController"), "view")
    try:
        var tag = Int(from_ns(msg(holder, "identifier")))
        var host_addr, node = node_of[A](tag)
        var host = host_at[A](host_addr)
        if host[].popover == popover:
            host[].popover = 0
            host[].popover_node = -1
            if node < len(host[].rt.shown.nodes):
                host[].send(node, True, "", 0, host_addr)
    except:
        return


def on_ask_watch[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """(goal 82, tests) The modal panel a system ask opened, seen (its window's title and class) and closed (abortModal)."""
    var app = msg(cls("NSApplication"), "sharedApplication")
    var w = msg(app, "modalWindow")
    var title = from_ns(msg(w, "title")) if w != 0 else String("")
    var kind = from_ns(cfunc("NSStringFromClass", msg(w, "class"))) if w != 0 else String("none")
    print("WINDOWS: modal " + kind + " '" + title + "'", flush=True)
    _ = msg(app, "abortModal")


def on_system_ask[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """(goal 82) A system ask's turn: its panel, modal, outside update's patching."""
    var host = host_at[A](msg(number, "longValue"))
    host[].run_ask(msg(number, "longValue"))


def on_show_sheet[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var tag = msg(number, "longValue")
    var host_addr, node = node_of[A](tag)
    var host = host_at[A](host_addr)
    if host[].sheet == 0 or host[].sheet_node != node:
        return
    _ = msg(host[].window, "beginSheet:completionHandler:", host[].sheet, 0)


def on_toast_timeout[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var tag = msg(number, "longValue")
    var host_addr, node = node_of[A](tag)
    var host = host_at[A](host_addr)
    if host[].toast != 0 and from_ns(msg(host[].toast, "identifier")) == String(tag) and node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].kind == TOAST:
        host[].send(node, True, "", 0, host_addr)


def on_board_pan[A: App](target: Int, cmd: Int, recognizer: Int) abi("C"):
    """A Board child dragged: the Board's on_move with the child's index and how far (as GTK and the web send it)."""
    var child = msg(recognizer, "view")
    var state = msg(recognizer, "state")
    if tiled_pan[A](child, recognizer, state):
        return
    if state != 2:  # changed
        return
    try:
        var tag = Int(from_ns(msg(child, "identifier")))
        var host_addr, node = node_of[A](tag)
        if out_of_window(child):  # (a card a rebuild removed mid-drag, D-10751)
            node = NO_NODE
        var host = host_at[A](host_addr)
        var parent = msg(child, "superview")
        var moved = msg[CGPoint](recognizer, "translationInView:", parent)
        _ = msg(recognizer, "setTranslation:inView:", Float64(0), Float64(0), parent)
        for b in range(len(host[].rt.shown.nodes)):
            ref board = host[].rt.shown.nodes[b]
            if board.kind != BOARD:
                continue
            for k in range(len(board.children)):
                if board.children[k] == node:
                    var d = host[].rt.gesture(b, PAN, Float64(k), 0, moved.x, moved.y, 1)  # (a flipped content view: y runs down)
                    host[].apply(d, host_addr)
                    return
    except:
        return


def make_grip(w: Int, h: Int, color: UInt32, flipped: Bool) -> Int:
    """A tiled card's resize grip: two short diagonal strokes in its bottom-right 18 pt (mojoui.boardlook's _grip on GTK
    and the web), taking no clicks (the Board's pan does the resizing). `flipped`: the card's y runs down (a boxed
    object's MojoBoardView), else up (its own stack); the grip keeps to the bottom-right corner as the card resizes."""
    var grip = new("NSView")  # (unflipped: its layer's y runs up, as the strokes below are written)
    _ = msg(grip, "setFrame:", Float64(w - 23), Float64(h - 23) if flipped else Float64(5), Float64(18), Float64(18))
    _ = msg(grip, "setAutoresizingMask:", 1 | (8 if flipped else 32))  # NSViewMinXMargin, and the margin above it (MinY flipped, MaxY not)
    _ = msg(grip, "setWantsLayer:", 1)
    var shape = new("CAShapeLayer")
    var path = new("NSBezierPath")
    for line in [(5.0, 1.0, 17.0, 13.0), (12.0, 1.0, 17.0, 6.0)]:  # ("/" strokes near the corner, y up)
        _ = msg(path, "moveToPoint:", line[0], line[1])
        _ = msg(path, "lineToPoint:", line[2], line[3])
    _ = msg(shape, "setPath:", msg(path, "CGPath"))
    _ = msg(shape, "setStrokeColor:", msg(ns_color(color), "CGColor"))
    _ = msg(shape, "setLineWidth:", Float64(2))
    _ = msg(shape, "setLineCap:", ns_string("round"))
    _ = msg(shape, "setFillColor:", 0)
    _ = msg(shape, "setFrame:", Float64(0), Float64(0), Float64(18), Float64(18))
    _ = msg(msg(grip, "layer"), "addSublayer:", shape)
    return grip


def end_tiled_drag[A: App](host_addr: Int, board: Int, index: Int, resized: Bool, dx: Float64, dy: Float64, view: Int = 0):
    """A tiled card's drag ended (tiled_pan's Ended, and the resize:/dragcard: test steps): the app hears ZOOM (resized)
    or PAN (moved) with the whole distance and its tiling decides; then the dragged view goes to the card's place as the
    app now has it, so a drop on nothing or a clamped resize snaps back (GTK's snap-back, D-5411) instead of staying
    where the pointer left it."""
    var host = host_at[A](host_addr)
    var d = host[].rt.gesture(board, ZOOM if resized else PAN, Float64(index), 0, dx, dy, 1)
    host[].apply(d, host_addr)
    if view == 0 or msg(view, "superview") == 0 or out_of_window(view):  # (a card in a stack the rebuild took out, D-10768)
        return
    # (the card's node now, from its view's tag: a partial rebuild renumbers the nodes, and the old board and index
    # could name another view, set to that one's place, D-10755)
    var card = NO_NODE
    var id_text = from_ns(msg(view, "identifier"))
    try:
        card = node_of[A](Int(id_text))[1]
    except:
        return
    if card >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[card].kind == BOARD:
        return
    var on_board = False  # (parents doesn't list a Board's cards)
    for b in range(len(host[].rt.shown.nodes)):
        if host[].rt.shown.nodes[b].kind == BOARD:
            for c in host[].rt.shown.nodes[b].children:
                on_board = on_board or c == card
    if on_board:
        ref n = host[].rt.shown.nodes[card]
        _ = msg(view, "setFrame:", Float64(n.x), Float64(n.y), Float64(n.w), Float64(n.h))


def tiled_pan[A: App](child: Int, recognizer: Int, state: Int) -> Bool:
    """A card on a tiled Board (Board(clips=True)) dragged, as GTK's Board does it: from its corner it resizes, from its
    header it moves; the view follows the pointer and the app hears once, at the end (ZOOM resized, PAN moved), with
    the whole distance, so its tiling decides (a swap, an edge moved). False: not a tiled Board's card."""
    try:
        var tag = Int(from_ns(msg(child, "identifier")))
        var host_addr, node = node_of[A](tag)
        if out_of_window(child):  # (a card a rebuild removed mid-drag, D-10751)
            return False
        var host = host_at[A](host_addr)
        var board = -1
        var index = -1
        for b in range(len(host[].rt.shown.nodes)):
            if host[].rt.shown.nodes[b].kind == BOARD and host[].rt.shown.nodes[b].text.startswith("clips"):
                for k in range(len(host[].rt.shown.nodes[b].children)):
                    if host[].rt.shown.nodes[b].children[k] == node:
                        board = b
                        index = k
        if board < 0:
            return False
        var parent = msg(child, "superview")
        var f = msg[CGRect](child, "frame")
        if state == 1:  # began: where on the card (the Board's content is flipped: y runs down)
            var at = msg[CGPoint](recognizer, "locationInView:", parent)
            var lx = at.x - f.x
            var ly = at.y - f.y
            host[].pan_mode = 2 if (lx > f.width - 24 and ly > f.height - 24) else (1 if ly < 44 else 0)
            host[].pan_frame = f.copy()
            if host[].pan_mode == 0:  # (the card's own content: its controls, a canvas's gestures)
                _ = msg(recognizer, "setEnabled:", 0)  # (cancels it: state is read-only from outside)
                _ = msg(recognizer, "setEnabled:", 1)
            return True
        var moved = msg[CGPoint](recognizer, "translationInView:", parent)
        ref f0 = host[].pan_frame
        if state == 2 and host[].pan_mode == 1:
            _ = msg(child, "setFrameOrigin:", f0.x + moved.x, f0.y + moved.y)
        elif state == 2 and host[].pan_mode == 2:
            _ = msg(child, "setFrameSize:", max(f0.width + moved.x, Float64(60)), max(f0.height + moved.y, Float64(60)))
        elif state == 3 and host[].pan_mode > 0:  # ended: the app's tiling decides where everything goes
            var resized = host[].pan_mode == 2
            host[].pan_mode = 0
            end_tiled_drag[A](host_addr, board, index, resized, moved.x, moved.y, child)
        elif state >= 4:  # cancelled or failed: back where it was
            if host[].pan_mode > 0:
                _ = msg(child, "setFrame:", f0.x, f0.y, f0.width, f0.height)
            host[].pan_mode = 0
        return True
    except:
        return False


def make_toast(text: String, action: String, tag: Int, target: Int, pal: Palette) -> Int:
    """A toast: a dark rounded strip at the bottom with the message, its action (on_action) and ✕ (on_close)."""
    var strip = new("NSStackView")
    _ = msg(strip, "setOrientation:", 0)
    _ = msg(strip, "setSpacing:", Float64(12))
    _ = msg(strip, "setEdgeInsets:", Float64(10), Float64(14), Float64(10), Float64(10))
    _ = msg(strip, "setWantsLayer:", 1)
    _ = msg(msg(strip, "layer"), "setBackgroundColor:", msg(ns_color(pal.ink), "CGColor"))
    _ = msg(msg(strip, "layer"), "setCornerRadius:", Float64(6))
    _ = msg(strip, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
    _ = msg(strip, "setIdentifier:", ns_string(String(tag)))
    var message = msg(cls("NSTextField"), "labelWithString:", ns_string(text))
    _ = msg(message, "setTextColor:", ns_color(pal.card))
    _ = msg(strip, "addArrangedSubview:", message)
    if action != "":
        var b = msg(cls("NSButton"), "buttonWithTitle:target:action:", ns_string(action), target, sel("tap:"))
        _ = msg(b, "setBordered:", 0)
        _ = msg(b, "setContentTintColor:", ns_color(mix(pal.accent, pal.card, 0.55)))
        _ = msg(b, "setTag:", tag)
        _ = msg(strip, "addArrangedSubview:", b)
    var close = msg(cls("NSButton"), "buttonWithImage:target:action:", msg(cls("NSImage"), "imageWithSystemSymbolName:accessibilityDescription:", ns_string("xmark"), ns_string("Close")), target, sel("closeOverlay:"))
    _ = msg(close, "setBordered:", 0)
    _ = msg(close, "setContentTintColor:", ns_color(pal.card))
    _ = msg(close, "setTag:", tag)
    _ = msg(strip, "addArrangedSubview:", close)
    return strip


def register_fonts():
    """The app's own fonts (Contents/Resources/fonts, D-155), registered for this process through CoreText."""
    var bundle = msg(cls("NSBundle"), "mainBundle")
    for name in ["Inter-Regular", "Inter-Medium", "Inter-SemiBold", "JetBrainsMono-Regular", "JetBrainsMono-Bold", "Geist-Variable", "GeistMono-Variable"]:
        var url = msg(bundle, "URLForResource:withExtension:subdirectory:", ns_string(name), ns_string("ttf"), ns_string("fonts"))
        if url != 0:
            _ = cfunc[Int8]("CTFontManagerRegisterFontsForURL", url, 1, 0)  # kCTFontManagerScopeProcess


def on_submit[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    host_at[A](t[0])[].send(t[1], True, from_ns(msg(sender, "stringValue")), 0, t[0])


def on_text_change[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    var field = msg(notification, "object")
    var t = node_tag[A](field)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(field, "stringValue")), 0, t[0])


def on_toggle[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    host_at[A](t[0])[].send(t[1], False, "", msg(sender, "state"), t[0])


def on_select[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    var index = msg(sender, "indexOfSelectedItem")
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "titleOfSelectedItem")), index, t[0])


def on_segment[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    var index = msg(sender, "selectedSegment")
    if index < 0:
        return  # (no segment selected: not a choice)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "labelForSegment:", index)), index, t[0])


def on_segment_pick[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    """A segment of the look's track (segment_track): its index among the track's buttons, as on_segment's."""
    var t = node_tag[A](sender)
    var index = msg(msg(msg(sender, "superview"), "arrangedSubviews"), "indexOfObject:", sender)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "title")), index, t[0])


def on_radio[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    var index = msg(msg(msg(sender, "superview"), "arrangedSubviews"), "indexOfObject:", sender)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "title")), index, t[0])


def on_text_did_change[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    var text = msg(notification, "object")
    try:
        var tag = Int(from_ns(msg(text, "identifier")))
        var host_addr, node = node_of[A](tag)
        if out_of_window(text):  # (a removed editor's last change, D-10751)
            return
        host_at[A](host_addr)[].send(node, False, from_ns(msg(text, "string")), 0, host_addr)
    except:
        return


def on_date[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    host_at[A](t[0])[].send(t[1], False, date_text(msg(sender, "dateValue")), 0, t[0])


def on_show_alert[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """Runs the alert for an Alert node (if it's still on screen) and sends the answer."""
    var tag = msg(number, "longValue")
    var host_addr, node = node_of[A](tag)
    var host = host_at[A](host_addr)
    if node >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[node].kind != ALERT:
        return  # the screen changed before it could be shown
    var n = host[].rt.shown.nodes[node].copy()
    var alert = msg(msg(cls("NSAlert"), "new"), "autorelease")
    _ = msg(alert, "setMessageText:", ns_string(n.text))
    _ = msg(alert, "setInformativeText:", ns_string(n.hint))
    for o in n.options:
        _ = msg(alert, "addButtonWithTitle:", ns_string(o))
    var index = msg(alert, "runModal") - 1000  # NSAlertFirstButtonReturn = 1000
    if 0 <= index < len(n.options):
        host[].send(node, False, n.options[index], index, host_addr)


def on_row_count[A: App](target: Int, cmd: Int, table: Int) abi("C") -> Int:
    # (node_of, not node_tag: NSTableView asks while it's being built, before it's in the window, and a new list would
    # have kept its 0 rows; a removed table isn't drawn, so it doesn't ask, D-10766)
    var t = node_of[A](msg(table, "tag"))
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].kind != LAZYLIST:
        return 0
    return host[].rt.shown.nodes[t[1]].value


def on_row_value[A: App](target: Int, cmd: Int, table: Int, column: Int, row: Int) abi("C") -> Int:
    """NSTableView asks for one row's text only when it scrolls into view."""
    var t = node_of[A](msg(table, "tag"))  # (as on_row_count, D-10766)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].kind != LAZYLIST:
        return 0
    return ns_string(host[].rt.app.row(host[].rt.shown.nodes[t[1]].msg2, row))


def on_row_tap[A: App](target: Int, cmd: Int, table: Int) abi("C"):
    var row = msg(table, "clickedRow")
    if row < 0:
        return
    var t = node_tag[A](table)
    host_at[A](t[0])[].send(t[1], False, "", row, t[0])


def on_slide[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = node_tag[A](sender)
    var value = Int(msg[Float64](sender, "doubleValue") + 0.5)
    host_at[A](t[0])[].send(t[1], False, "", value, t[0])


def quit_when_closed(target: Int, cmd: Int, app: Int) abi("C") -> Int8:
    return 1  # YES to applicationShouldTerminateAfterLastWindowClosed:


def on_will_terminate[A: App](target: Int, cmd: Int, note: Int) abi("C"):
    """The app is quitting (Quit, the last window closed, a log out): App.closing, once, before the process ends."""
    var addr = 0
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):  # (the host's window: its delegate is this target, its identifier the host's address)
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            addr = msg(msg(w, "identifier"), "longLongValue")
    if addr != 0:
        var first = not host_at[A](addr)[].rt.closed
        host_at[A](addr)[].rt.closing()  # (what must not be lost first; its pictures after)
        if first and host_at[A](addr)[].rt.app.draws_after_closing():
            host_at[A](addr)[].keep_views(addr)


def on_window_should_close[A: App](target: Int, cmd: Int, window: Int) abi("C") -> c_int:
    """The close button, Cmd+W: NO when the app would lose something (App.may_close); it says what."""
    var id = msg(window, "identifier")
    if id == 0:
        return 1
    var host = host_at[A](msg(id, "longLongValue"))
    if host[].rt.closed or host[].rt.app.may_close():
        return 1
    var d = host[].rt.refresh()
    host[].apply(d, msg(id, "longLongValue"))
    print("WINDOW: kept open", flush=True)
    return 0


def on_should_terminate[A: App](target: Int, cmd: Int, app: Int) abi("C") -> Int:
    """Quit (Cmd+Q): NSTerminateCancel (0) when the app would lose something (App.may_close), NSTerminateNow (1) else."""
    var wins = msg(msg(cls("NSApplication"), "sharedApplication"), "windows")
    for i in range(msg(wins, "count")):
        var w = msg(wins, "objectAtIndex:", i)
        if msg(w, "delegate") == target and msg(w, "identifier") != 0:
            return 1 if on_window_should_close[A](target, cmd, w) != 0 else 0
    return 1


def on_window_will_close[A: App](target: Int, cmd: Int, notification: Int) abi("C"):
    """The window is closing (its close button, Cmd+W): App.closing, once, while the window still knows its host."""
    var window = msg(notification, "object")
    var id = msg(window, "identifier")
    if id != 0:
        var addr = msg(id, "longLongValue")
        var first = not host_at[A](addr)[].rt.closed
        host_at[A](addr)[].rt.closing()  # (what must not be lost first; its pictures after)
        if first and host_at[A](addr)[].rt.app.draws_after_closing():
            host_at[A](addr)[].keep_views(addr)


def start_log(what: String):
    """MOJOUI_START_LOG=1: how old the process is at each step of its start (wait: a second's pause at main)."""
    if env("MOJOUI_START_LOG") == "1":
        print("START: " + what + " " + one_decimal(process_age_ms()) + " ms", flush=True)
    elif env("MOJOUI_START_LOG") == "wait" and what == "main":  # (time to attach a profiler: `sample <app> 1 1 -wait` comes 70 ms late)
        _ = libc.usleep(1_000_000)


def make_menu(app: Int, title: String):
    var bar = new("NSMenu")
    var app_item = new("NSMenuItem")
    _ = msg(bar, "addItem:", app_item)
    var app_menu = new("NSMenu")
    _ = msg(app_menu, "addItemWithTitle:action:keyEquivalent:", ns_string("Close Window"), sel("performClose:"), ns_string("w"))
    _ = msg(app_menu, "addItemWithTitle:action:keyEquivalent:", ns_string("Quit " + title), sel("terminate:"), ns_string("q"))
    _ = msg(app_item, "setSubmenu:", app_menu)
    # Edit menu: gives text fields their Cut/Copy/Paste/Select All shortcuts.
    var edit_item = new("NSMenuItem")
    _ = msg(bar, "addItem:", edit_item)
    var edit = msg(msg(cls("NSMenu"), "alloc"), "initWithTitle:", ns_string("Edit"))
    _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Cut"), sel("cut:"), ns_string("x"))
    _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Copy"), sel("copy:"), ns_string("c"))
    _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Paste"), sel("paste:"), ns_string("v"))
    _ = msg(edit, "addItemWithTitle:action:keyEquivalent:", ns_string("Select All"), sel("selectAll:"), ns_string("a"))
    _ = msg(edit_item, "setSubmenu:", edit)
    _ = msg(app, "setMainMenu:", bar)


def run[A: App]() -> c_int:
    """Opens the app in a native AppKit window and runs until it's closed."""
    var command = A.command_line(arguments())  # (goal 102: `pnote --mcp`, `pnote do …`: no NSApplication, no window)
    if command >= 0:
        exit_with(command)  # (the entry points drop run's result; a command's exit code is its answer to a script)
        return c_int(command)
    start_log("main")
    _ = pool_push()
    var host = alloc(Layout[AppKitHost[A]].single()).unsafe_leak()  # lives as long as the app
    host.unsafe_write(AppKitHost[A]())
    var addr = Int(host)
    if (addr >> (63 - NODE_BITS)) != 0:
        print("mojoui: can't pack host address into a control tag")
        return 1

    start_log("the app's state")
    var app = msg(cls("NSApplication"), "sharedApplication")
    # a regular app: Dock icon and menu bar; MOJOUI_OFFSCREEN=1 (a check on someone's own Mac): an accessory app whose
    # window is never shown or focused, its pictures still drawn by cacheDisplayInRect: (D-5722)
    var offscreen = env("MOJOUI_OFFSCREEN") == "1"
    _ = msg(app, "setActivationPolicy:", 1 if offscreen else 0)
    var title = host[].rt.app.title()
    make_menu(app, title)  # (replaced by the app's own MenuBar when its screen has one, D-150)

    var c = new_class("MojoTarget", "NSObject")
    add_method(c, "tap:", on_tap[A], "v@:@")
    add_method(c, "paragraphTap:", on_paragraph_tap[A], "v@:@")
    add_method(c, "submit:", on_submit[A], "v@:@")
    add_method(c, "toggle:", on_toggle[A], "v@:@")
    add_method(c, "select:", on_select[A], "v@:@")
    add_method(c, "slide:", on_slide[A], "v@:@")
    add_method(c, "controlTextDidChange:", on_text_change[A], "v@:@")
    add_method(c, "focusField:", on_focus_field, "v@:@")
    add_method(c, "segment:", on_segment[A], "v@:@")
    add_method(c, "segmentPick:", on_segment_pick[A], "v@:@")
    add_method(c, "radio:", on_radio[A], "v@:@")
    add_method(c, "textDidChange:", on_text_did_change[A], "v@:@")
    add_method(c, "date:", on_date[A], "v@:@")
    add_method(c, "showAlert:", on_show_alert[A], "v@:@")
    add_method(c, "menuItem:", on_menu_item[A], "v@:@")
    add_method(c, "closeOverlay:", on_close_overlay[A], "v@:@")
    add_method(c, "debugRecord:", on_debug_record[A], "v@:@")
    add_method(c, "debugSnapshot:", on_debug_snapshot[A], "v@:@")
    add_method(c, "debugOpen:", on_debug_open[A], "v@:@")
    add_method(c, "debugQueued:", on_debug_queued[A], "v@:@")
    add_method(c, "effectsDue:", on_effects_due[A], "v@:@")
    add_method(c, "activityDue:", on_activity_due[A], "v@:@")
    add_method(c, "testStep:", on_test_step[A], "v@:@")
    add_method(c, "webInbox:", on_web_inbox[A], "v@:@")
    add_method(c, "systemAppearance:", on_system_appearance[A], "v@:@")
    add_method(c, "appearanceLater:", on_appearance_later[A], "v@:@")
    add_method(c, "windowDidResize:", on_window_resized[A], "v@:@")
    add_method(c, "windowWillStartLiveResize:", on_live_resize_start[A], "v@:@")
    add_method(c, "windowDidEndLiveResize:", on_live_resize_end[A], "v@:@")
    add_method(c, "windowDidChangeOcclusionState:", on_occlusion[A], "v@:@")
    add_method(c, "jobsEnded:", on_jobs_ended[A], "v@:@")  # (mojoui.uijobs: a background job ended → App.jobs_message)
    add_method(c, "fxReady:", on_fx_ready[A], "v@:@")  # (mojoui.effects: HTTP reply or SSE chunk → Runtime.poll)
    # (goal 101) the Mac's own ways in to the app's actions (App.actions, mojoui.actions' inbox): the Dock menu, the Services
    # menu (Info.plist NSServices: NSMessage omxService, NSUserData the action), a Spotlight result or Handoff (the opener)
    add_method(c, "applicationDockMenu:", on_dock_menu[A], "@@:@")
    add_method(c, "dockItem:", on_dock_item[A], "v@:@")
    add_method(c, "omxService:userData:error:", on_service[A], "v@:@@^@")
    add_method(c, "application:continueUserActivity:restorationHandler:", on_continue_activity[A], "B@:@@@?")
    add_method(c, "application:willContinueUserActivityWithType:", will_continue_activity, "B@:@@")
    add_method(c, "windowResizeLater:", on_window_resize_later[A], "v@:@")
    add_method(c, "showPopover:", on_show_popover[A], "v@:@")
    add_method(c, "popoverDidClose:", on_popover_closed[A], "v@:@")
    add_method(c, "showSheet:", on_show_sheet[A], "v@:@")
    add_method(c, "systemAsk:", on_system_ask[A], "v@:@")
    add_method(c, "askWatch:", on_ask_watch[A], "v@:@")
    add_method(c, "toastTimeout:", on_toast_timeout[A], "v@:@")
    add_method(c, "boardPan:", on_board_pan[A], "v@:@")
    add_protocol(c, "NSPopoverDelegate")
    add_method(c, "rowTap:", on_row_tap[A], "v@:@")
    add_method(c, "numberOfRowsInTableView:", on_row_count[A], "q@:@")
    add_method(c, "tableView:objectValueForTableColumn:row:", on_row_value[A], "@@:@@q")
    add_protocol(c, "NSTableViewDataSource")
    add_method(c, "applicationShouldTerminateAfterLastWindowClosed:", quit_when_closed, "B@:@")
    add_method(c, "applicationWillTerminate:", on_will_terminate[A], "v@:@")  # (App.closing)
    add_method(c, "windowShouldClose:", on_window_should_close[A], "B@:@")  # (App.may_close)
    add_method(c, "applicationShouldTerminate:", on_should_terminate[A], "Q@:@")
    add_method(c, "windowWillClose:", on_window_will_close[A], "v@:@")
    register_class(c)
    var canvas = new_class("MojoCanvas", "NSImageView")
    add_method(canvas, "canvasFrame:", on_canvas_frame[A], "v@:@")
    add_method(canvas, "frameCheck:", on_frame_check[A], "v@:@")
    add_method(canvas, "hiddenCheck:", on_hidden_check[A], "v@:@")
    add_method(canvas, "vsyncSeen:", on_vsync_seen[A], "v@:@")
    add_method(canvas, "canvasResized:", on_canvas_resized[A], "v@:@")
    add_method(canvas, "canvasPan:", on_canvas_pan[A], "v@:@")
    add_method(canvas, "canvasPinch:", on_canvas_pinch[A], "v@:@")
    add_method(canvas, "canvasTap:", on_canvas_tap[A], "v@:@")
    add_method(canvas, "canvasDouble:", on_canvas_double[A], "v@:@")
    add_method(canvas, "canvasSecondary:", on_canvas_secondary[A], "v@:@")
    add_method(canvas, "scrollWheel:", on_canvas_scroll[A], "v@:@")
    add_method(canvas, "acceptsFirstResponder", accepts_first_responder, "B@:")
    add_method(canvas, "acceptsFirstMouse:", accepts_first_mouse, "B@:@")
    add_method(canvas, "mouseDown:", on_canvas_mouse_down[A], "v@:@")
    add_method(canvas, "mouseMoved:", on_canvas_mouse_moved[A], "v@:@")
    add_method(canvas, "mouseDragged:", on_canvas_mouse_dragged[A], "v@:@")
    add_method(canvas, "mouseUp:", on_canvas_mouse_up[A], "v@:@")
    add_method(canvas, "keyDown:", on_canvas_key[A], "v@:@")
    add_method(canvas, "flagsChanged:", on_canvas_flags[A], "v@:@")
    if ime_install[A](canvas):  # (D-7979: bridge/mac_ime.m linked in)
        put_shared(SLOT_MAC_IME, 1)
    register_class(canvas)
    var drop = new_class("MojoDrop", "NSStackView")  # (D-8908: a DropTarget with on_file, files from Finder)
    add_method(drop, "draggingEntered:", on_drag_entered, "Q@:@")
    add_method(drop, "draggingUpdated:", on_drag_entered, "Q@:@")
    add_method(drop, "performDragOperation:", on_drag_perform[A], "c@:@")
    register_class(drop)
    var fake = new_class("MojoFakeDrag", "NSObject")  # (tests: the dropfile: step's dragging info)
    add_method(fake, "draggingPasteboard", fake_drag_board, "@@:")
    register_class(fake)
    var pass_canvas = new_class("MojoPassCanvas", "MojoCanvas")  # .passthrough(): it only shows; presses go to what's under it (GTK's can-target off)
    add_method(pass_canvas, "hitTest:", hit_nothing, "@@:{CGPoint=dd}")
    register_class(pass_canvas)
    var board = new_class("MojoBoardView", "NSView")  # a Board's content: y from the top
    add_method(board, "isFlipped", is_flipped, "B@:")
    register_class(board)
    var label = new_class("MojoLabel", "NSTextField")  # a label whose words can change without a relayout (D-7582)
    add_method(label, "invalidateIntrinsicContentSize", on_label_invalidate, "v@:")
    add_method(label, "invalidateIntrinsicContentSizeForCell:", on_label_invalidate_cell, "v@:@")
    add_method(label, "setNeedsLayout:", on_label_needs_layout, "v@:B")
    register_class(label)
    var clip = new_class("MojoTopClipView", "NSClipView")  # a scroll view's clip: short content at the top
    add_method(clip, "isFlipped", is_flipped, "B@:")
    register_class(clip)
    start_log("classes")
    register_fonts()
    start_log("fonts")
    host[].target = msg(c, "new")
    _ = msg(app, "setDelegate:", host[].target)
    _ = msg(app, "setServicesProvider:", host[].target)  # (goal 101: the Services menu's omxService:userData:error:)

    var size = host[].rt.app.window_size()
    var forced = env("MOJOUI_WINDOW")  # tests, as GTK's: "1440x900" (scripts/side.py puts the hosts side by side at one size)
    if forced != "":
        var wh = split_at(forced, "x")
        size = (to_int(wh[0]), to_int(wh[1]))
    host[].window = msg(
        msg(cls("NSWindow"), "alloc"),
        "initWithContentRect:styleMask:backing:defer:",
        Float64(0), Float64(0), Float64(size[0]), Float64(size[1]),  # rect as 4 floats (arm64)
        1 | 2 | 4 | 8,  # titled, closable, miniaturizable, resizable
        2,  # NSBackingStoreBuffered
        0,  # defer: NO
    )
    _ = msg(host[].window, "setTitle:", ns_string(title))
    _ = msg(host[].window, "setReleasedWhenClosed:", 0)
    _ = msg(host[].window, "setIdentifier:", ns_string(String(addr)))  # (windowDidResize: finds the host by it)
    _ = host[].rt.resize(size[0], size[1])  # the app lays out to its window from the first screen (App.resize)
    host[].follow_appearance(addr)  # (light or dark, before the first screen: App.appearance, D-673)
    _ = msg(msg(cls("NSDistributedNotificationCenter"), "defaultCenter"), "addObserver:selector:name:object:", host[].target,
            sel("systemAppearance:"), ns_string("AppleInterfaceThemeChangedNotification"), 0)
    host[].rt.marks = watch_hangs()
    start_log("the window")
    host[].show(addr)
    start_log("the first screen")
    host[].schedule_effects(addr)  # (what the starting state asked for)
    _ = msg(host[].window, "center")
    place_on_screen(host[].window)
    if offscreen:
        _ = msg(host[].window, "setAlphaValue:", Float64(0))
        _ = msg(host[].window, "setIgnoresMouseEvents:", 1)
        _ = msg(host[].window, "orderBack:", 0)
    else:
        _ = msg(host[].window, "setAcceptsMouseMovedEvents:", 1)  # (the canvas's mouseMoved: → HOVER)
        _ = msg(host[].window, "makeKeyAndOrderFront:", 0)
    start_log("the window is in front")
    if forced != "":  # (a window larger than its screen was shrunk to fit: the runner's screen is 1024 pt wide)
        _ = msg(host[].window, "setContentSize:", Float64(size[0]), Float64(size[1]))
    _ = msg(host[].window, "setDelegate:", host[].target)  # windowDidResize: → App.resize
    host[].follow_size()  # (a window fitted to its screen above, before the delegate listened: the holds take that size)
    # the size it really got: a window larger than its screen is shrunk before the delegate listens (GitHub's
    # 1024 pt screen: the app laid out to 1,432 pt in a 1,410 pt window, cutting the Report's right edge)
    host[].queue_resize(addr)
    if not offscreen:
        _ = msg(app, "activateIgnoringOtherApps:", 1)
    var steps = env("MOJOUI_TEST")
    if host[].rt.app.records() or steps != "":  # the app asks for a report from the start (the Mac check app), or a test run
        host[].start_report()
        host[].report.cause = "launch"
        host[].queue_snapshot(addr)
    if steps != "":  # MOJOUI_TEST="tap:Open the sample;resize:900x700;…": the steps run by themselves, then the app quits
        for part in steps.split(";"):  # (GTK's test_steps: a `stroke:` step keeps its points, x,y,p;x,y,p;… parts with no ":";
            var piece = String(part)  # here only parts that start as a number, so a bare `quit` after a stroke stays a step)
            var last = len(host[].steps) - 1
            var number = piece != "" and (piece.startswith("-") or piece.startswith(".") or (piece.as_bytes()[0] >= 48 and piece.as_bytes()[0] <= 57))
            if last >= 0 and host[].steps[last].startswith("stroke:") and ":" not in piece and number:
                host[].steps[last] += ";" + piece
            elif piece != "":
                host[].steps.append(piece)
        _ = msg(host[].target, "performSelector:withObject:afterDelay:", sel("testStep:"), ns_number(addr), Float64(2))
    if not offscreen and steps == "" and env("MOJOUI_FIRST_PICTURE") != "late":  # (late: at the main loop's first turn, as before: A/B)
        var got = msg[CGRect](msg(host[].window, "contentView"), "bounds")
        if Int(got.width + 0.5) == size[0] and Int(got.height + 0.5) == size[1]:  # (else shrunk to its screen: App.resize comes first, queued above)
            host[].draw_first(addr)
    start_log("the main loop")
    _ = msg(app, "run")
    return 0
