# Goal 104: every cell of build/g104/corpus.tsv (docs/goals/104/textcorpus.py) drawn by one of our text paths, one PNG a cell.
#   build/g104/corpus <mode> <corpus.tsv> <out dir>
# mode: cpu   mojoui.fonttext's draw_run straight into a Surface (SurfacePainter, the CPU painters)
#       gpu2d the GPU 2D renderer's batches drawn by its CPU executor (what GL and Metal must match)
# Each cell: its background, then the line at (10, 10) CSS px: baseline 10 + the face's ascent, as the browser places a
# span's first line (line-height: normal; the half-leading is 0 for normal).
from std.sys import argv
from mojoui.canvas import Surface
from mojoui.png import encode_png
from mojoui.text import Font
from mojoui.scene import Scene
from mojoui.fonttext import TextStyle, shape, draw_run, Clip, line_metrics
from mojoui.gpu2d import GlyphAtlas, Frame2D, build_batches, execute_cpu


def hex_color(h: String) raises -> UInt32:
    var v = 0
    for c in h.as_bytes():
        var d = Int(c)
        v = v * 16 + (d - 48 if d <= 57 else (d - 87 if d >= 97 else d - 55))
    return UInt32(0xFF000000) | UInt32((v >> 16) & 0xFF) | (UInt32((v >> 8) & 0xFF) << 8) | (UInt32(v & 0xFF) << 16)


def save(px: List[UInt32], w: Int, h: Int, path: String) raises:
    var b = encode_png(px, w, h)
    with open(path, "w") as f:
        f.write_bytes(b)


def main() raises:
    var mode = String(argv()[1])
    var out = String(argv()[3])
    var lines = open(String(argv()[2]), "r").read().split("\n")
    var font = Font()
    var atlas = GlyphAtlas(font)
    var n = 0
    for ref line in lines:
        if line.byte_length() == 0:
            continue
        var f = line.split("\t")
        var cid = String(f[0])
        var st = TextStyle(String(f[1]), Int(f[2]), False, Float64(f[3]))
        var k = Float64(f[4])
        var fg = hex_color(String(f[5]))
        var bg = hex_color(String(f[6]))
        var w = Int(f[7])
        var h = Int(f[8])
        var text = String(f[9])
        var m = line_metrics(st)
        var baseline = 10.0 + Float64(m.ascent)
        var px = List[UInt32](length=w * h, fill=bg)
        if mode == "cpu":
            var s = Surface(Int(px.unsafe_ptr()), w, h, k)
            var run = shape(st, text)
            draw_run(s, run, 10 * k, baseline * k, k, fg, Clip(0, 0, w, h))
        else:
            var sc = Scene(w, h, k)
            sc.begin_layer("bg")
            sc.fill(bg)
            sc.begin_layer("words")
            sc.layer_transform(0, 0, k)
            sc.run(st, text, 10, baseline, fg, 0)
            var frame = build_batches(sc, atlas, font, False)
            if mode == "gpu2d":
                var s = Surface(Int(px.unsafe_ptr()), w, h, k)
                execute_cpu(frame, atlas, s)
            else:
                raise Error("mode " + mode + ": docs/goals/104/corpus_gl.mojo draws GL")
        save(px, w, h, out + "/" + cid + ".png")
        _ = len(px)
        n += 1
    print("corpus:", mode, n, "cells ->", out)
