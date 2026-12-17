# Goal 104: the corpus's cells (build/g104/corpus.tsv, docs/goals/104/textcorpus.py) as scenes and pictures, shared by
# corpus.mojo (cpu, gpu2d), corpus_gl.mojo (GL) and corpus_metal.mojo (Metal, the Mac).
# A cell: id, family, weight, size, k, fg, bg, width, height (device px), text, [x in CSS px, default 10]. The line sits at
# (x, 10) CSS px: baseline 10 + the face's ascent, as the browser places a span's first line.
from mojoui.canvas import Surface
from mojoui.png import encode_png
from mojoui.text import Font
from mojoui.scene import Scene
from mojoui.fonttext import TextStyle, shape, draw_run, Clip, line_metrics
from mojoui.gpu2d import GlyphAtlas, Frame2D, build_batches, execute_cpu


@fieldwise_init
struct Cell(Copyable, Movable):
    var id: String
    var st: TextStyle
    var k: Float64
    var fg: UInt32
    var bg: UInt32
    var w: Int
    var h: Int
    var text: String
    var x: Float64


def hex_color(h: String) -> UInt32:
    var v = 0
    for c in h.as_bytes():
        var d = Int(c)
        v = v * 16 + (d - 48 if d <= 57 else (d - 87 if d >= 97 else d - 55))
    return UInt32(0xFF000000) | UInt32((v >> 16) & 0xFF) | (UInt32((v >> 8) & 0xFF) << 8) | (UInt32(v & 0xFF) << 16)


def read_cells(path: String) raises -> List[Cell]:
    var out = List[Cell]()
    for ref line in open(path, "r").read().split("\n"):
        if line.byte_length() == 0:
            continue
        var f = line.split("\t")
        var x = Float64(f[10]) if len(f) > 10 else 10.0
        out.append(Cell(String(f[0]), TextStyle(String(f[1]), Int(f[2]), False, Float64(f[3])), Float64(f[4]), hex_color(String(f[5])),
                        hex_color(String(f[6])), Int(f[7]), Int(f[8]), String(f[9]), x))
    return out^


def baseline_of(c: Cell) -> Float64:
    return 10.0 + Float64(line_metrics(c.st).ascent)


def cpu_pixels(c: Cell) -> List[UInt32]:
    """fonttext's draw_run straight into a Surface (the CPU painters' path)."""
    var px = List[UInt32](length=c.w * c.h, fill=c.bg)
    var s = Surface(Int(px.unsafe_ptr()), c.w, c.h, c.k)
    var run = shape(c.st, c.text)
    draw_run(s, run, c.x * c.k, baseline_of(c) * c.k, c.k, c.fg, Clip(0, 0, c.w, c.h))
    return px^


def scene_of(c: Cell) -> Scene:
    var sc = Scene(c.w, c.h, c.k)
    sc.begin_layer("bg")
    sc.fill(c.bg)
    sc.begin_layer("words")
    sc.layer_transform(0, 0, c.k)
    sc.run(c.st, c.text, c.x, baseline_of(c), c.fg, 0)
    return sc^


def executor_pixels(c: Cell, frame: Frame2D, atlas: GlyphAtlas) -> List[UInt32]:
    """The GPU renderer's batches drawn by its CPU executor (what GL and Metal must match)."""
    var px = List[UInt32](length=c.w * c.h, fill=c.bg)
    var s = Surface(Int(px.unsafe_ptr()), c.w, c.h, c.k)
    execute_cpu(frame, atlas, s)
    return px^


def save(px: List[UInt32], w: Int, h: Int, path: String) raises:
    var b = encode_png(px, w, h)
    with open(path, "w") as f:
        f.write_bytes(b)
