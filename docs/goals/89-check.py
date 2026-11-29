"""Milestone checker for goal 89 (docs/goals/89.md): native phone sensors, Android parity and the omxqua Pocket Companion.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 89 [M1 M2 M3 M4G M4A M4S M4R M5]      (pixi run python docs/goals/89-check.py …; default: all)

  M1   Android HTTPS (mojoui.http_android through HttpURLConnection) and haptics: sources, tests/test_android_wire.mojo,
       hello's APK builds, libc lint clean in the files goal 89 touched
  M2   mojoui.location on every host: sources, tests/test_location.mojo, components.md current and listing it
  M3   examples/trips as the Pocket Companion: < 450 lines, composes only, locate + haptics + the helpers, built for linux,
       web, ios, sim and android; the iPhone binary and the APK audited
  M4G  GTK (Xvfb) and the web (headless Chromium) at 390x844: goal 88's facts plus locating near and far, the dot, haptics,
       and the browser's own navigator.geolocation
  M4A  the Android emulator (AVD mojoui): real HTTPS weather, a LocationManager fix from `adb emu geo fix` (the runtime
       permission dialog answered by a tap), packing across a relaunch, HAPTIC: lines; goal 7's Android M2–M5
  M4S  the owner's Mac: the sim build in the iOS Simulator, CoreLocation's fix from `simctl location`, real HTTPS weather,
       packing across two launches, TRIPS: lines in the unified log
  M4R  goals 84 (M1) and 88 (M1 M2 M3 M5T) still pass
  M5   report with the reviewer's PASS, EXPERIMENTS.md, decisions D-9201…

Goal 90 (D-9302) replaced examples/trips' screens: this goal's M3–M4S judged the old ones and are superseded by goal 90's
M2–M3A; the rest still runs (90 M3R). Written from docs/goals/89.md before any milestone was judged; never edited to make one pass (add, don't weaken). Reuses
goal 84's helpers (Mach-O and APK audits, the Mac lock, GTK and web drivers) and goal 88's (trips' flow, its judge, the
weather stand-in). A Mac that doesn't answer is BLOCKED (Mac unreachable), never a PASS; so is an emulator another run owns.
G89_NOBUILD=1: M3 reuses builds whose stamp matches examples/trips/app.mojo.
"""
import importlib.util
import os
import re
import shutil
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


g88 = _load("g88", ROOT / "docs/goals/88-check.py")  # (loads goal 84's helpers too, and sets DRIVE_LINES=TRIPS)
g84 = g88.g84
run, tail, tags, small = g84.run, g84.tail, g84.tags, g84.small
say_lines = g88.say_lines

OUT = ROOT / "build" / "g89"
SHOTS = ROOT / "docs" / "goals" / "89"
BASE = "0faa03cc"
APP = ROOT / "examples/trips/app.mojo"
TARGETS = ["linux", "web", "ios", "sim", "android"]
MAC_DIR = "omxcode-g89"
BUNDLE = "com.mojoui.trips"
PKG = "dev.mojoui.trips"

# ---- the bars, from docs/goals/89.md ----
APP_LINES_MAX = 450
CASTLE = (38.7139, -9.1335)  # stop 1, Castelo de São Jorge
CASTLE_ENV = "38.7139,-9.1335,12"
PARIS_ENV = "48.8530,2.3499,20"  # Notre-Dame: ~1,453 km from the castle
LUZIA_GEO = "38.7118,-9.1302,8"  # stop 2, Miradouro de Santa Luzia: the browser's own geolocation (DRIVE_GEO)
NEAR_MAX_M = 50
WIRE_MIN, LOCATION_MIN = 12, 25  # test cases each test file must pass


def located(lines):
    """The app's `TRIPS: located <lat>,<lon>,<acc> nearest=<k> m=<m> near|far` lines as (lat, lon, k, m, near)."""
    out = []
    for s in lines:
        m = re.match(r"located (-?[\d.]+),(-?[\d.]+),[\d.]+ nearest=(\d+) m=(\d+) (near|far)$", s)
        if m:
            out.append((float(m[1]), float(m[2]), int(m[3]), int(m[4]), m[5] == "near"))
    return out


def labels(out):
    return re.findall(r"^LABEL: (.*)$", out, re.M)


# ---------------------------------------------------------------- M1

