"""A LeRobot dataset in the browser (robotics round 2, L1): OMX_OPEN names its folder, the episodes open, a picked row's clip plays, its length the episode's,
its gripper beside it. Headless Chromium, CPU only.
    pixi run python tests/test_lerobot_web.py DATASET [shots dir]      DATASET: with videos here (droid720)"""
import os
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

import polars as pl

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
import headless  # noqa: E402
from test_robotics_web import free_port  # noqa: E402


def main():
    from playwright.sync_api import sync_playwright

    data = Path(sys.argv[1]).expanduser().resolve()
    shots = Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "build/l1/shots").resolve()
    shots.mkdir(parents=True, exist_ok=True)
    port = free_port()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        env = dict(os.environ, CUDA_VISIBLE_DEVICES="", OMX_OPEN=str(data), OMX_CONFIG=f"{tmp}/config", XDG_DATA_HOME=f"{tmp}/data", XDG_CACHE_HOME=f"{tmp}/cache", OMX_DOCUMENTS=f"{tmp}/docs", OMX_TRACE="1")
        Path(tmp, "docs").mkdir()
        log = open(f"{tmp}/web.log", "w")
        srv = subprocess.Popen([sys.executable, "mojoui/hosts/web.py", "build/omxplorer/web", str(port)], cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT, preexec_fn=headless.with_parent)
        try:
            for _ in range(200):
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=5)
                    break
                except OSError:
                    time.sleep(0.1)
            with sync_playwright() as p:
                b = p.chromium.launch(channel="chrome") if Path("/opt/google/chrome/chrome").exists() else p.chromium.launch()
                page = b.new_page(viewport={"width": 1600, "height": 950})
                try:
                    page.goto(f"http://127.0.0.1:{port}/")
                    page.locator("[data-tag=not-read]").wait_for(timeout=60_000)
                    assert "features not read" in page.locator("[data-tag=not-read]").inner_text()
                    table = pl.read_parquet(next(Path(tmp, "cache/omxplorer/lerobot").glob("*/episodes.parquet")))
                    page.get_by_text(f"{table.height:,} rows").first.wait_for()
                    print(f"web-open: ok ({table.height:,} episodes)", flush=True)
                    page.locator("[data-tag=grid]").click(position={"x": 200, "y": 30 + 26 * 4 + 13})  # (the fifth row: episode 4)
                    page.get_by_text("plays episode 4").first.wait_for(timeout=20_000)
                    want = table["seconds"][4]
                    picture = page.locator("[data-tag=video]").first
                    seen = [picture.screenshot() for _ in range(3) if not page.wait_for_timeout(700)]  # (the host paints the frames: no <video> to ask)
                    assert len({hash(s) for s in seen}) == 3, "the picture doesn't move"
                    page.locator("[data-tag=gripper-chart]").wait_for()
                    page.screenshot(path=str(shots / "web-1-watch.png"))
                    length = f"episode 4 · {int(want) // 60}:{int(want) % 60:02d}"
                    page.get_by_text(length).first.wait_for(timeout=5_000)
                    close, card = page.locator("[data-tag=close-log-gripper]").bounding_box(), page.locator("[data-tag=gripper-chart]").bounding_box()
                    assert close["y"] + close["height"] <= card["y"] + 1, f"the gripper's header runs into its chart: {close} {card}"
                    clips = list(Path(tmp, "cache/omxplorer/clips").glob("*.mp4"))
                    assert len(clips) == 1, clips
                    page.get_by_text("plays episode 4").first.wait_for()
                    print(f"web-watch: ok ({length}, its picture moves, its gripper beside it)", flush=True)
                except BaseException:
                    page.screenshot(path=str(shots / "web-failed.png"))
                    raise
                finally:
                    b.close()
        except BaseException:
            print(Path(f"{tmp}/web.log").read_text()[-2500:])
            raise
        finally:
            srv.send_signal(signal.SIGTERM)
            srv.wait(timeout=15)
    print("lerobot web: ok")


if __name__ == "__main__":
    main()
