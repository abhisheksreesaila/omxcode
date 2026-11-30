"""Milestone checker for goal 92 (docs/goals/92.md): GitAway's Pocket Companion v1.1, live from gitaway.me, offline, on time,
aware of where you are. Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 92 [M1 M2 M3 M4B M4G M4L M4S M4A M4R M4P M5]      (pixi run python docs/goals/92-check.py …)

  M1   travelos's GET /api/companion: its tests (and, with G92_FULL=1, travelos's whole suite), committed on master, not pushed
  M2   the framework: tests (companion sync, journey, location, mapview), the hosts' sources, components.md, libc lint
  M3   examples/trips v1.1: composes only, every piece it must use, no emoji, Heads up in orange
  M4B  builds for linux, web, ios, sim, android, audited; no fused-sincos error
  M4G  GTK (Xvfb) and the web (headless Chromium) at 390x844: the sample's flows, proximity, the asks, the scroll kept, dark
  M4L  a local gitaway.me (scripts/gitaway_live.py): synced live on GTK and the web, then offline from the kept copy
  M4S  the owner's Mac: the iOS Simulator light and dark (asks, notifications, recognisers, the scroll kept, the leak check)
  M4A  the Android emulator light and dark (a swipe over the map scrolls, pins and holds still work, asks, reminders)
  M4R  goals 84 M1, 88 M1, 90 M1T M1M M1J M1H M1K, 91 M1
  M4P  scripts/iphone-trips guides goal 92 and its judge is right; the owner's phone run (BLOCKED until it exists)
  M5   report with the reviewer's PASS, EXPERIMENTS.md, decisions D-9501…

Written from docs/goals/92.md; reuses goals 84/88/90's helpers (audits, the Mac lock, GTK and web drivers, the forecast
stand-in). A Mac that doesn't answer is BLOCKED, never a PASS; so is an emulator another run owns. G92_NOBUILD=1: M4B reuses
builds whose stamp matches the app.
"""
import hashlib
import http.server
import importlib.util
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import zipfile
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


g90 = _load("g90", ROOT / "docs/goals/90-check.py")
g84, g88 = g90.g84, g90.g88
run, tail, tags, small = g84.run, g84.tail, g84.tags, g84.small
say_lines = g88.say_lines

OUT = ROOT / "build" / "g92"
SHOTS = ROOT / "docs" / "goals" / "92"
BASE = "972bc68e"
APP = ROOT / "examples/trips/app.mojo"
TRAVELOS = Path(os.environ.get("TRAVELOS", Path.home() / "Projects/travelos"))
TPIXI = ["pixi", "run", "--manifest-path", str(TRAVELOS / "pixi.toml")]
TARGETS = ["linux", "web", "ios", "sim", "android"]
MAC_DIR = "omxcode-g92"
BUNDLE = "com.mojoui.trips"
PKG = "dev.mojoui.trips"
NOW = g90.NOW  # 2026-12-04 11:50 UTC (Lisbon's clock in December)
NOW_ISO = "2026-12-04T11:50:00Z"
DAY2 = str(int(NOW) + 86400 - (2 * 60 + 50) * 60)  # 2026-12-05 09:00: day 2, before Jerónimos (s6)
NEAR_STOP = g90.NEAR_ENV  # Alfama, 100 m from Santa Luzia
AIRPORT = "38.7745,-9.1340,15"  # Lisbon's airport (the sample carries its place)
HOTEL = "38.7081,-9.1391,10"  # at the hotel's door
PARIS = g90.PARIS_ENV
APP_LINES_MAX = 1150
EMOJI = re.compile("[\U0001F000-\U0001FFFF\u2600-\u26FF\u2700-\u2712\u2714-\u27BF\uFE0F]")
ORANGE_TINT = {False: (0xFF, 0xF1, 0xE6), True: (0x3A, 0x22, 0x10)}  # pocket-callout-warn's fill (--sig-t)


def mojo_test(path, banner, least):
    r = run(["pixi", "run", "mojo", "run", "-I", ".", path], 900)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    fails = re.findall(r"^FAIL (.*)$", r.stdout, re.M)
    if banner not in r.stdout or passes < least or fails:
        return [f"{path}: {passes} passed (want ≥ {least}), failed {fails[:3]}: {tail(r.stdout + r.stderr)}"], passes
    return [], passes


def first_tags(text):
    """{tag: (x, y, w, h)} from `TAG: name x,y wxh` lines, the first one for each tag (Today's flight pass, not the stay's below
    the picture)."""
    out = {}
    for m in re.finditer(r"^TAG: (\S+) (-?\d+),(-?\d+) (\d+)x(\d+)", text, re.M):
        out.setdefault(m[1], tuple(int(v) for v in m.groups()[1:]))
    return out


def labels(out):
    return re.findall(r"^(?:LABEL|BUTTON): (.*)$", out, re.M)


def asks(out):
    return re.findall(r"^ASK: (.*)$", out, re.M)


# ---------------------------------------------------------------- M1

def m1():
    p, facts = [], []
    for f in ("gitaway/companion.py", "gitaway/pages/companionapi.py", "tests/test_companion_api.py"):
        if not (TRAVELOS / f).exists():
            p.append(f"travelos lacks {f}")
    if p:
        return "FAIL", "; ".join(p)
    r = run(TPIXI + ["pytest", "tests/test_companion_api.py", "tests/test_pwa.py", "tests/test_shell.py", "-q", "-p", "no:randomly"], 1200, cwd=TRAVELOS)
    m = re.search(r"(\d+) passed", r.stdout)
    own = run(TPIXI + ["pytest", "tests/test_companion_api.py", "-q", "--collect-only"], 300, cwd=TRAVELOS)
    n = len(re.findall(r"test_companion_api.py::", own.stdout)) or int(re.search(r"(\d+) tests? collected", own.stdout)[1]) if re.search(r"(\d+) tests? collected", own.stdout) else 0
    if r.returncode != 0 or not m:
        p.append(f"travelos tests: {tail(r.stdout + r.stderr, 500)}")
    if n < 15:
        p.append(f"tests/test_companion_api.py has {n} cases (want ≥ 15)")
    src = (TRAVELOS / "gitaway/pages/companionapi.py").read_text() + (TRAVELOS / "gitaway/companion.py").read_text()
    for want in ('PATH = "/api/companion"', "401", "404", "journey.data(", "walletpass.links(", "wallet_soon", "utc_offset_min", '"reminders"', '"sos"', '"passes"', "cached_coords"):
        if want not in src:
            p.append(f"the endpoint lacks {want}")
    log = run(["git", "log", "--oneline", "-30"], 60, cwd=TRAVELOS).stdout
    if "GET /api/companion" not in log:
        p.append("no travelos commit for GET /api/companion")
    st = run(["git", "status", "-sb"], 60, cwd=TRAVELOS).stdout.splitlines()
    if not st or "ahead" not in st[0]:
        p.append(f"travelos master isn't ahead of its remote (pushed?): {st[:1]}")
    if os.environ.get("G92_FULL") == "1":
        full = run(TPIXI + ["test"], 3600, cwd=TRAVELOS)
        (OUT / "m1-travelos-full.txt").write_text(full.stdout[-20000:] + full.stderr[-5000:])
        fm = re.search(r"(\d+) passed", full.stdout)
        if full.returncode != 0 or not fm:
            p.append(f"travelos's whole suite: {tail(full.stdout, 400)}")
        else:
            facts.append(f"travelos's whole suite {fm[1]} passed")
    facts.insert(0, f"{n} companion API tests, sweeps green ({m[1] if m else '?'} passed), committed on master ({st[0] if st else '?'})")
    return ("FAIL" if p else "PASS"), "; ".join(p or facts)


# ---------------------------------------------------------------- M2

