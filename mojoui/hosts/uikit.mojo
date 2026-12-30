# iPhone host: draws a mojoui View with real UIKit controls.
#
# Start-up: UIApplicationMain → MojoAppDelegate → the scene from Info.plist →
# MojoSceneDelegate.scene:willConnectToSession:options:, which creates the app
# (A()) and its window. Events: each control's tag packs the host's address and
# the node index; its target is the scene delegate (tap:, changed:, submit:,
# toggle:, slide:). Dropdowns are menu buttons whose UIActions call a Mojo-built
# block; each action's identifier carries "<tag>:<option index>".

from std.ffi import external_call, c_int
from std.memory import Pointer
from std.memory.alloc import alloc, Layout

from mojoui.view import FIELD_SECRET, CANVAS_TAPS
from mojoui.view import (
    TEXT, BUTTON, VSTACK, HSTACK, SPACER, FIELD, TOGGLE, DROPDOWN, SLIDER, PROGRESS, DIVIDER, SCROLL, IMAGE,
    SEGMENTED, RADIO, TEXTAREA, ALERT, TABS, NAVBAR, DATE, ICON, GRID, LAZYLIST, CANVAS, BOARD, OVERLAY,
    MENUBAR, MENU, ITEM, DIALOG, TOAST, POPOVER, PARAGRAPH, PAN, ZOOM, TAP, PRESS, RELEASE, DOUBLE, SECONDARY, KEY,
    START, CENTER, END, STRETCH, BETWEEN, Node,
    TITLE, HEADLINE, CAPTION, PROMINENT, DESTRUCTIVE, SUBTLE, ICON_ONLY, ICON_ON, TOOL, TOOL_ON, as_tool,
    TONE_WARN, TONE_GOOD, TONE_STRONG, TONE_ACCENT, CARD, CARD_WARN, CARD_GOOD,
)
from mojoui.menus import CHECKED, DISABLED, DANGER
from mojoui.view import DIVIDER_VERTICAL, BUTTON_DISABLED
from mojoui.theme import Palette, Theme, mix, Look, build_surface_index
from mojoui.a11y import explicit_name
from mojoui.diff import Diff, SET_TEXT, SET_VALUE, SET_IMAGE, SET_PLACE
from mojoui.png import encode_png
from mojoui.app import App, Event, Runtime
from mojoui.canvas import Surface
from mojoui.clock import now_ns
from mojoui.shared import ensure_shared
from mojoui.systemask import SystemAsk, ASK_SHARE, ASK_HAPTIC, ASK_FULLSCREEN, ASK_LOCATE, ASK_OPEN_URL, ASK_COPY, ASK_NOTIFY, ASK_UNNOTIFY, maps_link
from mojoui.location import Fix
from mojoui.hold import CANCEL
from mojoui.devicefile import write_file
from mojoui.hosts.apple_canvas import CGPoint, CGRect, cfunc, cg_image, AppleCanvas
from mojoui.hosts.objc import (
    cls, sel, msg, new, ns_string, ns_data, ns_array, ns_number, ns_date, date_text, sf_symbol, from_ns, constrain, prefer,
    global_block, data_block, block_data, new_class, add_method, add_protocol, common_modes_constant,
    register_class, pool_push, layer_fade,
)

comptime NODE_BITS = 16
comptime VALUE_CHANGED = 1 << 12
comptime TOUCH_UP_INSIDE = 1 << 6
comptime EDITING_CHANGED = 1 << 17
comptime EDITING_DID_END_ON_EXIT = 1 << 19  # Return pressed
comptime KEY_SHIFT = 1 << 17  # UIKeyModifierFlags
comptime KEY_CONTROL = 1 << 18
comptime KEY_ALTERNATE = 1 << 19
comptime KEY_COMMAND = 1 << 20
comptime POPOVER_STYLE = 7  # UIModalPresentationPopover
comptime FORM_SHEET = 3  # UIModalPresentationFormSheet


def ui_color(c: UInt32) -> Int:
    """A UIColor from a palette colour (R in the low byte)."""
    return msg(cls("UIColor"), "colorWithRed:green:blue:alpha:", Float64(Int(c & 255)) / 255.0, Float64(Int((c >> 8) & 255)) / 255.0,
               Float64(Int((c >> 16) & 255)) / 255.0, Float64(1))


def ui_rgba(c: UInt32) -> Int:
    """A UIColor with the colour's own alpha (a look's hairline: black at 8 %)."""
    return msg(cls("UIColor"), "colorWithRed:green:blue:alpha:", Float64(Int(c & 255)) / 255.0, Float64(Int((c >> 8) & 255)) / 255.0,
               Float64(Int((c >> 16) & 255)) / 255.0, Float64(Int((c >> 24) & 255)) / 255.0)


def look_face(family: String, weight: Int, size: Float64) -> Int:
    """A registered face for a look's family and weight: JetBrains Mono Regular or Bold for a mono, else Inter Regular,
    Medium or SemiBold (the faces the app bundles, D-155; a family that isn't bundled, Geist, draws in Inter)."""
    if "Mono" in family:
        return skin_font("JetBrainsMono-Bold" if weight >= 600 else "JetBrainsMono-Regular", size)
    return skin_font("Inter-SemiBold" if weight >= 600 else ("Inter-Medium" if weight >= 500 else "Inter-Regular"), size)


def skin_font(name: String, size: Float64) -> Int:
    """The app's own font if it was registered (Inter, JetBrains Mono), else the system font."""
    var f = msg(cls("UIFont"), "fontWithName:size:", ns_string(name), size)
    if f == 0:
        f = msg(cls("UIFont"), "systemFontOfSize:", size)
    return f


def shortcut_parts(shortcut: String) -> Tuple[String, Int]:
    """"Ctrl+Shift+S" → ("s", ⌘⇧): Ctrl means ⌘ on Apple platforms (D-159). Arrows and F-keys come back as their names."""
    var name = shortcut
    var flags = 0
    while True:
        if name.startswith("Ctrl+"):
            flags |= KEY_COMMAND
            var cut = String(name[byte=5:])
            name = cut
        elif name.startswith("Shift+"):
            flags |= KEY_SHIFT
            var cut = String(name[byte=6:])
            name = cut
        elif name.startswith("Alt+"):
            flags |= KEY_ALTERNATE
            var cut = String(name[byte=4:])
            name = cut
        else:
            break
    return (name.lower() if name.byte_length() == 1 else name, flags)


def key_input(name: String) -> Int:
    """The UIKeyCommand input for a key: the character, or UIKit's own constant for arrows (an NSString looked up by name)."""
    var constant = String("")
    if name == "↑":
        constant = "UIKeyInputUpArrow"
    elif name == "↓":
        constant = "UIKeyInputDownArrow"
    elif name == "←":
        constant = "UIKeyInputLeftArrow"
    elif name == "→":
        constant = "UIKeyInputRightArrow"
    elif name == "Escape":
        constant = "UIKeyInputEscape"
    elif name.startswith("F") and name.byte_length() <= 3 and name != "F":
        constant = "UIKeyInput" + name
    if constant != "":
        var addr = external_call["dlsym", Int](-2, constant.as_c_string_span())
        return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=addr)[] if addr != 0 else 0
    return ns_string(name)


def key_name_of(key: Int) -> String:
    """A UIKey → the web's key names (what the GTK and web hosts send)."""
    var code = msg(key, "keyCode")
    if code == 0x4F: return "ArrowRight"
    if code == 0x50: return "ArrowLeft"
    if code == 0x51: return "ArrowDown"
    if code == 0x52: return "ArrowUp"
    if code == 0x28 or code == 0x58: return "Enter"
    if code == 0x29: return "Escape"
    if code == 0x2B: return "Tab"
    if code == 0x2A: return "Backspace"
    if code == 0x4C: return "Delete"
    if code == 0x4A: return "Home"
    if code == 0x4D: return "End"
    if code == 0x4B: return "PageUp"
    if code == 0x4E: return "PageDown"
    if 0x3A <= code <= 0x45: return "F" + String(code - 0x39)
    return from_ns(msg(key, "charactersIgnoringModifiers"))


def tag_for(host_addr: Int, node: Int) -> Int:
    return (host_addr << NODE_BITS) | node


