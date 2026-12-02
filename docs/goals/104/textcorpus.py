"""Goal 104: text against Chromium, cell by cell (faces × sizes × device scales × text/background colours).

    pixi run python docs/goals/104/textcorpus.py spec                 build/g104/corpus.tsv (the cells; the Mojo side reads it)
    pixi run python docs/goals/104/textcorpus.py chrome [OUT]         Chromium's picture of every cell (OUT: build/g104/chrome)
    pixi run python docs/goals/104/textcorpus.py score DIR [REF] [--json F]   our pictures (DIR/<id>.png) against REF's

A cell is one line of text in one face, size and colour pair at one device scale, drawn at (10, 10) CSS px on its
background. Scoring: our picture is moved by the best whole-pixel shift (±8 px, by ink correlation: a baseline that sits a
pixel apart is a layout matter, not a rendering one), then the mean |difference| per channel, in levels (0–255), over the
pixels either picture inks. Lower is nearer Chromium. The mean over cells is the score.
"""
import base64
import io
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g104"
FACES = [  # family, weight, file (the web app's own faces, OFL, fonts/)
    ("Geist", 400, "geist/Geist[wght].ttf"),
    ("IBM Plex Sans", 400, "ibmplexsans/IBMPlexSans[wdth,wght].ttf"),
    ("Source Serif 4", 400, "sourceserif4/SourceSerif4[opsz,wght].ttf"),
    ("Geist Mono", 400, "geistmono/GeistMono[wght].ttf"),
    ("Bricolage Grotesque", 700, "bricolagegrotesque/BricolageGrotesque[opsz,wdth,wght].ttf"),
]
SIZES = [12, 14, 20]
SCALES = [1.0, 1.6, 2.0]
PAIRS = [("#1f1b16", "#fffdf8"), ("#000000", "#ffffff"), ("#6b7280", "#ffffff"), ("#ffffff", "#000000"),
         ("#e5e7eb", "#1f2937"), ("#2563eb", "#ffffff")]
TEXT = "Quick notes: 3 maps, 12 ideas (gyp)"


def cells(scales=None):
    out = []
    for fam, wt, _ in FACES:
        for size in SIZES:
            for k in (scales or SCALES):
                for fg, bg in PAIRS:
                    cid = f"{fam.replace(' ', '')}-{wt}-{size}-{k}-{fg[1:]}-{bg[1:]}"
                    out.append(dict(id=cid, family=fam, weight=wt, size=size, k=k, fg=fg, bg=bg, text=TEXT))
    return out


def quarter_cells(k):
    """One glyph moved by quarter device pixels (x = 10 + q/4 device px, q = 0..4): does its ink move with it? (A whole
    line can't tell: with unrounded advances its glyphs round at different fractions and its ink drifts either way, D-10407.)"""
    return [dict(id=f"quarter-{k}-{q}", family="Geist", weight=400, size=14, k=k, fg="#000000", bg="#ffffff", text="o", x=10 + q * 0.25 / k) for q in range(5)]


def quarter_steps(d, k):
    """How far the ink's centroid moves between consecutive quarter-pixel cells, device px."""
    xs = []
    for c in quarter_cells(k):
        a = 255 - np.asarray(Image.open(d / f"{c['id']}.png").convert("L"), dtype=float)
        xs.append(float((a.sum(axis=0) * np.arange(a.shape[1])).sum() / a.sum()))
    return [round(xs[i + 1] - xs[i], 3) for i in range(4)]


def box(c):
    """The cell's picture size in device px."""
    return int(round((40 + 22 * c["size"]) * c["k"])), int(round((20 + 2 * c["size"]) * c["k"]))


def spec(scales=None, path=None, quarter=None):
    OUT.mkdir(parents=True, exist_ok=True)
    path = path or OUT / "corpus.tsv"
    with open(path, "w") as f:
        for c in (quarter_cells(quarter) if quarter else cells(scales)):
            w, h = box(c)
            f.write("\t".join([c["id"], c["family"], str(c["weight"]), str(c["size"]), str(c["k"]), c["fg"][1:], c["bg"][1:], str(w), str(h), c["text"], str(c.get("x", 10))]) + "\n")
    print(f"{len(quarter_cells(quarter) if quarter else cells(scales))} cells -> {path}")