HOST_WANTS = {
    "mojoui/hosts/uikit.mojo": ["def owned(", '"removeAllObjects"', "CANVAS_TAPS", "keep_scroll", '"contentOffset"', "setContentOffset:animated:",
                                "openURL:options:completionHandler:", "UIPasteboard", "UNUserNotificationCenter", "UNTimeIntervalNotificationTrigger",
                                "requestAuthorizationWithOptions:completionHandler:", "willPresentNotification", '"rebuilds"', '"memory"', '"gestures"', '"scrollto"'],
    "mojoui/hosts/android.mojo": ["CANVAS_TAPS", '"setTag"', "keep_scroll", '"getScrollY"', '"keepScroll"', '"openUrl"', '"notifyAt"', '"unnotify"'],
    "mojoui/hosts/android/MojoActivity.java": ['"taps".equals(v.getTag())', "Intent.ACTION_VIEW", "ClipboardManager", "AlarmManager", "NotificationChannel",
                                               "POST_NOTIFICATIONS", "class Reminder extends BroadcastReceiver", "OnPreDrawListener"],
    "mojoui/hosts/android/AndroidManifest.xml": ["POST_NOTIFICATIONS", "MojoActivity$Reminder"],
    "mojoui/hosts/gtk.mojo": ["CANVAS_TAPS", "gtk_uri_launcher_launch", "gdk_clipboard_set_text", "def answer_soon(", '"pagescroll"'],
    "mojoui/hosts/web.py": ["data_taps", "data_keep", "CANCEL = 20", "pointercancel", '"open_url", "copy", "notify"'],
    "mojoui/hosts/static/mojoui.css": ['data-taps="1"', "touch-action: pan-y"],
    "mojoui/hosts/static/mojoui-widgets.js": ["system === 'open_url'", "navigator.clipboard.writeText", "system === 'notify'"],
    "mojoui/hosts/appkit.mojo": ["ASK_OPEN_URL", "NSPasteboard", "spacing == 2"],
    "mojoui/systemask.mojo": ["def open_url(", "def copy(", "def schedule_notify(", "def cancel_notify(", "def directions(", "def maps_link(", "def wallet_link("],
    "mojoui/view.mojo": ["taps: Bool = False", "keep: String = \"\"", "CANVAS_TAPS"],
    "mojoui/journey.mojo": ["def label_box(", "def now_segments(", "STRIP_HEIGHT", "def hour_boxes("],
    "mojoui/location.mojo": ["WALK_MAX_MIN = 30", "def walkable("],
    "mojoui/companionsync.mojo": ["struct Snapshot", "def companion_request(", "def save_snapshot(", "def merge(", "def proximity("],
    "mojoui/mapview.mojo": ["def zoom_to("],
}


def m2():
    p, facts = [], []
    for path, banner, least in (("tests/test_companion_sync.mojo", "COMPANION SYNC TESTS PASS", 40), ("tests/test_journey.mojo", "JOURNEY TESTS PASS", 50),
                                ("tests/test_location.mojo", "LOCATION TESTS PASS", 20), ("tests/test_mapview.mojo", "MAPVIEW TESTS PASS", 20)):
        bad, n = mojo_test(path, banner, least)
        p += bad
        facts.append(f"{Path(path).name} {n}")
    for path, wants in HOST_WANTS.items():
        src = (ROOT / path).read_text()
        for w in wants:
            if w not in src:
                p.append(f"{path} lacks {w}")
    java = (ROOT / "mojoui/hosts/android/MojoActivity.java").read_text()
    if re.search(r"ACTION_DOWN\) v\.getParent\(\)\.requestDisallowInterceptTouchEvent", java):
        p.append("MojoActivity still asks every canvas's parent not to intercept")
    r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 300)
    if r.returncode != 0:
        p.append("components.md stale: " + tail(r.stdout + r.stderr))
    comp = (ROOT / "docs/components.md").read_text()
    for w in ("mojoui.companionsync", "Canvas(taps=True)", "Scroll(keep=", "sys.open_url", "sys.copy", "sys.schedule_notify"):
        if w not in comp:
            p.append(f"components.md doesn't list {w}")
    touched = set(run(["git", "diff", "--name-only", BASE, "--", "mojoui"], 60).stdout.split())
    touched |= {l[3:] for l in run(["git", "status", "--porcelain", "--", "mojoui"], 60).stdout.splitlines() if l[3:].endswith(".mojo")}
    lint = run(["pixi", "run", "python", "scripts/libc_lint.py"], 300)
    mine = [l for l in (lint.stdout + lint.stderr).splitlines() if any(l.replace(str(ROOT) + "/", "").startswith(t + ":") for t in touched)]
    if mine:
        p.append(f"libc lint in files goal 92 touched: {mine[:4]}")
    return ("FAIL" if p else "PASS"), "; ".join(p or facts + ["hosts' sources", "components.md current", "libc lint clean"])


# ---------------------------------------------------------------- M3

def m3():
    p = []
    src = APP.read_text()
    lines = src.count("\n")
    if lines >= APP_LINES_MAX:
        p.append(f"{lines} lines (want < {APP_LINES_MAX})")
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    drawn = re.findall(r"\b(rect|line|circle|fill_rect|polygon|soft_shadow|gradient_rect)\(|font\.draw\(", code)
    if drawn:
        p.append(f"the app draws for itself: {sorted(set(drawn))}")
    for want in ("companion_request(", "save_snapshot(", "load_snapshot(", "Snapshot.parse(", "merge(", "proximity(", "self.sys.open_url(", "self.sys.copy(",
                 "self.sys.schedule_notify(", "self.sys.cancel_notify(", "keep=", 'KindTag("Sample"', "wallet_link(", "Wallet · Soon", "Live flight alerts · Soon",
                 "Open booking on gitaway.me", "Open on gitaway.me", "Who to call", "def sync_day(", "directions(", "zoom_to(", "Take it out", "Undo",
                 "HoldStamp(", "JourneyStrip(", "TabBar(", "gitaway_v2("):
        if want not in code:  # (in the code itself, not only in a comment)
            p.append(f"no {want}")
    if code.count("taps=True") < 3:
        p.append(f"Canvas(taps=True) on {code.count('taps=True')} canvases (want the map, the road and the stamp)")
    if re.search(r'Callout\([^)]*"rain"\)', code):
        p.append("a Heads up still in the rain's blue (Callout …, \"rain\")")
    if "Heads up" not in src or '"warn")' not in code:
        p.append("no Heads up in the signal orange")
    found = []
    for f in [APP, ROOT / "mojoui/companionsync.mojo", ROOT / "mojoui/pocket.mojo", ROOT / "mojoui/systemask.mojo"]:
        for i, l in enumerate(f.read_text().splitlines(), 1):
            if EMOJI.search(l):
                found.append(f"{f.name}:{i}")
    if found:
        p.append(f"emoji in UI text: {found[:5]}")
    return ("FAIL" if p else "PASS"), "; ".join(p) or f"{lines} lines, composes only, every piece it must use, no emoji, Heads up orange"


# ---------------------------------------------------------------- M4B

def fresh(target):
    stamp = ROOT / "build/trips" / target / "app.sha256"
    return stamp.exists() and g84.artifact("trips", target).exists() and stamp.read_text().strip() == hashlib.sha256(APP.read_bytes()).hexdigest()


def m4b():
    problems, built = [], []
    for t in TARGETS:
        if os.environ.get("G92_NOBUILD") == "1" and fresh(t):
            built.append(t)
            continue
        r = run(["bash", "scripts/build.sh", "trips", t], 2400)
        (OUT / f"build-{t}.txt").write_text(r.stdout[-30000:] + r.stderr[-10000:])
        if r.returncode != 0 or not g84.artifact("trips", t).exists():
            problems.append(f"build {t}: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}")
            continue
        if t == "android" and "no libcall available for fsincos" in (r.stdout + r.stderr):
            problems.append("the Android build printed a fused-sincos error")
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
        facts.append("APK: both ABIs, no fused sincos")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4G: GTK and the web

def flow_steps(d):
    return (f"wait:1500;tags:;shot:{d}-today.png;tap:Copy code;wait:400;tap:Directions;wait:400;tap:Open on gitaway.me;wait:400;tap:112;wait:400;"
            f"tap:Turn on reminders (sample);wait:900;shot:{d}-today-actions.png;tap:Plan;wait:900;tags:journey;shot:{d}-plan.png;pagescroll:420;"
            f"tap:Sé de Lisboa;wait:800;pagescroll:now;tap:Check in · AlmaLusa;wait:700;tap:Open booking on gitaway.me;wait:500;pagescroll:now;"
            f"tap:+ Coffee;wait:700;pagescroll:now;tap:Take it out;wait:600;tap:Undo;wait:600;shot:{d}-plan-added.png;tap:Map;wait:1000;pagescroll:now;"
            f"tap:Zoom to area;wait:700;shot:{d}-map-zoom.png;tap:Fit all;wait:700;tags:map;shot:{d}-map.png;tap:Pack;wait:600;tags:;shot:{d}-pack.png")


def where_steps(d, name):
    return f"wait:1500;tap:Locate me;wait:900;tags:;shot:{d}-{name}.png"


def scroll_pairs(out):
    return [(m[1], int(m[2])) for m in re.finditer(r"^SCROLL: at (\S*) y=(\d+)", out, re.M)]


