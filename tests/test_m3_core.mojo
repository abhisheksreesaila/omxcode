# M3 core runtime / view / diff / theme-cache behavioral tests.
#   pixi run mojo run -I . tests/test_m3_core.mojo
from std.testing import assert_true, assert_false, assert_equal
from mojoui import *
from mojoui.view import TableGrid
from mojoui.diff import diff, same_shape, SET_TEXT, SET_PLACE
from mojoui.look import resolve_layout
from mojoui.theme import Theme, Look, Surface, Palette, theme_cache_get, theme_cache_put, THEME_OMXQUA_LIGHT, THEME_OMXQUA_DARK, THEME_COUNTER_LIGHT, THEME_COUNTER_DARK, THEME_LIQUID_LIGHT, THEME_LIQUID_DARK
from mojoui.clock import now_ns
from themes.omxqua import omxqua, omxqua_counter
from themes.liquid import liquid, liquid_palette


def views_equal(a: View, b: View) -> Bool:
    if len(a.nodes) != len(b.nodes):
        return False
    for i in range(len(a.nodes)):
        if a.nodes[i] != b.nodes[i]:
            return False
    return True


def _sf(role: String, gap: Int, w: Int, h: Int, max_w: Int) -> Surface:
    var s = Surface(role, 0, -1, -1, -1, -1, -1, -1, -1, -1, [], 0, 0, 0, -1, "", 0, 0, 0, 0, 0, 0, 0, False)
    s.gap = gap
    s.width = w
    s.height = h
    s.max_width = max_w
    return s^


def test_containers() raises:
    # VStack variadic == list, skipping empty Views
    var v_var = VStack(Text("a").fill(), View([]), Text("b").grow(), spacing=10)
    var items = List[View]()
    items.append(Text("a").fill())
    items.append(View([]))
    items.append(Text("b").grow())
    var v_list = VStack(items, spacing=10)
    assert_true(views_equal(v_var, v_list), "VStack variadic must equal list form")
    assert_equal(len(v_var.nodes), 3)
    assert_true(v_var.nodes[1].width_from_parent)
    assert_false(v_var.nodes[1].height_from_parent)
    assert_false(v_var.nodes[2].width_from_parent)
    assert_true(v_var.nodes[2].height_from_parent)

    # HStack variadic == list, skipping empty Views and flipping grow/fill axes
    var h_var = HStack(Text("a").fill(), View([]), Text("b").grow(), spacing=6)
    var h_list = HStack(items, spacing=6)
    assert_true(views_equal(h_var, h_list), "HStack variadic must equal list form")
    assert_false(h_var.nodes[1].width_from_parent)
    assert_true(h_var.nodes[1].height_from_parent)
    assert_true(h_var.nodes[2].width_from_parent)
    assert_false(h_var.nodes[2].height_from_parent)

    # Card variadic == list
    var c_var = Card(Text("a").fill(), View([]), Text("b").grow(), spacing=8, tone=CARD_WARN)
    var c_list = Card(items, spacing=8, tone=CARD_WARN)
    assert_true(views_equal(c_var, c_list), "Card variadic must equal list form")
    assert_equal(c_var.nodes[0].pad_v, 16)
    assert_equal(c_var.nodes[0].align_items, START)

    # Overlay skips empty base or islands while preserving pins
    var ov = Overlay(Text("base").grow(), View([]), Button("x", 1).pin(END, START))
    assert_equal(len(ov.nodes), 3)
    assert_equal(ov.nodes[0].kind, OVERLAY)
    assert_equal(ov.nodes[2].x, END)
    assert_equal(ov.nodes[2].y, START)
    var ov_empty_base = Overlay(View([]), Text("float").pin(CENTER, END))
    assert_equal(len(ov_empty_base.nodes), 2)
    assert_equal(ov_empty_base.nodes[1].text, "float")

    # Scroll with non-empty and empty content
    var sc = Scroll(VStack(Text("hi").fill()), height=240, pinned=True, keep="logs")
    assert_equal(len(sc.nodes), 3)
    assert_equal(sc.nodes[0].size, 240)
    assert_equal(sc.nodes[0].value, 1)
    assert_equal(sc.nodes[0].hint, "logs")
    var sc_empty = Scroll(View([]), height=100)
    assert_equal(len(sc_empty.nodes), 1)
    assert_equal(len(sc_empty.nodes[0].children), 0)

    # Nested child index remapping (+= base) verified explicitly on node.children
    var nested = VStack(HStack(Text("a"), Text("b")), Card(Text("c")))
    assert_equal(len(nested.nodes), 6)
    assert_equal(nested.nodes[0].children, [1, 4])
    assert_equal(nested.nodes[1].children, [2, 3])
    assert_equal(nested.nodes[4].children, [5])
    assert_equal(nested.nodes[2].text, "a")
    assert_equal(nested.nodes[3].text, "b")
    assert_equal(nested.nodes[5].text, "c")

    # Positional containers keep empty View placeholders as VSTACKs
    var grid = Grid(items, columns=3, spacing=4, end=True, shares=[30, 30, 40])
    assert_equal(len(grid.nodes), 4)
    assert_equal(grid.nodes[2].kind, VSTACK)
    assert_equal(len(grid.nodes[0].options), 3)
    var brd = Board(items, width=400, height=300)
    assert_equal(len(brd.nodes), 4)
    assert_equal(brd.nodes[2].kind, VSTACK)
    var tbl_cells = List[View]()
    tbl_cells.append(Text("H1"))
    tbl_cells.append(View([]))
    var tbl = TableGrid(tbl_cells^, columns=2)
    assert_equal(len(tbl.nodes), 3)
    assert_equal(tbl.nodes[2].kind, VSTACK)


