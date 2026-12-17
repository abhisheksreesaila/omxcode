# Goal 104: every cell of a corpus file drawn by the GPU renderer's GL backend (headless EGL), one PNG a cell.
#   build/g104/corpus_gl gl <corpus.tsv> <out dir>      (built with -I . -I docs/goals/104; scripts/gpu-free first)
from std.sys import argv
from mojoui.text import Font
from mojoui.gpu2d import GlyphAtlas, build_batches
from mojoui.gpu2d_gl import GL2D, headless_gl33
from cells import read_cells, scene_of, save


def main() raises:
    var out = String(argv()[3])
    var font = Font()
    var atlas = GlyphAtlas(font)
    if headless_gl33() == 0:
        raise Error("no headless GL 3.3 context (EGL device platform)")
    var gl = GL2D()
    if not gl.start(False):
        raise Error("GL2D.start: " + gl.why)
    gl.upload_atlas(atlas)
    var n = 0
    for ref c in read_cells(String(argv()[2])):
        var frame = build_batches(scene_of(c), atlas, font, False)
        var tex = gl.make_texture(c.w, c.h)
        if not gl.render(frame, tex, c.w, c.h):
            raise Error("render: " + gl.why)
        var px = List[UInt32](length=c.w * c.h, fill=0)
        if not gl.read(tex, c.w, c.h, Int(px.unsafe_ptr())):
            raise Error("read back")
        gl.delete(17, tex)  # F_DELETE_TEXTURES
        save(px, c.w, c.h, out + "/" + c.id + ".png")
        n += 1
    print("corpus: gl", n, "cells ->", out)
