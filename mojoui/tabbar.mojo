# mojoui.tabbar: a phone's bottom tab bar from the controls every host already has (no new node kind, so GTK, the web,
# AppKit, UIKit and Android draw it with no host change). Equal-width tabs (each grows), at least 56 points tall (Apple's
# 44-point touch target with room for the label), the selected one in TOOL_ON. Put it last in a VStack that fills the
# screen: UIKit pins that screen to the safe area, so the bar sits above the home indicator.
#
#   TabBar(["HQ", "Hunt", "Board", "Agent"], ["home", "camera", "trophy", "star"], self.tab, TAB_BASE)
#   → a tap on tab k sends TAB_BASE + k

from mojoui.view import View, HStack, Button, TOOL, TOOL_ON, CENTER

comptime TAB_BAR_HEIGHT = 56


def TabBar(titles: List[String], icons: List[String], selected: Int, first_msg: Int) -> View:
    var items = List[View]()
    for k in range(len(titles)):
        var icon = icons[k] if k < len(icons) else String("")
        items.append(Button(titles[k], on_tap=first_msg + k, style=TOOL_ON if k == selected else TOOL, icon=icon)
                     .grow().height(TAB_BAR_HEIGHT).tag("tab-" + titles[k].lower()))
    return HStack(items^, spacing=0).fill().align(CENTER).height(TAB_BAR_HEIGHT).tag("tabbar")
