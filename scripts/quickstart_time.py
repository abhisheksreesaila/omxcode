"""Times docs/quickstart.md, followed literally in a fresh checkout (goal 106 M5; run by docs/goals/106-check.py):

    pixi run python scripts/quickstart_time.py            # the timed path: a clone of HEAD to a generated card on screen
    pixi run python scripts/quickstart_time.py --web      # then the doc's web commands too (not part of the timed bar)
    pixi run python scripts/quickstart_time.py --cold     # only: a cold `pixi install` (empty package cache), timed apart
    pixi run python scripts/quickstart_time.py --keep     # keep the checkout's environment afterwards

The commands are not written here: they are read from the doc's ```bash blocks whose first line is `# quickstart: <step>`
(clone, install, agent, build, run; web-build, web-run), so the doc and this script can't drift. Each block runs as the doc
says, in order, with these differences, each printed as it happens:
  - clone: the GitHub URL is replaced by this repository and the folder name the URL gives (`<repo> omxcode`): its
    committed HEAD, so uncommitted changes are not in the checkout;
  - install: pixi's package cache is already filled (this machine installed the environment once), so `pixi install`
    links the packages into the checkout's own new environment instead of downloading them; the cold install, with an
    empty cache, is `--cold`, timed apart (D-10639). (A .pixi link to this repository's environment, as the owner's
    worktrees have, was refused by pixi here: "the environment directory has moved", D-10640);
  - agent: started in the background, as "leave it running in its own terminal" asks, and stopped at the end;
  - build: Mojo's compile cache (~/.cache/modular) starts empty, as on a machine that never built an app here: a warm
    one, filled by earlier builds of the same sources, makes the build ~2.6× faster and would flatter the number (D-10641);
  - run: on a headless display with MOJOUI_TEST steps standing in for the person (type the message, Send, wait, read the
    screen back, a screenshot), and an empty $OMX_DATA so no earlier chat opens.
The card counts as on screen only from what the running app reports: the PriceTag views' boxes (`tags:own:`, D-10617),
inside the window, and the card's words in the chat's transcript (`words:chat-transcript`, D-10637).
Every block runs in a clean shell: this script's own `pixi run` activation (PIXI_*, CONDA_*, the environment's PATH and
the variables pointing into it) is taken out first, as a new terminal would be. The checkout's environment is removed at
the end (--keep keeps it).
Prints each step's seconds and `QUICKSTART card_on_screen=true|false`; writes build/g106/m5.json; exits 0 only when true.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / "docs" / "quickstart.md"
OUT = ROOT / "build" / "g106"
BLOCK = re.compile(r"```bash\n# quickstart: ([\w-]+)[^\n]*\n(.*?)```", re.S)
REPO_URL = re.compile(r"https://github\.com/\S+?/omxcode(\.git)?\b")
TAG = re.compile(r"^TAG: own:(\S+) (-?\d+),(-?\d+) (\d+)x(\d+)$", re.M)
WORDS = re.compile(r"^WORDS: chat-transcript = (.*)$", re.M)
MESSAGE = "Plan a day in Lisbon"
CARD_WORDS = ["A day in Lisbon", "Tram 28, day pass", "€6.40"]  # (what scripts/agui_agent.py's `start` scenario sends)


def blocks():
    """{step: the block's commands} from the doc, in the doc's order."""
    found = {}
    for step, body in BLOCK.findall(DOC.read_text()):
        if step in found:
            sys.exit(f"docs/quickstart.md has two `# quickstart: {step}` blocks")
        found[step] = body.strip()
    return found


def say(*a):
    print(*a, flush=True)


def sh(cmd, cwd, timeout, env=None, step=""):
    """Runs a block as bash in `cwd`; its output is echoed after it ends (the last lines). Fails the run on a non-zero exit."""
    started = time.time()
    try:
        r = subprocess.run(["bash", "-euo", "pipefail", "-c", cmd], cwd=cwd, capture_output=True, text=True, timeout=timeout,
                           env=dict(clean_env(), **(env or {})))
    except subprocess.TimeoutExpired as e:
        say(((e.stdout or b"").decode() if isinstance(e.stdout, bytes) else (e.stdout or ""))[-2000:])
        sys.exit(f"{step}: timed out after {timeout} s")
    took = time.time() - started
    out = r.stdout + r.stderr
    if r.returncode != 0:
        say(out[-3000:])
        sys.exit(f"{step}: exit {r.returncode}")
    return out, took


def clean_env():
    """os.environ without this script's pixi activation: what a new terminal has (pixi itself still on PATH)."""
    envs = str(ROOT / ".pixi")
    real = str((ROOT / ".pixi").resolve())
    inside = lambda v: envs in v or real in v
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("PIXI_", "CONDA_", "_CONDA")) and (k == "PATH" or not inside(v))}
    env["PATH"] = os.pathsep.join(p for p in os.environ.get("PATH", "").split(os.pathsep) if p and not inside(p))
    return env


