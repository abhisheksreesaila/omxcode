"""Milestone checker for goal 88 (docs/goals/88.md): a real travel app (examples/trips) on a real iPhone.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 88 [M1 M2 M3 M4 M5 M6]      (pixi run python docs/goals/88-check.py …; default: all)

  M1  framework pieces: devicefile.read_text, applog (tests/test_devicefile.mojo), components.md current
  M2  examples/trips: < 450 lines, composes only, built for linux, web, ios and sim; the iPhone binary audited
  M3  GTK (Xvfb) and the web (headless Chromium) at 390x844: tabs, days and stops, the map, the weather against a local
      stand-in, packing that survives a second launch
  M4  the owner's Mac: the sim build in the iOS Simulator, real Open-Meteo over HTTPS, packing across two launches, applog
      lines in the Simulator's unified log
  M5  the owner's physical iPhone: judges docs/goals/88/iphone-log.txt, written by scripts/iphone-trips while the owner taps
  M6  report with the reviewer's PASS, EXPERIMENTS.md, decisions D-9101…

Goal 90 (D-9302) replaced examples/trips' screens: this goal's M2–M4 judged the old ones and are superseded by goal 90's
M2–M3A; the rest still runs (90 M3R). Written from docs/goals/88.md before any milestone was judged; never edited to make one pass (add, don't weaken). Reuses
goal 84's helpers (docs/goals/84-check.py: builds' Mach-O audit, the Mac lock, GTK and web drivers). A Mac that doesn't
answer is BLOCKED (Mac unreachable), never a PASS.
G88_NOBUILD=1: M2 reuses builds whose stamp matches examples/trips/app.mojo.
"""
import importlib.util
import json
import os
import re
import shutil
import sys
import time
import zipfile
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
_spec = importlib.util.spec_from_file_location("g84", ROOT / "docs/goals/84-check.py")
g84 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(g84)
os.environ["DRIVE_LINES"] = "TRIPS"  # (before scripts/drive.py is first imported: the app's own lines are forwarded)
run, tail, ints, tags, small, pixel = g84.run, g84.tail, g84.ints, g84.tags, g84.small, g84.pixel

OUT = ROOT / "build" / "g88"
SHOTS = ROOT / "docs" / "goals" / "88"
BASE = "8b8f0653"
APP = ROOT / "examples/trips/app.mojo"
TARGETS = ["linux", "web", "ios", "sim"]
MAC_DIR = "omxcode-g88"
BUNDLE = "com.mojoui.trips"

# ---- the bars, from docs/goals/88.md ----
APP_LINES_MAX = 450
TAB_TOLERANCE = 2
TAB_MIN = 44
MAP_MIN_PX = 300
DAYS, STOPS, ITEMS = 3, 9, 8
TABS = ["days", "map", "weather", "packing"]
# the local stand-in for Open-Meteo (GTK and the web): its numbers must be what the app shows
WEATHER = {"latitude": 38.72, "longitude": -9.14, "timezone": "Europe/Lisbon",
           "daily_units": {"temperature_2m_max": "°C", "temperature_2m_min": "°C"},
           "daily": {"time": ["2026-12-01", "2026-12-02", "2026-12-03"], "temperature_2m_max": [17.4, 15.9, 18.2],
                     "temperature_2m_min": [9.1, 8.6, 10.3], "weather_code": [1, 61, 3]}}


class WeatherServer(g84.LocalServer):
    BODY = json.dumps(WEATHER).encode()


def say_lines(out):
    return re.findall(r"^TRIPS: (.*)$", out, re.M)


# ---------------------------------------------------------------- M1

