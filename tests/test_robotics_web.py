"""omxplorer for robotics, round 1, in the browser: OMX_OPEN names a folder of bags, the fleet opens, says what it
couldn't read; a moment's Rerun line and path are copied from Hand off, the rows exported. Headless Chromium, CPU only.
    pixi run python tests/test_robotics_web.py BAGS [shots dir]"""
import csv
import os
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
import headless  # noqa: E402
from test_handoff import read_export  # noqa: E402


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def main():
    from playwright.sync_api import sync_playwright

    bags = Path(sys.argv[1]).resolve()
    shots = Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "build/r3/shots").resolve()
    shots.mkdir(parents=True, exist_ok=True)
    port = free_port()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        docs = Path(tmp) / "docs"
        docs.mkdir()
        env = dict(os.environ, CUDA_VISIBLE_DEVICES="", OMX_OPEN=str(bags), OMX_CONFIG=f"{tmp}/config", XDG_DATA_HOME=f"{tmp}/data", OMX_DOCUMENTS=str(docs))
        log = open(f"{tmp}/web.log", "w")
        srv = subprocess.Popen([sys.executable, "mojoui/hosts/web.py", "build/omxplorer/web", str(port)], cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
                               preexec_fn=headless.with_parent)
        try:
            for _ in range(200):
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=5)
                    break
                except OSError:
                    time.sleep(0.1)
            with sync_playwright() as p:
                b = p.chromium.launch()
                page = b.new_page(viewport={"width": 1440, "height": 900})
                try:
                    page.goto(f"http://127.0.0.1:{port}/")
                    page.locator("[data-tag=not-read]").wait_for(timeout=90_000)
                    assert "topics not read" in page.locator("[data-tag=not-read]").inner_text()
                    page.locator("[data-tag=not-read]").click()
                    page.get_by_text("/annotations/pedestrians").wait_for()
                    page.wait_for_timeout(600)
                    page.screenshot(path=str(shots / "web-1-not-read.png"))
                    page.get_by_role("button", name="Done").click()

                    page.locator("[data-tag^=tab-]", has_text="moments").click()
                    grid = page.locator("[data-tag=table-moments]")
                    grid.wait_for()
                    page.wait_for_timeout(800)
                    grid.click(position={"x": 200, "y": 30 + 26 * 4 + 13})  # (the fifth row on screen)
                    page.locator("[data-tag=hand-off]").click()
                    page.locator("[data-tag=copy-rerun]").wait_for()
                    page.wait_for_timeout(600)
                    page.screenshot(path=str(shots / "web-2-hand-off.png"))
                    box = page.locator("[data-tag=copy-rerun]").bounding_box()
                    assert 0 <= box["x"] and box["x"] + box["width"] <= 1440 and box["y"] + box["height"] <= 900, box
                    page.locator("[data-tag=copy-rerun]").click()
                    clip = page.locator("[data-kind=clipboard][data-text^='rerun ']")
                    clip.first.wait_for(state="attached")
                    line = clip.first.get_attribute("data-text")
                    with open(bags / "fleet/moments.csv", newline="") as f:
                        m = list(csv.DictReader(f))[4]
                    assert line == f"rerun '{m['bag_file']}'  # t_ns={m['t_ns']} (+{m['t']}s)", (line, m["t_ns"])
                    print("web-copy: ok", line, flush=True)

                    page.locator("[data-tag=hand-off]").click()
                    page.locator("[data-tag=export-rows]").click()
                    page.get_by_text("Exported ").first.wait_for(timeout=20_000)
                    df, w = read_export(next(docs.rglob("*.parquet")))
                    assert df.height == len(w["windows"]) > 0 and df["t_ns"][4] == int(m["t_ns"])
                    print("web-export: ok", df.shape, flush=True)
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
    print("robotics web: ok")


if __name__ == "__main__":
    main()
