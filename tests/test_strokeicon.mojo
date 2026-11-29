# mojoui.strokeicon (goal 91): svg_spec turns the full Lucide set's SVG into lucide_nodes' form, and icon_rgba draws icons
# from either set. Run by docs/goals/91-check.py M1: mojo run -I . tests/test_strokeicon.mojo.

from mojoui.strokeicon import svg_spec, icon_segments, icon_rgba
from mojoui.icons_data import lucide_svg


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def inked(name: String) -> Int:
    var n = 0
    for p in icon_rgba(name, 48, 0xFF1D1D1F, 2.0):
        if (p >> 24) > 128:
            n += 1
    return n


def main() raises:
    var ok = True
    var svg = String("<svg class='lucide' width='24' viewBox='0 0 24 24' fill='none' stroke='currentColor'> <path d='M4 8v11a2 2 0 0 0 2 2' /> "
                     + "<rect width='18' height='18' x='3' y='3' rx='2' /> <circle cx='12' cy='10' r='3' /> <line x1='1' y1='2' x2='3' y2='4' /> "
                     + "<polyline points='2 2 4 4 6 2' /> </svg>")
    var spec = svg_spec(svg)
    var want = String("path d=M4 8v11a2 2 0 0 0 2 2|rect width=18 height=18 x=3 y=3 rx=2|circle cx=12 cy=10 r=3|line x1=1 y1=2 x2=3 y2=4|polyline points=2 2 4 4 6 2")
    ok = check("svg_spec: every element, d and points last, class/fill/stroke dropped", spec == want, spec) and ok
    ok = check("svg_spec: the spec draws (segments from all five elements)", len(icon_segments(spec)) // 4 > 40, String(len(icon_segments(spec)) // 4)) and ok
    ok = check("map-pin from the full set (not in Personal Note's subset)", lucide_svg("map-pin") != "" and inked("map-pin") > 200, String(inked("map-pin"))) and ok
    for name in ["home", "calendar-days", "backpack", "camera", "ticket"]:
        ok = check(name + " draws", inked(name) > 200, String(inked(name))) and ok
    ok = check("check (Personal Note's subset) still draws", inked("check") > 50, String(inked("check"))) and ok
    ok = check("an unknown name draws nothing", inked("no-such-icon") == 0) and ok
    print("STROKEICON TESTS PASS" if ok else "STROKEICON TESTS FAIL")
    if not ok:
        raise Error("strokeicon tests failed")
