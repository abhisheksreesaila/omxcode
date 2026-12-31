"""Goal 48 M5(c): one recorded AG-UI stream, replayed into omxcode on GTK, omxcode on the web and a CopilotKit app in
the same Chromium; writes docs/goals/48/bench.json.

  pixi run python scripts/agui_bench.py [--runs 3] [--only omxcode-gtk,omxcode-web,copilotkit]
  pixi run python scripts/agui_bench.py --copilotkit2 [--runs 3]   (goal 106 C6: the same race against CopilotKit 2.0,
      bench/copilotkit2; writes docs/goals/106/bench2.json and regenerates docs/agui.md's Benchmark section from it)
  pixi run python scripts/agui_bench.py --mac [--runs 3]   (goal 106 C6 on the owner's M4: the same race run on the Mac
      itself, omxcode AppKit + the web host + CopilotKit 2.0 in the Mac's Chrome; results into bench2.json's "mac")

The stream: the scripted agent's "bench" scenario (scripts/agui_scenarios.py), > 2,000 events: 300 words, then a
40-component dashboard as render_ui's arguments three bytes at a time, with state deltas between. "burst" sends them as
fast as the socket takes them; "paced" waits 4 ms before each word and argument piece (~250 events/s, a fast model).

What is measured, the same way for every runner, from the moment Send is pressed:
  first_ui_ms       the agent's screen's first component ("Orders, live") is on screen
  last_event_ms     its last component ("end of dashboard") is on screen: every event drawn
  frames_over_16ms  web: requestAnimationFrame gaps over 25 ms (at least one 60 Hz frame dropped) until the end;
                    GTK: main-loop turns that took over 16.7 ms (the UI thread missed a frame)
  peak_mb           web: the tab's peak JS heap (performance.memory; omxcode's web host does its work in its server
                    process, not counted); GTK: the whole process's peak resident memory (VmHWM: GTK, fonts, the Mojo
                    runtime and, when there is one, the GPU driver), started without the demo's million-row dataset
Each number is the median of --runs runs. CopilotKit runs its own Node runtime (bench/copilotkit/server.mjs) in front of
the same agent, as its docs deploy it; omxcode's web host is its own server too.
"""

import json
import os
import platform
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
OUT = ROOT / "docs" / "goals" / "48"
FIRST, LAST = "Orders, live", "end of dashboard"
PROMPT = "Show me orders"
VIEW = (1100, 900)

INSTRUMENT = """(() => {
  const B = window.__bench = {t0: 0, first: -1, last: -1, over: 0, frames: 0, worst: 0, heap: 0};
  let prev = 0;
  const has = (t) => document.body.textContent.includes(t);
  function tick(now) {
    if (B.t0 && B.last < 0) {
      if (prev) { const d = now - prev; B.frames++; if (d > 25) B.over++; if (d > B.worst) B.worst = d; }
      prev = now;
      if (performance.memory) B.heap = Math.max(B.heap, performance.memory.usedJSHeapSize);
      if (B.first < 0 && has(%(first)s)) B.first = now - B.t0;
      if (has(%(last)s)) B.last = now - B.t0;
    }
    requestAnimationFrame(tick);
  }
  requestAnimationFrame(tick);
  return true;
})()""" % {"first": json.dumps(FIRST), "last": json.dumps(LAST)}

RESULT = "new Promise(ok => { const w = () => (window.__bench.last >= 0 ? ok(JSON.stringify(window.__bench)) : setTimeout(w, 50)); w(); })"


def stream_events(scenario):
    import agui_agent
    from ag_ui.core import RunAgentInput
    inp = RunAgentInput(thread_id="t", run_id="r1", state={}, messages=[], tools=[], context=[], forwarded_props={})
    return len(agui_agent.scripted(inp, scenario))


def gtk_run(scenario):
    import agui_agent
    exe = ROOT / "build" / "agentchat" / "linux" / "agentchat"
    with agui_agent.Server(scenario=scenario) as srv:
        steps = f"type:Agent URL={srv.url};type:Message={PROMPT};tap:Send;watch:{FIRST}|{LAST}=90000"
        r = subprocess.run([str(exe)], cwd=ROOT, capture_output=True, text=True, timeout=180,
                           env=dict(os.environ, MOJOUI_TEST=steps, AGUI_URL=srv.url, MOJOUI_WINDOW=f"{VIEW[0]}x{VIEW[1]}", AGENTCHAT_ORDERS="0"))
    m = re.search(r"WATCH: first=([\d.-]+) last=([\d.-]+) stalls=(\d+) worst=([\d.]+) turns=(\d+) peak_mb=(\d+)", r.stdout)
    if not m or float(m.group(2)) < 0:
        raise RuntimeError("GTK run: no WATCH line or never finished:\n" + (r.stdout + r.stderr)[-800:])
    return {"first_ui_ms": float(m.group(1)), "last_event_ms": float(m.group(2)), "frames_over_16ms": int(m.group(3)),
            "worst_ms": float(m.group(4)), "peak_mb": int(m.group(6))}


def web_run(scenario):
    import agui_agent
    import drive

    def measure(page):
        page.evaluate(INSTRUMENT)
        send = page.locator("[data-kind=button]").filter(has_text="Send").first
        send.scroll_into_view_if_needed()
        send.hover()  # (Playwright's actionability waits happen before t0, as CopilotKit's Enter has none)
        page.evaluate("window.__bench.t0 = performance.now()")
        send.click(no_wait_after=True)
        return "BENCH: " + page.evaluate(RESULT) + "\n"

    with agui_agent.Server(scenario=scenario) as srv:
        r, out = drive.web_run(ROOT / "build" / "agentchat" / "web", f"type:Agent URL={srv.url};type:Message={PROMPT}", viewport=VIEW,
                               env={"AGUI_URL": srv.url, "AGENTCHAT_ORDERS": "0"}, during=measure)
    line = next((l for l in out.splitlines() if l.startswith("BENCH: ")), None)
    if r.returncode != 0 or line is None:
        raise RuntimeError("web run failed:\n" + out[-800:])
    b = json.loads(line[len("BENCH: "):])
    return {"first_ui_ms": round(b["first"], 1), "last_event_ms": round(b["last"], 1), "frames_over_16ms": b["over"],
            "worst_ms": round(b["worst"], 1), "peak_mb": round(b["heap"] / 1e6, 1)}


