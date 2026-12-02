"""Milestone checker for goal 104 (docs/goals/104.md): text and lines as crisp as the best.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 104 [M0 … M5]

M0  base numbers from the untouched base (docs/goals/104/base.json, base-mac.json, base79.json), corpus tools run.
M1  the corpus (docs/goals/104/textcorpus.py) by fonttext's CPU path, the CPU executor and GL against Chromium on Linux.
M2  the corpus at 1x and 2x on the M4 (CPU path, CPU executor, Metal) against Chrome there; quarter-pixel glyphs.
M3  Scene.crisp: tests/test_crisp.mojo (CPU executor and GL), the Mac's Metal half; datagrid opts in.
M4  goal 79's M1 and its M2-M4 scores against base79; renderer and text tests; goal 80's scenes against the base; the Mac's tests.
M5  before/after crops from real windows (docs/goals/104/look/), the other family's review PASS (docs/goals/104/review.md).

Machine rules: GPU parts only when scripts/gpu-free says the machine is free (else BLOCKED); Mac parts through scripts/mac104
(the Mac lock, ~/omxcode-g104 there; exit 75 = unreachable → BLOCKED); windows on the hidden test screen only.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g104"
DOCS = ROOT / "docs" / "goals" / "104"
BASE_REV = "f8a6d2ce"
HALF = 0.5          # M1: each path's corpus mean ≤ HALF × the base's
CELL_SLACK = 1.0    # M1/M2: no cell (M1) worse than the base's by more than this, in levels
INK_OFF = 0.02      # M1: mean |1 − our ink / Chromium's| per polarity
MAC_BAR = 0.8       # M2: each Mac path's mean ≤ MAC_BAR × the Mac base's
QUARTER = (0.25, 0.08)  # M2: ink moves 0.25 ± 0.08 device px per quarter-pixel shift
REGION_DROP = 0.005  # M4: no goal 79 score lower than base79's by more than this
TEXT_STEPS = [1, 4, 8]  # M4: goal 79's text-smoothing steps (D-7936): higher than at the base
RACE_MAX = 1.03     # M4: goal 80's text scenes, now / base


def run(cmd, timeout=3600, env=None):
    try:
        return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(cmd, 124, "", f"timeout after {timeout}s")


def tail(s, n=300):
    s = (s or "").strip()
    return s[-n:]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


TC = load("textcorpus", DOCS / "textcorpus.py")


def gpu_free():
    r = run(["scripts/gpu-free"], 60)
    return None if r.returncode == 0 else ("GPU busy: " + tail(r.stdout + r.stderr, 200))


def need(pairs):
    bad = [why for ok, why in pairs if not ok]
    return ("FAIL", "; ".join(bad)) if bad else ("PASS", "; ".join(why for _, why in pairs))


def build(src, exe, extra=()):
    r = run(["pixi", "run", "mojo", "build", "-O3", "-I", ".", "-I", "docs/goals/104", *extra, src, "-o", str(exe)], 1800)
    return None if r.returncode == 0 else f"build {src}: " + tail(r.stdout + r.stderr, 500)


def corpus(mode, outdir):
    """Our pictures of every cell by one path (cpu, gpu2d: build/g104/corpus; gl: build/g104/corpus_gl)."""
    TC.spec()
    outdir.mkdir(parents=True, exist_ok=True)
    for p in outdir.glob("*.png"):
        p.unlink()
    exe = OUT / ("corpus_gl" if mode == "gl" else "corpus")
    err = build(f"docs/goals/104/{exe.name}.mojo", exe)
    if err:
        return err
    r = run([str(exe), mode, str(OUT / "corpus.tsv"), str(outdir)], 1800)
    return None if r.returncode == 0 else f"corpus {mode}: " + tail(r.stdout + r.stderr)


def chrome_refs():
    ref = OUT / "chrome"
    if not (ref / "chrome.txt").exists() or len(list(ref.glob("*.png"))) < len(TC.cells()):
        TC.chrome(ref)
    return ref


def compare(now, base, label, bar, slack=None):
    """Bars shared by M1 and M2: the mean against bar × base's, every face and scale group lower, cells within slack."""
    out = [(now["mean"] is not None and now["scored"] == base["scored"], f"{label}: {now['scored']} of {base['scored']} cells scored"),
           (now["mean"] is not None and now["mean"] <= bar * base["mean"], f"{label}: mean {now['mean']} vs base {base['mean']} (bar ≤ {bar * base['mean']:.3f})")]
    for key in ("face", "scale"):
        worse = [g for g, v in now["by"][key].items() if g in base["by"][key] and v >= base["by"][key][g]]
        out.append((not worse, f"{label}: every {key} lower than the base" if not worse else f"{label}: {key} not lower: {worse}"))
    if slack is not None:
        worse = [(c, base["cell"][c], v) for c, v in now["cell"].items() if v is not None and base["cell"].get(c) is not None and v > base["cell"][c] + slack]
        out.append((not worse, f"{label}: no cell worse than the base by > {slack}" if not worse else f"{label}: {len(worse)} cells worse, e.g. {worse[:3]}"))
    return out


