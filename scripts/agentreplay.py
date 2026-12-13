"""Build <out>/replay.html from an agentdemo.py run: the template docs/demo/replay.html with the run's events, tools, prompt
and mode inlined (a file:// page can't fetch them) and the fonts embedded. For a guided run it adds an
editorial chart (marked as ours, not Claude's): one lab's recorded runs and failures by month, computed from fleet.csv.

  pixi run python scripts/agentreplay.py <out dir> [--mp4]

--mp4 also bakes <out>/agent-demo.mp4: the page drawn every 0.25 s in headless Chromium (its video box left empty), with
agent.mp4 laid into that box by ffmpeg, so the whole thing plays anywhere: the opening card, the run in real time, a
separate check of the figures when available, the chart (guided) and the closing card.
"""

import base64
import collections
import csv
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def lab_months(rows, lab):
    """A lab's runs and recorded failures by month, its last recorded failure, and the runs up to and after that date."""
    mine = [r for r in rows if r["lab"] == lab]
    by = collections.defaultdict(lambda: [0, 0])
    for r in mine:
        m = by[r["date"][:7]]
        m[0] += 1
        m[1] += r["outcome"] == "failure"
    last = max(r["date"] for r in mine if r["outcome"] == "failure")
    part = lambda keep: {"runs": sum(map(keep, mine)), "failures": sum(keep(r) and r["outcome"] == "failure" for r in mine)}
    return {"lab": lab, "last": last, "upto": part(lambda r: r["date"] <= last), "after": part(lambda r: r["date"] > last),
            "months": [{"label": f"{MONTHS[int(k[5:7]) - 1]} {k[:4]}", "runs": n, "failures": f} for k, (n, f) in sorted(by.items())]}


def review_note(rows, data_dir, events, guided):
    """Recount the headline result after the run. Only show a note if Claude ran the relevant comparison."""
    results = [e["body"] for e in events if e["kind"] == "result"]
    if guided and any("above 0.6 m" in r and "0.6 m or below" in r for r in results):
        import duckdb
        with duckdb.connect() as db:
            opened = {r[0] for r in db.execute(
                "SELECT DISTINCT episode FROM read_parquet(?) WHERE gripper_event = 'open'",
                [str(data_dir / "telemetry.parquet")]).fetchall()}
        missing = [r for r in rows if r["episode"] not in opened]
        failed = sum(r["outcome"] == "failure" for r in missing)
        return {"title": "What the height comparison leaves out",
                "headline": f"{len(missing):,} runs had no recorded gripper opening.",
                "detail": f"That includes {failed:,} failures. The two height groups had similar failure rates among the "
                          f"{len(rows) - len(missing):,} runs with an opening. This comparison cannot establish cause."}
    if not guided and any("A short or barely moved" in r for r in results) and any(
            e["kind"] == "call" and "E nothing flagged" in e["body"] for e in events):
        early = [r for r in rows if float(r["duration_s"]) < 5 or float(r["peak_speed"]) < 0.1]
        failed = sum(r["outcome"] == "failure" for r in early)
        remaining = [r for r in rows if r["outcome"] == "failure" and float(r["duration_s"]) >= 5
                     and float(r["peak_speed"]) >= 0.1 and int(r["grasps"]) > 0
                     and int(r["missed_grasp"]) == 0 and int(r["slipped"]) == 0]
        clips = sum(bool(r["clip"]) and (data_dir / r["clip"]).is_file() for r in remaining)
        return {"title": "Which runs deserve a closer look?",
                "headline": f"{failed:,} of {len(early):,} short or slow runs failed.",
                "detail": f"Claude flagged runs under 5 seconds or with peak joint speed below 0.1 rad/s. "
                          f"Of the {len(remaining):,} failures outside all four groups, {clips:,} have video to review."}


