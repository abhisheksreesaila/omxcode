# mojoui.mapview as a pocket map you tap (goal 90 M1M): run by docs/goals/90-check.py,
# `mojo run -I . tests/test_mapview.mojo`. The places are the Pocket Companion's Lisbon stops.

from mojoui.mapview import MapView, MapInks, MARK_PLACE, PIN_PLAIN, PIN_VISITED, PIN_SELECTED, PIN_R, PIN_HIT, MAP_PAD, M_PER_DEG
from mojoui.theme import Palette
from mojoui.canvas import Surface
from mojoui.text import Font


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def lisbon() -> MapView:
    """Nine stops: three in Alfama 200–400 m apart, three in Belém, three in Baixa / Bairro Alto (7 km end to end)."""
    var lats: List[Float64] = [38.7139, 38.7118, 38.7098, 38.6979, 38.6975, 38.6916, 38.7075, 38.7069, 38.7155]
    var lons: List[Float64] = [-9.1335, -9.1302, -9.1335, -9.2068, -9.2032, -9.2160, -9.1364, -9.1458, -9.1443]
    var m = MapView(lats.copy(), lons.copy())
    m.planned()
    for i in range(len(lats)):
        m.pin(lats[i], lons[i], String(i + 1), "Stop " + String(i + 1), 0xFF6E760F, PIN_SELECTED if i == 1 else (PIN_VISITED if i == 0 else PIN_PLAIN))
    return m^