# ---------------------------------------------------------------- M0

def m0():
    probs = []
    r = run(["git", "merge-base", "--is-ancestor", BASE_REV, "HEAD"], 60)
    if r.returncode:
        probs.append(f"{BASE_REV} isn't under HEAD")
    b = DOCS / "base.json"
    if not b.exists():
        probs.append("docs/goals/104/base.json missing")
    else:
        j = json.loads(b.read_text())
        for k in ("cpu", "gpu2d", "chromium"):
            if k not in j:
                probs.append(f"base.json has no {k}")
        if j.get("rev") != BASE_REV:
            probs.append(f"base.json made at {j.get('rev')}, not {BASE_REV}")
    for name, keys in (("base-mac.json", ("cpu", "gpu2d", "metal", "chrome")), ("base79.json", ("m2", "m3", "m4"))):
        p = DOCS / name
        if not p.exists():
            probs.append(f"docs/goals/104/{name} missing")
        else:
            j = json.loads(p.read_text())
            probs += [f"{name} has no {k}" for k in keys if k not in j]
    for t in ("textcorpus.py", "corpus.mojo"):
        if not (DOCS / t).exists():
            probs.append(f"docs/goals/104/{t} missing")
    if probs:
        return "FAIL", "; ".join(probs)
    return "PASS", f"base {BASE_REV}: corpus, Mac corpus and goal 79's scores recorded"


# ---------------------------------------------------------------- M1

def m1():
    why = gpu_free()
    if why:
        return "BLOCKED", why
    base = json.loads((DOCS / "base.json").read_text())
    ref = chrome_refs()
    pairs = []
    for mode in ("cpu", "gpu2d", "gl"):
        d = OUT / f"now-{mode}"
        err = corpus(mode, d)
        if err:
            return "FAIL", err
        now = TC.score(d, ref, OUT / f"now-{mode}.json")
        b = base["gpu2d"] if mode == "gl" else base[mode]  # (the base's GL matched its CPU executor: test_gpu2d_gl)
        pairs += compare(now, b, mode, HALF, CELL_SLACK)
        for pol, v in now["ink_off"].items():
            pairs.append((v is not None and v <= INK_OFF, f"{mode}: ink {pol} off by {v} (≤ {INK_OFF})"))
    return need(pairs)


# ---------------------------------------------------------------- M2

def mac(what, timeout=5400):
    r = run(["scripts/mac104", what], timeout)
    if r.returncode == 75 or "UNREACHABLE" in r.stdout:
        return None, "Mac unreachable: " + tail(r.stdout + r.stderr, 200)
    return r, None


def facts(text):
    return {m.group(1): m.group(2) for m in re.finditer(r"^FACT (\S+) (.*)$", text, re.M)}


