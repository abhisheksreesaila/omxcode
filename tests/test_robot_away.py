"""Robot search where many people share the app (audit round 5, 1). The public copy keeps it for the pool it was started with
(OMX_ROBOT_POOL): it opens, a tap finds the episodes like it. A team's server and its share links have none, said plainly.
A pool names its datasets, and whoever made it chose the names: there a folder outside the Hugging Face cache is never opened.
On your own computer (no server) it is: that's where robotics people keep their datasets.

    scripts/build.sh omxplorer web && CUDA_VISIBLE_DEVICES= .pixi/envs/default/bin/python tests/test_robot_away.py STARTER [public|named|desktop|upload|server|worker]
Needs omxcore's index (G71_INDEX) and lerobot/svla_so100_sorting in the Hugging Face cache."""
import contextlib
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "scripts")]
INDEX = Path(os.environ.get("G71_INDEX", Path.home() / "Projects/mxframe/build/robotics/index.parquet"))
SET = "lerobot/svla_so100_sorting"
CACHE = Path(os.environ.get("HF_HUB_CACHE") or Path(os.environ.get("HF_HOME") or Path.home() / ".cache/huggingface") / "hub")
DAV1D = Path(os.environ.get("DAV1D", Path.home() / "Projects/mxframe/plugins/dav1d/build"))  # (this machine's processor decodes the clips' AV1)
KEY = "a-key-for-the-robot-test-only"


def pool(path, dataset):
    """Eight episodes of one dataset, under the name `dataset`."""
    import pyarrow as pa
    import pyarrow.compute as pc
    import pyarrow.parquet as pq
    t = pq.read_table(INDEX, filters=[("dataset", "=", SET), ("episode", "<", 8)])
    pq.write_table(t.set_column(0, "dataset", pa.array([dataset] * t.num_rows)), path)
    return path


@contextlib.contextmanager
def served(td, **env):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    log = open(td / "log", "w+")
    p = subprocess.Popen([sys.executable, ROOT / "mojoui/hosts/web.py", ROOT / "build/omxplorer/web", str(port)], stdout=log, stderr=subprocess.STDOUT, cwd=ROOT, env={
        **os.environ, "HOST": "127.0.0.1", "HOME": str(td), "HF_HUB_CACHE": str(CACHE), "OMX_CONFIG": str(td / "cfg"), "OMXCODE_UPLOADS": str(td / "uploads"),
        "OMX_DOCUMENTS": str(td / "docs"), "OMX_NO_AUTO_TOUR": "1", "CUDA_VISIBLE_DEVICES": "", **{k: str(v) for k, v in env.items()}})
    try:
        for _ in range(300):
            assert p.poll() is None, Path(log.name).read_text()[-1500:]
            with contextlib.suppress(OSError):
                urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2)
                break
            time.sleep(0.1)
        yield f"http://127.0.0.1:{port}", p
    finally:
        p.terminate()
        p.wait(20)


@contextlib.contextmanager
def page(url, key=""):
    import drive
    from playwright.sync_api import sync_playwright
    with sync_playwright() as pw:
        b = pw.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
        g = b.new_page(viewport={"width": 1440, "height": 900})
        g.goto(url + ("/login" if key else ""))
        if key:
            g.fill("input[type=password]", key)
            g.keyboard.press("Enter")
        yield g
        b.close()


def says(g, *words, seconds=40):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        text = g.inner_text("body")
        if any(w in text for w in words):
            return text
        time.sleep(0.1)
    raise AssertionError(f"none of {words} in {seconds} s: {g.inner_text('body')[-800:]}")


def test_public(td, starter):
    with served(td, MOJOUI_PUBLIC=1, OMX_STARTER=starter, OMX_ROBOT_POOL=pool(td / "pool.parquet", SET)) as (url, p), page(url) as g:
        says(g, "8 episodes")
        says(g, "Put the red cube")  # (a clip to tap; its picture needs an AV1 decoder, which this machine may lack: OMX_E_NO_GPU)
        time.sleep(2)
        assert "Hugging Face cache" not in g.inner_text("body"), "its dataset wasn't opened"
        box = g.get_by_text("Put the red cube").first.bounding_box()
        g.mouse.click(box["x"] + 100, box["y"] - 100)  # (its picture)
        text = says(g, "Back to the pool")
        text = says(g, " ms")
        assert text.count("SO-100 ·") >= 7, text[-900:]  # (the seven others, best first)
        g.get_by_text("Pick", exact=True).first.click()
        text = says(g, "More like these (1)")
        assert "Export" not in text, "a visitor can write to this machine's disk: " + text[-600:]
        assert g.locator("[title*='LeRobot v3 dataset']").count() == 0
        print("  public: " + next(line for line in text.splitlines() if " ms" in line))


