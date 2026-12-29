"""LeRobot episodes where the person is at another machine than the app (a team's server, the public copy; review round 1 of L1): a dataset's folder
isn't opened, a table that names one gets no command and no path of this machine, and an episode's part of a video plays where it lies.
The web build's own module, no browser, CPU only; `here` is the control.
    pixi run python tests/test_lerobot_away.py [the web build] [here|server|public|shared …]"""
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
sys.path[:0] = [sys.argv[1]]
import mojoui_app as mod
tmp, mode = Path(sys.argv[2]), sys.argv[3]
away, wrong = mode != "here", []
def session():
    h = mod.new_session()
    mod.hosted(h, str(tmp / "docs"), int(mode in ("public", "shared")))
    mod.resize(h, 1600, 950)
    return h
nodes = lambda: json.loads(mod.view(h))
def named(name, text=False):
    return next((i for i, n in enumerate(nodes()) if n.get("text" if text else "name") == name), -1)
def until(is_so, what, seconds=6):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        mod.jobs(h)
        if is_so():
            return True
        time.sleep(0.05)
    wrong.append(what + ": " + " | ".join(t for n in nodes() for t in [str(n.get("text", ""))] if len(t) > 12)[-500:])
    return False
def check(ok, what):
    if not ok:
        wrong.append(what)

# a dataset's folder
h = session()
if mode != "shared":
    mod.open_path(h, str(tmp / "set"))
    if away:
        until(lambda: "open bags" in mod.view(h), "a dataset's folder: nothing said", 3)
        check(not list((tmp / "cache").rglob("*.parquet")), "a dataset's folder was read on the server")
    else:
        until(lambda: "4 rows" in mod.view(h), "the dataset didn't open")
mod.close(h)

# a table whose cells name a dataset on this machine, with more drops than a command line takes
h = session()
if mode != "shared":
    mod.open_path(h, str(tmp / "verdicts.csv"))
    if until(lambda: named("Create table", True) >= 0, "no import step"):
        mod.event(h, named("Create table", True), 0, "", 0)
    if until(lambda: named("hand-off") >= 0, "no Hand off"):
        mod.event(h, named("hand-off"), 0, "", 0)
        check((named("copy-lerobot") < 0) == away, "Copy LeRobot command " + ("offered" if away else "missing"))
        if named("copy-lerobot") >= 0:
            mod.event(h, named("copy-lerobot"), 0, "", 0)
        else:
            mod.event(h, named("export-episodes"), 0, "", 0)
        until(lambda: list((tmp / "docs").rglob("*.csv")) and "Exporting the episodes" not in mod.view(h), "nothing exported")
        files = [p for p in (tmp / "docs").rglob("*") if p.is_file()]
        configs = [p for p in files if p.suffix == ".json"]
        check(bool(configs) != away, f"config files: {[p.name for p in configs]}")
        told = "".join(p.read_bytes().decode("latin1") for p in files) + mod.view(h)
        check((str(tmp / "set") in told) != away, "this machine's folder " + ("told" if away else "not in the config"))
        if away:
            seen = " ".join(str(n.get("text", "")) for n in nodes())
            check(str(tmp) not in seen, "a path of this machine on screen")
mod.close(h)

# a story whose clips are parts of one video
h = session()
if mode == "shared":  # (a share link: these files and no others, by name)
    mod.set_allowed_paths(h, json.dumps([str(tmp / "story" / f) for f in ("story.json", "fleet.csv", "clips/all.mp4", "clips/list.mp4")]))
