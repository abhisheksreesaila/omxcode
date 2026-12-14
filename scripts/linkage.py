"""The "how the data connects" slides: an animated first slide (fleet → telemetry → video, then video ↔ telemetry by time)
and three slides of annotated app screenshots for the release-height hunch. Template: docs/demo/linkage.html.

  pixi run python scripts/linkage.py <DROID folder> <shots folder> <out folder> [--mp4]

<DROID folder> holds fleet.csv, telemetry.parquet, clips/ and queries/01-release-height.sql (the Desktop demo folder).
<shots folder> holds two 1920×1080 screenshots from the app: 02-release-posz.png (F00118 at 13.53 s, the telemetry card
scrolled to pos_z) and 04-result.png (the release-height query's result card). Writes <out>/index.html with its fonts,
frames and crops beside it; --mp4 also bakes <out>/linkage.mp4 (slide 1, 30 fps) and <out>/slide-2.png … slide-4.png.
"""

import base64
import csv
import html
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HERO = "F00118"
# a mixed sample for the opening table: worked and failed runs from several labs, the hero among them
SAMPLE = ["S00412", "F00479", "S10233", "S22871", "F05121", HERO, "S31012", "F09877", "S40455", "S48120", "F12001", "S52260"]

SQL_LAID = """WITH r AS (SELECT fleet.episode AS ep, fleet.outcome AS outcome, MAX(telemetry.pos_z) AS h   -- 1 · each run's height when it let go
           FROM fleet JOIN LINKED                                                                 --   (the links do the join)
           WHERE telemetry.gripper_event = 'open'
           GROUP BY fleet.episode, fleet.outcome)
SELECT CASE WHEN h > 0.6 THEN 'above 0.6 m' ELSE '0.6 m or below' END AS let_go,                 -- 2 · two groups
       COUNT(*) AS runs,
       SUM(CASE WHEN outcome = 'failure' THEN 1 ELSE 0 END) AS failures,                          -- 3 · failures in each
       100.0 * SUM(CASE WHEN outcome = 'failure' THEN 1 ELSE 0 END) / COUNT(*) AS failure_pct
FROM r GROUP BY CASE WHEN h > 0.6 THEN 'above 0.6 m' ELSE '0.6 m or below' END"""