def main() raises:
    var ok = True
    var m = lisbon()
    var w = 358.0
    var h = 380.0
    var p = m.projection(w, h, MAP_PAD)
    var q = m.to_xy(p, p[0], p[1])
    ok = check("the middle of the map is the canvas's middle", abs(q[0] - w / 2) < 1e-6 and abs(q[1] - h / 2) < 1e-6) and ok
    var east = m.to_xy(p, p[0], p[1] + 0.001)
    var north = m.to_xy(p, p[0] + 0.001, p[1])
    var e_m = 0.001 * 111320.0 * 0.7804  # (cos 38.70°)
    var ratio = ((east[0] - q[0]) / e_m) / ((q[1] - north[1]) / (0.001 * M_PER_DEG))
    ok = check("metres are metres both ways (east and north at one scale)", abs(ratio - 1.0) < 0.01, String(ratio)) and ok
    var bb = m.bounds()
    var lo = m.to_xy(p, bb[0], bb[2])
    var hi = m.to_xy(p, bb[1], bb[3])
    ok = check("every stop fits inside the padding", lo[0] >= MAP_PAD - 1e-6 and hi[0] <= w - MAP_PAD + 1e-6 and hi[1] >= MAP_PAD - 1e-6 and lo[1] <= h - MAP_PAD + 1e-6) and ok
    var pos = m.pins(w, h)
    var hits = 0
    for i in range(len(pos)):
        if m.hit_test(pos[i][0], pos[i][1], w, h) == i:
            hits += 1
    ok = check("a tap on each pin's drawn centre finds that pin", hits == 9, String(hits) + "/9") and ok
    var slop = 0
    for i in range(len(pos)):
        if m.hit_test(pos[i][0] + PIN_R + 8, pos[i][1], w, h) >= 0:
            slop += 1
    ok = check("a tap just off a pin's edge still finds a pin (a 44 pt target)", slop == 9, String(slop)) and ok
    ok = check("a tap far from every pin is -1", m.hit_test(4, 4, w, h) == -1 and m.hit_test(w - 4, h - 4, w, h) == -1) and ok
    var least = 1e9
    for i in range(len(pos)):
        for j in range(i + 1, len(pos)):
            least = min(least, ((pos[i][0] - pos[j][0]) ** 2 + (pos[i][1] - pos[j][1]) ** 2) ** 0.5)
    ok = check("no two pins overlap (centres ≥ 2 radii apart)", least >= 2 * PIN_R - 1e-6, String(least)) and ok
    var tru = m.to_xy(p, 38.7118, -9.1302)
    var moved = ((pos[1][0] - tru[0]) ** 2 + (pos[1][1] - tru[1]) ** 2) ** 0.5
    ok = check("a crowded pin is drawn off its true place (a leader goes back)", moved > 2, String(moved)) and ok
    var inside = True
    for i in range(len(pos)):
        inside = inside and PIN_R <= pos[i][0] <= w - PIN_R and PIN_R <= pos[i][1] <= h - PIN_R
    ok = check("pushed pins stay on the map", inside) and ok
    # the selected pin's name bubble covers no other pin when there's a free side
    var bp = m.pins(w, h)
    var bb2 = m.bubble(bp, 1, 140.0, 24.0, w, h)
    var covers = False
    for i in range(len(bp)):
        if i != 1 and bb2[0] - PIN_R <= bp[i][0] <= bb2[0] + 140 + PIN_R and bb2[1] - PIN_R <= bp[i][1] <= bb2[1] + 24 + PIN_R:
            covers = True
    ok = check("the selected pin's bubble covers no other pin", not covers and 6.0 <= bb2[0] <= w - 146 and 6.0 <= bb2[1] <= h - 30, String(bb2[0]) + "," + String(bb2[1])) and ok
    var west = lisbon()
    var wp2 = west.pins(w, h)
    var wb = west.bubble(wp2, 7, 120.0, 24.0, w, h)  # (Torre de Belém: Jerónimos and Pastéis sit just above it)
    var hit6 = wb[0] <= wp2[5][0] <= wb[0] + 120 and wb[1] - PIN_R <= wp2[5][1] <= wb[1] + 24 + PIN_R
    var hit7 = wb[0] <= wp2[6][0] <= wb[0] + 120 and wb[1] - PIN_R <= wp2[6][1] <= wb[1] + 24 + PIN_R
    ok = check("Torre de Belém's bubble moves off Jerónimos and Pastéis", not hit6 and not hit7, String(wb[0]) + "," + String(wb[1])) and ok
    # the nearest of two wins
    var two = MapView(List[Float64](), List[Float64]())
    two.pin(38.70, -9.14, "1")
    two.pin(38.70, -9.10, "2")
    var tp = two.pins(w, h)
    ok = check("the nearest of two pins wins", two.hit_test(tp[0][0] + 5, tp[0][1], w, h) == 0 and two.hit_test(tp[1][0] - 5, tp[1][1], w, h) == 1) and ok
    # the dot, fitted
    var far = lisbon()
    far.at(38.7300, -9.1000, fit=True)
    var fb = far.bounds()
    ok = check("a fitted dot widens the map to include it", fb[1] >= 38.7300 and fb[3] >= -9.1000) and ok
    # describe and the API goal 39/88/89 use
    var d = m.describe()
    ok = check("describe counts the pins and names the selected one", "9 pins" in d and "2 Stop 2 selected" in d, d) and ok
    var old = MapView([38.70, 38.69], [-9.14, -9.20])
    old.mark(38.70, -9.14, "Baixa", MARK_PLACE)
    old.at(38.695, -9.17)
    ok = check("the old API still works (marks, dot, no pins)", len(old.marks) == 1 and old.has_dot and len(old.pins(w, h)) == 0 and old.hit_test(10, 10, w, h) == -1) and ok
    # drawing: land, water, a pin in its tone
    var water_lats: List[Float64] = [38.7066, 38.7047, 38.6932, 38.6912, 38.6600, 38.6600]
    var water_lons: List[Float64] = [-9.1300, -9.1458, -9.2050, -9.2300, -9.2300, -9.1300]
    m.inks(MapInks(0xFFE3EFE8, 0xFFF0D3A9, 0xFFFFFFFF))
    m.water(water_lats, water_lons)
    var px = List[UInt32](length=358 * 380, fill=0)
    var surf = Surface(Int(px.unsafe_ptr()), 358, 380, 1.0)
    m.draw(surf, Font(), Palette.plain())
    var sea = m.to_xy(p, 38.668, -9.17)
    var land = m.to_xy(p, 38.720, -9.17)
    var wpx = px[Int(sea[1]) * 358 + Int(sea[0])]
    var lpx = px[Int(land[1]) * 358 + Int(land[0])]
    ok = check("the river is drawn in the water's colour, the city in the land's", (wpx & 0xFFFFFF) == 0xF0D3A9 and (lpx & 0xFFFFFF) == 0xE3EFE8,
               String(Int(wpx)) + " " + String(Int(lpx))) and ok
    var c = px[Int(pos[4][1] - 8) * 358 + Int(pos[4][0])]
    ok = check("a plain pin is filled with its tone (above its number)", (c & 0xFFFFFF) == 0x6E760F, String(Int(c))) and ok
    _ = px
    # goal 92: zoom to a stop's area (Map's "Zoom to area")
    var z = MapView(List[Float64](), List[Float64]())
    z.pin(38.7139, -9.1335, "1", "Castelo", 0xFF6E760F, PIN_SELECTED)
    z.pin(38.6916, -9.2160, "8", "Torre de Belém", 0xFF6E760F, PIN_PLAIN)
    z.zoom_to(38.7139, -9.1335, 600)
    var zp = z.pins(w, h)
    ok = check("zoom_to: the stop sits in the middle of the map", abs(zp[0][0] - w / 2) < 2 and abs(zp[0][1] - h / 2) < 2, String(zp[0][0]) + "," + String(zp[0][1])) and ok
    ok = check("zoom_to: a stop 7.5 km off is off the map, and a tap never finds it", (zp[1][0] < 0 or zp[1][0] > w or zp[1][1] < 0 or zp[1][1] > h)
               and z.hit_test(zp[0][0], zp[0][1], w, h) == 0 and z.hit_test(2, h - 2, w, h) == -1) and ok
    var zb = z.bounds()
    ok = check("zoom_to: the area is the radius each way", abs((zb[1] - zb[0]) * 111320.0 - 1200) < 1, String((zb[1] - zb[0]) * 111320.0)) and ok
    print("MAPVIEW TESTS PASS" if ok else "MAPVIEW TESTS FAIL")
    if not ok:
        raise Error("mapview tests failed")