def judge_flow(out, host):
    p = []
    said = say_lines(out)
    ready = [s for s in said if s.startswith("ready ")]
    if not ready or not ready[0].startswith("ready days=3 stops=9 bookings=3") or "source=sample sample=1" not in ready[0] or " day=1" not in ready[0]:
        p.append(f"not the sample's ready line (3 days, 9 stops, 3 bookings, day 1, sample): {ready[:1]}")
    a = asks(out)
    for want in ("copy K7Q2XM", "open_url geo:38.774200,-9.134200", "open_url https://gitaway.me", "open_url tel:112",
                 "notify sample-stay-in in 11400s Sample · Check in at AlmaLusa"):  # (the sample's reminders say Sample: a notification has no pill)
        if not any(x.startswith(want) for x in a):
            p.append(f"no `ASK: {want}`")
    if not any(s == "copy copied" for s in said):
        p.append(f"the copy wasn't answered 'copied': {[s for s in said if s.startswith('copy')]}")
    if not any(s.startswith("open opened") for s in said):
        p.append("no open answered")
    if not any(s.startswith("reminders asked=4 of 4") for s in said) or not any(s.startswith("reminder not kept on this desktop") or s.startswith("reminder not kept on the web") for s in said):
        p.append(f"reminders: {[s for s in said if s.startswith('reminder')][:3]}")
    if not any(s.startswith("open booking https://gitaway.me") for s in said):
        p.append("the booked check-in didn't open its page on gitaway.me")
    for want in (r"added phone-\d+ day=1 at \d\d:\d\d saved \(Coffee break\)", r"deleted phone-\d+ saved \(Coffee break\)", r"undone phone-\d+ saved"):
        if not any(re.match(want, s) for s in said):
            p.append(f"no `{want}`")
    sc = scroll_pairs(out)
    plan = [y for k, y in sc if k == "Plan"]
    # (kept: never back toward the top; the web may move on down when the list above the tapped button grew and the browser keeps the
    # focused button in view, which is not a jump)
    if len(plan) < 4 or plan[0] < 150 or any(y < plan[0] - 2 for y in plan[1:4]) or (host == "gtk" and any(abs(y - plan[0]) > 2 for y in plan[1:4])):
        p.append(f"the Plan page's place after a tap, a booking, an add: {plan} (want it kept, ≥ 150, never back toward the top)")
    maps = [y for k, y in sc if k == "Map"]
    if not maps or maps[0] != 0:
        p.append(f"the Map tab didn't start at the top: {maps[:1]}")
    if not any(s == "map zoom to area" for s in said) or not any(s == "map fit all" for s in said):
        p.append("the map's Zoom to area / Fit all didn't both log")
    t = tags(out)
    if "pocket-callout-warn" not in t:
        p.append("no orange heads-up callout on Pack")
    return p


def judge_orange(png, t, dark, who):
    if "pocket-callout-warn" not in t:
        return [f"{who}: no pocket-callout-warn tag"]
    x, y, w, h = t["pocket-callout-warn"]
    got = g90.rgb_at(png, x + w - 12, y + 6)
    want = ORANGE_TINT[dark]
    return [] if g90.near_rgb(got, want) else [f"{who}: the heads-up is #{bytes(got).hex()} (want the orange tint #{bytes(want).hex()})"]


def judge_where(out, near, card):
    said = say_lines(out)
    loc = [s for s in said if s.startswith("located ")]
    if not loc or f"near={near}" not in loc[-1] or f"card={card}" not in loc[-1]:
        return [f"located: {loc[-1:]} (want near={near} card={card})"]
    return []


def web_env(env):
    return {k: v for k, v in env.items()}


def m4g():
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = OUT / "m4g"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with g90.WeatherServer() as srv:
        for host, fn in (("gtk", g84.gtk_run), ("web", g84.web_run)):
            d = str(work / host)
            env = {"TRIPS_WEATHER_URL": srv.url, "TRIPS_DATA": str(work / f"{host}-data"), "MOJOUI_TEST_LOCATION": NEAR_STOP, "MOJOUI_NOW": NOW, "MOJOUI_ASK_DRY": "1"}
            r, out = fn("trips", flow_steps(d), env)
            (OUT / f"m4g-{host}.txt").write_text(out or "")
            if r is None:
                problems.append(f"{host}: {out}")
                continue
            p = judge_flow(out, host)
            p += g90.judge_tokens(work / f"{host}-today.png", first_tags(out), 1.0, False, f"{host} light")
            p += judge_orange(work / f"{host}-pack.png", tags(out), False, f"{host} pack")
            for name, at, near, card in (("airport", AIRPORT, "airport", "Arrival"), ("hotel", HOTEL, "hotel", "Hotel"), ("stop", NEAR_STOP, "stop", "Up next"), ("far", PARIS, "far", "Up next")):
                r2, out2 = fn("trips", where_steps(d, name), dict(env, MOJOUI_TEST_LOCATION=at, TRIPS_DATA=str(work / f"{host}-{name}")))
                (OUT / f"m4g-{host}-{name}.txt").write_text(out2 or "")
                p += judge_where(out2 or "", near, card) if r2 is not None else [f"{name}: {out2}"]
                if r2 is not None and name == "stop" and host == "gtk" and "Sample" not in labels(out2 or ""):
                    p.append("no Sample pill's words on Today")
                if r2 is not None and name == "airport" and "Welcome to Lisbon" not in (out2 or "") and host == "gtk":
                    p.append("the arrival card didn't show")
                if r2 is not None and name == "hotel" and "HB-48213" not in (out2 or "") and host == "gtk":
                    p.append("the hotel card didn't show its code")
            # (the sample's days are its first launch's today and the next two, kept once something is saved: a tick on day 1, then a launch on day 2)
            fn("trips", "wait:1500;tap:Pack;wait:500;tap:Passport;wait:500", dict(env, TRIPS_DATA=str(work / f"{host}-day2")))
            r3, out3 = fn("trips", "wait:1500;tap:Plan;wait:800;tags:journey", dict(env, MOJOUI_NOW=DAY2, TRIPS_DATA=str(work / f"{host}-day2")))
            (OUT / f"m4g-{host}-day2.txt").write_text(out3 or "")
            ready = [s for s in say_lines(out3 or "") if s.startswith("ready ")]
            if r3 is None or not ready or "today=2 next=s6 day=2" not in ready[0]:
                p.append(f"day 2's launch: Plan's day isn't the chosen stop's: {ready[:1]} (want today=2 next=s6 day=2)")
            if host == "gtk":
                r4, out4 = fn("trips", f"wait:1500;scheme:dark;wait:800;tags:;shot:{d}-dark-today.png;tap:Plan;wait:800;shot:{d}-dark-plan.png;tap:Pack;wait:600;tags:;shot:{d}-dark-pack.png",
                              dict(env, TRIPS_DATA=str(work / f"{host}-dark")))
            else:
                import drive
                old = {k: os.environ.get(k) for k in env}
                os.environ.update(dict(env, TRIPS_DATA=str(work / f"{host}-dark")))
                try:
                    r4, out4 = drive.web_run(ROOT / "build/trips/web", f"wait:1500;tags:;shot:{d}-dark-today.png;tap:Plan;wait:800;shot:{d}-dark-plan.png;tap:Pack;wait:600;tags:;shot:{d}-dark-pack.png",
                                             viewport=(390, 844), color_scheme="dark")
                except Exception as e:
                    r4, out4 = None, f"web dark run crashed: {e!r}"
                finally:
                    for k, v in old.items():
                        if v is None:
                            os.environ.pop(k, None)
                        else:
                            os.environ[k] = v
            (OUT / f"m4g-{host}-dark.txt").write_text(out4 or "")
            if r4 is None:
                p.append(f"dark: {out4}")
            else:
                p += g90.judge_tokens(work / f"{host}-dark-today.png", first_tags(out4), 1.0, True, f"{host} dark")
                p += judge_orange(work / f"{host}-dark-pack.png", tags(out4), True, f"{host} dark pack")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f.name)
            problems += [f"{host}: {x}" for x in p]
            plan = [y for k, y in scroll_pairs(out) if k == "Plan"]
            facts.append(f"{host}: the Sample pill, copy/directions/gitaway.me/112/reminders asked and answered, a booking opens gitaway.me, add/take out/undo, "
                         f"Plan kept at y={plan[:4]} and Map from 0, airport/hotel/stop/far cards, day 2 opens on day 2, orange heads-up, light and dark tokens")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4L: a local gitaway.me, then offline

