# Goal 104 probe: one line drawn by mojoui.fonttext's CPU path (draw_run), black on white, to a PNG.
#   build/g104/probe_ours <k> <out.png>    (FONTTEXT_HINT picks the hinting)
from std.sys import argv
from mojoui.canvas import Surface
from mojoui.png import encode_png
from mojoui.fonttext import TextStyle, shape, draw_run, Clip

def main() raises:
    var k = Float64(argv()[1])
    var W = Int(240 * k)
    var H = Int(40 * k)
    var px = List[UInt32](length=W * H, fill=0xFFFFFFFF)
    var surf = Surface(Int(px.unsafe_ptr()), W, H, k)
    var run = shape(TextStyle("Geist", 400, False, 14), "Quick note, illustrated")
    draw_run(surf, run, 10 * k, 25 * k, k, 0xFF000000, Clip(0, 0, W, H))
    var b = encode_png(px, W, H)
    with open(String(argv()[2]), "w") as f:
        f.write_bytes(b)
    _ = len(px)
