"""Goal 104: fit Skia's mask pre-blend (contrast, gamma) to headless Chromium on this machine. Our raw coverage comes
from build/g104/ours_dark_16.png (black on white: coverage = 1 - v); Chromium draws the same line in several text and
background colours; for each (contrast, gamma) candidate, our coverage through Skia's table, blended as Chromium blends
(sRGB, no linearisation), is compared with Chromium's pixels."""
import io, base64, itertools
from pathlib import Path
import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright
ROOT = Path(__file__).resolve().parents[3]
FONT = "data:font/ttf;base64," + base64.b64encode((ROOT / "fonts/geist/Geist[wght].ttf").read_bytes()).decode()
import os
K = float(os.environ.get("K", "1.6"))
PAIRS = [("#000000", "#ffffff"), ("#ffffff", "#000000"), ("#777777", "#ffffff"), ("#ffffff", "#333333"),
         ("#2563eb", "#ffffff"), ("#e5e7eb", "#1f2937"), ("#1f2937", "#f3f4f6"), ("#facc15", "#111111")]

def srgb_to_lin(x): return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)
def lin_to_srgb(x): return np.where(x <= 0.0031308, x * 12.92, 1.055 * np.power(np.maximum(x, 0), 1 / 2.4) - 0.055)
def to_luma(g, x): return srgb_to_lin(x) if g == 0 else np.power(x, g)
def from_luma(g, x): return lin_to_srgb(x) if g == 0 else np.power(np.maximum(x, 0), 1 / g)

def table(lum255, contrast, g):
    """SkTMaskGamma_build_correcting_lut for one luminance (0..255)."""
    src = lum255 / 255.0; dst = 1 - src
    lin_src = to_luma(g, src); lin_dst = to_luma(g, dst)
    c = contrast * lin_dst
    a = np.arange(256) / 255.0
    srca = a + (1 - a) * c * a
    if abs(src - dst) < 1 / 256:
        return np.rint(255 * srca)
    out = from_luma(g, lin_src * srca + (1 - srca) * lin_dst)
    return np.rint(255 * (out - dst) / (src - dst))

def lum_of(hexc, g):
    r, gg, b = (int(hexc[i:i + 2], 16) / 255 for i in (1, 3, 5))
    l = to_luma(g, r) * 0.2126 + to_luma(g, gg) * 0.7152 + to_luma(g, b) * 0.0722  # SK_LUM_COEFF (Rec. 709)
    lum = int(round(float(from_luma(g, l)) * 255))
    return ((lum >> 5) << 5) | ((lum >> 5) << 2) | ((lum >> 5) >> 1)  # CanonicalColor at 3 bits (sk_t_scale255<3>)

def chrome_shots():
    out = {}
    with sync_playwright() as p:
        b = p.chromium.launch(); ctx = b.new_context(device_scale_factor=K, viewport={"width": 240, "height": 40}); pg = ctx.new_page()
        for fg, bg in PAIRS:
            pg.set_content(f"<html><head><style>@font-face{{font-family:G;src:url('{FONT}')}}body{{margin:0;background:{bg}}}span{{position:absolute;left:10px;top:10px;font:400 14px G;color:{fg};white-space:pre}}</style></head><body><span>Quick note, illustrated</span></body></html>")
            pg.evaluate("document.fonts.ready.then(() => document.fonts.size)")
            out[(fg, bg)] = np.asarray(Image.open(io.BytesIO(pg.screenshot())).convert("RGB"), dtype=float)
        b.close()
    return out

def rgb(h): return np.array([int(h[i:i + 2], 16) for i in (1, 3, 5)], dtype=float)

import sys
OURS = sys.argv[1] if len(sys.argv) > 1 else "build/g104/ours_dark_16.png"
cov = 1 - np.asarray(Image.open(ROOT / OURS).convert("L"), dtype=float) / 255
# align our coverage to Chromium's black-on-white once (whole pixels)
shots = chrome_shots()
ck = 1 - shots[("#000000", "#ffffff")].mean(axis=2) / 255
best = max(((dx, dy) for dx in range(-8, 9) for dy in range(-8, 9)), key=lambda s: (ck * np.roll(np.roll(cov, s[1], 0), s[0], 1)).sum())
cov = np.roll(np.roll(cov, best[1], 0), best[0], 1)
ci = np.rint(cov * 255).astype(int)
mask = (ci > 0) | (ck > 0.01)
print("shift", best)

def err(contrast, g, verbose=False):
    tot = 0.0
    for fg, bg in PAIRS:
        t = table(lum_of(fg, g), contrast, g) if (contrast, g) != (0, 1) else np.arange(256.0)
        a = t[ci] / 255.0
        ours = rgb(fg)[None, None, :] * a[..., None] + rgb(bg)[None, None, :] * (1 - a[..., None])
        d = np.abs(ours - shots[(fg, bg)])[mask].mean()
        tot += d
        if verbose: print(f"   {fg} on {bg}: mean |diff| {d:.2f} levels")
    return tot / len(PAIRS)

print("linear (ours today):", round(err(0, 1, True), 3))
grid = sorted((err(c, g), c, g) for c, g in itertools.product([0, 0.1, 0.2, 0.25, 0.3, 0.4, 0.5, 0.75, 1.0], [0, 1.0, 1.1, 1.2, 1.3, 1.4, 1.5, 1.8, 2.2]))
for e, c, g in grid[:6]: print(f"contrast {c} gamma {g}: {e:.3f}")
e, c, g = grid[0]; print("best, per pair:"); err(c, g, True)
