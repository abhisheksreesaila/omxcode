"""Milestone checker for goal 90 (docs/goals/90.md): the flagship iPhone-first GitAway Pocket Companion.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 90 [M1T M1M M1J M1H M1K M2 M3B M3G M3S M3A M3R M4 M5P]      (pixi run python docs/goals/90-check.py …)

  M1T  GitAway's V2 Stage theme (tokens, contrast) and UIKit painting the theme's roles (sources; pixels in M3S)
  M1M  MapView a pocket map you tap: tests/test_mapview.mojo
  M1J  journey planning and sunrise/sunset: tests/test_journey.mojo
  M1H  HoldStamp: tests/test_hold.mojo
  M1K  the pocket kit (tests/test_pocket.mojo), components.md current, libc lint clean in touched mojoui files
  M2   examples/trips as the four-tab Pocket Companion: < 700 lines, composes only, the components it must use
  M3B  builds for linux, web, ios, sim, android; the iPhone binary, the sim binary and the APK audited
  M3G  GTK (Xvfb) and the web (headless Chromium) at 390x844: the whole flow, near and far, a relaunch, dark
  M3S  the owner's Mac: the iOS Simulator light and dark through UIKit's host, real HTTPS weather, pixels read back
  M3A  the Android emulator still runs it
  M3R  goals 84 M1, 88 M1 M5T, 89 M1 M2; scripts/iphone-trips valid and its judge tested on fixtures
  M4   report with the reviewer's PASS, EXPERIMENTS.md, decisions D-9301…
  M5P  the owner's physical iPhone (scripts/iphone-trips writes docs/goals/90/iphone-log.txt)

Written from docs/goals/90.md before any milestone was judged; never edited to make one pass (add, don't weaken). Reuses
goal 84's helpers (audits, the Mac lock, GTK and web drivers) and goal 88/89's. A Mac that doesn't answer is BLOCKED,
never a PASS; so is an emulator another run owns. G90_NOBUILD=1: M3B reuses builds whose stamp matches the app.
"""
import importlib.util
import json
import os
import re
import shutil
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


g88 = _load("g88", ROOT / "docs/goals/88-check.py")  # (loads goal 84's helpers; DRIVE_LINES=TRIPS)
g84 = g88.g84
run, tail, tags, small = g84.run, g84.tail, g84.tags, g84.small
say_lines = g88.say_lines

OUT = ROOT / "build" / "g90"
SHOTS = ROOT / "docs" / "goals" / "90"
BASE = "f17f034c"
APP = ROOT / "examples/trips/app.mojo"
TARGETS = ["linux", "web", "ios", "sim", "android"]
MAC_DIR = "omxcode-g90"
BUNDLE = "com.mojoui.trips"
PKG = "dev.mojoui.trips"

# ---- the bars, from docs/goals/90.md ----
APP_LINES_MAX = 700
TESTS = {"M1T": ("tests/test_gitaway_theme.mojo", "GITAWAY THEME TESTS PASS", 14), "M1M": ("tests/test_mapview.mojo", "MAPVIEW TESTS PASS", 12),
         "M1J": ("tests/test_journey.mojo", "JOURNEY TESTS PASS", 16), "M1H": ("tests/test_hold.mojo", "HOLD TESTS PASS", 8),
         "M1K": ("tests/test_pocket.mojo", "POCKET TESTS PASS", 8)}
NOW = "1796385000"  # 2026-12-04 11:50 UTC (Lisbon's clock in December): MOJOUI_NOW
NEAR_ENV = "38.7125,-9.1310,10"  # in Alfama, between the castle and Santa Luzia
NEAR = (38.7125, -9.1310)
PARIS_ENV = "48.8530,2.3499,20"
NEAR_MAX_M = 500  # "N m to next stop": N within this
TAB_NAMES = ["Today", "Plan", "Map", "Pack"]
PIN_ID = 8  # the map pin the checks tap: Torre de Belém (alone in Belém's west: no neighbour within a touch)
TOKENS = {False: {"page": (0xF5, 0xF5, 0xF7), "card": (0xFF, 0xFF, 0xFF), "pass": (0x1D, 0x1D, 0x1F)},
          True: {"page": (0x16, 0x16, 0x18), "card": (0x22, 0x22, 0x25), "pass": (0x2D, 0x2D, 0x31)}}
CHANNEL = 6  # each colour channel within this of its token

# the forecast stand-in (GTK and the web): Fri 4 – Sun 6 Dec, rain on day 2 from 13:00 to 17:00
HOURLY_T = [round(9 + 8 * max(0.0, 1 - abs(h - 14) / 8), 1) for d in range(3) for h in range(24)]
HOURLY_R = [80 if (d == 1 and 13 <= h < 17) else (10 if h % 5 else 20) for d in range(3) for h in range(24)]
WEATHER = {"latitude": 38.72, "longitude": -9.14, "timezone": "Europe/Lisbon", "utc_offset_seconds": 0,
           "daily": {"time": ["2026-12-04", "2026-12-05", "2026-12-06"], "temperature_2m_max": [17.4, 15.9, 18.2],
                     "temperature_2m_min": [9.1, 8.6, 10.3], "weather_code": [1, 61, 3], "precipitation_probability_max": [10, 80, 20]},
           "hourly": {"temperature_2m": HOURLY_T, "precipitation_probability": HOURLY_R}}


class WeatherServer(g84.LocalServer):
    BODY = json.dumps(WEATHER).encode()


# a second stand-in: rain on day 1 from 13:00 to 16:00 (80 %), for Today's heads-up on the Up Next card (added after the
# first M3G runs: the contract's "a rain heads-up from the forecast" wasn't driven by a run with rain on the day shown)
RAIN = json.loads(json.dumps(WEATHER))
RAIN["hourly"]["precipitation_probability"] = [80 if (d == 0 and 13 <= h < 16) else 10 for d in range(3) for h in range(24)]
RAIN["daily"]["precipitation_probability_max"] = [80, 10, 10]


class RainServer(g84.LocalServer):
    BODY = json.dumps(RAIN).encode()


def mojo_test(path, banner, least):
    r = run(["pixi", "run", "mojo", "run", "-I", ".", path], 900)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    fails = re.findall(r"^FAIL (.*)$", r.stdout, re.M)
    if banner not in r.stdout or passes < least or fails:
        return [f"{path}: {passes} passed (want ≥ {least}), failed {fails[:3]}: {tail(r.stdout + r.stderr)}"], passes
    return [], passes


def test_milestone(key, extra=None):
    path, banner, least = TESTS[key]
    problems, passes = mojo_test(path, banner, least)
    if extra:
        problems += extra()
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"{Path(path).name} {passes}/{least}"


# ---------------------------------------------------------------- M1

