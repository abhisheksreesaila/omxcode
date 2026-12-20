"""Goal 104 probe: how headless Chromium draws a 1 CSS px border (and a 0.5 px one) at 1.6x when the box starts on a
fraction of a device pixel: the darkness of each column across the left edge."""
import io
import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.launch()
    for k in (1.6, 2.0, 1.25):
        ctx = b.new_context(device_scale_factor=k, viewport={"width": 120, "height": 60}); pg = ctx.new_page()
        for left, bw, extra in ((10, 1, ""), (10.3, 1, ""), (10.3, 0.5, ""), (10.3, 1, "border-radius:8px;"), (10.3, 1, "transform:translateX(0.1px);")):
            pg.set_content(f"<html><body style='margin:0;background:#fff'><div style='position:absolute;left:{left}px;top:10px;width:60px;height:30px;border:{bw}px solid #000;{extra}'></div></body></html>")
            a = np.asarray(Image.open(io.BytesIO(pg.screenshot())).convert("L"), dtype=float)
            row = a[int(25 * k)]
            x0 = int(left * k) - 2
            print(f"k={k} left={left} border={bw} {extra or 'plain':28s} cols {x0}..: {[int(255 - v) for v in row[x0:x0 + 6]]}  top edge rows: {[int(255 - v) for v in a[int(10*k)-2:int(10*k)+4, int(40*k)]]}")
        ctx.close()
    b.close()