struct UIKitHost[A: App](Movable):
    var rt: Runtime[Self.A]
    var window: Int
    var view: Int  # the root view controller's view
    var root: Int  # our top stack view inside it
    var target: Int  # the scene delegate, which receives every control event
    var choose: Int  # the block every dropdown option calls
    var widgets: List[Int]  # the control for each node
    var extras: List[Int]  # a second view for some nodes (a toggle's label)
    var focus: Int  # text field to keep focused across the next rebuild (-1: none)
    var canvases: List[AppleCanvas]
    var link: Int  # CADisplayLink: one tick per display frame, for every canvas
    var last_frame: Float64
    var pick: Int  # the block every menu item's UIAction calls
    var theme_key: String  # the app's theme (Theme.key); its palette's colours and Inter when it paints native controls (a skin, D-149, D-260)
    var pal: Palette
    var skinned: Bool
    var floating: Int  # the presented popover / context menu / dialog controller, if any, and its node
    var floating_node: Int
    var toast: Int  # the toast view showing, if any
    var toast_text: String
    var toast_claimed: Bool
    var commands: Int  # NSArray of UIKeyCommands for the screen's shortcuts (the root controller returns it)
    var fx_due: Int  # when the effectsDue: call is set for (µs, now_ns clock), -1: none (Soak Mission × omxcode)
    var answering: Bool  # answering a system ask: one its answer makes isn't answered (goal 84 review)
    var share_msg: Int  # the share ask waiting for UIKit to finish presenting its sheet (0: none)
    var presented: Int  # the presentation's completion block, made once per host: answers share_msg "shown"
    var share_ns: Int  # when share_msg was asked (now_ns): unpresented 5 s later, it hears "couldn't be shown now"
    var steps: List[String]  # MOJOUI_TEST: the steps, run one by one on testStep: (goal 84 M2)
    var step_at: Int
    var lift_node: Int  # a holdat: step's canvas, lifted on the next testStep: (-1: none)
    var lift_x: Float64
    var lift_y: Float64
    var lift_ms: Int
    var loc_manager: Int  # (goal 89) the CLLocationManager, made on the first sys.locate (0: none yet)
    var loc_msg: Int  # the locate ask waiting for CoreLocation (0: none)
    var loc_ns: Int  # when it was asked (now_ns): unanswered 20 s later, it hears so
    var loc_requested: Bool  # requestLocation sent for loc_msg
    var later_msgs: List[Int]  # locate answers, given on the next run-loop turn (answer_located)
    var later_texts: List[String]
    var later_numbers: List[Int]
    var look: Look  # (goal 90) the theme's type scale and surfaces: a tagged view paints its role, as GTK, the web and the Mac do
    var look_roles: Dict[String, Int]
    var parents: List[Int]  # each node's parent (-1: the root): the type a label inherits from a role around it
    var rounds: List[Tuple[Int, Int]]  # (view, its role's corner radius): clamped to half the laid-out size (a pill's 999)
    var made: Int  # (goal 92) an NSMutableArray holding the views this screen's build made (+1 each, from new/alloc): it lets them go on
    # the run-loop turn after the next screen replaces this one, never during a control's own action (owned())
    var keep_scroll: Int  # (goal 92) the Scroll(keep=…) on screen (0: none) and its name: the next screen keeps its place under the same name
    var keep_key: String
    var notify_center: Int  # (goal 92) UNUserNotificationCenter once UserNotifications is loaded (0: not yet)
    var notify_state: Int  # 0 never asked, 1 asking the person, 2 allowed, 3 refused
    var notify_queue: List[SystemAsk]  # notify asks waiting for the person's answer, and when each was asked (its delay counts from then)
    var notify_queued_ns: List[Int]
    var notify_auth: Int  # blocks made once: the permission's answer, a request added, the pending list (goal 92)
    var notify_added: Int
    var notify_pending: Int
    var open_block: Int  # openURL:'s completion (answers open_msg)
    var open_msg: Int

    def __init__(out self):
        ensure_shared()
        Self.A.init_shared()
        self.rt = Runtime(Self.A())
        self.canvases = List[AppleCanvas]()
        self.link = 0
        self.last_frame = 0
        self.window = 0
        self.view = 0
        self.root = 0
        self.target = 0
        self.choose = 0
        self.widgets = List[Int]()
        self.extras = List[Int]()
        self.focus = -1
        self.pick = 0
        var theme = self.rt.app.theme()
        self.theme_key = theme.key()
        self.pal = theme.palette.copy()
        self.skinned = theme.paint_native
        self.floating = 0
        self.floating_node = -1
        self.toast = 0
        self.toast_text = ""
        self.toast_claimed = False
        self.commands = 0
        self.fx_due = -1
        self.answering = False
        self.share_msg = 0
        self.presented = 0
        self.share_ns = 0
        self.steps = List[String]()
        self.step_at = 0
        self.lift_node = -1
        self.lift_x = 0
        self.lift_y = 0
        self.lift_ms = 0
        self.loc_manager = 0
        self.loc_msg = 0
        self.loc_ns = 0
        self.loc_requested = False
        self.later_msgs = List[Int]()
        self.later_texts = List[String]()
        self.later_numbers = List[Int]()
        self.look = theme.look.copy()
        self.look_roles = build_surface_index(self.look)
        self.parents = List[Int]()
        self.rounds = List[Tuple[Int, Int]]()
        self.made = 0
        self.keep_scroll = 0
        self.keep_key = ""
        self.notify_center = 0
        self.notify_state = 0
        self.notify_queue = List[SystemAsk]()
        self.notify_queued_ns = List[Int]()
        self.notify_auth = 0
        self.notify_added = 0
        self.notify_pending = 0
        self.open_block = 0
        self.open_msg = 0

    def owned(self, obj: Int) -> Int:
        """(goal 92) A view, recognizer or interaction this screen's build made with new/alloc (+1): `made` takes that reference and
        lets it go when the next screen has replaced this one, a run-loop turn later (show()). While it's on screen its superview
        holds it too. Before goal 92 nothing let it go: every rebuild kept a whole screen alive, its canvases' pictures included."""
        if obj == 0 or self.made == 0:
            return obj
        _ = msg(self.made, "addObject:", obj)
        _ = msg(obj, "release")
        return obj

    def ink(self) -> Int:
        return ui_color(self.pal.ink) if self.skinned else msg(cls("UIColor"), "labelColor")

    def accent(self) -> Int:
        return ui_color(self.pal.accent) if self.skinned else msg(cls("UIColor"), "tintColor")

    def menu_items(self, children: List[Int], self_addr: Int) -> Int:
        """A UIMenu's children from ITEM nodes: actions (checked, disabled, danger), inline groups at separators and
        labels, submenus; each action's identifier is the item's tag, so one block serves them all."""
        var groups = msg(cls("NSMutableArray"), "array")  # top-level elements
        var group = msg(cls("NSMutableArray"), "array")  # the current inline group
        var group_title = String("")
        for c in children:
            ref n = self.rt.shown.nodes[c]
            if n.kind != ITEM:
                continue
            if n.style == 1 or n.style == 2:  # a separator or a section label starts a new inline group
                if msg(group, "count") > 0:
                    _ = msg(groups, "addObject:", msg(cls("UIMenu"), "menuWithTitle:image:identifier:options:children:", ns_string(group_title), 0, 0, 1, group))
                group = msg(cls("NSMutableArray"), "array")
                group_title = n.text if n.style == 2 else String("")
                continue
            if len(n.children) > 0:  # a submenu
                var image = msg(cls("UIImage"), "systemImageNamed:", ns_string(sf_symbol(n.hint))) if n.hint != "" else 0
                _ = msg(group, "addObject:", msg(cls("UIMenu"), "menuWithTitle:image:identifier:options:children:", ns_string(n.text), image, 0, 0, self.menu_items(n.children, self_addr)))
                continue
            var image = msg(cls("UIImage"), "systemImageNamed:", ns_string(sf_symbol(n.hint))) if n.hint != "" else 0
            var id = ns_string(String(tag_for(self_addr, c)))
            var action = msg(cls("UIAction"), "actionWithTitle:image:identifier:handler:", ns_string(n.text), image, id, self.pick)
            if n.value & CHECKED != 0:
                _ = msg(action, "setState:", 1)  # UIMenuElementStateOn
            var attributes = (1 if n.value & DISABLED != 0 else 0) | (2 if n.value & DANGER != 0 else 0)  # disabled | destructive
            if attributes != 0:
                _ = msg(action, "setAttributes:", attributes)
            _ = msg(group, "addObject:", action)
        if msg(group, "count") > 0:
            _ = msg(groups, "addObject:", msg(cls("UIMenu"), "menuWithTitle:image:identifier:options:children:", ns_string(group_title), 0, 0, 1, group))
        return groups

    def item_rows(mut self, children: List[Int], self_addr: Int) -> Int:
        """A context menu's or submenu's items as a column of plain buttons (what a popover shows, D-158)."""
        var column = self.owned(new("UIStackView"))
        _ = msg(column, "setAxis:", 1)
        _ = msg(column, "setAlignment:", 0)  # fill
        _ = msg(column, "setSpacing:", Float64(2))
        for c in children:
            ref n = self.rt.shown.nodes[c]
            if n.kind != ITEM:
                continue
            if n.style == 1:
                var sep = self.owned(new("UIView"))
                _ = msg(sep, "setBackgroundColor:", ui_color(self.pal.line) if self.skinned else msg(cls("UIColor"), "separatorColor"))
                constrain(sep, "heightAnchor", Float64(1))
                _ = msg(column, "addArrangedSubview:", sep)
                continue
            if n.style == 2:
                var head = self.owned(label(n.text, CAPTION))
                _ = msg(head, "setTextAlignment:", 0)
                _ = msg(column, "addArrangedSubview:", head)
                continue
            var config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
            _ = msg(config, "setTitle:", ns_string(n.text))
            _ = msg(config, "setTitleAlignment:", 1)  # leading
            _ = msg(config, "setImagePadding:", Float64(10))
            var symbol = "checkmark" if n.value & CHECKED != 0 else sf_symbol(n.hint) if n.hint != "" else String("")
            if symbol != "":
                _ = msg(config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string(symbol)))
            if n.value & DANGER != 0:
                _ = msg(config, "setBaseForegroundColor:", msg(cls("UIColor"), "systemRedColor"))
            elif self.skinned:
                _ = msg(config, "setBaseForegroundColor:", self.ink())
            if len(n.options) > 0:
                _ = msg(config, "setSubtitle:", ns_string(n.options[0]))
            var b = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
            _ = msg(b, "setContentHorizontalAlignment:", 1)  # leading
            if len(n.children) > 0:  # a submenu: a menu on the row
                _ = msg(b, "setMenu:", msg(cls("UIMenu"), "menuWithTitle:children:", ns_string(""), self.menu_items(n.children, self_addr)))
                _ = msg(b, "setShowsMenuAsPrimaryAction:", 1)
            else:
                self.wire(b, c, self_addr, "tap:", TOUCH_UP_INSIDE)
            if n.value & DISABLED != 0:
                _ = msg(b, "setEnabled:", 0)
            self.widgets[c] = b
            _ = msg(column, "addArrangedSubview:", b)
        return column

    def floating_controller(mut self, i: Int, content: Int, self_addr: Int):
        """Presents `content` for node i on the next run-loop turn: a popover for MENU (context) and POPOVER, a form
        sheet for DIALOG. One floats at a time; the previous one goes."""
        var vc = self.owned(new("UIViewController"))
        var view = msg(vc, "view")
        _ = msg(view, "setBackgroundColor:", ui_color(self.pal.card) if self.skinned else msg(cls("UIColor"), "systemBackgroundColor"))
        _ = msg(content, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
        _ = msg(view, "addSubview:", content)
        var inset = Float64(8) if self.rt.shown.nodes[i].kind == MENU else Float64(16)
        _ = msg(msg(msg(content, "topAnchor"), "constraintEqualToAnchor:constant:", msg(view, "topAnchor"), inset), "setActive:", 1)
        _ = msg(msg(msg(content, "leadingAnchor"), "constraintEqualToAnchor:constant:", msg(view, "leadingAnchor"), inset), "setActive:", 1)
        _ = msg(msg(msg(content, "trailingAnchor"), "constraintEqualToAnchor:constant:", msg(view, "trailingAnchor"), -inset), "setActive:", 1)
        _ = msg(msg(msg(content, "bottomAnchor"), "constraintLessThanOrEqualToAnchor:constant:", msg(view, "bottomAnchor"), -inset), "setActive:", 1)
        var size = msg[CGPoint](content, "systemLayoutSizeFittingSize:", Float64(10), Float64(10))  # (a CGSize: two doubles, like a point)
        ref node = self.rt.shown.nodes[i]
        var width = Float64(node.w) if node.kind == DIALOG and node.w > 0 else max(size.x + 2 * inset, Float64(260))
        _ = msg(vc, "setPreferredContentSize:", width, size.y + 2 * inset)
        _ = msg(vc, "setModalPresentationStyle:", FORM_SHEET if node.kind == DIALOG else POPOVER_STYLE)
        _ = msg(view, "setTag:", tag_for(self_addr, i))  # (its view remembers whose it is, for on_close)
        _ = msg(msg(vc, "presentationController"), "setDelegate:", self.target)  # dismissed by a tap outside: on_close
        if node.kind != DIALOG:
            var pop = msg(vc, "popoverPresentationController")
            var anchor = self.view
            for k in range(len(self.rt.shown.nodes)):
                if node.text != "" and self.rt.shown.nodes[k].name == node.text and k < len(self.widgets) and self.widgets[k] != 0:
                    anchor = self.widgets[k]
            _ = msg(pop, "setSourceView:", anchor)
            if node.kind == MENU or node.x != 0 or node.y != 0:
                _ = msg(pop, "setSourceRect:", Float64(node.x), Float64(node.y), Float64(1), Float64(1))
                _ = msg(pop, "setPermittedArrowDirections:", 0)  # none: a menu sits at the point
            else:
                var b = msg[CGRect](anchor, "bounds")
                _ = msg(pop, "setSourceRect:", b.x, b.y, b.width, b.height)
                _ = msg(pop, "setPermittedArrowDirections:", 1)  # up: below its anchor
            _ = msg(pop, "setDelegate:", self.target)  # keeps it a popover on an iPhone too
        self.floating = vc
        self.floating_node = i
        _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("presentFloating:"), ns_number(tag_for(self_addr, i)), Float64(0))

    def wire(self, w: Int, i: Int, self_addr: Int, action: String, events: Int):
        _ = msg(w, "setTag:", tag_for(self_addr, i))
        _ = msg(w, "addTarget:action:forControlEvents:", self.target, sel(action), events)

    def menu(self, options: List[String], selected: Int, tag: Int) -> Int:
        """A UIMenu with one action per option; the selected one is checked."""
        var actions = msg(cls("NSMutableArray"), "array")
        for j in range(len(options)):
            var id = ns_string(String(tag) + ":" + String(j))
            var action = msg(cls("UIAction"), "actionWithTitle:image:identifier:handler:", ns_string(options[j]), 0, id, self.choose)
            if j == selected:
                _ = msg(action, "setState:", 1)  # UIMenuElementStateOn
            _ = msg(actions, "addObject:", action)
        return msg(cls("UIMenu"), "menuWithTitle:children:", ns_string(""), actions)

    # ---------- the theme's look on UIKit (goal 90 M1T, D-9306) ----------
    # GTK and the web write a theme's Look as CSS, AppKit paints it on layers; UIKit painted none of it, so every role
    # (a card, a pill, a pass, a kind's tag) was a bare stack on the page (goal 89's plain screens). Now: a tagged view
    # whose role draws a box gets its fill, corners (continuous; a pill's 999 clamped to half its laid-out size), its ring
    # (a 0-blur shadow: the layer's border), its widest shadow, its padding and least height; a label takes the type
    # scale's size and ink for its style, then the font, size, weight, ink and tracking of the nearest role around it
    # (CSS inheritance); a button wearing a role takes its fill, ring, ink, type, padding and height.

    def role(self, i: Int) -> Int:
        """Node i's own role in the look (-1: none, an unskinned host, or no look)."""
        if not self.skinned or i < 0 or i >= len(self.rt.shown.nodes):
            return -1
        ref n = self.rt.shown.nodes[i]
        return self.look_roles.get(n.name, -1) if n.name != "" else -1

    def boxed(self, k: Int) -> Bool:
        """A role that draws a box (a fill, corners, a ring or a shadow, padding, a hairline), not only words."""
        ref sf = self.look.surfaces[k]
        return (sf.fill != 0 or sf.radius_top > 0 or sf.pad_top >= 0 or len(sf.shadows) > 0 or sf.outline != 0 or sf.line_top != 0
                or sf.line_bottom != 0 or sf.min_height > 0)

    def text_role(self, i: Int) -> Int:
        """The role whose type a label at node i wears: its own, else the nearest above it that sets a font, a size, a
        weight or an ink (AppKit's text_look)."""
        var p = i
        while p >= 0:
            var k = self.role(p)
            if k >= 0:
                ref sf = self.look.surfaces[k]
                if sf.font != "" or sf.font_size > 0 or sf.ink != 0 or sf.font_weight > 0:
                    return k
            p = self.parents[p] if p < len(self.parents) else -1
        return -1

    def role_ink(self, i: Int) -> UInt32:
        """The ink node i's words or icon inherit from the roles around it (0: none)."""
        var p = i
        while p >= 0:
            var k = self.role(p)
            if k >= 0 and self.look.surfaces[k].ink != 0:
                return self.look.surfaces[k].ink
            p = self.parents[p] if p < len(self.parents) else -1
        return 0

    def paint_role(mut self, w: Int, k: Int, pad: Bool):
        """Role k's surface on view w: fill, corners, ring or outline, its widest shadow, hairlines, its padding (a
        stack's layout margins) when `pad`, its least height."""
        var sf = self.look.surfaces[k].copy()
        var layer = msg(w, "layer")
        if sf.fill != 0:
            _ = msg(w, "setBackgroundColor:", ui_rgba(sf.fill))
        var radius = max(sf.radius_top, sf.radius_bottom)
        if radius > 0:
            _ = msg(layer, "setCornerRadius:", Float64(min(radius, 22)))  # (provisional: fix_rounds clamps it to the laid-out size)
            _ = msg(layer, "setCornerCurve:", ns_string("continuous"))  # kCACornerCurveContinuous: Apple's squircle corners
            self.rounds.append((w, radius))
        var blur = -1
        for sh in sf.shadows:
            if sh.blur == 0 and sh.spread > 0:  # a ring (CSS's 0 0 0 1px): the layer's border
                _ = msg(layer, "setBorderWidth:", Float64(sh.spread))
                _ = msg(layer, "setBorderColor:", msg(ui_rgba(sh.color), "CGColor"))
            elif not sh.inset and sh.blur > blur:  # (a layer has one shadow: the widest)
                blur = sh.blur
                _ = msg(layer, "setShadowColor:", msg(ui_color(sh.color), "CGColor"))
                _ = msg(layer, "setShadowOpacity:", Float32(Float64(Int((sh.color >> 24) & 255)) / 255.0))
                _ = msg(layer, "setShadowRadius:", Float64(sh.blur) / 2.0)  # (CSS blur is about twice a layer's radius)
                _ = msg(layer, "setShadowOffset:", Float64(0), Float64(sh.y))
        if sf.outline != 0:
            _ = msg(layer, "setBorderWidth:", Float64(sf.outline_w))
            _ = msg(layer, "setBorderColor:", msg(ui_rgba(sf.outline), "CGColor"))
        if pad and sf.pad_top >= 0:
            var left = sf.pad_left if sf.pad_left >= 0 else sf.pad_x
            var right = sf.pad_right if sf.pad_right >= 0 else sf.pad_x
            _ = msg(w, "setLayoutMargins:", Float64(sf.pad_top), Float64(left), Float64(sf.pad_bottom), Float64(right))
            _ = msg(w, "setLayoutMarginsRelativeArrangement:", 1)
        if sf.min_height > 0:
            _ = msg(msg(msg(w, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(sf.min_height)), "setActive:", 1)
        for edge in range(2):  # hairlines along its top or bottom edge (a list's rows, the tab bar)
            var color = sf.line_top if edge == 0 else sf.line_bottom
            if color == 0:
                continue
            var hair = self.owned(new("UIView"))
            _ = msg(hair, "setBackgroundColor:", ui_rgba(color))
            _ = msg(hair, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(w, "addSubview:", hair)
            for anchor in [String("leadingAnchor"), String("trailingAnchor"), String("topAnchor") if edge == 0 else String("bottomAnchor")]:
                _ = msg(msg(msg(hair, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
            constrain(hair, "heightAnchor", Float64(1) / msg[Float64](msg(cls("UIScreen"), "mainScreen"), "scale"))

    def fix_rounds(self):
        """Each painted corner at most half its view's laid-out size (CSS clamps a pill's 999; a layer draws a star past it)."""
        for r in self.rounds:
            var b = msg[CGRect](r[0], "bounds")
            var half = min(b.width, b.height) / 2
            if half > 0:
                _ = msg(msg(r[0], "layer"), "setCornerRadius:", min(Float64(r[1]), half))

    def style_label(self, l: Int, i: Int, style: Int):
        """A label in the look's type: its style's size, weight and ink (the type scale), then the font, size, weight,
        ink and tracking of the nearest role around it (text_role, role_ink)."""
        ref ts = self.look.type
        var bold = style == TITLE or style == HEADLINE
        var size = ts.title if style == TITLE else (ts.headline if style == HEADLINE else (ts.caption if style == CAPTION else ts.body))
        var weight = 600 if bold else 400
        var ink = ts.ink_of(self.pal, style == CAPTION)
        var family = ts.family
        var tracking = 0.0
        var one_line = False
        var k = self.text_role(i)
        if k >= 0:
            ref sf = self.look.surfaces[k]
            if sf.font_size > 0:
                size = sf.font_size
            if sf.font_weight > 0:
                weight = sf.font_weight
            if sf.font != "":
                family = sf.font
            tracking = sf.tracking
            one_line = sf.one_line
        var up = self.role_ink(i)
        if up != 0:
            ink = up
        var font = look_face(family, weight, size)
        _ = msg(l, "setFont:", font)
        _ = msg(l, "setTextColor:", ui_rgba(ink))
        if tracking != 0:  # (letter spacing: an attributed string's kern)
            var attrs = msg(cls("NSMutableDictionary"), "dictionary")
            _ = msg(attrs, "setObject:forKey:", font, ns_string("NSFont"))
            _ = msg(attrs, "setObject:forKey:", ui_rgba(ink), ns_string("NSColor"))
            _ = msg(attrs, "setObject:forKey:", msg(cls("NSNumber"), "numberWithDouble:", tracking), ns_string("NSKern"))
            var shown = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", msg(l, "text"), attrs)
            _ = msg(l, "setAttributedText:", shown)
            _ = msg(shown, "release")
        if one_line:
            _ = msg(l, "setNumberOfLines:", 1)
            _ = msg(l, "setLineBreakMode:", 4)  # NSLineBreakByTruncatingTail

    def style_button(mut self, b: Int, i: Int, k: Int):
        """A button wearing role k: its fill (a capsule for a pill), ring, ink, type, side padding and least height."""
        var sf = self.look.surfaces[k].copy()
        var config = msg(msg(b, "configuration"), "copy")
        var bg = msg(msg(cls("UIBackgroundConfiguration"), "clearConfiguration"), "copy")
        _ = msg(bg, "setBackgroundColor:", ui_rgba(sf.fill) if sf.fill != 0 else msg(cls("UIColor"), "clearColor"))
        var radius = max(sf.radius_top, sf.radius_bottom)
        for sh in sf.shadows:
            if sh.blur == 0 and sh.spread > 0:
                _ = msg(bg, "setStrokeColor:", ui_rgba(sh.color))
                _ = msg(bg, "setStrokeWidth:", Float64(sh.spread))
        if radius >= 100:
            _ = msg(config, "setCornerStyle:", 4)  # UIButtonConfigurationCornerStyleCapsule
        else:
            _ = msg(config, "setCornerStyle:", -1)  # fixed: the background's own radius
            _ = msg(bg, "setCornerRadius:", Float64(max(radius, 0)))
        _ = msg(config, "setBackground:", bg)
        _ = msg(bg, "release")
        var ink = sf.ink if sf.ink != 0 else self.pal.ink
        _ = msg(config, "setBaseForegroundColor:", ui_rgba(ink))
        ref n = self.rt.shown.nodes[i]
        var style = n.style
        if style != ICON_ONLY and style != ICON_ON and n.text != "":
            var attrs = msg(cls("NSMutableDictionary"), "dictionary")
            var size = sf.font_size if sf.font_size > 0 else self.look.type.body
            _ = msg(attrs, "setObject:forKey:", look_face(sf.font if sf.font != "" else self.look.type.family, sf.font_weight if sf.font_weight > 0 else 500, size), ns_string("NSFont"))
            _ = msg(attrs, "setObject:forKey:", ui_rgba(ink), ns_string("NSColor"))
            var title = msg(msg(cls("NSAttributedString"), "alloc"), "initWithString:attributes:", ns_string(n.text), attrs)
            _ = msg(config, "setAttributedTitle:", title)
            _ = msg(title, "release")
        if sf.icon_ink != 0 and n.hint != "":  # (its icon in a colour of its own: a ticked row's tick in the good colour)
            var image = msg(cls("UIImage"), "systemImageNamed:", ns_string(sf_symbol(n.hint)))
            _ = msg(config, "setImage:", msg(image, "imageWithTintColor:renderingMode:", ui_rgba(sf.icon_ink), 1))  # UIImageRenderingModeAlwaysOriginal
        if sf.pad_top >= 0:
            var side = Float64(sf.pad_x if sf.pad_x >= 0 else 14)
            _ = msg(config, "setContentInsets:", Float64(sf.pad_top), side, Float64(sf.pad_bottom), side)  # NSDirectionalEdgeInsets
        _ = msg(b, "setConfiguration:", config)
        _ = msg(config, "release")
        if sf.min_height > 0:
            _ = msg(msg(msg(b, "heightAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(sf.min_height)), "setActive:", 1)
            if style == ICON_ONLY or style == ICON_ON:  # (an icon button wearing a round role: as wide as it is high)
                constrain(b, "widthAnchor", Float64(sf.min_height))
                constrain(b, "heightAnchor", Float64(sf.min_height))

    def build(mut self, i: Int, self_addr: Int) -> Int:
        var node = self.rt.shown.nodes[i].copy()  # copy: building children mutates self
        node.style = as_tool(node.style) if node.kind == BUTTON else node.style  # (inline tools: drawn as tools here)
        var sized = node.sized_width()  # the app's layout decides this view's width
        var w: Int
        var shown: Int  # what goes into the parent (usually w itself)
        if node.kind == TEXT or node.kind == PARAGRAPH:  # (a Paragraph: its plain words in a wrapping label; its runs' looks: not yet)
            w = self.owned(label(node.text, node.style))
            if self.skinned and not self.look.is_none():  # (goal 90: the look's type scale and the roles around it)
                self.style_label(w, i, node.style)
            elif self.skinned:
                _ = msg(w, "setFont:", skin_font("Inter-SemiBold" if node.style == TITLE or node.style == HEADLINE else "Inter-Regular",
                                                 Float64(20 if node.style == TITLE else (15 if node.style == HEADLINE else (12 if node.style == CAPTION else 13)))))
                _ = msg(w, "setTextColor:", ui_color(self.pal.ink2 if node.style == CAPTION else self.pal.ink))  # (the words in the ink, captions in the second ink, as GTK and the web: ink2/ink3 read washed out on a phone, goal 88)
            if node.w > 0 or node.align_items == START:  # a text given a width is a row's column; Text(…).align(START) reads from the leading edge (GTK's rule, goal 88)
                _ = msg(w, "setTextAlignment:", 4)  # NSTextAlignmentNatural: left, or right in a right-to-left language
            elif node.align_items == END:
                _ = msg(w, "setTextAlignment:", 2)  # NSTextAlignmentRight
            if node.value == TONE_WARN:
                _ = msg(w, "setTextColor:", ui_color(self.pal.warn) if self.skinned else msg(cls("UIColor"), "systemOrangeColor"))
            elif node.value == TONE_GOOD:
                _ = msg(w, "setTextColor:", ui_color(self.pal.good) if self.skinned else msg(cls("UIColor"), "systemGreenColor"))
            elif node.value == TONE_ACCENT:
                _ = msg(w, "setTextColor:", self.accent())
            elif node.value == TONE_STRONG:
                _ = msg(w, "setTextColor:", self.ink())
                _ = msg(w, "setFont:", skin_font("Inter-SemiBold", Float64(13)) if self.skinned else msg(cls("UIFont"), "boldSystemFontOfSize:", Float64(17)))
            shown = w
            var own = self.role(i)
            if own >= 0 and self.boxed(own):  # a label wearing a box (a kind's tag, a chip): it sits in a padded stack that wears it
                if max(self.look.surfaces[own].radius_top, self.look.surfaces[own].radius_bottom) >= 100:  # (a pill's words: one line, never squeezed)
                    _ = msg(w, "setNumberOfLines:", 1)
                    _ = msg(w, "setContentCompressionResistancePriority:forAxis:", Float32(1000), 0)
                var box = self.owned(new("UIStackView"))
                _ = msg(box, "setAxis:", 0)
                _ = msg(box, "setAlignment:", 3)
                _ = msg(box, "addArrangedSubview:", w)
                self.paint_role(box, own, True)
                shown = box
        elif node.kind == BUTTON:
            w = make_button(node.text, node.style, node.hint, self.skinned, self.pal)
            var own = self.role(i)
            if own >= 0 and self.boxed(own):  # (goal 90: a pill, the main action, a row to tick)
                self.style_button(w, i, own)
            if node.value == BUTTON_DISABLED:  # (View.disabled(): greyed, sends no tap, goal 106 C7; unverified on an iPhone)
                _ = msg(w, "setEnabled:", 0)
            if node.align_items == START and node.style != ICON_ONLY and node.style != ICON_ON:  # its content at the leading edge (a list's row; GTK's rule, goal 88)
                _ = msg(w, "setContentHorizontalAlignment:", 4)  # UIControlContentHorizontalAlignmentLeading
            self.wire(w, i, self_addr, "tap:", TOUCH_UP_INSIDE)
            shown = w
        elif node.kind == FIELD:
            w = self.owned(new("UITextField"))
            _ = msg(w, "setBorderStyle:", 3)  # rounded rect
            _ = msg(w, "setText:", ns_string(node.text))
            _ = msg(w, "setPlaceholder:", ns_string(node.hint))
            _ = msg(w, "setReturnKeyType:", 9)  # Done
            if node.style == FIELD_SECRET:  # .secret(): masked as typed, no autocorrect or suggestions
                _ = msg(w, "setSecureTextEntry:", 1)
                _ = msg(w, "setAutocorrectionType:", 1)  # UITextAutocorrectionTypeNo
            self.wire(w, i, self_addr, "changed:", EDITING_CHANGED)
            _ = msg(w, "addTarget:action:forControlEvents:", self.target, sel("submit:"), EDITING_DID_END_ON_EXIT)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(200))  # leaves room for a button beside it on an iPhone SE
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(44))
            shown = w
        elif node.kind == TOGGLE and node.style == 1:  # a Checkbox: iOS has no box with a tick, so a button with one
            w = check_button(node.text, node.value == 1, self.accent())
            self.wire(w, i, self_addr, "check:", TOUCH_UP_INSIDE)
            shown = w
        elif node.kind == TOGGLE:
            w = self.owned(new("UISwitch"))
            _ = msg(w, "setOn:animated:", node.value, 0)
            if self.skinned:
                _ = msg(w, "setOnTintColor:", self.accent())
            self.wire(w, i, self_addr, "toggle:", VALUE_CHANGED)
            var text = self.owned(label(node.text, 0))
            self.extras[i] = text
            shown = self.owned(new("UIStackView"))  # [label  switch]
            _ = msg(shown, "setAxis:", 0)
            _ = msg(shown, "setAlignment:", 3)  # centre
            _ = msg(shown, "setSpacing:", Float64(12))
            _ = msg(shown, "addArrangedSubview:", text)
            _ = msg(shown, "addArrangedSubview:", w)
        elif node.kind == DROPDOWN:
            var title = node.options[node.value] if node.value < len(node.options) else String("")
            w = make_button(title, 0)
            _ = msg(w, "setTag:", tag_for(self_addr, i))
            _ = msg(w, "setMenu:", self.menu(node.options, node.value, tag_for(self_addr, i)))
            _ = msg(w, "setShowsMenuAsPrimaryAction:", 1)
            _ = msg(w, "setChangesSelectionAsPrimaryAction:", 1)  # shows the chosen option, with a checkmark
            shown = w
        elif node.kind == SLIDER:
            w = self.owned(new("UISlider"))
            _ = msg(w, "setMinimumValue:", Float32(0))
            _ = msg(w, "setMaximumValue:", Float32(100))
            _ = msg(w, "setValue:animated:", Float32(node.value), 0)
            self.wire(w, i, self_addr, "slide:", VALUE_CHANGED)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(260))
            shown = w
        elif node.kind == PROGRESS:
            w = self.owned(msg(msg(cls("UIProgressView"), "alloc"), "initWithProgressViewStyle:", 0))
            _ = msg(w, "setProgress:animated:", Float32(node.value) / 100.0, 0)
            if self.skinned:  # (the theme's: the accent on its line)
                _ = msg(w, "setProgressTintColor:", ui_color(self.pal.accent))
                _ = msg(w, "setTrackTintColor:", ui_color(self.pal.line_strong))
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(260))
            shown = w
        elif node.kind == DIVIDER:
            w = self.owned(new("UIView"))
            _ = msg(w, "setBackgroundColor:", msg(cls("UIColor"), "separatorColor"))
            if node.value == DIVIDER_VERTICAL:  # (Divider(vertical=True): 1 pt wide, a control high, goal 106 C7)
                if not sized:
                    constrain(w, "widthAnchor", Float64(1))
                if not node.sized_height():
                    constrain(w, "heightAnchor", Float64(28))
            else:
                if not sized:  # (the app sized it: its settings decide)
                    prefer(w, "widthAnchor", Float64(280))
                if not node.sized_height():
                    constrain(w, "heightAnchor", Float64(1))
            shown = w
        elif node.kind == CANVAS:
            # A MojoCanvasView (a UIImageView) showing the app's pixels, with UIKit's own
            # pan, pinch and tap recognisers calling back into it.
            w = self.owned(new("MojoCanvasView"))
            _ = msg(w, "setContentMode:", 0)  # scale to fill: the pixels match its size
            _ = msg(w, "setUserInteractionEnabled:", 0 if node.size == 2 else 1)  # image views ignore touches by default; a .passthrough() canvas keeps ignoring them: they go to what is under it (D-7893)
            # (.see_through(), size 3: touches on, and an image view keeps the picture's alpha anyway; not run)
            _ = msg(w, "setTag:", tag_for(self_addr, i))
            for axis in range(2):  # its size comes from the layout, never from its picture
                _ = msg(w, "setContentHuggingPriority:forAxis:", Float32(1), axis)
                _ = msg(w, "setContentCompressionResistancePriority:forAxis:", Float32(1), axis)
            if not sized:
                prefer(w, "widthAnchor", Float64(320))
            if not node.sized_height():
                prefer(w, "heightAnchor", Float64(240))
            for kind in [("UIPanGestureRecognizer", "canvasPan:"), ("UIPinchGestureRecognizer", "canvasPinch:"), ("UITapGestureRecognizer", "canvasTap:"),
                         ("UITapGestureRecognizer", "canvasDouble:"), ("UITapGestureRecognizer", "canvasSecondary:"), ("UILongPressGestureRecognizer", "canvasLongPress:")]:
                if node.spacing == CANVAS_TAPS and kind[1] != "canvasTap:":  # (goal 92: Canvas(taps=True): no pan or pinch to win over the scroll view
                    continue  # holding it; touchesBegan/Ended/Cancelled still bring PRESS, RELEASE and CANCEL)
                var r = self.owned(msg(msg(cls(kind[0]), "alloc"), "initWithTarget:action:", w, sel(kind[1])))
                if kind[0] == "UIPanGestureRecognizer":
                    _ = msg(r, "setMaximumNumberOfTouches:", 1)  # two fingers are a pinch, not a pan
                elif kind[1] == "canvasTap:":
                    _ = msg(r, "setButtonMaskRequired:", 1)  # the primary button (a finger, a pencil, the pointer's first button)
                elif kind[1] == "canvasDouble:":
                    _ = msg(r, "setNumberOfTapsRequired:", 2)
                elif kind[1] == "canvasSecondary:":
                    _ = msg(r, "setButtonMaskRequired:", 2)  # UIEventButtonMaskSecondary: a right click (trackpad, mouse)
                _ = msg(r, "setCancelsTouchesInView:", 0)  # (the canvas's own touchesBegan/Ended still come: PRESS, RELEASE)
                _ = msg(w, "addGestureRecognizer:", r)
            if node.size == 1:  # Canvas(keys=True): the hardware keyboard, once touched
                _ = msg(w, "setTag:", tag_for(self_addr, i))
            self.canvases.append(AppleCanvas(i, w))
            shown = w
        elif node.kind == IMAGE:
            w = self.owned(msg(msg(cls("UIImageView"), "alloc"), "initWithImage:", ui_image(node.pixels, node.spacing, node.size)))
            _ = msg(w, "setContentMode:", 1)  # scale aspect fit
            # At most its pixel width (shrinks on narrow screens), always its own aspect ratio.
            var most = msg(msg(w, "widthAnchor"), "constraintLessThanOrEqualToConstant:", Float64(node.spacing))
            _ = msg(most, "setActive:", 1)
            var want = msg(msg(w, "widthAnchor"), "constraintEqualToConstant:", Float64(node.spacing))
            _ = msg(want, "setPriority:", Float32(750))  # preferred, but the screen width wins
            _ = msg(want, "setActive:", 1)
            var ratio = Float64(node.size) / Float64(max(node.spacing, 1))
            var aspect = msg(msg(w, "heightAnchor"), "constraintEqualToAnchor:multiplier:", msg(w, "widthAnchor"), ratio)
            _ = msg(aspect, "setActive:", 1)
            shown = w
        elif node.kind == SEGMENTED or node.kind == TABS:
            w = self.owned(msg(msg(cls("UISegmentedControl"), "alloc"), "initWithItems:", ns_array(node.options)))
            _ = msg(w, "setSelectedSegmentIndex:", node.value if node.value >= 0 else -1)  # (-1: UISegmentedControlNoSegment, goal 106 C7)
            self.wire(w, i, self_addr, "segment:", VALUE_CHANGED)
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(40 if node.kind == TABS else 34))
            shown = w
        elif node.kind == RADIO:
            w = self.owned(new("UIStackView"))
            _ = msg(w, "setAxis:", 1)
            _ = msg(w, "setAlignment:", 1)  # leading
            for j in range(len(node.options)):
                var b = radio_button(node.options[j], j == node.value)
                self.wire(b, i, self_addr, "radio:", TOUCH_UP_INSIDE)
                _ = msg(w, "addArrangedSubview:", b)
            shown = w
        elif node.kind == TEXTAREA:
            w = self.owned(new("UITextView"))
            _ = msg(w, "setText:", ns_string(node.text))
            _ = msg(w, "setFont:", msg(cls("UIFont"), "preferredFontForTextStyle:", ns_string("UICTFontTextStyleBody")))
            _ = msg(w, "setAdjustsFontForContentSizeCategory:", 1)
            _ = msg(w, "setBackgroundColor:", msg(cls("UIColor"), "secondarySystemBackgroundColor"))
            _ = msg(msg(w, "layer"), "setCornerRadius:", Float64(12))
            _ = msg(w, "setTag:", tag_for(self_addr, i))
            _ = msg(w, "setDelegate:", self.target)  # textViewDidChange:
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(300))
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
            shown = w
        elif node.kind == ALERT:
            # Presented on the next run-loop turn (not inside the event that asked for it).
            _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("presentAlert:"), ns_number(tag_for(self_addr, i)), Float64(0))
            w = self.owned(new("UIView"))  # nothing in the layout itself
            shown = w
        elif node.kind == NAVBAR:
            w = self.owned(new("UINavigationBar"))
            var item = msg(msg(msg(cls("UINavigationItem"), "alloc"), "initWithTitle:", ns_string(node.text)), "autorelease")
            if node.msg != 0:
                var chevron = msg(cls("UIImage"), "systemImageNamed:", ns_string("chevron.backward"))
                var back = self.owned(msg(msg(cls("UIBarButtonItem"), "alloc"), "initWithImage:style:target:action:", chevron, 0, self.target, sel("tap:")))
                _ = msg(back, "setTag:", tag_for(self_addr, i))
                _ = msg(back, "setAccessibilityLabel:", ns_string("Back"))
                _ = msg(item, "setLeftBarButtonItem:", back)
            _ = msg(w, "setItems:animated:", msg(cls("NSArray"), "arrayWithObject:", item), 0)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(340))
            shown = w
        elif node.kind == DATE:
            w = self.owned(new("UIDatePicker"))
            _ = msg(w, "setDatePickerMode:", 1)  # date only
            _ = msg(w, "setPreferredDatePickerStyle:", 2)  # compact
            _ = msg(w, "setDate:", ns_date(node.text))
            self.wire(w, i, self_addr, "date:", VALUE_CHANGED)
            shown = w
        elif node.kind == ICON:
            var config = msg(cls("UIImageSymbolConfiguration"), "configurationWithPointSize:", Float64(node.size))
            var image = msg(cls("UIImage"), "systemImageNamed:withConfiguration:", ns_string(sf_symbol(node.text)), config)
            w = self.owned(msg(msg(cls("UIImageView"), "alloc"), "initWithImage:", image))
            if self.skinned:  # (its ink: the role's around it, else the theme's: never the system tint's blue)
                var up = self.role_ink(i)
                _ = msg(w, "setTintColor:", ui_rgba(up if up != 0 else self.pal.ink))
            shown = w
        elif node.kind == GRID:
            w = self.owned(new("UIStackView"))
            _ = msg(w, "setAxis:", 1)
            _ = msg(w, "setSpacing:", Float64(node.spacing))
            var row = 0
            for k in range(len(node.children)):
                if k % node.value == 0:
                    row = self.owned(new("UIStackView"))
                    _ = msg(row, "setAxis:", 0)
                    _ = msg(row, "setDistribution:", 1)  # fill equally
                    _ = msg(row, "setSpacing:", Float64(node.spacing))
                    _ = msg(w, "addArrangedSubview:", row)
                _ = msg(row, "addArrangedSubview:", self.build(node.children[k], self_addr))
            shown = w
        elif node.kind == LAZYLIST:
            w = self.owned(msg(msg(cls("UITableView"), "alloc"), "initWithFrame:style:", Float64(0), Float64(0), Float64(340), Float64(node.size), 2))  # inset grouped
            _ = msg(w, "registerClass:forCellReuseIdentifier:", cls("UITableViewCell"), ns_string("row"))
            _ = msg(w, "setRowHeight:", Float64(node.spacing))
            _ = msg(w, "setTag:", tag_for(self_addr, i))
            _ = msg(w, "setDataSource:", self.target)  # rows are asked for as they scroll into view
            _ = msg(w, "setDelegate:", self.target)
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(340))
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
            shown = w
        elif node.kind == BOARD:
            # A scroll view over a content view where every child sits at its own place; a child with a header
            # drags by a pan (the Board's on_move), as on the other hosts.
            w = self.owned(new("UIScrollView"))
            var content = self.owned(new("UIView"))
            _ = msg(content, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(w, "addSubview:", content)
            var inner = msg(w, "contentLayoutGuide")
            for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                _ = msg(msg(msg(content, anchor), "constraintEqualToAnchor:", msg(inner, anchor)), "setActive:", 1)
            constrain(content, "widthAnchor", Float64(node.spacing))
            constrain(content, "heightAnchor", Float64(node.size))
            for k in range(len(node.children)):
                var c = node.children[k]
                var cn = self.rt.shown.nodes[c].copy()  # (copy: building the child mutates self)
                var child = self.build(c, self_addr)
                _ = msg(child, "setTranslatesAutoresizingMaskIntoConstraints:", 1)
                _ = msg(child, "setFrame:", Float64(cn.x), Float64(cn.y), Float64(cn.w), Float64(cn.h))
                _ = msg(child, "setTag:", tag_for(self_addr, c))
                _ = msg(content, "addSubview:", child)
                if node.msg != 0:  # on_move: drag it by its top (the header strip)
                    var pan = self.owned(msg(msg(cls("UIPanGestureRecognizer"), "alloc"), "initWithTarget:action:", self.target, sel("boardPan:")))
                    _ = msg(pan, "setMaximumNumberOfTouches:", 1)
                    _ = msg(child, "addGestureRecognizer:", pan)
            if not sized:
                prefer(w, "widthAnchor", Float64(min(node.spacing, 760)))
            if not node.sized_height():
                prefer(w, "heightAnchor", Float64(min(node.size, 480)))
            shown = w
        elif node.kind == OVERLAY:
            w = self.owned(new("UIView"))
            for k in range(len(node.children)):
                var c = node.children[k]
                var child = self.build(c, self_addr)
                _ = msg(child, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
                _ = msg(w, "addSubview:", child)
                if k == 0:  # the base fills the overlay
                    for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                elif self.rt.shown.nodes[c].fills and self.rt.shown.nodes[c].grows:  # a layer that covers the whole overlay (.fill().grow(): the Stage's TV box), as GTK's (D-7893)
                    for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                elif self.rt.shown.nodes[c].x == STRETCH:  # a band (.pin(STRETCH, START or END)): the whole width at an edge, no margin (mojoui.stage's TV, D-6711)
                    for anchor in ["leadingAnchor", "trailingAnchor", "bottomAnchor" if self.rt.shown.nodes[c].y == END else "topAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(w, anchor)), "setActive:", 1)
                else:  # an island: pinned to an edge or corner, 12 pt in
                    var pin = self.rt.shown.nodes[c].copy()
                    if self.skinned:
                        _ = msg(child, "setBackgroundColor:", ui_color(self.pal.card))
                        _ = msg(msg(child, "layer"), "setCornerRadius:", Float64(6))
                        _ = msg(child, "setLayoutMargins:", Float64(6), Float64(10), Float64(6), Float64(10))
                        _ = msg(child, "setLayoutMarginsRelativeArrangement:", 1)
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
            shown = w
        elif node.kind == MENUBAR:
            w = self.owned(new("UIStackView"))  # a row of menu buttons (an iPad has no system menu bar of its own to fill)
            _ = msg(w, "setAxis:", 0)
            _ = msg(w, "setSpacing:", Float64(2))
            _ = msg(w, "setAlignment:", 3)
            for c in node.children:
                _ = msg(w, "addArrangedSubview:", self.build(c, self_addr))
            _ = msg(w, "addArrangedSubview:", self.owned(flexible_spacer(False)))
            shown = w
        elif node.kind == MENU and node.style == 0:  # a menu in the bar: a button showing a UIMenu of its items
            var config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
            _ = msg(config, "setTitle:", ns_string(node.text))
            if self.skinned:
                _ = msg(config, "setBaseForegroundColor:", ui_color(self.pal.chrome_ink))
            w = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
            _ = msg(w, "setMenu:", msg(cls("UIMenu"), "menuWithTitle:children:", ns_string(""), self.menu_items(node.children, self_addr)))
            _ = msg(w, "setShowsMenuAsPrimaryAction:", 1)
            for c in node.children:  # (items keep their nodes for shortcuts and reports; nothing to lay out)
                self.widgets[c] = 0
            shown = w
        elif node.kind == MENU:  # a context menu: a popover of its items at the right-click point (D-158)
            self.floating_controller(i, self.item_rows(node.children, self_addr), self_addr)
            w = self.owned(new("UIView"))  # nothing in the layout itself
            shown = w
        elif node.kind == ITEM:
            w = self.owned(new("UIView"))  # (built by its menu: see MENU)
            shown = w
        elif node.kind == POPOVER:
            var column = self.owned(new("UIStackView"))
            _ = msg(column, "setAxis:", 1)
            _ = msg(column, "setSpacing:", Float64(8))
            _ = msg(column, "setAlignment:", 1)
            if node.hint != "":
                var head = self.owned(label(node.hint, HEADLINE))
                _ = msg(head, "setTextAlignment:", 0)
                _ = msg(column, "addArrangedSubview:", head)
            for c in node.children:
                _ = msg(column, "addArrangedSubview:", self.build(c, self_addr))
            self.floating_controller(i, column, self_addr)
            w = self.owned(new("UIView"))
            shown = w
        elif node.kind == DIALOG:
            var column = self.owned(new("UIStackView"))
            _ = msg(column, "setAxis:", 1)
            _ = msg(column, "setSpacing:", Float64(12))
            _ = msg(column, "setAlignment:", 0)
            var head = self.owned(new("UIStackView"))
            _ = msg(head, "setAxis:", 0)
            _ = msg(head, "setAlignment:", 3)
            var title = self.owned(label(node.text, HEADLINE))
            _ = msg(title, "setTextAlignment:", 0)
            _ = msg(head, "addArrangedSubview:", title)
            _ = msg(head, "addArrangedSubview:", self.owned(flexible_spacer(False)))
            var close_config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
            _ = msg(close_config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string("xmark")))
            var close = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", close_config, 0)
            _ = msg(close, "setAccessibilityLabel:", ns_string("Close"))
            _ = msg(close, "setTag:", tag_for(self_addr, i))
            _ = msg(close, "addTarget:action:forControlEvents:", self.target, sel("closeOverlay:"), TOUCH_UP_INSIDE)
            _ = msg(head, "addArrangedSubview:", close)
            _ = msg(column, "addArrangedSubview:", head)
            for c in node.children:
                _ = msg(column, "addArrangedSubview:", self.build(c, self_addr))
            self.floating_controller(i, column, self_addr)
            w = self.owned(new("UIView"))
            shown = w
        elif node.kind == TOAST:
            if self.toast != 0 and self.toast_text == node.text:  # the same toast, still up: keep it
                _ = msg(self.toast, "setTag:", tag_for(self_addr, i))
            else:
                if self.toast != 0:
                    _ = msg(self.toast, "removeFromSuperview")
                self.toast = make_toast(node.text, node.options[0] if len(node.options) > 0 else String(""), tag_for(self_addr, i), self.target, self.pal)
                self.toast_text = node.text
                _ = msg(self.window, "addSubview:", self.toast)
                _ = msg(msg(msg(self.toast, "centerXAnchor"), "constraintEqualToAnchor:", msg(self.window, "centerXAnchor")), "setActive:", 1)
                _ = msg(msg(msg(self.toast, "bottomAnchor"), "constraintEqualToAnchor:constant:", msg(msg(self.window, "safeAreaLayoutGuide"), "bottomAnchor"), Float64(-24)), "setActive:", 1)
                _ = msg(self.target, "performSelector:withObject:afterDelay:", sel("toastTimeout:"), ns_number(tag_for(self_addr, i)), Float64(node.size if node.size > 0 else 6))
            self.toast_claimed = True
            self.widgets[i] = self.toast
            w = self.owned(new("UIView"))
            shown = w
        elif node.kind == SPACER:
            w = self.owned(new("UIView"))
            shown = w
        elif node.kind == SCROLL:
            w = self.owned(new("UIScrollView"))
            if node.hint != "" and self.keep_scroll == 0:  # (goal 92: Scroll(keep=…): where it is scrolled to outlives a rebuild under its name)
                self.keep_scroll = w
                self.keep_key = node.hint
            _ = msg(w, "setDelaysContentTouches:", 0)  # (a press on a drawn control inside starts at once, not ~150 ms later; Soak Mission × omxcode)
            var content = self.build(node.children[0], self_addr)
            _ = msg(content, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
            _ = msg(w, "addSubview:", content)
            var inner = msg(w, "contentLayoutGuide")
            for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                _ = msg(msg(msg(content, anchor), "constraintEqualToAnchor:", msg(inner, anchor)), "setActive:", 1)
            var frame = msg(w, "frameLayoutGuide")
            _ = msg(msg(msg(content, "widthAnchor"), "constraintEqualToAnchor:", msg(frame, "widthAnchor")), "setActive:", 1)
            if not node.sized_height():
                constrain(w, "heightAnchor", Float64(node.size))
            if not sized:  # (the app sized it: its settings decide)
                prefer(w, "widthAnchor", Float64(320))
            shown = w
        else:
            w = self.owned(new("UIStackView"))
            var vertical = node.kind == VSTACK
            _ = msg(w, "setAxis:", 1 if vertical else 0)
            # align → UIStackView alignment: fill 0, leading/top 1, centre 3, trailing/bottom 4
            var align = 3
            if node.align_items == START:
                align = 1
            elif node.align_items == END:
                align = 4
            elif node.align_items == STRETCH:
                align = 0
            _ = msg(w, "setAlignment:", align)
            _ = msg(w, "setSpacing:", Float64(node.spacing))
            if node.pad_v != 0 or node.pad_h != 0:  # padding = the stack's own layout margins
                _ = msg(w, "setLayoutMargins:", Float64(node.pad_v), Float64(node.pad_h), Float64(node.pad_v), Float64(node.pad_h))
                _ = msg(w, "setLayoutMarginsRelativeArrangement:", 1)
            var own = self.role(i)
            var card_role = self.look_roles.get("card", -1) if self.skinned and vertical and node.style == CARD else -1
            if own >= 0 and self.boxed(own):  # (goal 90: a tagged stack paints its role: a card, a pass, a pill's box)
                self.paint_role(w, own, node.pad_v == 0 and node.pad_h == 0)
            elif card_role >= 0:  # a Card() as the theme's card (Card pads itself)
                self.paint_role(w, card_role, False)
            elif vertical and node.style != 0:  # a Card: a raised panel (tinted for a warning or a success)
                var tint = self.pal.card if self.skinned else UInt32(0)
                if node.style == CARD_WARN:
                    tint = mix(self.pal.card, self.pal.warn, 0.09)
                elif node.style == CARD_GOOD:
                    tint = mix(self.pal.card, self.pal.good, 0.08)
                _ = msg(w, "setBackgroundColor:", ui_color(tint) if self.skinned else msg(cls("UIColor"), "secondarySystemBackgroundColor"))
                _ = msg(msg(w, "layer"), "setCornerRadius:", Float64(6 if self.skinned else 12))
                if node.pad_v == 0 and node.pad_h == 0:
                    _ = msg(w, "setLayoutMargins:", Float64(12), Float64(14), Float64(12), Float64(14))
                    _ = msg(w, "setLayoutMarginsRelativeArrangement:", 1)
            if self.skinned and node.name == "toolbar" or node.name == "status-bar" or node.name == "menubar":  # the chrome band
                if self.skinned:
                    _ = msg(w, "setBackgroundColor:", ui_color(self.pal.chrome))
            var grows = False
            var spacers = False
            var growers = 0
            for c in node.children:
                grows = grows or self.rt.shown.nodes[c].grows
                spacers = spacers or self.rt.shown.nodes[c].kind == SPACER
                growers += 1 if self.rt.shown.nodes[c].grows else 0
            var inset_h = Float64(2 * node.pad_h)  # (what a filled child gives up across the stack: its own padding, or its role's)
            var inset_v = Float64(2 * node.pad_v)
            if own >= 0 and self.boxed(own) and node.pad_v == 0 and node.pad_h == 0 and self.look.surfaces[own].pad_top >= 0:
                ref rs = self.look.surfaces[own]
                inset_h = Float64((rs.pad_left if rs.pad_left >= 0 else rs.pad_x) + (rs.pad_right if rs.pad_right >= 0 else rs.pad_x))
                inset_v = Float64(rs.pad_top + rs.pad_bottom)
            if node.justify_items == BETWEEN:
                _ = msg(w, "setDistribution:", 3)  # UIStackViewDistributionEqualSpacing
            else:
                _ = msg(w, "setDistribution:", 0)  # fill: the lowest-hugging view takes the free space
            var lead = 0
            if (node.justify_items == CENTER or node.justify_items == END) and not grows:  # a growing child takes it all
                lead = self.owned(flexible_spacer(vertical))
                _ = msg(w, "addArrangedSubview:", lead)
            for c in node.children:
                var child = self.build(c, self_addr)
                ref cn = self.rt.shown.nodes[c]
                if cn.grows and not vertical and growers == 1 and (cn.kind == BUTTON or cn.kind == TEXT or cn.kind == PARAGRAPH):
                    # (goal 90) a row's growing words go in a plain holder view: UIStackView caps every wrapping text it holds at
                    # 1/N of the row ('UISV-text-width-disambiguation', priority 952), so a title beside a time and a tag stayed
                    # at a third of its row however much room was free (the layout: step showed the cap)
                    # (several growers keep UIStackView's own sharing: its 1/N caps are what make a tab bar's tabs equal)
                    var holder = self.owned(new("UIView"))
                    _ = msg(child, "setContentCompressionResistancePriority:forAxis:", Float32(740), 0)  # (the grower wraps before its neighbours squeeze)
                    _ = msg(child, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
                    _ = msg(holder, "addSubview:", child)
                    for anchor in ["topAnchor", "bottomAnchor", "leadingAnchor", "trailingAnchor"]:
                        _ = msg(msg(msg(child, anchor), "constraintEqualToAnchor:", msg(holder, anchor)), "setActive:", 1)
                    child = holder
                _ = msg(w, "addArrangedSubview:", child)
                if cn.grows:  # flex-grow: lowest hugging priority along the stack
                    _ = msg(child, "setContentHuggingPriority:forAxis:", Float32(1), 1 if vertical else 0)
                    if not vertical and growers == 1:  # (goal 90) the one grower of a row takes the free room: a weak pull to the row's
                        # width (above its hugging, below everything else). UIKit kept a row's title button at its own 99 pt and
                        # stretched a tag or an icon beside it instead
                        var pull = msg(msg(child, "widthAnchor"), "constraintEqualToAnchor:", msg(w, "widthAnchor"))
                        _ = msg(pull, "setPriority:", Float32(2))
                        _ = msg(pull, "setActive:", 1)
                elif not vertical and cn.kind != SPACER and (grows or spacers) and cn.w == 0:
                    # (goal 90) a row's other children keep their own width, the free room going to what grows or a spacer:
                    # a weak pull to zero (above the default hugging, below content compression). Without it UIKit stretched a
                    # kind's tag or an icon across a row while the title beside it wrapped
                    var hug = msg(msg(child, "widthAnchor"), "constraintEqualToConstant:", Float64(0))
                    _ = msg(hug, "setPriority:", Float32(260))
                    _ = msg(hug, "setActive:", 1)
                # stretch across: the stack minus its padding. A Scroll spans its column too, as on GTK and the web (D-502): it
                # sat at its preferred 320 pt in the middle of a 402 pt phone, its content with it (goal 84, D-9009)
                if (cn.fills or (vertical and cn.kind == SCROLL and cn.w == 0 and cn.max_w == 0)) and node.align_items != STRETCH:
                    var side = "widthAnchor" if vertical else "heightAnchor"
                    var inset = inset_h if vertical else inset_v
                    _ = msg(msg(msg(child, side), "constraintEqualToAnchor:constant:", msg(w, side), -inset), "setActive:", 1)
            if node.justify_items == CENTER and not grows:
                var trail = self.owned(flexible_spacer(vertical))
                _ = msg(w, "addArrangedSubview:", trail)
                var side = "heightAnchor" if vertical else "widthAnchor"
                _ = msg(msg(msg(trail, side), "constraintEqualToAnchor:", msg(lead, side)), "setActive:", 1)
            elif node.justify_items == START and not grows:
                _ = msg(w, "addArrangedSubview:", self.owned(flexible_spacer(vertical)))
            shown = w
        self.widgets[i] = w
        return self.apply_layout(i, shown)

    def apply_layout(self, i: Int, shown: Int) -> Int:
        """Maps node i's own sizes (and, for non-stacks, padding) onto Auto Layout; returns what goes in the parent."""
        ref node = self.rt.shown.nodes[i]
        var outer = shown
        if node.hidden:  # (.hidden(): in the tree, not drawn; a UIStackView leaves a hidden view out, D-7601)
            _ = msg(shown, "setHidden:", 1)
        if node.tip != "" and self.widgets[i] != 0:  # a tooltip for the pointer (iPad with a trackpad or mouse)
            var tip = self.owned(msg(msg(cls("UIToolTipInteraction"), "alloc"), "initWithDefaultToolTip:", ns_string(node.tip)))
            _ = msg(self.widgets[i], "addInteraction:", tip)
        var spoken = explicit_name(node)  # (mojoui.a11y: what VoiceOver says when the control's own words don't)
        if spoken != "" and self.widgets[i] != 0:
            if node.kind == CANVAS or node.kind == IMAGE:  # (an image view isn't an accessibility element until asked)
                _ = msg(self.widgets[i], "setIsAccessibilityElement:", 1)
                _ = msg(self.widgets[i], "setAccessibilityTraits:", 4)  # UIAccessibilityTraitImage
            _ = msg(self.widgets[i], "setAccessibilityLabel:", ns_string(spoken))
        var is_stack = node.kind == VSTACK or node.kind == HSTACK
        if (node.pad_v != 0 or node.pad_h != 0) and not is_stack:  # wrap a leaf in a padded stack
            outer = self.owned(new("UIStackView"))
            _ = msg(outer, "setLayoutMargins:", Float64(node.pad_v), Float64(node.pad_h), Float64(node.pad_v), Float64(node.pad_h))
            _ = msg(outer, "setLayoutMarginsRelativeArrangement:", 1)
            _ = msg(outer, "addArrangedSubview:", shown)
        if node.w != 0:
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintEqualToConstant:", Float64(node.w)), "setActive:", 1)
        if node.h != 0:
            _ = msg(msg(msg(outer, "heightAnchor"), "constraintEqualToConstant:", Float64(node.h)), "setActive:", 1)
        if node.min_w != 0:
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintGreaterThanOrEqualToConstant:", Float64(node.min_w)), "setActive:", 1)
        if node.max_w != 0:
            _ = msg(msg(msg(outer, "widthAnchor"), "constraintLessThanOrEqualToConstant:", Float64(node.max_w)), "setActive:", 1)
        if node.hidden and outer != shown:  # (the padded or sized wrapper is what the parent stack holds: it hides too, review round 1)
            _ = msg(outer, "setHidden:", 1)
        return outer

    def show(mut self, self_addr: Int):
        # (goal 92) The old screen's views go on the run-loop turn after this one: never while a control's own action is still
        # running (a tap that rebuilds the screen), and never kept forever (before goal 92 every rebuild kept a whole screen).
        var kept_key = self.keep_key  # (Scroll(keep=…): where the old screen was scrolled to, under its name)
        var kept_y = -1.0e9
        if self.keep_scroll != 0:
            kept_y = msg[CGPoint](self.keep_scroll, "contentOffset").y
        self.keep_scroll = 0
        self.keep_key = ""
        if self.root != 0:
            _ = msg(self.root, "removeFromSuperview")
        var old_made = self.made
        self.made = new("NSMutableArray")
        var has_alert = False
        for n in self.rt.shown.nodes:
            if n.kind == ALERT:
                has_alert = True
        var root_vc = msg(self.window, "rootViewController")
        if not has_alert and root_vc != 0 and is_alert(msg(root_vc, "presentedViewController")):
            _ = msg(root_vc, "dismissViewControllerAnimated:completion:", 1, 0)  # our alert left the view
        if self.floating != 0:  # the previous screen's popover, context menu or dialog goes with it
            var old = self.floating
            self.floating = 0
            self.floating_node = -1
            if msg(old, "presentingViewController") != 0:
                _ = msg(old, "dismissViewControllerAnimated:completion:", 1, 0)
        self.widgets = List[Int](length=len(self.rt.shown.nodes), fill=0)  # 0 = nil: patches become no-ops
        self.extras = List[Int](length=len(self.rt.shown.nodes), fill=0)
        var theme = self.rt.app.theme()
        if theme.key() != self.theme_key:  # Settings → Appearance: the skin switches live (D-156)
            self.theme_key = theme.key()
            self.pal = theme.palette.copy()
            self.skinned = theme.paint_native
            self.look = theme.look.copy()
            self.look_roles = build_surface_index(self.look)
        self.parents = List[Int](length=len(self.rt.shown.nodes), fill=-1)
        for k in range(len(self.rt.shown.nodes)):
            for c in self.rt.shown.nodes[k].children:
                if 0 <= c < len(self.parents):
                    self.parents[c] = k
        self.rounds = List[Tuple[Int, Int]]()
        if self.skinned:
            _ = msg(self.view, "setBackgroundColor:", ui_color(self.pal.page))
            _ = msg(self.window, "setOverrideUserInterfaceStyle:", 2 if self.pal.dark else 1)
            _ = msg(self.window, "setTintColor:", ui_color(self.pal.accent))
        self.canvases = List[AppleCanvas]()
        if self.link != 0:
            _ = msg(self.link, "invalidate")
            self.link = 0
        if len(self.rt.shown.nodes) >= (1 << NODE_BITS):
            self.root = self.owned(label("Too many items to show (limit 65,535).", 0))  # no stale controls left to use
        else:
            self.root = self.build(0, self_addr)
        _ = msg(self.view, "addSubview:", self.root)
        if self.rt.shown.nodes[0].grows or self.rt.shown.nodes[0].fills:  # the screen fills the safe area
            pin_edges(self.root, self.view)
        else:
            pin_center(self.root, self.view)
        _ = msg(self.view, "layoutIfNeeded")  # (the rounded roles' corners need their sizes: also after every later layout)
        self.fix_rounds()
        if self.keep_scroll != 0 and self.keep_key == kept_key and kept_y > -1.0e8:  # (goal 92: the same Scroll(keep=…) name: its place kept)
            self.scroll_to(kept_y, "kept")
        elif self.keep_scroll != 0 and len(self.steps) > 0 and self.keep_key != kept_key:  # (a new name: a new page, from the top)
            self.test_say("SCROLL: top " + self.keep_key)
        if old_made != 0:  # (the old screen's views: performSelector keeps the array until the next turn, then it empties)
            var later = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
            _ = msg(old_made, "performSelector:withObject:afterDelay:inModes:", sel("removeAllObjects"), 0, Float64(0), later)
            _ = msg(old_made, "release")
        if self.toast != 0 and not self.toast_claimed:  # the new screen has no toast: the old one goes
            _ = msg(self.toast, "removeFromSuperview")
            self.toast = 0
            self.toast_text = ""
        self.toast_claimed = False
        # the screen's shortcuts: one UIKeyCommand per menu item that declares one (the root controller returns them)
        var commands = msg(cls("NSMutableArray"), "array")
        for k in range(len(self.rt.shown.nodes)):
            ref n = self.rt.shown.nodes[k]
            if n.kind == ITEM and len(n.options) > 0 and n.value & DISABLED == 0 and n.msg != 0:
                var parts = shortcut_parts(n.options[0])
                var input = key_input(parts[0])
                if input == 0:
                    continue
                var command = msg(cls("UIKeyCommand"), "commandWithTitle:image:action:input:modifierFlags:propertyList:",
                                  ns_string(n.text), 0, sel("shortcut:"), input, parts[1], ns_number(tag_for(self_addr, k)))
                _ = msg(commands, "addObject:", command)
        # (retained: UIKit asks for keyCommands after the autorelease pool that made this array has drained; upstream kept
        # the autoreleased array and the first real launch, on the iOS 27 simulator, died in objc_retain. Soak Mission × omxcode)
        if self.commands != 0:
            _ = msg(self.commands, "release")
        self.commands = msg(commands, "retain")
        if len(self.canvases) > 0:  # one display link ticks every canvas
            self.link = msg(cls("CADisplayLink"), "displayLinkWithTarget:selector:", self.canvases[0].view, sel("canvasFrame:"))
            _ = msg(self.link, "addToRunLoop:forMode:", msg(cls("NSRunLoop"), "mainRunLoop"), common_modes_constant())  # (by the constant's address, D-8060; never run on an iPhone)
        if 0 <= self.focus < len(self.widgets) and self.rt.shown.nodes[self.focus].kind == FIELD:
            # Keep the keyboard up on the new field, on the next run-loop turn (after
            # UIKit has finished with the old field).
            _ = msg(self.widgets[self.focus], "performSelector:withObject:afterDelay:", sel("becomeFirstResponder"), 0, Float64(0))
        self.focus = -1

    def scroll_to(mut self, y: Float64, why: String):
        """(goal 92) The keyed Scroll to `y` points down (held between its top and its end; contentOffset, no animation)."""
        var w = self.keep_scroll
        if w == 0:
            return
        var size = msg[CGPoint](w, "contentSize")  # (a CGSize: two doubles, read as a point)
        var bounds = msg[CGRect](w, "bounds")
        var inset = msg[CGRect](w, "adjustedContentInset")  # (UIEdgeInsets top, left, bottom, right: four doubles)
        var top = -inset.x
        var most = max(size.y + inset.width - bounds.height, top)
        var at = min(max(y, top), most)
        _ = msg(w, "setContentOffset:animated:", Float64(0), at, 0)
        if len(self.steps) > 0 and (why != "kept" or at > top + 0.5):  # (a test: what moved; a rebuild at the top says nothing)
            self.test_say("SCROLL: " + why + " " + self.keep_key + " y=" + String(Int(at + 0.5)) + " max=" + String(Int(most + 0.5)))

    def schedule_effects(mut self, self_addr: Int):
        """(Soak Mission × omxcode, ported from the AppKit host) One delayed call (effectsDue:) for when the runtime next
        has an HTTP reply or a timer tick to hand over (Runtime.wake_in); an earlier need cancels a later one. Upstream's
        UIKit host never polled the runtime, so App.every and mojoui.http never answered on an iPhone."""
        var now = now_ns() // 1000
        var w = self.rt.wake_in(now)
        if w < 0 or (self.fx_due >= 0 and self.fx_due <= now + w):
            return
        if self.fx_due >= 0:
            _ = msg(cls("NSObject"), "cancelPreviousPerformRequestsWithTarget:selector:object:", self.target, sel("effectsDue:"), ns_number(self_addr))
        self.fx_due = now + w
        # (in the common modes: a plain afterDelay: runs only in the default mode, so replies and ticks would wait while a
        # scroll view tracks a finger, and the app's body is a Scroll)
        var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
        _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("effectsDue:"), ns_number(self_addr), Float64(w) / 1e6, modes)

    def top_controller(self) -> Int:
        var vc = msg(self.window, "rootViewController")
        while vc != 0 and msg(vc, "presentedViewController") != 0:
            vc = msg(vc, "presentedViewController")
        return vc

    def ask(mut self, a: SystemAsk, self_addr: Int):
        """(Soak Mission × omxcode) The system asks an app makes (mojoui.systemask) with UIKit's own: the share sheet
        (UIActivityViewController over the file, e.g. a PNG for Instagram Stories or Photos) and the taptic engine
        (UIImpactFeedbackGenerator / UINotificationFeedbackGenerator). Pick/save/print aren't built for iPhone yet: the
        app hears why."""
        print("ASK: " + a.line(), flush=True)  # (as GTK and AppKit print it)
        if a.kind == ASK_HAPTIC:
            if a.title == "success" or a.title == "warning" or a.title == "error":
                var n = new("UINotificationFeedbackGenerator")
                _ = msg(n, "notificationOccurred:", 0 if a.title == "success" else (1 if a.title == "warning" else 2))
                _ = msg(n, "release")
            else:
                var style = 2 if a.title == "heavy" else (1 if a.title == "medium" else 0)  # UIImpactFeedbackStyle
                var g = msg(msg(cls("UIImpactFeedbackGenerator"), "alloc"), "initWithStyle:", style)
                _ = msg(g, "impactOccurred")
                _ = msg(g, "release")
            return
        if a.kind == ASK_SHARE:
            var exists = msg[Int8](msg(cls("NSFileManager"), "defaultManager"), "fileExistsAtPath:", ns_string(a.path))
            if exists == 0:  # (an empty sheet otherwise; the app hears why)
                self.answer(a.msg, "no such file: " + a.path, self_addr)
                return
            var url = msg(cls("NSURL"), "fileURLWithPath:", ns_string(a.path))
            var items = msg(cls("NSArray"), "arrayWithObject:", url)
            var sheet = msg(msg(cls("UIActivityViewController"), "alloc"), "initWithActivityItems:applicationActivities:", items, 0)
            var pop = msg(sheet, "popoverPresentationController")  # (an iPad shows it as a popover: it needs an anchor)
            if pop != 0:
                _ = msg(pop, "setSourceView:", self.view)
                var b = msg[CGRect](self.view, "bounds")
                _ = msg(pop, "setSourceRect:", b.width / 2, b.height - 80, Float64(1), Float64(1))
            var top = self.top_controller()
            if top == 0:
                _ = msg(sheet, "release")
                self.answer(a.msg, "no window to show it on", self_addr)
                return
            # (answered from the presentation's completion: a share sheet presents asynchronously, once its remote view is ready,
            # so presentedViewController is still empty here; a refused presentation never completes: shareTimeout: answers it)
            if self.share_msg != 0:  # (a share still waiting: displaced, it hears so rather than nothing)
                var waiting = self.share_msg
                self.share_msg = 0
                self.answer(waiting, "couldn't be shown now", self_addr)
            self.share_msg = a.msg
            self.share_ns = Int(now_ns())
            var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
            _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("shareTimeout:"), ns_number(self_addr), Float64(5), modes)
            _ = msg(top, "presentViewController:animated:completion:", sheet, 1, self.presented)
            _ = msg(sheet, "release")  # (presenting retains it; ours came from alloc/init)
            return
        if a.kind == ASK_FULLSCREEN:
            return
        if a.kind == ASK_LOCATE:
            self.locate(a.msg, self_addr)
            return
        if a.kind == ASK_OPEN_URL:
            self.open_url(a, self_addr)
            return
        if a.kind == ASK_COPY:  # (goal 92: UIPasteboard; writing never asks the person, reading another app's words would)
            var board = msg(cls("UIPasteboard"), "generalPasteboard")
            _ = msg(board, "setString:", ns_string(a.title))
            var has = msg[Int8](board, "hasStrings") != 0
            print("COPY: " + ("on the clipboard " if has else "refused ") + String(a.title.byte_length()) + " bytes", flush=True)
            self.answer(a.msg, "copied" if has else "the clipboard refused it", self_addr)
            return
        if a.kind == ASK_NOTIFY or a.kind == ASK_UNNOTIFY:
            self.notify(a, self_addr)
            return
        self.answer(a.msg, "not on iPhone yet: " + a.kind_name(), self_addr)

    # ---------- sys.open_url, sys.schedule_notify (goal 92) ----------

    def open_url(mut self, a: SystemAsk, self_addr: Int):
        """UIApplication's openURL:options:completionHandler: (a page, a call, Maps: a geo: link becomes Apple Maps' https one); its
        completion answers. MOJOUI_ASK_DRY=1 opens nothing (a test run stays in the app)."""
        var link = maps_link(a.title, True)
        var url = msg(cls("NSURL"), "URLWithString:", ns_string(link))
        if url == 0:
            print("OPEN_URL: not a link " + a.title, flush=True)
            self.answer(a.msg, "not a link", self_addr)
            return
        if env_text("MOJOUI_ASK_DRY") == "1":
            print("OPEN_URL: dry " + link, flush=True)
            self.answer(a.msg, "opened (dry run)", self_addr)
            return
        if self.open_block == 0:
            self.open_block = data_block(on_url_opened[Self.A], "v12@?0B8", self_addr)  # void (^)(BOOL success)
        self.open_msg = a.msg
        print("OPEN_URL: asked " + link, flush=True)
        _ = msg(msg(cls("UIApplication"), "sharedApplication"), "openURL:options:completionHandler:", url, msg(cls("NSDictionary"), "dictionary"), self.open_block)

    def notify(mut self, a: SystemAsk, self_addr: Int):
        """UNUserNotificationCenter (loaded on the first ask, as CoreLocation is): the person is asked once (the system's own
        dialog; MOJOUI_NOTIFY_PROVISIONAL=1 asks for quiet provisional delivery, which needs no dialog: the Simulator's checks), then
        each ask is a request with a time-interval trigger; the same id replaces it. A notification that arrives while the app is
        open is shown as a banner too (willPresentNotification:)."""
        if self.notify_center == 0:
            if cls("UNUserNotificationCenter") == 0:
                var path = String("/System/Library/Frameworks/UserNotifications.framework/UserNotifications")
                _ = cfunc("dlopen", Int(path.as_c_string_span().ptr()), 2)  # RTLD_NOW
                _ = path  # (keep-alive: read by address)
            if cls("UNUserNotificationCenter") == 0:
                self.answer(a.msg, "no notifications on this device", self_addr)
                return
            self.notify_center = msg(cls("UNUserNotificationCenter"), "currentNotificationCenter")
            _ = msg(self.notify_center, "setDelegate:", self.target)
            self.notify_auth = data_block(on_notify_auth[Self.A], "v24@?0B8@16", self_addr)  # void (^)(BOOL granted, NSError *error)
            self.notify_added = global_block(on_notify_added, "v16@?0@8")  # void (^)(NSError *error): one block for every request
            self.notify_pending = global_block(on_notify_pending, "v16@?0@8")  # void (^)(NSArray<UNNotificationRequest *> *)
        if a.kind == ASK_UNNOTIFY:
            var id = a.notify_id()
            if id == "":
                _ = msg(self.notify_center, "removeAllPendingNotificationRequests")
            else:
                _ = msg(self.notify_center, "removePendingNotificationRequestsWithIdentifiers:", msg(cls("NSArray"), "arrayWithObject:", ns_string(id)))
            print("NOTIFY: cancelled " + (id if id != "" else "all"), flush=True)
            return
        if self.notify_state == 2:
            self.add_notify(a, 0)
            self.answer(a.msg, "scheduled", self_addr)
            return
        if self.notify_state == 3:
            self.answer(a.msg, "notifications are off for this app", self_addr)
            return
        self.notify_queue.append(a.copy())
        self.notify_queued_ns.append(Int(now_ns()))
        if self.notify_state == 0:
            self.notify_state = 1
            var provisional = env_text("MOJOUI_NOTIFY_PROVISIONAL") == "1"
            print("NOTIFY: asking permission" + (" (provisional)" if provisional else ""), flush=True)
            _ = msg(self.notify_center, "requestAuthorizationWithOptions:completionHandler:", 7 | (64 if provisional else 0), self.notify_auth)  # alert, sound, badge (| provisional)

    def add_notify(mut self, a: SystemAsk, waited_ns: Int):
        var content = msg(msg(cls("UNMutableNotificationContent"), "alloc"), "init")  # (released below: the request keeps its copy)
        _ = msg(content, "setTitle:", ns_string(a.title))
        _ = msg(content, "setBody:", ns_string(a.path))
        _ = msg(content, "setSound:", msg(cls("UNNotificationSound"), "defaultSound"))
        var delay = max(Float64(a.notify_delay()) - Float64(waited_ns) / 1e9, 1.0)  # (a time-interval trigger needs > 0)
        var trigger = msg(cls("UNTimeIntervalNotificationTrigger"), "triggerWithTimeInterval:repeats:", delay, 0)
        var request = msg(cls("UNNotificationRequest"), "requestWithIdentifier:content:trigger:", ns_string(a.notify_id()), content, trigger)
        _ = msg(self.notify_center, "addNotificationRequest:withCompletionHandler:", request, self.notify_added)
        _ = msg(content, "release")
        print("NOTIFY: scheduled " + a.notify_id() + " in " + String(Int(delay + 0.5)) + "s", flush=True)

    def notify_granted(mut self, granted: Bool, self_addr: Int):
        """The person's answer (on the main thread): the waiting asks are scheduled, or hear why not."""
        self.notify_state = 2 if granted else 3
        print("NOTIFY: permission " + ("granted" if granted else "refused"), flush=True)
        var queue = self.notify_queue.copy()
        var since = self.notify_queued_ns.copy()
        self.notify_queue = List[SystemAsk]()
        self.notify_queued_ns = List[Int]()
        for k in range(len(queue)):
            if granted:
                self.add_notify(queue[k], Int(now_ns()) - since[k])
            self.answer(queue[k].msg, "scheduled" if granted else "notifications are off for this app", self_addr)

    # ---------- sys.locate: CoreLocation (goal 89, D-9205) ----------
    # One CLLocationManager per host, made on the first ask, the scene delegate its delegate (it carries the host's address as
    # an associated object). Authorization when in use: asked when not yet determined (the Info.plist's
    # NSLocationWhenInUseUsageDescription is the reason shown), refused → "location permission denied"; granted → one
    # requestLocation, whose locationManager:didUpdateLocations: or :didFailWithError: answers. 20 s without either: why not.
    # CoreLocation isn't linked into the app: it's loaded (dlopen through dlsym) on the first ask, so apps that never ask
    # don't carry it and the iPhone binary's imports don't change.

    def locate(mut self, message: Int, self_addr: Int):
        if cls("CLLocationManager") == 0:
            var path = String("/System/Library/Frameworks/CoreLocation.framework/CoreLocation")
            _ = cfunc("dlopen", Int(path.as_c_string_span().ptr()), 2)  # RTLD_NOW
            _ = path  # (keep-alive: read by address)
        if cls("CLLocationManager") == 0:
            self.answer_located(message, "no CoreLocation on this device", 0, self_addr)
            return
        if self.loc_msg != 0:  # (one ask at a time: the waiting one hears so, never nothing)
            var waiting = self.loc_msg
            self.loc_msg = 0
            self.answer_located(waiting, "another location ask took over", 0, self_addr)
        if self.loc_manager == 0:
            self.loc_manager = msg(msg(cls("CLLocationManager"), "alloc"), "init")
            cfunc[NoneType]("objc_setAssociatedObject", self.loc_manager, sel("mojo_host"), ns_number(self_addr), 1)  # RETAIN_NONATOMIC
            _ = msg(self.loc_manager, "setDesiredAccuracy:", Float64(10))  # kCLLocationAccuracyNearestTenMeters
            _ = msg(self.loc_manager, "setDelegate:", self.target)
        self.loc_msg = message
        self.loc_requested = False
        self.loc_ns = Int(now_ns())
        var status = Int(msg[Int32](self.loc_manager, "authorizationStatus"))
        print("LOCATE: asked (authorization " + String(status) + ")", flush=True)
        var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
        _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("locateTimeout:"), ns_number(self_addr), Float64(20), modes)
        self.locate_go(status, self_addr)

    def locate_go(mut self, status: Int, self_addr: Int):
        """The next step for the waiting ask, given CLAuthorizationStatus (0 not determined, 1 restricted, 2 denied, 3 always,
        4 when in use). Also called by locationManagerDidChangeAuthorization:, which CoreLocation sends when the manager is
        made and after the person answers the dialog."""
        if self.loc_msg == 0 or self.loc_requested:
            return
        if status == 0:
            _ = msg(self.loc_manager, "requestWhenInUseAuthorization")
        elif status == 1 or status == 2:
            self.located("location permission denied", False, self_addr)
        else:
            self.loc_requested = True
            _ = msg(self.loc_manager, "requestLocation")

    def located(mut self, text: String, ok: Bool, self_addr: Int):
        var m = self.loc_msg
        self.loc_msg = 0
        self.loc_requested = False
        if m == 0:
            return
        print("LOCATE: " + ("fix " if ok else "failed ") + text, flush=True)
        self.answer_located(m, text, 1 if ok else 0, self_addr)

    def answer_located(mut self, message: Int, text: String, number: Int, self_addr: Int):
        """A locate's answer, always on the next run-loop turn: some are known while the change that asked is still being
        applied (no CoreLocation, a refused permission, a superseded ask), and none may re-enter it or be dropped by the
        answering guard (goal 89 review; Android posts its answers to the looper the same way)."""
        self.later_msgs.append(message)
        self.later_texts.append(text)
        self.later_numbers.append(number)
        var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
        _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("answerLater:"), ns_number(self_addr), Float64(0), modes)

    def answer(mut self, message: Int, text: String, self_addr: Int, number: Int = 0):
        if message == 0 or self.answering:  # (an answer that asks again isn't answered: no endless loop, as on Android)
            return
        self.answering = True
        var d = self.rt.dispatch(Event(message, text, number))
        self.apply(d, self_addr)
        self.answering = False

    # ---------- MOJOUI_TEST: the steps drive UIKit's own host (goal 84 M2, D-9008) ----------
    # GTK's words (tap:Label[@n], pressat:K=fx,fy, liftat:K=fx,fy, holdat:K=fx,fy,ms, wait:ms, shot:/path.png, tags:[prefix],
    # quit), so one step list drives GTK, the web and an iPhone or the Simulator (simctl: SIMCTL_CHILD_MOJOUI_TEST=…). A tap
    # is the button's own action (sendActionsForControlEvents:, as a finger's touch-up-inside); a canvas step enters where
    # touchesBegan:/touchesEnded: enter (PRESS, then RELEASE, plus the tap recognizer's TAP for a lift under 300 ms):
    # synthesizing a UITouch needs private API. After each step, every Text and Button as UIKit shows it now:
    # `VIEW: <kind> <tag> "<words>" x,y wxh` (points, in the window).

    def test_say(self, line: String):
        print(line, flush=True)

    def view_rect(self, w: Int) -> CGRect:
        var b = msg[CGRect](w, "bounds")
        return msg[CGRect](w, "convertRect:toView:", b.x, b.y, b.width, b.height, 0)

    def rect_text(self, r: CGRect) -> String:
        return String(Int(r.x + 0.5)) + "," + String(Int(r.y + 0.5)) + " " + String(Int(r.width + 0.5)) + "x" + String(Int(r.height + 0.5))

    def dump_views(self):
        _ = msg(self.window, "layoutIfNeeded")  # (a screen just rebuilt has no frames until Auto Layout runs)
        for k in range(min(len(self.rt.shown.nodes), len(self.widgets))):
            ref n = self.rt.shown.nodes[k]
            var w = self.widgets[k]
            if w == 0 or (n.kind != TEXT and n.kind != BUTTON):
                continue
            var words = String("")
            if msg[Int8](w, "respondsToSelector:", sel("configuration")) != 0 and msg(w, "configuration") != 0:
                words = from_ns(msg(msg(w, "configuration"), "title"))  # (a configured UIButton's title lives there)
            elif msg[Int8](w, "respondsToSelector:", sel("currentTitle")) != 0:
                words = from_ns(msg(w, "currentTitle"))
            elif msg[Int8](w, "respondsToSelector:", sel("text")) != 0:
                words = from_ns(msg(w, "text"))
            self.test_say("VIEW: " + ("text" if n.kind == TEXT else "button") + " " + (n.name if n.name != "" else "-") + " \"" + words + "\" " + self.rect_text(self.view_rect(w)))
        var shown = msg(msg(self.window, "rootViewController"), "presentedViewController")
        if shown != 0:  # (what UIKit presents over the app: a share sheet, an alert; its class, as UIKit names it)
            self.test_say("PRESENTED: " + from_ns(msg(msg(shown, "class"), "description")))

    def dump_tags(self, prefix: String):
        _ = msg(self.window, "layoutIfNeeded")
        for k in range(min(len(self.rt.shown.nodes), len(self.widgets))):
            var name = self.rt.shown.nodes[k].name
            if name == "" or not name.startswith(prefix) or self.widgets[k] == 0:
                continue
            self.test_say("TAG: " + name + " " + self.rect_text(self.view_rect(self.widgets[k])))

    def test_canvas(self, key: String) -> Int:
        """A canvas by its tag, or by its number among the canvases: its index in self.canvases, -1 if there's none."""
        for k in range(len(self.canvases)):
            if self.rt.shown.nodes[self.canvases[k].node].name == key:
                return k
        try:
            var n = Int(key)
            return n if 0 <= n < len(self.canvases) else -1
        except:
            return -1

    def test_point(self, k: Int, fx: String, fy: String) -> CGPoint:
        var b = msg[CGRect](self.canvases[k].view, "bounds")
        return CGPoint(b.width * Float64(test_int(fx)) / 1000.0, b.height * Float64(test_int(fy)) / 1000.0)

    def test_lift(mut self, self_addr: Int):
        var node = self.lift_node
        self.lift_node = -1
        self.canvas_send(node, RELEASE, self.lift_x, self.lift_y, 0, 0, 1, self_addr)
        if self.lift_ms < 300:
            self.canvas_send(node, TAP, self.lift_x, self.lift_y, 0, 0, 1, self_addr)

    def shot(self, var path: String):
        """The window as UIKit shows it (the view hierarchy drawn into a bitmap at the screen's scale), PNG-encoded by mojoui.png;
        a relative path goes in the app's own tmp folder. `SHOT: <path> <w>x<h>`."""
        if not path.startswith("/"):
            var tmp = from_ns(cfunc("NSTemporaryDirectory"))
            var path_new = tmp + ("" if tmp.endswith("/") else "/") + path
            path = path_new^
        var b = msg[CGRect](self.window, "bounds")
        var scale = msg[Float64](msg(self.window, "screen"), "scale")
        var w = Int(b.width * scale)
        var h = Int(b.height * scale)
        if w <= 0 or h <= 0:
            self.test_say("TEST: no window to picture")
            return
        var px = List[UInt32](length=w * h, fill=0)
        var space = cfunc("CGColorSpaceCreateDeviceRGB")
        var ctx = cfunc("CGBitmapContextCreate", Int(px.unsafe_ptr()), w, h, 8, w * 4, space, UInt32(1))  # bytes R, G, B, A (premultiplied last)
        cfunc[NoneType]("CGContextTranslateCTM", ctx, Float64(0), Float64(h))
        cfunc[NoneType]("CGContextScaleCTM", ctx, scale, -scale)  # (UIKit's top-left origin, in points)
        # (drawViewHierarchyInRect: is the render server's own picture: Liquid Glass buttons and canvases included, which a
        # layer's renderInContext: leaves out on iOS 26+; that one only when the snapshot fails)
        cfunc[NoneType]("UIGraphicsPushContext", ctx)
        var drawn = msg[Int8](self.window, "drawViewHierarchyInRect:afterScreenUpdates:", b.x, b.y, b.width, b.height, 1)
        cfunc[NoneType]("UIGraphicsPopContext")
        if drawn == 0:
            _ = msg(msg(self.window, "layer"), "renderInContext:", ctx)
        cfunc[NoneType]("CGContextRelease", ctx)
        cfunc[NoneType]("CGColorSpaceRelease", space)
        var png = encode_png(px, w, h)
        if write_file(path, Span(png)):
            self.test_say("SHOT: " + path + " " + String(w) + "x" + String(h))
        else:
            self.test_say("TEST: couldn't write " + path)

    def run_step(mut self, step: String, self_addr: Int) -> Float64:
        """One step; the seconds to wait before the next."""
        var vr = test_split(step, ":")
        var verb = vr[0]
        var rest = vr[1]
        if verb == "wait" or verb == "pause":
            return Float64(test_int(rest)) / 1000.0
        if verb == "tap":
            var t = test_split(rest, "@")
            var want = test_int(t[1])
            var seen = 0
            for i in range(min(len(self.rt.shown.nodes), len(self.widgets))):
                ref n = self.rt.shown.nodes[i]
                if n.kind == BUTTON and (n.text == t[0] or n.name == t[0]):
                    if seen == want:
                        var w = self.widgets[i]
                        if w != 0 and msg[Int8](w, "respondsToSelector:", sel("sendActionsForControlEvents:")) != 0:
                            _ = msg(w, "sendActionsForControlEvents:", TOUCH_UP_INSIDE)  # (the button's own target and action)
                        else:
                            self.send(i, False, "", 0, self_addr)
                        return 0.8
                    seen += 1
            self.test_say("TEST: no button " + rest)
            return 0.3
        if verb == "tapat":  # (goal 90) tapat:K=fx,fy: a finger down and up at once: PRESS, RELEASE and the recognizer's TAP
            var kt = test_split(rest, "=")
            var kc = self.test_canvas(kt[0])
            if kc < 0:
                self.test_say("TEST: no canvas " + kt[0])
                return 0.3
            var xy = test_split(kt[1], ",")
            var pt = self.test_point(kc, xy[0], xy[1])
            var cnode = self.canvases[kc].node
            self.canvas_send(cnode, PRESS, pt.x, pt.y, 0, 0, 1, self_addr)
            self.lift_node = cnode
            self.lift_x = pt.x
            self.lift_y = pt.y
            self.lift_ms = 60
            self.test_lift(self_addr)
            return 0.8
        if verb == "pressat" or verb == "liftat" or verb == "holdat":
            var kv = test_split(rest, "=")
            var k = self.test_canvas(kv[0])
            if k < 0:
                self.test_say("TEST: no canvas " + kv[0])
                return 0.3
            var a = test_split(kv[1], ",")
            var b = test_split(a[1], ",")
            var at = self.test_point(k, a[0], b[0])
            var node = self.canvases[k].node
            if verb == "liftat":
                self.lift_node = node
                self.lift_x = at.x
                self.lift_y = at.y
                self.lift_ms = 1000  # (a lift after other steps: no tap recognizer)
                self.test_lift(self_addr)
                return 0.8
            self.canvas_send(node, PRESS, at.x, at.y, 0, 0, 1, self_addr)
            if verb == "holdat":
                self.lift_node = node
                self.lift_x = at.x
                self.lift_y = at.y
                self.lift_ms = test_int(b[1])
                return Float64(self.lift_ms) / 1000.0
            return 0.3
        if verb == "layout":  # (goal 90) layout:<button title or tag>: the constraints that size it across (`LAYOUT: …`), for a layout that looks wrong
            _ = msg(self.window, "layoutIfNeeded")
            for i in range(min(len(self.rt.shown.nodes), len(self.widgets))):
                ref n = self.rt.shown.nodes[i]
                if (n.text == rest or n.name == rest) and self.widgets[i] != 0:
                    var v = self.widgets[i]
                    while v != 0:
                        var cs = msg(v, "constraintsAffectingLayoutForAxis:", 0)
                        self.test_say("LAYOUT: " + from_ns(msg(msg(v, "class"), "description")) + " " + self.rect_text(self.view_rect(v))
                                      + " hug=" + String(msg[Float32](v, "contentHuggingPriorityForAxis:", 0)) + " resist=" + String(msg[Float32](v, "contentCompressionResistancePriorityForAxis:", 0)))
                        for k in range(msg(cs, "count")):
                            self.test_say("LAYOUT:   " + from_ns(msg(msg(cs, "objectAtIndex:", k), "description")))
                        v = msg(v, "superview") if v != self.root else 0
                        if v == self.root:
                            break
                    return 0.2
            self.test_say("TEST: no view " + rest)
            return 0.2
        if verb == "shot":
            self.shot(rest)
            return 0.3
        if verb == "tags":
            self.dump_tags(rest)
            return 0.1
        if verb == "scrollto":  # (goal 92) scrollto:<points>: the Scroll(keep=…) moved there, as a finger would leave it
            self.scroll_to(Float64(test_int(rest)), "moved")
            return 0.4
        if verb == "scroll":  # (goal 92) scroll: where the Scroll(keep=…) is now (`SCROLL: at <name> y=<points>`)
            if self.keep_scroll != 0:
                self.test_say("SCROLL: at " + self.keep_key + " y=" + String(Int(msg[CGPoint](self.keep_scroll, "contentOffset").y + 0.5)))
            else:
                self.test_say("SCROLL: none")
            return 0.1
        if verb == "memory":  # (goal 92) memory: the bytes malloc holds now (`MEMORY: <bytes> blocks=<n>`): the rebuild leak check
            var stats = List[Int](length=4, fill=0)  # malloc_statistics_t: blocks_in_use (uint32), size_in_use, max_size_in_use, size_allocated
            cfunc[NoneType]("malloc_zone_statistics", 0, Int(stats.unsafe_ptr()))
            self.test_say("MEMORY: " + String(stats[1]) + " blocks=" + String(stats[0] & 0xFFFFFFFF))
            _ = stats
            return 0.1
        if verb == "rebuilds":  # (goal 92) rebuilds:<n>: the screen built again n times (what a rebuilding tap does), then on
            var n = test_int(rest)
            for _ in range(n):
                self.show(self_addr)
            self.test_say("REBUILDS: " + String(n))
            return 1.0
        if verb == "gestures":  # (goal 92) gestures:<canvas tag>: its recognizers (`GESTURES: <tag> <class> …`)
            var k = self.test_canvas(rest)
            if k < 0:
                self.test_say("TEST: no canvas " + rest)
                return 0.1
            var rs = msg(self.canvases[k].view, "gestureRecognizers")
            var line = "GESTURES: " + rest
            for j in range(msg(rs, "count") if rs != 0 else 0):
                line += " " + from_ns(msg(msg(msg(rs, "objectAtIndex:", j), "class"), "description"))
            self.test_say(line)
            return 0.1
        if verb == "notifications":  # (goal 92) notifications: the system's pending requests (`NOTIFY: pending n=…`, answered later)
            if self.notify_center != 0:
                _ = msg(self.notify_center, "getPendingNotificationRequestsWithCompletionHandler:", self.notify_pending)
            else:
                self.test_say("NOTIFY: pending n=0 (never asked)")
            return 0.5
        if verb == "quit":
            self.step_at = len(self.steps)
            return 0.1
        self.test_say("TEST: unknown step " + step)
        return 0.1

    def test_step(mut self, self_addr: Int):
        if self.lift_node >= 0:  # (a holdat: step's finger comes up now, then the next step)
            self.test_lift(self_addr)
            self.dump_views()
            self.test_next(0.8, self_addr)
            return
        if self.step_at >= len(self.steps):
            self.test_say("TEST: done, " + String(len(self.steps)) + " steps")
            cfunc[NoneType]("exit", Int32(0))
            return
        var step = self.steps[self.step_at]
        self.step_at += 1
        self.test_say("STEP " + String(self.step_at) + ": " + step)
        var wait = self.run_step(step, self_addr)
        if self.lift_node < 0:
            self.dump_views()
        self.test_next(wait, self_addr)

    def test_next(mut self, seconds: Float64, self_addr: Int):
        var modes = msg(cls("NSArray"), "arrayWithObject:", common_modes_constant())
        _ = msg(self.target, "performSelector:withObject:afterDelay:inModes:", sel("testStep:"), ns_number(self_addr), seconds, modes)

    def apply(mut self, d: Diff, self_addr: Int):
        """The change on screen first, then the system asks it made (an ask's answer is a newer change: applied after,
        never under, the one that asked; goal 84 review)."""
        self.apply_diff(d, self_addr)
        for a in self.rt.take_asks():
            self.ask(a, self_addr)

    def apply_diff(mut self, d: Diff, self_addr: Int):
        var morph = self.rt.take_transition()
        if morph > 0 and self.root != 0:  # (a view transition: the screen's layer crossfades into what this change makes)
            layer_fade(msg(self.root, "layer"), morph)
        self.schedule_effects(self_addr)  # (every event comes through here: what it asked for gets its poll)
        if d.rebuild:
            self.show(self_addr)
            return
        var worded = False
        for p in d.patches:
            var w = self.widgets[p.node]
            ref node = self.rt.shown.nodes[p.node]
            worded = worded or p.op == SET_TEXT
            if p.op == SET_TEXT and node.kind == TEXTAREA:
                if from_ns(msg(w, "text")) != p.text:  # don't fight the typist
                    _ = msg(w, "setText:", ns_string(p.text))
            elif p.op == SET_TEXT and node.kind == DATE:
                _ = msg(w, "setDate:", ns_date(p.text))
            elif p.op == SET_TEXT and node.kind == NAVBAR:
                _ = msg(msg(w, "topItem"), "setTitle:", ns_string(p.text))
            elif p.op == SET_VALUE and (node.kind == SEGMENTED or node.kind == TABS):
                _ = msg(w, "setSelectedSegmentIndex:", p.number)
            elif p.op == SET_VALUE and node.kind == RADIO:
                var buttons = msg(w, "arrangedSubviews")
                for j in range(msg(buttons, "count")):
                    set_radio(msg(buttons, "objectAtIndex:", j), j == p.number)
            elif p.op == SET_TEXT:
                if node.kind == TEXT or node.kind == PARAGRAPH:
                    _ = msg(w, "setText:", ns_string(p.text))
                    if self.skinned and not self.look.is_none() and w != 0:  # (its role's type again: a kern lives in the attributed text)
                        self.style_label(w, p.node, node.style)
                elif node.kind == FIELD:
                    if from_ns(msg(w, "text")) != p.text:  # don't fight the typist
                        _ = msg(w, "setText:", ns_string(p.text))
                elif node.kind == TOGGLE:
                    _ = msg(self.extras[p.node], "setText:", ns_string(p.text))
                elif node.kind == BUTTON:
                    var config = msg(msg(w, "configuration"), "copy")
                    _ = msg(config, "setTitle:", ns_string(p.text))
                    _ = msg(w, "setConfiguration:", config)
            elif p.op == SET_VALUE:
                if node.kind == TOGGLE:
                    _ = msg(w, "setOn:animated:", p.number, 1)
                elif node.kind == DROPDOWN:
                    _ = msg(w, "setMenu:", self.menu(node.options, p.number, tag_for(self_addr, p.node)))
                elif node.kind == SLIDER:
                    _ = msg(w, "setValue:animated:", Float32(p.number), 1)
                elif node.kind == PROGRESS:
                    _ = msg(w, "setProgress:animated:", Float32(p.number) / 100.0, 1)
            elif p.op == SET_IMAGE:
                _ = msg(w, "setImage:", ui_image(node.pixels, node.spacing, node.size))
            elif p.op == SET_PLACE and w != 0:  # a Board child moved or resized
                _ = msg(w, "setFrame:", Float64(node.x), Float64(node.y), Float64(node.w), Float64(node.h))
            # SET_MSG needs nothing: events look the message up in rt.shown.
        # Ask for the visible rows of every long list again: row text isn't part of the view.
        for k in range(len(self.rt.shown.nodes)):
            if self.rt.shown.nodes[k].kind == LAZYLIST and self.widgets[k] != 0:
                _ = msg(self.widgets[k], "reloadData")
        if worded and len(self.rounds) > 0:  # (words that changed may change a pill's height: its corners follow, goal 90)
            _ = msg(self.window, "layoutIfNeeded")
            self.fix_rounds()
        self.wake()

    # ---------- canvases ----------

    def canvas_send(mut self, node: Int, kind: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, zoom: Float64, self_addr: Int):
        var d = self.rt.gesture(node, kind, x, y, dx, dy, zoom)
        self.apply(d, self_addr)

    def tick(mut self, seconds: Float64, self_addr: Int):
        """Every display frame: frame events for canvases that asked, then redraws."""
        var micro = Int((seconds - self.last_frame) * 1e6) if self.last_frame > 0 and seconds - self.last_frame < 0.25 else 16667
        self.last_frame = seconds
        var k = 0
        while k < len(self.canvases):
            var node = self.canvases[k].node
            if self.rt.shown.nodes[node].msg2 != 0:
                var d = self.rt.frame(node, micro)
                self.apply(d, self_addr)
                if d.rebuild:
                    return
            self.draw_canvas(k, self_addr)
            k += 1
        if self.link != 0 and self.idle():  # nothing to animate or redraw: stop waking up
            _ = msg(self.link, "setPaused:", 1)

    def idle(self) -> Bool:
        for ref c in self.canvases:
            if self.rt.shown.nodes[c.node].msg2 != 0 or c.drawn != self.rt.shown.nodes[c.node].value or c.wpx == 0:
                return False
        return True

    def wake(self):
        """Something may need drawing (a new version, frames, a new size): tick again."""
        if self.link != 0:
            _ = msg(self.link, "setPaused:", 0)

    def draw_canvas(mut self, k: Int, self_addr: Int):
        """Asks the app to paint canvas k at its real pixel size (if its size or version changed)."""
        var view = self.canvases[k].view
        var node = self.canvases[k].node
        var bounds = msg[CGRect](view, "bounds")
        var scale = msg[Float64](msg(view, "traitCollection"), "displayScale")
        if scale < 1:
            scale = 3.0
        var wpx = Int(bounds.width * scale + 0.5)
        var hpx = Int(bounds.height * scale + 0.5)
        var version = self.rt.shown.nodes[node].value
        if wpx <= 0 or hpx <= 0 or (wpx == self.canvases[k].wpx and hpx == self.canvases[k].hpx and version == self.canvases[k].drawn):
            return
        if len(self.canvases[k].pixels) != wpx * hpx:
            self.canvases[k].pixels = List[UInt32](length=wpx * hpx, fill=0)
        var surface = Surface(Int(self.canvases[k].pixels.unsafe_ptr()), wpx, hpx, scale)
        var d = self.rt.draw(node, surface)
        var image = cg_image(self.canvases[k].pixels, wpx, hpx)
        _ = msg(view, "setImage:", msg(cls("UIImage"), "imageWithCGImage:scale:orientation:", image, scale, 0))
        cfunc[NoneType]("CGImageRelease", image)
        self.canvases[k].wpx = wpx
        self.canvases[k].hpx = hpx
        self.canvases[k].drawn = version if not surface.again else -1  # mid-animation: drawn again next tick, as GTK's (D-7894)
        self.apply(d, self_addr)

    def send(mut self, node: Int, second: Bool, text: String, number: Int, self_addr: Int):
        """A control changed: build the event, run update(), patch the controls."""
        ref n = self.rt.shown.nodes[node]
        var message = n.msg2 if second else n.msg
        if message == 0:
            return
        self.focus = node if n.kind == FIELD else -1
        var d = self.rt.dispatch(Event(message, text, number))
        self.apply(d, self_addr)


