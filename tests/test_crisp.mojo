# Goal 104 M3: Scene.crisp. At 1.25, 1.5, 1.6, 1.75 and 2× and fractional origins, crisp rects, borders and lines land on
# whole device px (no grey pixel), each as wide as its CSS width × the scale rounded (≥ 1 px), on the scene's own raster,
# the CPU painter, the GPU renderer's CPU executor and GL; a box moving 0.1 CSS px a frame keeps its width; crisp(True)
# then crisp(False) draws exactly what no crisp call draws. GL needs the GPU (scripts/gpu-free); CRISP_NO_GL=1 leaves it out.
#   pixi run mojo run -I . tests/test_crisp.mojo        → "crisp: ok"
from std.os import getenv
from mojoui.canvas import Surface
from mojoui.text import Font
from mojoui.scene import Scene, SurfacePainter
from mojoui.gpu2d import GlyphAtlas, Frame2D, build_batches, fill_layers, execute_cpu
from mojoui.gpu2d_gl import GL2D, headless_gl33
from crisp_cases import scales, origins, WHITE, BLACK, size_of, crisp_scene, check_case, grey_pixels, widths, want_widths


def executor(sc: Scene, atlas: GlyphAtlas, font: Font, k: Float64) -> List[UInt32]:
    var sz = size_of(k)
    var px = List[UInt32](length=sz[0] * sz[1], fill=WHITE)
    var s = Surface(Int(px.unsafe_ptr()), sz[0], sz[1], k)
    execute_cpu(build_batches(sc, atlas, font, False), atlas, s)
    return px^


def raster(sc: Scene, font: Font, k: Float64) -> List[UInt32]:
    var sz = size_of(k)
    var px = List[UInt32](length=sz[0] * sz[1], fill=WHITE)
    var s = Surface(Int(px.unsafe_ptr()), sz[0], sz[1], k)
    sc.raster(s, font)
    return px^


def painter(k: Float64, o: Float64) -> List[UInt32]:
    """The same shapes through SurfacePainter (the painter-to-pixels path)."""
    var sz = size_of(k)
    var px = List[UInt32](length=sz[0] * sz[1], fill=WHITE)
    var p = SurfacePainter(Surface(Int(px.unsafe_ptr()), sz[0], sz[1], k))
    p.begin_layer("lines")
    p.layer_transform(0, 0, k)
    p.crisp(True)
    p.rect(8 + o, 8 + o, 40.3, 1, BLACK, 0)  # (the painter draws a rect hole solid: its border as four rects)
    p.rect(8 + o, 8 + o, 1, 20.7, BLACK, 0)
    p.rect(8 + o + 40.3 - 1, 8 + o, 1, 20.7, BLACK, 0)
    p.rect(8 + o, 8 + o + 20.7 - 1, 40.3, 1, BLACK, 0)
    p.line(60 + o, 8, 60 + o, 40, 1, BLACK)
    p.line(70, 14 + o, 110, 14 + o, 1, BLACK)
    p.rect(8 + o, 40 + o, 30.4, 1, BLACK, 0)
    p.rect(70 + o, 24, 2.5, 20, BLACK, 0)
    p.rect(80.2 + o, 30.6, 20.3, 12.45, BLACK, 0)
    _ = p^
    return px^


def gl_pixels(mut gl: GL2D, sc: Scene, atlas: GlyphAtlas, font: Font, k: Float64) raises -> List[UInt32]:
    var sz = size_of(k)
    var tex = gl.make_texture(sz[0], sz[1])
    if not gl.render(build_batches(sc, atlas, font, False), tex, sz[0], sz[1]):
        raise Error("GL render: " + gl.why)
    var px = List[UInt32](length=sz[0] * sz[1], fill=0)
    if not gl.read(tex, sz[0], sz[1], Int(px.unsafe_ptr())):
        raise Error("GL read back")
    gl.delete(17, tex)  # F_DELETE_TEXTURES
    return px^


