"""Goal 104: which pre-blend (contrast, gamma) brings a machine's raw coverage nearest its Chromium, over a corpus.
    pixi run python docs/goals/104/fit_corpus.py <raw dir> <chrome dir> [--scales 1,2]
<raw dir>: our cells drawn with MOJOUI_TEXT_GAMMA=off (linear blend of raw coverage); each pixel's coverage is recovered
from its own colours ((pixel - bg) / (fg - bg) on the channel where they differ most), sent through Skia's table for the
candidate and blended again, then scored as textcorpus.py scores."""
import importlib.util, itertools, sys
from pathlib import Path
import numpy as np
from PIL import Image
ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
s = importlib.util.spec_from_file_location("tc", ROOT / "docs/goals/104/textcorpus.py"); tc = importlib.util.module_from_spec(s); s.loader.exec_module(tc)
s = importlib.util.spec_from_file_location("fg", ROOT / "docs/goals/104/fit_gamma.py")
def srgb_to_lin(x): return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)
def lin_to_srgb(x): return np.where(x <= 0.0031308, x * 12.92, 1.055 * np.power(np.maximum(x, 0), 1 / 2.4) - 0.055)
def to_luma(g, x): return srgb_to_lin(x) if g == 0 else np.power(x, g)
def from_luma(g, x): return lin_to_srgb(x) if g == 0 else np.power(np.maximum(x, 0), 1 / g)
def table(row, contrast, g):
    b = row << 5; lum = b | (b >> 3) | (b >> 6)
    src = lum / 255.0; dst = 1 - src
    lin_src, lin_dst = to_luma(g, src), to_luma(g, dst)
    c = contrast * lin_dst
    a = np.arange(256) / 255.0
    srca = a + (1 - a) * c * a
    if abs(src - dst) < 1 / 256:
        return np.clip(np.floor(255 * srca + 0.5), 0, 255)
    out = from_luma(g, lin_src * srca + (1 - srca) * lin_dst)
    return np.clip(np.floor(255 * (out - dst) / (src - dst) + 0.5), 0, 255)
def rgb(h): return np.array([int(h[i:i + 2], 16) for i in (1, 3, 5)], dtype=float)
def row_of(h):
    r, g, b = (int(h[i:i + 2], 16) for i in (1, 3, 5))
    return ((r * 54 + g * 183 + b * 19) >> 8) >> 5
a = sys.argv[1:]
scales = [float(x) for x in a[a.index("--scales") + 1].split(",")] if "--scales" in a else None
raw, ref = Path(a[0]), Path(a[1])
cells = tc.cells(scales)
covs = {}
for c in cells:
    p = np.asarray(Image.open(raw / f"{c['id']}.png").convert("RGB"), dtype=float)
    fg, bg = rgb(c["fg"]), rgb(c["bg"])
    ch = int(np.argmax(np.abs(fg - bg)))
    covs[c["id"]] = np.clip(np.rint((p[..., ch] - bg[ch]) / (fg[ch] - bg[ch]) * 255), 0, 255).astype(int)
refs = {c["id"]: np.asarray(Image.open(ref / f"{c['id']}.png").convert("RGB"), dtype=float) for c in cells}
def score(contrast, g):
    errs = []
    for c in cells:
        t = table(row_of(c["fg"]), contrast, g) if contrast is not None else np.arange(256.0)
        al = t[covs[c["id"]]][..., None] / 255.0
        ours = rgb(c["fg"]) * al + rgb(c["bg"]) * (1 - al)
        e, _, _ = tc.score_one(ours, refs[c["id"]], 3)
        errs.append(e)
    return sum(errs) / len(errs)
print("raw (no pre-blend):", round(score(None, 1), 3))
res = sorted((score(c, g), c, g) for c, g in itertools.product([0, 0.1, 0.2, 0.3, 0.5, 0.75, 1.0], [0, 1.0, 1.2, 1.4, 1.8, 2.2]))
for e, c, g in res[:8]:
    print(f"contrast {c} gamma {g}: {e:.3f}")