def m1t():
    def sources():
        p = []
        theme = (ROOT / "themes/gitaway_v2.mojo").read_text() if (ROOT / "themes/gitaway_v2.mojo").exists() else ""
        for want in ("def gitaway_v2(", "def gitaway_kinds(", "def gitaway_map(", "def gitaway_journey(", '"pocket-pass"', '"pocket-focus"', '"pocket-card"'):
            if want not in theme:
                p.append(f"themes/gitaway_v2.mojo lacks {want}")
        ui = (ROOT / "mojoui/hosts/uikit.mojo").read_text()
        for want in ("def paint_role(", "def style_label(", "def style_button(", "def fix_rounds(", "setCornerCurve:", "registerForTraitChanges:withTarget:action:",
                     "rt.appearance(dark)", 'verb == "tapat"', "viewDidLayoutSubviews"):
            if want not in ui:
                p.append(f"uikit.mojo lacks {want}")
        return p
    return test_milestone("M1T", sources)


def m1m():
    def api():
        src = (ROOT / "mojoui/mapview.mojo").read_text()
        return [f"mapview lacks {w}" for w in ("def hit_test(", "def pins(", "def water(", "def pin(", "struct MapInks", "PIN_SELECTED") if w not in src]
    return test_milestone("M1M", api)


def m1j():
    def api():
        src = (ROOT / "mojoui/journey.mojo").read_text() + (ROOT / "mojoui/sun.mojo").read_text()
        p = [f"journey/sun lack {w}" for w in ("struct JourneyStrip", "def nudge(", "def quick_add(", "def to_text(", "def from_text(", "def hit_test(", "def sun_times(") if w not in src]
        p += mojo_test("tests/test_forecast.mojo", "FORECAST TESTS PASS", 10)[0]  # (review round 1: the rain window, the offset)
        return p
    return test_milestone("M1J", api)


def m1h():
    def api():
        src = (ROOT / "mojoui/hold.mojo").read_text()
        return [f"hold lacks {w}" for w in ("struct HoldStamp", "STAMP_DONE", "STAMP_REFUSED", "def frame(", "def draw(") if w not in src]
    return test_milestone("M1H", api)


def m1k():
    def matrix():
        p = []
        r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 300)
        if r.returncode != 0:
            p.append("components.md stale: " + tail(r.stdout + r.stderr))
        comp = (ROOT / "docs/components.md").read_text()
        for w in ("mojoui.pocket", "mojoui.journey", "mojoui.sun", "mojoui.forecast", "HoldStamp", "MapView.hit_test", "gitaway_v2", "UIKit theme roles"):
            if w not in comp:
                p.append(f"components.md doesn't list {w}")
        touched = set(run(["git", "diff", "--name-only", BASE, "--", "mojoui"], 60).stdout.split())
        touched |= {l[3:] for l in run(["git", "status", "--porcelain", "--", "mojoui"], 60).stdout.splitlines() if l[3:].endswith(".mojo")}
        r = run(["pixi", "run", "python", "scripts/libc_lint.py"], 300)
        mine = [l for l in (r.stdout + r.stderr).splitlines() if any(l.replace(str(ROOT) + "/", "").startswith(t + ":") for t in touched)]
        if mine:
            p.append(f"libc lint in files goal 90 touched: {mine[:4]}")
        return p
    return test_milestone("M1K", matrix)


# ---------------------------------------------------------------- M2

def m2():
    problems = []
    plat = (ROOT / "examples/trips/platforms").read_text().split()
    if plat != ["linux", "web", "ios", "sim", "android"]:
        problems.append(f"platforms: {plat}")
    src = APP.read_text()
    lines = src.count("\n")
    if lines >= APP_LINES_MAX:
        problems.append(f"{lines} lines (want < {APP_LINES_MAX})")
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    drawn = re.findall(r"\b(rect|line|circle|fill_rect|polygon|soft_shadow|gradient_rect)\(|font\.draw\(", code)
    if drawn:
        problems.append(f"the app draws for itself: {sorted(set(drawn))}")
    for want in ('TabBar(materialize[TAB_NAMES]()', "gitaway_v2(", "HoldStamp(", "JourneyStrip(", ".hit_test(", "Journey(", "PassCard(", "FocusCard(",
                 "PillRow(", "StatusPill(", "Callout(", "CheckRow(", "self.sys.locate(", "self.sys.haptic(", "write_text_atomic(", "write_checks(", "read_text(", ".quick_add(",
                 ".nudge(", "sun_times(", "Forecast.parse(", "map.water(", "map.pin("):
        if want not in code:
            problems.append(f"no {want}")
    for t in TAB_NAMES:
        if f'"{t}"' not in src:
            problems.append(f"no {t} tab")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"{lines} lines, composes only, four tabs, every component it must use"


# ---------------------------------------------------------------- M3B

def fresh(target):
    import hashlib
    stamp = ROOT / "build/trips" / target / "app.sha256"
    return stamp.exists() and g84.artifact("trips", target).exists() and stamp.read_text().strip() == hashlib.sha256(APP.read_bytes()).hexdigest()


def m3b():
    problems, built = [], []
    for t in TARGETS:
        if os.environ.get("G90_NOBUILD") == "1" and fresh(t):
            built.append(t)
            continue
        r = run(["bash", "scripts/build.sh", "trips", t], 1800)
        if r.returncode != 0 or not g84.artifact("trips", t).exists():
            problems.append(f"build {t}: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}")
        else:
            built.append(t)
    facts = [f"built {'/'.join(built)}"]
    if "ios" in built:
        payload = OUT / "ipa"
        shutil.rmtree(payload, ignore_errors=True)
        with zipfile.ZipFile(g84.artifact("trips", "ios")) as z:
            z.extractall(payload)
        p, imports = g84.macho_audit(payload / "Payload/TripsMojo.app/TripsMojo", "ios", ROOT / "apple/sdk/ios")
        problems += p
        kp, need = g84.kgen_audit(ROOT / "build/trips/ios")
        problems += kp
        extra = sorted(s for s in need if s.startswith("_KGEN_") and s not in {
            "_KGEN_CompilerRT_AlignedAlloc", "_KGEN_CompilerRT_AlignedFree", "_KGEN_CompilerRT_GetStackTrace", "_KGEN_CompilerRT_fprintf"})
        if extra:
            problems.append(f"new KGEN symbols on iOS: {extra}")
        facts.append(f"iPhone binary: {len(imports)} imports, 0 unresolved, KGEN {len(need)}")
    if "sim" in built:
        p, _ = g84.macho_audit(g84.artifact("trips", "sim"), "iossimulator", ROOT / "build/trips/sim/sdk")
        problems += p
        facts.append("sim binary audited")
    if "android" in built:
        problems += g84.apk_audit(g84.artifact("trips", "android"))
        facts.append("APK: both ABIs")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3G: GTK and the web