def m1():
    problems, facts = [], []
    src = (ROOT / "mojoui/http_android.mojo").read_text() if (ROOT / "mojoui/http_android.mojo").exists() else ""
    if "struct AndroidTransport(Transport)" not in src or "VM_ATTACH" not in src or "decode_reply" not in src:
        problems.append("mojoui/http_android.mojo has no AndroidTransport attaching to the VM")
    fx = (ROOT / "mojoui/effects.mojo").read_text()
    if not re.search(r'is_defined\["MOJOUI_ANDROID"\]\(\):[^\n]*\n\s*from mojoui\.http_android import AndroidTransport', fx):
        problems.append("effects.mojo doesn't pick AndroidTransport under MOJOUI_ANDROID")
    java = (ROOT / "mojoui/hosts/android/MojoActivity.java").read_text()
    for want in ("static byte[] http(", "HttpURLConnection", "public void haptic(", "performHapticFeedback", "VibrationEffect", "HAPTIC: "):
        if want not in java:
            problems.append(f"MojoActivity.java lacks {want}")
    manifest = (ROOT / "mojoui/hosts/android/AndroidManifest.xml").read_text()
    for perm in ("INTERNET", "VIBRATE"):
        if f"android.permission.{perm}" not in manifest:
            problems.append(f"the manifest doesn't ask for {perm}")
    if "remember_vm(vm)" not in (ROOT / "hosts/android_main.mojo").read_text():
        problems.append("JNI_OnLoad doesn't keep the VM for workers")
    if "ASK_HAPTIC" not in (ROOT / "mojoui/hosts/android.mojo").read_text():
        problems.append("the Android host doesn't hand haptics to MojoActivity")
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_android_wire.mojo"], 600)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    if "ANDROID WIRE TESTS PASS" not in r.stdout or passes < WIRE_MIN:
        problems.append(f"test_android_wire: {passes} cases passed: {tail(r.stdout + r.stderr)}")
    facts.append(f"test_android_wire {passes}/{WIRE_MIN}")
    r = run(["bash", "scripts/build.sh", "hello", "android"], 1800)
    if r.returncode != 0 or not g84.artifact("hello", "android").exists():
        problems.append(f"hello's APK didn't build: {tail(r.stdout + r.stderr, 400)}")
    else:
        facts.append("hello's APK built")
    touched = set(run(["git", "diff", "--name-only", BASE, "--", "mojoui"], 60).stdout.split())
    touched |= {l[3:] for l in run(["git", "status", "--porcelain", "--", "mojoui"], 60).stdout.splitlines() if l[3:].endswith(".mojo")}
    r = run(["pixi", "run", "python", "scripts/libc_lint.py"], 300)
    mine = [l for l in (r.stdout + r.stderr).splitlines() if any(l.replace(str(ROOT) + "/", "").startswith(t + ":") for t in touched)]
    if mine:
        problems.append(f"libc lint in files goal 89 touched: {mine[:4]}")
    facts.append(f"libc lint clean in {len(touched)} touched mojoui files")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M2

def m2():
    problems, facts = [], []
    need = {
        "mojoui/location.mojo": ["struct Fix(", "def metres(", "def walk_minutes(", "def distance_text(", "def nearest(", "MOJOUI_TEST_LOCATION"],
        "mojoui/systemask.mojo": ["ASK_LOCATE", "def locate("],
        "mojoui/app.mojo": ["ASK_LOCATE", "test_fix()"],
        "mojoui/hosts/gtk.mojo": ["ASK_LOCATE"],
        "mojoui/hosts/static/mojoui-widgets.js": ["navigator.geolocation.getCurrentPosition", "path: 'answer'"],
        "mojoui/hosts/web.py": ['@app.post("/answer/{sid}")', 'a["kind"] == "locate"'],
        "mojoui/hosts/uikit.mojo": ["CLLocationManager", "requestWhenInUseAuthorization", "requestLocation",
                                    "locationManager:didUpdateLocations:", "locationManager:didFailWithError:"],
        "apple/ios/Info.plist": ["NSLocationWhenInUseUsageDescription"],
        "mojoui/hosts/android/MojoActivity.java": ["LocationManager", "requestPermissions(", "onRequestPermissionsResult", "getLastKnownLocation"],
        "mojoui/hosts/android/AndroidManifest.xml": ["ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION"],
        "mojoui/hosts/android.mojo": ["ASK_LOCATE", "def android_answer["],
    }
    for path, wants in need.items():
        text = (ROOT / path).read_text() if (ROOT / path).exists() else ""
        for w in wants:
            if w not in text:
                problems.append(f"{path} lacks {w}")
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_location.mojo"], 600)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    if "LOCATION TESTS PASS" not in r.stdout or passes < LOCATION_MIN:
        problems.append(f"test_location: {passes} cases passed: {tail(r.stdout + r.stderr)}")
    facts.append(f"test_location {passes}/{LOCATION_MIN}")
    r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 300)
    if r.returncode != 0:
        problems.append("components.md stale: " + tail(r.stdout + r.stderr))
    comp = (ROOT / "docs/components.md").read_text()
    for w in ("mojoui.location", "mojoui.http_android", "Haptics on Android"):
        if w not in comp:
            problems.append(f"components.md doesn't list {w}")
    facts.append("components.md current, lists location, Android HTTPS and haptics")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3