def fresh_dir(kind):
    d = OUT / f"{kind}-{time.strftime('%Y%m%d-%H%M%S')}"
    d.mkdir(parents=True)
    return d


def clone(b, base):
    """The doc's clone block, from this repository instead of GitHub; returns the checkout (the block's last `cd`)."""
    cmd = REPO_URL.sub(f"{ROOT} omxcode", b["clone"])  # (the folder name the URL would give: `cd omxcode` still works)
    if cmd == b["clone"]:
        sys.exit("the clone block names no github.com/…/omxcode URL to replace")
    say(f"clone: `{b['clone']}` with the URL replaced by `{ROOT} omxcode` (HEAD {head()})")
    dirty = subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    if dirty:
        say(f"clone: note: {len(dirty.splitlines())} uncommitted change(s) here are NOT in the checkout")
    _, took = sh(cmd + f"\npwd > '{base}/checkout.txt'", base, 300, step="clone")
    return Path((base / "checkout.txt").read_text().strip()), took


def head():
    return subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def start_agent(b, checkout, log):
    """The agent block in the background (its own process group); returns (process, seconds until it said its URL)."""
    started = time.time()
    f = open(log, "w")
    p = subprocess.Popen(["bash", "-c", "exec " + b["agent"]], cwd=checkout, stdout=f, stderr=subprocess.STDOUT, start_new_session=True,
                         env=clean_env())
    while time.time() - started < 180:
        text = log.read_text()
        if re.search(r"AG-UI agent \(\w+\) at http://\S+", text):
            return p, time.time() - started
        if p.poll() is not None:
            sys.exit("agent: exited before it was ready:\n" + text[-2000:])
        time.sleep(0.1)
    stop(p)
    sys.exit("agent: not ready in 180 s:\n" + log.read_text()[-2000:])


def stop(p):
    if p and p.poll() is None:
        try:
            os.killpg(p.pid, signal.SIGTERM)
            p.wait(timeout=10)
        except (ProcessLookupError, subprocess.TimeoutExpired):
            os.killpg(p.pid, signal.SIGKILL)


def judge(out, shot):
    """(card_on_screen, why): the PriceTag boxes the app reported, inside its window, and the card's words in its transcript."""
    boxes = [(m.group(1), [int(m.group(i)) for i in range(2, 6)]) for m in TAG.finditer(out)]
    tags = [b for name, b in boxes if name == "PriceTag"]
    said = " | ".join(WORDS.findall(out))
    why = []
    if len(tags) < 3:
        why.append(f"{len(tags)} PriceTag boxes on screen (3 sent)")
    if not shot.exists():
        why.append("no screenshot")
    else:
        from PIL import Image
        im = Image.open(shot)
        w, h = im.size
        for x, y, bw, bh in tags:
            if bw <= 0 or bh <= 0 or x < 0 or y < 0 or x + bw > w or y + bh > h:
                why.append(f"a PriceTag box {[x, y, bw, bh]} isn't inside the {w}x{h} window")
            else:
                colours = im.convert("RGB").crop((x, y, x + bw, y + bh)).getcolors(1 << 16)
                if colours is not None and len(colours) < 3:
                    why.append(f"the PriceTag box {[x, y, bw, bh]} is blank in the screenshot")
    for w_ in CARD_WORDS:
        if w_ not in said:
            why.append(f"the transcript doesn't show {w_!r}")
    return not why, "; ".join(why), [b for _, b in boxes], said


def cold():
    """A cold `pixi install`: a fresh clone, no shared environment, an empty package cache. Timed apart (not the 5-minute bar)."""
    b = blocks()
    base = fresh_dir("quickstart-cold")
    checkout, _ = clone(b, base)
    cache = base / "pixi-cache"
    say(f"install (cold): `{b['install']}` with an empty package cache ({cache})")
    _, took = sh(b["install"], checkout, 3600, env={"PIXI_CACHE_DIR": str(cache), "RATTLER_CACHE_DIR": str(cache), "UV_CACHE_DIR": str(cache / "uv")}, step="install")
    du = lambda path: subprocess.run(["du", "-sh", str(path)], capture_output=True, text=True).stdout.split("\t")[0]  # (one path each: du counts a hard link once per call)
    pkgs = sum(1 for d in cache.rglob("info/index.json"))
    say(f"STEP install_cold {took:.1f} s (environment {du(checkout / '.pixi')}; the cache it filled {du(cache)}, {pkgs} conda packages unpacked)")
    shutil.rmtree(base, ignore_errors=True)
    say("(the cold checkout, its environment and its cache were removed)")