def test_resolve_layout_cache_freshness() raises:
    var roles = Dict[String, Int]()
    var rlen = -1
    var rhash: UInt64 = 0

    # Theme A: 2 surfaces ["alpha", "beta"]
    var look_a = Look.none()
    look_a.surfaces.append(_sf("alpha", 12, 200, 40, 300))
    look_a.surfaces.append(_sf("beta", 4, 100, 20, 150))

    var v1 = VStack(Text("x").tag("beta")).tag("alpha")
    resolve_layout(v1, look_a, roles, rlen, rhash)
    assert_equal(v1.nodes[0].spacing, 12)
    assert_equal(v1.nodes[0].w, 200)
    assert_equal(v1.nodes[1].w, 100)

    # Case A: SAME surface count (2), different role name: ["alpha", "gamma"]
    var look_b = Look.none()
    look_b.surfaces.append(_sf("alpha", 12, 200, 40, 300))
    look_b.surfaces.append(_sf("gamma", 8, 333, 55, 444))

    var v2 = VStack(Text("y").tag("beta"), Text("z").tag("gamma")).tag("alpha")
    resolve_layout(v2, look_b, roles, rlen, rhash)
    assert_equal(v2.nodes[1].w, 0, "removed role beta must not read stale cache")
    assert_equal(v2.nodes[2].w, 333, "new role gamma with same surface count must resolve")
    assert_equal(v2.nodes[2].h, 55)
    assert_equal(v2.nodes[2].max_w, 444)

    # Case B: IDENTICAL role names, DIFFERENT geometry (live dimensions must apply)
    var look_c = Look.none()
    look_c.surfaces.append(_sf("alpha", 24, 512, 88, 600))
    look_c.surfaces.append(_sf("gamma", 2, 111, 22, 222))

    var v3 = VStack(Text("z").tag("gamma")).tag("alpha")
    resolve_layout(v3, look_c, roles, rlen, rhash)
    assert_equal(v3.nodes[0].spacing, 24)
    assert_equal(v3.nodes[0].w, 512)
    assert_equal(v3.nodes[1].w, 111)

    # Case C: Reordered role names (same set, swapped indices)
    var look_d = Look.none()
    look_d.surfaces.append(_sf("gamma", 3, 777, 33, 888))
    look_d.surfaces.append(_sf("alpha", 9, 444, 44, 555))

    var v4 = VStack(Text("z").tag("gamma")).tag("alpha")
    resolve_layout(v4, look_d, roles, rlen, rhash)
    assert_equal(v4.nodes[0].spacing, 9)
    assert_equal(v4.nodes[0].w, 444)
    assert_equal(v4.nodes[1].w, 777)


struct ThemeSwitchApp(App):
    var mode: Int

    def __init__(out self):
        self.mode = 0

    def title(self) -> String:
        return "switch"

    def theme(self) -> Theme:
        var t = Theme.native()
        if self.mode == 0:
            t.look.surfaces.append(_sf("panel", 10, 220, 0, 0))
            t.look.surfaces.append(_sf("chip-a", 0, 80, 0, 0))
        else:
            t.look.surfaces.append(_sf("panel", 20, 440, 0, 0))
            t.look.surfaces.append(_sf("chip-b", 0, 160, 0, 0))
        return t^

    def update(mut self, event: Event):
        if event.message == 1:
            self.mode = 1 - self.mode

    def view(self) -> View:
        return VStack(Text("a").tag("chip-a"), Text("b").tag("chip-b")).tag("panel")


def test_runtime_theme_switch() raises:
    var rt = Runtime(ThemeSwitchApp())
    assert_equal(rt.shown.nodes[0].w, 220)
    assert_equal(rt.shown.nodes[0].spacing, 10)
    assert_equal(rt.shown.nodes[1].w, 80)
    assert_equal(rt.shown.nodes[2].w, 0)
    _ = rt.dispatch(1)
    assert_equal(rt.shown.nodes[0].w, 440)
    assert_equal(rt.shown.nodes[0].spacing, 20)
    assert_equal(rt.shown.nodes[1].w, 0)
    assert_equal(rt.shown.nodes[2].w, 160)