if until(lambda: named("Start it", True) >= 0, "no story on the Start screen"):
    mod.event(h, named("Start it", True), 0, "", 0)
    until(lambda: "plays episode 1" in mod.view(h) or "Clip not bundled" in mod.view(h), "the first episode doesn't play")
    until(lambda: "camera" in [n.get("text") for n in nodes()], "it says it plays, and its card isn't in sight", 3)
    check("Clip not bundled" not in mod.view(h), "a part of a video that is here: Clip not bundled")
    if until(lambda: named("grid") >= 0, "no sheet"):
        g = named("grid")
        for kind in (4, 5, 3):
            mod.gesture(h, g, kind, 200.0, 30 + 26 * 2 + 13.0, 0.0, 0.0, 0.0, 0.0)
        until(lambda: "plays episode 3" in mod.view(h), "episode 3 doesn't play")
        for kind in (4, 5, 3):
            mod.gesture(h, g, kind, 200.0, 30 + 26 * 3 + 13.0, 0.0, 0.0, 0.0, 0.0)
        until(lambda: "no local clip for 4" in mod.view(h) or (mode == "shared" and "plays episode 3" in mod.view(h)), "an episode whose video isn't here")
        check(bool(list((tmp / "cache").rglob("clips/*.mp4"))) != away, "clips cut: " + str(list((tmp / "cache").rglob("clips/*"))))
        def pick(episode):
            for kind in (4, 5, 3):
                mod.gesture(h, named("grid"), kind, 200.0, 30 + 26 * (episode - 1) + 13.0, 0.0, 0.0, 0.0, 0.0)
        # a video outside the story's folder, a part of it: a desktop's own choice, nobody's elsewhere
        pick(5)
        until(lambda: "plays episode 5" in mod.view(h) or (away and "row 5 " in mod.view(h)), "episode 5 isn't picked")
        plays = "plays episode 5" in mod.view(h)
        check(plays != away, "a video outside the starter " + ("plays" if plays else "doesn't play on its own desktop"))
        # an .mp4 that is a list of another file: neither it nor the other file plays
        pick(6)
        until(lambda: "row 6 " in mod.view(h), "episode 6 isn't picked")
        says = lambda: [n["a11y_name"] for n in nodes() if n.get("name") == "video" and "list.mp4" in n["a11y_name"]]
        until(lambda: not any(t.endswith("opening") for t in says()), "a list of another file never opens or fails")
        check(not any("playing" in t for t in says()), "a list of another file plays as a video: " + str(says()))
mod.close(h)
if wrong:
    sys.exit("\\n".join(["WRONG"] + wrong))
print("ok")
"""


def main():
    args = sys.argv[1:]
    sys.path[:0] = [str(ROOT / "tests")]
    from test_lerobot_hostile import film, v3

    modes = [("here", {}), ("server", {"OMX_SERVER": "1"}), ("public", {"MOJOUI_PUBLIC": "1"}), ("shared", {"MOJOUI_PUBLIC": "1"})]
    asked = [a for a in args if a in dict(modes)]
    web = Path(next((a for a in args if a not in asked), ROOT / "build/omxplorer/web")).resolve()
    wrong = []
    for mode, extra in [m for m in modes if m[0] in asked or not asked]:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
            t = Path(tmp)
            (t / "docs").mkdir()
            v3(t / "set")
            data = t / "set/data/chunk-000/file-000.parquet"
            data.parent.mkdir(parents=True)
            data.write_bytes(b"x")
            (t / "verdicts.csv").write_text("episode,verdict,data_file\n" + "".join(f"{k},{'keep' if k % 1000 == 0 else 'drop'},{data}\n" for k in range(30_000)))
            (t / "story/clips").mkdir(parents=True)
            film(t / "story/clips/all.mp4")
            film(t / "private.mp4")
            film(t / "story/clips/inside.mp4", "-vf", "scale=48:48")
            (t / "story/clips/list.mp4").write_text("ffconcat version 1.0\nfile inside.mp4\n")
            parts = [f"clips/all.mp4#t={k / 4},{k / 4 + 0.5}" for k in range(1, 4)] + ["clips/gone.mp4#t=0,1", f"{t}/private.mp4#t=0,1", "clips/list.mp4"]
            (t / "story/fleet.csv").write_text("episode,clip\n" + "".join(f'{k},"{part}"\n' for k, part in enumerate(parts, 1)))
            (t / "story/story.json").write_text(json.dumps({"title": "Parts", "start": "Start it", "lead": "", "sheet": "fleet.csv", "tables": [], "links": ["fleet.clip = camera.file"], "hero": "1", "steps": []}))
            env = {k: v for k, v in os.environ.items() if k not in ("OMX_SERVER", "MOJOUI_PUBLIC", "OMX_OPEN")}
            env.update(CUDA_VISIBLE_DEVICES="", OMX_CONFIG=f"{tmp}/config", XDG_DATA_HOME=f"{tmp}/data", XDG_CACHE_HOME=f"{tmp}/cache", OMX_STARTER=f"{tmp}/story", **extra)
            r = subprocess.run([sys.executable, "-c", CHILD, str(web), tmp, mode], env=env, capture_output=True, text=True, timeout=120)
            print(f"lerobot-away-{mode}: {'ok' if r.returncode == 0 else r.stderr[-2500:]}", flush=True)
            if r.returncode != 0:
                wrong.append(mode)
    if wrong:
        sys.exit("lerobot away: failed: " + ", ".join(wrong))
    print("lerobot away: ok")


if __name__ == "__main__":
    main()