def copilotkit_run(scenario, app="copilotkit", env=None, shots=None):
    import agui_agent
    from playwright.sync_api import sync_playwright
    app = ROOT / "bench" / app
    port = 5180 + (os.getpid() % 500)
    with agui_agent.Server(scenario=scenario) as srv:
        server = subprocess.Popen(["node", "server.mjs"], cwd=app, env=dict(os.environ, PORT=str(port), AGUI_URL=srv.url, **(env or {})),
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            for _ in range(100):
                try:
                    import urllib.request
                    urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=1)
                    break
                except Exception:
                    time.sleep(0.1)
            with sync_playwright() as p:
                import drive
                browser = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
                page = browser.new_page(viewport={"width": VIEW[0], "height": VIEW[1]})
                page.goto(f"http://127.0.0.1:{port}/", wait_until="networkidle")  # (Enter before CopilotKit has connected is ignored)
                box = page.locator("textarea").first
                box.wait_for(timeout=30000)
                box.fill(PROMPT)
                page.evaluate(INSTRUMENT)
                page.evaluate("window.__bench.t0 = performance.now()")
                box.press("Enter")
                b = json.loads(page.evaluate(RESULT))
                page.screenshot(path=str((shots or OUT) / f"bench-{app.name}-{scenario}.png"))
                browser.close()
        finally:
            server.terminate()
    return {"first_ui_ms": round(b["first"], 1), "last_event_ms": round(b["last"], 1), "frames_over_16ms": b["over"],
            "worst_ms": round(b["worst"], 1), "peak_mb": round(b["heap"] / 1e6, 1)}


RUNNERS = {"omxcode-gtk": gtk_run, "omxcode-web": web_run, "copilotkit": copilotkit_run}

# ---- goal 106 C6: the same race against CopilotKit 2.0 ----------------------------------------------------------------
OUT2 = ROOT / "docs" / "goals" / "106"
APP2 = ROOT / "bench" / "copilotkit2"
RERUN2 = "pixi run python scripts/agui_bench.py --copilotkit2"
MAC_WHY = ("not a fair race yet: only the GTK host has the watch: step that times first UI, final screen and main-loop "
           "stalls (the WATCH line); the AppKit host has none, and adding it changes mojoui/hosts/appkit.mojo (hashed source: "
           "the continuation's fresh Mac and Android evidence would go stale); the Mac also has no Node or Playwright for the "
           "CopilotKit side. A CopilotKit-only number on the Mac would not be a race")


def copilotkit2_run(scenario):
    """bench/copilotkit2: CopilotKit 2.0's CopilotChat (react-core) and its runtime (CopilotKitRuntime, an HttpAgent in
    front of the same agent), `useFrontendTool("render_ui")` drawing the partial arguments with the same React components
    as the 1.84 app. GENUI=off: the runtime's generative-UI middleware would otherwise claim a tool named render_ui."""
    return copilotkit_run(scenario, app="copilotkit2", env={"GENUI": "off"}, shots=OUT2)


def ck2_version():
    return json.loads((APP2 / "node_modules" / "@copilotkit" / "react-core" / "package.json").read_text())["version"]


def source_hash():
    import importlib.util
    spec = importlib.util.spec_from_file_location("check106", ROOT / "docs" / "goals" / "106-check.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m.source_hash()


MAC_OUT = ROOT / "build" / "mac-race"


def mac_quiet(limit=3.0):
    """(on the Mac) Wait for a quiet machine, 4 minutes at most, as scripts/mac-ssh does: the load average it saw."""
    ld = 99.0
    for _ in range(48):
        ld = float(subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout.split()[1])  # ("{ 1-min 5-min 15-min }")
        if ld < limit:
            break
        time.sleep(5)
    return ld


def appkit_run(scenario):
    """(on the Mac) omxcode's AppKit build, timed by the host's watch: step (GTK's, mirrored in mojoui/hosts/appkit.mojo)."""
    import agui_agent
    import plistlib
    import tempfile
    bundle = sorted((ROOT / "build" / "agentchat" / "mac").glob("*.app"))[0]
    exe = bundle / "Contents" / "MacOS" / plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())["CFBundleExecutable"]
    load = mac_quiet()
    shot = MAC_OUT / f"bench-mac-appkit-{scenario}.png"
    with agui_agent.Server(scenario=scenario) as srv:
        steps = f"type:Agent URL={srv.url};type:Message={PROMPT};tap:Send;watch:{FIRST}|{LAST}=90000;tags:chat;shot:{shot}"
        r = subprocess.run([str(exe)], cwd=ROOT, capture_output=True, text=True, timeout=240,
                           env=dict(os.environ, MOJOUI_TEST=steps, AGUI_URL=srv.url, MOJOUI_WINDOW=f"{VIEW[0]}x{VIEW[1]}", AGENTCHAT_ORDERS="0",
                                    OMX_CONFIG=tempfile.mkdtemp()))
    m = re.search(r"WATCH: first=([\d.-]+) last=([\d.-]+) stalls=(\d+) worst=([\d.]+) turns=(\d+) peak_mb=(\d+) lead=([\d.-]+)", r.stdout)
    if not m or float(m.group(2)) < 0:
        raise RuntimeError("AppKit run: no WATCH line or never finished:\n" + (r.stdout + r.stderr)[-800:])
    return {"first_ui_ms": float(m.group(1)), "last_event_ms": float(m.group(2)), "frames_over_16ms": int(m.group(3)),
            "worst_ms": float(m.group(4)), "peak_mb": int(m.group(6)), "lead_ms": float(m.group(7)), "turns": int(m.group(5)), "load": load,
            "window_pt": [int(x) for x in (re.search(r"^TAG: chat -?\d+,-?\d+ (\d+)x(\d+)$", r.stdout, re.M) or re.search("()()", "")).groups() if x]}


def mac_web_run(scenario):
    load = mac_quiet()
    row = web_run(scenario)
    row["load"] = load
    return row


def mac_copilotkit2_run(scenario):
    load = mac_quiet()
    row = copilotkit_run(scenario, app="copilotkit2", env={"GENUI": "off"}, shots=MAC_OUT)
    row["load"] = load
    return row