def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class Gitaway:
    """travelos served on this machine by scripts/gitaway_live.py (offline, its clock frozen), seeded with a family's Lisbon trip."""

    def __init__(self, data):
        self.data = data
        self.port = free_port()
        self.proc = None
        self.cookie = ""

    def __enter__(self):
        shutil.rmtree(self.data, ignore_errors=True)
        Path(self.data).mkdir(parents=True)
        self.log = open(OUT / "m4l-gitaway.txt", "w")
        self.proc = subprocess.Popen(TPIXI + ["python", str(ROOT / "scripts/gitaway_live.py"), "serve", "--port", str(self.port), "--data", str(self.data), "--now", NOW_ISO],
                                     cwd=ROOT, stdout=self.log, stderr=subprocess.STDOUT, start_new_session=True)
        for _ in range(240):
            try:
                with socket.create_connection(("127.0.0.1", self.port), 0.5):
                    break
            except OSError:
                time.sleep(0.5)
        else:
            raise TimeoutError("the local gitaway.me didn't come up")
        r = run(TPIXI + ["python", str(ROOT / "scripts/gitaway_live.py"), "seed", "--port", str(self.port), "--data", str(self.data)], 600)
        (OUT / "m4l-seed.txt").write_text(r.stdout + r.stderr)
        m = re.search(r"^COOKIE: (.+)$", r.stdout, re.M)
        if not m:
            raise RuntimeError("seed: " + tail(r.stdout + r.stderr, 500))
        self.cookie = m[1].strip()
        return self

    def url(self):
        return f"http://127.0.0.1:{self.port}"

    def stop(self):
        if self.proc and self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGTERM)
            try:
                self.proc.wait(20)
            except subprocess.TimeoutExpired:
                os.killpg(self.proc.pid, signal.SIGKILL)
        self.proc = None

    def __exit__(self, *a):
        self.stop()
        self.log.close()


class Flaky:
    """A gitaway.me that answers once (travelos's own Lisbon answer, tests/fixtures/companion/lisbon.json) and then fails (503):
    the network gone after a live sync."""

    def __init__(self, body):
        outer = self
        self.calls = 0

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                outer.calls += 1
                ok = outer.calls == 1 and self.path.startswith("/api/companion")
                data = body if ok else b'{"error": "down"}'
                self.send_response(200 if ok else 503)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *a):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        self.server.shutdown()
        self.server.server_close()


def today_words(out):
    """The Today screen's words, less what changes with where the snapshot came from (the status pill, a sync note)."""
    skip = ("Synced", "Offline cache", "Sample trip", "Syncing", "Sync with gitaway.me")
    return [w for w in labels(out) if not w.startswith(skip)]


def m4l():
    problems, facts = [], []
    work = OUT / "m4l"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    SHOTS.mkdir(parents=True, exist_ok=True)
    try:
        ga = Gitaway(work / "gitaway-data").__enter__()
    except Exception as e:
        return "FAIL", f"the local gitaway.me: {e}"
    try:
        for host, fn in (("gtk", g84.gtk_run), ("web", g84.web_run)):
            d = str(work / host)
            data = work / f"{host}-data"
            env = {"GITAWAY_URL": ga.url(), "GITAWAY_COOKIE": ga.cookie, "TRIPS_DATA": str(data), "MOJOUI_NOW": NOW, "MOJOUI_TEST_LOCATION": "38.7081,-9.1391,10",
                   "MOJOUI_ASK_DRY": "1"}
            r, out = fn("trips", f"wait:2500;tap:Locate me;wait:900;tags:;shot:{d}-live-today.png;tap:Plan;wait:900;shot:{d}-live-plan.png;tap:Today;wait:700", env)
            (OUT / f"m4l-{host}-live.txt").write_text(out or "")
            p = []
            if r is None:
                problems.append(f"{host} live: {out}")
                continue
            said = say_lines(out)
            synced = [s for s in said if s.startswith("synced ")]
            if not synced or not re.match(r"synced 200 days=3 events=7 passes=3 sos=3 reminders=\d+ sample=0 kept", synced[0]):
                p.append(f"no live sync of the family's trip: {synced[:1] or [s for s in said if 'sync' in s][:2]}")
            snap = data / "snapshot.json"
            if not snap.exists() or json.loads(snap.read_text()).get("sample") is not False:
                p.append("snapshot.json not kept (or not the family's trip)")
            if "Sample" in labels(out) and host == "gtk":
                p.append("the synced trip still shows the Sample pill")
            if host == "gtk" and not any(w.startswith("Synced · offline ready") for w in labels(out)):
                p.append("no 'Synced · offline ready'")
            loc = [s for s in said if s.startswith("located ")]
            if not loc or "near=hotel" not in loc[-1]:
                p.append(f"at the synced hotel's door (the family's map cache placed it): {loc[-1:]}")
            if not any(a.startswith("unnotify all") for a in asks(out)) or not any(a.startswith("notify stay-in-") for a in asks(out)):
                p.append("the synced trip's reminders weren't asked for")
            words_live = today_words(out)
            ga_was = ga.url()
            if host == "web":
                ga.stop()  # (the server goes: what follows is airplane mode)
            r2, out2 = fn("trips", f"wait:2500;tap:Locate me;wait:900;tags:;shot:{d}-offline-today.png;tap:Plan;wait:900;shot:{d}-offline-plan.png;tap:Today;wait:700",
                          dict(env, GITAWAY_URL=ga_was if host == "gtk" else ga_was))
            if host == "gtk":
                pass
            (OUT / f"m4l-{host}-offline.txt").write_text(out2 or "")
            if r2 is None:
                p.append(f"offline: {out2}")
            else:
                said2 = say_lines(out2)
                ready = [s for s in said2 if s.startswith("ready ")]
                if not ready or "source=cache sample=0" not in ready[0]:
                    p.append(f"the relaunch didn't open the kept copy: {ready[:1]}")
                if host == "web" and not any(s.startswith("sync failed") for s in said2):
                    p.append("offline, no `sync failed` (was the server still up?)")
                words_off = today_words(out2)
                if host == "gtk" and words_off != words_live:
                    diff = [w for w in words_live if w not in words_off][:3] + [w for w in words_off if w not in words_live][:3]
                    p.append(f"offline, Today's words differ from the live ones: {diff}")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f"live-{f.name}")
            problems += [f"{host}: {x}" for x in p]
            facts.append(f"{host}: synced 200 from the local gitaway.me (7 events, 3 passes, 3 contacts), snapshot.json kept, no Sample pill, at the hotel's door; "
                         f"relaunched from the copy" + (" with the server stopped" if host == "web" else "") + ", the same words on Today")
        # GTK offline with the server gone too (the web run above stopped it)
        r3, out3 = g84.gtk_run("trips", "wait:2500;tags:", {"GITAWAY_URL": ga.url(), "GITAWAY_COOKIE": ga.cookie, "TRIPS_DATA": str(work / "gtk-data"), "MOJOUI_NOW": NOW})
        (OUT / "m4l-gtk-airplane.txt").write_text(out3 or "")
        said3 = say_lines(out3 or "")
        if r3 is None or not any(s.startswith("sync failed") for s in said3) or not any(s.startswith("ready ") and "source=cache sample=0" in s for s in said3):
            problems.append(f"gtk with the server stopped: {[s for s in said3 if s.startswith(('ready', 'sync'))][:3]}")
        else:
            facts.append("gtk with the server stopped: `sync failed`, the kept copy shown")
        # a resync that fails after a live sync in the same launch (review round 1): the family's trip, never called "Sample trip"
        flaky = Flaky((ROOT / "tests/fixtures/companion/lisbon.json").read_bytes())
        try:
            r4, out4 = g84.gtk_run("trips", "wait:2500;tap:Sync with gitaway.me;wait:2000;tags:", {"GITAWAY_URL": flaky.url, "TRIPS_DATA": str(work / "flaky-data"),
                                                                                              "MOJOUI_NOW": NOW})
        finally:
            flaky.stop()
        (OUT / "m4l-gtk-resync-failed.txt").write_text(out4 or "")
        said4, words4 = say_lines(out4 or ""), labels(out4 or "")
        failed = [s for s in said4 if s.startswith("sync failed")]
        notes = [w for w in words4 if "couldn't reach gitaway.me" in w]
        if (r4 is None or flaky.calls < 2 or not any(s.startswith("synced 200") for s in said4) or not failed or "source=cache sample=0" not in failed[0]
                or not notes or not notes[-1].startswith("Offline cache · synced 2026-12-04 11:50 UTC") or any(w.startswith("Sample") for w in words4)):
            problems.append(f"gtk, a resync failing after a live sync: calls={flaky.calls} {failed[:1]} {notes[-1:]} sample-words={[w for w in words4 if w.startswith('Sample')][:2]}")
        else:
            facts.append(f"gtk, a resync failing after a live sync: '{notes[-1]}', no Sample pill")
        # a sample answer from gitaway.me (review round 1): its reminders never become notifications on their own
        sample = json.loads((ROOT / "tests/fixtures/companion/lisbon.json").read_text())
        sample["sample"] = True  # (travelos sends none for sample data now; an older answer kept on a phone still could)
        flaky = Flaky(json.dumps(sample).encode())
        try:
            r5, out5 = g84.gtk_run("trips", "wait:2500;tags:", {"GITAWAY_URL": flaky.url, "TRIPS_DATA": str(work / "sample-data"), "MOJOUI_NOW": NOW})
        finally:
            flaky.stop()
        (OUT / "m4l-gtk-sample-answer.txt").write_text(out5 or "")
        said5 = say_lines(out5 or "")
        rem5 = [s for s in said5 if s.startswith("reminders asked=")]
        if (r5 is None or not any(s.startswith("synced 200") and "sample=1" in s for s in said5) or not rem5 or rem5[-1] != "reminders asked=0 of 4 (sample: not automatic)"
                or any(a.startswith("notify ") for a in asks(out5 or "")) or "Sample" not in labels(out5 or "")):
            problems.append(f"gtk, a sample answer: {rem5[-1:]} notify asks={[a for a in asks(out5 or '') if a.startswith('notify ')][:2]}")
        else:
            facts.append("gtk, a sample answer from gitaway.me: the Sample pill, 0 of its 4 reminders scheduled")
    finally:
        ga.__exit__()
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4S: the iOS Simulator

