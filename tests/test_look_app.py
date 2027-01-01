"""What GTK draws itself wears omxplorer's look, on an old GTK as on a new one (D-12635): light and dark, the
inspector's chosen tab has the accent's line under it and the other hasn't, its sections' titles are whole, and Settings is in the
accent, not the system's blue.
It looks at the pixels: a style rule that is there but isn't applied passes every other test.
  pixi run python tests/test_look_app.py [binary] [folder for the pictures]     (on GTK 4.14 and on a newer one)"""
import os
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "mojoui/hosts")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""
import headless  # noqa: E402
import intel_run  # noqa: E402
from agent import Link  # noqa: E402
from agent_client import Client  # noqa: E402
from PIL import ImageGrab  # noqa: E402

BINARY = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/omxplorer/linux/omxplorer").resolve()


def is_accent(p):
    return p[0] > 190 and 120 < p[1] < 190 and p[2] < 90


def is_system_blue(p):  # (libadwaita's #3584e4 and its darker and lighter steps)
    return p[2] > 190 and p[2] - p[0] > 110 and 90 < p[1] < 175 and p[0] < 100


def count(picture, test):
    raw = picture.convert("RGB").tobytes()
    return sum(1 for p in zip(raw[::3], raw[1::3], raw[2::3]) if test(p))


def is_cut(title):
    """Whether the words in this picture end in "…": its last letter is as high as the others, the dots lie on the line."""
    wide, high = title.size
    raw, ground = title.convert("L").tobytes(), title.convert("L").getpixel((wide - 1, 0))
    ink = [(x, y) for y in range(high) for x in range(wide) if abs(raw[y * wide + x] - ground) > 60]
    assert ink, "no words where the section's title is"
    end = max(x for x, _ in ink)
    rows = [y for x, y in ink if x > end - 7]
    return max(rows) - min(rows) < 5


def press(app, link, tool):
    app.until(lambda: tool in link.names(), tool)
    link.call(tool)
    time.sleep(2.5)


def picture(shots, name):
    screen = ImageGrab.grab(bbox=(0, 0, 1400, 900), xdisplay=os.environ["DISPLAY"])
    if shots:
        shots.mkdir(parents=True, exist_ok=True)
        screen.save(shots / f"{name}.png")
    return screen


def look(tmp, mode, shots):
    home = tmp / mode
    (home / "config").mkdir(parents=True)
    (home / "docs").mkdir()
    (home / "config/settings.txt").write_text(f"appearance={mode}\n")
    sheet, sock = home / "orders.csv", home / "a.sock"
    sheet.write_text("city,amount\nPorto,10\nKyoto,20\n")
    app = intel_run.Ran(intel_run.HERE, [BINARY, sheet], home, {
        "MOJOUI_AGENT_SOCKET": str(sock), "MOJOUI_WINDOW": "1400x900", "OMX_CONFIG": str(home / "config"), "OMX_DOCUMENTS": str(home / "docs")})
    try:
        app.until(sock.exists, "the window")
        link = Client(attach=sock)
        ask = Link(sock)
        press(app, link, "create-table")
        press(app, link, "view-inspector")
        nodes = ask.call({"op": "view"})["nodes"]
        at, tabs = next((i, n) for i, n in enumerate(nodes) if n.get("options") == ["Table", "Cell"])
        where = ask.call({"op": "bounds", "node": at})
        assert where.get("w"), f"the inspector's tabs aren't on the screen: {where}"
        inspector = picture(shots, f"inspector-{mode}")
        titles = []
        for i, n in enumerate(nodes):
            if n.get("name") == "section-title":
                b = ask.call({"op": "bounds", "node": i})
                titles.append((n["text"], is_cut(inspector.crop((int(b["x"]), int(b["y"]), int(b["x"] + b["w"]), int(b["y"] + b["h"]))))))
        half, chosen = where["w"] / 2, tabs["value"]
        lines = [count(inspector.crop((int(where["x"] + half * i), where["y"] - 2, int(where["x"] + half * (i + 1)), where["y"] + where["h"] + 6)), is_accent) for i in (0, 1)]
        press(app, link, "file-settings")
        settings = picture(shots, f"settings-{mode}")
        window = count(settings, is_accent) - count(inspector, is_accent)  # (what the dialog adds)
        blue = count(settings, is_system_blue)
        print(f"look {mode}: sections {[t for t, _ in titles]}; the inspector's {tabs['options'][chosen]} is chosen, accent under each {lines}; Settings adds {window} pixels of accent, {blue} of system blue", flush=True)
        faults = [f"{mode}: the section {t!r} is cut off" for t, cut in titles if cut] + ([] if titles else [f"{mode}: no section has a title"])
        if lines[chosen] < 60:
            faults.append(f"{mode}: the chosen tab has no accent line")
        if lines[1 - chosen] * 4 > lines[chosen]:  # (the two are about as wide, not to the pixel)
            faults.append(f"{mode}: the tab that isn't chosen has one too")
        if blue > 40:
            faults.append(f"{mode}: {blue} pixels of the system's blue in Settings")
        if window < 1000:  # (the Done button alone is 4,000)
            faults.append(f"{mode}: Settings isn't in the accent")
        return faults
    finally:
        app.stop()


def main():
    assert headless.ensure(), "no headless screen"
    shots = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
    with tempfile.TemporaryDirectory() as tmp:
        faults = look(Path(tmp), "light", shots) + look(Path(tmp), "dark", shots)
    for fault in faults:
        print("FAIL", fault)
    assert not faults
    print("look: ok")


if __name__ == "__main__":
    main()