def main_mac_local(runs):
    """--mac-local (run on the Mac by --mac): the three runners, median of `runs`, into build/mac-race/mac.json."""
    MAC_OUT.mkdir(parents=True, exist_ok=True)
    import drive
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
        chrome = b.version
        b.close()
    runners = {"omxcode-appkit": appkit_run, "omxcode-web": mac_web_run, "copilotkit": mac_copilotkit2_run}
    out = {}
    for name, fn in runners.items():
        row = {}
        for scenario in ("bench", "bench_paced"):
            samples = [fn(scenario) for _ in range(runs)]
            m = median([{k: v for k, v in x.items() if k not in ("load", "lead_ms", "turns", "window_pt")} for x in samples])
            m["samples"] = samples
            row[scenario] = m
        flat = {k: v for k, v in row["bench"].items() if k != "samples"}
        flat["burst"] = row["bench"]
        flat["paced"] = row["bench_paced"]
        out[name] = flat
        print(name, "burst:", {k: v for k, v in row["bench"].items() if k != "samples"}, flush=True)
    hw = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip()
    osv = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()
    res = {"machine": f"{platform.node()} · {hw} · macOS {osv}", "chrome": chrome, "runs": runs, "viewport": list(VIEW),
           "agent": "the scripted agent (scripts/agui_agent.py, the same recorded bench stream)",
           "copilotkit_runtime": "bench/copilotkit2/server.mjs on the Mac (pixi's node), app built there",
           "written": time.strftime("%Y-%m-%d %H:%M:%S"), "runners": out}
    (MAC_OUT / "mac.json").write_text(json.dumps(res, indent=1) + "\n")
    print("MACRACE: " + str(MAC_OUT / "mac.json"), flush=True)


MAC_FILES = ["pixi.toml", "pixi.lock", "scripts/build.sh", "scripts/mxlink.sh", "scripts/target.sh", "scripts/web_assets.py", "scripts/agui_bench.py",
             "scripts/agui_agent.py", "scripts/agui_scenarios.py", "scripts/drive.py", "mojoui", "themes", "hosts", "examples/agentchat",
             "apple", "vendor", "fonts", "bridge/mac_ime.m", "bridge/swift", "scripts/swift_bridge.sh", "bench/copilotkit2"]


def main_mac(runs):
    """--mac: the race on the owner's Mac (MAC_SSH, MAC_SSH_KEY, MAC_SSH_DIR as scripts/mac-ssh), into bench2.json's "mac"."""
    host = os.environ.get("MAC_SSH", "bhoomijaprasad@10.0.0.74")
    key = os.path.expanduser(os.environ.get("MAC_SSH_KEY", "~/.ssh/edx_mac"))
    remote = os.environ.get("MAC_SSH_DIR", "omxcode-g106")
    ssh = ["ssh", "-i", key, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host]
    subprocess.run(["ping", "-c", "2", "-W", "3", host.split("@")[-1]], capture_output=True)  # (it sleeps after a minute idle)
    subprocess.run(ssh + ["nohup caffeinate -is -t 21600 >/dev/null 2>&1 &"], check=True, timeout=60)
    MAC_OUT.mkdir(parents=True, exist_ok=True)
    tar = MAC_OUT / "src.tar.gz"
    subprocess.run(["tar", "-czf", str(tar), "--exclude=__pycache__", "--exclude=node_modules", "--exclude=dist"] + MAC_FILES, cwd=ROOT, check=True)
    lock = ["flock", "-w", "5400", os.path.expanduser("~/.cache/omx-mac.lock")]
    subprocess.run(lock + ["scp", "-q", "-i", key, str(tar), f"{host}:{remote}/data/race-src.tar.gz"], check=True)
    script = f"""set -euo pipefail
cd ~/{remote} && tar -xzf data/race-src.tar.gz
export PATH=$HOME/.pixi/bin:$PWD/.pixi/envs/default/bin:$PATH
pixi install > install.txt 2>&1 || {{ tail -20 install.txt; exit 1; }}
rm -rf build/mac-race && mkdir -p build/mac-race
MAC_GPU=metal:1 bash scripts/build.sh agentchat mac > build/mac-race/build-mac.txt 2>&1 || {{ tail -30 build/mac-race/build-mac.txt; exit 1; }}
bash scripts/build.sh agentchat web > build/mac-race/build-web.txt 2>&1 || {{ tail -30 build/mac-race/build-web.txt; exit 1; }}
(cd bench/copilotkit2 && npm ci --no-audit --no-fund > ../../build/mac-race/npm.txt 2>&1 && npm run build >> ../../build/mac-race/npm.txt 2>&1) || {{ tail -20 build/mac-race/npm.txt; exit 1; }}
pixi run python scripts/agui_bench.py --mac-local --runs {runs}
"""
    r = subprocess.run(lock + ssh + ["bash", "-s"], input=script, text=True, capture_output=True, timeout=7200)
    print(r.stdout[-3000:], r.stderr[-1500:], flush=True)
    if r.returncode != 0 or "MACRACE: " not in r.stdout:
        sys.exit("the Mac race failed (exit %d)" % r.returncode)
    subprocess.run(lock + ["scp", "-q", "-i", key, "-r", f"{host}:{remote}/build/mac-race/*", str(MAC_OUT) + "/"], check=True)
    mac = json.loads((MAC_OUT / "mac.json").read_text())
    mac["source_hash"] = source_hash()
    mac["rerun"] = "pixi run python scripts/agui_bench.py --mac"
    shots = {}
    for src, dst in (("bench-mac-appkit-bench.png", "bench-mac-appkit.png"), ("bench-mac-appkit-bench_paced.png", "bench-mac-appkit-paced.png"),
                     ("bench-copilotkit2-bench.png", "bench-mac-copilotkit2.png"), ("bench-copilotkit2-bench_paced.png", "bench-mac-copilotkit2-paced.png")):
        if (MAC_OUT / src).exists():
            (OUT2 / dst).write_bytes((MAC_OUT / src).read_bytes())
            shots["shot_" + dst[len("bench-mac-"):-4].replace("-", "_")] = dst
    mac.update(shots)
    b2 = json.loads((OUT2 / "bench2.json").read_text())
    b2["mac"] = mac
    b2.pop("mac_why", None)
    (OUT2 / "bench2.json").write_text(json.dumps(b2, indent=1) + "\n")
    b1 = json.loads((OUT / "bench.json").read_text()) if (OUT / "bench.json").exists() else None
    write_doc2(b2, b1)
    print("wrote bench2.json's mac and docs/agui.md's Benchmark section")


