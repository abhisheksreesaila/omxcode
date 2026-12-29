"""A LeRobot dataset opened by its link in the real Linux app (robotics round 2, L2), over the agent link, on the private headless
display, CPU only.

  pixi run python tests/test_hfdataset_app.py fake [binary] [shots]             a stand-in Hub on this machine (tests/fake_hub.py)
  pixi run python tests/test_hfdataset_app.py web                               the browser build: on this machine it opens, as a public copy or a team's server it refuses
  pixi run python tests/test_hfdataset_app.py live LINK EPISODES [binary] [shots]   the real one: `live hf://lerobot/droid_1.0.1 18124,4185`

fake: the table opens, a picked episode's clip and gripper come from the Hub, an open can be stopped and goes on, a copy others share
refuses. live: the time to the first rows and what crossed, again from this disk, then the episodes watched from the camera on the wrist."""
import os
import re
import shutil
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""  # (a state check: no GPU)
import covers  # noqa: E402,F401
import polars as pl  # noqa: E402
from fake_hub import FakeHub  # noqa: E402
from test_hfdataset import make_small  # noqa: E402
from test_lerobot_app import here, logged, pick  # noqa: E402
from test_omx_card_pivot import said, shot, start, texts_on_screen  # noqa: E402
from test_robotics_app import clipboard  # noqa: E402

DROID = Path("/mnt/data/datasets/droid_1.0.1")


def open_link(binary, link, tmp, **env):
    run = tmp / "app.sh"
    run.write_text(f"#!/bin/sh\nexec '{binary}' '{link}'\n")
    run.chmod(0o755)
    t0 = time.time()
    app = start(run, tmp / "app", {"OMX_CONFIG": str(tmp / "config"), "XDG_DATA_HOME": str(tmp / "data"), "XDG_CACHE_HOME": str(tmp / "cache"), "OMX_DOCUMENTS": str(tmp / "docs"), **env})
    app.began = t0
    return app


def table(tmp):
    return pl.read_parquet(next((tmp / "cache/omxplorer/lerobot").glob("*/episodes.parquet")))


def ready(app, rows):
    """The episodes are on screen: (ms from the asking to the first rows, what came from the Hub)."""
    m = logged(app, r"FLEET: first rows \((\d+)\) ([\d,]+) ms", timeout=60)
    assert int(m[1]) == rows, m[0]
    logged(app, r"FLEET: ready · " + str(rows))
    said(app, f"{rows:,} rows")
    return int(m[2].replace(",", "")), logged(app, r"FLEET: fetched (.*)")[1]


def fake(binary, tmp, shots):
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small", "lab/droid": DROID})
    env = {"MOJOUI_HF_BASE": hub.url}
    try:
        app = open_link(binary, "hf://lab/small", tmp, **env)
        try:
            print("open: ok", ready(app, 3), flush=True)
            ep, clip, ms, frames, channels = pick(app, "grid", 2)
            assert (ep, frames, channels) == (1, 20, 2) and (tmp / "cache/omxplorer/clips" / clip).exists(), (ep, clip, frames, channels)
            said(app, "plays episode 1")
            tall = int(logged(app, r"SIDECAR: (\d+) tall")[1])
            pick(app, "grid", 3)
            sent = hub.sent
            assert pick(app, "grid", 2)[1] == clip and hub.sent == sent, "the same episode crossed again"
            app.call("label-episodes", pause=1.0)
            for k in (1, 2, 2):
                app.call(f"label-pick-{k}", pause=0.6)
            app.call("hand-off", pause=0.6)
            app.call("copy-lerobot", pause=0.4)
            line = clipboard()
            assert re.fullmatch(r"lerobot-edit-dataset --repo_id 'lab/small' --new_repo_id 'local/small_kept' --operation.type delete_episodes --operation.episode_indices '\[[\d, ]+\]'", line), line
            print(f"watch: ok (clip and gripper in {ms:.0f} ms, the Sidecar {tall} tall; again nothing crossed; {line})", flush=True)
            hub.refuse = ("/videos/", 404)
            shutil.rmtree(tmp / "cache/omxplorer/clips")
            at = here(app)
            app.call("grid", gesture="set", value=1)
            logged(app, r"WATCH: no clip: ", after=at)
            said(app, "Couldn't fetch episode 0's video")
            print("no-clip: ok", flush=True)
        finally:
            app.close()

        hub.refuse, hub.delay = None, 0.15  # (a slow line: 64 KB in 150 ms, each connection)
        app = open_link(binary, "https://huggingface.co/datasets/lab/droid", tmp / "2", **env)
        try:
            app.until("fetch-stop")
            t0 = time.time()
            while not any(re.search(r"([1-9]\d*\.\d|0\.[1-9]) MB of", t) for t in texts_on_screen(app)):
                assert time.time() - t0 < 30, texts_on_screen(app)
                time.sleep(0.1)
            shot(app, shots / "1-fetching.png")
            app.call("fetch-stop")
            logged(app, r"FLEET: stopped", timeout=5)
            said(app, "again to go on from there")
            shot(app, shots / "2-stopped.png")
        finally:
            app.close()
        part = hub.sent
        hub.reset()
        hub.delay = 0.0
        app = open_link(binary, "https://huggingface.co/datasets/lab/droid", tmp / "2", **env)
        try:
            got = ready(app, 95_658)
        finally:
            app.close()
        print(f"stopped-and-resumed: ok ({part:,} bytes, then {hub.sent:,}: {got})", flush=True)

        for name in ("MOJOUI_PUBLIC", "OMX_SERVER"):
            hub.reset()
            app = open_link(binary, "hf://lab/small", tmp / name, **env, **{name: "1"})
            try:
                said(app, "This copy doesn't open datasets from a link")
            finally:
                app.close()
            assert not hub.asked, hub.asked
        print("away: ok (refused, and the Hub never asked)", flush=True)
        app = open_link(binary, "hf://lab/../etc", tmp / "bad", **env)
        try:
            said(app, "That link doesn't open: ")
        finally:
            app.close()
        print("bad-link: ok", flush=True)
    finally:
        hub.close()


