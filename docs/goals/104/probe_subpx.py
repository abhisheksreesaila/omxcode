"""Goal 104 probe: does headless Chromium on this machine place glyphs on sub-pixels? Draws one word at x offsets of a
quarter device pixel and compares the pixels (same picture at every offset = glyphs snapped to whole pixels)."""
import sys, io, hashlib
from pathlib import Path
from playwright.sync_api import sync_playwright
from PIL import Image
ROOT = Path(__file__).resolve().parents[3]
import base64
FONT = "data:font/ttf;base64," + base64.b64encode((ROOT / "fonts/geist/Geist[wght].ttf").read_bytes()).decode()
def page_html(dx_css, color, bg):
    return f"""<html><head><style>@font-face{{font-family:G;src:url('{FONT}')}}
body{{margin:0;background:{bg}}} span{{position:absolute;left:{10+dx_css}px;top:10px;font:400 14px G;color:{color};white-space:pre}}</style></head>
<body><span>Quick note, illustrated</span></body></html>"""
with sync_playwright() as p:
    b = p.chromium.launch()
    for k in (1.0, 1.6, 2.0):
        ctx = b.new_context(device_scale_factor=k, viewport={"width": 240, "height": 40})
        pg = ctx.new_page()
        hs = []
        for q in range(5):
            pg.set_content(page_html(q * 0.25 / k, "#000", "#fff"))
            pg.evaluate("document.fonts.ready.then(() => document.fonts.size)")
            png = pg.screenshot()
            im = Image.open(io.BytesIO(png)).convert("L")
            # shift back by the whole-pixel part so a pure translation compares equal
            px = im.load(); W, H = im.size
            ink = [(255 - px[x, y]) for y in range(H) for x in range(W)]
            tot = sum(ink); cx = sum((255 - px[x, y]) * x for y in range(H) for x in range(W)) / tot
            # first glyph's left edge profile: ink in columns of the first 8 px of text
            hs.append(round(cx, 3))
        print(f"k={k}: offsets 0,.25,.5,.75,1.0 device px -> centroid {hs} steps {[round(hs[i+1]-hs[i],3) for i in range(4)]}")
        ctx.close()
    b.close()
