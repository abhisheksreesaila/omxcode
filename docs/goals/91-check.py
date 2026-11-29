"""Milestone checker for goal 91 (docs/goals/91.md): Android wears the theme (trips styled on Android).
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 91 [M1 M2 M3 M4 M5]      (pixi run python docs/goals/91-check.py …; default: all)

  M1  the Android host paints a theme (source facts), trips/hello/phonecheck build for android, the APK carries the fonts
  M2  trips on the emulator in light: page, pass, main action, no icon names as words, title at the left, tab icons, flow
  M3  trips on the emulator in dark: page, pass, action, words lighter than the page
  M4  nothing older broke: goal 84 M4A, goal 90 M3A, goal 88 M1
  M5  report with a review's PASS, EXPERIMENTS.md, decisions D-9401…, components.md current

Written from docs/goals/91.md before any milestone was judged; never edited to make one pass (add, don't weaken).
An emulator another run started is BLOCKED (not disturbed), never a PASS. G91_NOBUILD=1 reuses fresh builds.
"""
import importlib.util
import os
import re
import subprocess
import sys
import time
import zipfile
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


g88 = _load("g88", ROOT / "docs/goals/88-check.py")
g84 = g88.g84
run, tail, small = g84.run, g84.tail, g84.small
sys.path.insert(0, str(ROOT / "scripts"))

OUT = ROOT / "build" / "g91"
SHOTS = ROOT / "docs" / "goals" / "91"
BASE = "9114b428"
PKG = "dev.mojoui.trips"
TAB_NAMES = ["Today", "Plan", "Map", "Pack"]

# ---- the bars, from docs/goals/91.md (tokens from themes/gitaway_v2.mojo) ----
PAGE = {False: (0xF5, 0xF5, 0xF7), True: (0x16, 0x16, 0x18)}
PASS_FILL = {False: (0x1D, 0x1D, 0x1F), True: (0x2D, 0x2D, 0x31)}
CTA_FILL = {False: (0x1D, 0x1D, 0x1F), True: (0xF5, 0xF5, 0xF7)}
PAGE_TOL, PASS_TOL = 8, 10
TITLE_LEFT_DP = 32
WORDS_OVER_PAGE = 0.4
ICON_WORDS = {"map-pin", "plane", "home", "umbrella", "info", "calendar", "route", "backpack", "cloud-sun", "check", "circle",
              "lock", "sun", "cloud", "navigation", "locate", "locate-fixed", "plus", "minus", "map", "luggage", "house", "bed",
              "utensils", "camera", "ticket", "clock", "footprints", "droplets", "cloud-rain", "thermometer"}


def near(px, want, tol):
    return all(abs(int(px[i]) - want[i]) <= tol for i in range(3))


def lum(px):
    return (0.2126 * px[0] + 0.7152 * px[1] + 0.0722 * px[2]) / 255.0


# ---------------------------------------------------------------- M1

def m1():
    problems, facts = [], []
    src = (ROOT / "mojoui/hosts/android.mojo").read_text()
    java = (ROOT / "mojoui/hosts/android/MojoActivity.java").read_text()
    for want, why in (("look", "reads the theme's Look"), ("paint_role", "paints a role's box"), ("from mojoui.strokeicon import", "draws Lucide icons (mojoui.strokeicon, D-9404)"),
                      ("appearance", "tells the app light or dark")):
        if want not in src:
            problems.append(f"android.mojo doesn't {why} ({want})")
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_strokeicon.mojo"], 900)  # (added after review, D-9407)
    if "STROKEICON TESTS PASS" not in r.stdout:
        problems.append("tests/test_strokeicon: " + tail(r.stdout + r.stderr))
    if "createFromAsset" not in java:
        problems.append("MojoActivity loads no font from the APK's assets")
    for ex in ("trips", "hello", "phonecheck"):
        apk = g84.artifact(ex, "android")
        r = None
        if not (os.environ.get("G91_NOBUILD") == "1" and apk.exists()):
            r = run(["bash", "scripts/build.sh", ex, "android"], 2400)
            if r.returncode != 0 or not apk.exists():
                problems.append(f"build {ex} android: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}")
                continue
        with zipfile.ZipFile(apk) as z:
            names = z.namelist()
        logtxt = (r.stdout + r.stderr) if r is not None else ""
        if "fsincos" in logtxt:  # (added after the first build, D-9403: the build goes on, the sin/cos pair comes out wrong)
            problems.append(f"{ex} android: 'no libcall available for fsincos' ({logtxt.count('fsincos')} times)")
        if ex == "trips":
            fonts = [n for n in names if n.startswith("assets/fonts/") and n.endswith(".ttf")]
            if not any("Inter" in f for f in fonts) or not any("JetBrainsMono" in f for f in fonts):
                problems.append(f"trips APK fonts: {fonts}")
            facts.append(f"trips APK: {len(fonts)} fonts")
    facts.append("trips, hello, phonecheck built for android")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M2/M3: the emulator