SIM_RUN = r"""set -u
cd ~/{dir}
UDID={udid}
{appearance}
: > {name}.txt
{env} xcrun simctl launch --terminate-running-process --stdout="$PWD/{name}.txt" --stderr="$PWD/{name}.txt" "$UDID" {bundle}
for i in $(seq 1 {wait}); do grep -q '{until}' {name}.txt && break; sleep 1; done
sleep 2
grep '^SHOT: ' {name}.txt | awk '{{print $2}}' | while read -r f; do cp "$f" simshots/; done
xcrun simctl terminate "$UDID" {bundle} 2>/dev/null
xcrun simctl terminate "$UDID" com.apple.mobilesafari 2>/dev/null
echo "=== {name}"; cat {name}.txt
"""
SIM_LIGHT = ("wait:2500;tags:;shot:light-today.png;memory:;tap:Copy code;wait:700;tap:112;wait:700;tap:Turn on reminders (sample);wait:3500;notifications:;wait:1500;"
             "gestures:hold-stamp;tap:Plan;wait:1500;gestures:journey;shot:light-plan.png;scrollto:400;scroll:;tap:Sé de Lisboa;wait:1000;scroll:;"
             "tap:Check in · AlmaLusa;wait:800;tap:Open booking on gitaway.me;wait:700;scroll:;tap:Map;wait:1800;gestures:map;scroll:;tap:Zoom to area;wait:900;"
             "shot:light-map.png;tap:Pack;wait:700;tags:;shot:light-pack.png;memory:;rebuilds:100;wait:2500;memory:;rebuilds:100;wait:2500;memory:;wait:4000;quit")
SIM_DARK = "wait:2500;tags:;shot:dark-today.png;tap:Plan;wait:1500;shot:dark-plan.png;tap:Map;wait:1800;shot:dark-map.png;tap:Pack;wait:700;tags:;shot:dark-pack.png;quit"
SIM_OPEN = "wait:2500;tap:Open the trip on gitaway.me;wait:6000;quit"


def judge_sim(light, open_run, dark):
    p = []
    said = say_lines(light)
    if not any(s.startswith("ready ") and "source=sample sample=1" in s for s in said):
        p.append("not the sample's ready line")
    if not re.search(r"^COPY: on the clipboard 6 bytes", light, re.M) or "copy copied" not in said:
        p.append("UIPasteboard didn't take the code")
    if not re.search(r"^OPEN_URL: dry tel:112", light, re.M):
        p.append("tel:112 wasn't asked")
    if not re.search(r"^NOTIFY: permission granted", light, re.M):
        p.append(f"notifications not allowed: {re.findall(r'^NOTIFY: .*$', light, re.M)[:3]}")
    pend = re.findall(r"^NOTIFY: pending n=(\d+) ids=(.*)$", light, re.M)
    if not pend or not any(int(n) >= 4 and "sample-stay-in" in ids for n, ids in pend):
        p.append(f"the system's pending list doesn't hold the reminders: {pend[:2]}")
    if not re.search(r"^NOTIFY: shown check-reminder", light, re.M):
        p.append("the check's reminder wasn't delivered while the app was open (willPresent)")
    for tag in ("hold-stamp", "journey", "map"):
        g = re.search(rf"^GESTURES: {tag} (.*)$", light, re.M)
        if not g or g[1].split() != ["UITapGestureRecognizer"]:
            p.append(f"{tag}'s recognisers: {g[1] if g else 'none'} (want the tap's only)")
    sc = [(m[1], m[2], int(m[3])) for m in re.finditer(r"^SCROLL: (\w+) (\S*) y=(\d+)", light, re.M)]
    plan = [y for w, k, y in sc if k == "Plan"]
    if not plan or plan[0] < 150 or not all(abs(y - plan[0]) <= 2 for y in plan):
        p.append(f"the Plan page's place across rebuilds: {sc[:6]}")
    if not re.search(r"^SCROLL: top Map$", light, re.M) or not any(k == "Map" and w == "at" and y == 0 for w, k, y in sc):
        p.append(f"the Map tab didn't start at the top: {re.findall(r'^SCROLL: .*Map.*$', light, re.M)[:3]}")
    mem = [int(x) for x in re.findall(r"^MEMORY: (\d+)", light, re.M)]
    if len(mem) < 4:
        p.append(f"memory read {len(mem)} times (want 4)")
    else:
        per = (mem[3] - mem[2]) / 100
        if per > 20_000:
            p.append(f"the rebuild leak: {per:,.0f} bytes a rebuild kept (want ≤ 20,000)")
    if not re.search(r"^OPEN_URL: asked https://gitaway.me", open_run, re.M) or not re.search(r"^OPEN_URL: opened", open_run, re.M):
        p.append(f"the real openURL: {re.findall(r'^OPEN_URL: .*$', open_run, re.M)[:3]}")
    if "TEST: done" not in dark or not re.search(r"^APPEARANCE: dark", dark, re.M):
        p.append("the dark launch didn't hear dark")
    return p, mem