def fresh(target):
    stamp = ROOT / "build/trips" / target / "app.sha256"
    if not stamp.exists() or not g84.artifact("trips", target).exists():
        return False
    import hashlib
    return stamp.read_text().strip() == hashlib.sha256(APP.read_bytes()).hexdigest()


def m3():
    problems, facts = [], []
    plat = (ROOT / "examples/trips/platforms").read_text().split()
    if "android" not in plat:
        problems.append(f"examples/trips/platforms is {plat}: no android")
    src = APP.read_text()
    lines = src.count("\n")
    if lines >= APP_LINES_MAX:
        problems.append(f"{lines} lines (want < {APP_LINES_MAX})")
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    drawn = re.findall(r"\b(rect|line|circle|fill_rect)\(", code)
    if drawn:
        problems.append(f"the app draws for itself: {sorted(set(drawn))}")
    for want in ("self.sys.locate(", "self.sys.haptic(", "Fix.from_event(", "distance_text(", "metres(", "nearest(", 'Button("Locate me"', "map.at("):
        if want not in code:
            problems.append(f"no {want}")
    built = []
    for t in TARGETS:
        if os.environ.get("G89_NOBUILD") == "1" and fresh(t):
            built.append(t)
            continue
        r = run(["bash", "scripts/build.sh", "trips", t], 1800)
        if r.returncode != 0 or not g84.artifact("trips", t).exists():
            problems.append(f"build {t}: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}")
        else:
            built.append(t)
    facts.append(f"{lines} lines; built {'/'.join(built)}")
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
    if "android" in built:
        apk = g84.artifact("trips", "android")
        problems += g84.apk_audit(apk)
        with zipfile.ZipFile(apk) as z:
            for abi in ("arm64-v8a", "x86_64"):
                lib = OUT / f"trips-{abi}.so"
                lib.write_bytes(z.read(f"lib/{abi}/libmojoui.so"))
                syms = run(["llvm-nm", "-D", "--defined-only", "-j", str(lib)], 60).stdout.split()
                for want in ("Java_dev_mojoui_MojoActivity_answer", "JNI_OnLoad", "Java_dev_mojoui_MojoActivity_effects"):
                    if want not in syms:
                        problems.append(f"trips' {abi} libmojoui.so doesn't export {want}")
        facts.append("APK: both ABIs, the answer and JNI_OnLoad exports")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4G: GTK and the web

def near_steps(work, host):
    d = f"{work}/{host}"
    return ("wait:1500;tap:Locate me;wait:800;tags:;" f"shot:{d}-days.png;tap:Map;wait:600;tags:map;shot:{d}-map.png;"
            f"tap:Weather;wait:2500;shot:{d}-weather.png;tap:Packing;tap:Passport;wait:300;shot:{d}-packing.png;tap:Days;wait:300")  # (ends on Days: the run's LABEL lines are its last screen)


def far_steps(work, host):
    d = f"{work}/{host}"
    return f"wait:1500;tap:Locate me;wait:800;tags:;shot:{d}-far.png;tap:Map;wait:600;tags:map;shot:{d}-map-far.png"


def dot_diff(near_png, far_png, rect):
    """Pixels inside the map's rect that differ between the near run (the dot) and the far run (no dot): (count, bbox)."""
    from PIL import Image, ImageChops
    with Image.open(near_png) as a, Image.open(far_png) as b:
        x, y, w, h = rect
        box = (x, y, x + w, y + h)
        diff = ImageChops.difference(a.convert("RGB").crop(box), b.convert("RGB").crop(box)).convert("L").point(lambda v: 255 if v > 40 else 0)
        bbox = diff.getbbox()
        return sum(1 for v in diff.getdata() if v), bbox


