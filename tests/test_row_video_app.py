"""A log's row moves the video linked to it by time, in the desktop app: its clock in seconds, and as a date with a time
(which once moved nothing, without a word). The video is made by ffmpeg.
    pixi run python tests/test_row_video_app.py [omxplorer binary]     private display, CPU only
"""
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from test_sql_answers_app import ROOT

CLOCKS = {  # the clock's cells, and the offset that puts its second 0 at the video's first
    "seconds": (lambda s: str(s), 1.0),
    "a date with a time": (lambda s: f"2026-05-01 09:05:{s:02d}", -1777626299.0),
    "a time before 1970": (lambda s: f"1969-12-31 23:59:{s:02d}", 61.0),
}


def moved(binary, tmp, cell, offset):
    from test_omx_card_pivot import start, texts_on_screen
    (tmp / "log.csv").write_text("time,speed\n" + "".join(f"{cell(s)},{s}\n" for s in range(8)))
    run = tmp / "run.sh"
    run.write_text(f'#!/bin/sh\nexec "{binary}" "{tmp}/log.csv"\n')
    run.chmod(0o755)
    app = start(run, tmp / "app", {"OMX_CONFIG": f"{tmp}/config", "XDG_DATA_HOME": f"{tmp}/data", "OMX_DOCUMENTS": str(tmp)})
    try:
        app.until("create-table")
        app.call("create-table", pause=1.0)
        app.call("insert-video", pause=0.3)
        app.until("insert-a-video-choose-a-video")
        app.call("insert-a-video-choose-a-video", path=str(tmp.parent / "run.mp4"))
        app.until("seek")
        app.call("links", pause=0.3)
        app.until("link")
        app.call("link", text=f"log.time ~ run.mp4.t {offset:+}", submit=True, pause=0.5)
        said = []
        for row in (1, 4):
            app.call("grid", value=float(row))
            t0, want, hit = time.time(), f"log row {row} → run.mp4 at {row:.2f} s", False
            while not hit and time.time() - t0 < 5:
                time.sleep(0.2)
                hit = want in texts_on_screen(app)
            said.append(want if hit else f"row {row}: nothing")
        return said
    finally:
        app.close()


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else "build/omxplorer/linux/omxplorer").resolve()
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="row-video-") as d:
        subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=10:duration=8", "-c:v", "libx264", "-g", "10",
                        "-pix_fmt", "yuv420p", f"{d}/run.mp4"], check=True)
        for k, (what, (cell, offset)) in enumerate(CLOCKS.items()):
            tmp = Path(d) / str(k)
            tmp.mkdir()
            said = moved(binary, tmp, cell, offset)
            ok = not any("nothing" in s for s in said)
            bad += not ok
            print(f"{what}: " + ("ok" if ok else f"WRONG {said}"), flush=True)
    if bad:
        raise SystemExit(f"row to video: {bad} of {len(CLOCKS)} clocks wrong")
    print("row to video: ok")


if __name__ == "__main__":
    main()