def m2():
    base = json.loads((DOCS / "base-mac.json").read_text())
    r, why = mac("corpus")
    if why:
        return "BLOCKED", why
    if r.returncode:
        return "FAIL", "scripts/mac104 corpus: " + tail(r.stdout + r.stderr)
    f = facts(r.stdout)
    back = Path(f.get("dir", "/nonexistent"))
    if not back.exists():
        return "FAIL", "the Mac's pictures didn't come back: " + tail(r.stdout)
    pairs = []
    for mode in ("cpu", "gpu2d", "metal"):
        now = TC.score(back / mode, back / "chrome", OUT / f"mac-{mode}.json", scales=(1.0, 2.0))
        pairs += compare(now, base[mode], "mac " + mode, MAC_BAR)
    steps = [float(x) for x in f.get("quarter_steps", "").split(",") if x]
    chrome_steps = [float(x) for x in f.get("quarter_steps_chrome", "").split(",") if x]
    ok = len(steps) >= 3 and all(abs(s - QUARTER[0]) <= QUARTER[1] for s in steps)
    pairs.append((ok, f"quarter-pixel shifts move our ink by {steps} px (Chrome's: {chrome_steps})"))
    return need(pairs)


# ---------------------------------------------------------------- M3

def m3():
    why = gpu_free()
    if why:
        return "BLOCKED", why
    pairs = []
    if not (ROOT / "tests/test_crisp.mojo").exists():
        return "FAIL", "tests/test_crisp.mojo missing"
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_crisp.mojo"], 1800)
    pairs.append((r.returncode == 0 and "crisp: ok" in r.stdout, "test_crisp (CPU executor, GL): " + tail(r.stdout + r.stderr, 400)))
    grid = (ROOT / "mojoui/datagrid.mojo").read_text()
    pairs.append((".crisp(True)" in grid, "datagrid draws its grid crisp" if ".crisp(True)" in grid else "datagrid doesn't call crisp(True)"))
    r, why = mac("crisp")
    if why:
        return "BLOCKED", why
    pairs.append((r.returncode == 0 and "crisp metal: ok" in r.stdout, "Metal on the M4: " + tail(r.stdout + r.stderr, 300)))
    return need(pairs)


# ---------------------------------------------------------------- M4

def g79():
    m = load("check_g79", ROOT / "docs/goals/79-check.py")
    return m


def scores79(G):
    """Goal 79's M2/M3 screens (whole-frame SSIM against the web's) and M4 steps (region SSIM after the step), from the
    shots its m2/m3/m4 just made."""
    import numpy as np  # noqa: F401 (79's helpers need it)
    out = {"m2": {}, "m3": {}, "m4": {}}
    for key, screens in (("m2", G.M2_SCREENS), ("m3", G.M3_SCREENS)):
        for s in screens:
            nat, ref = G.OUT / "native" / f"{s}.png", G.REF / f"{s}.png"
            out[key][s] = round(G.ssim(G.grey(nat), G.grey(ref)), 4) if nat.exists() and ref.exists() else None
    steps = json.loads((ROOT / "docs/goals/79/steps.json").read_text())["steps"]
    for i, _, d in G.region_verdicts(steps, G.OUT / "m4" / "web", G.OUT / "m4" / "native"):
        m = re.search(r"after ([\d.]+)", d)
        out["m4"][str(i)] = float(m.group(1)) if m else None
    return out


def run79():
    """Goal 79's M1-M4 on this tree: (verdicts, scores)."""
    G = g79()
    verdicts = {}
    for k in ("m1", "m2", "m3", "m4"):
        try:
            verdicts[k] = getattr(G, k)()
        except Exception as e:  # (a crash in 79's checker is a failure here, said)
            verdicts[k] = ("FAIL", f"{type(e).__name__}: {e}")
    return verdicts, scores79(G)


TESTS = ["tests/test_gpu2d.mojo", "tests/test_gpu2d_gl.mojo", "tests/test_gpu2d_tiles.mojo", "tests/test_gpu2d_cull.mojo", "tests/test_cpu_reference.mojo",
         "tests/test_fonttext.mojo", "tests/test_textfast.mojo", "tests/test_text.mojo", "tests/test_glyphwarm.mojo", "tests/test_scene.mojo"]