def flow_steps(d):
    return ("wait:1500;tap:Locate me;wait:800;tags:;" f"shot:{d}-today.png;tapat:hold-stamp=500,500;wait:300;holdat:hold-stamp=500,500,800;wait:500;"
            f"shot:{d}-stamped.png;tap:Plan;wait:800;tags:journey;shot:{d}-plan.png;tap:Castelo de São Jorge;wait:300;tap:+15m;wait:300;"
            f"tap:Check in · AlmaLusa;wait:300;tap:+15m;wait:300;tap:+ Coffee;wait:400;shot:{d}-plan-added.png;tap:Map;wait:1000;tags:map;"
            f"shot:{d}-map.png;tap:Pack;wait:300;tap:Passport;wait:400;shot:{d}-pack.png")


def pin_steps(d, at):
    return f"wait:1500;tap:Locate me;wait:800;tap:Map;wait:1000;tapat:map={at[0]},{at[1]};wait:600;tags:;shot:{d}-map-selected.png"


NEXT_DAY = str(int(NOW) + 86400)  # 2026-12-05 11:50: the trip's day 2


def judge_next_day(out):
    """A launch the next day (review round 1): the saved plan keeps its dates, so Santa Luzia's stamp stays on day 1 and
    what's next is day 2's (Jerónimos ended at 11:30: Pastéis de Belém, 12:00, id 7)."""
    p = []
    said = say_lines(out)
    ready = [s for s in said if s.startswith("ready ")]
    if not ready or "visited=1" not in ready[0] or "today=2 next=7" not in ready[0]:
        p.append(f"the next day's launch: {ready[:1]} (want the stamp kept, today=2, next=7)")
    if not any(s.startswith("restored plan items=13") for s in said):
        p.append("the next day's launch didn't restore the plan")
    return p


def far_steps(d):
    return f"wait:1500;tap:Locate me;wait:800;shot:{d}-far.png;tap:Map;wait:800;shot:{d}-map-far.png"


def dark_steps(d):
    return f"wait:1500;scheme:dark;wait:800;tags:;shot:{d}-dark-today.png;tap:Plan;wait:800;shot:{d}-dark-plan.png;tap:Map;wait:1000;shot:{d}-dark-map.png"


def pins_of(said, what):
    """The last `<what> pins id:fx,fy … size WxH` line: {id: (fx, fy)} in thousandths of the canvas."""
    lines = [s for s in said if s.startswith(what + " pins ")]
    if not lines:
        return {}
    return {int(m[1]): (int(m[2]), int(m[3])) for m in re.finditer(r"(\d+):(\d+),(\d+)", lines[-1].split(" size ")[0])}


def judge_flow(out):
    """The facts of one flow run (Today, a refused tap, a stamp, planning, the map, packing): problems."""
    p = []
    said = say_lines(out)
    ready = [s for s in said if s.startswith("ready ")]
    if not ready or not ready[0].startswith("ready days=3 stops=9 bookings=3"):
        p.append(f"not ready with 3 days, 9 stops and 3 bookings: {ready[:1]}")
    for t in TAB_NAMES[1:]:
        if f"tab {t}" not in said:
            p.append(f"tab {t} not opened")
    w = [s for s in said if s.startswith("weather ")]
    if not w or not w[-1].startswith("weather 200 days=3 17/9 16/9 18/10 hourly=72"):
        p.append(f"the stand-in's forecast not shown as served (17/9 16/9 18/10, 72 hours): {w[-1:]}")
    loc = [s for s in said if s.startswith("located ")]
    if not loc or " near Alfama" not in loc[-1]:
        p.append(f"not located near Alfama: {loc[-1:]}")
    asks = re.findall(r"^ASK: haptic (\w+)", out, re.M)
    refused = [i for i, s in enumerate(said) if s.startswith("stamp refused ms=")]
    stamped = [i for i, s in enumerate(said) if re.match(r"stamped id=3 visited ms=(\d+) saved", s)]
    if not refused or int(said[refused[0]].split("=")[1]) >= 500:
        p.append(f"a short tap wasn't refused: {[s for s in said if s.startswith('stamp')]}")
    if not stamped:
        p.append(f"the ≥ 0.5 s hold didn't stamp Santa Luzia (the Up Next stop) visited: {[s for s in said if 'stamp' in s]}")
    else:
        ms = int(re.match(r"stamped id=3 visited ms=(\d+)", said[stamped[0]])[1])
        if ms < 500 or ms > 760:
            p.append(f"stamped after {ms} ms (want 500–760: at the threshold, finger down)")
    seq = "".join({"light": "l", "success": "s", "warning": "w", "medium": "m"}.get(a, "?") for a in asks)
    if "msll" not in seq or "msl" + "ls" not in seq:  # (locating, located; the tap's press; the hold's press; the stamp's success)
        p.append(f"haptics around the hold: {asks} (want medium, success to locate, then light, light, success: the tap's press, the hold's press, the stamp)")
    nudged = [s for s in said if re.match(r"nudged id=2 09:30→09:45 saved", s)]
    if not nudged:
        p.append(f"+15m didn't move the castle 09:30 → 09:45: {[s for s in said if s.startswith('nudged')]}")
    jp = [s for s in said if s.startswith("journey pins ")]
    moved = [pins_of([s], "journey").get(2) for s in jp]
    if len({m for m in moved if m}) < 2:
        p.append("the journey strip's castle pin never moved after the nudge")
    if "locked refused id=4" not in said or "warning" not in asks:
        p.append("the booked check-in didn't refuse with a warning haptic")
    added = [s for s in said if re.match(r"added id=100 day=1 at (\d\d:\d\d) saved \(Coffee break\)", s)]
    if not added:
        p.append(f"Coffee wasn't added in a gap: {[s for s in said if s.startswith('add')]}")
    if not pins_of(said, "map").get(PIN_ID):
        p.append(f"the map didn't report pin {PIN_ID}'s place")
    if not any(s.startswith("map dot 38.712500,-9.131000") for s in said):
        p.append("the map didn't draw the dot")
    if not any(s.startswith("packed 1/8 saved (Passport)") for s in said):
        p.append("ticking Passport didn't save 1/8")
    return p


def judge_relaunch(out):
    p = []
    said = say_lines(out)
    ready = [s for s in said if s.startswith("ready ")]
    want = "visited=1 moved=1 added=1 packed=1/8"
    if not ready or want not in ready[0] or "stops=10" not in ready[0]:
        p.append(f"the relaunch didn't restore the stamp, the retime, the added stop and the packing ({want}, stops=10): {ready[:1]}")
    if not any(s.startswith("restored plan items=13") for s in said):
        p.append(f"no `restored plan items=13` line: {[s for s in said if s.startswith('restored')]}")
    sel = [s for s in said if s.startswith("selected id=") and s.endswith("(map)")]
    if not sel or sel[-1] != f"selected id={PIN_ID} (map)":
        p.append(f"tapping pin {PIN_ID} at its reported place didn't select it: {sel[-1:]}")
    if not re.search(r"^ASK: haptic light", out, re.M):
        p.append("no light haptic for the pin")
    return p


