# mojoui.sidecar unit test: dock state transitions, auto-open vs explicit close, and view structure.
#   pixi run mojo run -I . tests/test_sidecar.mojo
from std.testing import assert_equal, assert_true

from mojoui.view import View, Text
from mojoui.sidecar import Sidecar, SidecarState, DOCK_OFF, DOCK_RIGHT, DOCK_BOTTOM, SC_VIDEO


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
    s.flip_dock()
    assert_equal(s.dock, DOCK_BOTTOM)
    s.flip_dock()
    assert_equal(s.dock, DOCK_RIGHT)
    s.close()
    assert_true(not s.is_open())
    # explicit close stays closed on open_default
    s.open_default()
    assert_true(not s.is_open())
    # toggle reopens
    s.toggle()
    assert_equal(s.dock, DOCK_RIGHT)

    var tabs: List[String] = ["Video + Signals", "Docs"]
    var v = Sidecar("F00118", "AUTOLab · 16.3s", tabs, 0, Text("body"), 100, 110, 111, dock=DOCK_RIGHT, width=420)
    assert_equal(v.nodes[0].name, "sidecar")
    assert_equal(v.nodes[0].w, 420)
    assert_true(find_tag(v, "sidecar-title") > 0)
    assert_true(find_tag(v, "sidecar-tab-0") > 0)
    assert_true(find_tag(v, "sidecar-tab-1") > 0)
    assert_equal(v.nodes[find_tag(v, "sidecar-flip")].msg, 110)
    assert_equal(v.nodes[find_tag(v, "sidecar-close")].msg, 111)

    var vb = Sidecar("F00118", "", tabs, 1, Text("body"), 100, 110, 111, dock=DOCK_BOTTOM, height=260)
    assert_equal(vb.nodes[0].h, 260)
    assert_equal(vb.nodes[find_tag(vb, "sidecar-flip")].text, "Right")
    print("sidecar: ok")