def judge_near(out, host):
    p = []
    said = say_lines(out)
    loc = located(said)
    if not loc:
        p.append(f"never located: {[s for s in said if 'locat' in s]}")
    else:
        lat, lon, k, m, near = loc[-1]
        if abs(lat - CASTLE[0]) > 1e-4 or abs(lon - CASTLE[1]) > 1e-4 or k != 1 or m > NEAR_MAX_M or not near:
            p.append(f"located {loc[-1]} (want the castle, stop 1, ≤ {NEAR_MAX_M} m, near)")
    ls = labels(out)
    texts = "\n".join(ls) + "\n" + out
    if not re.search(r"Nearest: 1\. Castelo de São Jorge · \d+ m · \d+ min walk", texts):
        p.append("the Days tab doesn't say the nearest stop with metres and minutes")
    if not re.search(r"(Tiles, rooftops, lunch nearby|Walls and peacocks above Alfama) · \d+ m · \d+ min walk", texts):
        p.append("no stop row shows its metres and walking minutes")
    if not any(s.startswith("map dot 38.713900,-9.133500") for s in said):
        p.append("the map didn't draw the dot")
    asks = re.findall(r"^ASK: haptic (\w+)", out, re.M)
    for style in ("medium", "light"):
        if style not in asks:
            p.append(f"no `ASK: haptic {style}` (locating, packing): {asks}")
    return p


def judge_far(out, host):
    p = []
    said = say_lines(out)
    loc = located(said)
    if not loc or loc[-1][4] or abs(loc[-1][3] - 1_453_000) > 15_000:
        p.append(f"the far fix: {loc[-1:] } (want ~1,453 km, far)")
    texts = "\n".join(labels(out)) + "\n" + out
    if not re.search(r"Lisbon is 1,4\d\d km away", texts):
        p.append("the far fix isn't said as km away")
    if any(s.startswith("map dot") for s in said):
        p.append("a dot was drawn for a fix 1,453 km away")
    return p


def m4g():
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = OUT / "m4g"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with g88.WeatherServer() as srv:
        for host, fn in (("gtk", g84.gtk_run), ("web", g84.web_run)):
            data = work / f"{host}-data"
            env = {"TRIPS_WEATHER_URL": srv.url, "TRIPS_DATA": str(data), "MOJOUI_TEST_LOCATION": CASTLE_ENV}
            r, out = fn("trips", near_steps(str(work), host), env)
            (OUT / f"m4g-{host}.txt").write_text(out or "")
            if r is None:
                problems.append(f"{host}: {out}")
                continue
            p = g88.judge_flow(out) + judge_near(out, host)
            t = tags(out)
            r2, out2 = fn("trips", g88.RELAUNCH_STEPS, env)
            (OUT / f"m4g-{host}-relaunch.txt").write_text(out2 or "")
            ready = [s for s in say_lines(out2 or "") if s.startswith("ready ")]
            if r2 is None or not ready or f"packed=1/{g88.ITEMS}" not in ready[0]:
                p.append(f"the second launch didn't restore 1/{g88.ITEMS} packed: {ready[:1] or out2}")
            far_env = dict(env, MOJOUI_TEST_LOCATION=PARIS_ENV, TRIPS_DATA=str(work / f"{host}-far"))
            r3, out3 = fn("trips", far_steps(str(work), host), far_env)
            (OUT / f"m4g-{host}-far.txt").write_text(out3 or "")
            if r3 is None:
                p.append(f"far run: {out3}")
            else:
                p += judge_far(out3, host)
                if "map" in t and (work / f"{host}-map.png").exists() and (work / f"{host}-map-far.png").exists():
                    n, bbox = dot_diff(work / f"{host}-map.png", work / f"{host}-map-far.png", t["map"])
                    if n < 40 or not bbox or bbox[2] - bbox[0] > 40 or bbox[3] - bbox[1] > 40:
                        p.append(f"the map's dot: {n} changed pixels in {bbox} (want ≥ 40 in ≤ 40×40 px)")
                    else:
                        facts.append(f"{host}: dot {n} px in a {bbox[2] - bbox[0]}×{bbox[3] - bbox[1]} box")
                else:
                    p.append("no map pictures to compare")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f.name)
            problems += [f"{host}: {x}" for x in p]
            loc = located(say_lines(out))
            facts.append(f"{host}: located {loc[-1][:2] if loc else '?'} → stop {loc[-1][2] if loc else '?'} at {loc[-1][3] if loc else '?'} m, Paris far, weather and packing as goal 88")
    # the browser's own navigator.geolocation (no MOJOUI_TEST_LOCATION): a granted fix at stop 2
    old = os.environ.get("DRIVE_GEO")
    os.environ["DRIVE_GEO"] = LUZIA_GEO
    try:
        r, out = g84.web_run("trips", "wait:1500;tap:Locate me;wait:2000;tags:", {"TRIPS_WEATHER_URL": "http://127.0.0.1:9/", "TRIPS_DATA": str(work / "geo")})
    finally:
        if old is None:
            os.environ.pop("DRIVE_GEO", None)
        else:
            os.environ["DRIVE_GEO"] = old
    (OUT / "m4g-web-geolocation.txt").write_text(out or "")
    loc = located(say_lines(out or ""))
    if r is None or not loc or loc[-1][2] != 2 or loc[-1][3] > NEAR_MAX_M or "ASK: locate To show" not in (out or ""):
        problems.append(f"web: navigator.geolocation didn't answer the ask with stop 2's fix: {loc[-1:] or tail(out or '')}")
    else:
        facts.append(f"web: navigator.geolocation answered {loc[-1][:2]} → stop 2")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4A: the Android emulator

