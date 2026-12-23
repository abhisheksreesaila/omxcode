# Android host: draws a mojoui View with real Android views (TextView, Button, EditText,
# Switch, Spinner, SeekBar, LinearLayout…), created and changed from Mojo through JNI.
#
# Android calls back only Java objects, so mojoui/hosts/android/MojoActivity.java (the
# framework's one Java file) forwards every callback here: event() for taps, typing and
# choices, touch() for canvases, frame() once per display frame, row() for long lists.
# Each view's id is its node index + 1, so a callback names the node it came from.

from std.memory import Pointer
from std.memory.alloc import alloc, Layout
from std.math import sqrt

from mojoui.view import FIELD_SECRET, CANVAS_TAPS
from mojoui.hold import CANCEL
from mojoui.view import (
    TEXT, BUTTON, VSTACK, HSTACK, SPACER, FIELD, TOGGLE, DROPDOWN, SLIDER, PROGRESS, DIVIDER, SCROLL, IMAGE,
    SEGMENTED, RADIO, TEXTAREA, ALERT, TABS, NAVBAR, DATE, ICON, GRID, LAZYLIST, CANVAS, PARAGRAPH, PAN, ZOOM, TAP, PRESS, RELEASE,
    START, CENTER, END, STRETCH, BETWEEN, AUTO, Node,
    TITLE, HEADLINE, CAPTION, PROMINENT, DESTRUCTIVE, SUBTLE, ICON_ONLY, ICON_ON, TOOL, TOOL_ON, as_tool,
    TONE_WARN, TONE_GOOD, TONE_ACCENT, TONE_STRONG, CARD, CARD_WARN, CARD_GOOD,
)
from mojoui.view import DIVIDER_VERTICAL, BUTTON_DISABLED
from mojoui.theme import Look, Palette, mix, build_surface_index
from mojoui.strokeicon import icon_rgba
from mojoui.diff import Diff, SET_TEXT, SET_VALUE, SET_IMAGE, SET_FRAMES
from mojoui.app import App, Event, Runtime, budget_from_env
from mojoui.clock import now_ns
from mojoui.shared import ensure_shared
from mojoui.canvas import Surface
from mojoui.hosts.jni import Jni, fbits, log, utf16_length
from mojoui.systemask import ASK_HAPTIC, ASK_LOCATE, ASK_OPEN_URL, ASK_COPY, ASK_NOTIFY, ASK_UNNOTIFY

comptime ACTIVITY = "dev/mojoui/MojoActivity"
comptime CONTEXT = "(Landroid/content/Context;)V"
comptime CHARS = "(Ljava/lang/CharSequence;)V"
comptime MATCH = -1  # ViewGroup.LayoutParams.MATCH_PARENT
comptime WRAP = -2  # WRAP_CONTENT
# Gravity
comptime LEFT = 3
comptime RIGHT = 5
comptime TOP = 48
comptime BOTTOM = 80
comptime CENTER_H = 1
comptime CENTER_V = 16
comptime CENTERED = 17
comptime GRAVITY_START = 8388611  # Gravity.START (left, or right in a right-to-left language)
comptime GRAVITY_END = 8388613
comptime OPTION_IDS = 1_000_000  # option j of a radio group has id OPTION_IDS + j (never a node's id)


def argb(c: UInt32) -> Int:
    """A mojoui colour (RGBA, R in the low byte) as Android's ARGB int (0: transparent)."""
    return Int(((c & 0xFF000000) | ((c & 0xFF) << 16) | (c & 0xFF00) | ((c >> 16) & 0xFF)).cast[DType.int32]())


struct DroidCanvas(Copyable, Movable):
    """One Canvas on screen: its ImageView, the pixels last drawn, and the touch in progress."""

    var node: Int
    var view: Int  # global reference
    var pixels: List[UInt32]
    var wpx: Int
    var hpx: Int
    var drawn: Int
    var last_x: Float64
    var last_y: Float64
    var fresh: Bool  # no previous point to measure a drag from
    var moved: Bool
    var spread: Float64  # distance between two fingers (0: not pinching)
    var last_ns: Int
    var bitmap: Int  # global reference to a mutable Bitmap the size of the canvas, reused every frame

    def __init__(out self, node: Int, view: Int):
        self.node = node
        self.view = view
        self.pixels = List[UInt32]()
        self.wpx = 0
        self.hpx = 0
        self.drawn = -1
        self.last_x = 0
        self.last_y = 0
        self.fresh = True
        self.moved = False
        self.spread = 0
        self.last_ns = 0
        self.bitmap = 0


