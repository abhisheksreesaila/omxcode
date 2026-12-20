# Goal 104 M3: the scenes and the checks behind tests/test_crisp.mojo (CPU executor, GL) and tests/test_crisp_metal.mojo.
# Each case: black crisp shapes on white at one device scale and one fractional origin, in CSS px (the layer's transform
# is the scale): a 1 px border (a rect hole), a vertical and a horizontal 1 px line, a 1 px rect, a 2.5 px bar. Crisp
# means every pixel is ink or not (each channel ≥ 250 or ≤ 5), and each shape is as wide wherever it starts.
from mojoui.scene import Scene

def scales() -> List[Float64]:
    return [1.25, 1.5, 1.6, 1.75, 2.0]


def origins() -> List[Float64]:
    return [0.0, 0.13, 0.37, 0.5, 0.71, 0.9]


comptime W_CSS = 120
comptime H_CSS = 60
comptime WHITE = UInt32(0xFFFFFFFF)
comptime BLACK = UInt32(0xFF000000)


def size_of(k: Float64) -> Tuple[Int, Int]:
    return (Int(Float64(W_CSS) * k + 0.5), Int(Float64(H_CSS) * k + 0.5))


def crisp_scene(k: Float64, o: Float64, on: Bool, toggle: Bool = False, tx: Float64 = 0, ty: Float64 = 0) -> Scene:
    """The case at scale k, every shape moved by o CSS px. on: crisp; toggle: crisp(True) then crisp(False) first (must
    draw exactly what no crisp call draws)."""
    var sz = size_of(k)
    var sc = Scene(sz[0], sz[1], k)
    sc.begin_layer("bg")
    sc.fill(WHITE)
    sc.begin_layer("lines")
    sc.layer_transform(tx, ty, k)
    if toggle:
        sc.crisp(True)
        sc.crisp(False)
    if on:
        sc.crisp(True)
    sc.rect_hole(8 + o, 8 + o, 40.3, 20.7, BLACK, 0, 1)  # a 1 px border
    sc.line(60 + o, 8, 60 + o, 40, 1, BLACK)  # a vertical hairline
    sc.line(70, 14 + o, 110, 14 + o, 1, BLACK)  # a horizontal one
    sc.rect(8 + o, 40 + o, 30.4, 1, BLACK, 0)  # a 1 px rect
    sc.rect(70 + o, 24, 2.5, 20, BLACK, 0)  # a 2.5 px bar
    sc.rect(80.2 + o, 30.6, 20.3, 12.45, BLACK, 0)  # a box
    return sc^


def ink(px: List[UInt32], i: Int) -> Int:
    """How dark pixel i is (0 white .. 255 black), its darkest channel."""
    var v = px[i]
    var r = Int(v & 0xFF)
    var g = Int((v >> 8) & 0xFF)
    var b = Int((v >> 16) & 0xFF)
    return 255 - min(r, min(g, b))


def grey_pixels(px: List[UInt32]) -> Int:
    """Pixels neither ink nor paper (some channel between 6 and 249)."""
    var n = 0
    for i in range(len(px)):
        var v = px[i]
        for sh in range(3):
            var c = Int((v >> UInt32(sh * 8)) & 0xFF)
            if c > 5 and c < 250:
                n += 1
                break
    return n


def run_len(px: List[UInt32], w: Int, h: Int, y: Int, x0: Int, x1: Int) -> Tuple[Int, Int]:
    """Along row y from x0 to x1: where the first inked pixel is and how many inked pixels follow it in a row."""
    var at = -1
    var n = 0
    for x in range(x0, min(x1, w)):
        if ink(px, y * w + x) > 127:
            if at < 0:
                at = x
            n += 1
        elif at >= 0:
            break
    return (at, n)


def col_len(px: List[UInt32], w: Int, h: Int, x: Int, y0: Int, y1: Int) -> Tuple[Int, Int]:
    var at = -1
    var n = 0
    for y in range(y0, min(y1, h)):
        if ink(px, y * w + x) > 127:
            if at < 0:
                at = y
            n += 1
        elif at >= 0:
            break
    return (at, n)


def widths(px: List[UInt32], k: Float64) -> List[Int]:
    """The shapes' widths in device px: the border's left side, the vertical line, the horizontal line (its height), the
    1 px rect (its height), the bar, the box's width and height."""
    var sz = size_of(k)
    var w = sz[0]
    var h = sz[1]
    var out = List[Int]()
    out.append(run_len(px, w, h, Int(18 * k), 0, Int(30 * k))[1])  # border's left side, mid-height
    out.append(run_len(px, w, h, Int(30 * k), Int(55 * k), Int(66 * k))[1])  # vertical line
    out.append(col_len(px, w, h, Int(90 * k), Int(10 * k), Int(20 * k))[1])  # horizontal line
    out.append(col_len(px, w, h, Int(20 * k), Int(37 * k), Int(46 * k))[1])  # the 1 px rect
    out.append(run_len(px, w, h, Int(34 * k), Int(66 * k), Int(76 * k))[1])  # the bar
    out.append(run_len(px, w, h, Int(36 * k), Int(77 * k), w)[1])  # the box's width
    out.append(col_len(px, w, h, Int(90 * k), Int(26 * k), h)[1])  # the box's height
    out.append(run_len(px, w, h, Int(18 * k), Int(40 * k), Int(55 * k))[1])  # border's right side
    out.append(col_len(px, w, h, Int(28 * k), 0, Int(15 * k))[1])  # border's top
    out.append(col_len(px, w, h, Int(28 * k), Int(20 * k), Int(35 * k))[1])  # border's bottom
    return out^


def want_widths(k: Float64) -> List[Int]:
    """What each width must be: its CSS width × k, rounded, at least 1."""
    var out = List[Int]()
    for css in [1.0, 1.0, 1.0, 1.0, 2.5, 20.3, 12.45, 1.0, 1.0, 1.0]:
        out.append(max(1, Int(css * k + 0.5)))
    return out^


def check_case(name: String, px: List[UInt32], k: Float64, o: Float64, border: Bool = True) raises:
    """border False: a path that draws a rect hole solid (Scene.raster: the middle may be left out, not must) skips it."""
    var g = grey_pixels(px)
    if g > 0:
        raise Error(name + " at " + String(k) + "x, origin +" + String(o) + ": " + String(g) + " grey pixels (crisp: none)")
    var got = widths(px, k)
    var want = want_widths(k)
    for i in range(len(want)):
        if not border and (i == 0 or i >= 7):  # (the border's four sides)
            continue
        if got[i] != want[i]:
            raise Error(name + " at " + String(k) + "x, origin +" + String(o) + ": shape " + String(i) + " is " + String(got[i]) + " px, want " + String(want[i]))