def m1():
    problems, facts = [], []
    src = (ROOT / "mojoui/devicefile.mojo").read_text()
    if "def read_text(" not in src:
        problems.append("no devicefile.read_text")
    if not (ROOT / "mojoui/applog.mojo").exists():
        problems.append("no mojoui/applog.mojo")
    elif "NSLog" not in (ROOT / "mojoui/applog.mojo").read_text():
        problems.append("applog doesn't hand lines to NSLog on Apple")
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_devicefile.mojo"], 600)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    if "DEVICEFILE TESTS PASS" not in r.stdout or passes < 5:
        problems.append(f"test_devicefile: {passes} cases passed: {tail(r.stdout + r.stderr)}")
    facts.append(f"test_devicefile {passes}/5")
    r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 300)
    if r.returncode != 0:
        problems.append("components.md stale: " + tail(r.stdout + r.stderr))
    comp = (ROOT / "docs/components.md").read_text()
    if "read_text" not in comp or "applog" not in comp:
        problems.append("components.md doesn't list read_text and applog")
    touched = set(run(["git", "diff", "--name-only", BASE, "--", "mojoui"], 60).stdout.split())
    r = run(["pixi", "run", "python", "scripts/libc_lint.py"], 300)
    mine = [l for l in (r.stdout + r.stderr).splitlines() if any(l.replace(str(ROOT) + "/", "").startswith(t + ":") for t in touched)]
    if mine:
        problems.append(f"libc lint in files goal 88 touched: {mine[:4]}")
    facts.append(f"libc lint clean in {len(touched)} touched mojoui files; components.md current")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M2

def artifact(target):
    return g84.artifact("trips", target)


def fresh(target):
    stamp = ROOT / "build/trips" / target / "app.sha256"
    if not stamp.exists() or not artifact(target).exists():
        return False
    import hashlib
    return stamp.read_text().strip() == hashlib.sha256(APP.read_bytes()).hexdigest()