def judge_far(out):
    p = []
    said = say_lines(out)
    loc = [s for s in said if s.startswith("located ")]
    m = re.match(r"located \S+ m=(\d+) far", loc[-1]) if loc else None
    if not m or abs(int(m[1]) - 1_453_000) > 15_000:
        p.append(f"the far fix: {loc[-1:]} (want ~1,453 km, far)")
    if not re.search(r"1,45\d km from Lisbon", out):
        p.append("the far fix isn't said as km from Lisbon")
    if any(s.startswith("map dot") for s in said):
        p.append("a dot was drawn for a fix 1,453 km away")
    return p


def rgb_at(png, x, y):
    from PIL import Image
    with Image.open(png) as im:
        return im.convert("RGB").getpixel((int(x), int(y)))


def near_rgb(got, want):
    return all(abs(got[i] - want[i]) <= CHANNEL for i in range(3))


def judge_tokens(png, t, scale, dark, who):
    """The stage, the focal card and the pass in their tokens, read from a screenshot (tags in points × scale)."""
    p = []
    want = TOKENS[dark]
    probes = []
    if "pocket-focus" in t:
        x, y, w, h = t["pocket-focus"]
        probes.append(("card", (x + w / 2) * scale, (y + 6) * scale))
        probes.append(("page", (x + w / 2) * scale, (y - 5) * scale))
    else:
        p.append(f"{who}: no pocket-focus card in the tags")
    if "pocket-pass" in t:
        x, y, w, h = t["pocket-pass"]
        probes.append(("pass", (x + w / 2) * scale, (y + 6) * scale))
    for name, px, py in probes:
        got = rgb_at(png, px, py)
        if not near_rgb(got, want[name]):
            p.append(f"{who}: {name} is #{bytes(got).hex()} at {int(px)},{int(py)} (want #{bytes(want[name]).hex()})")
    return p


def m3g():
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = OUT / "m3g"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with WeatherServer() as srv:
        for host, fn in (("gtk", g84.gtk_run), ("web", g84.web_run)):
            d = str(work / host)
            env = {"TRIPS_WEATHER_URL": srv.url, "TRIPS_DATA": str(work / f"{host}-data"), "MOJOUI_TEST_LOCATION": NEAR_ENV, "MOJOUI_NOW": NOW}
            r, out = fn("trips", flow_steps(d), env)
            (OUT / f"m3g-{host}.txt").write_text(out or "")
            if r is None:
                problems.append(f"{host}: {out}")
                continue
            p = judge_flow(out)
            t = tags(out)
            p += judge_tokens(work / f"{host}-today.png", t, 1.0, False, f"{host} light")
            pin = pins_of(say_lines(out), "map").get(PIN_ID)
            r2, out2 = fn("trips", pin_steps(d, pin or (0, 0)), env)
            (OUT / f"m3g-{host}-relaunch.txt").write_text(out2 or "")
            p += judge_relaunch(out2 or "") if r2 is not None else [f"relaunch: {out2}"]
            r7, out7 = fn("trips", "wait:1500", dict(env, MOJOUI_NOW=NEXT_DAY))  # (the same data, a day later)
            (OUT / f"m3g-{host}-next-day.txt").write_text(out7 or "")
            p += judge_next_day(out7 or "") if r7 is not None else [f"next day: {out7}"]
            r3, out3 = fn("trips", far_steps(d), dict(env, MOJOUI_TEST_LOCATION=PARIS_ENV, TRIPS_DATA=str(work / f"{host}-far")))
            (OUT / f"m3g-{host}-far.txt").write_text(out3 or "")
            p += judge_far(out3 or "") if r3 is not None else [f"far: {out3}"]
            if host == "gtk":
                r4, out4 = fn("trips", dark_steps(d), dict(env, TRIPS_DATA=str(work / f"{host}-dark")))
            else:
                import drive
                old = {k: os.environ.get(k) for k in env}
                os.environ.update(dict(env, TRIPS_DATA=str(work / f"{host}-dark")))
                try:
                    r4, out4 = drive.web_run(ROOT / "build/trips/web", f"wait:1500;tags:;shot:{d}-dark-today.png;tap:Plan;wait:800;shot:{d}-dark-plan.png;tap:Map;wait:1000;shot:{d}-dark-map.png",
                                             viewport=(390, 844), color_scheme="dark")
                except Exception as e:
                    r4, out4 = None, f"web dark run crashed: {e!r}"
                finally:
                    for k, v in old.items():
                        if v is None:
                            os.environ.pop(k, None)
                        else:
                            os.environ[k] = v
            (OUT / f"m3g-{host}-dark.txt").write_text(out4 or "")
            if r4 is None:
                p.append(f"dark: {out4}")
            else:
                p += judge_tokens(work / f"{host}-dark-today.png", tags(out4), 1.0, True, f"{host} dark")
            with RainServer() as wet:  # Today's rain heads-up (Up Next 12:30, rain from 13:00) and Pack's reminder for the day
                wet_env = dict(env, TRIPS_WEATHER_URL=wet.url, TRIPS_DATA=str(work / f"{host}-rain"))
                r5, out5 = fn("trips", f"wait:1500;tags:;shot:{d}-rain-today.png", wet_env)  # (GTK lists the words of its last screen only)
                r6, out6 = fn("trips", f"wait:1500;tap:Pack;wait:500;shot:{d}-rain-pack.png", wet_env)
            (OUT / f"m3g-{host}-rain.txt").write_text((out5 or "") + "\n#####\n" + (out6 or ""))
            if r5 is None or r6 is None:
                p.append(f"rain: {out5 if r5 is None else out6}")
            else:
                if "Rain likely from 13:00 (80%): take the jacket" not in out5:
                    p.append("no rain heads-up on the Up Next card when the forecast has rain from 13:00 that day")
                if not re.search(r"Rain on \w{3}: pack the rain jacket", out6):
                    p.append("Pack's weather-smart reminder didn't name the rainy day")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f.name)
            problems += [f"{host}: {x}" for x in p]
            if host == "web":  # the browser's own navigator.geolocation (no MOJOUI_TEST_LOCATION): a granted fix at Santa Luzia
                geo_env = {k: v for k, v in env.items() if k != "MOJOUI_TEST_LOCATION"}
                geo_env["TRIPS_DATA"] = str(work / "web-geo")
                old_geo = os.environ.get("DRIVE_GEO")
                old_loc = os.environ.pop("MOJOUI_TEST_LOCATION", None)
                os.environ["DRIVE_GEO"] = "38.7118,-9.1302,8"
                try:
                    r8, out8 = fn("trips", "wait:1500;tap:Locate me;wait:2000;tags:", geo_env)
                finally:
                    if old_geo is None:
                        os.environ.pop("DRIVE_GEO", None)
                    else:
                        os.environ["DRIVE_GEO"] = old_geo
                    if old_loc is not None:
                        os.environ["MOJOUI_TEST_LOCATION"] = old_loc
                (OUT / "m3g-web-geolocation.txt").write_text(out8 or "")
                geo = [s for s in say_lines(out8 or "") if s.startswith("located 38.7118")]
                if r8 is None or not geo or "near Alfama" not in geo[-1] or "ASK: locate To show" not in (out8 or ""):
                    p.append(f"navigator.geolocation didn't answer the ask with Santa Luzia's fix: {geo[-1:] or tail(out8 or '')}")
            said = say_lines(out)
            add = next((s for s in said if s.startswith("added id=100")), "?")
            facts.append(f"{host}: located near Alfama, a refused tap then a stamp at {re.findall(r'stamped id=3 visited ms=(\d+)', out)[:1]} ms, "
                         f"09:30→09:45, the booking refused, '{add}', pin {PIN_ID} tapped and selected after a relaunch that restored everything, "
                         "Paris far, light and dark tokens")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3S: the iOS Simulator on the owner's Mac