def web(tmp):
    from test_robot_away import KEY, page, says, served
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small"})
    try:
        for name, env, key in (("desktop", {}, ""), ("public", {"MOJOUI_PUBLIC": 1}, ""), ("server", {"OMX_SERVER": 1, "OMX_ACCESS_KEY": KEY, "OMX_DATA_DIR": tmp / "data", "OMX_STATE_DIR": tmp / "state"}, KEY)):
            td = tmp / name
            td.mkdir()
            (tmp / "data").mkdir(exist_ok=True)
            hub.reset()
            with served(td, OMX_OPEN="hf://lab/small", MOJOUI_HF_BASE=hub.url, XDG_CACHE_HOME=td / "cache", **env) as (url, _), page(url, key) as g:
                if name == "desktop":
                    says(g, "Pick a row to watch its episode")
                    assert hub.asked and "lab/small" in g.inner_text("body")
                else:
                    says(g, "This copy doesn't open datasets from a link")
                    assert not hub.asked and not (td / "cache/omxplorer/hub").exists(), hub.asked
            print(f"web-{name}: ok", flush=True)
    finally:
        hub.close()


def live(binary, link, episodes, tmp, shots):
    app = open_link(binary, link, tmp)
    try:
        rows = int(logged(app, r"FLEET: first rows \((\d+)\)", timeout=60)[1])
        ms, got = ready(app, rows)
        print(f"cold: ok ({rows:,} episodes; first rows {ms} ms after it was asked for, {time.time() - app.began:.1f} s after the program was started, this check's own waits in it; {got})", flush=True)
        shot(app, shots / "3-live.png")
        t = table(tmp)
        for ep in episodes:
            _, clip, ms, frames, channels = pick(app, "grid", ep + 1)
            row = t.row(ep, named=True)
            assert row["episode"] == ep and clip.endswith(".mp4") and frames == row["length"] and channels == 2, (row, clip, frames)
            said(app, f"plays episode {ep}")
            time.sleep(1.5)
            assert any(re.search(rf"0:{round(row['seconds']) - 1:02d}|0:{round(row['seconds']):02d}", x) for x in texts_on_screen(app)), texts_on_screen(app)
            shot(app, shots / f"4-live-{ep}.png")
            pick(app, "grid", ep + 2)
            again = pick(app, "grid", ep + 1)[2]
            print(f"watched: ok (episode {ep}: clip and gripper from the Hub in {ms:.0f} ms, {frames} frames; again {again:.0f} ms)", flush=True)
        cells = list(t.select(pl.col(pl.String)).row(episodes[0], named=True).values()) if episodes else []
        print("  from", [c for c in cells if c and "#t=" in c][:3], flush=True)
    finally:
        app.close()
    app = open_link(binary, link, tmp)
    try:
        ms, got = ready(app, rows)
        assert got.startswith("0.0 MB") and "(0 requests)" in got, got
        print(f"again: ok (first rows {ms} ms after it was asked for; {got})", flush=True)
    finally:
        app.close()


def main():
    words = sys.argv[1:]
    mode = words.pop(0)
    link, episodes = (words.pop(0), [int(x) for x in words.pop(0).split(",")]) if mode == "live" else ("", [])
    binary = Path(words[0] if words else ROOT / "build/omxplorer/linux/omxplorer").resolve()
    shots = Path(words[1] if len(words) > 1 else ROOT / "build/l2/shots").resolve()
    shots.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(dir=ROOT / "build", prefix="hfapp-"))
    for d in (".", "2", "MOJOUI_PUBLIC", "OMX_SERVER", "bad"):
        (tmp / d / "docs").mkdir(parents=True)
    try:
        if mode == "live":
            live(binary, link, episodes, tmp, shots)
        else:
            fake(binary, tmp, shots) if mode == "fake" else web(tmp)
    finally:
        shutil.rmtree(tmp)
    print("hfdataset app", mode + ": ok")


if __name__ == "__main__":
    main()
