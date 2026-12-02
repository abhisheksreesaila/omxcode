# Goal 104 (the Mac): every cell of a corpus file drawn by the GPU renderer's Metal backend into an IOSurface, one PNG a cell.
#   corpus_metal metal <corpus.tsv> <out dir>      (built on the Mac with -I . -I docs/goals/104 and the Metal frameworks)
from std.sys import argv
from mojoui.text import Font
from mojoui.gpu2d import GlyphAtlas, build_batches
from mojoui.gpu2d_metal import Metal2D, read_iosurface
from mojoui.hosts.apple_canvas import io_surface
from cells import read_cells, scene_of, save


def main() raises:
    var out = String(argv()[3])
    var font = Font()
    var atlas = GlyphAtlas(font)
    var mtl = Metal2D(atlas)
    if not mtl.ok:
        raise Error("no Metal: " + mtl.why)
    var n = 0
    for ref c in read_cells(String(argv()[2])):
        var io = io_surface(c.w, c.h)
        if not mtl.render(build_batches(scene_of(c), atlas, font, False), io, c.w, c.h):
            raise Error("render " + c.id)
        save(read_iosurface(io, c.w, c.h), c.w, c.h, out + "/" + c.id + ".png")
        n += 1
    print("corpus: metal", n, "cells ->", out)
