"""A dataset opened from a pasted link, a folder, or a web page's omxplorer:// link (robotics round 2, Z1), over the agent link, on the
private headless display, CPU only.

  pixi run python tests/test_openlink_app.py paste [binary] [shots]     Start's field: hf://, the huggingface.co address, a folder, what it refuses
  pixi run python tests/test_openlink_app.py link [binary] [shots]      omxplorer:// on the command line: opened, an episode picked, refused, away
  pixi run python tests/test_openlink_app.py names [binary] [shots]     … a file here has the link's name; a dataset is called python_… or ….py
  pixi run python tests/test_openlink_app.py again [binary] [shots]     … a second link while the first is on its way; one that failed or was stopped
  pixi run python tests/test_openlink_app.py web [shots]                the browser build: the field here; not on a public copy or a team's server
  pixi run python tests/test_openlink_app.py installed TARBALL [shots]  the package as a stranger gets it, with the real Hub (network): an empty
                                                                        HOME, install.sh, its launcher entry, then the program it put there"""
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""  # (a state check: no GPU)
from fake_hub import FakeHub  # noqa: E402
from test_hfdataset import make_small  # noqa: E402
from test_hfdataset_app import open_link, ready  # noqa: E402
from test_lerobot_app import here, logged  # noqa: E402
from test_omx_card_pivot import said, shot, start, texts_on_screen  # noqa: E402

FIELD = "Open a dataset link or folder"
BAD = ["omxplorer://open?path=/etc", "omxplorer://open?hf=../../x", "omxplorer://open?hf=a/b&path=/etc", "omxplorer://open?hf=a/b%0d%0a", "OMXPLORER:///etc/passwd"]


def typed(app, text):
    at = here(app)
    app.call("open-link", text=text)
    app.call("open-link-go", pause=0.3)
    return at


def paste(binary, tmp, shots):
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small"})
    try:
        app = open_link(binary, "", tmp / "a", MOJOUI_HF_BASE=hub.url)
        try:
            assert FIELD in texts_on_screen(app), texts_on_screen(app)
            shot(app, shots / "1-start.png")
            for bad, why in [(b, "That link doesn't open: ") for b in [*BAD, "hf://lab/../etc", "https://huggingface.co/lab/small"]] + [(b, "Nothing opens there: ") for b in ("javascript:alert(1)", "https://example.com/a", "/no/such/folder", "file:///no/such", "lab/small")]:
                typed(app, bad)
                said(app, why)
                typed(app, "/no/such/folder")  # (the next one's words are its own)
                said(app, "Nothing opens there: ")
            assert not hub.asked, hub.asked
            shot(app, shots / "2-refused.png")
            print("refused: ok (in words, the Hub never asked)", flush=True)
            typed(app, " https://huggingface.co/datasets/lab/small/tree/main ")
            print("address: ok", ready(app, 3), flush=True)
            shot(app, shots / "3-opened.png")
        finally:
            app.close()
        for name, text in (("folder", str(tmp / "small")), ("file-address", (tmp / "small").as_uri()), ("home", "~/small"), ("hf", "hf://lab/small"), ("app-link", "omxplorer://open?hf=lab/small")):
            app = open_link(binary, "", tmp / name, MOJOUI_HF_BASE=hub.url, HOME=str(tmp))
            try:
                hub.reset()
                typed(app, text)
                logged(app, r"FLEET: ready · 3")
                assert bool(hub.asked) == (name in ("hf", "app-link")), (name, hub.asked)
            finally:
                app.close()
            print(f"{name}: ok", flush=True)
    finally:
        hub.close()


def link(binary, tmp, shots):
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small"})
    try:
        app = open_link(binary, "omxplorer://open?hf=lab/small&episode=1", tmp / "a", MOJOUI_HF_BASE=hub.url)
        try:
            ready(app, 3)
            assert logged(app, r"WATCH: episode (\d+) (\S+) in")[1] == "1"
            said(app, "plays episode 1")
            shot(app, shots / "4-episode.png")
        finally:
            app.close()
        print("episode: ok", flush=True)
        app = open_link(binary, "omxplorer://open?hf=lab/small&episode=7", tmp / "b", MOJOUI_HF_BASE=hub.url)
        try:
            ready(app, 3)
            said(app, "This dataset has no episode 7")
        finally:
            app.close()
        hub.reset()
        for k, bad in enumerate(BAD):
            app = open_link(binary, bad, tmp / f"bad{k}", MOJOUI_HF_BASE=hub.url)
            try:
                said(app, "That link doesn't open: it isn't a link this app takes: omxplorer://open?hf=owner/name")
                assert "FLEET" not in Path(app.log.name).read_text() and "etc" not in " ".join(texts_on_screen(app))
            finally:
                app.close()
        print("refused: ok", len(BAD), flush=True)
        for name in ("MOJOUI_PUBLIC", "OMX_SERVER"):
            app = open_link(binary, "omxplorer://open?hf=lab/small", tmp / name, MOJOUI_HF_BASE=hub.url, **{name: "1"})
            try:
                said(app, "This copy doesn't open datasets from a link")
                assert "open-link" not in app.tools() and FIELD not in texts_on_screen(app)
            finally:
                app.close()
        assert not hub.asked, hub.asked
        print("away: ok (refused, no field, the Hub never asked)", flush=True)
    finally:
        hub.close()


