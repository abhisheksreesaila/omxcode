"""Goal 104 probe: our CPU text vs headless Chromium's, same line, both polarities, at 1.6x. Aligns by the best whole
pixel shift, then reports ink totals and the mean difference over inked pixels."""
import io
from pathlib import Path
import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright
ROOT = Path(__file__).resolve().parents[3]
import base64
FONT = "data:font/ttf;base64," + base64.b64encode((ROOT / "fonts/geist/Geist[wght].ttf").read_bytes()).decode()
K = 1.6
def chrome(fg, bg):
    with sync_playwright() as p:
        b = p.chromium.launch(); ctx = b.new_context(device_scale_factor=K, viewport={"width": 240, "height": 40}); pg = ctx.new_page()
        pg.set_content(f"<html><head><style>@font-face{{font-family:G;src:url('{FONT}')}}body{{margin:0;background:{bg}}}span{{position:absolute;left:10px;top:10px;font:400 14px G;color:{fg};white-space:pre}}</style></head><body><span>Quick note, illustrated</span></body></html>")
        pg.evaluate("document.fonts.ready.then(() => document.fonts.size)"); png = pg.screenshot(); b.close()
    return np.asarray(Image.open(io.BytesIO(png)).convert("L"), dtype=float)
def ink(a, dark):
    return (255 - a) / 255 if dark else a / 255
def best(a, b):
    bestv, at = -1, (0, 0)
    for dy in range(-12, 13):
        for dx in range(-12, 13):
            s = np.roll(np.roll(b, dy, 0), dx, 1)
            v = (a * s).sum()
            if v > bestv: bestv, at = v, (dx, dy)
    return np.roll(np.roll(b, at[1], 0), at[0], 1), at
for name, fg, bg, dark in (("dark", "#000", "#fff", True), ("light", "#fff", "#000", False)):
    c = ink(chrome(fg, bg), dark)
    o = ink(np.asarray(Image.open(ROOT / f"build/g104/ours_{name}_16.png").convert("L"), dtype=float), dark)
    o, at = best(c, o)
    m = (c > 0.02) | (o > 0.02)
    print(f"{name}: shift {at} ink chrome {c.sum():.1f} ours {o.sum():.1f} ratio {o.sum()/c.sum():.3f}  mean |diff| over ink {np.abs(c-o)[m].mean():.4f}")
    # coverage transfer: for pixels, bin our value -> mean chrome value
    bins = np.linspace(0, 1, 11)
    idx = np.digitize(o[m], bins) - 1
    print("   ours->chrome by tenth:", [round(float(c[m][idx == i].mean()), 2) if (idx == i).any() else None for i in range(10)])
if __name__ == "__main__":
    import sys
    c = chrome("#000", "#fff"); o = np.asarray(Image.open(ROOT / "build/g104/ours_dark_16.png").convert("L"), dtype=float)
    both = np.vstack([c[:, :200], o[:, :200]]).astype(np.uint8)
    Image.fromarray(both).resize((200 * 5, both.shape[0] * 5), Image.NEAREST).save(ROOT / "build/g104/side.png")
