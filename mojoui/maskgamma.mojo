# mojoui.maskgamma (goal 104): text coverage corrected by the text colour's luminance, as Skia's mask pre-blend does
# (SkMaskGamma.cpp, SkTMaskGamma_build_correcting_lut; Skia's BSD licence, credited in NOTICE). Coverage straight from
# the rasterizer, blended linearly in sRGB, draws light text on dark too thin and dark text a little heavy; the table
# for each of 8 luminances of the text colour bends coverage so that the blend lands where a blend in linear light,
# plus a little contrast, would. Chromium uses it everywhere (D-10402: on Linux contrast 0.2, gamma 1.2, measured).
#
#   var row = lum_row(color)        # 0..7: the table for this text colour (Skia: integer luma, 3 bits)
#   var t = gamma_tables()           # 8 × 256 bytes, row r at r·256 (the same bytes go into GlyphAtlas's last 8 rows)
#   cov = Int(t[row * 256 + cov])    # before the blend, as Skia applies it to the glyph mask
#
# The settings: MOJOUI_TEXT_GAMMA="contrast,gamma" (gamma 0 = sRGB's curve, 1 = linear), "off" for raw coverage;
# default per machine (Chromium's there, measured: Linux 0.2,1.2; the Mac 0,0, fitted, D-10404).

from std.math import pow
from std.os import getenv
from std.sys import CompilationTarget
from std.memory import Pointer
from std.memory.alloc import alloc, Layout
from mojoui.shared import get_shared, put_shared

comptime SLOT_GAMMA = 241  # mojoui.shared slot: the process's tables (made first by GlyphAtlas or draw_run, on the UI thread: setenv)
comptime GAMMA_ROWS = 8


def _to_luma(g: Float64, x: Float64) -> Float64:
    if g == 0:
        return x / 12.92 if x <= 0.04045 else pow((x + 0.055) / 1.055, 2.4)
    if g == 1:
        return x
    return pow(x, g)


def _from_luma(g: Float64, x: Float64) -> Float64:
    if g == 0:
        return x * 12.92 if x <= 0.0031308 else 1.055 * pow(x, 1.0 / 2.4) - 0.055
    if g == 1:
        return x
    return pow(max(x, 0.0), 1.0 / g)


def _round(x: Float64) -> Int:
    """sk_float_round2int: floor(x + 0.5)."""
    var y = x + 0.5
    var i = Int(y)
    return i - 1 if Float64(i) > y else i


def _scale255_3(base: Int) -> Int:
    """sk_t_scale255<3>: a 3-bit value spread to 0..255 (bits repeated)."""
    var b = base << 5
    return b | (b >> 3) | (b >> 6)


def build_tables(contrast: Float64, gamma: Float64) -> List[UInt8]:
    """Skia's SkTMaskGamma<3,3,3>(contrast, gamma) tables: GAMMA_ROWS × 256 bytes."""
    var out = List[UInt8](length=GAMMA_ROWS * 256, fill=0)
    for row in range(GAMMA_ROWS):
        var src = Float64(_scale255_3(row)) / 255.0
        var lin_src = _to_luma(gamma, src)
        var dst = 1.0 - src
        var lin_dst = _to_luma(gamma, dst)
        var c = contrast * lin_dst  # (contrast tapers off as the text gets lighter)
        for i in range(256):
            var a = Float64(i) / 255.0
            var srca = a + (1.0 - a) * c * a
            var v: Int
            if abs(src - dst) < 1.0 / 256.0:
                v = _round(255.0 * srca)
            else:
                var out_l = _from_luma(gamma, lin_src * srca + (1.0 - srca) * lin_dst)
                v = _round(255.0 * (out_l - dst) / (src - dst))
            out[row * 256 + i] = UInt8(max(0, min(255, v)))
    return out^


struct GammaTables(Movable):
    var on: Bool
    var bytes: List[UInt8]
    var contrast: Float64
    var gamma: Float64

    def __init__(out self):
        var want = getenv("MOJOUI_TEXT_GAMMA", default_setting())
        self.on = want != "off"
        self.contrast = 0.0
        self.gamma = 1.0
        if self.on:
            var parts = want.split(",")
            try:
                self.contrast = Float64(parts[0])
                self.gamma = Float64(parts[1])
            except:
                self.contrast = 0.2
                self.gamma = 1.2
        self.bytes = build_tables(self.contrast, self.gamma) if self.on else _identity()


def default_setting() -> String:
    """Chromium's on this machine (D-10402: Linux, measured; the Mac's: D-10404)."""
    comptime if CompilationTarget.is_macos():
        return "0,0"  # D-10404: Chrome on the Mac, fitted (contrast 0, sRGB's curve)
    return "0.2,1.2"


def _identity() -> List[UInt8]:
    var out = List[UInt8](length=GAMMA_ROWS * 256, fill=0)
    for row in range(GAMMA_ROWS):
        for i in range(256):
            out[row * 256 + i] = UInt8(i)
    return out^


def gamma() -> Pointer[GammaTables, MutUntrackedOrigin]:
    """The process's tables (made once)."""
    var at = get_shared(SLOT_GAMMA)
    if at == 0:
        var p = alloc(Layout[GammaTables].single())
        var ptr = p^.unsafe_leak()
        ptr.unsafe_write(GammaTables())
        at = Int(ptr)
        put_shared(SLOT_GAMMA, at)
    return Pointer[GammaTables, MutUntrackedOrigin](unsafe_from_address=at)


def lum_row(color: UInt32) -> Int:
    """The table for a text colour (0xAABBGGRR): Skia's SkComputeLuminance (integer Rec. 709 luma of the sRGB values),
    its top 3 bits."""
    var r = Int(color & 0xFF)
    var g = Int((color >> 8) & 0xFF)
    var b = Int((color >> 16) & 0xFF)
    var lum = (r * 54 + g * 183 + b * 19) >> 8
    return lum >> 5


def corrected(cov: Int, color: UInt32) -> Int:
    """One coverage (0..255) through the table for `color`."""
    var t = gamma()
    return Int(t[].bytes[lum_row(color) * 256 + cov])


def corrected_f(cov: Float64, row: Int, t: Pointer[GammaTables, MutUntrackedOrigin]) -> Float64:
    """A sampled coverage (0..1, between texels) through row `row`, the table read between its entries as GL's two-tap mix."""
    var x = max(0.0, min(1.0, cov)) * 255.0
    var i = Int(x)
    if i >= 255:
        return Float64(Int(t[].bytes[row * 256 + 255])) / 255.0
    var f = x - Float64(i)
    var a = Float64(Int(t[].bytes[row * 256 + i]))
    var b = Float64(Int(t[].bytes[row * 256 + i + 1]))
    return (a + (b - a) * f) / 255.0
