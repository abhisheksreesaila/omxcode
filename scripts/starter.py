"""The robot starter: goal 47's DROID set made ready for the hosted copy (goal 62). omxplorer's Start screen offers it
when OMX_STARTER names its folder; the web host loads its tables once per process and every visitor reads them.

    pixi run python scripts/starter.py --from build/g47/full --to build/starter/robot [--clips all|story] [--width 480] [--lean]

The folder holds: fleet.csv and telemetry.parquet (copied as they are), limits.csv, paper/, ATTRIBUTION.txt, clips/ (each
re-encoded to the width the page shows: H.264, 15 fps as recorded, every frame kept, no sound) and story.json, which
tells omxplorer what the starter is: its sheet, its table cards, its documents, its links, the run it opens on, and the
story's questions in words with their SQL (from scripts/scenario.py's ROBOT_* constants, the ones goal 47's scenario
asks). Every file is made read-only. Run again, it checks what it made (sizes against manifest.json) and only makes
what is missing; --clips story keeps only the story's clips (the picked failures and the regrasped ones); --lean makes the
small set app.omxlabs.tech serves."""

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
from scenario import ROBOT_LINKS, ROBOT_Q1, ROBOT_SQL1, ROBOT_SQL3, ROBOT_PICKED  # noqa: E402

CREDIT = "Robot runs: DROID (Khazatsky et al., 2024), CC-BY-4.0"


# The pitch deck's two fleet questions (omxlabs.tech/omxplorer/deck.pdf, slide 6)
# (no WITH: the public copy refuses it, mojoui.tablejobs.public_refusal)
RELEASE_SQL = (
    "SELECT CASE WHEN h > 0.6 THEN 'above 60 cm' ELSE '60 cm or below' END AS let_go, COUNT(*) AS runs, "
    "SUM(CASE WHEN outcome = 'failure' THEN 1 ELSE 0 END) AS failures, "
    "100.0 * SUM(CASE WHEN outcome = 'failure' THEN 1 ELSE 0 END) / COUNT(*) AS failure_pct "
    "FROM (SELECT fleet.episode AS ep, fleet.outcome AS outcome, MAX(telemetry.pos_z) AS h FROM fleet "
    "JOIN telemetry ON fleet.episode = telemetry.episode WHERE telemetry.gripper_event = 'open' GROUP BY fleet.episode, fleet.outcome) AS r "
    "GROUP BY CASE WHEN h > 0.6 THEN 'above 60 cm' ELSE '60 cm or below' END ORDER BY let_go"
)
_LAST = "(SELECT MAX(date) FROM fleet WHERE lab = 'TRI' AND outcome = 'failure')"
TRI_SQL = (
    f"SELECT CASE WHEN date <= {_LAST} THEN 'up to last failure' ELSE 'after it' END AS period, MIN(date) AS first_run, MAX(date) AS last_run, "
    "COUNT(*) AS runs, SUM(CASE WHEN outcome = 'failure' THEN 1 ELSE 0 END) AS failures FROM fleet WHERE lab = 'TRI' "
    f"GROUP BY CASE WHEN date <= {_LAST} THEN 'up to last failure' ELSE 'after it' END ORDER BY first_run"
)


def findings(folder):
    """The story's numbers, asked of the folder's own tables with the SQL the app runs (so the words and the answer
    cards can't disagree): the two release-height rows, the two TRI rows, and (runs, runs with a video)."""
    import duckdb
    c = duckdb.connect()
    c.execute(f"CREATE VIEW fleet AS SELECT * FROM '{folder}/fleet.csv'")
    c.execute(f"CREATE VIEW telemetry AS SELECT * FROM '{folder}/telemetry.parquet'")
    low, high = c.execute(RELEASE_SQL).fetchall()
    before, after = c.execute(TRI_SQL).fetchall()
    assert float(high[3]) <= float(low[3]) and after[4] == 0, f"the story's words no longer fit the data: {low} {high} {before} {after}"
    return low, high, before, after, c.execute("SELECT COUNT(*), SUM(CASE WHEN clip <> '' THEN 1 ELSE 0 END) FROM fleet").fetchone()