def chrome(out, scales=None, quarter=None):
    from playwright.sync_api import sync_playwright
    out.mkdir(parents=True, exist_ok=True)
    css = "".join(f"@font-face{{font-family:'{fam}';font-weight:100 900;src:url(data:font/ttf;base64,"
                  f"{base64.b64encode((ROOT / 'fonts' / file).read_bytes()).decode()})}}" for fam, _, file in FACES)
    with sync_playwright() as p:
        b = p.chromium.launch()
        version = b.version
        for k in ([quarter] if quarter else (scales or SCALES)):
            ctx = b.new_context(device_scale_factor=k, viewport={"width": 400, "height": 100})
            pg = ctx.new_page()
            for c in [c for c in (quarter_cells(quarter) if quarter else cells(scales)) if c["k"] == k]:
                w, h = box(c)
                pg.set_viewport_size({"width": int(round(w / k)), "height": int(round(h / k))})
                pg.set_content(f"<html><head><style>{css} body{{margin:0;background:{c['bg']}}} span{{position:absolute;left:{c.get('x', 10)}px;"
                               f"top:10px;font:{c['weight']} {c['size']}px '{c['family']}';color:{c['fg']};white-space:pre}}</style></head>"
                               f"<body><span>{c['text']}</span></body></html>")
                n = pg.evaluate("document.fonts.ready.then(() => [...document.fonts].filter(f => f.status == 'loaded').length)")
                assert n >= 1, f"{c['id']}: no web face loaded"
                png = pg.screenshot()
                im = Image.open(io.BytesIO(png)).convert("RGB")
                if im.size != (w, h):
                    im = im.crop((0, 0, w, h))
                im.save(out / f"{c['id']}.png")
            ctx.close()
        b.close()
    (out / "chrome.txt").write_text(f"Chromium {version} (playwright headless), {len(cells(scales))} cells\n")
    print(f"Chromium {version}: {len(cells(scales))} cells -> {out}")


def score_one(ours, ref, reach=8):
    if ours.shape != ref.shape:
        h, w = min(ours.shape[0], ref.shape[0]), min(ours.shape[1], ref.shape[1])
        ours, ref = ours[:h, :w], ref[:h, :w]
    bg = ref[1, 1]
    ink_r = np.abs(ref - bg).max(axis=2)
    ink_o = np.abs(ours - bg).max(axis=2)
    best, at = -1.0, (0, 0)
    for dy in range(-reach, reach + 1):
        for dx in range(-reach, reach + 1):
            v = float((ink_r * np.roll(np.roll(ink_o, dy, 0), dx, 1)).sum())
            if v > best:
                best, at = v, (dx, dy)
    o = np.roll(np.roll(ours, at[1], 0), at[0], 1)
    io_ = np.roll(np.roll(ink_o, at[1], 0), at[0], 1)
    m = (ink_r > 2) | (io_ > 2)
    if not m.any():
        return 0.0, at, 1.0
    ratio = float(io_.sum() / max(ink_r.sum(), 1e-9))  # how much ink ours lays down against Chromium's (1.0: as much)
    return float(np.abs(o - ref)[m].mean()), at, ratio


def score(d, ref, json_out=None, scales=None):
    res, ratios = {}, {}
    for c in cells(scales):
        p, r = d / f"{c['id']}.png", ref / f"{c['id']}.png"
        if not p.exists() or not r.exists():
            res[c["id"]] = None
            continue
        e, at, ratio = score_one(np.asarray(Image.open(p).convert("RGB"), dtype=float), np.asarray(Image.open(r).convert("RGB"), dtype=float))
        res[c["id"]] = round(e, 3)
        ratios[c["id"]] = round(ratio, 4)
    have = [v for v in res.values() if v is not None]
    mean = sum(have) / len(have) if have else None
    by = {}
    for key, pick in (("scale", lambda c: str(c["k"])), ("face", lambda c: c["family"]), ("pair", lambda c: c["fg"] + " on " + c["bg"])):
        groups = {}
        for c in cells(scales):
            if res[c["id"]] is not None:
                groups.setdefault(pick(c), []).append(res[c["id"]])
        by[key] = {g: round(sum(v) / len(v), 3) for g, v in groups.items()}
    def light(c):
        lum = lambda h: sum(int(h[i:i + 2], 16) * w for i, w in ((1, .2126), (3, .7152), (5, .0722)))
        return lum(c["fg"]) > lum(c["bg"])
    ink = {}
    for name, want in (("light on dark", True), ("dark on light", False)):
        v = [abs(1 - ratios[c["id"]]) for c in cells(scales) if c["id"] in ratios and light(c) == want]
        ink[name] = round(sum(v) / len(v), 4) if v else None
    out = {"ink_off": ink, "ratio": ratios, "dir": str(d), "ref": str(ref), "cells": len(cells(scales)), "scored": len(have), "mean": round(mean, 3) if mean is not None else None, "by": by, "cell": res}
    if json_out:
        Path(json_out).write_text(json.dumps(out, indent=1))
    print(f"{d.name}: {len(have)}/{len(cells(scales))} cells, mean |diff| over ink {out['mean']} levels")
    print("  ink off Chromium's (mean |1 - ours/theirs|): " + ", ".join(f"{n} {v}" for n, v in ink.items()))
    for key, g in by.items():
        print(f"  by {key}: " + ", ".join(f"{n} {v}" for n, v in g.items()))
    return out


if __name__ == "__main__":
    a = sys.argv[1:]
    sc = [float(x) for x in a[a.index("--scales") + 1].split(",")] if "--scales" in a else None
    if sc:
        i = a.index("--scales"); a = a[:i] + a[i + 2:]
    if not a or a[0] == "spec":
        spec(sc, Path(a[1]) if len(a) > 1 else None)
    elif a[0] == "chrome":
        chrome(Path(a[1]) if len(a) > 1 else OUT / "chrome", sc)
    elif a[0] == "score":
        j = a[a.index("--json") + 1] if "--json" in a else None
        rest = [x for x in a[1:] if x != "--json" and x != j]
        score(Path(rest[0]), Path(rest[1]) if len(rest) > 1 else OUT / "chrome", j, sc)