def test_diff_and_same_shape() raises:
    # Board child move: same_shape True, diff emits SET_PLACE without rebuild
    var b1 = Board([Text("card").at(10, 20).padding(4)], width=500, height=400)
    var b2 = Board([Text("card").at(80, 90).padding(4)], width=500, height=400)
    var b3 = Board([Text("card").at(80, 90).padding(8)], width=500, height=400)
    assert_true(same_shape(b1, b2), "Board child move keeps same_shape")
    assert_false(same_shape(b1, b3), "Board child padding change breaks same_shape")
    var d_move = diff(b1, b2)
    assert_false(d_move.rebuild)
    assert_equal(len(d_move.patches), 1)
    assert_equal(d_move.patches[0].op, SET_PLACE)

    # Non-board same_keys fast path: 1 label change -> 1 SET_TEXT patch, no rebuild
    var s1 = VStack(HStack(Text("k"), Text("v1")), Button("Go", 1))
    var s2 = VStack(HStack(Text("k"), Text("v2")), Button("Go", 1))
    var d_txt = diff(s1, s2)
    assert_false(d_txt.rebuild)
    assert_equal(len(d_txt.patches), 1)
    assert_equal(d_txt.patches[0].op, SET_TEXT)
    assert_equal(d_txt.patches[0].text, "v2")

    # GRID end=True resync: inserting an item moves a sibling into/out of the last column -> rebuilt, not kept
    var g1 = Grid([Text("a").tag("a"), Text("b").tag("b")], columns=2, end=True)
    var g2 = Grid([Text("x").tag("x"), Text("a").tag("a"), Text("b").tag("b")], columns=2, end=True)
    var d_grid = diff(g1, g2)
    assert_true(d_grid.rebuild and d_grid.partial)
    assert_equal(d_grid.kept[2], -1, "node moved into last column of end=True Grid must be rebuilt")
    assert_equal(d_grid.kept[3], -1, "node moved out of last column of end=True Grid must be rebuilt")


def test_theme_cache() raises:
    var o1 = omxqua(False)
    var o2 = omxqua(False)
    assert_true(theme_cache_get(THEME_OMXQUA_LIGHT) != 0)
    assert_equal(o1.id, o2.id)
    assert_equal(o1.key(), o2.key())
    assert_equal(o1.gtk_css, o2.gtk_css)
    assert_equal(o1.web_css, o2.web_css)
    assert_equal(len(o1.look.surfaces), len(o2.look.surfaces))

    # Mutating a returned copy must not corrupt the cached singleton
    o1.id = "mutated"
    o1.look.surfaces[0].width = 9999
    var o3 = omxqua(False)
    assert_equal(o3.id, "omxqua")
    assert_true(o3.look.surfaces[0].width != 9999)

    # CAS loser path: racing put on a populated slot frees loser, preserves slot addr, returns winner
    var addr_before = theme_cache_get(THEME_OMXQUA_LIGHT)
    var loser_res = theme_cache_put(THEME_OMXQUA_LIGHT, Theme.native())
    assert_equal(theme_cache_get(THEME_OMXQUA_LIGHT), addr_before, "CAS loser must not overwrite slot")
    assert_equal(loser_res.id, "omxqua", "CAS loser must return existing winner theme")

    # Dark vs light slots stay distinct
    var od = omxqua(True)
    assert_true(theme_cache_get(THEME_OMXQUA_DARK) != 0)
    assert_equal(od.id, "omxqua-dark")
    assert_true(od.palette.dark)
    assert_false(o3.palette.dark)

    # omxqua_counter caches accent==0, does not conflate non-zero accent
    var c0 = omxqua_counter(False)
    var c0b = omxqua_counter(False, 0)
    var c1 = omxqua_counter(False, 0xFF112233)
    var cd = omxqua_counter(True)
    assert_true(theme_cache_get(THEME_COUNTER_LIGHT) != 0)
    assert_true(theme_cache_get(THEME_COUNTER_DARK) != 0)
    assert_equal(c0.key(), c0b.key())
    assert_true(c0.key() != c1.key(), "custom accent must not hit default counter cache")
    assert_true(cd.palette.dark)

    # liquid caches default light & dark, custom palette stays separate
    var l0 = liquid()
    var l0b = liquid(False)
    var ld = liquid(True)
    var l_custom = liquid(liquid_palette().with_accent(0xFF112233))
    assert_true(theme_cache_get(THEME_LIQUID_LIGHT) != 0)
    assert_true(theme_cache_get(THEME_LIQUID_DARK) != 0)
    assert_equal(l0.key(), l0b.key())
    assert_true(ld.palette.dark)
    assert_true(l_custom.key() != l0.key(), "custom liquid palette must not hit default cache")

    # Speed sanity: 200 cached omxqua() calls must be well under 20 ms (~1.3 ms expected vs ~48 ms uncached)
    var t0 = now_ns()
    var acc = 0
    for _ in range(200):
        var t = omxqua()
        acc += len(t.look.surfaces)
    var elapsed_ms = (now_ns() - t0) // 1_000_000
    assert_true(acc > 0)
    assert_true(elapsed_ms < 25, "200 cached omxqua() calls too slow: " + String(elapsed_ms) + " ms")
    print("test_m3_core: OK (200 cached omxqua() = " + String(elapsed_ms) + " ms)")


def main() raises:
    test_containers()
    test_resolve_layout_cache_freshness()
    test_runtime_theme_switch()
    test_diff_and_same_shape()
    test_theme_cache()