def faster(theirs, ours):
    """'2.0× sooner' or '2.0× later': ours against theirs (ms)."""
    return f"{theirs / ours:.1f}× sooner" if ours <= theirs else f"{ours / theirs:.1f}× later"


def mac_section(m, ver):
    """The Mac's table and what it says (bench2.json's "mac")."""
    R = m["runners"]
    a, w, c = R["omxcode-appkit"], R["omxcode-web"], R["copilotkit"]

    def row(r, label, unit):
        p = r["paced"]
        return (f"| {label} | {r['first_ui_ms']:.0f} ms | {r['last_event_ms']:.0f} ms | {r['frames_over_16ms']:.0f} (worst {r['worst_ms']:.0f} ms) "
                f"| {p['frames_over_16ms']:.0f} (worst {p['worst_ms']:.0f} ms) | {r['peak_mb']:.0f} MB {unit} |")
    loss = []
    for n, r in (("omxcode AppKit", a), ("omxcode web host", w)):
        for key, what in (("first_ui_ms", "shows the first UI sooner"), ("last_event_ms", "reaches the final screen sooner")):
            if r[key] > c[key]:
                loss.append(f"- **Loss (Mac): CopilotKit {ver} {what} than {n}** ({c[key]:.0f} ms vs {r[key]:.0f} ms).")
        if r["frames_over_16ms"] > c["frames_over_16ms"]:
            loss.append(f"- **Loss (Mac): {n} drops more frames in a burst** ({r['frames_over_16ms']:.0f}, worst {r['worst_ms']:.0f} ms, vs {c['frames_over_16ms']:.0f}, worst {c['worst_ms']:.0f} ms).")
        if r["paced"]["frames_over_16ms"] > c["paced"]["frames_over_16ms"]:
            why = (f" (worst {r['paced']['worst_ms']:.0f} ms). Cause, measured (MOJOUI_PROFILE on the M4, after the partial rebuild, D-10716): "
                   "every rebuild is now partial (only new views built, only changed stacks laid out again; before it, each new component "
                   "rebuilt the whole window, 20-75 ms, docs/goals/106/appkit-profile.txt); the slow turns left, 17-25 ms, are a new KPI "
                   "card's views made (5-12 ms: an NSTextField is ~40 us, a label with its role's font and ink 0.3-1.5 ms, a shaped chip's "
                   "shadow layer ~1 ms) plus its labels' fit (0-8 ms), or AppKit's own layout and display after it (up to 17 ms, with the "
                   "CPU canvases' redraw and the CGImage colour match they cost)"
                   if r is a and a["paced"]["first_ui_ms"] < 0.95 * a["paced"]["last_event_ms"] else "")
            loss.append(f"- **Loss (Mac): {n} drops more frames under a steady stream** ({r['paced']['frames_over_16ms']:.0f} vs {c['paced']['frames_over_16ms']:.0f}){why}.")
        if r["paced"]["first_ui_ms"] > c["paced"]["first_ui_ms"] and r["paced"]["first_ui_ms"] < 0.95 * r["paced"]["last_event_ms"]:
            loss.append(f"- **Loss (Mac): paced, CopilotKit shows the first UI sooner than {n}** ({c['paced']['first_ui_ms']:.0f} ms vs {r['paced']['first_ui_ms']:.0f} ms).")
        if r["paced"]["last_event_ms"] > c["paced"]["last_event_ms"]:
            loss.append(f"- **Loss (Mac, small): paced, CopilotKit's final screen lands sooner than {n}'s** ({c['paced']['last_event_ms']:.0f} ms vs "
                        f"{r['paced']['last_event_ms']:.0f} ms; the stream sets the pace).")
    if a["paced"]["peak_mb"] > 1.5 * a["peak_mb"]:
        loss.append(f"- **Loss (Mac): AppKit's process grows under a steady stream** (peak {a['paced']['peak_mb']:.0f} MB paced vs {a['peak_mb']:.0f} MB in a burst): "
                    "the same whole-window rebuilds, whose replaced views aren't all let go before the run ends (unmeasured beyond the peak; goal 106's partial rebuild brought it from 447 MB to 145 MB, D-10716).")
    if w["peak_mb"] > c["peak_mb"]:
        loss.append(f"- **Loss (Mac): the web host's page holds more JS heap** ({w['peak_mb']:.0f} MB vs {c['peak_mb']:.0f} MB).")
    if a["paced"]["first_ui_ms"] >= 0.95 * a["paced"]["last_event_ms"]:
        loss.insert(0, f"- **Loss (Mac): AppKit doesn't stream yet.** Paced, its first UI comes at the stream's end ({a['paced']['first_ui_ms']:.0f} ms, "
                    f"CopilotKit {c['paced']['first_ui_ms']:.0f} ms): the Apple HTTP transport (mojoui/http_apple.mojo, NSURLSession) reads the whole "
                    "SSE body, then hands its events on (its documented limit: no piece-by-piece delivery from didReceiveData: yet). So "
                    "on the Mac the words and the screen appear when the run ends; the burst numbers are the drawing of the whole "
                    "reply at once. GTK's and the web host's transports stream.")
    if not loss:
        loss.append(f"- **No metric lost** to CopilotKit {ver} on the Mac (medians; samples in bench2.json's mac).")
    leads = [x["lead_ms"] for sc in ("burst", "paced") for x in a[sc]["samples"] if "lead_ms" in x]
    widths = sorted({x["window_pt"][0] for sc in ("burst", "paced") for x in a[sc]["samples"] if x.get("window_pt")})
    if widths and widths[0] < m["viewport"][0] - 20:
        loss.append(f"- **Not like for like (Mac): AppKit's window shrank** to {widths[0]}" + (f"–{widths[-1]}" if widths[-1] != widths[0] else "")
                    + f" pt wide when the reply arrived, from the {m['viewport'][0]}×{m['viewport'][1]} it opened at (the browsers kept theirs): the AppKit "
                    "host lets a window give way to its content's width, a layout bug of its own (goal 106 C2's Mac screenshots show it "
                    "too), so its row is for a narrower window, the long reply clipped at its edge.")
    fixed = ""
    if a["paced"]["first_ui_ms"] < 0.95 * a["paced"]["last_event_ms"]:
        fixed += (f"- **AppKit streams** (the Apple HTTP transport hands each SSE event on as didReceiveData: brings it, since goal 106's "
                  f"fix; proof: docs/goals/106/apple-stream.json): paced, its first UI at {a['paced']['first_ui_ms']:.0f} ms of a "
                  f"{a['paced']['last_event_ms']:.0f} ms stream (CopilotKit {c['paced']['first_ui_ms']:.0f} ms).\n")
    if widths and widths[0] >= m["viewport"][0] - 20:
        fixed += (f"- **AppKit's window kept its size** ({widths[0]} pt wide in every run, asked {m['viewport'][0]}): the host holds the "
                  "window's content size above its rows' hugging (it had shrunk to 435 pt when the reply came, goal 106's fix).\n")
    clock = (f"AppKit's clock starts at the tap on Send, which sends the button's message at once (as GTK's step emits "
             f"\"clicked\"; no performClick: highlight) and runs the watch in the same run-loop turn (the tap took {min(leads):.1f} to "
             f"{max(leads):.1f} ms); the browsers' at the click. " if leads else "")
    loads = [x["load"] for r in R.values() for sc in ("burst", "paced") for x in r[sc]["samples"] if "load" in x]
    return f"""### On the Mac ({m['machine']})

Written by `pixi run python scripts/agui_bench.py --mac` into bench2.json's `mac` (written {m['written']} on the Mac, median of
{m['runs']} runs). Everything ran on the Mac itself: {m['agent']}; omxcode's AppKit build (its own window, {m['viewport'][0]}×{m['viewport'][1]},
timed by the host's `watch:` step, GTK's mirrored: run-loop turns over 16.7 ms, peak RSS from getrusage); the web host and
CopilotKit {ver} (its runtime on the Mac's node) in the Mac's Google Chrome {m['chrome']}, headless, driven by Playwright. Each
run waited for a quiet Mac first (1-minute load under 3, as scripts/mac-ssh does; loads seen {min(loads):.1f} to {max(loads):.1f}).
{clock}The agent is a Python process on the same Mac, so the paced stream itself runs longer than on Linux.

| Runner | First UI (burst) | Final screen (burst) | Dropped frames, burst | Dropped frames, paced | Peak memory |
|---|---|---|---|---|---|
{row(a, 'omxcode, native AppKit', '(process)')}
{row(w, 'omxcode, web host', '(JS heap)')}
{row(c, f'CopilotKit {ver} (React)', '(JS heap)')}

- **Native AppKit**: final screen {faster(c['last_event_ms'], a['last_event_ms'])} than CopilotKit ({a['last_event_ms']:.0f} ms vs {c['last_event_ms']:.0f} ms); first UI {faster(c['first_ui_ms'], a['first_ui_ms'])} ({a['first_ui_ms']:.0f} ms vs {c['first_ui_ms']:.0f} ms).
- **The web host**: final screen {faster(c['last_event_ms'], w['last_event_ms'])} than CopilotKit ({w['last_event_ms']:.0f} ms vs {c['last_event_ms']:.0f} ms).
{fixed}{chr(10).join(loss)}
"""