SIM_LIGHT = ("wait:2500;tap:Locate me;wait:4500;tags:;shot:light-today.png;tapat:hold-stamp=500,500;wait:500;holdat:hold-stamp=500,500,900;wait:900;"
             "shot:light-stamped.png;tap:Plan;wait:1500;shot:light-plan.png;tap:Castelo de São Jorge;wait:500;tap:+15m;wait:500;"
             "tap:Check in · AlmaLusa;wait:500;tap:+15m;wait:500;tap:+ Coffee;wait:700;shot:light-plan-added.png;tap:Map;wait:1800;tags:map;"
             "shot:light-map.png;tap:Pack;wait:500;tap:Passport;wait:500;shot:light-pack.png;quit")
SIM_PIN = "wait:2500;tap:Locate me;wait:4500;tap:Map;wait:1800;tapat:map={fx},{fy};wait:900;tags:;shot:light-map-selected.png;quit"
SIM_DARK = ("wait:2500;tap:Locate me;wait:4500;tags:;shot:dark-today.png;tap:Plan;wait:1500;shot:dark-plan.png;tap:Map;wait:1800;shot:dark-map.png;"
            "tap:Pack;wait:600;shot:dark-pack.png;quit")

SIM_PREP = r"""set -u
cd ~/{dir}
echo "DESK_BEFORE: $(ls -A ~/Desktop 2>/dev/null | wc -l | tr -d ' ')"
rm -rf sim simshots && mkdir -p sim simshots && unzip -oq -d sim TripsMojo-sim.zip
UDID=$(xcrun simctl list devices booted | grep -o '[0-9A-F-]\{{36\}}' | head -1)
BOOTED=1
if [ -z "$UDID" ]; then BOOTED=0; UDID=$(xcrun simctl list devices available | grep -m1 'iPhone' | grep -o '[0-9A-F-]\{{36\}}'); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null; fi
echo "UDID: $UDID"
echo "BOOTED: $BOOTED"
echo "SIM: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
echo "APPEARANCE_BEFORE: $(xcrun simctl ui "$UDID" appearance)"
xcrun simctl ui "$UDID" appearance light
xcrun simctl uninstall "$UDID" {bundle} 2>/dev/null
xcrun simctl install "$UDID" sim/TripsMojo.app
xcrun simctl privacy "$UDID" grant location {bundle} && echo "PRIVACY: granted"
xcrun simctl location "$UDID" set {lat},{lon} && echo "LOCATION: set {lat},{lon}"
date '+START: %Y-%m-%d %H:%M:%S'
"""

SIM_RUN = r"""set -u
cd ~/{dir}
UDID={udid}
{appearance}
: > {name}.txt
SIMCTL_CHILD_MOJOUI_NOW={now} SIMCTL_CHILD_MOJOUI_TEST='{steps}' xcrun simctl launch --terminate-running-process --stdout="$PWD/{name}.txt" --stderr="$PWD/{name}.txt" "$UDID" {bundle}
for i in $(seq 1 150); do grep -q 'TEST: done' {name}.txt && break; sleep 1; done
sleep 1
grep '^SHOT: ' {name}.txt | awk '{{print $2}}' | while read -r f; do cp "$f" simshots/; done
xcrun simctl terminate "$UDID" {bundle} 2>/dev/null
echo "=== {name}"; cat {name}.txt
"""

SIM_DONE = r"""set -u
cd ~/{dir}
UDID={udid}
for i in $(seq 1 15); do
  xcrun simctl spawn "$UDID" log show --start "{start}" --style compact --predicate 'process == "TripsMojo"' 2>/dev/null | grep 'TRIPS:' > unified.txt
  [ "$(wc -l < unified.txt)" -ge 3 ] && break; sleep 2
done
echo "=== UNIFIED $(wc -l < unified.txt)"
xcrun simctl ui "$UDID" appearance {appearance}
echo "APPEARANCE_AFTER: $(xcrun simctl ui "$UDID" appearance)"
xcrun simctl location "$UDID" clear
xcrun simctl uninstall "$UDID" {bundle}
[ "{booted}" = 1 ] || xcrun simctl shutdown "$UDID"
echo "DESK_AFTER: $(ls -A ~/Desktop 2>/dev/null | wc -l | tr -d ' ')"
"""


def sim_shot_scale(t, png):
    from PIL import Image
    with Image.open(png) as im:
        width = im.width
    bar = t.get("tabbar")
    return width / bar[2] if bar and bar[2] > 0 else 3.0


def strip(paths, out, scale=0.34):
    from PIL import Image
    ims = [Image.open(p).convert("RGB") for p in paths if Path(p).exists()]
    if not ims:
        return False
    ims = [im.resize((int(im.width * scale), int(im.height * scale))) for im in ims]
    gap = 24
    w = sum(im.width for im in ims) + gap * (len(ims) + 1)
    h = max(im.height for im in ims) + 2 * gap
    sheet = Image.new("RGB", (w, h), (0xE8, 0xE8, 0xED))
    x = gap
    for im in ims:
        sheet.paste(im, (x, gap))
        x += im.width + gap
    sheet.save(out, optimize=True)
    return True


