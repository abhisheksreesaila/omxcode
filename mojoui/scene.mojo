# A Canvas's picture as a display list (goal 26, D-252): the drawing code says *what* goes where (rects, lines,
# circles, text runs, in layers) and each host draws it with its own GPU renderer (GTK: render nodes; the web:
# Canvas2D; Apple: Metal). The same drawing code also paints today's CPU Surface, through SurfacePainter, which stays
# the reference (tests, screenshots) and the fallback.
#
#   def draw[P: Painter](mut self, mut p: P, ...):
#       p.begin_layer("cells")
#       p.rect(0, 0, w, h, CARD, 0)
#       p.text(font, "1,204.50", x, baseline, 13, INK, REGULAR, RIGHT, 0)
#       p.begin_layer("ring")        # a layer that moves on its own: the host reuses the cells' nodes untouched
#       ...

from std.collections import Dict
from std.math import cos, sin, sqrt, floor
from mojoui.canvas import Surface
from std.memory import bitcast
from mojoui.bitmap import Bitmap, Sampler, make_bitmap, ready
from mojoui.draw import rect, line, circle, hline, polygon, blend
from mojoui.shadow import draw_shadow, shadow_reach
from mojoui.text import Font, REGULAR, LEFT
from mojoui.clock import now_ns
from mojoui.shared import serial
from mojoui.maths import cos_apart
from mojoui.fonttext import TextStyle, shape, draw_run, Clip, run_x

comptime OP_RECT = 1  # x, y, w, h, radius, hole (D-7973: > 0 the middle, inside the box shrunk by it, may be left out)
comptime OP_CIRCLE = 2  # x, y, radius
comptime OP_LINE = 3  # x0, y0, x1, y1, width
comptime OP_TEXT = 4  # x, baseline, size, slant, weight, align (+ the text)
comptime OP_FILL = 5  # the whole canvas, one colour (set, not blended)
comptime OP_CLIP = 6  # x, y, w, h: what follows (until OP_UNCLIP) is cut to this rect
comptime OP_UNCLIP = 7
comptime OP_IMAGE = 8  # x, y, w, h, image (pixels made elsewhere: a lens, a video frame), scaled to the rect
comptime OP_POLY = 9  # first point, points (the points in Scene.path, x, y interleaved): a filled polygon, non-zero (goal 40); 2–5: its bounds x0, y0, x1, y1 (goal 80)
comptime OP_STROKE = 11  # first point, points, width (the points in Scene.path): a polyline with round caps and joins (D-7940)
comptime OP_RUN = 10  # x, baseline, size, weight, align·2 + italic, letter spacing (+ "family\x1ftext"): a run in a real face (mojoui.fonttext, goal 79)
comptime OP_SHADOW = 12  # x, y, w, h, radius, blur (CSS's blur radius, 2 sigma): a rounded box's Gaussian shadow (goal 80, mojoui.shadow)
comptime OP_CRISP = 13  # on (1 or 0): rects, borders and axis-aligned lines after it, in its layer, land on whole device px (goal 104)
comptime STRIDE = 6  # floats per op


def snap_px(v: Float64) -> Float64:
    """A translation snapped to a whole device pixel (a tiled layer's, D-7940: its kept tiles then land 1:1)."""
    return Float64(Int(v + 0.5)) if v >= 0 else -Float64(Int(-v + 0.5))


def crisp_span(a: Float64, n: Float64, k: Float64, t: Float64) -> Tuple[Float64, Float64]:
    """(goal 104, Scene.crisp) An edge and a length in layer units (k, t: the layer's scale and translation) put on whole
    device px: the edge rounded, the length rounded on its own and at least 1 px, so the same length is the same width
    wherever it starts (a moving box keeps its width). Back in layer units."""
    if k <= 0:
        return (a, n)
    var d0 = floor(a * k + t + 0.5)
    if n <= 0:  # (nothing to draw stays nothing: only a real length grows to 1 px)
        return ((d0 - t) / k, 0.0)
    var dn = max(1.0, floor(n * k + 0.5))
    return ((d0 - t) / k, dn / k)


def crisp_hole(hole: Float64, w: Float64, h: Float64, k: Float64) -> Float64:
    """A border's width (a rect's hole) in whole device px, at least 1; 0 when no middle is left."""
    if hole <= 0:
        return hole
    var hl = max(1.0, floor(hole * k + 0.5)) / k
    return hl if w - 2 * hl > 0 and h - 2 * hl > 0 else 0.0


def crisp_line(x0: Float64, y0: Float64, x1: Float64, y1: Float64, width: Float64, k: Float64, tx: Float64, ty: Float64) -> Tuple[Bool, Float64, Float64, Float64, Float64]:
    """An axis-aligned line as a box on whole device px (x, y, w, h; butt ends, its width ≥ 1 px); False for any other line."""
    if y0 == y1 and x0 != x1:
        var u = crisp_span(min(x0, x1), abs(x1 - x0), k, tx)
        var v = crisp_span(y0 - width / 2, width, k, ty)
        return (True, u[0], v[0], u[1], v[1])
    if x0 == x1 and y0 != y1:
        var u = crisp_span(x0 - width / 2, width, k, tx)
        var v = crisp_span(min(y0, y1), abs(y1 - y0), k, ty)
        return (True, u[0], v[0], u[1], v[1])
    return (False, 0.0, 0.0, 0.0, 0.0)


def corner_rect(x: Float64, y: Float64, w: Float64, h: Float64, tl: Float64, tr: Float64, br: Float64, bl: Float64) -> List[Float64]:
    """A rect with its own radius at each corner (CSS order: top-left, top-right, bottom-right, bottom-left) as a polygon."""
    var out = List[Float64]()
    var rs: List[Float64] = [tl, tr, br, bl]
    var cxs: List[Float64] = [x + tl, x + w - tr, x + w - br, x + bl]
    var cys: List[Float64] = [y + tl, y + tr, y + h - br, y + h - bl]
    var starts: List[Float64] = [3.141592653589793, 1.5 * 3.141592653589793, 0, 0.5 * 3.141592653589793]
    for c in range(4):
        var r = min(rs[c], min(w, h) / 2)
        var n = max(2, Int(r * 0.6) + 2)
        for s in range(n + 1):
            var a = starts[c] + 0.5 * 3.141592653589793 * Float64(s) / Float64(n)
            out.append(cxs[c] + r * cos_apart(a))
            out.append(cys[c] + r * sin(a))
    return out^


struct KeptOps(Copyable, Movable):
    """(D-7963) A run of a layer's ops kept from one frame to replay in a later one (Painter.ops_capture/ops_replay):
    its texts, images and polygon points travel with it, renumbered when it is replayed. An app keeps one with the
    token its ops depend on and replays it while the token holds, instead of drawing the same items again."""

    var ok: Bool
    var kinds: List[UInt8]
    var nums: List[Float32]
    var colors: List[UInt32]
    var text_of: List[Int32]
    var texts: List[String]
    var images: List[Bitmap]
    var path: List[Float32]
    var note_ops: List[Int]
    var notes: List[String]
    var cap_id: Int  # (D-8006) which keeping this is (unique): a renderer's index built from these very ops names it (-1: none)
    var layer_off: Int  # (D-7987) where in that layer the kept run began (ops from the layer's first)

    def __init__(out self):
        self.cap_id = -1
        self.layer_off = 0
        self.ok = False
        self.kinds = List[UInt8]()
        self.nums = List[Float32]()
        self.colors = List[UInt32]()
        self.text_of = List[Int32]()
        self.texts = List[String]()
        self.images = List[Bitmap]()
        self.path = List[Float32]()
        self.note_ops = List[Int]()
        self.notes = List[String]()

    def ops(self) -> Int:
        return len(self.kinds)