def write_doc2(b2, b1=None):
    """docs/agui.md's Benchmark section from bench2.json (CopilotKit 2.0), with one line pointing at goal 48's 1.84 run."""
    L = b2["linux"]
    g, w, c = L["omxcode-gtk"], L["omxcode-web"], L["copilotkit"]
    ver = b2["copilotkit_version"]

    def row(r, label, unit):
        p = r["paced"]
        return (f"| {label} | {r['first_ui_ms']:.0f} ms | {r['last_event_ms']:.0f} ms | {r['frames_over_16ms']:.0f} (worst {r['worst_ms']:.0f} ms) "
                f"| {p['frames_over_16ms']:.0f} (worst {p['worst_ms']:.0f} ms) | {r['peak_mb']:.0f} MB {unit} |")
    names = {"omxcode-gtk": "omxcode native GTK", "omxcode-web": "omxcode web host"}
    losses = []
    for key, r in (("omxcode-gtk", g), ("omxcode-web", w)):
        n = names[key]
        if r["first_ui_ms"] > c["first_ui_ms"]:
            losses.append(f"- **Loss: CopilotKit {ver} shows the first UI sooner than the {n}** ({c['first_ui_ms']:.0f} ms vs {r['first_ui_ms']:.0f} ms).")
        if r["last_event_ms"] > c["last_event_ms"]:
            losses.append(f"- **Loss: CopilotKit {ver} reaches the final screen sooner than the {n}** ({c['last_event_ms']:.0f} ms vs {r['last_event_ms']:.0f} ms).")
        if r["frames_over_16ms"] > c["frames_over_16ms"]:
            losses.append(f"- **Loss: the {n} drops more frames in a burst** ({r['frames_over_16ms']:.0f}, worst {r['worst_ms']:.0f} ms, vs CopilotKit's {c['frames_over_16ms']:.0f}, worst {c['worst_ms']:.0f} ms).")
        if r["paced"]["first_ui_ms"] > c["paced"]["first_ui_ms"]:
            losses.append(f"- **Loss: paced, CopilotKit {ver} shows the first UI sooner than the {n}** ({c['paced']['first_ui_ms']:.0f} ms vs {r['paced']['first_ui_ms']:.0f} ms).")
        if r["paced"]["frames_over_16ms"] > c["paced"]["frames_over_16ms"]:
            losses.append(f"- **Loss: the {n} drops more frames under a steady stream** ({r['paced']['frames_over_16ms']:.0f} gaps, worst {r['paced']['worst_ms']:.0f} ms, "
                          f"in ~{r['paced']['last_event_ms'] / 1000:.1f} s, vs CopilotKit's {c['paced']['frames_over_16ms']:.0f}, worst {c['paced']['worst_ms']:.0f} ms).")
    slow = [(names[k], r["paced"]["last_event_ms"]) for k, r in (("omxcode-gtk", g), ("omxcode-web", w)) if r["paced"]["last_event_ms"] > c["paced"]["last_event_ms"]]
    if slow:
        losses.append(f"- **Loss (small): paced, CopilotKit {ver}'s final screen lands sooner** ({c['paced']['last_event_ms']:.0f} ms vs "
                      + ", ".join(f"{n} {v:.0f} ms" for n, v in slow) + "): the stream sets the pace there (every runner ends when it does), "
                      "so this is the tail after its last event, not a speed race; reported, not hidden.")
    if w["peak_mb"] > c["peak_mb"]:
        losses.append(f"- **Loss: the web host's page holds more JS heap than CopilotKit's** ({w['peak_mb']:.0f} MB vs {c['peak_mb']:.0f} MB).")
    if not losses:
        losses.append(f"- **No metric lost** to CopilotKit {ver} in this run (medians; the samples are in bench2.json).")
    old = ""
    if b1 and all(k in b1.get("runners", {}) for k in ("omxcode-gtk", "omxcode-web", "copilotkit")):
        o = b1["runners"]
        old = (f"- **Against CopilotKit 1.84.1** (goal 48, {b1['when']}, docs/goals/48/bench.json, `scripts/agui_bench.py`): final screen "
               f"GTK {o['omxcode-gtk']['last_event_ms']:.0f} ms, web host {o['omxcode-web']['last_event_ms']:.0f} ms, CopilotKit 1.84.1 "
               f"{o['copilotkit']['last_event_ms']:.0f} ms; that run is kept, not repeated here.")
    if b2.get("mac"):
        mac = "- **Mac**: raced too, see the next section."
    else:
        mac = f"- **Mac: not raced**: {b2.get('mac_why', 'no reason given')}."
    sec = f"""## Benchmark (goal 106 C6: the same stream into omxcode and CopilotKit {ver})

Written by `{RERUN2}` from docs/goals/106/bench2.json (written {b2['written']}, median of {b2['runs']} runs,
{b2['machine']}). Goal 48's race, re-run against CopilotKit 2.0: one recorded AG-UI stream ({b2['events']} events: 300
words, then a 40-component dashboard as render_ui's arguments three bytes at a time, state deltas between) replayed into
omxcode on GTK, omxcode on the web host, and a CopilotKit {ver} app (bench/copilotkit2: `CopilotKitProvider` and
`CopilotChat` from @copilotkit/react-core {ver}, its Node runtime `CopilotKitRuntime` with an AG-UI `HttpAgent` in front
of the same agent, `useFrontendTool("render_ui")` drawing the partial arguments with the same plain React components as
the 1.84 app). Both web runners in the same headless Chromium at {b2['viewport'][0]}×{b2['viewport'][1]}; GTK in its own
window, the same size.

| Runner | First UI (burst) | Final screen (burst) | Dropped frames, burst | Dropped frames, paced (~250 events/s) | Peak memory |
|---|---|---|---|---|---|
{row(g, 'omxcode, native GTK', '(process)')}
{row(w, 'omxcode, web host', '(JS heap)')}
{row(c, f'CopilotKit {ver} (React)', '(JS heap)')}

How it's measured, from the moment Send is pressed (the web host: a click, CopilotKit: Enter in its chat's text box):
first UI, the screen's first component ("Orders, live") is in the page's text (web, checked each animation frame) or the
widget tree (GTK, checked after each main-loop turn): not a paint timestamp. Final screen: its last component ("end of
dashboard") is there. Dropped frames: web, requestAnimationFrame gaps over 25 ms; GTK, main-loop turns over 16.7 ms.
Memory is not the same quantity: web rows are the tab's JS heap (omxcode's web host works in its server process, not
counted); the GTK row is the whole native process (GTK, fonts, the Mojo runtime). Paced, every runner ends when the stream
does, so that column is about smoothness, not speed. The runtime's generative-UI middleware is off for this app
(`generativeUI: false`): with it on, CopilotKit's own render_ui (A2UI operations) would claim the tool's name.

What it says:
- **Native GTK**: first UI {ratio(c['first_ui_ms'], g['first_ui_ms'])} sooner and the final screen {ratio(c['last_event_ms'], g['last_event_ms'])} sooner than
  CopilotKit {ver} ({g['last_event_ms']:.0f} ms vs {c['last_event_ms']:.0f} ms); paced, {g['paced']['frames_over_16ms']:.0f} stalls (worst main-loop turn {g['paced']['worst_ms']:.1f} ms).
- **The web host**: final screen in {w['last_event_ms']:.0f} ms vs CopilotKit's {c['last_event_ms']:.0f} ms ({ratio(c['last_event_ms'], w['last_event_ms'])}), JS heap {w['peak_mb']:.0f} MB vs {c['peak_mb']:.0f} MB.
{chr(10).join(losses)}
- **CopilotKit {ver}'s worst frame in a burst**: {c['worst_ms']:.0f} ms.
{mac}
{old}
- **Not measured**: a phone, a real model's pacing (the paced run stands in), CopilotKit's A2UI renderer (its
  `render_ui` with A2UI operations; this race uses a frontend tool, as goal 48 did), cold start.

"""
    if b2.get("mac"):
        sec = sec.rstrip("\n") + "\n\n" + mac_section(b2["mac"], ver) + "\n"
    doc = ROOT / "docs" / "agui.md"
    s = doc.read_text()
    i = s.index("## Benchmark")
    j = s.index("\n## ", i + 5)
    s = s[:i] + sec + s[j + 1:]
    speed = (f"| Speed | {ver}: final screen {c['last_event_ms']:.0f} ms (the race below, {b2['written']}) | final screen GTK "
             f"{g['last_event_ms']:.0f} ms, web host {w['last_event_ms']:.0f} ms (same stream; bench2.json) |")
    s = re.sub(r"^\| Speed \|.*$", lambda _: speed, s, count=1, flags=re.M)
    doc.write_text(s)


