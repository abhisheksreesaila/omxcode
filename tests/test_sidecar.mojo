# mojoui.sidecar unit test: dock state transitions, draggable resize handle, clamping, reset, and view structure.
#   pixi run mojo run -I . tests/test_sidecar.mojo
from std.testing import assert_equal, assert_true

from mojoui.view import View, Text, PRESS, PAN, DOUBLE
from mojoui.app import Event
from mojoui.sidecar import (Sidecar, SidecarState, DOCK_OFF, DOCK_RIGHT, DOCK_BOTTOM,
                            SIDECAR_DEFAULT_W, SIDECAR_DEFAULT_H, SIDECAR_MIN_W, SIDECAR_MAX_W, SIDECAR_MIN_H,
                            watched_width, VIDEO_LEAST, TRACK_LEAST)


def find_tag(v: View, tag: String) -> Int:
    for i in range(len(v.nodes)):
        if v.nodes[i].name == tag:
            return i
    return -1


def main() raises:
    var s = SidecarState()
    assert_true(not s.is_open())
    s.open_default()
    assert_equal(s.dock, DOCK_RIGHT)
    assert_equal(s.width, SIDECAR_DEFAULT_W)
    # Drag left by 60pt -> right sidecar widens by 60pt
    _ = s.handle_resize(Event(1, "", number=PRESS, x=4.0, y=100.0), 1440, 900)
    assert_true(s.handle_resize(Event(1, "", number=PAN, x=-56.0, y=100.0), 1440, 900))
    assert_equal(s.width, SIDECAR_DEFAULT_W + 60)
    # Clamp at min/max
    _ = s.handle_resize(Event(1, "", number=PAN, x=2000.0, y=100.0), 1440, 900)
    assert_equal(s.width, SIDECAR_MIN_W)
    _ = s.handle_resize(Event(1, "", number=PAN, x=-2000.0, y=100.0), 1440, 900)
    assert_equal(s.width, SIDECAR_MAX_W)
    # Double click resets width to default
    assert_true(s.handle_resize(Event(1, "", number=DOUBLE, x=4.0, y=100.0), 1440, 900))
    assert_equal(s.width, SIDECAR_DEFAULT_W)
    # Flip to bottom and drag up by 80pt -> bottom sidecar grows taller
    s.flip_dock()
    assert_equal(s.dock, DOCK_BOTTOM)
    _ = s.handle_resize(Event(1, "", number=PRESS, x=100.0, y=4.0), 1440, 900)
    assert_true(s.handle_resize(Event(1, "", number=PAN, x=100.0, y=-76.0), 1440, 900))
    assert_equal(s.height, SIDECAR_DEFAULT_H + 80)
    _ = s.handle_resize(Event(1, "", number=PAN, x=100.0, y=900.0), 1440, 900)
    assert_equal(s.height, SIDECAR_MIN_H)
    assert_true(s.handle_resize(Event(1, "", number=DOUBLE, x=100.0, y=4.0), 1440, 900))
    assert_equal(s.height, SIDECAR_DEFAULT_H)
    # Something watched: about half the window, once, and never against the person's own size
    assert_true(not s.make_room(1920, 1080))
    assert_equal(s.height, SIDECAR_DEFAULT_H)
    var w = SidecarState()
    w.dock = DOCK_BOTTOM
    assert_true(w.make_room(1920, 1080))
    assert_equal(w.height, 518)
    assert_true(not w.make_room(1920, 1080))
    _ = w.make_room(1920, 600)
    assert_equal(w.height, 340)  # (a low window keeps 260 for the table)
    # A clip's card is as wide as its picture is tall; cards share what there is
    assert_equal(watched_width(607, 1900, 1, 1), 607)
    assert_equal(watched_width(607, 1900, 3, 1), (1900 - TRACK_LEAST - 10) // 3 - 10)
    assert_equal(watched_width(607, 900, 3, 1), VIDEO_LEAST)
    assert_equal(watched_width(150, 1900, 1, 1), VIDEO_LEAST)
    # Close / explicit close respected
    s.close()
    assert_true(not s.is_open())
    s.open_default()
    assert_true(not s.is_open())
    s.toggle()
    assert_equal(s.dock, DOCK_RIGHT)

    var tabs: List[String] = ["Video", "Signals"]
    var vr = Sidecar("Run 12", "1.4 s", tabs, 0, Text("body"), 100, 110, 111, DOCK_RIGHT, s.width, s.height, handle_canvas=55, on_resize=112)
    assert_true(find_tag(vr, "sidecar") >= 0)
    assert_true(find_tag(vr, "sidecar-handle") >= 0)
    assert_true(find_tag(vr, "sidecar-flip") >= 0)
    assert_true(find_tag(vr, "sidecar-close") >= 0)
    var vb = Sidecar("Run 12", "1.4 s", tabs, 0, Text("body"), 100, 110, 111, DOCK_BOTTOM, s.width, s.height, handle_canvas=55, on_resize=112)
    assert_true(find_tag(vb, "sidecar-bottom") >= 0)
    assert_true(find_tag(vb, "sidecar-handle") >= 0)
    print("sidecar: ok")
