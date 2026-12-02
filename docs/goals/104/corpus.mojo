# Goal 104: every cell of a corpus file (docs/goals/104/textcorpus.py) drawn by one of our text paths, one PNG a cell.
#   build/g104/corpus <cpu|gpu2d> <corpus.tsv> <out dir>      (built with -I . -I docs/goals/104)
# cpu: fonttext's draw_run into a Surface (SurfacePainter); gpu2d: the GPU renderer's batches by its CPU executor.
from std.sys import argv
from mojoui.text import Font
from mojoui.gpu2d import GlyphAtlas, build_batches
from cells import read_cells, cpu_pixels, scene_of, executor_pixels, save


def main() raises:
    var mode = String(argv()[1])
    var out = String(argv()[3])
    var font = Font()
    var atlas = GlyphAtlas(font)
    var n = 0
    for ref c in read_cells(String(argv()[2])):
        if mode == "cpu":
            save(cpu_pixels(c), c.w, c.h, out + "/" + c.id + ".png")
        elif mode == "gpu2d":
            var frame = build_batches(scene_of(c), atlas, font, False)
            save(executor_pixels(c, frame, atlas), c.w, c.h, out + "/" + c.id + ".png")
        else:
            raise Error("mode " + mode + ": cpu or gpu2d (corpus_gl, corpus_metal draw the GPUs)")
        n += 1
    print("corpus:", mode, n, "cells ->", out)
