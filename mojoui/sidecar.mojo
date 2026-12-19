# mojoui.sidecar: a docked, resizable master-detail sidecar beside (or beneath) a full-bleed sheet.
# Holds linked media (video + synced telemetry tracks), documents, or charts in one predictable slot
# with a live draggable resize handle (Right or Bottom; double-click handle resets to default size).

from mojoui.view import (View, Text, Button, Canvas, HStack, VStack, Spacer, Divider, HEADLINE, CAPTION,
                         PLAIN, SUBTLE, ICON_ONLY, CENTER, STRETCH, NO_MSG, TONE_ACCENT, PRESS, PAN, DOUBLE, HOVER, RELEASE)
from mojoui.app import Event
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.draw import rect as draw_rect

comptime DOCK_OFF = 0
comptime DOCK_RIGHT = 1
comptime DOCK_BOTTOM = 2

comptime SC_VIDEO = 0
comptime SC_SIGNALS = 1
comptime SC_DOCS = 2
comptime SC_CHARTS = 3

comptime SIDECAR_DEFAULT_W = 400
comptime SIDECAR_DEFAULT_H = 260
comptime SIDECAR_MIN_W = 260
comptime SIDECAR_MAX_W = 780
comptime SIDECAR_MIN_H = 160
comptime SIDECAR_MAX_H = 560
comptime SIDECAR_HANDLE = 8


@fieldwise_init
struct SidecarState(Copyable, Movable):
    """Where the sidecar sits (off, right, bottom), its user-adjusted size, and which linked view it shows."""

    var dock: Int
    var tab: Int  # SC_VIDEO .. SC_CHARTS
    var user_closed: Bool  # True when the user explicitly hid it (prevents auto-popping back on row click)
    var width: Int  # right-dock width in points (user-resizable)
    var height: Int  # bottom-dock height in points (user-resizable)
    var drag_anchor: Float64  # pointer grab offset inside the 8pt handle (prevents GTK moving-widget jitter)
    var handle_hot: Bool  # True while pointer hovers or drags the splitter handle (lights grip in accent)

    def __init__(out self):
        self.dock = DOCK_OFF
        self.tab = SC_VIDEO
        self.user_closed = False
        self.width = SIDECAR_DEFAULT_W
        self.height = SIDECAR_DEFAULT_H
        self.drag_anchor = Float64(SIDECAR_HANDLE) * 0.5
        self.handle_hot = False

    def is_open(self) -> Bool:
        return self.dock != DOCK_OFF

    def open_default(mut self):
        """Open on the right unless the user explicitly closed it."""
        if self.dock == DOCK_OFF and not self.user_closed:
            self.dock = DOCK_RIGHT

    def toggle(mut self):
        if self.dock == DOCK_OFF:
            self.dock = DOCK_RIGHT
            self.user_closed = False
        else:
            self.dock = DOCK_OFF
            self.user_closed = True

    def flip_dock(mut self):
        if self.dock == DOCK_RIGHT:
            self.dock = DOCK_BOTTOM
        else:
            self.dock = DOCK_RIGHT
            self.user_closed = False

    def close(mut self):
        self.dock = DOCK_OFF
        self.user_closed = True

    def clamp_size(mut self, win_w: Int, win_h: Int):
        var max_w = max(SIDECAR_MIN_W, min(SIDECAR_MAX_W, win_w - 360))
        var max_h = max(SIDECAR_MIN_H, min(SIDECAR_MAX_H, win_h - 260))
        self.width = max(SIDECAR_MIN_W, min(self.width, max_w))
        self.height = max(SIDECAR_MIN_H, min(self.height, max_h))

    def handle_resize(mut self, event: Event, win_w: Int, win_h: Int) -> Bool:
        """Process HOVER / PRESS / PAN / RELEASE / DOUBLE on the sidecar splitter handle. Returns True when view needs redraw."""
        if event.number == HOVER:
            var hot = event.x >= 0 and event.y >= 0
            if hot != self.handle_hot:
                self.handle_hot = hot
                return True
            return False
        if event.number == PRESS:
            self.drag_anchor = event.x if self.dock == DOCK_RIGHT else event.y
            self.handle_hot = True
            return True
        if event.number == RELEASE:
            self.handle_hot = False
            return True
        if event.number == DOUBLE:
            if self.dock == DOCK_RIGHT:
                self.width = SIDECAR_DEFAULT_W
            elif self.dock == DOCK_BOTTOM:
                self.height = SIDECAR_DEFAULT_H
            self.clamp_size(win_w, win_h)
            return True
        if event.number == PAN:
            if self.dock == DOCK_RIGHT:
                var delta = Int(event.x - self.drag_anchor)
                if delta == 0:
                    return False
                var old = self.width
                self.width -= delta
                self.clamp_size(win_w, win_h)
                return self.width != old
            elif self.dock == DOCK_BOTTOM:
                var delta = Int(event.y - self.drag_anchor)
                if delta == 0:
                    return False
                var old = self.height
                self.height -= delta
                self.clamp_size(win_w, win_h)
                return self.height != old
        return False