def story(folder):
    """The pitch deck as a walkthrough: a welcome, then four chapters (the rail's), the light on one thing at a time. The
    failed run brings in the three imports one by one and how they connect (slides 2 to 4), the release is slide 5, every
    run slide 6, agent-native slides 7 and 8. Then a short look around for who explores on their own."""
    low, high, before, after, (runs, filmed) = findings(folder)
    stopped = f"{before[2]:%B} {before[2].day}, {before[2].year}"
    both = {"questions": ["sensor_log"], "links": ["sensor_log.seconds ~ episode.t +0"]}
    return {
        "title": "How do we learn from a failed robot run?",
        "start": "Start the robot story",
        "lead": f"{runs:,} robot runs from DROID with their gripper events, {filmed:,} of them with video beside their 15 Hz sensor log",
        "credit": CREDIT,
        "license": "CC-BY-4.0",
        "source": "https://droid-dataset.github.io",
        "public_note": f"{{rows}} runs, {filmed:,} with video · shared CPU",
        "download_url": "https://github.com/abhisheksreesaila/omxcode/releases/tag/linux-app",
        "download_label": "Download for Linux",
        "link_url": "https://omxlabs.tech/omxplorer/deck.html#/agent",
        "link_label": "Watch Claude repeat the test",
        "sheet": "fleet.csv",
        "tables": ["telemetry.parquet"],
        "documents": "paper",
        "links": list(ROBOT_LINKS),
        "hero": "F00118",
        "welcome": {
            "headline": "How do we learn from a failed robot run?",
            "body": "A robot was asked to put a shirt in a box. The shirt caught on the rim. "
            f"We have the video, the robot's sensor log, and the records of {runs - 1:,} other runs. "
            "Let's find out what happened, then check whether it happens to other robots. It takes about two minutes.",
            "cta": "Start the walkthrough",
            "skip": "Explore on my own",
        },
        "steps": [
            {
                "label": "The failed run",
                "headline": "First import: the list of runs",
                "body": f"Each row is one time a robot tried a task: which lab, which day, what it was asked to do, and whether it worked. "
                f"There are {runs:,}. The highlighted row, F00118, is the one that failed on us.",
                "cta": "Next: the video",
                "seek": 0.0,
                "focus": ["table"],
                **both,
            },
            {
                "label": "The failed run",
                "headline": "Second import: the camera",
                "body": "This is the video of run F00118. Watch the shirt catch on the rim of the box. "
                "Did it slip? Did the gripper open too soon? Was the hand too high? The video alone can't say.",
                "cta": "Next: the sensor log",
                "seek": 9.0,
                "play": True,
                "focus": ["episode"],
                **both,
            },
            {
                "label": "The failed run",
                "headline": "Third import: the sensor log",
                "body": "Fifteen times a second the robot wrote down how closed its gripper was, how high its hand was, and how fast it moved. "
                "The highlighted row moves as the video plays.",
                "cta": "How do they connect?",
                "seek": 9.0,
                "play": True,
                "focus": ["sensor_log"],
                **both,
            },
            {
                "label": "The failed run",
                "headline": "Three files, now connected",
                "body": "The run ID says which video and which sensor readings belong to a row. Time says which reading belongs to which video frame. "
                "Pick a run and you get all three, lined up.",
                "cta": "Find the moment it let go",
                "focus": ["table", "episode", "sensor_log"],
                "wires": ["table>episode:run ID", "episode>sensor_log:time"],
                **both,
            },
            {
                "label": "The release",
                "headline": "At 13.53 s the gripper opens, with the hand at 62 cm",
                "body": "The log marks the moment: open. The video stopped on the same frame. Try it: drag the slider, or click another row, and the other one follows.",
                "cta": "So, was it too high?",
                "seek": 13.535,
                "focus": ["episode", "sensor_log"],
                "wires": ["episode>sensor_log:time"],
                **both,
            },
            {
                "label": "Every run",
                "headline": "Higher releases didn't fail more often",
                "body": f"Maybe robots that let go higher up fail more. One query over the {low[1] + high[1]:,} runs with a recorded opening says no. "
                "In separate tools this takes a video viewer, two exports and a Python script.",
                "cta": "But something else turned up",
                "questions": ["release_height", "tri_failures"],
                "sql": True,
                "figures": [
                    {"title": f"{low[3]:.1f}%", "label": f"failed when the hand opened at or below 60 cm: {low[2]:,} of {low[1]:,} runs", "bar": round(float(low[3]) * 5)},
                    {"title": f"{high[3]:.1f}%", "label": f"failed when it opened above 60 cm: {high[2]:,} of {high[1]:,} runs", "bar": round(float(high[3]) * 5)},
                ],
                "focus": ["release_height"],
            },
            {
                "label": "Every run",
                "headline": "One lab's failures stop on a single day",
                "body": f"The lab is TRI. After {stopped}, its recorded failures stop. Did the robots get better, or did different runs make it into the dataset? "
                "Worth knowing before you train on it.",
                "cta": "Can an agent do this?",
                "questions": ["release_height", "tri_failures"],
                "sql": True,
                "figures": [
                    {"title": f"{before[4]:,} to {after[4]:,}", "label": f"TRI's recorded failures: {before[3]:,} runs through {stopped}, then {after[3]:,} runs after it"},
                ],
                "focus": ["tri_failures"],
            },
            {
                "label": "Agent-native",
                "headline": "What does it truly mean to be agent native?",
                "body": "Everything you just did, an agent can do with the same controls. Most apps give agents a separate command line. Add a button to the app "
                "and the command line falls behind. Here, the moment a control exists, an agent can call it as a tool.",
                "cta": "Explore on my own",
                "seek": 13.535,
                "figures": [
                    {"title": "seek", "label": "You drag the slider. The agent calls seek."},
                    {"title": "run-query", "label": "You run a query. The agent calls run-query."},
                    {"title": "link", "label": "You link two tables. The agent calls link."},
                ],
                "focus": ["episode", "sensor_log"],
                **both,
            },
        ],
        "look": [
            {
                "headline": "Pick any run",
                "body": f"These are the {runs:,} runs. A ▶ beside a row means it has a video ({filmed:,} do). Click one and its video and sensor log open with it, lined up by time.",
                "cta": "Next",
                "focus": ["table", "episode", "sensor_log"],
            },
            {
                "headline": "Ask a question",
                "body": "Five questions are ready. Press Run and the answer arrives as a new table under your cards. To write your own in SQL, open Insert and choose Query.",
                "cta": "Next",
                "focus": ["questions"],
            },
            {
                "headline": "Come back any time",
                "body": "This button starts the walkthrough again. You can't break anything here: this copy is yours and goes away when you close the page.",
                "cta": "Got it",
                "focus": ["walkthrough"],
            },
        ],
        "questions": [
            {"name": "release_height", "question": "Do robots that let go above 60 cm fail more often?", "sql": RELEASE_SQL},
            {"name": "tri_failures", "question": "When did TRI's recorded failures stop?", "sql": TRI_SQL},
            {"name": "picked", "question": "The failed run and two more from the same bench, to export together", "sql": ROBOT_SQL3},
            {"name": "regrasped", "question": ROBOT_Q1[0].upper() + ROBOT_Q1[1:], "sql": ROBOT_SQL1},
            {
                "name": "sensor_log",
                "question": "F00118's 244 sensor readings in order, with the gripper and the hand's height",
                "sql": "SELECT t AS seconds, gripper, gripper_event AS event, pos_z AS hand_height, speed FROM telemetry WHERE episode = 'F00118' ORDER BY t",
                "follows": True,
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


def lean(src, dst, shipped):
    """The hosted copy's tables: every run and every gripper event, so the story's two queries answer exactly as they do on
    the full set, but the 15 Hz logs of only the runs whose clips ship (`shipped`). (The 5,000-run sample before it was
    weighted towards failures, so it answered the release-height question the other way round from the full set.) A run
    whose clip doesn't ship names none."""
    import pyarrow.compute as pc
    import pyarrow.parquet as pq
    with open(src / "fleet.csv", newline="") as f:
        reader = csv.DictReader(f)
        fields, rows = reader.fieldnames, list(reader)
    logged = [r["episode"] for r in rows if r["clip"] in shipped]
    for r in rows:
        if r["clip"] not in shipped:
            r["clip"], r["video"] = "", "0"
    for d in ("fleet.csv", "telemetry.parquet"):
        if (dst / d).exists():
            (dst / d).chmod(0o644)
    with open(dst / "fleet.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)
    tel = pq.read_table(src / "telemetry.parquet")
    import pyarrow as pa
    keep = pc.or_(pc.not_equal(pc.fill_null(tel["gripper_event"], ""), ""), pc.is_in(tel["episode"], value_set=pa.array(logged, pa.string())))
    pq.write_table(tel.filter(keep), dst / "telemetry.parquet", compression="zstd")
    for d in ("fleet.csv", "telemetry.parquet"):
        (dst / d).chmod(0o444)


def write_story(folder):
    f = folder / "story.json"
    if f.exists():
        f.chmod(0o644)
    f.write_text(json.dumps(story(folder), indent=1) + "\n")
    f.chmod(0o444)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="src", default="")
    ap.add_argument("--to", dest="dst", default="")
    ap.add_argument("--clips", choices=["all", "story"], default="all")
    ap.add_argument("--width", type=int, default=480)
    ap.add_argument("--lean", action="store_true", help="the hosted copy's small set: every run and gripper event, the story's clips and only their 15 Hz logs")
    ap.add_argument("--story-only", dest="story_only", default="", help="refresh only story.json in an existing starter folder, from its tables")
    a = ap.parse_args()
    if a.story_only:
        write_story(Path(a.story_only))
        print(f"story.json refreshed in {a.story_only}")
        return
    assert a.src and a.dst, "--from and --to are required"
    src, dst = Path(a.src).resolve(), Path(a.dst)
    t0 = time.time()
    for d in (dst, dst / "clips", dst / "paper"):
        d.mkdir(parents=True, exist_ok=True)
        d.chmod(0o755)
    made = [f for f in ("limits.csv", "ATTRIBUTION.txt") if copy(src / f, dst / f)]
    if not a.lean:
        made += [f for f in ("fleet.csv", "telemetry.parquet") if copy(src / f, dst / f)]
    made += [f"paper/{p.name}" for p in sorted((src / "paper").glob("*.pdf")) if copy(p, dst / "paper" / p.name)]
    rows = list(csv.DictReader(open(src / "fleet.csv")))
    wanted = sorted({r["clip"] for r in rows if r["clip"]})
    if a.lean or a.clips == "story":
        truth = json.loads((src / "truth.json").read_text())
        keep = set(ROBOT_PICKED) | set(truth.get("regrasped_failures", [])[:200]) | {truth["hero"]}
        wanted = [c for c in wanted if Path(c).stem in keep]
    todo = [c for c in wanted if not (dst / c).exists() and (src / c).exists()]
    problems = []
    with ThreadPoolExecutor(max(2, (os.cpu_count() or 4) // 2)) as ex:
        problems = [p for p in ex.map(lambda c: encode(src / c, dst / c, a.width), todo) if p]
    have = sorted(str(p.relative_to(dst)) for p in (dst / "clips").glob("*.mp4"))
    if a.lean:
        lean(src, dst, set(have))
        made += ["fleet.csv", "telemetry.parquet"]
    write_story(dst)
    manifest = {"from": str(src), "clips": "story" if a.lean else a.clips, "width": a.width, "files": {}}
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