def ui_image(pixels: List[UInt32], width: Int, height: Int) -> Int:
    """A UIImage from RGBA pixels, via PNG bytes made in Mojo (mojoui/png.mojo)."""
    return msg(cls("UIImage"), "imageWithData:", ns_data(encode_png(pixels, width, height)))


def is_alert(controller: Int) -> Bool:
    """Whether a presented view controller is an alert (not, say, the date picker's calendar)."""
    return controller != 0 and msg[Int8](controller, "isKindOfClass:", cls("UIAlertController")) != 0


def flexible_spacer(vertical: Bool) -> Int:
    """An empty view that soaks up free space along a stack (for justify)."""
    var v = new("UIView")
    _ = msg(v, "setContentHuggingPriority:forAxis:", Float32(1), 1 if vertical else 0)
    return v


def radio_button(title: String, selected: Bool) -> Int:
    """iOS has no radio button: a plain button with a circle / filled-circle symbol."""
    var config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
    _ = msg(config, "setTitle:", ns_string(title))
    _ = msg(config, "setImagePadding:", Float64(10))
    _ = msg(config, "setButtonSize:", 3)  # large touch target
    var b = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
    set_radio(b, selected)
    return b


def set_radio(button: Int, selected: Bool):
    var config = msg(msg(button, "configuration"), "copy")
    var symbol = "largecircle.fill.circle" if selected else "circle"
    _ = msg(config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string(symbol)))
    _ = msg(button, "setConfiguration:", config)
    _ = msg(button, "setSelected:", 1 if selected else 0)