def _copy_ops(sk: List[UInt8], sn: List[Float32], sc: List[UInt32], st: List[Int32], stexts: List[String], simgs: List[Bitmap], spath: List[Float32],
              a: Int, b: Int, mut dk: List[UInt8], mut dn: List[Float32], mut dc: List[UInt32], mut dt: List[Int32], mut dtexts: List[String],
              mut dimgs: List[Bitmap], mut dpath: List[Float32]):
    """Ops [a, b) appended to another op list (D-7999: in bulk): numbers as they are, their texts and path points copied
    run by run (ops name them in order) and renumbered, an image's handle copied once however many ops draw it (a Bitmap
    is shared: its pixels aren't copied, goal 81)."""
    var nb = len(dn)
    dk.extend(Span(sk)[a:b])
    dn.extend(Span(sn)[a * STRIDE : b * STRIDE])
    dc.extend(Span(sc)[a:b])
    var t0 = -1  # the run of texts being gathered: [t0, t0 + tn) in the source
    var tn = 0
    var tb = len(dtexts)  # (where that run lands)
    var p0 = -1  # the run of path points: [p0, p0 + pn)
    var pn = 0
    var pb = len(dpath) // 2
    var imap = Dict[Int, Int]()
    for op in range(a, b):
        var t = Int(st[op])
        if t < 0:
            dt.append(Int32(t))
        else:
            if t0 < 0 or t != t0 + tn:
                if tn > 0:
                    dtexts.extend(Span(stexts)[t0 : t0 + tn])
                t0 = t
                tn = 0
                tb = len(dtexts)
            dt.append(Int32(tb + tn))
            tn += 1
        var kind = Int(sk[op])
        if kind == OP_IMAGE:
            var im = Int(sn[op * STRIDE + 4])
            if im not in imap:
                imap[im] = len(dimgs)
                dimgs.append(simgs[im].copy())
            dn[nb + (op - a) * STRIDE + 4] = Float32(imap.get(im, 0))
        elif kind == OP_POLY or kind == OP_STROKE:
            var first = Int(sn[op * STRIDE])
            if p0 < 0 or first != p0 + pn:
                if pn > 0:
                    dpath.extend(Span(spath)[2 * p0 : 2 * (p0 + pn)])
                p0 = first
                pn = 0
                pb = len(dpath) // 2
            dn[nb + (op - a) * STRIDE] = Float32(pb + pn)
            pn += Int(sn[op * STRIDE + 1])
    if tn > 0:
        dtexts.extend(Span(stexts)[t0 : t0 + tn])
    if pn > 0:
        dpath.extend(Span(spath)[2 * p0 : 2 * (p0 + pn)])