def race():
    """Goal 80's held-out A/B (the card held awake, a scene a process, base and now alternated) on its text scenes."""
    g = load("g80", ROOT / "docs/goals/80-check.py")
    g.BASE_REV = g.HELD_REV = BASE_REV
    g.HELD = ["text", "scroll", "list", "document", "canvas"]
    g.OUT = OUT / "race"
    g.OMX = g.OUT / "omxbench"
    g.DOCS = DOCS
    g.OUT.mkdir(parents=True, exist_ok=True)
    base, now, err = g.held_ab()
    if err:
        return None, err
    worst = []
    for s in g.HELD:
        for k in ("frame_med", "gpu_med"):
            worst.append((round(now[s][k] / max(base[s][k], 1e-9), 3), f"{s} {k}"))
    return max(worst), None


def m4():
    why = gpu_free()
    if why:
        return "BLOCKED", why
    pairs = []
    verdicts, sc = run79()
    (OUT / "now79.json").write_text(json.dumps({"verdicts": verdicts, **sc}, indent=1))
    pairs.append((verdicts["m1"][0] == "PASS", "goal 79 M1: " + " ".join(verdicts["m1"])[:200]))
    base = json.loads((DOCS / "base79.json").read_text())
    drops = []
    for key in ("m2", "m3", "m4"):
        for name, b in base[key].items():
            v = sc[key].get(name)
            if b is not None and (v is None or v < b - REGION_DROP):
                drops.append(f"{key} {name} {b} → {v}")
    pairs.append((not drops, "goal 79's scores none lower than at the base" if not drops else "lower than the base: " + "; ".join(drops[:6])))
    flat = [i for i in TEXT_STEPS if base["m4"].get(str(i)) is not None and not (sc["m4"].get(str(i)) or 0) > base["m4"][str(i)]]
    pairs.append((not flat, f"text steps {TEXT_STEPS} higher: " + ", ".join(f"{i}: {base['m4'].get(str(i))} → {sc['m4'].get(str(i))}" for i in TEXT_STEPS)))
    failed = []
    for t in TESTS:
        if t.endswith("test_glyphwarm.mojo"):  # (two processes: "make" saves what the "warm" run reads, D-10409)
            r = run(["env", "GW_MODE=make", "pixi", "run", "mojo", "run", "-I", ".", "-I", "vendor", t], 3600)
            if r.returncode:
                failed.append(f"{t} (make): {tail(r.stdout + r.stderr, 160)}")
                continue
        r = run(["pixi", "run", "mojo", "run", "-I", ".", "-I", "vendor", t], 3600)
        if r.returncode:
            failed.append(f"{t}: {tail(r.stdout + r.stderr, 160)}")
    pairs.append((not failed, f"{len(TESTS)} renderer and text tests pass" if not failed else "; ".join(failed)))
    w, err = race()
    pairs.append((err is None and w[0] <= RACE_MAX, f"goal 80's text scenes: worst {w}" if err is None else "race: " + err))
    r, why = mac("tests")
    if why:
        return "BLOCKED", why
    pairs.append((r.returncode == 0 and "mac tests: ok" in r.stdout, "the Mac's Metal tests: " + tail(r.stdout, 300)))
    return need(pairs)


# ---------------------------------------------------------------- M5

LOOKS = ["pnote-linux", "pnote-night-linux", "grid-linux", "pnote-mac", "grid-mac"]


def m5():
    look = DOCS / "look"
    missing = [f"{n}-{w}.png" for n in LOOKS for w in ("before", "after") if not (look / f"{n}-{w}.png").exists()]
    pairs = [(not missing, "before/after crops from real windows" if not missing else f"missing {missing}")]
    rv = DOCS / "review.md"
    text = rv.read_text() if rv.exists() else ""
    ok = bool(re.search(r"^Verdict: PASS", text, re.M)) and bool(re.search(r"^Reviewer: .*(Gemini|Neon|Carbon)", text, re.M))
    pairs.append((ok, "the other family's review: PASS" if ok else "docs/goals/104/review.md has no 'Reviewer: <Gemini model>' and 'Verdict: PASS'"))
    return need(pairs)


ALL = {f"M{i}": globals()[f"m{i}"] for i in range(0, 6)}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    bad = False
    for k in (sys.argv[1:] or list(ALL)):
        s, why = ALL[k]()
        bad |= s == "FAIL"
        print(f"{k}: {s}  {why}", flush=True)
    sys.exit(1 if bad else 0)