def opened(binary, tmp, name, word, hub, **env):
    """The app started with `word`, a file of a link's own name where Save puts documents."""
    docs = tmp / name / "docs"
    docs.mkdir(parents=True)
    (docs / "omxplorer:secret.csv").write_text("salary,name\n1,nobody\n")
    return open_link(binary, word, tmp / name, MOJOUI_HF_BASE=hub.url, **env)


def names(binary, tmp, shots):
    make_small(tmp / "small")
    hub = FakeHub({name: tmp / "small" for name in ("lab/python_demo", "lab/foo.py", "lab/table.csv")})
    wrong = []
    try:
        app = opened(binary, tmp, "file", "omxplorer:secret.csv", hub)  # (a web page may write this link)
        try:
            said(app, "That link doesn't open: ", timeout=8)
            words = " ".join(texts_on_screen(app))
            assert "salary" not in words and "secret" not in words and not hub.asked, words
            print("a file of the link's name: ok (never opened)", flush=True)
        except AssertionError as e:
            wrong.append(f"file: {e}")
        finally:
            app.close()
        for k, word in enumerate(("omxplorer://open?hf=lab/python_demo", "omxplorer://open?hf=lab/foo.py", "omxplorer://open?hf=lab/table.csv", "hf://lab/python_demo", "hf://lab/foo.py")):
            app = opened(binary, tmp, f"name{k}", word, hub)
            try:
                logged(app, r"FLEET: ready · 3", timeout=8)
                print(f"{word}: ok", flush=True)
            except AssertionError as e:
                wrong.append(f"{word}: {str(e)[:200]}")
            finally:
                app.close()
    finally:
        hub.close()
    assert not wrong, "\n".join(wrong)


def again(binary, tmp, shots):
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small"})
    wrong = []
    try:
        hub.delay = 60.0  # (the first link stays on its way until hub.slow is set)
        app = opened(binary, tmp, "second", "omxplorer://open?hf=lab/small&episode=1", hub)
        try:
            app.until("fetch-stop")
            typed(app, "omxplorer://open?hf=lab/small&episode=2")
            said(app, "Still reading hf://lab/small")
            hub.slow.set()
            ready(app, 3)
            got = logged(app, r"WATCH: episode (\d+) (\S+) in")[1]
            wrong += [f"the refused link's episode: {got}"] if got != "1" else []
        finally:
            app.close()
        print("second link: read", flush=True)
        starter = next((tmp / "second/cache/omxplorer/lerobot").glob("*/episodes.parquet")).parent
        for how in ("failed", "stopped"):  # (the link opens no table: the next table, the starter's here, has no episode asked of it)
            hub.slow.clear()
            app = opened(binary, tmp, how, f"omxplorer://open?hf=lab/{'small' if how == 'stopped' else 'missing'}&episode=2", hub, OMX_STARTER=str(starter))
            try:
                if how == "stopped":
                    app.until("fetch-stop")
                    app.call("fetch-stop")
                logged(app, "FLEET: " + how)
                app.call("story-start", pause=0.5)
                logged(app, r"STORY: ready")
                time.sleep(1.5)
                if re.search(r"WATCH: episode 2 ", Path(app.log.name).read_text()) or any("episode 2" in t for t in texts_on_screen(app)):
                    wrong.append(f"the {how} link's episode was picked in the next table")
            finally:
                app.close()
            print(f"{how} link: read", flush=True)
    finally:
        hub.close()
    assert not wrong, "\n".join(wrong)


def web(tmp, shots):
    from test_robot_away import KEY, page, says, served
    make_small(tmp / "small")
    hub = FakeHub({"lab/small": tmp / "small"})
    try:
        for name, env, key in (("desktop", {}, ""), ("public", {"MOJOUI_PUBLIC": 1}, ""), ("server", {"OMX_SERVER": 1, "OMX_ACCESS_KEY": KEY, "OMX_DATA_DIR": tmp / "data", "OMX_STATE_DIR": tmp / "state"}, KEY)):
            td = tmp / name
            td.mkdir()
            (tmp / "data").mkdir(exist_ok=True)
            hub.reset()
            with served(td, MOJOUI_HF_BASE=hub.url, XDG_CACHE_HOME=td / "cache", **env) as (url, _), page(url, key) as g:
                says(g, "Open a file")
                field = g.locator("input[placeholder^='hf://owner/name']")
                if name == "desktop":
                    field.fill("omxplorer://open?path=/etc")
                    field.press("Enter")
                    says(g, "That link doesn't open: ")
                    assert not hub.asked
                    g.screenshot(path=shots / "5-web.png")
                    field.fill("hf://lab/small")
                    g.get_by_role("button", name="Open", exact=True).last.click()
                    says(g, "Pick a row to watch its episode")
                    assert hub.asked and "lab/small" in g.inner_text("body")
                else:
                    assert field.count() == 0 and FIELD not in g.inner_text("body") and not hub.asked
            print(f"web-{name}: ok", flush=True)
    finally:
        hub.close()