def label(text: String, style: Int) -> Int:
    var l = new("UILabel")
    _ = msg(l, "setText:", ns_string(text))
    var font = "UICTFontTextStyleBody"  # Dynamic Type: follows the user's text size
    if style == TITLE:
        font = "UICTFontTextStyleTitle0"  # large title
    elif style == HEADLINE:
        font = "UICTFontTextStyleHeadline"
    elif style == CAPTION:
        font = "UICTFontTextStyleFootnote"
        _ = msg(l, "setTextColor:", msg(cls("UIColor"), "secondaryLabelColor"))
    _ = msg(l, "setFont:", msg(cls("UIFont"), "preferredFontForTextStyle:", ns_string(font)))
    _ = msg(l, "setAdjustsFontForContentSizeCategory:", 1)
    _ = msg(l, "setTextAlignment:", 1)  # centre
    _ = msg(l, "setNumberOfLines:", 0)
    return l


def make_button(title: String, style: Int, icon: String = "", skinned: Bool = False, pal: Palette = Palette.plain()) -> Int:
    """iOS 26's glass buttons, filled/gray buttons before that; a skin draws flat buttons in its own colours.
    SUBTLE and ICON_ONLY are plain; TOOL puts the icon above a small title."""
    var config_cls = cls("UIButtonConfiguration")
    var glass = msg[Int8](config_cls, "respondsToSelector:", sel("prominentGlassButtonConfiguration")) != 0
    var maker: String
    if style == SUBTLE or style == ICON_ONLY or style == ICON_ON or style == TOOL or style == TOOL_ON:
        maker = "plainButtonConfiguration"
    elif style == PROMINENT:
        maker = "filledButtonConfiguration" if skinned else ("prominentGlassButtonConfiguration" if glass else "filledButtonConfiguration")
    else:
        maker = "grayButtonConfiguration" if skinned else ("glassButtonConfiguration" if glass else "grayButtonConfiguration")
    var config = msg(config_cls, maker)
    if style != ICON_ONLY and style != ICON_ON:
        _ = msg(config, "setTitle:", ns_string(title))
    if icon != "":
        _ = msg(config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string(sf_symbol(icon))))
        _ = msg(config, "setImagePadding:", Float64(4 if style == TOOL or style == TOOL_ON else 8))
    if style == TOOL or style == TOOL_ON:
        _ = msg(config, "setImagePlacement:", 1)  # NSDirectionalRectEdgeTop: the icon above the title
        _ = msg(config, "setButtonSize:", 1)  # small
        if style == TOOL_ON:
            _ = msg(config, "setBaseBackgroundColor:", ui_color(pal.accent_wash) if skinned else msg(cls("UIColor"), "secondarySystemFillColor"))
            _ = msg(config, "setBaseForegroundColor:", ui_color(pal.accent) if skinned else msg(cls("UIColor"), "tintColor"))
            _ = msg(config, "setCornerStyle:", 1)  # small
            config = msg(config, "copy")
    elif style == ICON_ON:  # (a toggle that is on: Bold, Align left)
        _ = msg(config, "setBaseBackgroundColor:", ui_color(pal.accent_wash) if skinned else msg(cls("UIColor"), "secondarySystemFillColor"))
        _ = msg(config, "setBaseForegroundColor:", ui_color(pal.accent) if skinned else msg(cls("UIColor"), "tintColor"))
        _ = msg(config, "setCornerStyle:", 1)
    else:
        _ = msg(config, "setButtonSize:", 2 if skinned else 3)  # medium / large
        _ = msg(config, "setCornerStyle:", 1 if skinned else 4)  # small radius / capsule
    if style == DESTRUCTIVE:
        _ = msg(config, "setBaseForegroundColor:", msg(cls("UIColor"), "systemRedColor"))
    elif skinned and style == PROMINENT:
        _ = msg(config, "setBaseBackgroundColor:", ui_color(pal.accent))
        _ = msg(config, "setBaseForegroundColor:", ui_color(pal.accent_ink))
    elif skinned and style != TOOL_ON and style != ICON_ON:  # (an unchosen tool, a tab bar's other tabs: the second ink; goal 90)
        _ = msg(config, "setBaseForegroundColor:", ui_color(pal.ink2 if style == TOOL else pal.ink))
        if style == 0:
            _ = msg(config, "setBaseBackgroundColor:", ui_color(pal.card))
    var b = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
    if style == ICON_ONLY or style == ICON_ON:
        _ = msg(b, "setAccessibilityLabel:", ns_string(title))
    return b