def build(data, shots, out):
    data, shots, out = Path(data), Path(shots), Path(out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "fonts").mkdir(exist_ok=True)
    for f in ("Geist-Variable.ttf", "GeistMono-Variable.ttf"):
        shutil.copy(ROOT / "mojoui/hosts/static/fonts" / f, out / "fonts" / f)
    # frames of the hero's clip, four a second
    frames = out / "frames"
    shutil.rmtree(frames, ignore_errors=True)
    frames.mkdir()
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(data / "clips" / f"{HERO}.mp4"), "-vf", "fps=4,scale=764:-2",
                    "-q:v", "4", "-start_number", "0", str(frames / "f%03d.jpg")], check=True)
    n_frames = len(list(frames.glob("f*.jpg")))
    # the two crops
    from PIL import Image
    (out / "shots").mkdir(exist_ok=True)
    Image.open(shots / "02-release-posz.png").crop((965, 190, 1910, 1000)).save(out / "shots/hunch.png")
    Image.open(shots / "04-result.png").crop((12, 685, 592, 830)).resize((1160, 290), Image.LANCZOS).save(out / "shots/result.png")
    # the hero's telemetry: t, pos_z, gripper, event
    import pyarrow.compute as pc
    import pyarrow.parquet as pq
    t = pq.read_table(data / "telemetry.parquet", columns=["episode", "t", "pos_z", "gripper", "gripper_event"])
    t = t.filter(pc.equal(t["episode"], HERO))
    tele = [[round(a, 4), round(b, 5), round(c, 4), e or ""] for a, b, c, e in
            zip(t["t"].to_pylist(), t["pos_z"].to_pylist(), t["gripper"].to_pylist(), t["gripper_event"].to_pylist())]
    # the opening table's rows (real rows; a sample id that isn't there is replaced by the next run of that outcome)
    rows = {r["episode"]: r for r in csv.DictReader(open(data / "fleet.csv"))}
    picked = []
    for ep in SAMPLE:
        r = rows[ep]
        task = r["task"] if len(r["task"]) <= 36 else r["task"][:35] + "…"
        picked.append({"episode": r["episode"], "lab": r["lab"], "date": r["date"], "task": task, "outcome": r["outcome"]})
    # the query as the folder has it, only laid out (and commented) for reading: the same words, checked
    sql = (data / "queries/01-release-height.sql").read_text().strip()
    laid = SQL_LAID
    plain = lambda q: " ".join(re.sub(r"--[^\n]*", "", q).split()).replace("( ", "(").replace(" )", ")")
    assert plain(laid) == plain(sql), "queries/01-release-height.sql changed: lay it out again in SQL_LAID"
    sql = html.escape(laid)
    sql = re.sub(r"(--[^\n]*)", r"<i>\1</i>", sql)
    sql = re.sub(r"\b(WITH|SELECT|FROM|JOIN LINKED|WHERE|GROUP BY|CASE|WHEN|THEN|ELSE|END|AS|MAX|COUNT|SUM)\b", r"<b>\1</b>", sql)
    page = (ROOT / "docs/demo/linkage.html").read_text()
    # one self-contained file: the frames, screenshots and fonts ride inside it (a page opened through a viewer that serves
    # only the page itself still has them)
    uri = lambda f, mime: f"data:{mime};base64," + base64.b64encode(f.read_bytes()).decode()
    frame_data = [uri(frames / f"f{i:03d}.jpg", "image/jpeg") for i in range(n_frames)]
    blob = json.dumps({"tele": tele, "rows": picked, "frames": n_frames, "sql": sql, "frameData": frame_data}).replace("</", "<\\/")
    page = page.replace("/*DATA*/null", blob)
    for f in ("Geist-Variable.ttf", "GeistMono-Variable.ttf"):
        page = page.replace(f'url("fonts/{f}")', f'url("{uri(out / "fonts" / f, "font/ttf")}")')
    for f in ("hunch.png", "result.png"):
        page = page.replace(f'src="shots/{f}"', f'src="{uri(out / "shots" / f, "image/png")}"')
    assert "fonts/" not in page and 'src="shots/' not in page
    (out / "index.html").write_text(page)
    print(out / "index.html", f"({len(tele)} readings, {n_frames} frames)")


def bake(out, fps=30):
    from playwright.sync_api import sync_playwright
    out = Path(out).resolve()
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as p:
        b = p.chromium.launch(executable_path="/usr/bin/chromium")
        page = b.new_page(viewport={"width": 1920, "height": 1080})
        page.goto((out / "index.html").as_uri() + "#bake")
        page.evaluate("document.fonts.ready")
        end = page.evaluate("STOPS[STOPS.length - 1]") + 1.5
        n = int(end * fps)
        for i in range(n):
            page.evaluate(f"renderAt({i / fps})")
            page.evaluate("new Promise(r => { const im = document.getElementById('frame'); im.complete ? r() : im.onload = r; })")
            page.screenshot(path=f"{tmp}/f{i:05d}.png")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-framerate", str(fps), "-i", f"{tmp}/f%05d.png", "-c:v", "libx264", "-preset",
                        "medium", "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out / "linkage.mp4")], check=True)
        for k in (1, 2, 3):
            page.evaluate(f"showSlide({k})")
            page.screenshot(path=str(out / f"slide-{k + 1}.png"))
        page.evaluate(f"renderAt({end - 1.5})")
        page.screenshot(path=str(out / "slide-1.png"))
        b.close()
    print(out / "linkage.mp4")


if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if not x.startswith("--")]
    build(*a)
    if "--mp4" in sys.argv:
        bake(a[2])