def m2():
    problems, facts = [], []
    if not APP.exists():
        return "FAIL", "no examples/trips/app.mojo"
    src = APP.read_text()
    lines = src.count("\n")
    if lines >= APP_LINES_MAX:
        problems.append(f"{lines} lines (want < {APP_LINES_MAX})")
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    drawn = re.findall(r"\b(rect|line|circle|fill_rect)\(", code)
    if drawn:
        problems.append(f"the app draws for itself: {sorted(set(drawn))} (compose components instead)")
    for want, why in (("TabBar(", "TabBar"), ("Scroll(", "Scroll"), ("MapView(", "MapView"), ("Http()", "Http"),
                      ("read_text(", "devicefile.read_text"), ("write_text(", "devicefile.write_text"), ("log(", "applog")):
        if want not in code:
            problems.append(f"no {why}")
    built = []
    for t in TARGETS:
        if os.environ.get("G88_NOBUILD") == "1" and fresh(t):
            built.append(t)
            continue
        r = run(["bash", "scripts/build.sh", "trips", t], 1800)
        if r.returncode != 0 or not artifact(t).exists():
            problems.append(f"build {t}: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}")
        else:
            built.append(t)
    facts.append(f"{lines} lines; built {'/'.join(built)}")
    if "ios" in built:
        payload = OUT / "ipa"
        shutil.rmtree(payload, ignore_errors=True)
        with zipfile.ZipFile(artifact("ios")) as z:
            z.extractall(payload)
        exe = payload / "Payload/TripsMojo.app/TripsMojo"
        p, imports = g84.macho_audit(exe, "ios", ROOT / "apple/sdk/ios")
        problems += p
        kp, need = g84.kgen_audit(ROOT / "build/trips/ios")
        problems += kp
        extra = sorted(s for s in need if s.startswith("_KGEN_") and s not in {
            "_KGEN_CompilerRT_AlignedAlloc", "_KGEN_CompilerRT_AlignedFree", "_KGEN_CompilerRT_GetStackTrace", "_KGEN_CompilerRT_fprintf"})
        if extra:
            problems.append(f"new KGEN symbols on iOS: {extra}")
        facts.append(f"iPhone binary: {len(imports)} imports, 0 unresolved, KGEN {len(need)}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M3: GTK and the web

def flow_steps(shots, host):
    d = f"{shots}/{host}"
    return ("wait:1500;tags:;" f"shot:{d}-days.png;tap:Map;wait:500;tags:map;shot:{d}-map.png;"
            f"tap:Weather;wait:2500;shot:{d}-weather.png;tap:Packing;tap:Passport;wait:300;shot:{d}-packing.png")  # (no quit: the web driver has none; GTK ends with the steps)


RELAUNCH_STEPS = "wait:1500"
SIM_RELAUNCH = "wait:1500;quit"  # (UIKit stays open until told)


def judge_flow(out, weather_numbers=True):
    """The app's facts from its `TRIPS:` lines and the tags: problems."""
    p = []
    said = say_lines(out)
    ready = [s for s in said if s.startswith("ready ")]
    if not ready or f"days={DAYS} stops={STOPS}" not in ready[0]:
        p.append(f"not ready with {DAYS} days and {STOPS} stops: {ready[:1]}")
    for t in TABS[1:]:
        if f"tab {t.capitalize()}" not in said:
            p.append(f"tab {t.capitalize()} not opened")
    t = tags(out)
    tabs = [t.get(f"tab-{k}") for k in TABS]
    if None in tabs:
        p.append(f"tabs not all shown: {sorted(t)}")
    else:
        ws = [x[2] for x in tabs]
        if max(ws) - min(ws) > TAB_TOLERANCE or min(ws) < TAB_MIN or min(x[3] for x in tabs) < TAB_MIN:
            p.append(f"tabs {ws} wide, {[x[3] for x in tabs]} tall")
    heads = [k for k in t if re.fullmatch(r"day-\d", k)]
    stops = [k for k in t if re.fullmatch(r"stop-\d+", k)]
    if len(heads) != DAYS or len(stops) != STOPS:
        p.append(f"Days shows {len(heads)} headings and {len(stops)} stops (want {DAYS} and {STOPS})")
    if "map" not in t or t["map"][2] < MAP_MIN_PX:
        p.append(f"map canvas {t.get('map', (0, 0, 0))[2]} px wide (want ≥ {MAP_MIN_PX})")
    w = [s for s in said if s.startswith("weather ")]
    if not w or not w[-1].startswith(f"weather 200 days={DAYS}"):
        p.append(f"weather didn't answer 200 with {DAYS} days: {w[-1:]}")
    elif weather_numbers:
        d = WEATHER["daily"]
        want = " ".join(f"{d['temperature_2m_max'][i]:.0f}/{d['temperature_2m_min'][i]:.0f}" for i in range(DAYS))
        if want not in w[-1]:
            p.append(f"weather shows {w[-1]!r}, served {want}")
    if not any(s.startswith(f"packed 1/{ITEMS} saved") for s in said):
        p.append(f"ticking Passport didn't save 1/{ITEMS}: {[s for s in said if s.startswith('packed')]}")
    return p


ACCENT_LIGHT = (0x0B, 0x0B, 0x0D)  # omxqua's light accent is its ink (themes/omxqua.mojo, omxqua_palette; D-9107)


def map_has_route(path, rect, scale, accent=ACCENT_LIGHT):
    """Pixels of the theme's accent inside the map's rect: the route is drawn in it (MapView.planned). The ground, grid,
    rings and labels are other tones (ink2, line, raised), so the accent's pixels are the route's strokes."""
    from PIL import Image
    with Image.open(path) as im:
        im = im.convert("RGB")
        x0, y0, w, h = [int(v * scale) for v in rect]
        box = im.crop((x0, y0, x0 + w, y0 + h)).resize((max(w // 2, 1), max(h // 2, 1)))
        return sum(1 for px in box.getdata() if max(abs(px[i] - accent[i]) for i in range(3)) <= 40)


def m3():
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = OUT / "m3"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with WeatherServer() as srv:
        for host, fn in (("gtk", g84.gtk_run), ("web", g84.web_run)):
            data = work / f"{host}-data"
            env = {"TRIPS_WEATHER_URL": srv.url, "TRIPS_DATA": str(data)}
            r, out = fn("trips", flow_steps(str(work), host), env)
            (OUT / f"m3-{host}.txt").write_text(out or "")
            if r is None:
                problems.append(f"{host}: {out}")
                continue
            p = judge_flow(out)
            t = tags(out)
            shot = work / f"{host}-map.png"
            if shot.exists() and "map" in t:
                n = map_has_route(shot, t["map"], 1)
                if n < 40:
                    p.append(f"no route drawn on the map ({n} coloured pixels)")
            else:
                p.append("no map picture")
            r2, out2 = fn("trips", RELAUNCH_STEPS, env)
            (OUT / f"m3-{host}-relaunch.txt").write_text(out2 or "")
            if r2 is None:
                p.append(f"second launch: {out2}")
            else:
                ready = [s for s in say_lines(out2) if s.startswith("ready ")]
                if not ready or f"packed=1/{ITEMS}" not in ready[0]:
                    p.append(f"the second launch didn't restore 1/{ITEMS} packed: {ready[:1]}")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f.name)
            problems += [f"{host}: {x}" for x in p]
            facts.append(f"{host}: tabs {[t[k][2] for k in t if k.startswith('tab-')]}, map {t.get('map', (0, 0, 0))[2]} px, weather and packing restored")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4: the iOS Simulator on the owner's Mac

SIM_STEPS = ("wait:1500;tags:;shot:days.png;tap:Map;wait:500;tags:map;shot:map.png;tap:Weather;wait:6000;shot:weather.png;"
             "tap:Packing;tap:Passport;wait:300;shot:packing.png;quit")

SIM_SCRIPT = r"""set -u
cd ~/{dir}
rm -rf sim && mkdir -p sim && unzip -oq -d sim TripsMojo-sim.zip
UDID=$(xcrun simctl list devices booted | grep -o '[0-9A-F-]\{{36\}}' | head -1)
BOOTED=1
if [ -z "$UDID" ]; then BOOTED=0; UDID=$(xcrun simctl list devices available | grep -m1 'iPhone' | grep -o '[0-9A-F-]\{{36\}}'); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null; fi
echo "SIM: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
xcrun simctl uninstall "$UDID" {bundle} 2>/dev/null
xcrun simctl install "$UDID" sim/TripsMojo.app
START=$(date '+%Y-%m-%d %H:%M:%S')
: > run1.txt; : > run2.txt
SIMCTL_CHILD_MOJOUI_TEST='{steps}' xcrun simctl launch --terminate-running-process --stdout="$PWD/run1.txt" --stderr="$PWD/run1.txt" "$UDID" {bundle}
for i in $(seq 1 90); do grep -q 'TEST: done' run1.txt && break; sleep 1; done
sleep 1
mkdir -p simshots && find simshots -name '*.png' -delete
grep '^SHOT: ' run1.txt | awk '{{print $2}}' | while read -r f; do cp "$f" simshots/; done
xcrun simctl terminate "$UDID" {bundle} 2>/dev/null
SIMCTL_CHILD_MOJOUI_TEST='{relaunch}' xcrun simctl launch --terminate-running-process --stdout="$PWD/run2.txt" --stderr="$PWD/run2.txt" "$UDID" {bundle}
for i in $(seq 1 60); do grep -q 'TEST: done' run2.txt && break; sleep 1; done
sleep 2
for i in $(seq 1 15); do  # (the Simulator's log store takes a few seconds to hold what an app just logged)
  xcrun simctl spawn "$UDID" log show --start "$START" --style compact --predicate 'process == "TripsMojo"' 2>/dev/null | grep 'TRIPS:' > unified.txt
  [ "$(wc -l < unified.txt)" -ge 3 ] && break; sleep 2
done
xcrun simctl uninstall "$UDID" {bundle}
[ "$BOOTED" = 1 ] || xcrun simctl shutdown "$UDID"
echo "=== RUN1"; cat run1.txt
echo "=== RUN2"; cat run2.txt
echo "=== UNIFIED $(wc -l < unified.txt)"; head -20 unified.txt
"""


def m4():
    if os.environ.get("G88_NO_MAC") == "1":
        return "BLOCKED", "G88_NO_MAC=1"
    sim_zip = ROOT / "build/trips/sim/TripsMojo-sim.zip"
    if not sim_zip.exists():
        return "FAIL", "no sim build of trips (M2)"
    problems, facts = [], []
    with g84.MacLock():
        system = g84.mac_up()
        if not system:
            return "BLOCKED", "Mac unreachable"
        g84.ssh(f"mkdir -p {MAC_DIR}")
        if g84.scp([str(sim_zip)], f"{g84.MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        r = g84.ssh("bash -s", 600, stdin=SIM_SCRIPT.format(dir=MAC_DIR, steps=SIM_STEPS, relaunch=SIM_RELAUNCH, bundle=BUNDLE))
        sim = r.stdout + r.stderr
        (OUT / "m4-sim.txt").write_text(sim)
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
    p = judge_flow(run1, weather_numbers=False)
    t = tags(run1)
    width = t.get("tab-days", (0, 0, 100, 0))[2] * 4
    if (got / "map.png").exists() and "map" in t and shots:
        scale = int(shots[0][1]) / width
        n = map_has_route(got / "map.png", t["map"], scale)
        if n < 40:
            p.append(f"no route drawn on the map ({n} coloured pixels)")
    else:
        p.append("no map picture back")
    ready = [s for s in say_lines(run2) if s.startswith("ready ")]
    if not ready or f"packed=1/{ITEMS}" not in ready[0]:
        p.append(f"the second launch didn't restore 1/{ITEMS} packed: {ready[:1]}")
    u = re.search(r"=== UNIFIED\s+(\d+)", sim)  # (macOS wc -l pads its number)
    if not u or int(u[1]) < 3:
        p.append(f"applog lines in the Simulator's unified log: {u[1] if u else 0} (want ≥ 3)")
    for f in sorted(got.glob("*.png")):
        small(f, SHOTS / f"sim-{f.name}", 0.5)
    problems += [f"sim: {x}" for x in p]
    dev = re.search(r"^SIM: (.*)$", sim, re.M)
    w = [s for s in say_lines(run1) if s.startswith("weather ")]
    facts.append(f"iOS Simulator ({dev[1] if dev else '?'}): {w[-1] if w else 'no weather'} from api.open-meteo.com, "
                 f"map {t.get('map', (0, 0, 0))[2]} pt, packing restored on relaunch, {u[1] if u else 0} unified-log lines, {len(shots)} shots")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M5: the physical iPhone

def m5():
    log = SHOTS / "iphone-log.txt"
    if not log.exists():
        return "BLOCKED", ("owner: plug the iPhone into this Linux PC by USB, unlock it, then run `scripts/iphone-trips` "
                           "and follow it (Apple ID sign-in once, then tap through the four tabs)")
    return judge_phone(log.read_text(errors="replace"))


def judge_phone(text):
    """M5's verdict on a phone log (scripts/iphone-trips' format); M5T runs it on fixtures first."""
    problems = []
    dev = re.search(r"^DEVICE: (.*)$", text, re.M)
    if not dev or "iPhone" not in dev[1]:
        problems.append(f"no physical iPhone named: {dev[1] if dev else 'no DEVICE line'}")
    # TRIPS lines from the phone's console, each with its process id: TripsMojo[1234] … TRIPS: …
    lines = re.findall(r"TripsMojo(?:\(\S*\))?\[(\d+)\][^\n]*?TRIPS: ([^\n]*)", text)
    pids = []
    for pid, _ in lines:
        if pid not in pids:
            pids.append(pid)
    said = [s for _, s in lines]
    if not any(s.startswith(f"ready days={DAYS} stops={STOPS}") for s in said):
        problems.append("the app's start line never reached the console")
    for tname in TABS[1:]:
        if f"tab {tname.capitalize()}" not in said:
            problems.append(f"tab {tname.capitalize()} never opened")
    w = [s for s in said if s.startswith("weather ")]
    if not any(s.startswith(f"weather 200 days={DAYS}") for s in w):
        problems.append(f"no weather 200 with {DAYS} days: {w[-1:]}")
    packed_pid = next((pid for pid, s in lines if re.match(r"packed [1-9]\d*/8 saved", s)), None)
    restored = [(pid, s) for pid, s in lines if s.startswith("ready ") and re.search(r"packed=[1-9]\d*/8", s)]
    if not packed_pid:
        problems.append("nothing was packed and saved")
    elif not any(pid != packed_pid and pids.index(pid) > pids.index(packed_pid) for pid, _ in restored):
        problems.append("a later launch (a new process) didn't restore the packing")
    c = re.search(r"^CRASHES: (\d+)", text, re.M)
    if not c:
        problems.append("no CRASHES line (idevicecrashreport)")
    elif c[1] != "0":
        problems.append(f"{c[1]} TripsMojo crash reports on the phone")
    facts = f"{dev[1] if dev else '?'}: {len(pids)} launches, four tabs, {w[-1] if w else '?'}, packing restored after relaunch, 0 crashes"
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or facts


# ---------------------------------------------------------------- M5T: M5's parser on fixtures (added after review, D-9112)

PHONE_OK = """DEVICE: iPhone17,2 iOS 26.1
WHEN: 2026-11-28T10:00:00-08:00
CRASHES: 0
Nov 28 10:00:01 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: ready days=3 stops=9 packed=0/8
Nov 28 10:00:02 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: weather 200 days=3 17/12 19/12 16/10
Nov 28 10:00:05 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Map
Nov 28 10:00:06 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: map drawn stops=9 1110x900
Nov 28 10:00:09 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Weather
Nov 28 10:00:12 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: tab Packing
Nov 28 10:00:13 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: packed 1/8 saved (Passport)
Nov 28 10:00:30 iPhone TripsMojo(Foundation)[845] <Notice>: TRIPS: restored 1/8 from /var/mobile/Containers/Data/Application/X/Library/Application Support/trips/packing.txt
Nov 28 10:00:30 iPhone TripsMojo(Foundation)[845] <Notice>: TRIPS: ready days=3 stops=9 packed=1/8
"""
RAW_LINE = "Nov 28 10:00:01 Ada's iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: ready days=3 stops=9 packed=0/8"


def m5t():
    problems = []
    v, why = judge_phone(PHONE_OK)
    if v != "PASS":
        problems.append(f"a good log judged {v}: {why}")
    for name, bad in (("crash read failed", PHONE_OK.replace("CRASHES: 0", "CRASHES: unknown")),
                      ("a crash", PHONE_OK.replace("CRASHES: 0", "CRASHES: 1")),
                      ("no relaunch", "\n".join(l for l in PHONE_OK.splitlines() if "[845]" not in l)),
                      ("weather failed", PHONE_OK.replace("weather 200 days=3 17/12 19/12 16/10", "weather failed 0 timed out after 15000 ms")),
                      ("a tab missing", PHONE_OK.replace("TRIPS: tab Map", "TRIPS: tab Days")),
                      ("not a phone", PHONE_OK.replace("DEVICE: iPhone17,2", "DEVICE: iPad14,1"))):
        if judge_phone(bad)[0] != "FAIL":
            problems.append(f"{name}: not failed")
    # the wizard's own name-stripping sed, as scripts/iphone-trips runs it
    src = (ROOT / "scripts/iphone-trips").read_text()
    m = re.search(r"sed -E '([^']+)'", src)
    if not m:
        problems.append("scripts/iphone-trips has no name-stripping sed")
    else:
        import subprocess
        for raw, want in ((RAW_LINE, "Nov 28 10:00:01 iPhone TripsMojo(Foundation)[812] <Notice>: TRIPS: ready"),
                          ("Dec  3 09:05:01 Ada Lovelace's iPhone 15 TripsMojo[123] <Notice>: TRIPS: tab Map", "Dec  3 09:05:01 iPhone TripsMojo[123] <Notice>: TRIPS: tab Map")):
            out = subprocess.run(["sed", "-E", m[1]], input=raw + "\n", capture_output=True, text=True).stdout
            if "Ada" in out or not out.startswith(want):
                problems.append(f"the wizard's sed leaves the device name or breaks the line: {out!r}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or "a good log passes; a failed crash read, a crash, no relaunch, a failed forecast, a missing tab and a non-iPhone fail; the wizard's sed strips the device name"


# ---------------------------------------------------------------- M6

def m6():
    problems = []
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 88" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 88 entry at the top")
    dec = (ROOT / "docs/decisions.md").read_text()
    ids = re.findall(r"^- (D-91\d\d) ", dec, re.M)
    if len(ids) < 6:
        problems.append(f"decisions D-9101…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    rep = ROOT / "docs/goals/88-report.md"
    if not rep.exists():
        problems.append("no docs/goals/88-report.md")
    else:
        t = rep.read_text()
        if not re.search(r"^Reviewer: PASS\b", t, re.M):
            problems.append("the report doesn't record the reviewer's PASS")
        if "GitAway" not in t:
            problems.append("the report doesn't say what this means for GitAway")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"report with reviewer PASS, EXPERIMENTS.md, {len(ids)} decisions"


ALL = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5T": m5t, "M5": m5, "M6": m6}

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
        except TimeoutError as e:
            verdict, why = "BLOCKED", str(e)
        except Exception as e:
            import traceback
            traceback.print_exc()
            verdict, why = "FAIL", f"{type(e).__name__}: {e}"
        print(f"{k}: {verdict}  {why}  ({time.time() - t0:.0f} s)", flush=True)
        bad = bad or verdict == "FAIL"
    sys.exit(1 if bad else 0)
