# Goal 104 M3, the Mac: tests/test_crisp.mojo's cases drawn by Metal into an IOSurface (built on the Mac by scripts/mac104
# crisp with the Metal frameworks). Every case crisp, every width right, as on the CPU executor.  → "crisp metal: ok"
from mojoui.text import Font
from mojoui.gpu2d import GlyphAtlas, build_batches
from mojoui.gpu2d_metal import Metal2D, read_iosurface
from mojoui.hosts.apple_canvas import io_surface
from crisp_cases import scales, origins, size_of, crisp_scene, check_case


def main() raises:
    var font = Font()
    var atlas = GlyphAtlas(font)
    var mtl = Metal2D(atlas)
    if not mtl.ok:
        raise Error("no Metal: " + mtl.why)
    var cases = 0
    for k in scales():
        for o in origins():
            var sz = size_of(k)
            var io = io_surface(sz[0], sz[1])
            if not mtl.render(build_batches(crisp_scene(k, o, True), atlas, font, False), io, sz[0], sz[1]):
                raise Error("Metal render at " + String(k) + "x")
            check_case("Metal", read_iosurface(io, sz[0], sz[1]), k, o)
            cases += 1
    print("crisp metal:", cases, "cases")
    print("crisp metal: ok")
