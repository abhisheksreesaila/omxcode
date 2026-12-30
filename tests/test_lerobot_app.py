"""A LeRobot dataset in the real Linux app (robotics round 2, L1): `omxplorer DATASET` opens its episodes; a picked row plays its part of the
packed video from 0, with its gripper in step; a question's answer plays and hands its episodes to lerobot-edit-dataset; Label and
learn marks the rest. Over the agent link, on the private headless display, CPU only.

  pixi run python tests/test_lerobot_app.py watch DATASET [binary] [shots]     DATASET: with videos here (droid720)
  pixi run python tests/test_lerobot_app.py demo DATASET [binary] [shots]      DATASET: DROID 1.0.1's tables (95,658 episodes, no video here)
"""
import json
import os
import re
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""  # (a state check: no GPU)
import covers  # noqa: E402,F401
import polars as pl  # noqa: E402
from test_omx_card_pivot import said, shot, start, texts_on_screen  # noqa: E402
from test_robotics_app import clipboard, tab  # noqa: E402


def listing(folder):
    return sorted((str(p), p.stat().st_size, p.stat().st_mtime_ns) for p in folder.rglob("*"))


def open_app(binary, data, tmp):
    run = tmp / "app.sh"
    run.write_text(f'#!/bin/sh\nexec "{binary}" "{data}"\n')
    run.chmod(0o755)
    return start(run, tmp / "app", {"OMX_CONFIG": str(tmp / "config"), "XDG_DATA_HOME": str(tmp / "data"), "XDG_CACHE_HOME": str(tmp / "cache"), "OMX_DOCUMENTS": str(tmp / "docs")})


def logged(app, pattern, timeout=30.0, after=0):
    """The log's first line matching `pattern` past byte `after`."""
    t0 = time.time()
    while True:
        text = Path(app.log.name).read_text()[after:]
        m = re.search(pattern, text)
        if m:
            return m
        assert time.time() - t0 < timeout, f"never logged {pattern!r}:\n{text[-2500:]}"
        time.sleep(0.05)


def here(app):
    return len(Path(app.log.name).read_text())


def pick(app, tag, row):
    """Picks a row and waits for its episode: (episode, clip or "no video", ms, gripper frames, channels)."""
    at = here(app)
    app.call(tag, gesture="set", value=row)
    m = logged(app, r"WATCH: episode (\d+) (\S+(?: video)?) in ([\d.,]+) ms; gripper (\d+) frames, (\d+) channels", after=at)
    return int(m[1]), m[2], float(m[3].replace(",", "")), int(m[4]), int(m[5])


def opened(app, rows):
    m = logged(app, r"FLEET: first rows \((\d+)\) ([\d,]+) ms")
    assert int(m[1]) == rows, m[0]
    logged(app, r"FLEET: ready · " + str(rows))
    said(app, f"{rows:,} rows")
    print(f"open: ok ({rows:,} episodes; first rows {m[2]} ms after it was asked for)", flush=True)


def ask(app, name):
    """The story's question of that name, from its panel."""
    at = here(app)
    questions = json.loads(next((app.tmp / "cache/omxplorer/lerobot").glob("*/story.json")).read_text())["questions"]
    app.call(f"run-question-{[q['name'] for q in questions].index(name) + 1}")
    logged(app, rf"QUERY: {name} (\d+) rows", after=at)
    time.sleep(0.5)
    tab(app, name)
    app.until("table-" + name.replace("_", "-"))
    return at


def watch(app, data, tmp, shots):
    clips = tmp / "cache/omxplorer/clips"
    table = pl.read_parquet(next((tmp / "cache/omxplorer/lerobot").glob("*/episodes.parquet")))
    opened(app, table.height)
    app.until("not-read")
    app.call("not-read", pause=0.8)
    shot(app, shots / "1-not-read.png")
    assert any("not read to list the episodes" in t for t in texts_on_screen(app))
    app.call("close-dialog", pause=0.4)

    ep, clip, ms, frames, channels = pick(app, "grid", 18)
    row = table.row(17, named=True)
    assert ep == row["episode"] == 17 and (clips / clip).exists() and frames == row["length"] and channels == 2, (ep, clip, frames, channels)
    said(app, "plays episode 17")
    time.sleep(1.5)
    shot(app, shots / "2-watch.png")
    length = round(row["seconds"])
    assert any(re.search(rf"0:{length - 1:02d}|0:{length:02d}", t) for t in texts_on_screen(app)), (length, texts_on_screen(app))
    again = pick(app, "grid", 19)
    back = pick(app, "grid", 18)
    assert again[1] != clip and back[1] == clip and back[2] < 100, (again, back)
    print(f"watch: ok (episode 17: clip and gripper in {ms:.0f} ms, episode 18 in {again[2]:.0f} ms, 17 again {back[2]:.0f} ms)", flush=True)

    for row in range(20, 26):  # (rows passed by quickly: the last one plays, nothing is left behind)
        app.call("grid", gesture="set", value=row)
    logged(app, r"WATCH: episode 24 ")
    time.sleep(0.5)
    assert not [p.name for p in clips.iterdir() if p.suffix != ".mp4" or "part" in p.name], list(clips.iterdir())
    said(app, "plays episode 24")
    print("passed-by: ok", flush=True)

    ask(app, "shortest")
    first = table.sort(["length", "episode"]).head(100).with_row_index("at", 1)
    video = pl.col(next(c for c in table.columns if table[c].dtype == pl.String and "#t=" in str(table[c][0]))).str.split("#t=").list.first().map_elements(os.path.isfile, return_dtype=pl.Boolean)
    away = first.filter(~video & ~pl.col("data_file").map_elements(os.path.isfile, return_dtype=pl.Boolean))
    if away.height:  # (a dataset only partly here: an episode with nothing of it says so, and the last one's gripper goes)
        app.call("table-shortest", gesture="set", value=away["at"][0], pause=0.6)
        said(app, "neither its video nor its frames are on this machine")
        assert "gripper" not in texts_on_screen(app), "the last episode's gripper stays"
        shot(app, shots / "3-not-here.png")
    row = first.filter(video).row(0, named=True)
    ep, clip, *_ = pick(app, "table-shortest", row["at"])
    assert ep == row["episode"] and clip.endswith(".mp4"), (ep, clip, row)
    shot(app, shots / "3-answer.png")
    print("answer-row: ok", (ep, clip), flush=True)

    tab(app, "episodes")
    label(app, tmp, shots, table)


