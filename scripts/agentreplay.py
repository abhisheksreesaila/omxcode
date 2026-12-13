"""Build <out>/replay.html from an agentdemo.py run: the template docs/demo/replay.html with the run's events and tools inlined
(a file:// page can't fetch them) and the fonts pointed at this checkout.

  pixi run python scripts/agentreplay.py <out dir> [--mp4]

--mp4 also bakes <out>/agent-demo.mp4: the page drawn every 0.25 s in headless Chromium (its video box left empty), with
agent.mp4 laid into that box by ffmpeg, so the whole thing plays anywhere.
"""

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def build(out):
    out = Path(out).resolve()
    events = [json.loads(l) for l in (out / "events.jsonl").read_text().splitlines() if l.strip()]
    tools = json.loads((out / "tools.json").read_text()) if (out / "tools.json").exists() else {}
    page = (ROOT / "docs/demo/replay.html").read_text()
    end = duration(out / "agent.mp4") if (out / "agent.mp4").exists() else None
    page = page.replace("/*DATA*/null", json.dumps({"events": events, "tools": tools, "end": end}).replace("</", "<\\/"))
    page = page.replace("../../mojoui/hosts/static/fonts/", (ROOT / "mojoui/hosts/static/fonts").as_uri() + "/")
    (out / "replay.html").write_text(page)
    print(out / "replay.html")


def duration(mp4):
    return float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(mp4)],
                                capture_output=True, text=True, check=True).stdout)


def bake(out, step=0.25, tail=10):
    """tail: seconds of the closing card after the window's video ends (the video box is off then)."""
    from playwright.sync_api import sync_playwright
    out = Path(out).resolve()
    dur = duration(out / "agent.mp4")
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as p:
        b = p.chromium.launch(executable_path="/usr/bin/chromium")
        page = b.new_page(viewport={"width": 1920, "height": 1080})
        page.goto((out / "replay.html").as_uri() + "#bake")
        page.evaluate("document.fonts.ready")
        page.evaluate("v.removeAttribute('src'); v.removeAttribute('controls'); v.load()")
        box = page.evaluate("(() => { const r = v.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()")
        n = int((dur + tail) / step) + 1
        for i in range(n):
            page.evaluate(f"renderAt({i * step})")
            page.screenshot(path=f"{tmp}/f{i:05d}.png")
        b.close()
        x, y, w, h = box  # agent.mp4 is 16:9: fit it in the box, centred (object-fit: contain)
        fw, fh = (w, w * 9 / 16) if w * 9 / 16 <= h else (h * 16 / 9, h)
        fx, fy = x + (w - fw) / 2, y + (h - fh) / 2
        fw, fh = int(fw) // 2 * 2, int(fh) // 2 * 2
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(1 / step), "-i", f"{tmp}/f%05d.png", "-i", str(out / "agent.mp4"),
                        "-filter_complex", f"[1:v]scale={fw}:{fh}:flags=lanczos[a];[0:v]fps=30[bg];[bg][a]overlay={int(fx)}:{int(fy)}:eof_action=pass:enable='lt(t,{dur - 0.05:.2f})',format=yuv420p",
                        "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-movflags", "+faststart", str(out / "agent-demo.mp4")], check=True)
    print(out / "agent-demo.mp4")


if __name__ == "__main__":
    build(sys.argv[1])
    if "--mp4" in sys.argv:
        bake(sys.argv[1])