def check_button(title: String, on: Bool, accent: Int) -> Int:
    """A checkbox: a plain button with a square (ticked or not) before its title."""
    var config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
    _ = msg(config, "setTitle:", ns_string(title))
    _ = msg(config, "setImagePadding:", Float64(10))
    _ = msg(config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string("checkmark.square.fill" if on else "square")))
    _ = msg(config, "setBaseForegroundColor:", accent if on else msg(cls("UIColor"), "labelColor"))
    var b = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
    _ = msg(b, "setContentHorizontalAlignment:", 1)  # leading
    _ = msg(b, "setSelected:", 1 if on else 0)
    return b


def make_toast(text: String, action: String, tag: Int, target: Int, pal: Palette) -> Int:
    """A toast: a dark rounded strip at the bottom with the message, its action (on_action) and ✕ (on_close)."""
    var strip = new("UIStackView")
    _ = msg(strip, "setAxis:", 0)
    _ = msg(strip, "setAlignment:", 3)
    _ = msg(strip, "setSpacing:", Float64(12))
    _ = msg(strip, "setLayoutMargins:", Float64(10), Float64(14), Float64(10), Float64(10))
    _ = msg(strip, "setLayoutMarginsRelativeArrangement:", 1)
    _ = msg(strip, "setBackgroundColor:", ui_color(pal.ink))
    _ = msg(msg(strip, "layer"), "setCornerRadius:", Float64(6))
    _ = msg(strip, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
    _ = msg(strip, "setTag:", tag)
    var message = label(text, 0)
    _ = msg(message, "setTextColor:", ui_color(pal.card))
    _ = msg(strip, "addArrangedSubview:", message)
    if action != "":
        var config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
        _ = msg(config, "setTitle:", ns_string(action))
        _ = msg(config, "setBaseForegroundColor:", ui_color(mix(pal.accent, pal.card, 0.55)))
        var b = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", config, 0)
        _ = msg(b, "setTag:", tag)
        _ = msg(b, "addTarget:action:forControlEvents:", target, sel("tap:"), TOUCH_UP_INSIDE)
        _ = msg(strip, "addArrangedSubview:", b)
    var close_config = msg(cls("UIButtonConfiguration"), "plainButtonConfiguration")
    _ = msg(close_config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string("xmark")))
    _ = msg(close_config, "setBaseForegroundColor:", ui_color(pal.card))
    var close = msg(cls("UIButton"), "buttonWithConfiguration:primaryAction:", close_config, 0)
    _ = msg(close, "setTag:", tag)
    _ = msg(close, "addTarget:action:forControlEvents:", target, sel("closeOverlay:"), TOUCH_UP_INSIDE)
    _ = msg(strip, "addArrangedSubview:", close)
    return strip