def label(app, tmp, shots, table):
    app.call("grid", gesture="set", value=1, pause=0.5)  # (episode 0)
    app.call("label-episodes", pause=1.0)
    app.until("label-pick-1")
    for k in range(6):
        at = here(app)
        app.call(f"label-pick-{1 + k % 2}")
        logged(app, rf"WATCH: episode {k + 1} ", after=at)
    said(app, "6 labelled")
    t0 = time.time()
    app.call(next(t for t, d in app.tools().items() if t.startswith("learn") and "decision tree" in d.lower()))  # (the page's button; the ribbon's closes the page)
    m = logged(app, r"LEARN: (.*) \| held .* \| (\d+) rows \| (\d+) ms")
    assert int(m[2]) == table.height and "e+" not in m[1], m[0]
    time.sleep(0.5)
    shot(app, shots / "4-learn.png")
    app.until("not-read")  # (still said once the table has a column more)
    app.call("hand-off", pause=0.6)
    shot(app, shots / "5-hand-off.png")
    app.call("export-episodes")
    said(app, "Exported ")
    out = pl.read_parquet(next((tmp / "docs").glob("episodes_*.parquet")))
    csv = pl.read_csv(next((tmp / "docs").glob("episodes_*.csv")))
    you = out.filter(pl.col("labelled_by") == "you")
    assert out.columns == ["episode_index", "label", "labelled_by"] and out.height == table.height == csv.height
    assert you["episode_index"].to_list() == list(range(6)) and you["label"].to_list() == ["keep", "drop"] * 3
    print(f"label-and-learn: ok ({m[1]}; learned {table.height:,} rows in {m[3]} ms, {time.time() - t0:.1f} s with its export)", flush=True)


def demo(app, data, tmp, shots):
    table = pl.read_parquet(next((tmp / "cache/omxplorer/lerobot").glob("*/episodes.parquet")))
    assert table.height == 95_658
    opened(app, 95_658)
    shot(app, shots / "6-droid.png")
    words = r"(^|[\s,.|])(put|place|take|remove|pick|grab|lift|insert|hang|stack)($|[\s,.|])"
    want = table.filter(pl.col("success") & (pl.col("gripper_range") < 0.1) & pl.col("task").str.contains("(?i)" + words)).sort(["gripper_range", "episode"])
    ask(app, "never_closed")
    said(app, f"{want.height} rows")
    ep, clip, ms, frames, channels = pick(app, "table-never-closed", 1)
    row = want.row(0, named=True)
    assert ep == row["episode"] and clip == "no video" and frames == row["length"] and channels == 2, (ep, clip, frames, channels, row)
    said(app, "isn't on this machine")
    time.sleep(0.8)
    shot(app, shots / "7-never-closed.png")
    app.call("hand-off", pause=0.6)
    app.call("copy-lerobot", pause=0.4)
    line = clipboard()
    assert line == (f"lerobot-edit-dataset --repo_id 'local/{data.name}' --root '{data}' --new_repo_id 'local/{data.name}_kept' --new_root '{data}_kept' "
                    f"--operation.type delete_episodes --operation.episode_indices '{sorted(want['episode'].to_list())}'"), line[:400]
    print(f"demo: ok ({want.height} successes told to pick or place whose gripper hardly moved; episode {ep}'s gripper in {ms:.0f} ms; command {len(line)} characters)", flush=True)


def main():
    mode, data = sys.argv[1], Path(sys.argv[2]).expanduser().resolve()
    binary = Path(sys.argv[3] if len(sys.argv) > 3 else ROOT / "build/omxplorer/linux/omxplorer").resolve()
    shots = Path(sys.argv[4] if len(sys.argv) > 4 else ROOT / "build/l1/shots").resolve()
    before = listing(data)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        tmp = Path(tmp)
        (tmp / "docs").mkdir()
        app = open_app(binary, data, tmp)
        app.tmp = tmp
        try:
            logged(app, r"FLEET: ready", timeout=60)
            {"watch": watch, "demo": demo}[mode](app, data, tmp, shots)
        except BaseException:
            if app.app.poll() is None:
                shot(app, shots / "failed.png")
            print("\n".join(x for x in Path(app.log.name).read_text().splitlines() if not x.startswith("TRACE:"))[-3000:])
            raise
        finally:
            app.close()
    assert listing(data) == before, "something was written into the dataset"
    print("lerobot app", mode + ": ok")


if __name__ == "__main__":
    main()