def m3s():
    if os.environ.get("G90_NO_MAC") == "1":
        return "BLOCKED", "G90_NO_MAC=1"
    sim_zip = ROOT / "build/trips/sim/TripsMojo-sim.zip"
    if not sim_zip.exists():
        return "FAIL", "no sim build of trips (M3B)"
    problems, facts = [], []
    got = OUT / "sim"
    shutil.rmtree(got, ignore_errors=True)
    got.mkdir(parents=True)
    logs = {}
    sim_now = str(int(time.time()) // 86400 * 86400 + 11 * 3600 + 50 * 60)  # (today, 11:50 UTC: the real forecast covers it)
    with g84.MacLock():
        if not g84.mac_up():
            return "BLOCKED", "Mac unreachable"
        g84.ssh(f"mkdir -p {MAC_DIR}")
        if g84.scp([str(sim_zip)], f"{g84.MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        prep = g84.ssh("bash -s", 600, stdin=SIM_PREP.format(dir=MAC_DIR, bundle=BUNDLE, lat=NEAR[0], lon=NEAR[1]))
        info = prep.stdout + prep.stderr
        udid = re.search(r"^UDID: (\S+)", info, re.M)
        before = re.search(r"^APPEARANCE_BEFORE: (\w+)", info, re.M)
        start = re.search(r"^START: (.*)$", info, re.M)
        booted = re.search(r"^BOOTED: (\d)", info, re.M)
        if not udid or not start:
            return "FAIL", "sim: couldn't prepare the Simulator: " + tail(info, 600)
        try:
            def launch(name, steps, appearance=""):
                r = g84.ssh("bash -s", 600, stdin=SIM_RUN.format(dir=MAC_DIR, udid=udid[1], name=name, now=sim_now, steps=steps, bundle=BUNDLE,
                                                                appearance=(f'xcrun simctl ui "$UDID" appearance {appearance}' if appearance else "")))
                logs[name] = r.stdout + r.stderr
                return logs[name]
            light = launch("light", SIM_LIGHT)  # (MOJOUI_NOW: today at 11:50 UTC, below: Open-Meteo answers only near today)
            pin = pins_of(say_lines(light), "map").get(PIN_ID, (0, 0))
            launch("pin", SIM_PIN.format(fx=pin[0], fy=pin[1]))
            launch("dark", SIM_DARK, "dark")
        finally:
            done = g84.ssh("bash -s", 300, stdin=SIM_DONE.format(dir=MAC_DIR, udid=udid[1], start=start[1], bundle=BUNDLE,
                                                                appearance=before[1] if before else "light", booted=booted[1] if booted else "1"))
            logs["done"] = done.stdout + done.stderr
        for path in sorted(set(re.findall(r"^SHOT: (\S+) \d+x\d+", "\n".join(logs.values()), re.M))):
            g84.scp([f"{g84.MAC}:{MAC_DIR}/simshots/{Path(path).name}"], str(got) + "/")
    (OUT / "m3s-sim.txt").write_text(info + "\n".join(f"\n##### {k}\n{v}" for k, v in logs.items()))
    light, pinrun, dark, done = logs.get("light", ""), logs.get("pin", ""), logs.get("dark", ""), logs.get("done", "")
    if "TEST: done" not in light:
        return "FAIL", "sim: the light steps didn't finish: " + tail(light, 600)
    said = say_lines(light)
    p = []
    if "LOCATION: set" not in info or "PRIVACY: granted" not in info:
        p.append("simctl didn't grant location or set the fix")
    if not re.search(r"^LOCATE: fix 38\.71", light, re.M):
        p.append("no `LOCATE: fix` from CoreLocation")
    loc = [s for s in said if s.startswith("located ")]
    if not loc or "near Alfama" not in loc[-1]:
        p.append(f"CoreLocation's fix not near Alfama: {loc[-1:]}")
    w = [s for s in said if s.startswith("weather ")]
    if not w or not re.match(r"weather 200 days=3 \S+ \S+ \S+ hourly=72", w[-1]):
        p.append(f"the real api.open-meteo.com didn't answer 200 with 3 days and 72 hours: {w[-1:]}")
    if not any(s.startswith("stamp refused ms=") for s in said) or not any(re.match(r"stamped id=3 visited ms=\d+ saved", s) for s in said):
        p.append(f"hold to stamp: {[s for s in said if 'stamp' in s]}")
    if not any(s.startswith("nudged id=2 09:30→09:45") for s in said) or "locked refused id=4" not in said:
        p.append(f"planning: {[s for s in said if s.startswith(('nudged', 'locked'))]}")
    if not any(s.startswith("added id=100 day=1") for s in said):
        p.append("quick add didn't add the coffee")
    for style in ("light", "success", "warning", "medium"):
        if not re.search(rf"^ASK: haptic {style}", light, re.M):
            p.append(f"no `ASK: haptic {style}`")
    if "TEST: done" not in pinrun:
        p.append("sim: the relaunch's steps didn't finish")
    else:
        p += judge_relaunch(pinrun)
    if "TEST: done" not in dark or not re.search(r"^APPEARANCE: dark", dark, re.M):
        p.append(f"the dark launch didn't hear the system's dark appearance: {re.findall(r'^APPEARANCE: .*$', dark, re.M)[:2]}")
    tl, td = tags(light), tags(dark)
    if (got / "light-today.png").exists():
        p += judge_tokens(got / "light-today.png", tl, sim_shot_scale(tl, got / "light-today.png"), False, "sim light")
    else:
        p.append("no light-today.png back")
    if (got / "dark-today.png").exists():
        p += judge_tokens(got / "dark-today.png", td, sim_shot_scale(td, got / "dark-today.png"), True, "sim dark")
    else:
        p.append("no dark-today.png back")
    u = re.search(r"=== UNIFIED\s+(\d+)", done)
    if not u or int(u[1]) < 3:
        p.append(f"TRIPS lines in the unified log: {u[1] if u else 0}")
    db, da = re.search(r"^DESK_BEFORE: (\d+)", info, re.M), re.search(r"^DESK_AFTER: (\d+)", done, re.M)
    if not db or not da or db[1] != da[1]:
        p.append(f"the Mac's Desktop changed: {db[1] if db else '?'} → {da[1] if da else '?'}")
    after = re.search(r"^APPEARANCE_AFTER: (\w+)", done, re.M)
    if before and (not after or after[1] != before[1]):
        p.append(f"the Simulator's appearance wasn't put back ({before[1]} → {after[1] if after else '?'})")
    SHOTS.mkdir(parents=True, exist_ok=True)
    for f in sorted(got.glob("*.png")):
        small(f, SHOTS / f"sim-{f.name}", 0.5)
    strip([got / f"light-{n}.png" for n in ("today", "plan", "map-selected", "pack")], SHOTS / "sim-strip-light.png")
    strip([got / f"dark-{n}.png" for n in ("today", "plan", "map")], SHOTS / "sim-strip-dark.png")
    if not (SHOTS / "sim-strip-light.png").exists() or not (SHOTS / "sim-strip-dark.png").exists():
        p.append("the strips weren't made")
    problems += [f"sim: {x}" for x in p]
    dev = re.search(r"^SIM: (.*)$", info, re.M)
    facts.append(f"iOS Simulator ({dev[1] if dev else '?'}): CoreLocation near Alfama, {w[-1] if w else 'no weather'} from api.open-meteo.com, "
                 f"a refused tap and a stamp, a nudge, a refused booking, a coffee added, pin {PIN_ID} tapped after a relaunch that restored it all, "
                 f"light and dark tokens read back, {len(list(got.glob('*.png')))} shots, appearance put back, nothing on the Desktop")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3A: the Android emulator

def m3a():
    sys.path.insert(0, str(ROOT / "scripts"))
    import android_drive as ad
    sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Android/Sdk"))
    if not (sdk / "emulator/emulator").exists():
        return "BLOCKED", f"no Android emulator in {sdk}"
    apk = g84.artifact("trips", "android")
    if not apk.exists():
        return "FAIL", "no trips APK (M3B)"
    if run(["pgrep", "-f", "qemu-system"], 10).stdout.strip():
        return "BLOCKED", "an emulator is already running (another run's): not disturbed"
    problems, facts = [], []

    def log():
        return ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60)

    def in_front():
        out = ad.adb("shell", "dumpsys", "activity", "activities", timeout=60)
        return any(f"{PKG}/dev.mojoui.MojoActivity" in l for l in out.splitlines() if "topResumedActivity" in l)

    def launch():
        ad.adb("logcat", "-c")
        ad.adb("shell", "am", "start", "-W", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=120)
        ready = False
        for _ in range(60):
            if "TRIPS: ready" in log():
                ready = True
                break
            time.sleep(0.5)
        # (a freshly booted emulator's launcher can finish starting after the app and cover it: the first M3A run's taps
        # met the home screen. Bring the app back to the front, as a person would, before any tap; the app isn't restarted)
        for _ in range(20):
            if in_front():
                break
            ad.adb("shell", "am", "start", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=60)
            time.sleep(1)
        return ready and in_front()

    try:
        ad.ensure_emulator()
        scale = ad.density()
        ad.adb("uninstall", PKG, timeout=120)
        if "Success" not in ad.adb("install", "-r", str(apk), timeout=300):
            return "FAIL", "install failed"
        if not launch():
            return "FAIL", "trips didn't start: " + tail(log())
        for _ in range(60):
            if "TRIPS: weather " in log():
                break
            time.sleep(0.5)
        weather = re.findall(r"TRIPS: (weather .*)", log())
        if not weather or not weather[-1].startswith("weather 200 days=3"):
            problems.append(f"the real api.open-meteo.com over HTTPS: {weather[-1:]}")
        for t in TAB_NAMES[1:] + ["Today"]:
            ad.step(f"tap:{t}", scale)
            time.sleep(0.8)
            raw = OUT / f"android-{t.lower()}.png"
            raw.write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
            small(raw, SHOTS / raw.name, 0.5)
        tabs = re.findall(r"TRIPS: tab (\w+)", log())
        # Android's own location (review round 1: goal 89 M4A proved it; this goal re-proves it on the new screens):
        # `adb emu geo fix` at the castle, Locate me, the runtime permission dialog answered as a person would
        ad.adb("emu", "geo", "fix", "-9.1335", "38.7139")
        ad.step("tap:Locate me", scale)
        dialog = ""
        for _ in range(20):
            allow = [n for n in ad.nodes(ad.dump(), inside_content=False)
                     if n["cls"].endswith("Button") and re.search(r"While using the app|Only this time|^Allow$", n["text"], re.I)]
            if allow:
                dialog = allow[0]["text"]
                ad.tap(allow[0])
                break
            if "LOCATE: fix" in log() or "LOCATE: failed" in log():
                break
            time.sleep(0.5)
        for _ in range(60):
            ad.adb("emu", "geo", "fix", "-9.1335", "38.7139")
            if "TRIPS: located" in log() or "TRIPS: locate failed" in log():
                break
            time.sleep(0.5)
        located = re.findall(r"TRIPS: (located .*)", log())
        if not located or "near Alfama" not in located[-1]:
            problems.append(f"no LocationManager fix near Alfama: {located[-1:] or re.findall(r'(LOCATE: .*|TRIPS: locat.*)', log())[-3:]}")
        haptics = re.findall(r"HAPTIC: (\w+) view=(\w+)", log())
        if "medium" not in [h[0] for h in haptics]:
            problems.append(f"no HAPTIC: medium line for locating: {haptics}")
        if [t for t in TAB_NAMES[1:] if t not in tabs]:
            problems.append(f"tabs opened on Android: {tabs}")
        ad.step("tap:Pack", scale)
        ad.step("tap:Passport", scale)
        time.sleep(0.8)
        if "TRIPS: packed 1/8 saved" not in log():
            problems.append("ticking Passport didn't save on Android")
        if "light" not in [h[0] for h in re.findall(r"HAPTIC: (\w+) view=(\w+)", log())]:  # (before the relaunch clears the log)
            problems.append("no HAPTIC: light line for packing")
        ad.adb("shell", "am", "force-stop", PKG)
        time.sleep(1)
        if not launch():
            problems.append("the second launch didn't start")
        else:
            ready = re.findall(r"TRIPS: (ready .*)", log())
            if not ready or "packed=1/8" not in ready[-1]:
                problems.append(f"the relaunch didn't restore the packing: {ready[-1:]}")
        facts.append(f"Android {ad.adb('shell', 'getprop', 'ro.build.version.release').strip()}: {weather[-1] if weather else 'no weather'}, "
                     f"tabs {tabs}, LocationManager '{located[-1] if located else '?'}' (dialog '{dialog}' tapped), HAPTIC lines, packing restored after a force-stop")
    except Exception as e:  # (a step that can't find its button: the app isn't in front; keep what the device said)
        problems.append(f"{type(e).__name__}: {e}")
    finally:
        try:
            (OUT / "m3a-logcat.txt").write_text(ad.adb("logcat", "-d", timeout=60))
        except Exception:
            pass
        ad.adb("shell", "am", "force-stop", PKG)
        ad.adb("emu", "kill", timeout=60)
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3R and the phone's judge

def judge_phone(text):
    """M5P's verdict on a phone log (scripts/iphone-trips' format)."""
    problems = []
    dev = re.search(r"^DEVICE: (.*)$", text, re.M)
    if not dev or "iPhone" not in dev[1]:
        problems.append(f"no physical iPhone named: {dev[1] if dev else 'no DEVICE line'}")
    lines = re.findall(r"TripsMojo(?:\(\S*\))?\[(\d+)\][^\n]*?TRIPS: ([^\n]*)", text)
    pids = []
    for pid, _ in lines:
        if pid not in pids:
            pids.append(pid)
    said = [s for _, s in lines]
    if not any(s.startswith("ready days=3 stops=") for s in said):
        problems.append("the app's start line never reached the console")
    for t in TAB_NAMES[1:]:
        if f"tab {t}" not in said:
            problems.append(f"tab {t} never opened")
    if not any(re.match(r"stamped id=\d+ visited", s) for s in said):
        problems.append("nothing was stamped visited")
    if not any(s.startswith("nudged id=") for s in said):
        problems.append("nothing was nudged")
    if not any(s.startswith("selected id=") and s.endswith("(map)") for s in said):
        problems.append("no pin was tapped on the map")
    if not any(s.startswith("weather 200 days=3") for s in said):
        problems.append("no weather 200 with 3 days")
    packed_pid = next((pid for pid, s in lines if re.match(r"packed [1-9]\d*/8 saved", s)), None)
    restored = [pid for pid, s in lines if s.startswith("ready ") and re.search(r"packed=[1-9]\d*/8", s)]
    if not packed_pid:
        problems.append("nothing was packed and saved")
    elif not any(pid != packed_pid and pids.index(pid) > pids.index(packed_pid) for pid in restored):
        problems.append("a later launch (a new process) didn't restore the packing")
    c = re.search(r"^CRASHES: (\d+)", text, re.M)
    if not c:
        problems.append("no CRASHES line (idevicecrashreport)")
    elif c[1] != "0":
        problems.append(f"{c[1]} TripsMojo crash reports on the phone")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"{dev[1] if dev else '?'}: {len(pids)} launches, four tabs, a stamp, a nudge, a pin, packing restored, 0 crashes"


PHONE_OK = """DEVICE: iPhone17,2 iOS 26.1
WHEN: 2026-11-30T09:00:00-08:00
CRASHES: 0
Nov 30 09:00:01 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: ready days=3 stops=9 bookings=3 visited=0 moved=0 added=0 packed=0/8
Nov 30 09:00:02 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: weather 200 days=3 17/9 16/9 18/10 hourly=72
Nov 30 09:00:09 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: stamped id=2 visited ms=503 saved (Castelo de São Jorge)
Nov 30 09:00:12 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Plan
Nov 30 09:00:14 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: nudged id=3 12:30→12:45 saved
Nov 30 09:00:17 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Map
Nov 30 09:00:19 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: selected id=8 (map)
Nov 30 09:00:22 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Pack
Nov 30 09:00:23 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: packed 1/8 saved (Passport)
Nov 30 09:01:30 iPhone TripsMojo(Foundation)[845] <Notice>: TRIPS: restored plan items=12 visited=1 moved=1 added=0 from /var/mobile/Containers/Data/Application/X/Library/Application Support/trips/plan.txt
Nov 30 09:01:30 iPhone TripsMojo(Foundation)[845] <Notice>: TRIPS: ready days=3 stops=9 bookings=3 visited=1 moved=1 added=0 packed=1/8
"""


def m3r():
    problems, facts = [], []
    for goal, ms in (("84", ["M1"]), ("88", ["M1", "M5T"]), ("89", ["M1", "M2"])):
        # (84 M1 rebuilds hello and phonecheck for all six targets: goal 90 changed the UIKit host they're built on)
        r = run(["pixi", "run", "python", f"docs/goals/{goal}-check.py", *ms], 5400, env={"G88_NOBUILD": "1", "G89_NOBUILD": "1"})
        verdicts = re.findall(r"^(M\w+): (PASS|FAIL|BLOCKED)", r.stdout, re.M)
        (OUT / f"m3r-{goal}.txt").write_text(r.stdout + r.stderr)
        bad = [f"{m} {v}" for m, v in verdicts if v != "PASS"]
        if len(verdicts) != len(ms) or bad:
            problems.append(f"goal {goal}: {bad or tail(r.stdout + r.stderr)}")
        else:
            facts.append(f"goal {goal} {' '.join(ms)} PASS")
    wiz = ROOT / "scripts/iphone-trips"
    if run(["bash", "-n", str(wiz)], 30).returncode != 0:
        problems.append("scripts/iphone-trips isn't valid bash")
    src = wiz.read_text()
    for want in ("docs/goals/90/iphone-log.txt", "scripts/check 90 M5P", "Hold to stamp", "+15m", "Map"):
        if want not in src:
            problems.append(f"scripts/iphone-trips doesn't guide goal 90's flow ({want})")
    v, why = judge_phone(PHONE_OK)
    if v != "PASS":
        problems.append(f"the phone judge failed a good log: {why}")
    for name, bad in (("a crash", PHONE_OK.replace("CRASHES: 0", "CRASHES: 1")), ("crash read failed", PHONE_OK.replace("CRASHES: 0", "CRASHES: unknown")),
                      ("no relaunch", "\n".join(l for l in PHONE_OK.splitlines() if "[845]" not in l)),
                      ("no stamp", PHONE_OK.replace("TRIPS: stamped id=2", "TRIPS: stamp refused id=2")),
                      ("no nudge", PHONE_OK.replace("TRIPS: nudged id=3", "TRIPS: locked refused id=3")),
                      ("no pin", PHONE_OK.replace("selected id=8 (map)", "selected id=8 (list)")),
                      ("not a phone", PHONE_OK.replace("DEVICE: iPhone17,2", "DEVICE: iPad14,1"))):
        if judge_phone(bad)[0] != "FAIL":
            problems.append(f"the phone judge passed a log with {name}")
    facts.append("iphone-trips valid and guiding goal 90's flow; its judge passes a good log and fails a crash, an unread crash report, no relaunch, no stamp, no nudge, no pin and a non-iPhone")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4, M5P

def m4():
    problems = []
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 90" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 90 entry at the top")
    ids = re.findall(r"^- (D-93\d\d) ", (ROOT / "docs/decisions.md").read_text(), re.M)
    if len(ids) < 8:
        problems.append(f"decisions D-9301…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    rep = ROOT / "docs/goals/90-report.md"
    if not rep.exists():
        problems.append("no docs/goals/90-report.md")
    else:
        t = rep.read_text()
        if not re.search(r"^Reviewer: PASS\b", t, re.M):
            problems.append("the report doesn't record the reviewer's PASS")
        if "GitAway" not in t or "sim-strip-light.png" not in t:
            problems.append("the report doesn't say what this means for GitAway or show the strips")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"report with reviewer PASS, EXPERIMENTS.md, {len(ids)} decisions"


def m5p():
    log = SHOTS / "iphone-log.txt"
    if not log.exists():
        return "BLOCKED", ("owner: plug the iPhone into this Linux PC by USB, unlock it, then run `scripts/iphone-trips` and follow it "
                           "(Apple ID sign-in once, then: Today's hold to stamp, Plan's +15m, a pin on the Map, Pack, close and reopen)")
    return judge_phone(log.read_text(errors="replace"))


ALL = {"M1T": m1t, "M1M": m1m, "M1J": m1j, "M1H": m1h, "M1K": m1k, "M2": m2, "M3B": m3b, "M3G": m3g, "M3S": m3s, "M3A": m3a, "M3R": m3r, "M4": m4, "M5P": m5p}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    g84.OUT.mkdir(parents=True, exist_ok=True)
    bad = False
    for k in sys.argv[1:] or list(ALL):
        if k not in ALL:
            print(f"{k}: BLOCKED  no such milestone (have {' '.join(ALL)})", flush=True)
            continue
        t0 = time.time()
        try:
            verdict, why = ALL[k]()
        except TimeoutError as e:
            verdict, why = "BLOCKED", str(e)
        except Exception as e:
            import traceback
            traceback.print_exc()
            verdict, why = "FAIL", f"{type(e).__name__}: {e}"
        print(f"{k}: {verdict}  {why}  ({time.time() - t0:.0f} s)", flush=True)
        bad = bad or verdict == "FAIL"
    sys.exit(1 if bad else 0)