def register_fonts():
    """The app's own fonts (fonts/ in the bundle, D-155), registered for this process through CoreText."""
    var bundle = msg(cls("NSBundle"), "mainBundle")
    for name in ["Inter-Regular", "Inter-Medium", "Inter-SemiBold", "JetBrainsMono-Regular", "JetBrainsMono-Bold"]:
        var url = msg(bundle, "URLForResource:withExtension:subdirectory:", ns_string(name), ns_string("ttf"), ns_string("fonts"))
        if url != 0:
            _ = cfunc[Int8]("CTFontManagerRegisterFontsForURL", url, 1, 0)  # kCTFontManagerScopeProcess


def pin_center(view: Int, inside: Int):
    """Auto Layout: centre `view` in the safe area (clear of the Dynamic Island and
    home indicator), at most its width minus margins."""
    var guide = msg(inside, "safeAreaLayoutGuide")
    _ = msg(view, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
    for anchor in ["centerXAnchor", "centerYAnchor"]:
        var c = msg(msg(view, anchor), "constraintEqualToAnchor:", msg(guide, anchor))
        _ = msg(c, "setActive:", 1)
    var w = msg(
        msg(view, "widthAnchor"), "constraintLessThanOrEqualToAnchor:constant:", msg(guide, "widthAnchor"), Float64(-48)
    )
    _ = msg(w, "setActive:", 1)
    # Keeps content inside the safe area. Long content belongs in a Scroll; without
    # one, very tall screens get squashed rather than running off-screen.
    var h = msg(msg(view, "heightAnchor"), "constraintLessThanOrEqualToAnchor:", msg(guide, "heightAnchor"))
    _ = msg(h, "setActive:", 1)


def pin_edges(view: Int, inside: Int):
    """Auto Layout: fill the safe area (a screen that fills the window)."""
    var guide = msg(inside, "safeAreaLayoutGuide")
    _ = msg(view, "setTranslatesAutoresizingMaskIntoConstraints:", 0)
    for anchor in ["leadingAnchor", "trailingAnchor", "topAnchor", "bottomAnchor"]:
        _ = msg(msg(msg(view, anchor), "constraintEqualToAnchor:", msg(guide, anchor)), "setActive:", 1)


def from_tag(control: Int) -> Tuple[Int, Int]:
    var tag = msg(control, "tag")
    return (tag >> NODE_BITS, tag & ((1 << NODE_BITS) - 1))


def env_text(name: String) -> String:
    """An environment variable as Foundation sees it ("" when unset)."""
    return from_ns(msg(msg(msg(cls("NSProcessInfo"), "processInfo"), "environment"), "objectForKey:", ns_string(name)))


def on_url_opened[A: App](block: Int, success: Int8) abi("C"):
    """(goal 92) openURL:'s completion, on the main thread: whether something opened it."""
    var addr = block_data(block)
    print("OPEN_URL: " + ("opened" if success != 0 else "nothing opened it"), flush=True)
    var host = host_at[A](addr)
    var m = host[].open_msg
    host[].open_msg = 0
    host[].answer(m, "opened" if success != 0 else "nothing on this phone opens it", addr)


def on_notify_auth[A: App](block: Int, granted: Int8, error: Int) abi("C"):
    """(goal 92) The person's answer to notifications, on a background queue: handed to the main thread (notifyGranted:)."""
    var addr = block_data(block)
    if error != 0:
        print("NOTIFY: permission error " + from_ns(msg(error, "localizedDescription")), flush=True)
    _ = msg(host_at[A](addr)[].target, "performSelectorOnMainThread:withObject:waitUntilDone:", sel("notifyGranted:"), ns_number(addr * 2 + (1 if granted != 0 else 0)), 0)


def on_notify_granted[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var n = msg(number, "longLongValue")
    var addr = n // 2
    host_at[A](addr)[].notify_granted(n % 2 == 1, addr)


def on_notify_added(block: Int, error: Int) abi("C"):
    """(goal 92) A request added (any queue): a failure said (the system's pending list is read by the `notifications:` test
    step, once, not after every request)."""
    if error != 0:
        print("NOTIFY: add failed " + from_ns(msg(error, "localizedDescription")), flush=True)


def on_notify_pending(block: Int, requests: Int) abi("C"):
    """(goal 92) What the system holds now: `NOTIFY: pending n=<count> ids=<id,…>`."""
    var n = msg(requests, "count") if requests != 0 else 0
    var ids = String("")
    for k in range(n):
        ids += ("," if k > 0 else "") + from_ns(msg(msg(requests, "objectAtIndex:", k), "identifier"))
    print("NOTIFY: pending n=" + String(n) + " ids=" + ids, flush=True)


def on_notify_present(target: Int, cmd: Int, center: Int, notification: Int, handler: Int) abi("C"):
    """(goal 92) userNotificationCenter:willPresentNotification:withCompletionHandler: a reminder due while the app is open shows
    as a banner, in the list, with its sound (UNNotificationPresentationOption banner 16 | list 8 | sound 2)."""
    print("NOTIFY: shown " + from_ns(msg(msg(notification, "request"), "identifier")), flush=True)
    var invoke = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=handler + 16)[]
    var call = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=invoke)
    Pointer(to=call).unsafe_bitcast[def(Int, Int) thin abi("C") -> None]()[](handler, 16 | 8 | 2)