def build(out):
    out = Path(out).resolve()
    events = [json.loads(l) for l in (out / "events.jsonl").read_text().splitlines() if l.strip()]
    tools = json.loads((out / "tools.json").read_text()) if (out / "tools.json").exists() else {}
    run = json.loads((out / "run.json").read_text())
    with open(Path(run["data"]) / "fleet.csv", newline="") as f:
        rows = list(csv.DictReader(f))
    data = {"events": events, "tools": tools, "run": run, "runs": len(rows), "prompt": (out / "prompt.txt").read_text().strip(),
            "end": duration(out / "agent.mp4") if (out / "agent.mp4").exists() else None,
            "chart": lab_months(rows, "TRI") if run["mode"] == "guided" else None}
    data["review"] = review_note(rows, Path(run["data"]), events, run["mode"] == "guided")
    page = (ROOT / "docs/demo/replay.html").read_text()
    home = str(Path.home())  # the page and video may be shared: show the home folder as ~ (prompt.txt stays exact)
    text = json.dumps(data)
    if home in text:
        data["home_hidden"] = True
        text = json.dumps(data).replace(home, "~")
    page = page.replace("/*DATA*/null", text.replace("</", "<\\/"))
    for name in ("Geist-Variable.ttf", "GeistMono-Variable.ttf"):
        font = (ROOT / "mojoui/hosts/static/fonts" / name).read_bytes()
        page = page.replace("../../mojoui/hosts/static/fonts/" + name, "data:font/ttf;base64," + base64.b64encode(font).decode())
    (out / "replay.html").write_text(page)
    print(out / "replay.html")


def duration(mp4):
    return float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(mp4)],
                                capture_output=True, text=True, check=True).stdout)


def bake(out, step=0.25):
    from playwright.sync_api import sync_playwright
    out = Path(out).resolve()
    dur = duration(out / "agent.mp4")
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as p:
        b = p.chromium.launch(executable_path="/usr/bin/chromium")
        page = b.new_page(viewport={"width": 1920, "height": 1080})
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto((out / "replay.html").as_uri() + "#bake")
        page.evaluate("document.fonts.ready")
        page.evaluate("v.removeAttribute('src'); v.removeAttribute('controls'); v.load()")
        page.evaluate("render(0)")
        box = page.evaluate("(() => { const r = v.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()")
        t = page.evaluate("window.timing")
        intro, tail = t["intro"], t["review"] + t["chart"] + t["sum"]
        for i in range(int((intro + dur + tail) / step) + 1):
            page.evaluate(f"render({i * step - intro})")
            page.screenshot(path=f"{tmp}/f{i:05d}.png")
        clipped = page.evaluate("window.clipped || ''")
        b.close()
        if errors:
            raise SystemExit("the replay page failed: " + "; ".join(errors))
        if clipped:
            raise SystemExit(f"the closing card's {clipped} doesn't fit")
        x, y, w, h = box  # agent.mp4 is 16:9: fit it in the box, centred (object-fit: contain)
        fw, fh = (w, w * 9 / 16) if w * 9 / 16 <= h else (h * 16 / 9, h)
        fx, fy = x + (w - fw) / 2, y + (h - fh) / 2
        fw, fh = int(fw) // 2 * 2, int(fh) // 2 * 2
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(1 / step), "-i", f"{tmp}/f%05d.png", "-i", str(out / "agent.mp4"),
                        "-filter_complex", f"[1:v]scale={fw}:{fh}:flags=lanczos,setpts=PTS-STARTPTS+{intro}/TB[a];[0:v]fps=30[bg];"
                        f"[bg][a]overlay={int(fx)}:{int(fy)}:eof_action=pass:enable='between(t,{intro},{intro + dur - 0.05:.2f})',format=yuv420p",
                        "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-movflags", "+faststart", str(out / "agent-demo.mp4")], check=True)
    print(out / "agent-demo.mp4")


if __name__ == "__main__":
    build(sys.argv[1])
    if "--mp4" in sys.argv:
        bake(sys.argv[1])