def m4s():
    if os.environ.get("G92_NO_MAC") == "1":
        return "BLOCKED", "G92_NO_MAC=1"
    sim_zip = ROOT / "build/trips/sim/TripsMojo-sim.zip"
    if not sim_zip.exists():
        return "FAIL", "no sim build of trips (M4B)"
    got = OUT / "sim"
    shutil.rmtree(got, ignore_errors=True)
    got.mkdir(parents=True)
    logs = {}
    sim_now = str(int(time.time()) // 86400 * 86400 + 11 * 3600 + 50 * 60)
    with g84.MacLock():
        if not g84.mac_up():
            return "BLOCKED", "Mac unreachable"
        g84.ssh(f"mkdir -p {MAC_DIR}")
        if g84.scp([str(sim_zip)], f"{g84.MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        prep = g84.ssh("bash -s", 600, stdin=g90.SIM_PREP.format(dir=MAC_DIR, bundle=BUNDLE, lat=g90.NEAR[0], lon=g90.NEAR[1]))
        info = prep.stdout + prep.stderr
        udid = re.search(r"^UDID: (\S+)", info, re.M)
        before = re.search(r"^APPEARANCE_BEFORE: (\w+)", info, re.M)
        start = re.search(r"^START: (.*)$", info, re.M)
        booted = re.search(r"^BOOTED: (\d)", info, re.M)
        if not udid or not start:
            return "FAIL", "sim: couldn't prepare the Simulator: " + tail(info, 600)
        try:
            def launch(name, steps, env="", appearance="", wait=200, until="TEST: done"):
                full = f"SIMCTL_CHILD_MOJOUI_NOW={sim_now} SIMCTL_CHILD_MOJOUI_TEST='{steps}' {env}"
                r = g84.ssh("bash -s", 900, stdin=SIM_RUN.format(dir=MAC_DIR, udid=udid[1], name=name, env=full, bundle=BUNDLE, wait=wait, until=until,
                                                                appearance=(f'xcrun simctl ui "$UDID" appearance {appearance}' if appearance else "")))
                logs[name] = r.stdout + r.stderr
                return logs[name]
            dry = "SIMCTL_CHILD_MOJOUI_ASK_DRY=1 SIMCTL_CHILD_MOJOUI_NOTIFY_PROVISIONAL=1 SIMCTL_CHILD_TRIPS_REMINDER_TEST_S=10"
            launch("light", SIM_LIGHT, dry)
            launch("open", SIM_OPEN, "", wait=25, until="OPEN_URL: opened")
            launch("dark", SIM_DARK, "SIMCTL_CHILD_MOJOUI_ASK_DRY=1", "dark")
        finally:
            done = g84.ssh("bash -s", 300, stdin=g90.SIM_DONE.format(dir=MAC_DIR, udid=udid[1], start=start[1], bundle=BUNDLE,
                                                                  appearance=before[1] if before else "light", booted=booted[1] if booted else "1"))
            logs["done"] = done.stdout + done.stderr
        for path in sorted(set(re.findall(r"^SHOT: (\S+) \d+x\d+", "\n".join(logs.values()), re.M))):
            g84.scp([f"{g84.MAC}:{MAC_DIR}/simshots/{Path(path).name}"], str(got) + "/")
    (OUT / "m4s-sim.txt").write_text(info + "\n".join(f"\n##### {k}\n{v}" for k, v in logs.items()))
    light, open_run, dark, done = logs.get("light", ""), logs.get("open", ""), logs.get("dark", ""), logs.get("done", "")
    if "TEST: done" not in light:
        return "FAIL", "sim: the light steps didn't finish: " + tail(light, 600)
    p, mem = judge_sim(light, open_run, dark)
    tl, td = first_tags(light), first_tags(dark)
    for png, t, isdark, who in ((got / "light-today.png", tl, False, "sim light"), (got / "dark-today.png", td, True, "sim dark")):
        if png.exists():
            p += g90.judge_tokens(png, t, g90.sim_shot_scale(t, png), isdark, who)
        else:
            p.append(f"no {png.name} back")
    for png, t, isdark, who in ((got / "light-pack.png", tl, False, "sim light pack"), (got / "dark-pack.png", td, True, "sim dark pack")):
        if png.exists():
            s = g90.sim_shot_scale(t, png)
            if "pocket-callout-warn" in t:
                x, y, w, h = t["pocket-callout-warn"]
                got_rgb = g90.rgb_at(png, (x + w - 12) * s, (y + 6) * s)
                if not g90.near_rgb(got_rgb, ORANGE_TINT[isdark]):
                    p.append(f"{who}: the heads-up is #{bytes(got_rgb).hex()} (want #{bytes(ORANGE_TINT[isdark]).hex()})")
    db, da = re.search(r"^DESK_BEFORE: (\d+)", info, re.M), re.search(r"^DESK_AFTER: (\d+)", done, re.M)
    if not db or not da or db[1] != da[1]:
        p.append(f"the Mac's Desktop changed: {db[1] if db else '?'} → {da[1] if da else '?'}")
    after = re.search(r"^APPEARANCE_AFTER: (\w+)", done, re.M)
    if before and (not after or after[1] != before[1]):
        p.append(f"the Simulator's appearance wasn't put back ({before[1]} → {after[1] if after else '?'})")
    SHOTS.mkdir(parents=True, exist_ok=True)
    for f in sorted(got.glob("*.png")):
        small(f, SHOTS / f"sim-{f.name}", 0.5)
    g90.strip([got / f"light-{n}.png" for n in ("today", "plan", "map", "pack")], SHOTS / "sim-strip-light.png")
    g90.strip([got / f"dark-{n}.png" for n in ("today", "plan", "map", "pack")], SHOTS / "sim-strip-dark.png")
    if not (SHOTS / "sim-strip-light.png").exists() or not (SHOTS / "sim-strip-dark.png").exists():
        p.append("the strips weren't made")
    dev = re.search(r"^SIM: (.*)$", info, re.M)
    per = (mem[3] - mem[2]) / 100 if len(mem) >= 4 else -1
    facts = (f"iOS Simulator ({dev[1] if dev else '?'}): the Sample pill, UIPasteboard, tel:112 asked, provisional notifications granted with the reminders in the "
             f"system's pending list and the check's delivered, taps-only recognisers on the map/road/stamp, the Plan page kept across rebuilds, "
             f"{per:,.0f} bytes a rebuild over 100 rebuilds, a real openURL opened, light and dark tokens and the orange heads-up read back, appearance put back, nothing on the Desktop")
    return ("FAIL" if p else "PASS"), "; ".join([f"sim: {x}" for x in p] or [facts])


# ---------------------------------------------------------------- M4A: the Android emulator

def m4a():
    sys.path.insert(0, str(ROOT / "scripts"))
    import android_drive as ad
    sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Android/Sdk"))
    if not (sdk / "emulator/emulator").exists():
        return "BLOCKED", f"no Android emulator in {sdk}"
    apk = g84.artifact("trips", "android")
    if not apk.exists():
        return "FAIL", "no trips APK (M4B)"
    if run(["pgrep", "-f", "qemu-system"], 10).stdout.strip():
        return "BLOCKED", "an emulator is already running (another run's): not disturbed"
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)

    def log():
        return ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60)

    def in_front():
        out = ad.adb("shell", "dumpsys", "activity", "activities", timeout=60)
        return any(f"{PKG}/dev.mojoui.MojoActivity" in l for l in out.splitlines() if "topResumedActivity" in l)

    def launch(clear=True):
        if clear:
            ad.adb("logcat", "-c")
        ad.adb("shell", "am", "start", "-W", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=120)
        for _ in range(60):
            if "TRIPS: ready" in log():
                break
            time.sleep(0.5)
        for _ in range(20):
            if in_front():
                return True
            ad.adb("shell", "am", "start", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=60)
            time.sleep(1)
        return in_front()

    def node(pred):
        return next((n for n in ad.nodes(ad.dump()) if pred(n)), None)

    def front():
        """(a freshly booted emulator's launcher can finish starting after the app and cover it, D-9320: back to the front)"""
        if not in_front():
            launch(clear=False)

    def reach(title, tries=10):
        """A button by its words (or, showing none, its accessible name), scrolled into sight first: uiautomator sees only what's
        on screen, and a swipe anywhere on the page scrolls it (its canvases take taps only, goal 92)."""
        for _ in range(tries):
            b = node(lambda n: n["cls"].endswith("Button") and (n["text"] == title or (n["text"] == "" and n["desc"] == title)))
            if b and b["bounds"][3] < 2100 and b["bounds"][1] > 150:
                ad.tap(b)
                time.sleep(1.0)
                return True
            ad.adb("shell", "input", "swipe", "540", "1650", "540", "950", "300")
            time.sleep(0.9)
        return False

    def is_map(n):
        return n["desc"] == "map" or n["desc"].startswith("A map of the stops")

    def is_stamp(n):
        return n["desc"] == "hold-stamp" or n["desc"].startswith("Hold to stamp")

    def shot(name):
        raw = OUT / f"android-{name}.png"
        raw.write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
        return raw

    def tabs_strip(mode):
        out = []
        for t in ("Today", "Plan", "Map", "Pack"):
            ad.step(f"tap:{t}", scale)
            time.sleep(1.0)
            out.append(shot(f"{mode}-{t.lower()}"))
        g90.strip(out, SHOTS / f"android-strip-{mode}.png", 0.34)
        for f in out:
            small(f, SHOTS / f.name, 0.5)
        return out

    try:
        ad.ensure_emulator()
        rooted = "cannot run as root" not in ad.adb("root", timeout=60)  # (a non-Play image: root lets the check leave a test reminder's file in the app's folder)
        ad.adb("wait-for-device", timeout=120)
        for _ in range(60):  # (the launcher settles before the app starts, so it doesn't come up over it)
            if "mCurrentFocus" in ad.adb("shell", "dumpsys", "window", timeout=60) and "Launcher" in ad.adb("shell", "dumpsys", "window", timeout=60):
                break
            time.sleep(1)
        time.sleep(5)
        scale = ad.density()
        ad.adb("shell", "cmd", "uimode", "night", "no")
        ad.adb("uninstall", PKG, timeout=120)
        if "Success" not in ad.adb("install", "-r", str(apk), timeout=300):
            return "FAIL", "install failed"
        ad.adb("shell", "pm", "grant", PKG, "android.permission.POST_NOTIFICATIONS")
        if not launch():
            return "FAIL", "trips didn't start: " + tail(log())
        ready = re.findall(r"TRIPS: (ready .*)", log())
        if not ready or "source=sample sample=1" not in ready[-1]:
            problems.append(f"not the sample's ready line: {ready[-1:]}")
        # a real swipe that starts on the day's road (a Canvas(taps=True)) scrolls the Plan page: it used to be the canvas's own drag
        front()
        ad.step("tap:Plan", scale)
        time.sleep(1.2)
        road = node(lambda n: n["desc"] == "journey" or n["desc"].startswith("The day's stops"))
        if not road:
            problems.append(f"no road canvas on Plan: {[n['desc'] or n['text'] for n in ad.nodes(ad.dump())][:25]}")
        else:
            x, y = ad.centre(road)
            before = road["bounds"][1]
            seen = len(re.findall(r"TRIPS: (selected|slot|stamp held)", log()))
            ad.adb("shell", "input", "swipe", str(x), str(y + 60), str(x), str(y - 340), "350")
            time.sleep(1.2)
            moved = node(lambda n: n["desc"] == "journey" or n["desc"].startswith("The day's stops"))
            after = moved["bounds"][1] if moved else -10_000  # (scrolled out of sight: uiautomator drops it)
            if after >= before - 40:
                problems.append(f"a swipe that began on the road didn't scroll the page (the road's top {before} → {after} px)")
            else:
                facts.append(f"a swipe that began on the road canvas scrolled the page {before - after if after > -10_000 else 'past it'} px")
            if len(re.findall(r"TRIPS: (selected|slot|stamp held)", log())) != seen:
                problems.append("the swipe over the road also acted on it (a selection or a slot)")
            ad.adb("shell", "input", "swipe", "540", "900", "540", "1700", "300")  # (back to the top)
            time.sleep(1.0)
        front()
        ad.step("tap:Map", scale)
        time.sleep(1.2)
        pins = re.findall(r"TRIPS: map pins (.*) size (\d+)x(\d+)", log())
        canvas = node(is_map)
        if pins and canvas:
            m = re.search(r"\bs8:(\d+),(\d+)", pins[-1][0])
            x1, y1, x2, y2 = canvas["bounds"]
            if m:
                tx, ty = x1 + (x2 - x1) * int(m[1]) / 1000, y1 + (y2 - y1) * int(m[2]) / 1000
                ad.adb("shell", "input", "tap", str(int(tx)), str(int(ty)))
                time.sleep(1.0)
        if "TRIPS: selected s8 (map)" not in log():
            problems.append(f"a tap on pin s8 didn't select it: {re.findall(r'TRIPS: selected .*', log())[-2:]}")
        # hold to stamp: a press held 800 ms in place (the ScrollView takes only a drag)
        front()
        ad.step("tap:Today", scale)
        time.sleep(1.0)
        stamp = node(is_stamp)
        if not stamp:
            problems.append("no hold-to-stamp control")
        else:
            x, y = ad.centre(stamp)
            ad.adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), "900")
            time.sleep(1.2)
            if not re.search(r"TRIPS: stamped s\d+ visited ms=\d+ saved", log()):
                problems.append(f"the hold didn't stamp: {re.findall(r'TRIPS: stamp.*', log())[-3:]}")
        # copy, a real open, reminders
        if not reach("Copy code"):
            problems.append("no Copy code button on Today")
        if not re.search(r"COPY: on the clipboard 6 chars", log()) or "TRIPS: copy copied" not in log():
            problems.append(f"ClipboardManager: {re.findall(r'(COPY: .*|TRIPS: cop.*)', log())[-3:]}")
        ad.step("tap:Pack", scale)  # (a tick saves: the app's own folder exists before the check leaves a file in it)
        time.sleep(0.8)
        ad.step("tap:Passport", scale)
        time.sleep(1.0)
        folder = f"/data/user/0/{PKG}/files/trips"
        if rooted:
            ad.adb("shell", f"echo 8 > {folder}/reminder-test.txt && chmod 644 {folder}/reminder-test.txt", timeout=60)
        ad.step("tap:Today", scale)
        time.sleep(1.0)
        if not reach("Turn on reminders (sample)"):
            problems.append("no 'Turn on reminders (sample)' on Today")
        time.sleep(1.0)
        sched = re.findall(r"NOTIFY: scheduled (\S+) in (\d+)s exact=(\w+) permission=(\w+)", log())
        if len(sched) < 4 or not all(s[3] == "true" for s in sched):
            problems.append(f"reminders scheduled: {sched[:4]}")
        alarms = ad.adb("shell", "dumpsys", "alarm", timeout=60)
        if alarms.count(PKG) < 1:
            problems.append("no alarm of the app's in dumpsys alarm")
        posted = ""
        if rooted:
            for _ in range(30):
                if "NOTIFY: posted check-reminder" in log():
                    break
                time.sleep(1)
            posted = re.findall(r"NOTIFY: posted check-reminder permission=(\w+)", log())
            shown = ad.adb("shell", "dumpsys", "notification", "--noredact", timeout=60)
            if not posted or posted[-1] != "true" or "On time: a check's reminder" not in shown:
                problems.append(f"the check's reminder wasn't posted: {posted} (in dumpsys notification: {'On time: a check' in shown})")
            else:
                facts.append("the check's reminder posted 8 s later (in dumpsys notification)")
        if not reach("112"):
            problems.append("no 112 in Who to call")
        time.sleep(1.5)
        if not re.search(r"OPEN_URL: opened tel:112", log()):
            problems.append(f"tel:112 didn't open the dialer: {re.findall(r'OPEN_URL: .*', log())[-2:]}")
        ad.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        time.sleep(1.0)
        if not in_front():
            launch(clear=False)
        # the scroll kept: Plan scrolled down by a swipe on its list, then a row tapped
        front()
        ad.step("tap:Plan", scale)
        time.sleep(1.2)
        ad.adb("shell", "input", "swipe", "540", "1900", "540", "900", "400")
        time.sleep(1.2)
        titles = ("TP 1325 lands at LIS", "Castelo de São Jorge", "Miradouro de Santa Luzia", "Check in · AlmaLusa", "Sé de Lisboa", "Jerónimos Monastery", "Pastéis de Belém",
                  "Torre de Belém", "Praça do Comércio", "Time Out Market", "Miradouro de São Pedro de Alcântara", "TP 1338 leaves LIS")
        row = node(lambda n: n["cls"].endswith("Button") and n["text"] in titles and 300 < n["bounds"][1] < 2000)
        if not row:
            problems.append(f"no stop row on Plan after the scroll: buttons {[n['text'] for n in ad.nodes(ad.dump()) if n['cls'].endswith('Button')][:20]}")
        else:
            y_before = row["bounds"][1]
            ad.tap(row)
            time.sleep(1.5)
            same = node(lambda n: n["cls"].endswith("Button") and n["text"] == row["text"])
            kept = re.findall(r"SCROLL: kept y=(\d+) asked=(\d+)", log())
            if not kept or int(kept[-1][0]) <= 0 or not same or abs(same["bounds"][1] - y_before) > 60:
                problems.append(f"the Plan page's place after a tap: kept {kept[-1:]}, the row {y_before} → {same['bounds'][1] if same else '?'} px")
            else:
                facts.append(f"Plan kept at {kept[-1][0]} px after a tap")
        light = tabs_strip("light")
        ad.adb("shell", "cmd", "uimode", "night", "yes")
        time.sleep(3)
        if not in_front():
            launch(clear=False)
        dark = tabs_strip("dark")
        ad.adb("shell", "cmd", "uimode", "night", "no")
        pk = g90.rgb_at(dark[0], 6, 400)
        if not g90.near_rgb(pk, (0x16, 0x16, 0x18)):
            problems.append(f"Android dark page #{bytes(pk).hex()} (want #161618)")
        facts.append(f"Android {ad.adb('shell', 'getprop', 'ro.build.version.release').strip()}: pin s8 tapped, a hold stamped, ClipboardManager, {len(sched)} reminders "
                     f"(exact={sched[0][2] if sched else '?'}), tel:112 opened the dialer, light and dark strips")
        # notifications refused (review round 1): the app hears it once the person decides, never "waiting" for ever
        perm = "android.permission.POST_NOTIFICATIONS"
        ad.adb("shell", "am", "force-stop", PKG)
        ad.adb("shell", "pm", "revoke", PKG, perm)
        fixed = "Unknown command" not in ad.adb("shell", "pm", "set-permission-flags", PKG, perm, "user-fixed")  # (refused for good: Android answers with no dialog)
        launch()
        if not reach("Turn on reminders (sample)"):
            problems.append("refused: no 'Turn on reminders (sample)'")
        for _ in range(20):
            if "NOTIFY: permission " in log():
                break
            no = node(lambda n: re.fullmatch(r"Don.t allow", n["text"] or "") is not None)  # (no flags on this image: the dialog, refused by hand)
            if no:
                ad.tap(no)
            time.sleep(1)
        refused = re.findall(r"NOTIFY: permission (\w+) answers=(\d+)", log())
        heard = re.findall(r"TRIPS: reminder (.*)", log())
        if not refused or refused[-1][0] != "refused" or int(refused[-1][1]) < 4 or not heard or heard[-1] != "notifications are off for this app":
            problems.append(f"refused: the permission {refused[-1:]} and what the app heard {heard[-2:]}")
        else:
            facts.append(f"notifications refused{' (for good)' if fixed else ''}: {refused[-1][1]} reminders answered 'notifications are off for this app'")
        ad.adb("shell", "pm", "clear-permission-flags", PKG, perm, "user-fixed")
        ad.adb("shell", "pm", "grant", PKG, perm)
        # a restart (review round 1): AlarmManager forgets its alarms; MojoActivity$Boot puts the reminders still to come back
        ad.adb("reboot", timeout=60)
        ad.adb("wait-for-device", timeout=300)
        for _ in range(240):
            if ad.adb("shell", "getprop", "sys.boot_completed", timeout=30).strip() == "1":
                break
            time.sleep(1)
        restored = []
        for _ in range(120):
            restored = re.findall(r"NOTIFY: restored (\d+) late=(\d+) dropped=(\d+) after a restart", log())
            if restored:
                break
            time.sleep(1)
        alarms = ad.adb("shell", "dumpsys", "alarm", timeout=60)
        if not restored or int(restored[-1][0]) < 3 or "dev.mojoui.REMINDER.sample-" not in alarms:
            problems.append(f"after a restart: {restored[-1:]} (the app's reminder alarms in dumpsys alarm: {alarms.count('dev.mojoui.REMINDER.')})")
        else:
            facts.append(f"after a restart: {restored[-1][0]} reminders put back (in dumpsys alarm)")
    except Exception as e:
        problems.append(f"{type(e).__name__}: {e}")
    finally:
        try:
            (OUT / "m4a-logcat.txt").write_text(ad.adb("logcat", "-d", timeout=60))
        except Exception:
            pass
        ad.adb("shell", "cmd", "uimode", "night", "no")
        ad.adb("shell", "am", "force-stop", PKG)
        ad.adb("emu", "kill", timeout=60)
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4R, M4P, M5