def host_at[A: App](addr: Int) -> Pointer[UIKitHost[A], MutUntrackedOrigin]:
    return Pointer[UIKitHost[A], MutUntrackedOrigin](unsafe_from_address=addr)


# ---------- scene delegate methods and the dropdown block (UIKit calls these) ----------

# ---------- MojoCanvasView methods (self is the canvas view; its tag says host + node) ----------

def on_canvas_frame[A: App](view: Int, cmd: Int, link: Int) abi("C"):
    var t = from_tag(view)
    host_at[A](t[0])[].tick(msg[Float64](link, "timestamp"), t[0])


def on_canvas_layout[A: App](view: Int, cmd: Int) abi("C"):
    """layoutSubviews: UIImageView's own, then wake the display link (the size may have changed)."""
    var parent = List[Int](length=2, fill=0)  # struct objc_super { receiver, super_class }
    parent[0] = view
    parent[1] = cls("UIImageView")
    _ = cfunc("objc_msgSendSuper", Int(parent.unsafe_ptr()), sel("layoutSubviews"))
    _ = len(parent)
    var t = from_tag(view)
    if t[0] != 0:
        host_at[A](t[0])[].wake()


def canvas_index[A: App](host: Pointer[UIKitHost[A], MutUntrackedOrigin], node: Int) -> Int:
    for k in range(len(host[].canvases)):
        if host[].canvases[k].node == node:
            return k
    return -1


