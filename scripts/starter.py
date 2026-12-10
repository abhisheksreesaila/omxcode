"""The robot starter: goal 47's DROID set made ready for the hosted copy (goal 62). omxplorer's Start screen offers it
when OMX_STARTER names its folder; the web host loads its tables once per process and every visitor reads them.

    pixi run python scripts/starter.py --from build/g47/full --to build/starter/robot [--clips all|story] [--width 480]

The folder holds: fleet.csv and telemetry.parquet (copied as they are), limits.csv, paper/, ATTRIBUTION.txt, clips/ (each
re-encoded to the width the page shows: H.264, 15 fps as recorded, every frame kept, no sound) and story.json, which
tells omxplorer what the starter is: its sheet, its table cards, its documents, its links, the run it opens on, and the
story's questions in words with their SQL (from scripts/scenario.py's ROBOT_* constants, the ones goal 47's scenario
asks). Every file is made read-only. Run again, it checks what it made (sizes against manifest.json) and only makes
what is missing; --clips story keeps only the story's clips (the picked failures and the regrasped ones), for a small
volume."""

import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from scenario import ROBOT_LINKS, ROBOT_Q1, ROBOT_SQL1, ROBOT_Q2, ROBOT_SQL2, ROBOT_SQL3, ROBOT_PICKED  # noqa: E402

CREDIT = "Robot runs: DROID (Khazatsky et al., 2024), CC-BY-4.0"


def story(fleet_rows):
    return {
        "title": "Why did the robot drop it?",
        "start": "Start the robot story",
        "lead": f"{fleet_rows:,} robot runs from DROID, with their telemetry and video linked",
        "credit": CREDIT,
        "license": "CC-BY-4.0",
        "source": "https://droid-dataset.github.io",
        "public_note": "CPU sample · {rows} runs",
        "download_url": "https://omxlabs.tech/#download",
        "download_label": "Download GPU app (all 63,344 runs)",
        "sheet": "fleet.csv",
        "tables": ["telemetry.parquet"],
        "documents": "paper",
        "links": list(ROBOT_LINKS),
        "hero": "F00118",
        "steps": [
            {
                "label": "Inspect failed run",
                "headline": "Run F00118 failed — video & 15 Hz sensors linked",
                "body": "F00118 tried to place a peach shirt and two yellow towels into a brown box and dropped it. Its camera clip and 244 sensor rows share one cursor — click any row or freeze at the drop.",
                "cta": "Freeze at the drop (12.73 s)",
                "question": "episode_telemetry",
                "seek": -1.0,
                "links": ["episode_telemetry.t ~ episode.t +0"],
                "focus": ["episode", "episode_telemetry"],
            },
            {
                "label": "The drop (12.73 s)",
                "headline": "Row 192 at 12.73 s: gripper opens high above the box",
                "body": "At t = 12.73 s (row 192), gripper begins opening from 0.974 -> 0.965 -> 0.912 -> 0.070 while pos_z = 0.629 m stays high above the box rim. Click any row to jump the video — now let's check the whole fleet.",
                "cta": f"Widen to {fleet_rows:,}-run fleet",
                "question": "episode_telemetry",
                "seek": 12.735,
                "links": ["episode_telemetry.t ~ episode.t +0"],
                "focus": ["episode", "episode_telemetry"],
            },
            {
                "label": "Widen to fleet",
                "headline": f"Is F00118 a fluke — or across {fleet_rows:,} runs?",
                "body": f"F00118 is one row inside {fleet_rows:,} real DROID runs with linked 15 Hz sensor logs. Instead of exporting to a Python notebook, let's run live SQL across the whole fleet right here.",
                "cta": "Run fleet SQL",
                "question": "",
                "seek": -1.0,
                "links": [],
                "focus": ["fleet"],
            },
            {
                "label": "Fleet conclusion",
                "headline": "Grip loss across the fleet",
                "body": "Computed live from the loaded fleet table.",
                "cta": "Explore freely",
                "question": "grip_failures",
                "seek": -1.0,
                "links": ["grip_failures.clip = episode.file"],
                "focus": ["grip_failures"],
            },
        ],
        "conclusion": {
            "sql": "SELECT SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed_runs, SUM(CASE WHEN success = 0 AND (missed_grasp > 0 OR regrasps > 0 OR slipped > 0) THEN 1 ELSE 0 END) AS grip_loss_runs, SUM(CASE WHEN peak_speed > 2.175 THEN 1 ELSE 0 END) AS over_speed_limit, MAX(peak_speed) AS max_peak_speed FROM fleet",
            "headline": "Grip loss shows up in {c1} of {c0} failed runs ({pct}%)",
            "kpi1_label": "failed runs with missed grasp, regrasp, or slip",
            "kpi2_title": "{c2} violations (max {c3} rad/s)",
            "kpi2_label": "runs over Franka's 2.175 rad/s joint speed limit",
            "kpi3_public": "CPU sample loaded (63,344 runs on desktop)",
            "kpi3_native": "loaded dataset queried live",
            "body": "Live SQL over {rows} loaded runs: {c1} of {c0} failures ({pct}%) record grip loss (including {hero}), while {c2} runs exceed the 2.175 rad/s speed limit.",
        },
        "questions": [
            {"name": "regrasped", "question": ROBOT_Q1, "sql": ROBOT_SQL1},
            {"name": "fastest", "question": ROBOT_Q2, "sql": ROBOT_SQL2},
            {"name": "picked", "question": "the featured drop and the two failures beside it on its bench (Export pack them)", "sql": ROBOT_SQL3},
            {
                "name": "episode_telemetry",
                "question": "F00118's 244 sensor rows ordered by time with gripper & wrist height",
                "sql": "SELECT t, gripper, gripper_event, pos_z, speed FROM telemetry WHERE episode = 'F00118' ORDER BY t",
            },
            {
                "name": "grip_failures",
                "question": "failed runs with a missed grasp, regrasp, or slip across the loaded fleet",
                "sql": "SELECT episode, lab, task, grasps, missed_grasp, regrasps, slipped, peak_speed, clip FROM fleet WHERE success = 0 AND (missed_grasp > 0 OR regrasps > 0 OR slipped > 0) ORDER BY episode",
            },
        ],
    }