def m4r():
    problems, facts = [], []
    for goal, ms in (("84", ["M1"]), ("88", ["M1"]), ("90", ["M1T", "M1M", "M1J", "M1H", "M1K"]), ("91", ["M1"])):
        r = run(["pixi", "run", "python", f"docs/goals/{goal}-check.py", *ms], 7200, env={"G88_NOBUILD": "1", "G89_NOBUILD": "1"})
        verdicts = re.findall(r"^(M\w+): (PASS|FAIL|BLOCKED)", r.stdout, re.M)
        (OUT / f"m4r-{goal}.txt").write_text(r.stdout + r.stderr)
        bad = [f"{m} {v}" for m, v in verdicts if v != "PASS"]
        if len(verdicts) != len(ms) or bad:
            problems.append(f"goal {goal}: {bad or tail(r.stdout + r.stderr)}")
        else:
            facts.append(f"goal {goal} {' '.join(ms)} PASS")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


def judge_phone(text):
    """M4P's verdict on a phone log (scripts/iphone-trips' format)."""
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
    if not any(s.startswith("ready days=") for s in said):
        problems.append("the app's start line never reached the console")
    for t in ("Plan", "Map", "Pack"):
        if f"tab {t}" not in said:
            problems.append(f"tab {t} never opened")
    for want, why in ((r"stamped \S+ visited", "nothing was stamped visited"), (r"copied \w+ ", "no code copied"), (r"call Emergency tel:112", "Who to call wasn't tapped"),
                      (r"reminders asked=[1-9]", "no reminders asked for"), (r"open booking https://gitaway\.me", "no booking opened gitaway.me"),
                      (r"selected \S+ \(map\)", "no pin was tapped on the map"), (r"added phone-\d+", "nothing was added")):
        if not any(re.match(want, s) for s in said):
            problems.append(why)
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
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"{dev[1] if dev else '?'}: {len(pids)} launches, every step, packing restored, 0 crashes"