struct AndroidHost[A: App](Movable):
    var answering: Bool  # (answering a system ask: one that asks again isn't answered, goal 84 review)
    var rt: Runtime[Self.A]
    var jni: Jni
    var activity: Int  # global reference to the MojoActivity
    var widgets: List[Int]  # a global reference per node (0: none)
    var density: Float64  # pixels per dp (Android's point)
    var focus: Int  # text field to keep focused across the next rebuild (-1: none)
    var canvases: List[DroidCanvas]
    var ticking: Bool  # a frame callback is posted
    var skinned: Bool  # (goal 91) the theme paints native views (Theme.paint_native): its palette, look and fonts
    var look: Look  # the theme's type scale and surfaces: a tagged view paints its role, as UIKit (D-9306) and GTK do
    var look_roles: Dict[String, Int]
    var pal: Palette
    var parents: List[Int]  # each node's parent (-1: the root): the type and ink a label inherits from a role around it
    var keep_scroll: Int  # (goal 92) a global reference to the Scroll(keep=…)'s ScrollView on screen (0: none), and its name
    var keep_key: String

    def __init__(out self, env: Int, activity: Int):
        ensure_shared()
        Self.A.init_shared()
        self.answering = False
        self.rt = Runtime(Self.A())
        self.rt.watch(budget_from_env())  # MOJOUI_BUDGET_MS: the slow-frame watchdog (SLOW: lines on stdout)
        self.jni = Jni(env)
        self.activity = self.jni.keep(activity)
        self.widgets = List[Int]()
        self.focus = -1
        self.canvases = List[DroidCanvas]()
        self.ticking = False
        var res = self.jni.call(activity, "android/content/Context", "getResources", "()Landroid/content/res/Resources;")
        var metrics = self.jni.call(res, "android/content/res/Resources", "getDisplayMetrics", "()Landroid/util/DisplayMetrics;")
        self.density = self.jni.float_field(metrics, "android/util/DisplayMetrics", "density")
        self.jni.drop(metrics)
        self.jni.drop(res)
        self.skinned = False
        self.look = Look.none()
        self.look_roles = Dict[String, Int]()
        self.pal = Palette.plain()
        self.parents = List[Int]()
        self.keep_scroll = 0
        self.keep_key = ""
        # (goal 91) the system's light or dark before the first screen, as UIKit's scene does (D-9307)
        _ = self.rt.appearance(self.jni.call_bool(self.activity, ACTIVITY, "isDark", "()Z"))
        self.load_theme()

    def load_theme(mut self):
        var theme = self.rt.app.theme()
        self.pal = theme.palette.copy()
        self.look = theme.look.copy()
        self.look_roles = build_surface_index(self.look)
        self.skinned = theme.paint_native

    def dp(self, points: Int) -> Int:
        return Int(Float64(points) * self.density + 0.5)

    def quiet(mut self, on: Bool):
        """While we change views ourselves, their listeners stay quiet (a Java field: callbacks
        arrive re-entrantly, so the flag can't be a Mojo field; see docs/lessons.md)."""
        self.jni.set_bool_field(self.activity, ACTIVITY, "quiet", on)

    # ---------- small view helpers ----------

    def set_text(mut self, v: Int, text: String):
        var s = self.jni.string(text)
        _ = self.jni.call(v, "android/widget/TextView", "setText", CHARS, [s])
        self.jni.drop(s)

    def describe(mut self, v: Int, text: String):
        """The accessibility description (screen readers; tests read values and tags from it)."""
        var s = self.jni.string(text)
        _ = self.jni.call(v, "android/view/View", "setContentDescription", CHARS, [s])
        self.jni.drop(s)

    def listen(mut self, v: Int, class_name: String, setter: String, listener: String):
        _ = self.jni.call(v, class_name, setter, "(L" + listener + ";)V", [self.activity])

    def view_of(mut self, class_name: String) -> Int:
        return self.jni.new(class_name, CONTEXT, [self.activity])

    # ---------- the theme's look on Android (goal 91, D-9401) ----------
    # The Android host painted none of a theme: every card was a bare LinearLayout, every button Android's grey one, every
    # icon its name in a TextView (goal 90's screenshots). Now, as on UIKit (D-9306): the page in the palette's page colour;
    # a tagged view whose role draws a box gets its fill, corners, ring or outline, one shadow (elevation), padding, least
    # height and hairlines; a label takes the type scale, then the nearest role's font, size, weight, ink and tracking; a
    # button wearing a role takes its fill, ring, ink, type and padding; icons are Lucide from mojoui.strokeicon. Mojo picks
    # every value; MojoActivity's chrome/face/styleText/paintBox/styleButton apply them. An unskinned theme: Android's look.

    def role(self, i: Int) -> Int:
        if not self.skinned or i < 0 or i >= len(self.rt.shown.nodes):
            return -1
        ref n = self.rt.shown.nodes[i]
        return self.look_roles.get(n.name, -1) if n.name != "" else -1

    def boxed(self, k: Int) -> Bool:
        ref sf = self.look.surfaces[k]
        return (sf.fill != 0 or sf.radius_top > 0 or sf.pad_top >= 0 or len(sf.shadows) > 0 or sf.outline != 0 or sf.line_top != 0
                or sf.line_bottom != 0 or sf.min_height > 0)

    def text_role(self, i: Int) -> Int:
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
        var p = i
        while p >= 0:
            var k = self.role(p)
            if k >= 0 and self.look.surfaces[k].ink != 0:
                return self.look.surfaces[k].ink
            p = self.parents[p] if p < len(self.parents) else -1
        return 0

    def ring_of(self, k: Int) -> Tuple[UInt32, Float64]:
        """Role k's ring (a 0-blur spread shadow, CSS's 0 0 0 1px) or its outline: (colour, width in dp)."""
        ref sf = self.look.surfaces[k]
        if sf.outline != 0:
            return (sf.outline, Float64(sf.outline_w))
        for sh in sf.shadows:
            if sh.blur == 0 and sh.spread > 0:
                return (sh.color, Float64(sh.spread))
        return (UInt32(0), 0.0)

    def lift_of(self, k: Int) -> Tuple[Float64, UInt32]:
        """Role k's widest soft shadow as Android elevation: (dp, the shadow's colour). Android draws one shadow per view,
        lit from above; CSS's blur is about four times an elevation's dp."""
        var blur = -1
        var color = UInt32(0)
        for sh in self.look.surfaces[k].shadows:
            if not sh.inset and sh.blur > 0 and sh.blur > blur:
                blur = sh.blur
                color = sh.color
        return ((min(Float64(blur) / 4.0, 12.0), color) if blur > 0 else (0.0, UInt32(0)))

    def paint_role(mut self, v: Int, k: Int, pad: Bool):
        var sf = self.look.surfaces[k].copy()
        var ring = self.ring_of(k)
        var lift = self.lift_of(k)
        _ = self.jni.call(self.activity, ACTIVITY, "paintBox", "(Landroid/view/View;IFIFZFIII)V",
                          [v, argb(sf.fill), fbits(Float64(max(sf.radius_top, sf.radius_bottom, 0))), argb(ring[0]), fbits(ring[1]),
                           1 if sf.dashed else 0, fbits(lift[0]), argb(lift[1]), argb(sf.line_top), argb(sf.line_bottom)])
        if pad and sf.pad_top >= 0:
            var left = sf.pad_left if sf.pad_left >= 0 else sf.pad_x
            var right = sf.pad_right if sf.pad_right >= 0 else sf.pad_x
            _ = self.jni.call(v, "android/view/View", "setPadding", "(IIII)V", [self.dp(max(left, 0)), self.dp(sf.pad_top), self.dp(max(right, 0)), self.dp(max(sf.pad_bottom, 0))])
        if sf.min_height > 0:
            _ = self.jni.call(v, "android/view/View", "setMinimumHeight", "(I)V", [self.dp(sf.min_height)])

    def text_gravity(self, node: Node) -> Int:
        """GTK's and UIKit's rule (goal 88): a text given a width, or .align(START), reads from the leading edge."""
        if node.w > 0 or node.align_items == START:
            return GRAVITY_START | CENTER_V
        if node.align_items == END:
            return GRAVITY_END | CENTER_V
        return CENTERED

    def style_label(mut self, v: Int, i: Int, node: Node):
        ref ts = self.look.type
        var style = node.style
        var size = ts.title if style == TITLE else (ts.headline if style == HEADLINE else (ts.caption if style == CAPTION else ts.body))
        var weight = 600 if style == TITLE or style == HEADLINE else 400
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
        if node.value == TONE_WARN:
            ink = self.pal.warn
        elif node.value == TONE_GOOD:
            ink = self.pal.good
        elif node.value == TONE_ACCENT:
            ink = self.pal.accent
        elif node.value == TONE_STRONG:
            ink = self.pal.ink
            weight = max(weight, 600)
        var fam = self.jni.string(family)
        _ = self.jni.call(self.activity, ACTIVITY, "styleText", "(Landroid/widget/TextView;Ljava/lang/String;IFIFZI)V",
                          [v, fam, weight, fbits(size), argb(ink), fbits(tracking), 1 if one_line else 0, self.text_gravity(node)])
        self.jni.drop(fam)

    def icon_bitmap(mut self, name: String, dp: Int, ink: UInt32) -> Int:
        """A Lucide icon (mojoui.strokeicon, the stroke the web draws) as an Android Bitmap, dp × dp at this density."""
        var side = max(self.dp(dp), 1)
        var px = icon_rgba(name, side, ink, 2.0)
        var ints = List[Int32](length=len(px), fill=0)
        for k in range(len(px)):
            ints[k] = Int32(px[k].cast[DType.int32]())
        var arr = self.jni.ints(ints)
        var bmp = self.jni.call(self.activity, ACTIVITY, "bitmapOf", "([III)Landroid/graphics/Bitmap;", [arr, side, side])
        self.jni.drop(arr)
        return bmp

    def style_button(mut self, b: Int, i: Int, node: Node):
        """A button in the theme: its role's box and type when it wears one, else the theme's own for its style."""
        var style = node.style
        var own = self.role(i)
        var fill = UInt32(0)
        var radius = Float64(self.look.controls.button_radius if self.look.controls.button_radius > 0 else 10)
        var ring = (UInt32(0), 0.0)
        var ink = self.pal.ink
        var family = self.look.type.family
        var weight = 500
        var size = self.look.type.body
        var pad_v = 8.0
        var pad_h = 14.0
        var min_h = 40.0
        var lift = (0.0, UInt32(0))
        var icon_ink = UInt32(0)
        var glyph = self.look.controls.glyph if self.look.controls.glyph > 0 else 18
        var top = style == TOOL or style == TOOL_ON
        if own >= 0 and self.boxed(own):
            ref sf = self.look.surfaces[own]
            fill = sf.fill
            radius = Float64(max(sf.radius_top, sf.radius_bottom, 0))
            ring = self.ring_of(own)
            ink = sf.ink if sf.ink != 0 else self.pal.ink
            if sf.font != "":
                family = sf.font
            if sf.font_weight > 0:
                weight = sf.font_weight
            if sf.font_size > 0:
                size = sf.font_size
            if sf.pad_top >= 0:
                pad_v = Float64(sf.pad_top)
                pad_h = Float64(sf.pad_x if sf.pad_x >= 0 else 14)
            if sf.min_height > 0:
                min_h = Float64(sf.min_height)
            if sf.icon_size > 0:
                glyph = sf.icon_size
            icon_ink = sf.icon_ink
            lift = self.lift_of(own)
        elif top:  # a tool, a tab bar's tab: its icon above a small title, no box; the chosen one in the ink
            ink = self.pal.ink if style == TOOL_ON else self.pal.ink2
            size = self.look.controls.tool_font if self.look.controls.tool_font > 0 else 11.0
            weight = 600 if style == TOOL_ON else 500
            pad_v = 6
            pad_h = 4
            min_h = 44
            glyph = 22
        elif style == PROMINENT:
            fill = self.pal.accent
            ink = self.pal.accent_ink
            weight = 600
        elif style == DESTRUCTIVE:
            fill = self.pal.card
            ring = (self.pal.line, 1.0)
            ink = self.pal.bad
        elif style == SUBTLE or style == ICON_ONLY:
            pass
        elif style == ICON_ON:
            fill = self.pal.raised
        else:  # PLAIN: a quiet card-coloured button with a hairline ring
            fill = self.pal.card
            ring = (self.pal.line, 1.0)
        var bmp = 0
        if node.hint != "":
            bmp = self.icon_bitmap(node.hint, glyph, icon_ink if icon_ink != 0 else ink)
        if (style == ICON_ONLY or style == ICON_ON) and node.hint != "":
            self.set_text(b, "")
            pad_h = pad_v
        var fam = self.jni.string(family)
        _ = self.jni.call(self.activity, ACTIVITY, "styleButton",
                          "(Landroid/widget/Button;IFIFILjava/lang/String;IFFFFLandroid/graphics/Bitmap;FZFI)V",
                          [b, argb(fill), fbits(radius), argb(ring[0]), fbits(ring[1]), argb(ink), fam, weight, fbits(size),
                           fbits(pad_v), fbits(pad_h), fbits(min_h), bmp, fbits(Float64(glyph)), 1 if top else 0, fbits(lift[0]), argb(lift[1])])
        self.jni.drop(fam)
        if bmp != 0:
            self.jni.drop(bmp)
        if node.align_items == START and style != ICON_ONLY and style != ICON_ON:
            _ = self.jni.call(b, "android/widget/TextView", "setGravity", "(I)V", [GRAVITY_START | CENTER_V])
        if (style == ICON_ONLY or style == ICON_ON) and min_h > 0:  # (an icon button: as wide as it is high, as UIKit's)
            _ = self.jni.call(b, "android/widget/TextView", "setMinWidth", "(I)V", [self.dp(Int(min_h))])
            # (Android draws a leading icon at the left padding, and with no words there's nothing to centre it with: the
            # padding is half the room the icon leaves, so it sits in the middle of the round button; review round 2)
            var side = self.dp(max(Int(min_h) - glyph, 0)) // 2
            _ = self.jni.call(b, "android/widget/TextView", "setCompoundDrawablePadding", "(I)V", [0])
            _ = self.jni.call(b, "android/widget/TextView", "setPadding", "(IIII)V", [side, 0, 0, 0])
            _ = self.jni.call(b, "android/widget/TextView", "setGravity", "(I)V", [GRAVITY_START | CENTER_V])

    def set_icon(mut self, v: Int, i: Int, name: String, size: Int):
        var up = self.role_ink(i)
        var bmp = self.icon_bitmap(name, size if size > 0 else 24, up if up != 0 else self.pal.ink)
        _ = self.jni.call(v, "android/widget/ImageView", "setImageBitmap", "(Landroid/graphics/Bitmap;)V", [bmp])
        self.jni.drop(bmp)
        ref n = self.rt.shown.nodes[i]
        self.describe(v, n.name if n.name != "" else name)  # (its tag when it has one: the tests' hook, as every other view)

    # ---------- building ----------

    def build(mut self, i: Int) -> Int:
        """Creates the Android view for node i (and its children); returns a local reference."""
        var node = self.rt.shown.nodes[i].copy()
        node.style = as_tool(node.style) if node.kind == BUTTON else node.style  # (inline tools: drawn as tools here, as UIKit)
        var v: Int
        var shown = 0  # what goes into the parent when it isn't v itself (a label wearing a box)
        if node.kind == ICON:  # (goal 91) a Lucide icon, never its name in words
            v = self.view_of("android/widget/ImageView")
            self.set_icon(v, i, node.text, node.size)
        elif node.kind == TEXT or node.kind == PARAGRAPH or node.kind == DATE or node.kind == ALERT:  # (a Paragraph: its plain words; its runs' looks: not yet)
            v = self.view_of("android/widget/TextView")
            var look = "TextAppearance_DeviceDefault_Small" if node.style == CAPTION else (
                "TextAppearance_DeviceDefault_Large" if node.style == TITLE or node.style == HEADLINE else "TextAppearance_DeviceDefault")
            _ = self.jni.call(v, "android/widget/TextView", "setTextAppearance", "(I)V", [self.jni.static_int("android/R$style", look)])
            self.set_text(v, node.text)
            var size = 16.0
            if node.style == TITLE:
                size = 28.0
            elif node.style == HEADLINE:
                size = 18.0
            elif node.style == CAPTION:
                size = 13.0
                _ = self.jni.call(v, "android/widget/TextView", "setTextColor", "(I)V", [0xFF8E8E93])
            _ = self.jni.call(v, "android/widget/TextView", "setTextSize", "(F)V", [fbits(size)])
            if node.style == TITLE or node.style == HEADLINE:
                _ = self.jni.call(v, "android/widget/TextView", "setTypeface", "(Landroid/graphics/Typeface;I)V", [0, 1])
            if node.max_w != 0:
                _ = self.jni.call(v, "android/widget/TextView", "setMaxWidth", "(I)V", [self.dp(node.max_w)])
                if node.fills:  # fill + max width: exactly the max (when there's room), like the other hosts
                    _ = self.jni.call(v, "android/widget/TextView", "setMinWidth", "(I)V", [self.dp(node.max_w)])
            _ = self.jni.call(v, "android/widget/TextView", "setGravity", "(I)V", [self.text_gravity(node)])
            if self.skinned and not self.look.is_none():
                self.style_label(v, i, node)
            elif self.skinned:
                _ = self.jni.call(v, "android/widget/TextView", "setTextColor", "(I)V", [argb(self.pal.ink2 if node.style == CAPTION else self.pal.ink)])
            if node.kind == ALERT:  # (alerts come in a later goal)
                _ = self.jni.call(v, "android/view/View", "setVisibility", "(I)V", [8])
            var own = self.role(i)
            if own >= 0 and self.boxed(own):  # a label wearing a box (a kind's tag, a pill): it sits in a box that wears it
                if max(self.look.surfaces[own].radius_top, self.look.surfaces[own].radius_bottom) >= 100:
                    _ = self.jni.call(v, "android/widget/TextView", "setMaxLines", "(I)V", [1])
                var box = self.view_of("android/widget/LinearLayout")
                _ = self.jni.call(box, "android/widget/LinearLayout", "setGravity", "(I)V", [CENTERED])
                _ = self.jni.call(box, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [v])
                self.paint_role(box, own, True)
                self.describe(box, node.name)
                shown = box
        elif node.kind == BUTTON:
            v = self.view_of("android/widget/Button")
            self.set_text(v, node.text)
            _ = self.jni.call(v, "android/widget/TextView", "setAllCaps", "(Z)V", [0])
            if node.value == BUTTON_DISABLED:  # (View.disabled(): greyed, no click, goal 106 C7; unverified on the emulator)
                _ = self.jni.call(v, "android/view/View", "setEnabled", "(Z)V", [0])
            if node.style == PROMINENT:
                var tint = self.jni.static_call("android/content/res/ColorStateList", "valueOf", "(I)Landroid/content/res/ColorStateList;", [0xFF0A84FF])
                _ = self.jni.call(v, "android/view/View", "setBackgroundTintList", "(Landroid/content/res/ColorStateList;)V", [tint])
                _ = self.jni.call(v, "android/widget/TextView", "setTextColor", "(I)V", [0xFFFFFFFF])
                self.jni.drop(tint)
            elif node.style == DESTRUCTIVE:
                _ = self.jni.call(v, "android/widget/TextView", "setTextColor", "(I)V", [0xFFFF453A])
            if self.skinned and not self.look.is_none():  # (goal 91) the theme's button: its role's, else its style's
                self.style_button(v, i, node)
            self.listen(v, "android/view/View", "setOnClickListener", "android/view/View$OnClickListener")
        elif node.kind == FIELD or node.kind == TEXTAREA:
            v = self.view_of("android/widget/EditText")
            self.set_text(v, node.text)
            var hint = self.jni.string(node.hint)
            _ = self.jni.call(v, "android/widget/TextView", "setHint", CHARS, [hint])
            self.jni.drop(hint)
            if node.kind == FIELD:
                _ = self.jni.call(v, "android/widget/TextView", "setSingleLine", "(Z)V", [1])
                _ = self.jni.call(v, "android/widget/TextView", "setImeOptions", "(I)V", [6])  # Done
                if node.style == FIELD_SECRET:  # .secret(): TYPE_CLASS_TEXT | TYPE_TEXT_VARIATION_PASSWORD (masked, no suggestions)
                    _ = self.jni.call(v, "android/widget/TextView", "setInputType", "(I)V", [0x81])
                self.listen(v, "android/widget/TextView", "setOnEditorActionListener", "android/widget/TextView$OnEditorActionListener")
            else:
                _ = self.jni.call(v, "android/widget/TextView", "setMinLines", "(I)V", [3])
            var watcher = self.jni.call(self.activity, ACTIVITY, "typing", "(I)Landroid/text/TextWatcher;", [i + 1])
            _ = self.jni.call(v, "android/widget/TextView", "addTextChangedListener", "(Landroid/text/TextWatcher;)V", [watcher])
            self.jni.drop(watcher)
        elif node.kind == TOGGLE:
            v = self.view_of("android/widget/Switch")
            self.set_text(v, node.text)
            _ = self.jni.call(v, "android/widget/CompoundButton", "setChecked", "(Z)V", [node.value])
            self.listen(v, "android/widget/CompoundButton", "setOnCheckedChangeListener", "android/widget/CompoundButton$OnCheckedChangeListener")
        elif node.kind == DROPDOWN:
            v = self.view_of("android/widget/Spinner")
            var items = self.jni.strings(node.options)
            var layout = self.jni.static_int("android/R$layout", "simple_spinner_dropdown_item")
            var adapter = self.jni.new("android/widget/ArrayAdapter", "(Landroid/content/Context;I[Ljava/lang/Object;)V", [self.activity, layout, items])
            _ = self.jni.call(v, "android/widget/AdapterView", "setAdapter", "(Landroid/widget/Adapter;)V", [adapter])
            _ = self.jni.call(v, "android/widget/AbsSpinner", "setSelection", "(IZ)V", [node.value, 0])
            self.listen(v, "android/widget/AdapterView", "setOnItemSelectedListener", "android/widget/AdapterView$OnItemSelectedListener")
            self.jni.drop(adapter)
            self.jni.drop(items)
        elif node.kind == SLIDER:
            v = self.view_of("android/widget/SeekBar")
            _ = self.jni.call(v, "android/widget/ProgressBar", "setMax", "(I)V", [100])
            _ = self.jni.call(v, "android/widget/ProgressBar", "setProgress", "(I)V", [node.value])
            _ = self.jni.call(v, "android/widget/AbsSeekBar", "setKeyProgressIncrement", "(I)V", [1])
            self.describe(v, String(node.value))
            self.listen(v, "android/widget/SeekBar", "setOnSeekBarChangeListener", "android/widget/SeekBar$OnSeekBarChangeListener")
        elif node.kind == PROGRESS:
            var style = self.jni.static_int("android/R$attr", "progressBarStyleHorizontal")
            v = self.jni.new("android/widget/ProgressBar", "(Landroid/content/Context;Landroid/util/AttributeSet;I)V", [self.activity, 0, style])
            _ = self.jni.call(v, "android/widget/ProgressBar", "setMax", "(I)V", [100])
            _ = self.jni.call(v, "android/widget/ProgressBar", "setProgress", "(I)V", [node.value])
            self.describe(v, String(node.value))
        elif node.kind == DIVIDER or node.kind == SPACER:
            v = self.view_of("android/view/View")
            if node.kind == DIVIDER:
                _ = self.jni.call(v, "android/view/View", "setBackgroundColor", "(I)V", [0x40888888])
        elif node.kind == IMAGE:
            v = self.view_of("android/widget/ImageView")
            self.show_pixels(v, node.pixels, node.spacing, node.size)
            self.describe(v, String(node.spacing) + "x" + String(node.size))
        elif node.kind == CANVAS:
            v = self.view_of("android/widget/ImageView")
            var fit = self.jni.static_object("android/widget/ImageView$ScaleType", "FIT_XY", "Landroid/widget/ImageView$ScaleType;")
            _ = self.jni.call(v, "android/widget/ImageView", "setScaleType", "(Landroid/widget/ImageView$ScaleType;)V", [fit])
            self.jni.drop(fit)
            self.listen(v, "android/view/View", "setOnTouchListener", "android/view/View$OnTouchListener")
            if node.spacing == CANVAS_TAPS:  # (goal 92: Canvas(taps=True): MojoActivity.onTouch lets the ScrollView take a drag over it)
                var taps = self.jni.string("taps")
                _ = self.jni.call(v, "android/view/View", "setTag", "(Ljava/lang/Object;)V", [taps])
                self.jni.drop(taps)
            self.canvases.append(DroidCanvas(i, self.jni.keep(v)))
        elif node.kind == SEGMENTED or node.kind == TABS or node.kind == RADIO:
            v = self.view_of("android/widget/RadioGroup")
            _ = self.jni.call(v, "android/widget/LinearLayout", "setOrientation", "(I)V", [1 if node.kind == RADIO else 0])
            for j in range(len(node.options)):
                var b = self.view_of("android/widget/RadioButton")
                self.set_text(b, node.options[j])
                if node.kind != RADIO:  # segments: no circles; the chosen one is highlighted
                    _ = self.jni.call(b, "android/widget/CompoundButton", "setButtonDrawable", "(Landroid/graphics/drawable/Drawable;)V", [0])
                    var pad = self.dp(14)
                    _ = self.jni.call(b, "android/view/View", "setPadding", "(IIII)V", [pad, self.dp(10), pad, self.dp(10)])
                    var states = self.jni.new("android/graphics/drawable/StateListDrawable", "()V", [])
                    var checked = self.jni.ints([Int32(self.jni.static_int("android/R$attr", "state_checked"))])
                    var fill = self.jni.new("android/graphics/drawable/ColorDrawable", "(I)V", [0x330A84FF])
                    _ = self.jni.call(states, "android/graphics/drawable/StateListDrawable", "addState", "([ILandroid/graphics/drawable/Drawable;)V", [checked, fill])
                    _ = self.jni.call(b, "android/view/View", "setBackground", "(Landroid/graphics/drawable/Drawable;)V", [states])
                    self.jni.drop(fill)
                    self.jni.drop(checked)
                    self.jni.drop(states)
                _ = self.jni.call(b, "android/view/View", "setId", "(I)V", [OPTION_IDS + j])
                _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [b])
                self.jni.drop(b)
            if node.value >= 0:
                _ = self.jni.call(v, "android/widget/RadioGroup", "check", "(I)V", [OPTION_IDS + node.value])
            # (value < 0: none chosen, goal 106 C7; a new RadioGroup has nothing checked)
            self.listen(v, "android/widget/RadioGroup", "setOnCheckedChangeListener", "android/widget/RadioGroup$OnCheckedChangeListener")
            self.describe(v, "segmented" if node.kind == SEGMENTED else ("tabs" if node.kind == TABS else "radio"))
        elif node.kind == LAZYLIST:
            v = self.view_of("android/widget/ListView")
            var adapter = self.jni.call(self.activity, ACTIVITY, "rows", "(II)Landroid/widget/BaseAdapter;", [i + 1, node.value])
            _ = self.jni.call(v, "android/widget/ListView", "setAdapter", "(Landroid/widget/ListAdapter;)V", [adapter])
            self.jni.drop(adapter)
            self.listen(v, "android/widget/AdapterView", "setOnItemClickListener", "android/widget/AdapterView$OnItemClickListener")
        elif node.kind == SCROLL:
            v = self.view_of("android/widget/ScrollView")
            if node.hint != "" and self.keep_scroll == 0:  # (goal 92: Scroll(keep=…): its place outlives a rebuild under its name)
                self.keep_scroll = self.jni.keep(v)
                self.keep_key = node.hint
            for c in node.children:
                var child = self.build(c)
                var params = self.params(node, self.rt.shown.nodes[c].copy(), 0)
                _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", [child, params])
                self.jni.drop(params)
                self.jni.drop(child)
        else:  # stacks, grids and nav bars: LinearLayouts (MojoActivity.Stack: a filling child counts at its natural size)
            v = self.view_of(ACTIVITY + "$Stack")
            var vertical = node.kind == VSTACK or node.kind == GRID
            _ = self.jni.call(v, "android/widget/LinearLayout", "setOrientation", "(I)V", [1 if vertical else 0])
            _ = self.jni.call(v, "android/widget/LinearLayout", "setGravity", "(I)V", [self.gravity(node, vertical)])
            var between = node.justify_items == BETWEEN
            for c in node.children:
                if self.rt.shown.nodes[c].grows:
                    between = False  # a growing child takes the free space itself
            if node.kind == NAVBAR and node.msg != 0:
                var back = self.view_of("android/widget/Button")
                self.set_text(back, "‹ Back")
                _ = self.jni.call(back, "android/view/View", "setId", "(I)V", [i + 1])
                self.listen(back, "android/view/View", "setOnClickListener", "android/view/View$OnClickListener")
                _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [back])
                self.jni.drop(back)
            if node.kind == NAVBAR:
                var title = self.view_of("android/widget/TextView")
                self.set_text(title, node.text)
                _ = self.jni.call(title, "android/widget/TextView", "setTextSize", "(F)V", [fbits(22)])
                _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [title])
                self.jni.drop(title)
            for k in range(len(node.children)):
                var c = node.children[k]
                if between and k > 0:
                    var gap = self.view_of("android/view/View")
                    var gp = self.jni.new("android/widget/LinearLayout$LayoutParams", "(IIF)V", [0, 0, fbits(1)])
                    _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", [gap, gp])
                    self.jni.drop(gp)
                    self.jni.drop(gap)
                var child = self.build(c)
                var params = self.params(node, self.rt.shown.nodes[c].copy(), k)
                _ = self.jni.call(v, "android/view/ViewGroup", "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", [child, params])
                self.jni.drop(params)
                self.jni.drop(child)
            var own = self.role(i)
            var card_role = self.look_roles.get("card", -1) if self.skinned and vertical and node.style == CARD else -1
            if own >= 0 and self.boxed(own):  # (goal 91: a tagged stack paints its role: a card, a pass, the tab bar)
                self.paint_role(v, own, node.pad_v == 0 and node.pad_h == 0)
            elif card_role >= 0:
                self.paint_role(v, card_role, False)
            elif self.skinned and vertical and node.style != 0:  # a Card without a theme card: a raised panel
                var tint = self.pal.card
                if node.style == CARD_WARN:
                    tint = mix(self.pal.card, self.pal.warn, 0.09)
                elif node.style == CARD_GOOD:
                    tint = mix(self.pal.card, self.pal.good, 0.08)
                _ = self.jni.call(self.activity, ACTIVITY, "paintBox", "(Landroid/view/View;IFIFZFIII)V",
                                  [v, argb(tint), fbits(12), argb(self.pal.line), fbits(1), 0, fbits(0), 0, 0, 0])
        if node.kind != NAVBAR:
            _ = self.jni.call(v, "android/view/View", "setId", "(I)V", [i + 1])
        if node.pad_v != 0 or node.pad_h != 0:
            _ = self.jni.call(v, "android/view/View", "setPadding", "(IIII)V", [self.dp(node.pad_h), self.dp(node.pad_v), self.dp(node.pad_h), self.dp(node.pad_v)])
        if node.min_w != 0:
            _ = self.jni.call(v, "android/view/View", "setMinimumWidth", "(I)V", [self.dp(node.min_w)])
        if node.name != "" and node.kind != SLIDER and node.kind != PROGRESS and node.kind != IMAGE and node.kind != ICON:
            self.describe(v, node.name)
        if node.kind == BUTTON and self.skinned and not self.look.is_none() and node.hint != "" and (node.style == ICON_ONLY or node.style == ICON_ON):
            self.describe(v, node.text)  # (it shows only its icon: its title is its accessible name, as UIKit's label; D-9408)
        self.widgets[i] = self.jni.keep(v)
        if shown != 0:  # (its box goes in the parent; the label stays the node's widget, for patches)
            self.jni.drop(v)
            return shown
        return v

    def gravity(self, node: Node, vertical: Bool) -> Int:
        """A stack's align (across it) and justify (along it) as Android gravity."""
        var cross = CENTER_H if vertical else CENTER_V
        if node.align_items == START:
            cross = LEFT if vertical else TOP
        elif node.align_items == END:
            cross = RIGHT if vertical else BOTTOM
        var along = TOP if vertical else LEFT
        if node.justify_items == CENTER:
            along = CENTER_V if vertical else CENTER_H
        elif node.justify_items == END:
            along = BOTTOM if vertical else RIGHT
        return cross | along

    def default_width(self, n: Node) -> Int:
        """A control's own width when the app doesn't size it (as on the other hosts)."""
        if n.kind == FIELD:
            return 220
        if n.kind == SLIDER or n.kind == PROGRESS:
            return 240
        if n.kind == DIVIDER:
            return 1 if n.value == DIVIDER_VERTICAL else 280  # (Divider(vertical=True): 1 dp wide, goal 106 C7)
        if n.kind == LAZYLIST:
            return 340
        if n.kind == CANVAS:
            return 320
        return 0

    def params(mut self, parent: Node, n: Node, k: Int) -> Int:
        """LinearLayout.LayoutParams for child n of `parent` (k-th child): the child's layout settings."""
        var vertical = parent.kind != HSTACK
        # (a Divider in a row stands up on its own, as on every host, unless the app gave it a width: then it keeps that
        # width lying down, as GTK's sized_width() check and AppKit's; Divider(vertical=True) stands up anywhere)
        var upright = n.kind == DIVIDER and (n.value == DIVIDER_VERTICAL or (not vertical and not n.sized_width()))
        var w = WRAP
        var h = WRAP
        var weight = 0.0
        if n.w != 0:
            w = self.dp(n.w)
        elif (n.fills and vertical) or (parent.align_items == STRETCH and vertical) or n.kind == SCROLL and vertical:
            w = MATCH
        elif parent.kind == SCROLL and (n.kind == VSTACK or n.kind == HSTACK):
            w = MATCH  # (a stack that is a Scroll's content spans it, as GTK's scrolled window gives its child the width; only stacks, as on the web: goal 84, D-9006)
        elif n.grows and not vertical:
            w = 0
            weight = 1
        elif upright:
            w = self.dp(1)  # (not the lying rule's 280 dp: a row's filled Divider was a grey block as tall as the row)
        elif self.default_width(n) != 0:
            w = self.dp(self.default_width(n))
        if n.h != 0:
            h = self.dp(n.h)
        elif (n.fills and not vertical) or (parent.align_items == STRETCH and not vertical):
            h = MATCH
        elif n.grows and vertical:
            h = 0
            weight = 1
        elif n.kind == DIVIDER:
            h = self.dp(28 if upright else 1)
        elif n.kind == SCROLL or n.kind == LAZYLIST:
            h = self.dp(n.size)
        elif n.kind == IMAGE:
            h = self.dp(n.size)
            w = self.dp(n.spacing) if n.w == 0 else w
        elif n.kind == CANVAS:
            h = self.dp(240)
        if n.kind == SPACER:
            weight = 1
            # (0 x 0, as add_flexible_space: a plain View measures WRAP_CONTENT as all the room it's offered, so a Spacer in a
            # row took the whole screen's height and pushed the chat below its header off the screen: goal 106 C3)
            if n.w == 0:
                w = 0
            if n.h == 0:
                h = 0
        if n.fills and n.max_w != 0 and vertical:  # as wide as its max (the text view sizes itself)
            w = WRAP
        var p = self.jni.new("android/widget/LinearLayout$LayoutParams", "(IIF)V", [w, h, fbits(weight)])
        if k > 0 and parent.kind != SCROLL:
            var gap = self.dp(parent.spacing)
            _ = self.jni.call(p, "android/view/ViewGroup$MarginLayoutParams", "setMargins", "(IIII)V", [0 if vertical else gap, gap if vertical else 0, 0, 0])
        return p

    def add_flexible_space(mut self, parent: Int):
        var gap = self.view_of("android/view/View")
        var gp = self.jni.new("android/widget/LinearLayout$LayoutParams", "(IIF)V", [0, 0, fbits(1)])
        _ = self.jni.call(parent, "android/view/ViewGroup", "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", [gap, gp])
        self.jni.drop(gp)
        self.jni.drop(gap)

    def show(mut self):
        """(Re)builds the whole screen from rt.shown."""
        self.quiet(True)
        var kept_key = self.keep_key  # (goal 92: where the old screen's Scroll(keep=…) was, under its name)
        var kept_y = -1
        if self.keep_scroll != 0:
            kept_y = self.jni.call_int(self.keep_scroll, "android/view/View", "getScrollY", "()I")
            self.jni.forget(self.keep_scroll)
        self.keep_scroll = 0
        self.keep_key = ""
        for w in self.widgets:
            self.jni.forget(w)
        for ref c in self.canvases:
            self.jni.forget(c.view)
            self.jni.forget(c.bitmap)
        self.widgets = List[Int](length=len(self.rt.shown.nodes), fill=0)
        self.canvases = List[DroidCanvas]()
        self.load_theme()
        self.parents = List[Int](length=len(self.rt.shown.nodes), fill=-1)
        for k in range(len(self.rt.shown.nodes)):
            for c in self.rt.shown.nodes[k].children:
                if 0 <= c < len(self.parents):
                    self.parents[c] = k
        if self.skinned:  # (goal 91) the page colour behind everything, no action bar, the bars' icons readable on it
            _ = self.jni.call(self.activity, ACTIVITY, "chrome", "(IZ)V", [argb(self.pal.page), 0 if self.pal.dark else 1])
        var root = self.build(0)
        var full = self.rt.shown.nodes[0].grows or self.rt.shown.nodes[0].fills
        if full:  # the screen fills the window
            var frame = self.view_of("android/widget/FrameLayout")  # takes the system bars' insets (as padding),
            if self.skinned:
                _ = self.jni.call(frame, "android/view/View", "setBackgroundColor", "(I)V", [argb(self.pal.page)])
            _ = self.jni.call(frame, "android/view/View", "setFitsSystemWindows", "(Z)V", [1])  # keeping the root's own padding
            _ = self.jni.call(frame, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [root])
            _ = self.jni.call(self.activity, "android/app/Activity", "setContentView", "(Landroid/view/View;)V", [frame])
            self.jni.drop(frame)
        else:  # centred, scrolling if taller than the screen
            # (Flexible space above and below centres it when it fits and shrinks to nothing
            # when it doesn't; centring by gravity would push its top off screen, unscrollable.)
            var holder = self.view_of("android/widget/LinearLayout")
            _ = self.jni.call(holder, "android/widget/LinearLayout", "setOrientation", "(I)V", [1])
            _ = self.jni.call(holder, "android/widget/LinearLayout", "setGravity", "(I)V", [CENTER_H])
            self.add_flexible_space(holder)
            var pad = self.dp(24)
            _ = self.jni.call(holder, "android/view/View", "setPadding", "(IIII)V", [pad, pad, pad, pad])
            ref top = self.rt.shown.nodes[0]  # the screen's own size settings
            var p = self.jni.new("android/widget/LinearLayout$LayoutParams", "(II)V", [self.dp(top.w) if top.w != 0 else WRAP, self.dp(top.h) if top.h != 0 else WRAP])
            _ = self.jni.call(holder, "android/view/ViewGroup", "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", [root, p])
            self.add_flexible_space(holder)
            var scroll = self.view_of("android/widget/ScrollView")
            _ = self.jni.call(scroll, "android/widget/ScrollView", "setFillViewport", "(Z)V", [1])
            if self.skinned:
                _ = self.jni.call(scroll, "android/view/View", "setBackgroundColor", "(I)V", [argb(self.pal.page)])
            _ = self.jni.call(scroll, "android/view/View", "setFitsSystemWindows", "(Z)V", [1])  # Android 15+ draws edge to edge
            _ = self.jni.call(scroll, "android/view/ViewGroup", "addView", "(Landroid/view/View;)V", [holder])
            _ = self.jni.call(self.activity, "android/app/Activity", "setContentView", "(Landroid/view/View;)V", [scroll])
            self.jni.drop(p)
            self.jni.drop(holder)
            self.jni.drop(scroll)
        self.jni.drop(root)
        if self.keep_scroll != 0 and self.keep_key == kept_key and kept_y > 0:  # (goal 92: the same name: put back once it's laid out)
            _ = self.jni.call(self.activity, ACTIVITY, "keepScroll", "(Landroid/widget/ScrollView;I)V", [self.keep_scroll, kept_y])
        elif self.keep_scroll != 0 and self.keep_key != kept_key:
            log("SCROLL: top " + self.keep_key)
        if 0 <= self.focus < len(self.widgets) and self.rt.shown.nodes[self.focus].kind == FIELD:
            var f = self.widgets[self.focus]  # keep typing in the new field, cursor at the end
            _ = self.jni.call_bool(f, "android/view/View", "requestFocus", "()Z")
            _ = self.jni.call(f, "android/widget/EditText", "setSelection", "(I)V", [utf16_length(self.rt.shown.nodes[self.focus].text)])
        self.focus = -1
        self.quiet(False)
        self.tick_soon()

    def apply(mut self, d: Diff):
        """The change on screen first, then the system asks it made: taken (so they never pile up), logged as the desktop
        hosts print them, and one that wants an answer hears "not on Android yet", applied after the change that asked
        (goal 84 review: the answer is the newer change)."""
        self.apply_diff(d)
        for a in self.rt.take_asks():
            log("ASK: " + a.line())
            if a.kind == ASK_HAPTIC:  # (goal 89: performHapticFeedback / VibrationEffect, MojoActivity.haptic)
                var style = self.jni.string(a.title)
                _ = self.jni.call(self.activity, ACTIVITY, "haptic", "(Ljava/lang/String;)V", [style])
                self.jni.drop(style)
                continue
            if a.kind == ASK_LOCATE:  # (goal 89: LocationManager; answered later through MojoActivity.answer → android_answer)
                _ = self.jni.call(self.activity, ACTIVITY, "locate", "(I)V", [a.msg])
                continue
            if a.kind == ASK_OPEN_URL or a.kind == ASK_COPY or a.kind == ASK_NOTIFY:  # (goal 92: MojoActivity.openUrl, copy, notifyAt)
                var why: String
                var t = self.jni.string(a.title)
                if a.kind == ASK_NOTIFY:
                    var id = self.jni.string(a.notify_id())
                    var body = self.jni.string(a.path)
                    var r = self.jni.call(self.activity, ACTIVITY, "notifyAt", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;JI)Ljava/lang/String;",
                                          [id, t, body, a.notify_delay() * 1000, a.msg])
                    why = self.jni.text(r)
                    self.jni.drop(r)
                    self.jni.drop(body)
                    self.jni.drop(id)
                else:
                    var r = self.jni.call(self.activity, ACTIVITY, "openUrl" if a.kind == ASK_OPEN_URL else "copy", "(Ljava/lang/String;)Ljava/lang/String;", [t])
                    why = self.jni.text(r)
                    self.jni.drop(r)
                self.jni.drop(t)
                var done = "opened" if a.kind == ASK_OPEN_URL else ("copied" if a.kind == ASK_COPY else "scheduled")
                if why != "waiting for permission":  # (else MojoActivity answers once the person decides: "scheduled" or why not)
                    self.answer_now(a.msg, done if why == "" else why)
                continue
            if a.kind == ASK_UNNOTIFY:
                var id = self.jni.string(a.notify_id())
                _ = self.jni.call(self.activity, ACTIVITY, "unnotify", "(Ljava/lang/String;)V", [id])
                self.jni.drop(id)
                continue
            if a.msg != 0 and not self.answering:  # (an answer that asks again is logged, not answered: no endless loop)
                self.answering = True
                var e = self.rt.dispatch(Event(a.msg, "not on Android yet: " + a.kind_name(), 0))
                self.apply(e)
                self.answering = False

    def answer_now(mut self, msg: Int, text: String):
        """(goal 92) An ask's answer, now, after the change that asked (an answer that asks again isn't answered: no loop)."""
        if msg != 0 and not self.answering:
            self.answering = True
            var e = self.rt.dispatch(Event(msg, text, 0))
            self.apply(e)
            self.answering = False

    def apply_diff(mut self, d: Diff):
        if d.rebuild:
            self.show()
            return
        self.quiet(True)
        for p in d.patches:
            var v = self.widgets[p.node]
            var kind = self.rt.shown.nodes[p.node].kind
            if v == 0:
                continue
            if p.op == SET_TEXT and kind == ICON:
                self.set_icon(v, p.node, p.text, self.rt.shown.nodes[p.node].size)
            elif p.op == SET_TEXT and kind == BUTTON and self.skinned and not self.look.is_none() and self.rt.shown.nodes[p.node].hint != "" and (
                    self.rt.shown.nodes[p.node].style == ICON_ONLY or self.rt.shown.nodes[p.node].style == ICON_ON):
                self.describe(v, p.text)  # (an icon button shows no words: its title is its accessible name, as at build)
            elif p.op == SET_TEXT and (kind == TEXT or kind == PARAGRAPH or kind == BUTTON or kind == TOGGLE or kind == DATE):
                self.set_text(v, p.text)
                # (TextView only invalidates when its box keeps its size (a filling text, a same-height line), but its own
                # width changed: the stacks above keep children's own widths until a layout request, so ask for one: D-10762)
                _ = self.jni.call(v, "android/view/View", "requestLayout", "()V")
            elif p.op == SET_TEXT and (kind == FIELD or kind == TEXTAREA):
                var current = self.jni.call(v, "android/widget/TextView", "getText", "()Ljava/lang/CharSequence;")
                var s = self.jni.call(current, "java/lang/Object", "toString", "()Ljava/lang/String;")
                if self.jni.text(s) != p.text:  # don't fight the typist
                    self.set_text(v, p.text)
                    _ = self.jni.call(v, "android/widget/EditText", "setSelection", "(I)V", [utf16_length(p.text)])
                self.jni.drop(s)
                self.jni.drop(current)
            elif p.op == SET_VALUE and kind == TOGGLE:
                _ = self.jni.call(v, "android/widget/CompoundButton", "setChecked", "(Z)V", [p.number])
            elif p.op == SET_VALUE and kind == DROPDOWN:
                _ = self.jni.call(v, "android/widget/AbsSpinner", "setSelection", "(IZ)V", [p.number, 0])
            elif p.op == SET_VALUE and (kind == SLIDER or kind == PROGRESS):
                _ = self.jni.call(v, "android/widget/ProgressBar", "setProgress", "(I)V", [p.number])
                self.describe(v, String(p.number))
            elif p.op == SET_VALUE and (kind == SEGMENTED or kind == TABS or kind == RADIO):
                if p.number >= 0:
                    _ = self.jni.call(v, "android/widget/RadioGroup", "check", "(I)V", [OPTION_IDS + p.number])
                else:  # (none chosen: the group's own empty state; its listener ignores NO_ID)
                    _ = self.jni.call(v, "android/widget/RadioGroup", "clearCheck", "()V", [])
            elif p.op == SET_VALUE and kind == LAZYLIST:
                var adapter = self.jni.call(self.activity, ACTIVITY, "rows", "(II)Landroid/widget/BaseAdapter;", [p.node + 1, p.number])
                _ = self.jni.call(v, "android/widget/ListView", "setAdapter", "(Landroid/widget/ListAdapter;)V", [adapter])
                self.jni.drop(adapter)
            elif p.op == SET_IMAGE:
                ref img = self.rt.shown.nodes[p.node]
                var pixels = img.pixels.copy()
                self.show_pixels(v, pixels, img.spacing, img.size)
        # Long lists ask for their visible rows again: row text isn't part of the view.
        for k in range(len(self.rt.shown.nodes)):
            if self.rt.shown.nodes[k].kind == LAZYLIST and self.widgets[k] != 0:
                var adapter = self.jni.call(self.widgets[k], "android/widget/AdapterView", "getAdapter", "()Landroid/widget/Adapter;")
                _ = self.jni.call(adapter, "android/widget/BaseAdapter", "notifyDataSetChanged", "()V")
                self.jni.drop(adapter)
        self.quiet(False)
        self.tick_soon()

    def send(mut self, node: Int, second: Bool, text: String, number: Int):
        """A view changed: build the event, run update(), change the views."""
        if node < 0 or node >= len(self.rt.shown.nodes):
            return
        ref n = self.rt.shown.nodes[node]
        var message = n.msg2 if second else n.msg
        if message == 0:
            return
        var event_text = text
        if n.kind == DROPDOWN or n.kind == SEGMENTED or n.kind == TABS or n.kind == RADIO:
            if number == n.value or number < 0 or number >= len(n.options):
                return  # Android reports the selection it was given, too
            event_text = n.options[number]
        if (n.kind == TOGGLE or n.kind == SLIDER) and number == n.value:
            return
        if (n.kind == FIELD or n.kind == TEXTAREA) and not second and text == n.text:
            return
        self.focus = node if n.kind == FIELD else -1
        var d = self.rt.dispatch(Event(message, event_text, number))
        self.apply(d)

    # ---------- pixels, canvases and frames ----------

    def show_pixels(mut self, view: Int, pixels: List[UInt32], w: Int, h: Int):
        """Puts RGBA pixels (R in the low byte) into an ImageView as an ARGB Bitmap."""
        if w <= 0 or h <= 0 or len(pixels) < w * h:
            return
        var argb = List[Int32](length=w * h, fill=0)
        for k in range(w * h):
            var c = pixels[k]
            argb[k] = Int32(((c & 0xFF000000) | ((c & 0xFF) << 16) | (c & 0xFF00) | ((c >> 16) & 0xFF)).cast[DType.int32]())
        var arr = self.jni.ints(argb)
        var config = self.jni.static_object("android/graphics/Bitmap$Config", "ARGB_8888", "Landroid/graphics/Bitmap$Config;")
        var bitmap = self.jni.static_call("android/graphics/Bitmap", "createBitmap", "([IIILandroid/graphics/Bitmap$Config;)Landroid/graphics/Bitmap;", [arr, w, h, config])
        _ = self.jni.call(view, "android/widget/ImageView", "setImageBitmap", "(Landroid/graphics/Bitmap;)V", [bitmap])
        self.jni.drop(bitmap)
        self.jni.drop(config)
        self.jni.drop(arr)

    def canvas_at(self, node: Int) -> Int:
        for k in range(len(self.canvases)):
            if self.canvases[k].node == node:
                return k
        return -1

    def needs_frames(self) -> Bool:
        for ref c in self.canvases:
            if self.rt.shown.nodes[c.node].msg2 != 0 or c.drawn != self.rt.shown.nodes[c.node].value or c.wpx == 0:
                return True
        return False

    def tick_soon(mut self):
        """Asks for one display-frame callback (Choreographer) if a canvas needs drawing."""
        if self.ticking or not self.needs_frames():
            return
        self.ticking = True
        var choreographer = self.jni.static_call("android/view/Choreographer", "getInstance", "()Landroid/view/Choreographer;")
        _ = self.jni.call(choreographer, "android/view/Choreographer", "postFrameCallback", "(Landroid/view/Choreographer$FrameCallback;)V", [self.activity])
        self.jni.drop(choreographer)

    def frame(mut self, nanos: Int):
        """One display frame: frame events for canvases that asked, then redraws."""
        self.ticking = False
        var k = 0
        while k < len(self.canvases):
            var node = self.canvases[k].node
            if self.rt.shown.nodes[node].msg2 != 0:
                var last = self.canvases[k].last_ns
                self.canvases[k].last_ns = nanos
                var d = self.rt.frame(node, (nanos - last) // 1000 if last > 0 else 16667)
                self.apply(d)
                if d.rebuild:
                    return
            else:
                self.canvases[k].last_ns = 0
            self.draw_canvas(k)
            k += 1
        self.tick_soon()

    def draw_canvas(mut self, k: Int):
        var view = self.canvases[k].view
        var node = self.canvases[k].node
        var wpx = self.jni.call_int(view, "android/view/View", "getWidth", "()I")
        var hpx = self.jni.call_int(view, "android/view/View", "getHeight", "()I")
        var version = self.rt.shown.nodes[node].value
        if wpx <= 0 or hpx <= 0 or (wpx == self.canvases[k].wpx and hpx == self.canvases[k].hpx and version == self.canvases[k].drawn):
            return
        if len(self.canvases[k].pixels) != wpx * hpx:
            self.canvases[k].pixels = List[UInt32](length=wpx * hpx, fill=0)
        var surface = Surface(Int(self.canvases[k].pixels.unsafe_ptr()), wpx, hpx, self.density)
        var d = self.rt.draw(node, surface)
        if self.canvases[k].bitmap == 0 or wpx != self.canvases[k].wpx or hpx != self.canvases[k].hpx:
            self.jni.forget(self.canvases[k].bitmap)
            var config = self.jni.static_object("android/graphics/Bitmap$Config", "ARGB_8888", "Landroid/graphics/Bitmap$Config;")
            var bm = self.jni.static_call("android/graphics/Bitmap", "createBitmap", "(IILandroid/graphics/Bitmap$Config;)Landroid/graphics/Bitmap;", [wpx, hpx, config])
            # (Views only draw premultiplied bitmaps: translucent canvas pixels show as if
            # premultiplied. Opaque pictures, like the lens, are exact.)
            self.canvases[k].bitmap = self.jni.keep(bm)
            _ = self.jni.call(view, "android/widget/ImageView", "setImageBitmap", "(Landroid/graphics/Bitmap;)V", [bm])
            self.jni.drop(bm)
            self.jni.drop(config)
        # ARGB_8888 bitmaps hold R, G, B, A bytes in memory: our pixels' layout, copied as they are.
        var buffer = self.jni.direct_buffer(Int(self.canvases[k].pixels.unsafe_ptr()), wpx * hpx * 4)
        _ = self.jni.call(self.canvases[k].bitmap, "android/graphics/Bitmap", "copyPixelsFromBuffer", "(Ljava/nio/Buffer;)V", [buffer])
        self.jni.drop(buffer)
        _ = self.jni.call(view, "android/view/View", "invalidate", "()V")
        self.canvases[k].wpx = wpx
        self.canvases[k].hpx = hpx
        self.canvases[k].drawn = version
        self.apply(d)

    def touch(mut self, node: Int, action: Int, x: Float64, y: Float64, x2: Float64, y2: Float64, pointers: Int):
        """Touches on a canvas → PAN (one finger), ZOOM (two), TAP (a press that didn't move). Points are dp."""
        var k = self.canvas_at(node)
        if k < 0:
            return
        var px = x / self.density
        var py = y / self.density
        if action == 0:  # down
            self.canvases[k].last_x = px
            self.canvases[k].last_y = py
            self.canvases[k].fresh = False
            self.canvases[k].moved = False
            self.canvases[k].spread = 0
            var d = self.rt.gesture(node, PRESS, px, py, 0, 0, 1)  # (contact, as GTK and the web send it: press-and-hold works; Soak Mission × omxcode)
            self.apply(d)
        elif action == 5 and pointers >= 2:  # a second finger
            self.canvases[k].spread = sqrt((x2 - x) * (x2 - x) + (y2 - y) * (y2 - y))
            self.canvases[k].moved = True
        elif action == 6:  # a finger lifted (of several): measure drags afresh
            self.canvases[k].spread = 0
            self.canvases[k].fresh = True
        elif action == 2 and pointers >= 2 and self.canvases[k].spread > 0:  # pinch
            var spread = sqrt((x2 - x) * (x2 - x) + (y2 - y) * (y2 - y))
            var factor = spread / self.canvases[k].spread
            self.canvases[k].spread = spread
            var d = self.rt.gesture(node, ZOOM, (x + x2) / 2 / self.density, (y + y2) / 2 / self.density, 0, 0, factor)
            self.apply(d)
        elif action == 2 and pointers == 1:
            if self.canvases[k].fresh:
                self.canvases[k].fresh = False
            else:
                var dx = px - self.canvases[k].last_x
                var dy = py - self.canvases[k].last_y
                if abs(dx) + abs(dy) > 0:
                    if abs(dx) + abs(dy) > 3:
                        self.canvases[k].moved = True
                    var d = self.rt.gesture(node, PAN, px, py, dx, dy, 1)
                    self.apply(d)
            self.canvases[k].last_x = px
            self.canvases[k].last_y = py
        elif action == 1 and not self.canvases[k].fresh:  # up: the rest of a drag, or a tap if it never moved
            var dx = px - self.canvases[k].last_x
            var dy = py - self.canvases[k].last_y
            if not self.canvases[k].moved and abs(dx) + abs(dy) <= 3:
                var d = self.rt.gesture(node, TAP, px, py, 0, 0, 1)
                self.apply(d)
            else:
                if abs(dx) + abs(dy) > 0:
                    var d = self.rt.gesture(node, PAN, px, py, dx, dy, 1)
                    self.apply(d)
                var e = self.rt.gesture(node, RELEASE, px, py, 0, 0, 1)  # (a drag ends, as on GTK)
                self.apply(e)
        elif action == 1:  # the last finger up after another lifted first (a pinch): the gesture still ends, so a hold
            var e = self.rt.gesture(node, RELEASE, px, py, 0, 0, 1)  # that began on PRESS can't stay down (goal 84 review)
            self.apply(e)
        elif action == 3:  # the system took the touch: CANCEL (a hold acts on nothing, mojoui.hold), then RELEASE
            var c = self.rt.gesture(node, CANCEL, px, py, 0, 0, 1)
            self.apply(c)
            var d = self.rt.gesture(node, RELEASE, px, py, 0, 0, 1)
            self.apply(d)


def host_at[A: App](addr: Int) -> Pointer[AndroidHost[A], MutUntrackedOrigin]:
    return Pointer[AndroidHost[A], MutUntrackedOrigin](unsafe_from_address=addr)


# ---------- called from MojoActivity (through hosts/android_main.mojo's exports) ----------

def android_create[A: App](env: Int, activity: Int) -> Int:
    var host = alloc(Layout[AndroidHost[A]].single()).unsafe_leak()  # lives as long as the activity
    host.unsafe_write(AndroidHost[A](env, activity))
    var title = host[].rt.app.title()
    var t = host[].jni.string(title)
    _ = host[].jni.call(activity, "android/app/Activity", "setTitle", CHARS, [t])
    host[].jni.drop(t)
    host[].show()
    log(title + ": started, " + String(len(host[].rt.shown.nodes)) + " nodes")
    return Int(host)


def android_event[A: App](env: Int, addr: Int, view: Int, kind: Int, text: Int, number: Int):
    """kind: 0 tap, 1 on/off, 2 choice, 3 slider, 4 row tap, 5 Return, 6 typing (MojoActivity.java)."""
    if addr == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    var t = host[].jni.text(text)
    host[].send(view - 1, kind == 5, t, number)


def android_touch[A: App](env: Int, addr: Int, view: Int, action: Int, x: Float64, y: Float64, x2: Float64, y2: Float64, pointers: Int):
    if addr == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    host[].touch(view - 1, action, x, y, x2, y2, pointers)


def android_frame[A: App](env: Int, addr: Int, nanos: Int):
    if addr == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    host[].frame(nanos)


def android_effects[A: App](env: Int, addr: Int) -> Int:
    """(goal 84, D-9007) The runtime's due effects (HTTP replies, App.every ticks) to update(), the screen patched; µs
    until the next is due (-1: none). MojoActivity's Handler calls it when wakeIn said so. Upstream's Android host never
    polled the runtime, so no HTTP reply or timer ever reached an Android app."""
    if addr == 0:
        return -1
    var host = host_at[A](addr)
    host[].jni.env = env
    var now = now_ns() // 1000
    var d = host[].rt.poll(now)
    host[].apply(d)
    return host[].rt.wake_in(now_ns() // 1000)


def android_answer[A: App](env: Int, addr: Int, msg: Int, text: Int, number: Int):
    """(goal 89) A system ask answered later by MojoActivity (a location fix or why not): to update(), the screen patched."""
    if addr == 0 or msg == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    var t = host[].jni.text(text)
    var d = host[].rt.dispatch(Event(msg, t, number, error="" if number != 0 else t))
    host[].apply(d)


def android_appearance[A: App](env: Int, addr: Int, dark: Int):
    """(goal 91) The system switched light/dark (uiMode is in the manifest's configChanges, so the activity stays): the
    app hears it, then the screen is rebuilt in the theme's other colours."""
    if addr == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    log("APPEARANCE: " + ("dark" if dark != 0 else "light"))
    _ = host[].rt.appearance(dark != 0)
    host[].show()


def android_wake_in[A: App](env: Int, addr: Int) -> Int:
    if addr == 0:
        return -1
    return host_at[A](addr)[].rt.wake_in(now_ns() // 1000)


def android_row[A: App](env: Int, addr: Int, view: Int, index: Int) -> Int:
    if addr == 0:
        return 0
    var host = host_at[A](addr)
    host[].jni.env = env
    var node = view - 1
    var text = String("")
    if 0 <= node < len(host[].rt.shown.nodes) and host[].rt.shown.nodes[node].kind == LAZYLIST:
        text = host[].rt.app.row(host[].rt.shown.nodes[node].msg2, index)
    return host[].jni.string(text)


def android_destroy[A: App](env: Int, addr: Int):
    """The activity is gone: release its views and the app."""
    if addr == 0:
        return
    var host = host_at[A](addr)
    host[].jni.env = env
    host[].rt.closing()  # (the app's closing(), as GTK and the Mac call it: what must not be lost, e.g. a chat's last thread save; goal 106 C3)
    for w in host[].widgets:
        host[].jni.forget(w)
    for ref c in host[].canvases:
        host[].jni.forget(c.view)
        host[].jni.forget(c.bitmap)
    host[].jni.forget(host[].activity)
    for c in host[].jni.classes.values():
        host[].jni.forget(c)
    host.unsafe_deinit_pointee()
    host.unsafe_free()