def main2(runs):
    """--copilotkit2: build what's needed, race the three runners (median of `runs`), write bench2.json and the doc."""
    gate = subprocess.run(["scripts/gpu-free"], cwd=ROOT, capture_output=True, text=True)
    if gate.returncode != 0:
        sys.exit(f"scripts/gpu-free says not now (exit {gate.returncode}): {(gate.stdout + gate.stderr).strip()}")
    lock = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
    for host in ("linux", "web"):
        b = subprocess.run(lock + ["scripts/build.sh", "agentchat", host], cwd=ROOT, capture_output=True, text=True)
        if b.returncode != 0:
            sys.exit(f"agentchat doesn't build for {host}: {(b.stdout + b.stderr)[-500:]}")
    if not (APP2 / "dist").exists():
        b = subprocess.run("npm ci --no-audit --no-fund && npm run build", shell=True, cwd=APP2, capture_output=True, text=True)
        if b.returncode != 0:
            sys.exit(f"bench/copilotkit2 doesn't build: {(b.stdout + b.stderr)[-500:]}")
    h = source_hash()  # (taken right before the runs that produce the numbers)
    runners = {"omxcode-gtk": gtk_run, "omxcode-web": web_run, "copilotkit": copilotkit2_run}
    linux = {}
    for name, fn in runners.items():
        row = {}
        for scenario in ("bench", "bench_paced"):
            samples = [fn(scenario) for _ in range(runs)]
            m = median(samples)
            m["samples"] = samples
            row[scenario] = m
        flat = {k: v for k, v in row["bench"].items() if k != "samples"}
        flat["burst"] = row["bench"]
        flat["paced"] = row["bench_paced"]
        linux[name] = flat
        print(name, "burst:", {k: v for k, v in row["bench"].items() if k != "samples"}, "paced:", {k: v for k, v in row["bench_paced"].items() if k != "samples"}, flush=True)
    old2 = json.loads((OUT2 / "bench2.json").read_text()) if (OUT2 / "bench2.json").exists() else {}
    result = {"copilotkit_version": ck2_version(), "stream": "bench (scripts/agui_scenarios.py)", "events": stream_events("bench"),
              "paced_events": stream_events("bench_paced"), "runs": runs, "viewport": list(VIEW),
              "machine": f"{platform.node()} · {platform.processor() or platform.machine()} · {platform.system()} {platform.release()}",
              "written": time.strftime("%Y-%m-%d %H:%M:%S"),
              "definitions": __doc__.split("What is measured", 1)[1].split("Each number")[0].strip(),
              "linux": linux, "mac": old2.get("mac"), "mac_why": old2.get("mac_why") if old2.get("mac") else MAC_WHY,
              "shot_copilotkit": "bench-copilotkit2-bench.png", "shot_copilotkit_paced": "bench-copilotkit2-bench_paced.png",
              "source_hash": h, "rerun": RERUN2}
    (OUT2 / "bench2.json").write_text(json.dumps(result, indent=1) + "\n")
    b1 = json.loads((OUT / "bench.json").read_text()) if (OUT / "bench.json").exists() else None
    write_doc2(result, b1)
    print("wrote docs/goals/106/bench2.json and docs/agui.md's Benchmark section")