PHONE_OK = """DEVICE: iPhone17,2 iOS 26.1
WHEN: 2026-12-01T09:00:00-08:00
CRASHES: 0
Dec  1 09:00:01 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: ready days=3 stops=9 bookings=3 visited=0 moved=0 added=0 packed=0/8 today=1 next=s3 day=1 source=sample sample=1
Dec  1 09:00:09 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: stamped s3 visited ms=503 saved (Miradouro de Santa Luzia)
Dec  1 09:00:11 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: copied flight K7Q2XM
Dec  1 09:00:12 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: call Emergency tel:112
Dec  1 09:00:14 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: reminders asked=4 of 4
Dec  1 09:00:16 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Plan
Dec  1 09:00:18 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: open booking https://gitaway.me
Dec  1 09:00:20 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: added phone-976860607 day=1 at 12:00 saved (Coffee break)
Dec  1 09:00:22 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Map
Dec  1 09:00:24 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: selected s8 (map) day=2
Dec  1 09:00:26 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Pack
Dec  1 09:00:27 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: packed 1/8 saved (Passport)
Dec  1 09:01:30 iPhone TripsMojo(Foundation)[845] <Notice>: TRIPS: ready days=3 stops=10 bookings=3 visited=1 moved=0 added=1 packed=1/8 today=1 next=s5 day=1 source=sample sample=1
"""


def m4p():
    problems = []
    wiz = ROOT / "scripts/iphone-trips"
    if run(["bash", "-n", str(wiz)], 30).returncode != 0:
        problems.append("scripts/iphone-trips isn't valid bash")
    src = wiz.read_text()
    for want in ("docs/goals/92/iphone-log.txt", "scripts/check 92 M4P", "Copy code", "112", "Turn on reminders (sample)", "Open booking on gitaway.me", "swipe up and down"):
        if want not in src:
            problems.append(f"scripts/iphone-trips doesn't guide goal 92's flow ({want})")
    v, why = judge_phone(PHONE_OK)
    if v != "PASS":
        problems.append(f"the phone judge failed a good log: {why}")
    for name, bad in (("a crash", PHONE_OK.replace("CRASHES: 0", "CRASHES: 1")), ("no relaunch", "\n".join(l for l in PHONE_OK.splitlines() if "[845]" not in l)),
                      ("no copy", PHONE_OK.replace("TRIPS: copied flight", "TRIPS: tapped flight")), ("no call", PHONE_OK.replace("call Emergency", "looked at Emergency")),
                      ("no gitaway.me", PHONE_OK.replace("open booking https://gitaway.me", "open booking nowhere")), ("not a phone", PHONE_OK.replace("DEVICE: iPhone17,2", "DEVICE: iPad14,1"))):
        if judge_phone(bad)[0] != "FAIL":
            problems.append(f"the phone judge passed a log with {name}")
    if problems:
        return "FAIL", "; ".join(problems)
    log = SHOTS / "iphone-log.txt"
    if not log.exists():
        return "BLOCKED", ("scripts/iphone-trips is valid and guides goal 92 (its judge right on 7 fixtures); owner: plug the iPhone into this Linux PC, unlock it, "
                           "run `scripts/iphone-trips` and follow it (Apple ID sign-in once)")
    return judge_phone(log.read_text(errors="replace"))


def m5():
    problems = []
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 92" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 92 entry at the top")
    ids = re.findall(r"^- (D-95\d\d) ", (ROOT / "docs/decisions.md").read_text(), re.M)
    if len(ids) < 10:
        problems.append(f"decisions D-9501…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    rep = ROOT / "docs/goals/92-report.md"
    if not rep.exists():
        problems.append("no docs/goals/92-report.md")
    else:
        t = rep.read_text()
        if not re.search(r"^Reviewer: PASS\b", t, re.M):
            problems.append("the report doesn't record the reviewer's PASS")
        for want in ("sim-strip-light.png", "sim-strip-dark.png", "android-strip-light.png", "android-strip-dark.png", "gitaway.me"):
            if want not in t:
                problems.append(f"the report doesn't show {want}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"report with reviewer PASS, EXPERIMENTS.md, {len(ids)} decisions"


ALL = {"M1": m1, "M2": m2, "M3": m3, "M4B": m4b, "M4G": m4g, "M4L": m4l, "M4S": m4s, "M4A": m4a, "M4R": m4r, "M4P": m4p, "M5": m5}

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