def m4a():
    sys.path.insert(0, str(ROOT / "scripts"))
    import android_drive as ad
    sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Android/Sdk"))
    if not (sdk / "emulator/emulator").exists():
        return "BLOCKED", f"no Android emulator in {sdk}"
    apk = g84.artifact("trips", "android")
    if not apk.exists():
        return "FAIL", "no trips APK (M3)"
    if run(["pgrep", "-f", "qemu-system"], 10).stdout.strip():
        return "BLOCKED", "an emulator is already running (another run's): not disturbed"
    SHOTS.mkdir(parents=True, exist_ok=True)
    problems, facts = [], []

    def shot(name):
        (SHOTS / name).write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)

    def log():
        return ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60)

    def texts():
        return [n["text"] for n in ad.nodes(ad.dump()) if n["text"]]

    def launch():
        ad.adb("logcat", "-c")
        ad.adb("shell", "am", "start", "-W", "-n", f"{PKG}/dev.mojoui.MojoActivity", timeout=120)
        for _ in range(40):
            if "TRIPS: ready" in log():
                return True
            time.sleep(0.5)
        return False

    try:
        ad.ensure_emulator()
        scale = ad.density()
        ad.adb("uninstall", PKG, timeout=120)
        r = ad.adb("install", "-r", str(apk), timeout=300)
        if "Success" not in r:
            return "FAIL", f"install: {tail(r)}"
        ad.adb("emu", "geo", "fix", str(CASTLE[1]), str(CASTLE[0]))
        if not launch():
            return "FAIL", "trips didn't start: " + tail(log())
        for _ in range(40):  # the forecast over the emulator's own network, through HttpURLConnection
            if "TRIPS: weather " in log():
                break
            time.sleep(0.5)
        weather = re.findall(r"TRIPS: (weather .*)", log())
        if not weather or not weather[-1].startswith(f"weather 200 days={g88.DAYS}"):
            problems.append(f"the real api.open-meteo.com over HTTPS: {weather[-1:]}")
        ad.adb("emu", "geo", "fix", str(CASTLE[1]), str(CASTLE[0]))
        ad.step("tap:Locate me", scale)
        dialog = ""
        for _ in range(20):  # the runtime permission dialog (the app asks: nothing pre-granted), answered as a person would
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
            ad.adb("emu", "geo", "fix", str(CASTLE[1]), str(CASTLE[0]))  # (the GPS provider reports on a fresh fix)
            if "TRIPS: located" in log() or "TRIPS: locate failed" in log():
                break
            time.sleep(0.5)
        time.sleep(0.8)
        shot("android-days.png")
        lg = log()
        loc = located(re.findall(r"TRIPS: (.*)", lg))
        if not loc:
            problems.append(f"no LocationManager fix: {re.findall(r'(LOCATE: .*|TRIPS: locat.*)', lg)[-4:]}")
        else:
            lat, lon, k, m, near = loc[-1]
            if k != 1 or m > NEAR_MAX_M or not near:
                problems.append(f"located {loc[-1]} (want stop 1 within {NEAR_MAX_M} m)")
        if not dialog:
            problems.append("no runtime permission dialog was shown and answered")
        tx = texts()
        if not any(re.match(r"Nearest: 1\. Castelo de São Jorge · \d+ m · \d+ min walk", t) for t in tx):
            problems.append(f"the Days tab doesn't say the nearest stop: {[t for t in tx if 'Nearest' in t or 'find' in t]}")
        ad.step("tap:Map", scale)
        time.sleep(1.2)
        shot("android-map.png")
        if "TRIPS: map dot 38.71" not in log():
            problems.append("the map didn't draw the dot")
        ad.step("tap:Weather", scale)
        time.sleep(0.8)
        shot("android-weather.png")
        ad.step("tap:Packing", scale)
        ad.step("tap:Passport", scale)
        time.sleep(0.8)
        shot("android-packing.png")
        lg = log()
        if f"TRIPS: packed 1/{g88.ITEMS} saved" not in lg:
            problems.append(f"ticking Passport didn't save: {re.findall(r'TRIPS: packed.*', lg)}")
        haptics = re.findall(r"HAPTIC: (\w+) view=(\w+)", lg)
        for style in ("medium", "light"):
            if style not in [h[0] for h in haptics]:
                problems.append(f"no HAPTIC: {style} line (locating, packing): {haptics}")
        ad.adb("shell", "am", "force-stop", PKG)
        time.sleep(1)
        if not launch():
            problems.append("the second launch didn't start")
        else:
            ready = re.findall(r"TRIPS: (ready .*)", log())
            if not ready or f"packed=1/{g88.ITEMS}" not in ready[-1]:
                problems.append(f"the relaunch didn't restore 1/{g88.ITEMS}: {ready[-1:]}")
        version = ad.adb("shell", "getprop", "ro.build.version.release").strip()
        facts.append(f"Android {version}: {weather[-1] if weather else 'no weather'} from api.open-meteo.com over HTTPS; permission "
                     f"dialog '{dialog}' tapped; LocationManager {loc[-1][:2] if loc else '?'} → stop {loc[-1][2] if loc else '?'} at "
                     f"{loc[-1][3] if loc else '?'} m; dot drawn; {len(haptics)} HAPTIC lines; packing restored after a force-stop")
        ad.adb("shell", "am", "force-stop", PKG)
        jobs = [(e, t) for e in ("hello", "gallery", "todo", "layout") for t in ("android", "linux") if not g84.fresh(e, t)]
        for e, t in jobs:
            if run(["bash", "scripts/build.sh", e, t], 1800).returncode != 0:
                problems.append(f"couldn't build {e} for {t}")
        import headless
        headless.ensure()  # (goal 7's M3/M4 compare against GTK runs: the headless display, as gtk_run makes it)
        g7 = _load("goal7", ROOT / "docs/goals/07-check.py")
        for name in ("m2", "m3", "m4", "m5"):
            try:
                ok, said = getattr(g7, name)()
            except Exception as e:
                ok, said = False, f"crashed: {e!r}"
            if not ok:
                problems.append(f"goal 7 {name.upper()} on today's Android host: {tail(said)}")
        facts.append("goal 7's Android M2–M5 still pass")
    finally:
        ad.adb("shell", "am", "force-stop", PKG)
        ad.adb("emu", "kill", timeout=60)
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4S: the iOS Simulator on the owner's Mac