def draw_sidecar_handle(mut s: Surface, pal: Palette, horizontal: Bool, hot: Bool = False):
    """Draw a crisp flat splitter handle with a subtle centered pill grip (lights up in accent on hover/drag)."""
    var w = Float64(s.width)
    var h = Float64(s.height)
    var grip_col = pal.accent if hot else pal.line_strong
    s.fill(pal.card)
    if horizontal:
        draw_rect(s, 0, 0, w, 1, pal.accent if hot else pal.line_strong)
        var gw = min(56.0 if hot else 40.0, max(20.0, w * 0.06))
        var gh = 3.0
        draw_rect(s, (w - gw) * 0.5, (h - gh) * 0.5, gw, gh, grip_col, radius=1.5)
    else:
        draw_rect(s, 0, 0, 1, h, pal.accent if hot else pal.line_strong)
        var gw = 3.0
        var gh = min(56.0 if hot else 40.0, max(20.0, h * 0.08))
        draw_rect(s, (w - gw) * 0.5, (h - gh) * 0.5, gw, gh, grip_col, radius=1.5)


def Sidecar(title: String, subtitle: String, tabs: List[String], selected: Int, var body: View,
            on_tab: Int, on_flip: Int, on_close: Int, dock: Int = DOCK_RIGHT, width: Int = SIDECAR_DEFAULT_W,
            height: Int = SIDECAR_DEFAULT_H, handle_canvas: Int = -1, on_resize: Int = NO_MSG, handle_version: Int = 0) -> View:
    """A flat docked, resizable sidecar panel: drag handle + compact header (title, switcher, dock-flip, close) over `body`."""
    var head_items = List[View]()
    head_items.append(Text(title, HEADLINE).tag("sidecar-title"))
    if subtitle != "":
        head_items.append(Text(subtitle, CAPTION).tone(TONE_ACCENT).tag("sidecar-sub"))
    head_items.append(Spacer())
    if len(tabs) > 1:
        var pills = List[View]()
        for k in range(len(tabs)):
            pills.append(Button(tabs[k], on_tab + k, PLAIN if k == selected else SUBTLE).tag("sidecar-tab-" + String(k)))
        head_items.append(HStack(pills, spacing=2).align(CENTER))
    var flip_label = "Bottom" if dock == DOCK_RIGHT else "Right"
    var flip_tip = "Dock sidecar at the bottom for wide tables" if dock == DOCK_RIGHT else "Dock sidecar on the right"
    head_items.append(Button(flip_label, on_flip, SUBTLE, icon="layout-grid").tooltip(flip_tip).tag("sidecar-flip"))
    head_items.append(Button("Close", on_close, ICON_ONLY, icon="close").tooltip("Hide sidecar").tag("sidecar-close"))
    var head = HStack(head_items, spacing=6).fill().align(CENTER).height(34).padding(2, 8).tag("sidecar-head")
    var panel_tag = "sidecar-bottom" if dock == DOCK_BOTTOM else "sidecar"
    var inner = VStack(head^, Divider().fill(), body^, spacing=0).grow().align(STRETCH).tag(panel_tag)
    if handle_canvas >= 0 and on_resize != NO_MSG:
        if dock == DOCK_BOTTOM:
            var handle = Canvas(handle_canvas, handle_version, on_gesture=on_resize, hover=True).fill().height(SIDECAR_HANDLE).cursor("ns-resize").tag("sidecar-handle").tooltip("Drag to resize · Double-click to reset")
            return VStack(handle^, inner^, spacing=0).fill().height(height).align(STRETCH)
        var handle = Canvas(handle_canvas, handle_version, on_gesture=on_resize, hover=True).width(SIDECAR_HANDLE).grow().cursor("ew-resize").tag("sidecar-handle").tooltip("Drag to resize · Double-click to reset")
        return HStack(handle^, inner^, spacing=0).width(width).grow().align(STRETCH)
    if dock == DOCK_BOTTOM:
        return inner^.fill().height(height)
    return inner^.width(width).grow()