def median(rows):
    out = {}
    for k in rows[0]:
        vals = [r[k] for r in rows]
        out[k] = statistics.median(vals)
    return out


def ratio(a, b):
    return f"{a / b:.1f}×" if b else "—"


def write_doc(b):
    """docs/agui.md's Benchmark section, from bench.json's numbers (never typed by hand: they can't drift apart)."""
    R = b["runners"]
    if not all(k in R for k in ("omxcode-gtk", "omxcode-web", "copilotkit")):
        return
    g, w, c = R["omxcode-gtk"], R["omxcode-web"], R["copilotkit"]

    def row(r, label, unit):
        p = r["paced"]
        return (f"| {label} | {r['first_ui_ms']:.0f} ms | {r['last_event_ms']:.0f} ms | {r['frames_over_16ms']:.0f} (worst {r['worst_ms']:.0f} ms) "
                f"| {p['frames_over_16ms']:.0f} (worst {p['worst_ms']:.0f} ms) | {r['peak_mb']:.0f} MB {unit} |")
    losses = []
    if w["first_ui_ms"] > c["first_ui_ms"]:
        losses.append(f"- **Loss: CopilotKit shows the first UI sooner than the web host** ({c['first_ui_ms']:.0f} ms vs "
                      f"{w['first_ui_ms']:.0f} ms): the web host's server takes the stream, then the page asks for the change.")
    if w["paced"]["frames_over_16ms"] > c["paced"]["frames_over_16ms"]:
        losses.append(f"- **Loss: the web host drops frames under a steady stream** ({w['paced']['frames_over_16ms']:.0f} gaps over 25 ms in "
                      f"~{w['paced']['last_event_ms'] / 1000:.1f} s, worst {w['paced']['worst_ms']:.0f} ms) where CopilotKit drops "
                      f"{c['paced']['frames_over_16ms']:.0f}: each change the server sends is swapped into the page's DOM, and a long chat "
                      "makes those swaps big. Next: send only the changed views (the GTK host already patches).")
    if g["first_ui_ms"] > c["first_ui_ms"] or g["last_event_ms"] > c["last_event_ms"]:
        losses.append("- **Loss: native GTK was slower than CopilotKit on " + ("first UI" if g["first_ui_ms"] > c["first_ui_ms"] else "every event drawn") + "**.")
    sec = f"""## Benchmark (goal 48 M5: the same stream into omxcode and CopilotKit)

Written by `pixi run python scripts/agui_bench.py` from docs/goals/48/bench.json ({b['when']}, median of {b['runs']} runs,
{b['machine']}). One recorded AG-UI stream ({b['events']} events: 300 words, then a 40-component dashboard as render_ui's
arguments three bytes at a time, state deltas between) replayed into omxcode on GTK, omxcode on the web host, and a
CopilotKit 1.84.1 app (bench/copilotkit: CopilotChat, its Node runtime with an AG-UI HttpAgent, `useFrontendTool("render_ui")`
drawing the partial arguments with plain React components). Both web runners in the same headless Chromium at
{b['viewport'][0]}×{b['viewport'][1]}; GTK in its own window, the same size.

| Runner | First UI (burst) | Final screen (burst) | Dropped frames, burst | Dropped frames, paced (~250 events/s) | Peak memory |
|---|---|---|---|---|---|
{row(g, 'omxcode, native GTK', '(process)')}
{row(w, 'omxcode, web host', '(JS heap)')}
{row(c, 'CopilotKit (React)', '(JS heap)')}

How it's measured, from the moment Send is pressed (the web runners: a click, CopilotKit: Enter, as its chat takes it):
first UI, the screen's first component ("Orders, live") is in the page's text (web, checked each animation frame) or the
widget tree (GTK, checked after each main-loop turn): not a paint timestamp. Final screen: its last component ("end of
dashboard") is there: the final state, not every intermediate one (omxcode rebuilds a streaming screen when a component
finishes or 64 bytes arrive; CopilotKit renders as React batches). Dropped frames: web, requestAnimationFrame gaps over
25 ms; GTK, main-loop turns over 16.7 ms. Memory is not the same quantity: web rows are the tab's JS heap (omxcode's web
host works in its server process, not counted); the GTK row is the whole native process (GTK, fonts, the Mojo runtime),
started without the demo's million-row dataset. Paced, every runner ends when the stream does, so that column is about
smoothness, not speed.

What it says:
- **Native GTK**: first UI {ratio(c['first_ui_ms'], g['first_ui_ms'])} sooner and the final screen {ratio(c['last_event_ms'], g['last_event_ms'])} sooner
  than CopilotKit ({g['last_event_ms']:.0f} ms vs {c['last_event_ms']:.0f} ms); paced, {g['paced']['frames_over_16ms']:.0f} stalls (worst main-loop turn {g['paced']['worst_ms']:.1f} ms).
- **The web host** reaches the final screen {ratio(c['last_event_ms'], w['last_event_ms'])} sooner than CopilotKit ({w['last_event_ms']:.0f} ms vs {c['last_event_ms']:.0f} ms) with
  {ratio(c['peak_mb'], w['peak_mb'])} less JS heap.
{chr(10).join(losses)}
- **CopilotKit's worst frame in a burst**: {c['worst_ms']:.0f} ms (React reconciling the tool's render at once).
- **Not measured**: other machines, a phone, a real model's pacing (the paced run stands in), CopilotKit's A2UI renderer
  (its v2 API; this uses its documented v1 frontend-tool render), cold start.
- **Only omxcode, in this comparison**: one Mojo file native on GTK and on the web; an agent in the app's own process
  (tests/test_local_agent.mojo: 2,000+ events in ~26 ms through the same handler); a chart over a million rows the agent
  never sends (0.3 ms on the GPU).

"""
    doc = ROOT / "docs" / "agui.md"
    s = doc.read_text()
    if "## Benchmark" in s:
        i = s.index("## Benchmark")
        j = s.index("\n## ", i + 5)
        s = s[:i] + sec + s[j + 1:]
    else:
        s = s.replace("## Gallery", sec + "## Gallery", 1)
    doc.write_text(s)