trait Painter:
    """What drawing code paints with: pixels (SurfacePainter) or a display list (Scene). Sizes are pixels."""

    def width(self) -> Int:
        ...

    def height(self) -> Int:
        ...

    def scale(self) -> Float64:
        ...

    def still(self) -> Bool:
        """The person asked for less motion (or a still picture is wanted): animations jump to their end."""
        ...

    def set_again(mut self):
        """Mid-animation: the host draws the next frame too."""
        ...

    def time_ns(self) -> Int:
        """When this frame will be shown (mojoui.clock.now_ns's clock, ns). Animations sample their time here, not from
        the clock: a host may draw a frame ahead of time (D-7560), and then it is shown later than it is drawn."""
        ...

    def begin_layer(mut self, key: String):
        """What follows (until the next layer) is one layer: a host can keep it when it comes again unchanged."""
        ...

    def layer_version(mut self, version: Int):
        """The current layer's version, when the drawing code knows it: the same key and version is the same picture
        (a host reuses it without comparing its items). Unset (or -1): the host compares the items."""
        ...

    def layer_transform(mut self, dx: Float64, dy: Float64, k: Float64):
        """The current layer is shown scaled by k and moved by (dx, dy): a point (x, y) it draws lands at
        (x·k + dx, y·k + dy) (goal 40, D-1202). It isn't part of the layer's picture: a host keeps a layer that came
        again unchanged and only moves it (a pan or a zoom redraws nothing). A new layer starts at no transform."""
        ...

    def layer_tiles(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        """(goal 79, D-7940) The current layer may be kept as raster tiles at its zoom (a big board: a pan or a zoom then
        composites what's kept instead of drawing every item again). Its ops are complete inside this rect of its units
        (items beyond it may be left out: tiles there aren't rastered from this frame). Its translation is snapped to
        whole device pixels, so a kept tile lands 1:1. Call after layer_transform; no clips, fills or replacing images
        in such a layer (a host then draws it directly)."""
        ...

    def layer_damage(mut self, since: Int, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        """(D-7940) Since the layer's version `since`, only what's inside this rect (its units) changed; call once per
        rect, all with the same `since`. A host whose tiles show version `since` rasters again only the tiles these
        meet; with no damage (or another base) a new version invalidates every tile."""
        ...

    def layer_ops_version(mut self, v: Int):
        """(D-7969) The current layer's ops are the same as the last ones given this ops version (its picture's version,
        layer_version, may still move: damage elsewhere). A renderer keeps what it built from the ops (bins) while it
        holds. -1 (the default): the layer version stands for both."""
        ...

    def ops_mark(self) -> Int:
        """(D-7963) How many ops the painter holds now (for ops_capture), -1 when it can't keep ops."""
        ...

    def ops_capture(mut self, from_op: Int) -> KeptOps:
        """(D-7963) The ops from from_op on, kept to be replayed in a later frame (empty when it can't keep ops)."""
        ...

    def ops_replay_range(mut self, kept: KeptOps, a: Int, b: Int) -> Bool:
        """(D-7974) Kept ops [a, b) appended as if drawn again (False: this painter can't)."""
        ...

    def ops_replay(mut self, kept: KeptOps) -> Bool:
        """(D-7963) Ops kept from an earlier frame appended as if drawn again (False: this painter can't; draw them)."""
        ...

    def layer_snapshot(mut self, path: String, tag: String, hold: Bool, note: String):
        """(D-7956) A tiled layer's last view may be kept in the file at `path` (mojoui.viewsnap) and shown from it the
        next time the layer opens with the same `tag` (the app's: what its picture depends on, e.g. the document's
        revision and the skin; the host adds the zoom, view, size, renderer and build). An empty tag: nothing is kept
        or shown (the layer is being edited). note: the app's own words kept in the file's head (read back before the
        document is: e.g. its page grid, to lay the view out). hold: the layer's ops aren't complete in the view yet (a document still
        loading): the host shows the kept view, if it has one that matches, and rasters nothing from the ops."""
        ...

    def push_clip(mut self, x: Float64, y: Float64, w: Float64, h: Float64):
        """Cuts what follows (until pop_clip) to this rect."""
        ...

    def crisp(mut self, on: Bool):
        """(goal 104) While on (until crisp(False) or the next layer): rects, borders (rect holes) and axis-aligned lines
        land on whole device px, each ≥ 1 px wide and as wide wherever it starts: hairlines and borders without a grey
        edge at fractional scales. Off by default: the web draws borders where they fall (an app that must look like
        its web version leaves it off)."""
        ...

    def pop_clip(mut self):
        ...

    def image(mut self, pixels: List[UInt32], pw: Int, ph: Int, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        """Pixels made elsewhere (a GPU kernel's output, a video frame), scaled into the rect: filtered, or (smooth=False)
        each pixel a hard-edged block (a heat map's cells). They're copied and hashed each time: a picture that stays the
        same is a Bitmap (mojoui.bitmap), drawn with bitmap()."""
        ...

    def bitmap(mut self, b: Bitmap, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        """A picture made once (make_bitmap), scaled into the rect; nothing is copied, hashed or sent again."""
        ...

    def note(mut self, meaning: String):
        """What the item just drawn stands for ("cell amount 2"), for the agent host and tests; hosts don't draw it."""
        ...

    def fill(mut self, color: UInt32):
        ...

    def rect(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64):
        ...

    def shadow(mut self, x: Float64, y: Float64, w: Float64, h: Float64, radius: Float64, blur: Float64, color: UInt32):
        """(goal 80) The Gaussian shadow of the rounded box (x, y, w, h): `blur` is CSS's blur radius (2 sigma); the
        shadow reaches 1.5 × blur past the box. Offsets and spread are the caller's: pass the shadow's own box."""
        ...

    def rect_hole(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64):
        """(D-7973) A rounded rect a caller will cover, inside the box shrunk by `hole`, with something opaque: a
        painter may leave that middle out (the same picture, less fill). The CPU painter draws it whole."""
        ...

    def rect_hole_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64, br: Float64):
        """Both: a middle that may be left out and a bottom-right corner with a radius of its own (a sticky's shadow)."""
        ...

    def rect_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, br: Float64):
        """(D-8021) A rounded rect whose bottom-right corner has a radius of its own (a sticky's turned corner, a bubble's
        tail). The GPU 2D renderers draw it as boxes cut along pixels that meet exactly (no stencil, no seam)."""
        ...

    def line(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64, width: Float64, color: UInt32):
        ...

    def circle(mut self, x: Float64, y: Float64, radius: Float64, color: UInt32):
        ...

    def polygon(mut self, pts: List[Float64], color: UInt32):
        """A filled polygon (x, y interleaved, closed implicitly), non-zero winding, anti-aliased: an ink stroke's
        outline (mojoui.ink), a shape."""
        ...

    def stroke(mut self, pts: List[Float64], width: Float64, color: UInt32):
        """(D-7940) A polyline through the points (x, y interleaved) `width` wide with round caps and joins: each
        segment a capsule, each point a disc, as one item (a pen line of 60 points is one op, not 121)."""
        ...

    def text(mut self, font: Font, text: String, x: Float64, baseline: Float64, size: Float64, color: UInt32, weight: Int, align: Int,
             slant: Float64):
        """`text` with its baseline at `baseline`, starting at x (or centred on it, or ending at it: `align`)."""
        ...

    def run(mut self, st: TextStyle, text: String, x: Float64, baseline: Float64, color: UInt32, align: Int):
        """`text` in a real face (mojoui.fonttext: shaped, fallback faces, glyphs rasterized at device pixels), its
        baseline at `baseline`, at x by `align` (fonttext.ALIGN_*). Sizes are the layer's units (layout px)."""
        ...


def stroke_outline(pts: List[Float64], width: Float64) -> List[Float64]:
    """A polyline `width` wide with round caps and joins as ONE polygon (non-zero winding), for a translucent stroke: drawn
    as capsules and discs it darkens wherever they overlap. Each segment's rectangle and each point's disc, all turning the
    same way, joined by a path that goes out and comes back."""
    var out = List[Float64]()
    var starts = List[Float64]()
    var hw = width / 2
    var n = len(pts) // 2
    comptime DISC = 16
    for i in range(n):
        var px = pts[2 * i]
        var py = pts[2 * i + 1]
        if i + 1 < n:
            var dx = pts[2 * i + 2] - px
            var dy = pts[2 * i + 3] - py
            var len_ = sqrt(dx * dx + dy * dy)
            if len_ > 1e-9:
                var nx = -dy / len_ * hw
                var ny = dx / len_ * hw
                starts.append(px + nx)
                starts.append(py + ny)
                for v in [px + nx, py + ny, px - nx, py - ny, px + dx - nx, py + dy - ny, px + dx + nx, py + dy + ny, px + nx, py + ny]:
                    out.append(v)
        starts.append(px + hw)
        starts.append(py)
        for q in range(DISC + 1):
            var a = 6.283185307179586 * Float64(q) / DISC
            out.append(px + hw * cos_apart(a))
            out.append(py + hw * sin(a))
    var k = len(starts) // 2 - 2
    while k >= 0:  # (back along the same way)
        out.append(starts[2 * k])
        out.append(starts[2 * k + 1])
        k -= 1
    return out^


def draw_bitmap(mut s: Surface, b: Bitmap, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool):
    """A picture scaled into a rect of the surface (straight alpha over what's there: icons, glyph-like pictures; goal 79)."""
    if w <= 0 or h <= 0 or b[].w <= 0 or b[].h <= 0:
        return
    ready(b, w, h, smooth)
    var at = Sampler(b, w, h, smooth)
    var x0 = Int(x)
    var y0 = Int(y)
    for dy in range(Int(h)):
        var v = (Float64(dy) if at.plain else Float64(dy) + 0.5) / h
        for dx in range(Int(w)):
            var src = at.at((Float64(dx) if at.plain else Float64(dx) + 0.5) / w, v)
            var a = (src >> 24) & 0xFF
            if a == 255:
                s.set(x0 + dx, y0 + dy, src)
            elif a > 0:
                s.set(x0 + dx, y0 + dy, blend(s.get(x0 + dx, y0 + dy), src, 1.0))


struct SurfacePainter(Painter, Movable):
    """Paints into pixels, exactly as before the Scene (the reference and the fallback)."""

    var s: Surface
    var tx: Float64  # the current layer's transform (layer_transform)
    var ty: Float64
    var tk: Float64
    var clips: List[Clip]  # push_clip's rects in device px (runs honour them; goal 79)
    var crisp_on: Bool  # (goal 104) Painter.crisp

    def __init__(out self, var s: Surface):
        self.s = s^
        self.tx = 0
        self.ty = 0
        self.tk = 1
        self.clips = List[Clip]()
        self.crisp_on = False

    def width(self) -> Int:
        return self.s.width

    def height(self) -> Int:
        return self.s.height

    def scale(self) -> Float64:
        return self.s.scale

    def still(self) -> Bool:
        return self.s.still

    def set_again(mut self):
        self.s.again = True

    def time_ns(self) -> Int:
        return now_ns()

    def begin_layer(mut self, key: String):
        self.tx = 0
        self.ty = 0
        self.tk = 1
        self.crisp_on = False

    def layer_version(mut self, version: Int):
        pass

    def crisp(mut self, on: Bool):
        self.crisp_on = on

    def layer_transform(mut self, dx: Float64, dy: Float64, k: Float64):
        self.tx = dx
        self.ty = dy
        self.tk = k

    def layer_tiles(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        self.tx = snap_px(self.tx)  # (as the Scene does: the same picture on every path)
        self.ty = snap_px(self.ty)

    def layer_damage(mut self, since: Int, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        pass

    def layer_ops_version(mut self, v: Int):
        pass

    def ops_mark(self) -> Int:
        return -1

    def ops_capture(mut self, from_op: Int) -> KeptOps:
        return KeptOps()

    def ops_replay_range(mut self, kept: KeptOps, a: Int, b: Int) -> Bool:
        return False

    def ops_replay(mut self, kept: KeptOps) -> Bool:
        return False

    def layer_snapshot(mut self, path: String, tag: String, hold: Bool, note: String):
        pass

    def push_clip(mut self, x: Float64, y: Float64, w: Float64, h: Float64):
        var k = self.tk
        var c = Clip(Int(x * k + self.tx + 0.5), Int(y * k + self.ty + 0.5), Int((x + w) * k + self.tx + 0.5), Int((y + h) * k + self.ty + 0.5))
        if len(self.clips) > 0:
            ref o = self.clips[len(self.clips) - 1]
            c = Clip(max(c.x0, o.x0), max(c.y0, o.y0), min(c.x1, o.x1), min(c.y1, o.y1))
        self.clips.append(c)
        self._cut()

    def pop_clip(mut self):
        if len(self.clips) > 0:
            _ = self.clips.pop()
        self._cut()

    def _cut(mut self):
        """Every primitive honours the innermost clip (the GPU renderer's scissor does the same)."""
        var c = self.clip()
        self.s.clip_x0 = c.x0
        self.s.clip_y0 = c.y0
        self.s.clip_x1 = c.x1
        self.s.clip_y1 = c.y1

    def clip(self) -> Clip:
        if len(self.clips) > 0:
            return self.clips[len(self.clips) - 1]
        return Clip(0, 0, self.s.width, self.s.height)

    def run(mut self, st: TextStyle, text: String, x: Float64, baseline: Float64, color: UInt32, align: Int):
        if text == "":
            return
        var r = shape(st, text)
        var k = self.tk
        draw_run(self.s, r, run_x(r, x, align) * k + self.tx, baseline * k + self.ty, k, color, self.clip())

    def image(mut self, pixels: List[UInt32], pw: Int, ph: Int, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        if pw <= 0 or ph <= 0 or len(pixels) < pw * ph:
            return
        self.bitmap(make_bitmap(pixels.copy(), pw, ph), x, y, w, h, smooth)

    def bitmap(mut self, b: Bitmap, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        draw_bitmap(self.s, b, x * self.tk + self.tx, y * self.tk + self.ty, w * self.tk, h * self.tk, smooth)

    def note(mut self, meaning: String):
        pass

    def fill(mut self, color: UInt32):
        self.s.fill(color)

    def rect(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64):
        var k = self.tk
        if self.crisp_on:
            var u = crisp_span(x, w, k, self.tx)
            var v = crisp_span(y, h, k, self.ty)
            rect(self.s, u[0] * k + self.tx, v[0] * k + self.ty, u[1] * k, v[1] * k, color, radius * k)
            return
        rect(self.s, x * k + self.tx, y * k + self.ty, w * k, h * k, color, radius * k)

    def shadow(mut self, x: Float64, y: Float64, w: Float64, h: Float64, radius: Float64, blur: Float64, color: UInt32):
        var k = self.tk
        draw_shadow(self.s, x * k + self.tx, y * k + self.ty, w * k, h * k, radius * k, blur / 2 * k, color)

    def rect_hole(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64):
        self.rect(x, y, w, h, color, radius)

    def rect_hole_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64, br: Float64):
        self.rect_corner(x, y, w, h, color, radius, br)

    def rect_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, br: Float64):
        if self.crisp_on:
            var u = crisp_span(x, w, self.tk, self.tx)
            var v = crisp_span(y, h, self.tk, self.ty)
            self.polygon(corner_rect(u[0], v[0], u[1], v[1], radius, radius, br, radius), color)
            return
        self.polygon(corner_rect(x, y, w, h, radius, radius, br, radius), color)

    def line(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64, width: Float64, color: UInt32):
        var k = self.tk
        if self.crisp_on:
            var b = crisp_line(x0, y0, x1, y1, width, k, self.tx, self.ty)
            if b[0]:
                rect(self.s, b[1] * k + self.tx, b[2] * k + self.ty, b[3] * k, b[4] * k, color, 0)
                return
        line(self.s, x0 * k + self.tx, y0 * k + self.ty, x1 * k + self.tx, y1 * k + self.ty, width * k, color)

    def circle(mut self, x: Float64, y: Float64, radius: Float64, color: UInt32):
        circle(self.s, x * self.tk + self.tx, y * self.tk + self.ty, radius * self.tk, color)

    def polygon(mut self, pts: List[Float64], color: UInt32):
        polygon(self.s, pts, color, self.tx, self.ty, self.tk)

    def stroke(mut self, pts: List[Float64], width: Float64, color: UInt32):
        var k = self.tk
        for i in range(0, len(pts) - 2, 2):
            line(self.s, pts[i] * k + self.tx, pts[i + 1] * k + self.ty, pts[i + 2] * k + self.tx, pts[i + 3] * k + self.ty, width * k, color)
        for i in range(0, len(pts) - 1, 2):
            circle(self.s, pts[i] * k + self.tx, pts[i + 1] * k + self.ty, width / 2 * k, color)

    def text(mut self, font: Font, text: String, x: Float64, baseline: Float64, size: Float64, color: UInt32, weight: Int, align: Int,
             slant: Float64):
        var k = self.tk
        # (goal 104) the numbers a Scene keeps (Float32), so a recorded scene replays these pixels exactly: the text's
        # pre-blend is steep enough at low coverage to show a 1e-5 px difference as a level
        var fx = Float64(Float32(x))
        var fb = Float64(Float32(baseline))
        var fs = Float64(Float32(size))
        font.draw(self.s, text, fx * k + self.tx, fb * k + self.ty, fs * k, color, weight, align, Float64(Float32(slant)))


struct KeptPaint(Movable):
    """(D-8013) A layer whose picture depends on little (a desk's dots, a grid): painted once, its ops replayed while the
    token holds, under the same version (a renderer keeps what it built from them, compared by that number alone).

        if desk.begin(p, "desk", token, k):     # a layer begun; False: replayed, nothing to draw
            draw_desk(p, …)
            desk.end(p)

    `cap` pictures are kept (D-8024; the least recently begun goes first): one readied ahead, or the last few seen."""

    var kept: List[KeptOps]
    var tokens: List[String]
    var versions: List[Int]
    var used: List[Int]
    var cap: Int
    var stamp: Int
    var at: Int  # the picture being drawn
    var mark: Int
    var replays: Int  # paints answered by the kept ops, and drawn (tests, diagnosis)
    var draws: Int

    def __init__(out self, cap: Int = 1):
        self.replays = 0
        self.draws = 0
        self.kept = List[KeptOps]()
        self.tokens = List[String]()
        self.versions = List[Int]()
        self.used = List[Int]()
        self.cap = max(cap, 1)
        self.stamp = 0
        self.at = -1
        self.mark = -1

    def begin[P: Painter](mut self, mut p: P, key: String, token: String, k: Float64, tx: Float64 = 0, ty: Float64 = 0) -> Bool:
        """Layer `key` (scale k, moved by (tx, ty) device px) begun; True: draw it now, then end()."""
        p.begin_layer(key)
        p.layer_transform(tx, ty, k)
        self.stamp += 1
        self.at = -1
        for i in range(len(self.tokens)):
            if self.tokens[i] == token:
                self.at = i
                break
        if self.at >= 0 and p.ops_replay(self.kept[self.at]):
            p.layer_version(self.versions[self.at])
            self.used[self.at] = self.stamp
            self.replays += 1
            return False
        self.draws += 1
        if self.at < 0:
            if len(self.tokens) < self.cap:
                self.kept.append(KeptOps())
                self.tokens.append(token)
                self.versions.append(0)
                self.used.append(0)
                self.at = len(self.tokens) - 1
            else:
                self.at = 0
                for i in range(1, len(self.used)):
                    if self.used[i] < self.used[self.at]:
                        self.at = i
                self.kept[self.at] = KeptOps()
                self.tokens[self.at] = token
            self.versions[self.at] = serial()  # (never an old picture's number, nor another KeptPaint's)
        self.used[self.at] = self.stamp
        p.layer_version(self.versions[self.at])
        self.mark = p.ops_mark()
        return True

    def end[P: Painter](mut self, mut p: P):
        if self.mark >= 0 and self.at >= 0:
            self.kept[self.at] = p.ops_capture(self.mark)


struct Scene(Painter, Movable, Copyable):
    """A display list: ops in order, STRIDE floats each, a colour each, a text for text ops; layers are runs of ops."""

    var w: Int
    var h: Int
    var k: Float64
    var is_still: Bool
    var again: Bool
    var t_ns: Int  # when the frame will be shown (now_ns's clock), set by a host; 0: now (time_ns reads the clock)
    var kinds: List[UInt8]
    var nums: List[Float32]
    var colors: List[UInt32]
    var text_of: List[Int32]  # the op's text (index into texts), or -1
    var texts: List[String]
    var layer_keys: List[String]
    var layer_starts: List[Int]  # the first op of each layer
    var layer_versions: List[Int]  # each layer's version (-1: compare its items)
    var images: List[Bitmap]  # OP_IMAGE's pictures (num 4 = which, num 5 = its width, negative: not smooth)
    var path: List[Float32]  # OP_POLY's points, x, y interleaved (num 0 = the first point's index, num 1 = how many)
    var layer_tx: List[Float64]  # each layer's transform (layer_transform; not part of its picture: same_layer ignores it)
    var layer_ty: List[Float64]
    var layer_tk: List[Float64]
    var note_ops: List[Int]  # the ops that carry a meaning, and the meanings
    var notes: List[String]
    var layer_tiled: List[Bool]  # (D-7940) layer_tiles: kept as raster tiles; its extent (x0, y0, x1, y1 per layer)
    var layer_ext: List[Float64]
    var layer_since: List[Int]  # layer_damage's base version (-1: no damage given), and the rects (layer, x0, y0, x1, y1)
    var layer_snap: List[String]  # (D-7956) layer_snapshot: the file, the app's tag, and whether its ops are still coming
    var layer_snap_tag: List[String]
    var layer_hold: List[Bool]
    var layer_opsv: List[Int]  # (D-7969) layer_ops_version (-1: none given)
    var layer_reuse_v: List[Int]  # (D-7987, D-8006) the keeping every replayed run in the layer came from (-1: none, -2: several)
    var layer_cap: List[Int]  # (D-8006) the keeping made of this layer's ops while they were drawn (-1: none), and how many
    var layer_cap_n: List[Int]
    var reuse: List[Int]  # (D-7987) replayed runs: layer, offset in it, offset in the kept version's layer, count (4 per run)
    var layer_snap_note: List[String]  # (written in the snapshot's head for the app to read back first: its page grid)
    var dmg_layer: List[Int]
    var dmg: List[Float64]

    def __init__(out self, width: Int, height: Int, scale: Float64):
        self.w = width
        self.h = height
        self.k = scale
        self.is_still = False
        self.again = False
        self.t_ns = 0
        self.kinds = List[UInt8](capacity=4096)
        self.nums = List[Float32](capacity=4096 * STRIDE)
        self.colors = List[UInt32](capacity=4096)
        self.text_of = List[Int32](capacity=4096)
        self.texts = List[String](capacity=1024)
        self.layer_keys = List[String]()
        self.layer_starts = List[Int]()
        self.layer_versions = List[Int]()
        self.images = List[Bitmap]()
        self.path = List[Float32](capacity=4096)
        self.layer_tx = List[Float64]()
        self.layer_ty = List[Float64]()
        self.layer_tk = List[Float64]()
        self.note_ops = List[Int]()
        self.notes = List[String]()
        self.layer_tiled = List[Bool]()
        self.layer_ext = List[Float64]()
        self.layer_since = List[Int]()
        self.layer_snap = List[String]()
        self.layer_snap_tag = List[String]()
        self.layer_hold = List[Bool]()
        self.layer_snap_note = List[String]()
        self.layer_opsv = List[Int]()
        self.layer_reuse_v = List[Int]()
        self.layer_cap = List[Int]()
        self.layer_cap_n = List[Int]()
        self.reuse = List[Int]()
        self.dmg_layer = List[Int]()
        self.dmg = List[Float64]()

    def reset(mut self, width: Int, height: Int, scale: Float64):
        """Empty again for the next frame, keeping the memory (a host recycles last frame's list)."""
        self.w = width
        self.h = height
        self.k = scale
        self.is_still = False
        self.again = False
        self.t_ns = 0
        self.kinds.clear()
        self.nums.clear()
        self.colors.clear()
        self.text_of.clear()
        self.texts.clear()
        self.layer_keys.clear()
        self.layer_starts.clear()
        self.layer_versions.clear()
        self.images.clear()
        self.path.clear()
        self.layer_tx.clear()
        self.layer_ty.clear()
        self.layer_tk.clear()
        self.note_ops.clear()
        self.notes.clear()
        self.layer_tiled.clear()
        self.layer_ext.clear()
        self.layer_since.clear()
        self.layer_snap.clear()
        self.layer_snap_tag.clear()
        self.layer_hold.clear()
        self.layer_snap_note.clear()
        self.layer_opsv.clear()
        self.layer_reuse_v.clear()
        self.layer_cap.clear()
        self.layer_cap_n.clear()
        self.reuse.clear()
        self.dmg_layer.clear()
        self.dmg.clear()

    def width(self) -> Int:
        return self.w

    def height(self) -> Int:
        return self.h

    def scale(self) -> Float64:
        return self.k

    def still(self) -> Bool:
        return self.is_still

    def set_again(mut self):
        self.again = True

    def time_ns(self) -> Int:
        return self.t_ns if self.t_ns > 0 else now_ns()

    def ops(self) -> Int:
        return len(self.kinds)

    def begin_layer(mut self, key: String):
        self.layer_keys.append(key)
        self.layer_starts.append(len(self.kinds))
        self.layer_versions.append(-1)
        self.layer_tx.append(0)
        self.layer_ty.append(0)
        self.layer_tk.append(1)
        self.layer_tiled.append(False)
        for _ in range(4):
            self.layer_ext.append(0)
        self.layer_since.append(-1)
        self.layer_snap.append("")
        self.layer_snap_tag.append("")
        self.layer_hold.append(False)
        self.layer_snap_note.append("")
        self.layer_opsv.append(-1)
        self.layer_reuse_v.append(-1)
        self.layer_cap.append(-1)
        self.layer_cap_n.append(0)

    def layer_tiles(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        if len(self.layer_keys) == 0:
            self.begin_layer("")
        var i = len(self.layer_keys) - 1
        self.layer_tiled[i] = True
        self.layer_ext[4 * i] = x0
        self.layer_ext[4 * i + 1] = y0
        self.layer_ext[4 * i + 2] = x1
        self.layer_ext[4 * i + 3] = y1
        self.layer_tx[i] = snap_px(self.layer_tx[i])
        self.layer_ty[i] = snap_px(self.layer_ty[i])

    def layer_damage(mut self, since: Int, x0: Float64, y0: Float64, x1: Float64, y1: Float64):
        if len(self.layer_keys) == 0:
            return
        var i = len(self.layer_keys) - 1
        if self.layer_since[i] != -1 and self.layer_since[i] != since:
            self.layer_since[i] = -2  # (two bases: no usable damage, every tile goes)
            return
        if self.layer_since[i] == -2:
            return
        self.layer_since[i] = since
        self.dmg_layer.append(i)
        self.dmg.append(x0)
        self.dmg.append(y0)
        self.dmg.append(x1)
        self.dmg.append(y1)

    def layer_ops_version(mut self, v: Int):
        if len(self.layer_keys) > 0:
            self.layer_opsv[len(self.layer_keys) - 1] = v

    def ops_mark(self) -> Int:
        return len(self.kinds)

    def ops_capture(mut self, from_op: Int) -> KeptOps:
        var k = KeptOps()
        k.ok = True
        if len(self.layer_keys) > 0:  # (D-7987) which version of the layer these ops belong to, and where in it they began
            var li = len(self.layer_keys) - 1
            k.cap_id = serial()
            k.layer_off = from_op - self.layer_range(li)[0]
            if k.layer_off == 0:  # (the layer's whole op list so far is what is being kept: an index built from it names it)
                self.layer_cap[li] = k.cap_id
                self.layer_cap_n[li] = len(self.kinds) - from_op
        _copy_ops(self.kinds, self.nums, self.colors, self.text_of, self.texts, self.images, self.path, from_op, len(self.kinds),
                  k.kinds, k.nums, k.colors, k.text_of, k.texts, k.images, k.path)
        for q in range(len(self.note_ops)):
            if self.note_ops[q] >= from_op:
                k.note_ops.append(self.note_ops[q] - from_op)
                k.notes.append(self.notes[q])
        return k^

    def ops_replay_range(mut self, kept: KeptOps, a: Int, b: Int) -> Bool:
        if not kept.ok or a < 0 or b > len(kept.kinds) or a > b:
            return False
        if len(self.layer_keys) == 0:
            self.begin_layer("")
        var base = len(self.kinds)
        self._reused(kept, base, a, b - a)
        _copy_ops(kept.kinds, kept.nums, kept.colors, kept.text_of, kept.texts, kept.images, kept.path, a, b,
                  self.kinds, self.nums, self.colors, self.text_of, self.texts, self.images, self.path)
        var lo = 0  # (notes are kept in op order: the first at or after a, by halves)
        var hi = len(kept.note_ops)
        while lo < hi:
            var mid = (lo + hi) // 2
            if kept.note_ops[mid] < a:
                lo = mid + 1
            else:
                hi = mid
        var q = lo
        while q < len(kept.note_ops) and kept.note_ops[q] < b:
            self.note_ops.append(kept.note_ops[q] - a + base)
            self.notes.append(kept.notes[q])
            q += 1
        return True

    def _reused(mut self, kept: KeptOps, base: Int, a: Int, n: Int):
        """(D-7987) Kept ops [a, a + n) now at op `base` of the current layer: a renderer whose index was built from the
        version they were kept at may take their boxes from it instead of measuring them again."""
        var li = len(self.layer_keys) - 1
        if li < 0 or n <= 0:
            return
        if kept.cap_id < 0:
            self.layer_reuse_v[li] = -2
            return
        if self.layer_reuse_v[li] == -1:
            self.layer_reuse_v[li] = kept.cap_id
        elif self.layer_reuse_v[li] != kept.cap_id:
            self.layer_reuse_v[li] = -2
            return
        var dst = base - self.layer_range(li)[0]
        var src = a + kept.layer_off
        var r = len(self.reuse)
        if r >= 4 and self.reuse[r - 4] == li and self.reuse[r - 3] + self.reuse[r - 1] == dst and self.reuse[r - 2] + self.reuse[r - 1] == src:
            self.reuse[r - 1] += n  # (one run with the one before it)
            return
        self.reuse += [li, dst, src, n]

    def reuse_of(self, i: Int) -> List[Int]:
        """(D-7987) Layer i's replayed runs as (offset in the layer, offset in the kept one, count) triples,
        all of the keeping layer_reuse_v[i]; empty when none, or when they came from several."""
        var out = List[Int]()
        if i >= len(self.layer_reuse_v) or self.layer_reuse_v[i] < 0:
            return out^
        for q in range(len(self.reuse) // 4):
            if self.reuse[4 * q] == i:
                out += [self.reuse[4 * q + 1], self.reuse[4 * q + 2], self.reuse[4 * q + 3]]
        return out^

    def ops_replay(mut self, kept: KeptOps) -> Bool:
        if not kept.ok:
            return False
        if len(self.layer_keys) == 0:
            self.begin_layer("")
        var base = len(self.kinds)
        self._reused(kept, base, 0, len(kept.kinds))
        var t0 = len(self.texts)
        var i0 = len(self.images)
        var p0 = len(self.path) // 2
        self.kinds += kept.kinds.copy()
        var nb = len(self.nums)
        self.nums += kept.nums.copy()
        self.colors += kept.colors.copy()
        for t in kept.text_of:
            self.text_of.append(Int32(Int(t) + t0) if t >= 0 else t)
        for op in range(len(kept.kinds)):
            var kind = Int(kept.kinds[op])
            if kind == OP_IMAGE:
                self.nums[nb + op * STRIDE + 4] += Float32(i0)
            elif kind == OP_POLY or kind == OP_STROKE:
                self.nums[nb + op * STRIDE] += Float32(p0)
        self.texts += kept.texts.copy()
        for im in kept.images:
            self.images.append(im.copy())
        self.path += kept.path.copy()
        for q in range(len(kept.note_ops)):
            self.note_ops.append(kept.note_ops[q] + base)
            self.notes.append(kept.notes[q])
        return True

    def layer_snapshot(mut self, path: String, tag: String, hold: Bool, note: String):
        if len(self.layer_keys) == 0:
            return
        var i = len(self.layer_keys) - 1
        self.layer_snap[i] = path
        self.layer_snap_tag[i] = tag
        self.layer_hold[i] = hold
        self.layer_snap_note[i] = note

    def damage_of(self, i: Int) -> List[Float64]:
        """Layer i's damage rects (x0, y0, x1, y1 each), in its units."""
        var out = List[Float64]()
        for d in range(len(self.dmg_layer)):
            if self.dmg_layer[d] == i:
                for c in range(4):
                    out.append(self.dmg[4 * d + c])
        return out^

    def layer_version(mut self, version: Int):
        if len(self.layer_versions) > 0:
            self.layer_versions[len(self.layer_versions) - 1] = version

    def layer_transform(mut self, dx: Float64, dy: Float64, k: Float64):
        if len(self.layer_keys) == 0:
            self.begin_layer("")
        var i = len(self.layer_keys) - 1
        self.layer_tx[i] = dx
        self.layer_ty[i] = dy
        self.layer_tk[i] = k

    def moved(self, i: Int) -> Bool:
        """Whether layer i is shown with a transform (not as drawn)."""
        return self.layer_tx[i] != 0 or self.layer_ty[i] != 0 or self.layer_tk[i] != 1

    def push_clip(mut self, x: Float64, y: Float64, w: Float64, h: Float64):
        self._op(OP_CLIP, x, y, w, h, 0, 0, 0, -1)

    def pop_clip(mut self):
        self._op(OP_UNCLIP, 0, 0, 0, 0, 0, 0, 0, -1)

    def image(mut self, pixels: List[UInt32], pw: Int, ph: Int, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        if pw <= 0 or ph <= 0 or len(pixels) < pw * ph:
            return
        self.bitmap(make_bitmap(pixels.copy(), pw, ph), x, y, w, h, smooth)

    def bitmap(mut self, b: Bitmap, x: Float64, y: Float64, w: Float64, h: Float64, smooth: Bool = True):
        if b[].w <= 0 or b[].h <= 0:
            return
        self.images.append(b.copy())
        self._op(OP_IMAGE, x, y, w, h, Float64(len(self.images) - 1), Float64(b[].w) if smooth else -Float64(b[].w), 0, -1)

    def note(mut self, meaning: String):
        if len(self.kinds) > 0:
            self.note_ops.append(len(self.kinds) - 1)
            self.notes.append(meaning)

    def meaning_of(self, op: Int) -> String:
        """What op `op` stands for ("" when it carries no note)."""
        for k in range(len(self.note_ops)):
            if self.note_ops[k] == op:
                return self.notes[k]
        return ""

    def layers(self) -> Int:
        return len(self.layer_keys)

    def layer_range(self, i: Int) -> Tuple[Int, Int]:
        """Layer i's ops: [first, end). Ops before the first layer belong to layer 0 (a scene with no layers is one)."""
        var first = 0 if i == 0 else self.layer_starts[i]
        var end = self.layer_starts[i + 1] if i + 1 < len(self.layer_starts) else len(self.kinds)
        return (first, end)

    def _op(mut self, kind: Int, a: Float64, b: Float64, c: Float64, d: Float64, e: Float64, f: Float64, color: UInt32, text: Int32):
        if len(self.layer_keys) == 0:
            self.begin_layer("")
        self.kinds.append(UInt8(kind))
        self.nums.append(Float32(a))
        self.nums.append(Float32(b))
        self.nums.append(Float32(c))
        self.nums.append(Float32(d))
        self.nums.append(Float32(e))
        self.nums.append(Float32(f))
        self.colors.append(color)
        self.text_of.append(text)

    def fill(mut self, color: UInt32):
        self._op(OP_FILL, 0, 0, Float64(self.w), Float64(self.h), 0, 0, color, -1)

    def rect(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64):
        if w <= 0 or h <= 0:
            return
        self._op(OP_RECT, x, y, w, h, radius, 0, color, -1)

    def shadow(mut self, x: Float64, y: Float64, w: Float64, h: Float64, radius: Float64, blur: Float64, color: UInt32):
        if w <= 0 or h <= 0:
            return
        self._op(OP_SHADOW, x, y, w, h, radius, max(blur, 0.0), color, -1)

    def rect_hole(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64):
        if w <= 0 or h <= 0:
            return
        var hl = hole if hole > 0 and w - 2 * hole > 1 and h - 2 * hole > 1 else 0.0  # (no middle worth leaving out: 0)
        self._op(OP_RECT, x, y, w, h, radius, hl, color, -1)

    def rect_hole_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, hole: Float64, br: Float64):
        if w <= 0 or h <= 0:
            return
        if not (hole > 0 and w - 2 * hole > 1 and h - 2 * hole > 1) or br <= 0:
            self.rect_corner(x, y, w, h, color, radius, br)
            return
        # (the corner in the text's place, which a rect doesn't use: −2 − its radius' float bits)
        self._op(OP_RECT, x, y, w, h, radius, hole, color, Int32(-2) - bitcast[DType.int32](Float32(min(br, min(w, h) / 2))))

    def corner_of(self, op: Int) -> Float64:
        """A holed rect's bottom-right corner, when it has a radius of its own (0: it doesn't)."""
        var t = Int(self.text_of[op])
        return Float64(bitcast[DType.float32](Int32(-2 - t))) if t < -1 else 0.0

    def rect_corner(mut self, x: Float64, y: Float64, w: Float64, h: Float64, color: UInt32, radius: Float64, br: Float64):
        if w <= 0 or h <= 0:
            return
        self._op(OP_RECT, x, y, w, h, radius, -min(br, min(w, h) / 2) if br > 0 else 0.0, color, -1)  # (below zero: not a hole, the corner's radius)

    def line(mut self, x0: Float64, y0: Float64, x1: Float64, y1: Float64, width: Float64, color: UInt32):
        self._op(OP_LINE, x0, y0, x1, y1, width, 0, color, -1)

    def crisp(mut self, on: Bool):
        """(goal 104) Painter.crisp: an op the executors read (the snap needs the layer's transform, which a kept layer
        may change after its ops are recorded)."""
        self._op(OP_CRISP, 1.0 if on else 0.0, 0, 0, 0, 0, 0, 0, -1)

    def circle(mut self, x: Float64, y: Float64, radius: Float64, color: UInt32):
        self._op(OP_CIRCLE, x, y, radius, 0, 0, 0, color, -1)

    def polygon(mut self, pts: List[Float64], color: UInt32):
        var n = len(pts) // 2
        if n < 3:
            return
        var first = len(self.path) // 2
        var at = len(self.path)
        var total = at + 2 * n
        if total > self.path.capacity():
            self.path.reserve(total + total // 2)
        self.path.resize(unsafe_uninit_length=total)
        var q = self.path.unsafe_ptr()
        var p = pts.unsafe_ptr()
        # (goal 80: the bounds are taken while the points go by, in pairs; batching and culling read them)
        var lo = SIMD[DType.float32, 2](Float32(pts[0]), Float32(pts[1]))
        var hi = lo
        for z in range(n):
            var v = SIMD[DType.float32, 2](Float32(p.unsafe_offset(2 * z)[]), Float32(p.unsafe_offset(2 * z + 1)[]))
            lo = min(lo, v)
            hi = max(hi, v)
            q.unsafe_offset(at + 2 * z)[] = v[0]
            q.unsafe_offset(at + 2 * z + 1)[] = v[1]
        self._op(OP_POLY, Float64(first), Float64(n), Float64(lo[0]), Float64(lo[1]), Float64(hi[0]), Float64(hi[1]), color, -1)

    def stroke(mut self, pts: List[Float64], width: Float64, color: UInt32):
        var n = len(pts) // 2
        if n < 1:
            return
        var first = len(self.path) // 2
        for v in pts:
            self.path.append(Float32(v))
        self._op(OP_STROKE, Float64(first), Float64(n), width, 0, 0, 0, color, -1)

    def poly_x(self, op: Int, i: Int) -> Float64:
        """Point i of polygon op."""
        return Float64(self.path[(Int(self.nums[op * STRIDE]) + i) * 2])

    def poly_y(self, op: Int, i: Int) -> Float64:
        return Float64(self.path[(Int(self.nums[op * STRIDE]) + i) * 2 + 1])

    def text(mut self, font: Font, text: String, x: Float64, baseline: Float64, size: Float64, color: UInt32, weight: Int, align: Int,
             slant: Float64):
        if text == "":
            return
        self.texts.append(text)
        self._op(OP_TEXT, x, baseline, size, slant, Float64(weight), Float64(align), color, Int32(len(self.texts) - 1))

    def run(mut self, st: TextStyle, text: String, x: Float64, baseline: Float64, color: UInt32, align: Int):
        if text == "":
            return
        self.texts.append(st.family + "\x1f" + text)
        self._op(OP_RUN, x, baseline, st.size, Float64(st.weight), Float64(align * 4 + (2 if st.exact else 0) + (1 if st.italic else 0)), st.letter_spacing, color,
                 Int32(len(self.texts) - 1))

    def run_style(self, op: Int) -> TextStyle:
        """An OP_RUN's style (its family, weight, italic, size, letter spacing)."""
        var t = self.text_at(op)
        var cut = t.find("\x1f").or_else(-1)
        var st = TextStyle(String(t[byte=:cut]), Int(self.num(op, 3)), (Int(self.num(op, 4)) & 1) == 1, self.num(op, 2))
        st.letter_spacing = self.num(op, 5)
        st.exact = (Int(self.num(op, 4)) & 2) == 2
        return st

    def run_text(self, op: Int) -> String:
        var t = self.text_at(op)
        return String(t[byte=t.find("\x1f").or_else(-1) + 1:])

    def run_align(self, op: Int) -> Int:
        return Int(self.num(op, 4)) // 4

    def num(self, op: Int, j: Int) -> Float64:
        return Float64(self.nums[op * STRIDE + j])

    def text_at(self, op: Int) -> String:
        var t = Int(self.text_of[op])
        return self.texts[t] if t >= 0 else String("")

    def same_op(self, p: Int, other: Scene, q: Int) -> Bool:
        """Whether op p here draws exactly what op q of `other` does (kind, numbers, colour, text, points, pixels)."""
        if self.kinds[p] != other.kinds[q] or self.colors[p] != other.colors[q]:
            return False
        if Int(self.kinds[p]) == OP_POLY or Int(self.kinds[p]) == OP_STROKE:  # (its points, not where they sit in the path list)
            var m = Int(self.num(p, 1))
            if Int(other.num(q, 1)) != m or self.nums[p * STRIDE + 2] != other.nums[q * STRIDE + 2]:
                return False
            var a0 = Int(self.num(p, 0)) * 2
            var b0 = Int(other.num(q, 0)) * 2
            for z in range(2 * m):
                if self.path[a0 + z] != other.path[b0 + z]:
                    return False
            return True
        for x in range(STRIDE):
            if self.nums[p * STRIDE + x] != other.nums[q * STRIDE + x]:
                return False
        if self.text_of[p] >= 0 and self.text_at(p) != other.text_at(q):
            return False
        if self.text_of[p] < 0 and self.text_of[p] != other.text_of[q]:  # (a holed rect's corner)
            return False
        if Int(self.kinds[p]) == OP_IMAGE and self.images[Int(self.num(p, 4))][].hash != other.images[Int(other.num(q, 4))][].hash:
            return False
        return True

    def same_layer(self, i: Int, other: Scene, j: Int) -> Bool:
        """Whether layer i of this scene draws exactly what layer j of `other` does (same ops, numbers, colours, texts)."""
        var a = self.layer_range(i)
        var b = other.layer_range(j)
        if self.layer_keys[i] != other.layer_keys[j]:
            return False
        if self.layer_tiled[i] != other.layer_tiled[j]:
            return False
        if self.layer_tiled[i]:  # (D-7940: a tiled layer's version is its content's; its ops also depend on its extent)
            for c in range(4):
                if self.layer_ext[4 * i + c] != other.layer_ext[4 * j + c]:
                    return False
        if self.layer_versions[i] >= 0 and other.layer_versions[j] >= 0:  # (the drawing code said which picture it is)
            return self.layer_versions[i] == other.layer_versions[j]
        if a[1] - a[0] != b[1] - b[0]:
            return False
        for n in range(a[1] - a[0]):
            if not self.same_op(a[0] + n, other, b[0] + n):
                return False
        return True

    def appends(self, i: Int, other: Scene, j: Int) -> Int:
        """When layer i is layer j of `other` with more ops drawn after it (a finished ink stroke joining the page): how
        many ops they share (the new ones follow), so a host adds only those to what it kept. -1 otherwise: another key,
        fewer or as many ops, any op different, a clip among the new ones or one the shared ops leave open (D-1219).
        Compares the items, whatever the layers' versions say."""
        if self.layer_keys[i] != other.layer_keys[j]:
            return -1
        var a = self.layer_range(i)
        var b = other.layer_range(j)
        var n = b[1] - b[0]
        if a[1] - a[0] <= n:
            return -1
        for op in range(a[0] + n, a[1]):
            var kind = Int(self.kinds[op])
            if kind == OP_CLIP or kind == OP_UNCLIP or kind == OP_FILL:  # (what's added must stand on its own)
                return -1
        var open = 0  # (a clip left open by the shared ops would cut the new ones: not an append)
        for m in range(n):
            if not self.same_op(a[0] + m, other, b[0] + m):
                return -1
            var kind = Int(self.kinds[a[0] + m])
            open += 1 if kind == OP_CLIP else (-1 if kind == OP_UNCLIP else 0)
        return n if open == 0 else -1

    def op_bounds(self, op: Int) -> List[Float64]:
        """Where op draws, in its layer's units: [x0, y0, x1, y1] (polygons, rects, circles, lines, images); empty for
        the others (text, fills, clips: no box the Scene knows). Rect and circle boxes leave out a stroke's width: a host
        that repaints by box (GTK's mend) pads them by 3 px, enough for ink polygons, not for thick-stroked shapes."""
        var kind = Int(self.kinds[op])
        var out = List[Float64]()
        if kind == OP_POLY or kind == OP_STROKE:
            var x0 = self.poly_x(op, 0)
            var y0 = self.poly_y(op, 0)
            var x1 = x0
            var y1 = y0
            for z in range(1, Int(self.num(op, 1))):
                var x = self.poly_x(op, z)
                var y = self.poly_y(op, z)
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
            var hw = self.num(op, 2) / 2 + 1 if kind == OP_STROKE else 0.0
            out = [x0 - hw, y0 - hw, x1 + hw, y1 + hw]
        elif kind == OP_RECT or kind == OP_IMAGE:
            out = [self.num(op, 0), self.num(op, 1), self.num(op, 0) + self.num(op, 2), self.num(op, 1) + self.num(op, 3)]
        elif kind == OP_SHADOW:
            var g = shadow_reach(self.num(op, 5) / 2)
            out = [self.num(op, 0) - g, self.num(op, 1) - g, self.num(op, 0) + self.num(op, 2) + g, self.num(op, 1) + self.num(op, 3) + g]
        elif kind == OP_CIRCLE:
            var r = self.num(op, 2)
            out = [self.num(op, 0) - r, self.num(op, 1) - r, self.num(op, 0) + r, self.num(op, 1) + r]
        elif kind == OP_LINE:
            var hw = self.num(op, 4) / 2 + 1
            out = [min(self.num(op, 0), self.num(op, 2)) - hw, min(self.num(op, 1), self.num(op, 3)) - hw,
                   max(self.num(op, 0), self.num(op, 2)) + hw, max(self.num(op, 1), self.num(op, 3)) + hw]
        return out^

    def removed_ops(self, i: Int, other: Scene, j: Int) -> List[Int]:
        """When layer i is layer j of `other` with some ops taken out and nothing else changed (strokes erased): which
        of the other layer's ops went, counted from its first op, in order. Empty otherwise: another key, nothing taken
        out, anything new or different. A host keeps what it built for the rest (GTK: the layer node's children,
        D-1707) instead of building the layer again."""
        var out = List[Int]()
        if self.layer_keys[i] != other.layer_keys[j]:
            return out^
        var a = self.layer_range(i)
        var b = other.layer_range(j)
        if a[1] - a[0] >= b[1] - b[0]:
            return out^
        var p = a[0]
        for q in range(b[0], b[1]):  # (greedy: this layer must be a subsequence of the other's)
            if p < a[1] and self.same_op(p, other, q):
                p += 1
                continue
            out.append(q - b[0])
        if p != a[1]:
            return List[Int]()
        return out^

    def removed_box(self, other: Scene, j: Int, gone: List[Int]) -> List[Float64]:
        """The box around ops `gone` of layer j of `other` ([x0, y0, x1, y1], the layer's units); empty when one of them
        has no box (text)."""
        var out = List[Float64]()
        var first = other.layer_range(j)[0]
        for n in range(len(gone)):
            var box = other.op_bounds(first + gone[n])
            if len(box) == 0:
                return List[Float64]()
            if n == 0:
                out = box^
            else:
                out = [min(out[0], box[0]), min(out[1], box[1]), max(out[2], box[2]), max(out[3], box[3])]
        return out^

    def removes(self, i: Int, other: Scene, j: Int) -> List[Float64]:
        """When layer i is layer j of `other` with some ops taken out and nothing else changed (strokes erased): the box
        around what was taken out ([x0, y0, x1, y1], the layer's units), so a host redraws only there (D-1220). Empty
        otherwise: another key, nothing taken out, anything new or different, or a taken-out op with no box (text)."""
        var gone = self.removed_ops(i, other, j)
        if len(gone) == 0:
            return List[Float64]()
        return self.removed_box(other, j, gone)

    def has_runs(self) -> Bool:
        """It holds text in real faces (fonttext's runs), which a replay into GTK's render nodes can't draw."""
        for k in self.kinds:
            if Int(k) == OP_RUN:
                return True
        return False

    def raster(self, mut s: Surface, font: Font):
        """Plays the list into pixels (the CPU reference: tests, screenshots, hosts without a GPU path), each layer
        through its transform."""
        var clips = List[Tuple[Float64, Float64, Float64, Float64]]()  # (x0, y0, x1, y1): rects are cut to the innermost
        var whole = (s.clip_x0, s.clip_y0, s.clip_x1, s.clip_y1)
        var layer = -1
        var end = 0
        var tx = 0.0
        var ty = 0.0
        var tk = 1.0
        var crisp = False  # (goal 104) Scene.crisp, per layer
        for op in range(len(self.kinds)):
            while op >= end and layer + 1 < self.layers():
                layer += 1
                end = self.layer_range(layer)[1]
                tx = self.layer_tx[layer]
                ty = self.layer_ty[layer]
                tk = self.layer_tk[layer]
                crisp = False
            var kind = Int(self.kinds[op])
            if kind == OP_CRISP:
                crisp = self.num(op, 0) > 0
                continue
            var c = self.colors[op]
            if len(clips) > 0 and kind != OP_TEXT:  # (every primitive but the plain text is cut, as the GPU's scissor does)
                ref q = clips[len(clips) - 1]
                s.clip_x0 = Int(q[0] + 0.5)
                s.clip_y0 = Int(q[1] + 0.5)
                s.clip_x1 = Int(q[2] + 0.5)
                s.clip_y1 = Int(q[3] + 0.5)
            else:
                s.clip_x0 = whole[0]
                s.clip_y0 = whole[1]
                s.clip_x1 = whole[2]
                s.clip_y1 = whole[3]
            if kind == OP_FILL:
                s.fill(c)
            elif kind == OP_CLIP:
                var x0 = self.num(op, 0) * tk + tx
                var y0 = self.num(op, 1) * tk + ty
                var x1 = x0 + self.num(op, 2) * tk
                var y1 = y0 + self.num(op, 3) * tk
                if len(clips) > 0:
                    ref o = clips[len(clips) - 1]
                    x0 = max(x0, o[0])
                    y0 = max(y0, o[1])
                    x1 = min(x1, o[2])
                    y1 = min(y1, o[3])
                clips.append((x0, y0, x1, y1))
            elif kind == OP_UNCLIP:
                if len(clips) > 0:
                    _ = clips.pop()
            elif kind == OP_RECT:
                var rx = self.num(op, 0)
                var ry = self.num(op, 1)
                var rw = self.num(op, 2)
                var rh = self.num(op, 3)
                if crisp:
                    var u = crisp_span(rx, rw, tk, tx)
                    var v = crisp_span(ry, rh, tk, ty)
                    rx = u[0]
                    rw = u[1]
                    ry = v[0]
                    rh = v[1]
                if self.corner_of(op) > 0:
                    var r0 = self.num(op, 4)
                    polygon(s, corner_rect(rx, ry, rw, rh, r0, r0, self.corner_of(op), r0), c, tx, ty, tk)
                    continue
                if self.num(op, 5) < 0:  # (a corner of its own)
                    var r0 = self.num(op, 4)
                    polygon(s, corner_rect(rx, ry, rw, rh, r0, r0, -self.num(op, 5), r0), c, tx, ty, tk)
                    continue
                var x = rx * tk + tx
                var y = ry * tk + ty
                var w = rw * tk
                var h = rh * tk
                if len(clips) > 0:  # (text isn't cut: pixels are measured with the metrics they're drawn with)
                    ref k = clips[len(clips) - 1]
                    var x1 = min(x + w, k[2])
                    var y1 = min(y + h, k[3])
                    x = max(x, k[0])
                    y = max(y, k[1])
                    w = x1 - x
                    h = y1 - y
                if w > 0 and h > 0:
                    rect(s, x, y, w, h, c, self.num(op, 4) * tk)
            elif kind == OP_SHADOW:
                var cut = len(clips) > 0
                var keep0 = s.clip_x0
                var keep1 = s.clip_y0
                var keep2 = s.clip_x1
                var keep3 = s.clip_y1
                if cut:
                    ref q = clips[len(clips) - 1]
                    s.clip_x0 = max(keep0, Int(q[0] + 0.5))
                    s.clip_y0 = max(keep1, Int(q[1] + 0.5))
                    s.clip_x1 = min(keep2, Int(q[2] + 0.5))
                    s.clip_y1 = min(keep3, Int(q[3] + 0.5))
                draw_shadow(s, self.num(op, 0) * tk + tx, self.num(op, 1) * tk + ty, self.num(op, 2) * tk, self.num(op, 3) * tk, self.num(op, 4) * tk,
                            self.num(op, 5) / 2 * tk, c)
                s.clip_x0 = keep0
                s.clip_y0 = keep1
                s.clip_x1 = keep2
                s.clip_y1 = keep3
            elif kind == OP_CIRCLE:
                circle(s, self.num(op, 0) * tk + tx, self.num(op, 1) * tk + ty, self.num(op, 2) * tk, c)
            elif kind == OP_LINE:
                if crisp:
                    var bx = crisp_line(self.num(op, 0), self.num(op, 1), self.num(op, 2), self.num(op, 3), self.num(op, 4), tk, tx, ty)
                    if bx[0]:
                        rect(s, bx[1] * tk + tx, bx[2] * tk + ty, bx[3] * tk, bx[4] * tk, c, 0)
                        continue
                line(s, self.num(op, 0) * tk + tx, self.num(op, 1) * tk + ty, self.num(op, 2) * tk + tx, self.num(op, 3) * tk + ty, self.num(op, 4) * tk, c)
            elif kind == OP_POLY:
                var m = Int(self.num(op, 1))
                var a0 = Int(self.num(op, 0)) * 2
                var pts = List[Float64](capacity=2 * m)
                for z in range(2 * m):
                    pts.append(Float64(self.path[a0 + z]))
                polygon(s, pts, c, tx, ty, tk)
            elif kind == OP_STROKE:
                var m = Int(self.num(op, 1))
                var sw = self.num(op, 2) * tk
                for z in range(m - 1):
                    line(s, self.poly_x(op, z) * tk + tx, self.poly_y(op, z) * tk + ty, self.poly_x(op, z + 1) * tk + tx, self.poly_y(op, z + 1) * tk + ty, sw, c)
                for z in range(m):
                    circle(s, self.poly_x(op, z) * tk + tx, self.poly_y(op, z) * tk + ty, sw / 2, c)
            elif kind == OP_IMAGE:
                draw_bitmap(s, self.images[Int(self.num(op, 4))], self.num(op, 0) * tk + tx, self.num(op, 1) * tk + ty, self.num(op, 2) * tk, self.num(op, 3) * tk, self.num(op, 5) > 0)
            elif kind == OP_TEXT:
                font.draw(s, self.text_at(op), self.num(op, 0) * tk + tx, self.num(op, 1) * tk + ty, self.num(op, 2) * tk, c, Int(self.num(op, 4)), Int(self.num(op, 5)),
                          self.num(op, 3))
            elif kind == OP_RUN:
                var r = shape(self.run_style(op), self.run_text(op))
                var cl = Clip(0, 0, s.width, s.height)
                if len(clips) > 0:
                    ref q = clips[len(clips) - 1]
                    cl = Clip(Int(q[0] + 0.5), Int(q[1] + 0.5), Int(q[2] + 0.5), Int(q[3] + 0.5))
                draw_run(s, r, run_x(r, self.num(op, 0), self.run_align(op)) * tk + tx, self.num(op, 1) * tk + ty, tk, c, cl)
        s.clip_x0 = whole[0]
        s.clip_y0 = whole[1]
        s.clip_x1 = whole[2]
        s.clip_y1 = whole[3]