SIM_STEPS = ("wait:1500;tap:Locate me;wait:5000;tags:;shot:days.png;tap:Map;wait:800;tags:map;shot:map.png;tap:Weather;wait:6000;"
             "shot:weather.png;tap:Packing;tap:Passport;wait:300;shot:packing.png;quit")
SIM_RELAUNCH = "wait:1500;quit"

SIM_SCRIPT = r"""set -u
cd ~/{dir}
DESK_BEFORE=$(ls -A ~/Desktop 2>/dev/null | wc -l | tr -d ' ')
rm -rf sim && mkdir -p sim && unzip -oq -d sim TripsMojo-sim.zip
UDID=$(xcrun simctl list devices booted | grep -o '[0-9A-F-]\{{36\}}' | head -1)
BOOTED=1
if [ -z "$UDID" ]; then BOOTED=0; UDID=$(xcrun simctl list devices available | grep -m1 'iPhone' | grep -o '[0-9A-F-]\{{36\}}'); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null; fi
echo "SIM: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
xcrun simctl uninstall "$UDID" {bundle} 2>/dev/null
xcrun simctl install "$UDID" sim/TripsMojo.app
xcrun simctl privacy "$UDID" grant location {bundle} && echo "PRIVACY: granted"
xcrun simctl location "$UDID" set {lat},{lon} && echo "LOCATION: set {lat},{lon}"
START=$(date '+%Y-%m-%d %H:%M:%S')
: > run1.txt; : > run2.txt
SIMCTL_CHILD_MOJOUI_TEST='{steps}' xcrun simctl launch --terminate-running-process --stdout="$PWD/run1.txt" --stderr="$PWD/run1.txt" "$UDID" {bundle}
for i in $(seq 1 120); do grep -q 'TEST: done' run1.txt && break; sleep 1; done
sleep 1
mkdir -p simshots && find simshots -name '*.png' -delete
grep '^SHOT: ' run1.txt | awk '{{print $2}}' | while read -r f; do cp "$f" simshots/; done
xcrun simctl terminate "$UDID" {bundle} 2>/dev/null
SIMCTL_CHILD_MOJOUI_TEST='{relaunch}' xcrun simctl launch --terminate-running-process --stdout="$PWD/run2.txt" --stderr="$PWD/run2.txt" "$UDID" {bundle}
for i in $(seq 1 60); do grep -q 'TEST: done' run2.txt && break; sleep 1; done
sleep 2
for i in $(seq 1 15); do
  xcrun simctl spawn "$UDID" log show --start "$START" --style compact --predicate 'process == "TripsMojo"' 2>/dev/null | grep 'TRIPS:' > unified.txt
  [ "$(wc -l < unified.txt)" -ge 3 ] && break; sleep 2
done
xcrun simctl location "$UDID" clear
xcrun simctl uninstall "$UDID" {bundle}
[ "$BOOTED" = 1 ] || xcrun simctl shutdown "$UDID"
DESK_AFTER=$(ls -A ~/Desktop 2>/dev/null | wc -l | tr -d ' ')
echo "DESKTOP: $DESK_BEFORE $DESK_AFTER"
echo "=== RUN1"; cat run1.txt
echo "=== RUN2"; cat run2.txt
echo "=== UNIFIED $(wc -l < unified.txt)"; head -30 unified.txt
"""


