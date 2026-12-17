"""F-008: the walkthrough in the native Linux app, on a headless display: the welcome, its 8 stops and the look around, each
by the card's own button, to the end. (The welcome points at nothing: its popover once anchored to an untagged view inside
itself, and GTK recursed until it crashed, then a rebuild of the same card hung.)

    scripts/build.sh omxplorer linux && pixi run python docs/goals/62/story_gtk.py [out folder]"""

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
import headless  # noqa: E402


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/f8/gtk").resolve()
    out.mkdir(parents=True, exist_ok=True)
    headless.ensure()
    taps = ["tour-begin"] + ["tour-next"] * 7 + ["tour-explore", "look-next", "look-next", "look-done"]
    steps = "wait:2500;" + "".join(f"tap:{t};wait:1200;" for t in taps)
    env = dict(os.environ, OMX_STARTER=str(ROOT / "build/starter/robot-lean"), CUDA_VISIBLE_DEVICES="", MOJOUI_WINDOW="1440x900", HOME=str(out),
               OMX_DOCUMENTS=str(out / "documents"), OMX_CONFIG=str(out / "config"), MOJOUI_TEST=steps.rstrip(";"), MOJOUI_SHOT=str(out / "end.png"), MOJOUI_TRACE="1")
    r = subprocess.run([str(ROOT / "build/omxplorer/linux/omxplorer")], env=env, capture_output=True, text=True, timeout=180)
    text = r.stdout + r.stderr
    (out / "log.txt").write_text(text)
    lines = text.splitlines()
    assert r.returncode == 0, f"exit {r.returncode}: {text[-600:]}"
    for want in ("QUERY: sensor_log 244 rows", "QUERY: release_height 2 rows", "QUERY: tri_failures 2 rows"):
        assert any(want in line for line in lines), f"no {want!r}"
    assert "BUTTON: Walkthrough" in lines and not any(line in ("BUTTON: Skip tour", "BUTTON: Got it") for line in lines), "the walkthrough didn't end"
    assert "Gtk-CRITICAL" not in text, [line for line in lines if "Gtk-CRITICAL" in line][:3]
    print("story_gtk: ok")


if __name__ == "__main__":
    main()