def emulator_free():
    return not run(["pgrep", "-f", "qemu-system"], 10).stdout.strip()


def screenshot(path):
    import android_drive as ad
    path.write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
    from PIL import Image
    return Image.open(path).convert("RGB")


def launch(ad):
    ad.adb("logcat", "-c")
    ad.adb("shell", "am", "force-stop", PKG)
    ad.adb("shell", "am", "start", "-W", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=120)
    for _ in range(60):
        if "TRIPS: ready" in ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60):
            break
        time.sleep(0.5)
    for _ in range(20):
        out = ad.adb("shell", "dumpsys", "activity", "activities", timeout=60)
        if any(f"{PKG}/dev.mojoui.MojoActivity" in l for l in out.splitlines() if "topResumedActivity" in l):
            return True
        ad.adb("shell", "am", "start", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=60)
        time.sleep(1)
    return False


def by_desc(ns, desc):
    return [n for n in ns if n["desc"] == desc]


def fill_of(im, b):
    """The fill of a box: the most common colour in its inner area (words and icons are a minority)."""
    x1, y1, x2, y2 = b
    inner = im.crop((x1 + (x2 - x1) // 8, y1 + (y2 - y1) // 8, x2 - (x2 - x1) // 8, y2 - (y2 - y1) // 8)).resize((40, 20))
    from collections import Counter
    return Counter(inner.getdata()).most_common(1)[0][0]


def judge_screen(ad, dark, shots_prefix, scale):
    """The four tabs' screens: problems and facts."""
    p, facts = [], []
    ims, dumps = {}, {}
    for t in TAB_NAMES[1:] + ["Today"]:
        ad.step(f"tap:{t}", scale)
        time.sleep(1.0)
        raw = OUT / f"{shots_prefix}-{t.lower()}.png"
        ims[t] = screenshot(raw)
        dumps[t] = ad.nodes(ad.dump())
        small(raw, SHOTS / raw.name, 0.5)
    im, ns = ims["Today"], dumps["Today"]
    w, h = im.size
    page = im.getpixel((w // 2, int(h * 0.97) - 1)) if False else None
    # the page: a pixel left of every card, in the content (6 dp from the left edge, a quarter down)
    page = im.getpixel((int(6 * scale), int(h * 0.25)))
    if not near(page, PAGE[dark], PAGE_TOL):
        p.append(f"page {page}, want {PAGE[dark]} ±{PAGE_TOL}")
    passes = by_desc(ns, "pocket-pass")
    if not passes:
        p.append("no view tagged pocket-pass on Today")
    else:
        f = fill_of(im, passes[0]["bounds"])
        if not near(f, PASS_FILL[dark], PASS_TOL):
            p.append(f"the pass's fill {f}, want {PASS_FILL[dark]} ±{PASS_TOL}")
    plan, pns = ims["Plan"], dumps["Plan"]
    ctas = by_desc(pns, "pocket-cta")
    if not ctas:
        p.append("no button tagged pocket-cta on Plan")
    else:
        f = fill_of(plan, ctas[0]["bounds"])
        if not near(f, CTA_FILL[dark], PASS_TOL):
            p.append(f"the main action's fill {f}, want {CTA_FILL[dark]} ±{PASS_TOL}")
    words = sorted({n["text"].strip() for t in dumps for n in dumps[t] if n["text"].strip() in ICON_WORDS})  # (exact: icon names are lowercase ids; the label "Map" is words, D-9406)
    if words:
        p.append(f"icon names shown as words: {words}")
    titles = [n for n in ns if n["text"].strip() == "Lisbon"]
    content = [n for n in ns if n["cls"].endswith("ScrollView")]
    if not titles:
        p.append("no 'Lisbon' title on Today")
    else:
        b = titles[0]["bounds"]
        left = content[0]["bounds"][0] if content else 0
        row = im.crop((b[0], b[1], b[2], b[3])).convert("L")
        bg = row.getpixel((row.width - 1, row.height // 2))
        xs = [x for x in range(row.width) for y in range(0, row.height, 2) if abs(row.getpixel((x, y)) - bg) > 60]
        first = (b[0] + min(xs)) if xs else b[2]
        if (first - left) / scale > TITLE_LEFT_DP:
            p.append(f"the title starts {(first - left) / scale:.0f} dp in (want ≤ {TITLE_LEFT_DP})")
        if dark:
            ink = min((row.getpixel((x, y)) for x in range(row.width) for y in range(0, row.height, 2)), key=lambda v: -v)
            if ink / 255.0 - lum(page) < WORDS_OVER_PAGE:
                p.append(f"the title's words aren't lighter than the page (ink {ink}, page {page})")
    # each tab shows an icon: ink pixels above its label inside its button
    for t in TAB_NAMES:
        tabs = [n for n in ns if n["text"] == t and n["cls"].endswith("Button")] or [n for n in ns if n["desc"] == "tab-" + t.lower()]
        if not tabs:
            p.append(f"tab {t}: not found")
            continue
        x1, y1, x2, y2 = tabs[0]["bounds"]
        top = im.crop((x1, y1, x2, y1 + (y2 - y1) // 2)).convert("L")
        bg = top.getpixel((1, 1))
        inked = sum(1 for v in top.getdata() if abs(v - bg) > 50)
        if inked < 20:
            p.append(f"tab {t}: no icon above its label ({inked} ink pixels)")
    facts.append(f"page {page}, pass and action filled, no icon words, tab icons")
    return p, facts


def emulator_run(dark):
    import android_drive as ad
    sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Android/Sdk"))
    if not (sdk / "emulator/emulator").exists():
        return "BLOCKED", f"no Android emulator in {sdk}"
    apk = g84.artifact("trips", "android")
    if not apk.exists():
        return "FAIL", "no trips APK (M1)"
    started = False
    if not emulator_free() and "\tdevice" not in ad.adb("devices"):
        return "BLOCKED", "an emulator is starting elsewhere"
    if emulator_free():
        started = True
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    try:
        ad.ensure_emulator()
        scale = ad.density()
        ad.adb("shell", "cmd", "uimode", "night", "yes" if dark else "no")
        ad.adb("uninstall", PKG, timeout=120)
        if "Success" not in ad.adb("install", "-r", str(apk), timeout=300):
            return "FAIL", "install failed"
        if not launch(ad):
            return "FAIL", "trips didn't come to the front"
        if not dark:
            for _ in range(60):
                if "TRIPS: weather " in ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60):
                    break
                time.sleep(0.5)
            w = re.findall(r"TRIPS: (weather .*)", ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60))
            if not w or not w[-1].startswith("weather 200"):
                problems.append(f"weather over HTTPS: {w[-1:]}")
        p, f = judge_screen(ad, dark, "android-dark" if dark else "android-light", scale)
        problems += p
        facts += f
        if not dark:
            ad.step("tap:Plan", scale)
            time.sleep(0.8)
            ad.step("tap:Stamp visited", scale)
            time.sleep(1.0)
            log = ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60)
            tabs = re.findall(r"TRIPS: tab (\w+)", log)
            if "Plan" not in tabs:
                problems.append(f"tab changes not logged: {tabs}")
            if not re.search(r"TRIPS: (stamp|stamped|visited)", log):
                problems.append("the stamp didn't land")
    finally:
        ad.adb("shell", "cmd", "uimode", "night", "no")
        if started:
            ad.adb("emu", "kill")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


def m2():
    return emulator_run(False)


def m3():
    return emulator_run(True)


# ---------------------------------------------------------------- M4

def m4():
    problems, facts = [], []
    import headless  # (goal 84's M4A runs goal 7's GTK comparisons: they need the display a full run had started, D-9407)
    headless.ensure()
    for goal, ms in (("84", ["M4A"]), ("90", ["M3A"]), ("88", ["M1"])):
        for _ in range(60):  # (the previous check's emulator may still be shutting down: theirs refuse to share one)
            if emulator_free():
                break
            time.sleep(2)
        r = run(["pixi", "run", "python", f"docs/goals/{goal}-check.py", *ms], 5400)
        for line in (r.stdout or "").splitlines():
            m = re.match(r"^(M\w+): (PASS|FAIL|BLOCKED)\b(.*)", line)
            if m:
                if m[2] != "PASS":
                    problems.append(f"goal {goal} {m[1]}: {m[2]}{m[3][:200]}")
                else:
                    facts.append(f"goal {goal} {m[1]} PASS")
        if not any(f"goal {goal}" in x for x in problems + facts):
            problems.append(f"goal {goal}: no verdict: {tail(r.stdout + r.stderr)}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M5

def m5():
    problems = []
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 91" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 91 entry at the top")
    ids = re.findall(r"^- (D-94\d\d) ", (ROOT / "docs/decisions.md").read_text(), re.M)
    if len(ids) < 4:
        problems.append(f"decisions D-9401…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 600)
    if r.returncode != 0:
        problems.append("components.md stale")
    rep = ROOT / "docs/goals/91-report.md"
    if not rep.exists():
        problems.append("no docs/goals/91-report.md")
    elif not re.search(r"^Reviewer: PASS\b", rep.read_text(), re.M):
        problems.append("the report doesn't record a review's PASS")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"report with review PASS, EXPERIMENTS.md, {len(ids)} decisions"


ALL = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    bad = False
    for k in sys.argv[1:] or list(ALL):
        if k not in ALL:
            print(f"{k}: BLOCKED  no such milestone (have {' '.join(ALL)})", flush=True)
            continue
        t0 = time.time()
        try:
            verdict, why = ALL[k]()
        except Exception as e:
            import traceback
            traceback.print_exc()
            verdict, why = "FAIL", f"{type(e).__name__}: {e}"
        print(f"{k}: {verdict}  {why}  ({time.time() - t0:.0f} s)", flush=True)
        bad = bad or verdict == "FAIL"
    sys.exit(1 if bad else 0)