def m4s():
    if os.environ.get("G89_NO_MAC") == "1":
        return "BLOCKED", "G89_NO_MAC=1"
    sim_zip = ROOT / "build/trips/sim/TripsMojo-sim.zip"
    if not sim_zip.exists():
        return "FAIL", "no sim build of trips (M3)"
    problems, facts = [], []
    with g84.MacLock():
        system = g84.mac_up()
        if not system:
            return "BLOCKED", "Mac unreachable"
        g84.ssh(f"mkdir -p {MAC_DIR}")
        if g84.scp([str(sim_zip)], f"{g84.MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        r = g84.ssh("bash -s", 900, stdin=SIM_SCRIPT.format(dir=MAC_DIR, steps=SIM_STEPS, relaunch=SIM_RELAUNCH, bundle=BUNDLE,
                                                           lat=CASTLE[0], lon=CASTLE[1]))
        sim = r.stdout + r.stderr
        (OUT / "m4s-sim.txt").write_text(sim)
        got = OUT / "sim"
        shutil.rmtree(got, ignore_errors=True)
        got.mkdir(parents=True)
        shots = re.findall(r"^SHOT: (\S+) (\d+)x(\d+)", sim, re.M)
        for path, _, _ in shots:
            g84.scp([f"{g84.MAC}:{MAC_DIR}/simshots/{Path(path).name}"], str(got) + "/")
    run1 = sim.split("=== RUN1")[-1].split("=== RUN2")[0] if "=== RUN1" in sim else ""
    run2 = sim.split("=== RUN2")[-1].split("=== UNIFIED")[0] if "=== RUN2" in sim else ""
    if "TEST: done" not in run1:
        return "FAIL", "sim: the steps didn't finish: " + tail(sim, 600)
    p = g88.judge_flow(run1, weather_numbers=False)
    said = say_lines(run1)
    loc = located(said)
    if "LOCATION: set" not in sim or "PRIVACY: granted" not in sim:
        p.append("simctl didn't grant location or set the fix")
    if not loc:
        p.append(f"CoreLocation gave no fix: {re.findall(r'^(LOCATE: .*|TRIPS: locat.*)$', run1, re.M)[-4:]}")
    else:
        lat, lon, k, m, near = loc[-1]
        if k != 1 or m > NEAR_MAX_M or not near:
            p.append(f"located {loc[-1]} (want stop 1 within {NEAR_MAX_M} m)")
    if not re.search(r"^LOCATE: fix 38\.71", run1, re.M):
        p.append("no `LOCATE: fix` from the UIKit host's CLLocationManager delegate")
    if not any(s.startswith("map dot 38.71") for s in said):
        p.append("the map didn't draw the dot")
    if not re.search(r"^ASK: haptic medium", run1, re.M):
        p.append("no haptic asked when locating")
    ready = [s for s in say_lines(run2) if s.startswith("ready ")]
    if not ready or f"packed=1/{g88.ITEMS}" not in ready[0]:
        p.append(f"the second launch didn't restore 1/{g88.ITEMS} packed: {ready[:1]}")
    u = re.search(r"=== UNIFIED\s+(\d+)", sim)
    if not u or int(u[1]) < 3:
        p.append(f"TRIPS lines in the unified log: {u[1] if u else 0} (want ≥ 3)")
    d = re.search(r"^DESKTOP: (\d+) (\d+)", sim, re.M)
    if not d or d[1] != d[2]:
        p.append(f"the Mac's Desktop changed: {d.groups() if d else '?'}")
    for f in sorted(got.glob("*.png")):
        small(f, SHOTS / f"sim-{f.name}", 0.5)
    problems += [f"sim: {x}" for x in p]
    dev = re.search(r"^SIM: (.*)$", sim, re.M)
    w = [s for s in said if s.startswith("weather ")]
    facts.append(f"iOS Simulator ({dev[1] if dev else '?'}): CoreLocation {loc[-1][:2] if loc else '?'} → stop "
                 f"{loc[-1][2] if loc else '?'} at {loc[-1][3] if loc else '?'} m, dot drawn; {w[-1] if w else 'no weather'} from "
                 f"api.open-meteo.com; packing restored on relaunch; {u[1] if u else 0} unified-log lines; {len(shots)} shots")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4R: nothing older broke