def doc(b1):
    """The Benchmark section: CopilotKit 2.0's race once docs/goals/106/bench2.json exists (with a line for 1.84), else 1.84's."""
    if (OUT2 / "bench2.json").exists():
        write_doc2(json.loads((OUT2 / "bench2.json").read_text()), b1)
    else:
        write_doc(b1)


def main():
    if "--doc" in sys.argv:  # (only rewrite the section from the kept numbers)
        doc(json.loads((OUT / "bench.json").read_text()))
        return
    runs = int(sys.argv[sys.argv.index("--runs") + 1]) if "--runs" in sys.argv else 3
    if "--mac-local" in sys.argv:  # (on the Mac, started by --mac)
        main_mac_local(runs)
        return
    if "--mac" in sys.argv:
        main_mac(runs)
        return
    import headless
    headless.ensure()
    runs = int(sys.argv[sys.argv.index("--runs") + 1]) if "--runs" in sys.argv else 3
    if "--copilotkit2" in sys.argv:
        main2(runs)
        return
    only = sys.argv[sys.argv.index("--only") + 1].split(",") if "--only" in sys.argv else list(RUNNERS)
    if "omxcode-gtk" in only or "omxcode-web" in only:
        for host in ("linux", "web"):
            b = subprocess.run(["scripts/build.sh", "agentchat", host], cwd=ROOT, capture_output=True, text=True)
            if b.returncode != 0:
                sys.exit(f"agentchat doesn't build for {host}: {(b.stdout + b.stderr)[-500:]}")
    if "copilotkit" in only and not (ROOT / "bench/copilotkit/dist").exists():
        b = subprocess.run("npm ci && npm run build", shell=True, cwd=ROOT / "bench/copilotkit", capture_output=True, text=True)
        if b.returncode != 0:
            sys.exit(f"bench/copilotkit doesn't build: {(b.stdout + b.stderr)[-500:]}")
    old = json.loads((OUT / "bench.json").read_text()) if (OUT / "bench.json").exists() else {}
    result = {"stream": "bench (scripts/agui_scenarios.py)", "events": stream_events("bench"), "paced_events": stream_events("bench_paced"),
              "runs": runs, "viewport": list(VIEW), "machine": f"{platform.node()} · {platform.processor() or platform.machine()} · {platform.system()} {platform.release()}",
              "when": time.strftime("%Y-%m-%d %H:%M"), "definitions": __doc__.split("What is measured", 1)[1].split("Each number")[0].strip(),
              "runners": old.get("runners", {})}
    for name in only:
        row = {}
        for scenario in ("bench", "bench_paced"):
            samples = []
            for _ in range(runs):
                samples.append(RUNNERS[name](scenario))
            m = median(samples)
            m["samples"] = samples
            row[scenario] = m
        flat = {k: v for k, v in row["bench"].items() if k != "samples"}
        flat["burst"] = row["bench"]
        flat["paced"] = row["bench_paced"]
        result["runners"][name] = flat
        print(name, "burst:", {k: v for k, v in row["bench"].items() if k != "samples"}, "paced:", {k: v for k, v in row["bench_paced"].items() if k != "samples"}, flush=True)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "bench.json").write_text(json.dumps(result, indent=1) + "\n")
    doc(result)
    print("wrote docs/goals/48/bench.json and docs/agui.md's Benchmark section")


if __name__ == "__main__":
    main()