def local_set(folder):
    """The dataset as whole files of its own, outside the cache (the engine itself refuses links that lead out of a dataset)."""
    real = next((CACHE / ("datasets--" + SET.replace("/", "--")) / "snapshots").iterdir())
    for f in real.rglob("*"):
        if f.is_file():
            (folder / f.relative_to(real)).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(f, folder / f.relative_to(real))
    return folder


def pictures(g):
    """How many clips have a real picture (one not decoded is one flat colour)."""
    return g.evaluate("""[...document.querySelectorAll('img')].filter(i => {
        if (!i.complete || i.naturalWidth < 200) return false;
        const c = document.createElement('canvas'); c.width = i.naturalWidth; c.height = i.naturalHeight;
        const x = c.getContext('2d'); x.drawImage(i, 0, 0);
        const seen = new Set(new Uint32Array(x.getImageData(0, 0, c.width, c.height).data.buffer));
        return seen.size > 1000;
    }).length""")


def test_named(td, starter):
    """The name is a folder somebody can write to: everything in it would be mapped as it is."""
    mine = pool(td / "pool.parquet", str(local_set(td / "evil")))
    with served(td, MOJOUI_PUBLIC=1, OMX_STARTER=starter, OMX_ROBOT_POOL=mine, OMXCORE_PLUGIN_PATH=DAV1D) as (url, p), page(url) as g:
        says(g, "8 episodes")
        text = says(g, "Hugging Face cache")
        assert "OMX_E_NO_GPU" not in text and pictures(g) == 0, "a folder the pool named was opened: " + text[-600:]


def test_desktop(td, starter):
    """On your own computer a pool names your folders, wherever you keep them: its clips show, and its picks export."""
    if not (DAV1D / "libomx_dav1d.so").is_file():
        raise SystemExit(f"needs the engine's CPU decoder: bash plugins/dav1d/build.sh in omxcore's repo ({DAV1D})")
    mine = pool(td / "pool.parquet", str(local_set(td / "my-robot")))
    with served(td, OMX_ROBOT_POOL=mine, OMXCORE_PLUGIN_PATH=DAV1D) as (url, p), page(url) as g:
        says(g, "8 episodes")
        end = time.monotonic() + 40
        while pictures(g) == 0 and time.monotonic() < end:
            time.sleep(0.2)
        assert pictures(g) > 0 and "Hugging Face cache" not in g.inner_text("body"), "no clips: " + g.inner_text("body")[-600:]
        shown = pictures(g)
        g.get_by_text("Pick", exact=True).first.click()
        g.get_by_text("Export (1)").first.click()
        said = says(g, "Exported 1 episode", "Export failed")
        videos = list((td / "omxplorer-exports").rglob("*.mp4"))
        assert "Export failed" not in said and videos, said[-600:]
        print(f"  desktop: {shown} clip pictures from a folder outside the cache; 1 episode exported with {len(videos)} videos")


def test_upload(td, starter):
    """A visitor isn't offered their own pool in the public copy (the page takes a file only through a picker it shows)."""
    with served(td, MOJOUI_PUBLIC=1, OMX_STARTER=starter) as (url, p), page(url) as g:
        says(g, "Open file")
        assert "Robot search" not in g.inner_text("body"), "the way in is still there"


def test_server(td, starter):
    own = pool(td / "pool.parquet", SET)
    (td / "data").mkdir()
    for more in ({}, {"OMX_ROBOT_POOL": own}):
        with served(td, OMX_SERVER=1, OMX_ACCESS_KEY=KEY, OMX_DATA_DIR=td / "data", OMX_STATE_DIR=td / "state", **more) as (url, p), page(url, KEY) as g:
            if more:
                text = says(g, "Robot search isn't part of a team's server")
                assert "Couldn't" not in text and "VECTOR" not in text, text[-500:]
            else:
                says(g, "Open file")
                assert "Robot search" not in g.inner_text("body"), "the way in is still there"


def test_worker(td, starter):
    """The share links' process is the server's too, though it runs as a public copy."""
    with served(td, MOJOUI_PUBLIC=1, OMX_STARTER=starter, OMX_TABLE_MEMORY=1 << 30, OMX_ROBOT_POOL=pool(td / "pool.parquet", SET)) as (url, p), page(url) as g:
        says(g, "Robot search isn't part of a team's server")


if __name__ == "__main__":
    tests = {k.removeprefix("test_"): f for k, f in list(globals().items()) if k.startswith("test_") and callable(f)}
    if not INDEX.is_file() or not (CACHE / ("datasets--" + SET.replace("/", "--"))).is_dir():
        raise SystemExit("needs omxcore's index and " + SET + ": see the top of this file")
    for name in sys.argv[2:] or tests:
        with tempfile.TemporaryDirectory(dir=ROOT / "build/s2") as d:
            tests[name](Path(d), Path(sys.argv[1]).resolve())
        print(f"robot-{name}: ok", flush=True)
    print("ROBOT AWAY TESTS PASSED")