def m4r():
    problems, facts = [], []
    for goal, ms in (("84", ["M1"]), ("88", ["M1", "M2", "M3", "M5T"])):
        r = run(["pixi", "run", "python", f"docs/goals/{goal}-check.py", *ms], 5400, env={"G88_NOBUILD": "1", "G84_NOBUILD": "1"})
        verdicts = re.findall(r"^(M\w+): (PASS|FAIL|BLOCKED)", r.stdout, re.M)
        (OUT / f"m4r-{goal}.txt").write_text(r.stdout + r.stderr)
        bad = [f"{m} {v}" for m, v in verdicts if v != "PASS"]
        if len(verdicts) != len(ms) or bad:
            problems.append(f"goal {goal}: {bad or tail(r.stdout + r.stderr)}")
        else:
            facts.append(f"goal {goal} {' '.join(ms)} PASS")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M5

def m5():
    problems = []
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 89" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 89 entry at the top")
    dec = (ROOT / "docs/decisions.md").read_text()
    ids = re.findall(r"^- (D-92\d\d) ", dec, re.M)
    if len(ids) < 6:
        problems.append(f"decisions D-9201…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    rep = ROOT / "docs/goals/89-report.md"
    if not rep.exists():
        problems.append("no docs/goals/89-report.md")
    else:
        t = rep.read_text()
        if not re.search(r"^Reviewer: PASS\b", t, re.M):
            problems.append("the report doesn't record the reviewer's PASS")
        if "GitAway" not in t:
            problems.append("the report doesn't say what this means for GitAway")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"report with reviewer PASS, EXPERIMENTS.md, {len(ids)} decisions"


ALL = {"M1": m1, "M2": m2, "M3": m3, "M4G": m4g, "M4A": m4a, "M4S": m4s, "M4R": m4r, "M5": m5}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    g84.OUT.mkdir(parents=True, exist_ok=True)  # (its APK audit writes there)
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