def installed(tarball, tmp, shots):
    home = tmp / "home"
    (home / "docs").mkdir(parents=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("XDG_DATA", "XDG_CONFIG", "XDG_CACHE", "LD_", "CONDA", "PYTHON", "MOJO"))}
    env |= {"HOME": str(home), "XDG_DATA_HOME": str(home / ".local/share"), "XDG_CONFIG_HOME": str(home / ".config"), "XDG_CACHE_HOME": str(home / ".cache"), "PATH": "/usr/bin:/bin"}
    subprocess.run(["tar", "-xzf", str(tarball), "-C", str(tmp)], check=True)
    r = subprocess.run([str(tmp / "omxplorer-linux-x86_64/install.sh")], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    print("install: ok ·", r.stderr.strip().splitlines(), flush=True)
    entry = home / ".local/share/applications/omxplorer.desktop"
    words = entry.read_text()
    assert "x-scheme-handler/omxplorer;" in words and re.search(r"^Exec=\"%s\" %%u$" % re.escape(str(home / ".local/lib/omxplorer/omxplorer")), words, re.M), words
    subprocess.run(["desktop-file-validate", str(entry)], check=True)
    assert "omxplorer.desktop" in subprocess.run(["gio", "mime", "x-scheme-handler/omxplorer"], env=env, capture_output=True, text=True).stdout
    assert subprocess.run(["xdg-mime", "query", "default", "x-scheme-handler/omxplorer"], env=env, capture_output=True, text=True).stdout.strip() == "omxplorer.desktop"
    print("launcher: ok (the desktop gives omxplorer:// links to it: gio, xdg-mime)", flush=True)
    binary = home / ".local/bin/omxplorer"
    for k, (word, least) in enumerate((("omxplorer://open?hf=lerobot/droid_100", 100), ("hf://lerobot/droid_1.0.1", 95_658))):
        run = tmp / f"run{k}.sh"
        own = " ".join(f"'{x}={env[x]}'" for x in ("HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "PATH"))
        run.write_text(f"#!/bin/sh\ncd /\nexec env -u LD_LIBRARY_PATH -u CONDA_PREFIX -u PYTHONPATH {own} '{binary}' '{word}'\n")
        run.chmod(0o755)
        app = start(run, tmp / f"app{k}", {})
        try:
            rows = int(logged(app, r"FLEET: first rows \((\d+)\)", timeout=60)[1])
            assert rows == least, rows
            ms, got = ready(app, rows)
            pid = subprocess.run(["pgrep", "-f", f"^{binary} "], capture_output=True, text=True).stdout.split()[0]
            theirs = sorted({x.split()[-1] for x in Path(f"/proc/{pid}/maps").read_text().splitlines() if re.search(r"/[^/ ]+\.so(\.[\d.]+)?$", x)})  # (what it opened later too, not only what ldd sees)
            assert len(theirs) > 20, theirs
            strange = [x for x in theirs if not x.startswith((str(home), "/usr/lib/", "/lib"))]
            assert not strange, strange
            time.sleep(2)  # (the table's first picture)
            shot(app, shots / f"6-installed-{k}.png")
            table = Image.open(shots / f"6-installed-{k}.png").convert("L").crop((80, 170, 1560, 900))  # (its cells)
            ink = sum(table.histogram()[140:])
            assert ink > 5_000, f"no rows to see: {ink} light pixels"
            print(f"{word}: ok ({rows:,} episodes, first rows {ms} ms after it was asked for; {got}; every library its own or the system's)", flush=True)
        finally:
            app.close()


def main():
    words = sys.argv[1:]
    mode = words.pop(0)
    target = Path(words.pop(0) if words and mode != "web" else ROOT / "build/omxplorer/linux/omxplorer").resolve()
    shots = Path(words[0] if words else ROOT / "build/z1/shots").resolve()
    shots.mkdir(parents=True, exist_ok=True)
    (ROOT / "build/z1/tmp").mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(dir=ROOT / "build/z1/tmp", prefix=mode + "-"))  # (left there: build/ is the scratch place)
    for d in ("a", "b", "folder", "file-address", "home", "hf", "app-link", "MOJOUI_PUBLIC", "OMX_SERVER", *(f"bad{k}" for k in range(len(BAD)))):
        if mode in ("paste", "link"):
            (tmp / d / "docs").mkdir(parents=True)
    {"paste": lambda: paste(target, tmp, shots), "link": lambda: link(target, tmp, shots), "names": lambda: names(target, tmp, shots), "again": lambda: again(target, tmp, shots), "web": lambda: web(tmp, shots), "installed": lambda: installed(target, tmp, shots)}[mode]()
    print("openlink app", mode + ": ok")


if __name__ == "__main__":
    main()