def encode(src, dst, width):
    tmp = dst.with_suffix(".part.mp4")
    r = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-vf", f"scale={width}:-2", "-c:v", "libx264", "-preset", "veryfast",
                        "-crf", "30", "-an", "-threads", "1", "-movflags", "+faststart", str(tmp)], capture_output=True, text=True)
    if r.returncode:
        tmp.unlink(missing_ok=True)
        return f"{src.name}: {r.stderr.strip()[-200:]}"
    tmp.rename(dst)
    dst.chmod(0o444)
    return ""


def copy(src, dst):
    if dst.exists() and dst.stat().st_size == src.stat().st_size:
        return False
    if dst.exists():
        dst.chmod(0o644)
    shutil.copyfile(src, dst)
    dst.chmod(0o444)
    return True


def sample(src, dst, runs):
    """The hosted copy's small set (owner, 2026-12-04: a few thousand runs show the idea; a shared CPU lags on 63,344): every
    run the story names (the featured drop and its bench, the regrasped failures with clips, the runs near the speed limit),
    then a fixed sample (seed 47) of the rest, the same share from each lab; telemetry keeps only those runs' rows. Returns
    True when it wrote the files (once: a second run with the same --runs finds them)."""
    import random
    import pyarrow.compute as pc
    import pyarrow.parquet as pq
    mark = dst / ".runs"
    if mark.exists() and mark.read_text() == str(runs) and (dst / "fleet.csv").exists() and (dst / "telemetry.parquet").exists():
        return False
    with open(src / "fleet.csv", newline="") as f:
        reader = csv.DictReader(f)
        fields, rows = reader.fieldnames, list(reader)
    truth = json.loads((src / "truth.json").read_text())
    tel = pq.read_table(src / "telemetry.parquet")
    fast = set(pc.unique(pc.filter(tel["episode"], pc.greater(tel["speed"], 1.5225))).to_pylist())
    must = set(ROBOT_PICKED) | {truth["hero"]} | set(truth.get("regrasped_failures", [])[:200]) | fast
    keep = {r["episode"] for r in rows if r["episode"] in must}
    rest = [r for r in rows if r["episode"] not in keep]
    random.Random(47).shuffle(rest)
    want = max(0, runs - len(keep))
    by_lab = {}
    for r in rest:
        by_lab.setdefault(r["lab"], []).append(r)
    for lab, rs in by_lab.items():  # each lab keeps its share of the rest, so the pivot by lab reads like the full set
        keep |= {r["episode"] for r in rs[: round(want * len(rs) / max(1, len(rest)))]}
    for r in rest:  # rounding leaves a few short (or over): top up to exactly runs from the same shuffled order
        if len(keep) >= runs:
            break
        keep.add(r["episode"])
    for d in ("fleet.csv", "telemetry.parquet"):
        if (dst / d).exists():
            (dst / d).chmod(0o644)
    with open(dst / "fleet.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(r for r in rows if r["episode"] in keep)
    pq.write_table(tel.filter(pc.is_in(tel["episode"], value_set=pa_array(sorted(keep)))), dst / "telemetry.parquet", compression="zstd")
    for d in ("fleet.csv", "telemetry.parquet"):
        (dst / d).chmod(0o444)
    mark.write_text(str(runs))
    return True


def pa_array(values):
    import pyarrow as pa
    return pa.array(values, pa.string())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="src", default="")
    ap.add_argument("--to", dest="dst", default="")
    ap.add_argument("--clips", choices=["all", "story"], default="all")
    ap.add_argument("--width", type=int, default=480)
    ap.add_argument("--runs", type=int, default=0, help="keep this many runs (0: all): the story's runs, then a fixed sample across labs")
    ap.add_argument("--story-only", dest="story_only", default="", help="refresh only story.json in an existing starter dir from its fleet.csv")
    ap.add_argument("--story-rows", dest="story_rows", type=int, default=0, help="with --story-out, write story.json for this many runs")
    ap.add_argument("--story-out", dest="story_out", default="", help="write standalone story.json to this file")
    a = ap.parse_args()
    if a.story_only:
        d = Path(a.story_only)
        n = sum(1 for _ in csv.DictReader(open(d / "fleet.csv")))
        sf = d / "story.json"
        if sf.exists():
            sf.chmod(0o644)
        sf.write_text(json.dumps(story(n), indent=1) + "\n")
        sf.chmod(0o444)
        print(f"story.json refreshed in {d} ({n:,} runs)")
        return
    if a.story_out:
        assert a.story_rows > 0, "--story-out requires --story-rows"
        Path(a.story_out).write_text(json.dumps(story(a.story_rows), indent=1) + "\n")
        print(f"story.json written to {a.story_out} ({a.story_rows:,} runs)")
        return
    assert a.src and a.dst, "--from and --to are required"
    src, dst = Path(a.src).resolve(), Path(a.dst)
    t0 = time.time()
    for d in (dst, dst / "clips", dst / "paper"):
        d.mkdir(parents=True, exist_ok=True)
        d.chmod(0o755)
    made = [f for f in ("limits.csv", "ATTRIBUTION.txt") if copy(src / f, dst / f)]
    if a.runs:
        made += ["fleet.csv", "telemetry.parquet"] if sample(src, dst, a.runs) else []
    else:
        made += [f for f in ("fleet.csv", "telemetry.parquet") if copy(src / f, dst / f)]
    made += [f"paper/{p.name}" for p in sorted((src / "paper").glob("*.pdf")) if copy(p, dst / "paper" / p.name)]
    rows = list(csv.DictReader(open(dst / "fleet.csv")))
    wanted = sorted({r["clip"] for r in rows if r["clip"]})
    if a.clips == "story":
        truth = json.loads((src / "truth.json").read_text())
        keep = set(ROBOT_PICKED) | set(truth.get("regrasped_failures", [])[:200]) | {truth["hero"]}
        wanted = [c for c in wanted if Path(c).stem in keep]
    todo = [c for c in wanted if not (dst / c).exists() and (src / c).exists()]
    problems = []
    with ThreadPoolExecutor(max(2, (os.cpu_count() or 4) // 2)) as ex:
        problems = [p for p in ex.map(lambda c: encode(src / c, dst / c, a.width), todo) if p]
    have = sorted(str(p.relative_to(dst)) for p in (dst / "clips").glob("*.mp4"))
    (dst / "story.json").chmod(0o644) if (dst / "story.json").exists() else None
    (dst / "story.json").write_text(json.dumps(story(len(rows)), indent=1) + "\n")
    (dst / "story.json").chmod(0o444)
    manifest = {"from": str(src), "clips": a.clips, "width": a.width, "files": {}}
    for p in sorted(dst.rglob("*")):
        if p.is_file() and p.name != "manifest.json" and not p.name.startswith("."):
            manifest["files"][str(p.relative_to(dst))] = p.stat().st_size
    m = dst / "manifest.json"
    if m.exists():
        m.chmod(0o644)
    m.write_text(json.dumps(manifest, indent=1) + "\n")
    m.chmod(0o444)
    size = sum(manifest["files"].values())
    print(f"starter: {dst} · {len(rows):,} runs · {len(have)} clips ({len(todo)} encoded now, {len(problems)} failed) · "
          f"{size / 2**30:.2f} GB · {time.time() - t0:.0f} s" + (f" · copied {made}" if made else ""))
    for p in problems[:10]:
        print("  clip failed:", p)
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