def same(a: List[UInt32], b: List[UInt32]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def main() raises:
    var font = Font()
    var atlas = GlyphAtlas(font)
    var use_gl = getenv("CRISP_NO_GL") != "1"
    var gl = GL2D()
    if use_gl:
        if headless_gl33() == 0:
            raise Error("no headless GL 3.3 context (EGL device platform)")
        if not gl.start(False):
            raise Error("GL2D.start: " + gl.why)
        gl.upload_atlas(atlas)
    var cases = 0
    for k in scales():
        for o in origins():
            var sc = crisp_scene(k, o, True)
            check_case("CPU executor", executor(sc, atlas, font, k), k, o)
            check_case("Scene.raster", raster(sc, font, k), k, o, False)
            check_case("SurfacePainter", painter(k, o), k, o)
            if use_gl:
                check_case("GL", gl_pixels(gl, sc, atlas, font, k), k, o)
            # crisp off: what it was (grey edges somewhere at a fractional scale), and a toggle changes nothing
            var off = executor(crisp_scene(k, o, False), atlas, font, k)
            if not same(off, executor(crisp_scene(k, o, False, True), atlas, font, k)):
                raise Error("crisp(True); crisp(False) changed the frame at " + String(k) + "x")
            if not same(raster(crisp_scene(k, o, False), font, k), raster(crisp_scene(k, o, False, True), font, k)):
                raise Error("crisp(True); crisp(False) changed Scene.raster's frame at " + String(k) + "x")
            if k != 2.0 and grey_pixels(off) == 0:
                raise Error("without crisp, " + String(k) + "x should leave grey edges (the test would prove nothing)")
            cases += 1
    # a layer offset by a fractional translation still lands on whole device px (its shapes keep their place in CSS px)
    for k in scales():
        check_case("CPU executor, layer at (0.37, 0.61) px", executor(crisp_scene(k, 0, True, False, 0.37, 0.61), atlas, font, k), k, 0)
    # crisp ends with its layer: left on in one layer, the next draws as if it were never called
    for k in scales():
        var a = crisp_scene(k, 0.37, False)
        var b = Scene(a.w, a.h, k)
        b.begin_layer("bg")
        b.fill(WHITE)
        b.crisp(True)  # (left on: the next layer must not inherit it)
        b.rect(1.3, 1.3, 2.4, 2.4, WHITE, 0)
        b.begin_layer("lines")
        b.layer_transform(0, 0, k)
        b.rect_hole(8 + 0.37, 8 + 0.37, 40.3, 20.7, BLACK, 0, 1)
        b.line(60 + 0.37, 8, 60 + 0.37, 40, 1, BLACK)
        b.line(70, 14 + 0.37, 110, 14 + 0.37, 1, BLACK)
        b.rect(8 + 0.37, 40 + 0.37, 30.4, 1, BLACK, 0)
        b.rect(70 + 0.37, 24, 2.5, 20, BLACK, 0)
        b.rect(80.2 + 0.37, 30.6, 20.3, 12.45, BLACK, 0)
        if not same(executor(a, atlas, font, k), executor(b, atlas, font, k)) or not same(raster(a, font, k), raster(b, font, k)):
            raise Error("crisp left on in one layer reached the next at " + String(k) + "x")
    # nothing stays nothing: a crisp rect of no width and a line of no width draw no pixel
    var z = Scene(100, 60, 1.6)
    z.begin_layer("bg")
    z.fill(WHITE)
    z.begin_layer("z")
    z.layer_transform(0, 0, 1.6)
    z.crisp(True)
    z._op(1, 10.3, 10.3, 0, 5, 0, 0, BLACK, -1)  # (OP_RECT straight in: Scene.rect drops a zero width itself)
    z.line(20.3, 5, 20.3, 30, 0, BLACK)
    if grey_pixels(executor(z, atlas, font, 1.6)) != 0 or grey_pixels(raster(z, font, 1.6)) != 0:
        raise Error("a crisp shape of no size drew pixels")
    # a layer built from its second op on (fill_layers' skip_ops: a layer that only grew) still knows crisp is on
    for k in scales():
        var full = crisp_scene(k, 0.37, True)
        var f = Frame2D()
        fill_layers(f, full, atlas, font, 1, 2, skip_ops=2, cull=False)  # (layer 1's crisp op and its border left out)
        var sz = size_of(k)
        var px = List[UInt32](length=sz[0] * sz[1], fill=WHITE)
        var s = Surface(Int(px.unsafe_ptr()), sz[0], sz[1], k)
        execute_cpu(f, atlas, s)
        if grey_pixels(px) != 0:
            raise Error("a layer built from its third op lost crisp at " + String(k) + "x")
    # a box moving 0.1 CSS px a frame keeps every width (at 1.6×, the hardest: 1 CSS px = 1.6 device px)
    var k = 1.6
    var want = want_widths(k)
    for step in range(11):
        var o = Float64(step) * 0.1
        var got = widths(executor(crisp_scene(k, o, True), atlas, font, k), k)
        for i in range(len(want)):
            if got[i] != want[i]:
                raise Error("moving: at +" + String(o) + " shape " + String(i) + " is " + String(got[i]) + " px, want " + String(want[i]))
    print("crisp:", cases, "cases (5 scales × 6 origins) on the CPU executor, Scene.raster, SurfacePainter" + (", GL" if use_gl else " (GL left out)") + "; moving box keeps its widths")
    print("crisp: ok")
