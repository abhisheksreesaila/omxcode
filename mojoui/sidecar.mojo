# mojoui.sidecar: a docked master-detail sidecar beside (or beneath) a full-bleed sheet. Holds linked media
# (video + synced telemetry tracks), documents, or charts in one predictable slot so the spreadsheet never
# turns into a scrolling pile of floating cards.
#
#   var sc = SidecarState()
#   sc.dock = DOCK_RIGHT                              # DOCK_OFF | DOCK_RIGHT | DOCK_BOTTOM
#   var v = Sidecar(title, tabs, active_tab, body, on_tab, on_dock, on_close, dock=sc.dock, width=420, height=280)

from mojoui.view import (View, Text, Button, HStack, VStack, Spacer, Divider, HEADLINE, CAPTION,
                         PLAIN, SUBTLE, ICON_ONLY, CENTER, STRETCH, NO_MSG, TONE_ACCENT)

comptime DOCK_OFF = 0
comptime DOCK_RIGHT = 1
comptime DOCK_BOTTOM = 2

comptime SC_VIDEO = 0
comptime SC_SIGNALS = 1
comptime SC_DOCS = 2
comptime SC_CHARTS = 3


@fieldwise_init
struct SidecarState(Copyable, Movable):
    """Where the sidecar sits (off, right, bottom) and which linked view it shows."""

    var dock: Int
    var tab: Int  # SC_VIDEO .. SC_CHARTS
    var user_closed: Bool  # True when the user explicitly hid it (prevents auto-popping back on row click)

    def __init__(out self):
        self.dock = DOCK_OFF
        self.tab = SC_VIDEO
        self.user_closed = False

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


def Sidecar(title: String, subtitle: String, tabs: List[String], selected: Int, var body: View,
            on_tab: Int, on_flip: Int, on_close: Int, dock: Int = DOCK_RIGHT, width: Int = 440, height: Int = 270) -> View:
    """A flat docked sidecar panel: compact header (active item title, view switcher, dock-flip, close) over `body`."""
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
    var content = VStack(head^, Divider().fill(), body^, spacing=0).align(STRETCH).tag(panel_tag)
    if dock == DOCK_BOTTOM:
        return content^.fill().height(height)
    return content^.width(width).grow()
