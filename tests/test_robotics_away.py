"""omxplorer for robotics where the person is at another machine than the app (the public copy; a team's server): no way
to open bags there (a fleet costs hours and is written beside the bags), and Export rows hands over both files in one
folder, which the host sends as a zip. The web build's own module, no browser, CPU only.
    pixi run python tests/test_robotics_away.py [the web build]"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CHILD = """
import json, sys, time
from pathlib import Path
sys.path[:0] = [sys.argv[1], sys.argv[2]]
import mojoui_app as mod
from test_handoff import read_export
tmp, public, away = Path(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
h = mod.new_session()
mod.hosted(h, str(tmp / "docs"), public)
nodes = lambda: json.loads(mod.view(h))
named = lambda name: next((i for i, n in enumerate(nodes()) if n.get("name") == name), -1)
assert (named("open-bags") < 0) == bool(away), "the Start screen's Open robot bags"
if away:
    mod.open_path(h, str(tmp / "bags"))
    for _ in range(20):
        mod.jobs(h)
        time.sleep(0.05)
    assert not (tmp / "bags/fleet").exists(), "a fleet was written on the server"
    assert "open bags" in mod.view(h), "nothing said"
mod.open_path(h, str(tmp / "moments.csv"))
create = lambda: next((i for i, n in enumerate(nodes()) if n.get("text") == "Create table"), -1)
for _ in range(100):
    if create() >= 0:
        break
    mod.jobs(h)
    time.sleep(0.05)
mod.event(h, create(), 0, "", 0)
for _ in range(100):
    if named("hand-off") >= 0:
        break
    mod.jobs(h)
    time.sleep(0.05)
assert named("hand-off") >= 0, [n["text"] for n in nodes() if n.get("text")][:60]
assert (named("open-bags-tool") < 0) or not away, "the ribbon's Bags"
mod.event(h, named("hand-off"), 0, "", 0)
mod.event(h, named("export-rows"), 0, "", 0)
got = ""
for _ in range(100):
    mod.jobs(h)
    got = mod.take_download(h)
    if got or "Exported 3 rows" in mod.view(h):
        break
    time.sleep(0.05)
seen = mod.view(h)
assert "Exported " in seen, [n["text"] for n in nodes() if n.get("text")][:90]
said = next(t for n in nodes() for t in [str(n.get("text", ""))] if t.startswith("Exported "))
assert str(tmp) not in said, said
if away:
    files = sorted(p.name for p in Path(got).iterdir())
    assert len(files) == 2 and files[0].endswith(".parquet") and files[1].endswith(".windows.json"), files
    assert "downloading as one file" in said, said
else:
    assert got == "", got
df, w = read_export(next((tmp / "docs").rglob("*.parquet")))
assert df.height == 3 and len(w["windows"]) == 3, df
mod.close(h)
print("ok:", said)
"""


def main():
    web = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/omxplorer/web").resolve()
    for mode, extra, public, away in [("here", {}, 0, 0), ("server", {"OMX_SERVER": "1"}, 0, 1), ("public", {"MOJOUI_PUBLIC": "1"}, 1, 1)]:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
            t = Path(tmp)
            (t / "docs").mkdir()
            (t / "bags/walk").mkdir(parents=True)
            (t / "bags/walk/walk_0.mcap").write_bytes(b"x")
            (t / "moments.csv").write_text("run,t,t_ns,bag_file\n" + "".join(f"walk,{k / 10},{1709296496123456789 + k},/data/walk_0.mcap\n" for k in range(3)))
            env = {k: v for k, v in os.environ.items() if k not in ("OMX_SERVER", "MOJOUI_PUBLIC", "OMX_OPEN", "OMX_STARTER")}
            env.update(CUDA_VISIBLE_DEVICES="", OMX_CONFIG=f"{tmp}/config", XDG_DATA_HOME=f"{tmp}/data", **extra)
            r = subprocess.run([sys.executable, "-c", CHILD, str(web), str(ROOT / "tests"), tmp, str(public), str(away)], env=env, capture_output=True, text=True, timeout=60)
            assert r.returncode == 0, f"{mode}:\n{r.stdout[-1500:]}\n{r.stderr[-1500:]}"
            print(f"away-{mode}: {r.stdout.strip().splitlines()[-1]}", flush=True)
    print("robotics away: ok")


if __name__ == "__main__":
    main()