def main(argv):
    if "--cold" in argv:
        return cold()
    b = blocks()
    for need in ["clone", "install", "agent", "build", "run"]:
        if need not in b:
            sys.exit(f"docs/quickstart.md has no `# quickstart: {need}` block")
    t0 = time.time()
    times = {}
    base = fresh_dir("quickstart")
    checkout, times["clone"] = clone(b, base)
    say(f"STEP clone {times['clone']:.1f} s -> {checkout}")

    say("install: pixi's package cache is already filled on this machine: the packages are linked, not downloaded (D-10639)")
    _, times["install"] = sh(b["install"], checkout, 600, step="install")
    say(f"STEP install {times['install']:.1f} s  (`{b['install']}`)")

    agent = None
    try:
        agent, times["agent"] = start_agent(b, checkout, base / "agent.log")
        say(f"STEP agent {times['agent']:.1f} s  (`{b['agent']}`, left running)")

        cold_mojo = {"XDG_CACHE_HOME": str(base / "cache")}  # (Mojo's compile cache starts empty, as on a machine that never built an app: D-10641)
        say(f"build: Mojo's compile cache starts empty (XDG_CACHE_HOME={base / 'cache'})")
        out, times["build"] = sh(b["build"], checkout, 900, env=cold_mojo, step="build")
        say(f"STEP build {times['build']:.1f} s  (`{b['build']}`)")

        sys.path.insert(0, str(ROOT / "scripts"))
        import headless
        headless.ensure()
        shot = base / "quickstart-gtk.png"
        steps = (f"type:Message={MESSAGE};tap:Send;pause:4000;tags:own:;words:chat-transcript;shot:{shot}")
        data = base / "data"
        data.mkdir()
        say(f"run: `{b['run']}` on a headless display, MOJOUI_TEST={steps}")
        out, times["run"] = sh(b["run"], checkout, 300, env={"MOJOUI_TEST": steps, "OMX_DATA": str(data)}, step="run")
        if "CRITICAL" in out or "TEST: " in out:
            say(out[-2000:])
            sys.exit("run: a GTK error or a test step that didn't apply")
        ok, why, boxes, said = judge(out, shot)
        say(f"STEP run {times['run']:.1f} s  (PriceTag boxes {boxes}; transcript {said[:200]!r})")

        if "--web" in argv and "web-build" in b and "web-run" in b:
            _, times["web-build"] = sh(b["web-build"], checkout, 900, env=cold_mojo, step="web-build")
            say(f"STEP web-build {times['web-build']:.1f} s  (`{b['web-build']}`)")
            web_ok = web(b, checkout, base)
            ok = ok and web_ok
    finally:
        stop(agent)
        if "--keep" not in argv:
            shutil.rmtree(checkout / ".pixi", ignore_errors=True)
    total = sum(v for k, v in times.items() if not k.startswith("web"))
    say(f"TOTAL {total:.1f} s for the timed path (clone, install, agent, build, run); {time.time() - t0:.1f} s with this script's own work")
    res = {"head": head(), "checkout": str(checkout), "seconds": {k: round(v, 1) for k, v in times.items()}, "total": round(total, 1),
           "card_on_screen": ok, "why_not": why, "boxes": boxes, "shot": str(shot)}
    (OUT / "m5.json").write_text(json.dumps(res, indent=1) + "\n")
    if ok:
        shutil.copy(shot, OUT / "m5-gtk.png")
    else:
        say("not on screen: " + why)
    say(f"QUICKSTART card_on_screen={'true' if ok else 'false'}")
    return 0 if ok else 1


def web(b, checkout, base):
    """The doc's web-run block against the same agent, in headless Chromium (scripts/drive.py's runner: it starts the host
    itself from the block's module folder, on a free port), with the same steps; True when the card is on the page."""
    m = re.search(r"mojoui/hosts/web\.py\s+(\S+)", b["web-run"])
    if not m:
        say("web: the web-run block doesn't start mojoui/hosts/web.py")
        return False
    sys.path.insert(0, str(ROOT / "scripts"))
    import drive
    shot = base / "quickstart-web.png"
    steps = f"type:Message={MESSAGE};tap:Send;pause:4000;tags:own:;words:chat-transcript;shot:{shot}"
    data = base / "web-data"
    data.mkdir()
    started = time.time()
    r, out = drive.web_run(checkout / m.group(1), steps, env={"OMX_DATA": str(data)})
    ok, why, boxes, _ = judge(out, shot) if r.returncode == 0 else (False, out[-1500:], [], "")
    say(f"STEP web-run {time.time() - started:.1f} s  (PriceTag boxes {boxes}){'' if ok else ' FAILED: ' + why}")
    if ok:
        shutil.copy(shot, OUT / "m5-web.png")
    return ok


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