def on_canvas_pan[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    """A one-finger drag: PRESS where it starts, PANs while it moves, RELEASE where it ends (as GTK sends them)."""
    var t = from_tag(view)
    var host = host_at[A](t[0])
    var state = msg(recognizer, "state")
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    var k = canvas_index[A](host, t[1])
    if state == 1:  # began (PRESS was sent by touchesBegan, Soak Mission × omxcode)
        _ = msg(view, "becomeFirstResponder")
        if k >= 0:
            host[].canvases[k].moved = False
        return
    if state == 3 or state == 4:  # ended or cancelled (RELEASE comes from touchesEnded/Cancelled)
        return
    var moved = msg[CGPoint](recognizer, "translationInView:", view)
    _ = msg(recognizer, "setTranslation:inView:", Float64(0), Float64(0), view)  # deltas from here on
    if k >= 0 and abs(moved.x) + abs(moved.y) > 0:
        host[].canvases[k].moved = True
    host[].canvas_send(t[1], PAN, at.x, at.y, moved.x, moved.y, 1, t[0])


def touch_point(view: Int, touches: Int) -> CGPoint:
    return msg[CGPoint](msg(touches, "anyObject"), "locationInView:", view)


def all_fingers(view: Int, touches: Int, event: Int) -> Bool:
    """Whether `touches` are every finger on this view now: the first to land (PRESS) or the last to lift (RELEASE). A
    second finger landing or lifting mid-hold sends nothing, so it can't end a hold early (goal 84 review)."""
    var on_view = msg(event, "touchesForView:", view) if event != 0 else 0
    return on_view == 0 or msg(on_view, "count") <= msg(touches, "count")


def on_canvas_touches_began[A: App](view: Int, cmd: Int, touches: Int, event: Int) abi("C"):
    """(Soak Mission × omxcode) A finger lands on a canvas: PRESS at once, as GTK and the web send it on contact. Upstream
    sent nothing until a pan began, so press-and-hold (a hold that shows a secret, a hold to confirm) couldn't be built on iPhone."""
    var t = from_tag(view)
    if t[0] == 0:
        return
    if not all_fingers(view, touches, event):
        return
    var at = touch_point(view, touches)
    host_at[A](t[0])[].canvas_send(t[1], PRESS, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_touches_ended[A: App](view: Int, cmd: Int, touches: Int, event: Int) abi("C"):
    """The finger lifts (or the system takes the touch): RELEASE. A tap also brings its TAP (from the recognizer), in
    either order: mojoui.hold reads the first end and ignores the other."""
    var t = from_tag(view)
    if t[0] == 0:
        return
    if not all_fingers(view, touches, event):
        return
    var at = touch_point(view, touches)
    host_at[A](t[0])[].canvas_send(t[1], RELEASE, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_touches_cancelled[A: App](view: Int, cmd: Int, touches: Int, event: Int) abi("C"):
    """The system took the touch (a scroll view began scrolling, a call came in): CANCEL, so a hold acts on nothing
    (mojoui.hold), then RELEASE for apps that only know RELEASE."""
    var t = from_tag(view)
    if t[0] == 0:
        return
    if not all_fingers(view, touches, event):
        return
    var at = touch_point(view, touches)
    host_at[A](t[0])[].canvas_send(t[1], CANCEL, at.x, at.y, 0, 0, 1, t[0])
    host_at[A](t[0])[].canvas_send(t[1], RELEASE, at.x, at.y, 0, 0, 1, t[0])


def on_effects_due[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """(Soak Mission × omxcode) The runtime's effects are due: HTTP replies and timer ticks go to update(), the screen
    catches up, the next call is set (apply schedules it)."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    host[].fx_due = -1
    var d = host[].rt.poll(now_ns() // 1000)
    host[].apply(d, addr)


def on_share_presented[A: App](block: Int) abi("C"):
    """UIKit finished presenting the share sheet: the share ask hears "shown" (goal 84 review)."""
    var addr = block_data(block)
    var host = host_at[A](addr)
    var m = host[].share_msg
    host[].share_msg = 0
    host[].answer(m, "shown", addr)


def on_share_timeout[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """A share sheet not presented 5 s after it was asked (UIKit refused it): the ask hears so, never nothing."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    if host[].share_msg != 0 and Int(now_ns()) - host[].share_ns >= 4_900_000_000:
        var m = host[].share_msg
        host[].share_msg = 0
        host[].answer(m, "couldn't be shown now", addr)


def _loc_host(manager: Int) -> Int:
    """The host a CLLocationManager belongs to (its associated mojo_host number; 0: not ours)."""
    var n = cfunc("objc_getAssociatedObject", manager, sel("mojo_host"))
    return msg(n, "longLongValue") if n != 0 else 0


def on_loc_auth[A: App](target: Int, cmd: Int, manager: Int) abi("C"):
    """locationManagerDidChangeAuthorization: (goal 89): the waiting ask's next step."""
    var addr = _loc_host(manager)
    if addr != 0:
        host_at[A](addr)[].locate_go(Int(msg[Int32](manager, "authorizationStatus")), addr)


def on_loc_update[A: App](target: Int, cmd: Int, manager: Int, locations: Int) abi("C"):
    """locationManager:didUpdateLocations: (goal 89): the newest fix answers. Its coordinate is a struct of two doubles;
    read through KVC as an NSValue and copied out (getValue:size:), so no struct crosses the FFI by value."""
    var addr = _loc_host(manager)
    if addr == 0 or host_at[A](addr)[].loc_msg == 0:
        return
    var loc = msg(locations, "lastObject")
    if loc == 0:
        return
    var value = msg(loc, "valueForKey:", ns_string("coordinate"))
    var c = List[Float64](length=2, fill=0)
    if value != 0:
        _ = msg(value, "getValue:size:", Int(c.unsafe_ptr()), 16)
    var lat = c[0]
    var lon = c[1]
    _ = c  # (keep-alive: written by address)
    var acc = msg[Float64](loc, "horizontalAccuracy")
    host_at[A](addr)[].located(Fix.at(lat, lon, max(acc, 0.0)).text(), True, addr)


def on_loc_fail[A: App](target: Int, cmd: Int, manager: Int, error: Int) abi("C"):
    """locationManager:didFailWithError: (goal 89): why not (kCLErrorDenied: the permission)."""
    var addr = _loc_host(manager)
    if addr == 0:
        return
    var code = msg(error, "code") if error != 0 else -1
    var why = from_ns(msg(error, "localizedDescription")) if error != 0 else String("no location")
    host_at[A](addr)[].located("location permission denied" if code == 1 else why + " (CLError " + String(code) + ")", False, addr)


def on_answer_later[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """Locate answers held while another answer was applied (UIKitHost.answer_located), in order."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    while len(host[].later_msgs) > 0 and not host[].answering:
        var m = host[].later_msgs.pop(0)
        var t = host[].later_texts.pop(0)
        var n = host[].later_numbers.pop(0)
        host[].answer(m, t, addr, n)


def on_locate_timeout[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """A locate unanswered 20 s after it was asked: the app hears so, never nothing."""
    var addr = msg(number, "longLongValue")
    var host = host_at[A](addr)
    if host[].loc_msg != 0 and Int(now_ns()) - host[].loc_ns >= 19_900_000_000:
        host[].located("no location fix within 20 s", False, addr)


def on_test_step[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """The next MOJOUI_TEST step (goal 84)."""
    var addr = msg(number, "longLongValue")
    host_at[A](addr)[].test_step(addr)


def test_split(s: String, sep: String) -> Tuple[String, String]:
    var i = s.find(sep).or_else(-1)
    if i < 0:
        return (s, String(""))
    return (String(s[byte=:i]), String(s[byte = i + sep.byte_length() :]))


def test_int(s: String) -> Int:
    try:
        return Int(s)
    except:
        return 0


def on_canvas_double[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = from_tag(view)
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    host_at[A](t[0])[].canvas_send(t[1], DOUBLE, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_secondary[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    """A right click (trackpad or mouse): SECONDARY, where a context menu opens."""
    var t = from_tag(view)
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    host_at[A](t[0])[].canvas_send(t[1], SECONDARY, at.x, at.y, 0, 0, 1, t[0])


def on_canvas_long_press[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    """A long press with a finger: the same as a right click."""
    if msg(recognizer, "state") != 1:  # began
        return
    var t = from_tag(view)
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    host_at[A](t[0])[].canvas_send(t[1], SECONDARY, at.x, at.y, 0, 0, 1, t[0])


def can_become_first_responder(view: Int, cmd: Int) abi("C") -> Int8:
    return 1  # a canvas takes the hardware keyboard once touched


def on_canvas_presses[A: App](view: Int, cmd: Int, presses: Int, event: Int) abi("C"):
    """pressesBegan:withEvent: hardware keys on a canvas → KEY (the web's key names, GTK's modifier bits)."""
    var t = from_tag(view)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].size != 1:
        return
    var all = msg(presses, "allObjects")
    for j in range(msg(all, "count")):
        var press = msg(all, "objectAtIndex:", j)
        var key = msg(press, "key")
        if key == 0:
            continue
        var flags = msg(key, "modifierFlags")
        var mods = (1 if flags & KEY_SHIFT != 0 else 0) + (2 if flags & (KEY_CONTROL | KEY_COMMAND) != 0 else 0) + (4 if flags & KEY_ALTERNATE != 0 else 0)
        var name = key_name_of(key)
        if name == "" or name.byte_length() > 32:
            continue
        var d = host[].rt.key(t[1], name, mods)
        host[].apply(d, t[0])


def on_canvas_pinch[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = from_tag(view)
    var factor = msg[Float64](recognizer, "scale")
    _ = msg(recognizer, "setScale:", Float64(1))  # factors from here on
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    host_at[A](t[0])[].canvas_send(t[1], ZOOM, at.x, at.y, 0, 0, factor, t[0])


def on_canvas_tap[A: App](view: Int, cmd: Int, recognizer: Int) abi("C"):
    var t = from_tag(view)
    var at = msg[CGPoint](recognizer, "locationInView:", view)
    host_at[A](t[0])[].canvas_send(t[1], TAP, at.x, at.y, 0, 0, 1, t[0])


def on_tap[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    host_at[A](t[0])[].send(t[1], False, "", 0, t[0])


def on_check[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    """A checkbox button: flip it, then send 1 or 0 like a toggle."""
    var t = from_tag(sender)
    var host = host_at[A](t[0])
    var now = 0 if msg[Int8](sender, "isSelected") != 0 else 1
    _ = msg(sender, "setSelected:", now)
    var config = msg(msg(sender, "configuration"), "copy")
    _ = msg(config, "setImage:", msg(cls("UIImage"), "systemImageNamed:", ns_string("checkmark.square.fill" if now == 1 else "square")))
    _ = msg(config, "setBaseForegroundColor:", host[].accent() if now == 1 else msg(cls("UIColor"), "labelColor"))
    _ = msg(sender, "setConfiguration:", config)
    host[].send(t[1], False, "", now, t[0])


def on_close_overlay[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    """A dialog's or toast's ✕: on_close."""
    var t = from_tag(sender)
    host_at[A](t[0])[].send(t[1], True, "", 0, t[0])


def on_shortcut[A: App](target: Int, cmd: Int, command: Int) abi("C"):
    """A UIKeyCommand fired: the item whose tag it carries."""
    var tag = msg(msg(command, "propertyList"), "longValue")
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].kind == ITEM:
        host[].send(node, False, "", 0, host_addr)


def on_root_layout[A: App](controller: Int, cmd: Int) abi("C"):
    """(goal 90) viewDidLayoutSubviews: the roles' corners clamped to their new sizes (a pill is round at any height)."""
    var window = msg(msg(controller, "view"), "window")
    if window == 0:
        return
    var addr = msg(window, "tag")
    if addr != 0:
        host_at[A](addr)[].fix_rounds()


def on_system_appearance[A: App](target: Int, cmd: Int, scene: Int, previous: Int) abi("C"):
    """(goal 90) The system went dark or light (the window scene's trait change): App.appearance, then the screen."""
    var n = cfunc("objc_getAssociatedObject", scene, sel("mojo_host"))
    if n == 0:
        return
    var addr = msg(n, "longLongValue")
    var dark = msg(msg(scene, "traitCollection"), "userInterfaceStyle") == 2  # UIUserInterfaceStyleDark
    print("APPEARANCE: " + ("dark" if dark else "light"), flush=True)
    var host = host_at[A](addr)
    var d = host[].rt.appearance(dark)
    host[].apply(d, addr)


def on_root_key_commands[A: App](controller: Int, cmd: Int) abi("C") -> Int:
    """The root view controller's keyCommands: the screen's shortcuts (the window's tag says which host)."""
    var window = msg(msg(controller, "view"), "window")
    if window == 0:
        return 0
    var addr = msg(window, "tag")
    if addr == 0:
        return 0
    return host_at[A](addr)[].commands


def on_pick_item[A: App](block: Int, action: Int) abi("C"):
    """A menu item (a UIAction) was chosen: its identifier is the item's tag."""
    var id = from_ns(msg(action, "identifier"))
    try:
        var tag = Int(id)
        var host_addr = tag >> NODE_BITS
        var node = tag & ((1 << NODE_BITS) - 1)
        var host = host_at[A](host_addr)
        if node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].kind == ITEM:
            host[].send(node, False, "", 0, host_addr)
    except:
        return


def on_present_floating[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    """Presents the popover, context menu or dialog built for a node (on the next run-loop turn)."""
    var tag = msg(number, "longValue")
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if host[].floating == 0 or host[].floating_node != node:
        return  # the screen changed before it could be shown
    var root = msg(host[].window, "rootViewController")
    if msg(root, "presentedViewController") != 0:
        return
    _ = msg(root, "presentViewController:animated:completion:", host[].floating, 1, 0)


def on_floating_dismissed[A: App](target: Int, cmd: Int, presentation: Int) abi("C"):
    """presentationControllerDidDismiss: a tap outside a popover, a sheet swiped down: on_close."""
    var vc = msg(presentation, "presentedViewController")
    var tag = msg(msg(vc, "view"), "tag")  # (set when it was built)
    if tag == 0:
        return
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if host[].floating == vc:
        host[].floating = 0
        host[].floating_node = -1
        if node < len(host[].rt.shown.nodes):
            host[].send(node, True, "", 0, host_addr)


def adaptive_style(target: Int, cmd: Int, presentation: Int, traits: Int) abi("C") -> Int:
    return -1  # UIModalPresentationNone: a popover stays a popover on an iPhone too


def on_toast_timeout[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var tag = msg(number, "longValue")
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if host[].toast != 0 and msg(host[].toast, "tag") == tag and node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].kind == TOAST:
        host[].send(node, True, "", 0, host_addr)


def on_board_pan[A: App](target: Int, cmd: Int, recognizer: Int) abi("C"):
    """A Board child dragged: the Board's on_move with the child's index and how far (as GTK and the web send it)."""
    var child = msg(recognizer, "view")
    var t = from_tag(child)
    var host = host_at[A](t[0])
    var state = msg(recognizer, "state")
    if state != 2:  # changed
        return
    var moved = msg[CGPoint](recognizer, "translationInView:", msg(child, "superview"))
    _ = msg(recognizer, "setTranslation:inView:", Float64(0), Float64(0), msg(child, "superview"))
    for b in range(len(host[].rt.shown.nodes)):
        ref board = host[].rt.shown.nodes[b]
        if board.kind != BOARD:
            continue
        for k in range(len(board.children)):
            if board.children[k] == t[1]:
                var d = host[].rt.gesture(b, PAN, Float64(k), 0, moved.x, moved.y, 1)
                host[].apply(d, t[0])
                return


def on_changed[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "text")), 0, t[0])


def on_submit[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    host_at[A](t[0])[].send(t[1], True, from_ns(msg(sender, "text")), 0, t[0])


def on_toggle[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    var on = Int(msg[Int8](sender, "isOn"))
    host_at[A](t[0])[].send(t[1], False, "", 1 if on != 0 else 0, t[0])


def on_segment[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    var index = msg(sender, "selectedSegmentIndex")
    if index < 0:
        return  # (UISegmentedControlNoSegment: not a choice)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(sender, "titleForSegmentAtIndex:", index)), index, t[0])


def on_radio[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    var index = msg(msg(msg(sender, "superview"), "arrangedSubviews"), "indexOfObject:", sender)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(msg(sender, "configuration"), "title")), index, t[0])


def on_text_view_change[A: App](target: Int, cmd: Int, view: Int) abi("C"):
    var t = from_tag(view)
    host_at[A](t[0])[].send(t[1], False, from_ns(msg(view, "text")), 0, t[0])


def on_date[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    host_at[A](t[0])[].send(t[1], False, date_text(msg(sender, "date")), 0, t[0])


def on_alert_action[A: App](block: Int, action: Int) abi("C"):
    """An alert button was tapped: the block carries "(host << 16) | node"; the action's title says which."""
    var tag = block_data(block)
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if node >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[node].kind != ALERT:
        return
    var title = from_ns(msg(action, "title"))
    ref opts = host[].rt.shown.nodes[node].options
    for j in range(len(opts)):
        if opts[j] == title:
            host[].send(node, False, title, j, host_addr)
            return


def on_present_alert[A: App](target: Int, cmd: Int, number: Int) abi("C"):
    var tag = msg(number, "longValue")
    var host_addr = tag >> NODE_BITS
    var node = tag & ((1 << NODE_BITS) - 1)
    var host = host_at[A](host_addr)
    if node >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[node].kind != ALERT:
        return  # the screen changed before it could be shown
    var n = host[].rt.shown.nodes[node].copy()
    var alert = msg(cls("UIAlertController"), "alertControllerWithTitle:message:preferredStyle:", ns_string(n.text), ns_string(n.hint), 1)
    var handler = data_block(on_alert_action[A], "v16@?0@8", tag)
    for j in range(len(n.options)):
        var lower = n.options[j].lower()
        var style = 1 if (j == 0 and len(n.options) > 1) else 0  # the first of several is Cancel
        if j > 0 and (lower.startswith("delete") or lower.startswith("remove")):
            style = 2  # destructive: shown in red
        var action = msg(cls("UIAlertAction"), "actionWithTitle:style:handler:", ns_string(n.options[j]), style, handler)
        _ = msg(alert, "addAction:", action)
    var root = msg(host[].window, "rootViewController")
    if is_alert(msg(root, "presentedViewController")):
        return  # already showing it (the screen was rebuilt twice while the alert was in the view)
    _ = msg(root, "presentViewController:animated:completion:", alert, 1, 0)


def on_row_count[A: App](target: Int, cmd: Int, table: Int, section: Int) abi("C") -> Int:
    var t = from_tag(table)
    var host = host_at[A](t[0])
    if t[1] >= len(host[].rt.shown.nodes) or host[].rt.shown.nodes[t[1]].kind != LAZYLIST:
        return 0
    return host[].rt.shown.nodes[t[1]].value


def on_row_cell[A: App](target: Int, cmd: Int, table: Int, index_path: Int) abi("C") -> Int:
    """UITableView asks for a row's cell only when it scrolls into view."""
    var t = from_tag(table)
    var host = host_at[A](t[0])
    var cell = msg(table, "dequeueReusableCellWithIdentifier:forIndexPath:", ns_string("row"), index_path)
    if t[1] < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[t[1]].kind == LAZYLIST:
        var row = msg(index_path, "row")
        var config = msg(cell, "defaultContentConfiguration")
        _ = msg(config, "setText:", ns_string(host[].rt.app.row(host[].rt.shown.nodes[t[1]].msg2, row)))
        _ = msg(cell, "setContentConfiguration:", config)
    return cell


def on_row_select[A: App](target: Int, cmd: Int, table: Int, index_path: Int) abi("C"):
    _ = msg(table, "deselectRowAtIndexPath:animated:", index_path, 1)
    var t = from_tag(table)
    host_at[A](t[0])[].send(t[1], False, "", msg(index_path, "row"), t[0])


def on_slide[A: App](target: Int, cmd: Int, sender: Int) abi("C"):
    var t = from_tag(sender)
    var value = Int(msg[Float32](sender, "value") + 0.5)
    host_at[A](t[0])[].send(t[1], False, "", value, t[0])


def on_choose[A: App](block: Int, action: Int) abi("C"):
    """A dropdown option was chosen: its identifier is "<tag>:<index>"."""
    var id = from_ns(msg(action, "identifier"))
    var colon = id.find(":").or_else(-1)
    if colon < 0:
        return
    try:
        var tag = Int(String(id[byte=:colon]))
        var index = Int(String(id[byte = colon + 1 :]))
        var host_addr = tag >> NODE_BITS
        var node = tag & ((1 << NODE_BITS) - 1)
        host_at[A](host_addr)[].send(node, False, from_ns(msg(action, "title")), index, host_addr)
    except:
        return


def did_finish_launching(target: Int, cmd: Int, app: Int, options: Int) abi("C") -> Int8:
    return 1  # YES; the scene builds the UI


def scene_will_connect[A: App](delegate: Int, cmd: Int, scene: Int, session: Int, options: Int) abi("C"):
    """Creates the app and its window when UIKit connects the scene."""
    var host = alloc(Layout[UIKitHost[A]].single()).unsafe_leak()  # lives as long as the app
    host.unsafe_write(UIKitHost[A]())
    var addr = Int(host)
    if (addr >> (63 - NODE_BITS)) != 0:
        print("mojoui: can't pack host address into a control tag")
        return
    host[].target = delegate
    host[].choose = global_block(on_choose[A], "v16@?0@8")  # void (^)(UIAction *)
    host[].pick = global_block(on_pick_item[A], "v16@?0@8")
    host[].presented = data_block(on_share_presented[A], "v8@?0", addr)  # void (^)(void), once per host
    register_fonts()
    host[].window = msg(msg(cls("UIWindow"), "alloc"), "initWithWindowScene:", scene)  # kept for the app's life
    _ = msg(host[].window, "setTag:", addr)  # (the root controller finds its host through it: keyCommands)
    var controller = new("MojoViewController")
    host[].view = msg(controller, "view")
    _ = msg(host[].view, "setBackgroundColor:", msg(cls("UIColor"), "systemBackgroundColor"))
    # (goal 90, D-9307) the system's light or dark, from the window scene (the window's own style is overridden to the
    # theme's: it can't say), told before the first screen and again whenever it changes (iOS 17's trait registration)
    var dark = msg(msg(scene, "traitCollection"), "userInterfaceStyle") == 2
    print("APPEARANCE: " + ("dark" if dark else "light"), flush=True)
    _ = host[].rt.appearance(dark)
    cfunc[NoneType]("objc_setAssociatedObject", scene, sel("mojo_host"), ns_number(addr), 1)  # RETAIN_NONATOMIC
    if cls("UITraitUserInterfaceStyle") != 0 and msg[Int8](scene, "respondsToSelector:", sel("registerForTraitChanges:withTarget:action:")) != 0:
        var traits = msg(cls("NSArray"), "arrayWithObject:", cls("UITraitUserInterfaceStyle"))
        _ = msg(scene, "registerForTraitChanges:withTarget:action:", traits, delegate, sel("systemAppearance:previous:"))
    host[].show(addr)
    _ = msg(host[].window, "setRootViewController:", controller)
    _ = msg(host[].window, "makeKeyAndVisible")
    host[].schedule_effects(addr)  # (what the starting state asked for: requests sent from __init__, timers; Soak Mission × omxcode)
    var steps = from_ns(msg(msg(msg(cls("NSProcessInfo"), "processInfo"), "environment"), "objectForKey:", ns_string("MOJOUI_TEST")))
    if steps != "":  # (MOJOUI_TEST: the steps run by themselves, then the app exits; goal 84)
        for part in steps.split(";"):
            if String(part) != "":
                host[].steps.append(String(part))
        print("TEST: " + String(len(host[].steps)) + " steps", flush=True)
        host[].test_next(1.5, addr)


def run[A: App](argc: c_int, argv: Int) -> c_int:
    """Starts UIKit; the scene delegate then creates the app. Never returns."""
    _ = pool_push()
    var app_delegate = new_class("MojoAppDelegate", "UIResponder")
    add_protocol(app_delegate, "UIApplicationDelegate")
    add_method(app_delegate, "application:didFinishLaunchingWithOptions:", did_finish_launching, "B@:@@")
    register_class(app_delegate)

    var scene_delegate = new_class("MojoSceneDelegate", "UIResponder")
    add_protocol(scene_delegate, "UIWindowSceneDelegate")
    add_method(scene_delegate, "scene:willConnectToSession:options:", scene_will_connect[A], "v@:@@@")
    add_method(scene_delegate, "tap:", on_tap[A], "v@:@")
    add_method(scene_delegate, "changed:", on_changed[A], "v@:@")
    add_method(scene_delegate, "submit:", on_submit[A], "v@:@")
    add_method(scene_delegate, "toggle:", on_toggle[A], "v@:@")
    add_method(scene_delegate, "slide:", on_slide[A], "v@:@")
    add_method(scene_delegate, "segment:", on_segment[A], "v@:@")
    add_method(scene_delegate, "radio:", on_radio[A], "v@:@")
    add_method(scene_delegate, "date:", on_date[A], "v@:@")
    add_method(scene_delegate, "textViewDidChange:", on_text_view_change[A], "v@:@")
    add_method(scene_delegate, "presentAlert:", on_present_alert[A], "v@:@")
    add_method(scene_delegate, "check:", on_check[A], "v@:@")
    add_method(scene_delegate, "closeOverlay:", on_close_overlay[A], "v@:@")
    add_method(scene_delegate, "shortcut:", on_shortcut[A], "v@:@")
    add_method(scene_delegate, "presentFloating:", on_present_floating[A], "v@:@")
    add_method(scene_delegate, "presentationControllerDidDismiss:", on_floating_dismissed[A], "v@:@")
    add_method(scene_delegate, "adaptivePresentationStyleForPresentationController:traitCollection:", adaptive_style, "q@:@@")
    add_method(scene_delegate, "toastTimeout:", on_toast_timeout[A], "v@:@")
    add_method(scene_delegate, "boardPan:", on_board_pan[A], "v@:@")
    add_method(scene_delegate, "effectsDue:", on_effects_due[A], "v@:@")
    add_method(scene_delegate, "testStep:", on_test_step[A], "v@:@")
    add_method(scene_delegate, "shareTimeout:", on_share_timeout[A], "v@:@")
    add_method(scene_delegate, "locateTimeout:", on_locate_timeout[A], "v@:@")
    add_method(scene_delegate, "answerLater:", on_answer_later[A], "v@:@")
    add_method(scene_delegate, "notifyGranted:", on_notify_granted[A], "v@:@")  # (goal 92: the person's answer, on the main thread)
    add_method(scene_delegate, "userNotificationCenter:willPresentNotification:withCompletionHandler:", on_notify_present, "v@:@@@?")
    add_method(scene_delegate, "systemAppearance:previous:", on_system_appearance[A], "v@:@@")  # (goal 90: the window scene's trait change)  # (goal 89: CLLocationManagerDelegate)
    add_method(scene_delegate, "locationManagerDidChangeAuthorization:", on_loc_auth[A], "v@:@")
    add_method(scene_delegate, "locationManager:didUpdateLocations:", on_loc_update[A], "v@:@@")
    add_method(scene_delegate, "locationManager:didFailWithError:", on_loc_fail[A], "v@:@@")
    add_protocol(scene_delegate, "UIPopoverPresentationControllerDelegate")
    add_method(scene_delegate, "tableView:numberOfRowsInSection:", on_row_count[A], "q@:@q")
    add_method(scene_delegate, "tableView:cellForRowAtIndexPath:", on_row_cell[A], "@@:@@")
    add_method(scene_delegate, "tableView:didSelectRowAtIndexPath:", on_row_select[A], "v@:@@")
    add_protocol(scene_delegate, "UITextViewDelegate")
    add_protocol(scene_delegate, "UITableViewDataSource")
    add_protocol(scene_delegate, "UITableViewDelegate")
    register_class(scene_delegate)
    var canvas = new_class("MojoCanvasView", "UIImageView")
    add_method(canvas, "canvasFrame:", on_canvas_frame[A], "v@:@")
    add_method(canvas, "layoutSubviews", on_canvas_layout[A], "v@:")
    add_method(canvas, "canvasPan:", on_canvas_pan[A], "v@:@")
    add_method(canvas, "canvasPinch:", on_canvas_pinch[A], "v@:@")
    add_method(canvas, "canvasTap:", on_canvas_tap[A], "v@:@")
    add_method(canvas, "canvasDouble:", on_canvas_double[A], "v@:@")
    add_method(canvas, "canvasSecondary:", on_canvas_secondary[A], "v@:@")
    add_method(canvas, "canvasLongPress:", on_canvas_long_press[A], "v@:@")
    add_method(canvas, "canBecomeFirstResponder", can_become_first_responder, "B@:")
    add_method(canvas, "pressesBegan:withEvent:", on_canvas_presses[A], "v@:@@")
    add_method(canvas, "touchesBegan:withEvent:", on_canvas_touches_began[A], "v@:@@")
    add_method(canvas, "touchesEnded:withEvent:", on_canvas_touches_ended[A], "v@:@@")
    add_method(canvas, "touchesCancelled:withEvent:", on_canvas_touches_cancelled[A], "v@:@@")
    register_class(canvas)
    # the root view controller: its keyCommands are the screen's shortcuts (menu items that declare one)
    var controller = new_class("MojoViewController", "UIViewController")
    add_method(controller, "keyCommands", on_root_key_commands[A], "@@:")
    add_method(controller, "viewDidLayoutSubviews", on_root_layout[A], "v@:")
    add_method(controller, "canBecomeFirstResponder", can_become_first_responder, "B@:")
    register_class(controller)
    return external_call["UIApplicationMain", c_int](argc, argv, 0, ns_string("MojoAppDelegate"))
