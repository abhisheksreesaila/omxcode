"""Goal 106 C2 (docs/goals/106.md, Continuation): the four agent apps on the owner's M4 Mac (the AppKit host), against the
scripted AG-UI agent, end to end:

    pixi run python docs/goals/106/mac.py            # all four; writes docs/goals/106/c2-mac.json
    pixi run python docs/goals/106/mac.py agentstart # one app (the others keep their last result)

Each run: the scripted agent (scripts/agui_agent.py, record=True) on a free port on this box, an SSH reverse tunnel so the
Mac reaches it at the same port on 127.0.0.1, and scripts/mac-ssh (a native build on the Mac, the MOJOUI_TEST steps, the
app's stdout and its report back in build/mac-ssh/). What is on screen is read back from the running app, as gui.py does
on GTK and the web: `tags:` (each tagged view's box, in points from the window's top left), `say:`, `words:` and `shot:`
(the window's content as AppKit draws it, PNG). The proof per app is what docs/goals/106-check.py's c2() reads:
  agentstart  card: the PriceTag views on screen (inside the window) and the card's words in the chat's transcript
  agentcustom composed + drawn: PriceTag and Gauge on screen (their rects), render_ui offered both, no refusal
  agenta2ui   bound_text_changed: the bound balance read before and after the agent's updateDataModel differs;
              event_valid: the Pay Bill click's client event (as the agent received it) validates against A2UI's schema
  threads     same_transcript: two threads made, the app quit, a new process on the same data folder: the thread list and
              the open thread's transcript read back identical; the other thread opened from the list
"source_hash" is docs/goals/106-check.py --hash taken right before the runs (the evidence is stale once the code changes).
Needs: MAC_SSH (default bhoomijaprasad@10.0.0.74), MAC_SSH_KEY (default ~/.ssh/edx_mac), MAC_SSH_DIR (default
omxcode-g106: the Mac folder holding this run's pixi environment). No local GPU work: the build and the app run on the Mac.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
sys.path.insert(0, str(ROOT / "scripts"))
EVID = ROOT / "docs" / "goals" / "106"
OUT = ROOT / "build" / "g106" / "mac"
JSON = EVID / "c2-mac.json"
HOST = os.environ.setdefault("MAC_SSH", "bhoomijaprasad@10.0.0.74")
KEY = os.path.expanduser(os.environ.setdefault("MAC_SSH_KEY", "~/.ssh/edx_mac"))
os.environ.setdefault("MAC_SSH_DIR", "omxcode-g106")
SSH = ["ssh", "-i", KEY, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]

TAG = re.compile(r"^TAG: (\S+) (-?\d+),(-?\d+) (\d+)x(\d+)$", re.M)
SAYS = re.compile(r"^SAYS: (\S+) = (.*)$", re.M)
WORDS = re.compile(r"^WORDS: (\S+) = (.*)$", re.M)
SHOT = re.compile(r"^SHOT: (\S+) (\d+)x(\d+) px (\d+)x(\d+) pt$", re.M)
BALANCE = "a2ui:gallery-account-balance:balance"
CARD_WORDS = ["A day in Lisbon", "Tram 28, day pass", "€6.40"]  # (what the `start` scenario sends: scripts/quickstart_time.py)


def say(*a):
    print(*a, flush=True)


def source_hash():
    r = subprocess.run(["pixi", "run", "python", "docs/goals/106-check.py", "--hash"], cwd=ROOT, capture_output=True, text=True)
    return r.stdout.strip().splitlines()[-1]


def mac(cmd, timeout=60):
    return subprocess.run(SSH + [HOST, cmd], capture_output=True, text=True, timeout=timeout)


def wake():
    """The Mac idle-sleeps after a minute: a ping wakes it, then caffeinate keeps it awake (6 h, only if none runs)."""
    subprocess.run(["ping", "-c", "2", "-W", "2", HOST.split("@")[-1]], capture_output=True)
    mac("pgrep -x caffeinate > /dev/null || (nohup caffeinate -is -t 21600 > /dev/null 2>&1 &)")


class Tunnel:
    """ssh -R port:127.0.0.1:port: the Mac's 127.0.0.1:port reaches the agent on this box's port."""

    def __init__(self, port):
        self.port = port

    def __enter__(self):
        self.p = subprocess.Popen(SSH + ["-N", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=15",
                                         "-R", f"{self.port}:127.0.0.1:{self.port}", HOST], stderr=subprocess.PIPE, text=True)
        for _ in range(40):  # (up when the Mac answers on the port)
            if self.p.poll() is not None:
                raise RuntimeError("the reverse tunnel failed: " + self.p.stderr.read()[-500:])
            r = mac(f"curl -s -o /dev/null -w '%{{http_code}}' -m 2 http://127.0.0.1:{self.port}/ || true", 20)
            if r.stdout.strip() not in ("", "000"):
                return self
            time.sleep(0.5)
        raise RuntimeError("the reverse tunnel never answered on the Mac")

    def __exit__(self, *exc):
        self.p.terminate()
        try:
            self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()


def run_app(app, name, steps, env, nobuild=False):
    """scripts/mac-ssh <app> with these steps and variables: (the app's stdout + the report's log, the report folder)."""
    OUT.mkdir(parents=True, exist_ok=True)
    sf = OUT / f"{name}-steps.txt"
    sf.write_text(steps.replace(";", "\n") + "\n")
    e = dict(os.environ, MAC_ENV=",".join(f"{k}={v}" for k, v in env.items()), MAC_QUIET="0",
             MAC_NOBUILD="1" if nobuild else "0")
    folder = env.get("OMX_DATA", "")
    if folder.startswith("{data}/"):  # (an empty data folder made first, as gui.py's fresh_data: mac-ssh makes only OMX_CONFIG)
        mac(f"mkdir -p ~/{os.environ['MAC_SSH_DIR']}/data/{folder[len('{data}/'):]}")
    started = time.time()
    r = subprocess.run(["scripts/mac-ssh", app, str(sf)], cwd=ROOT, env=e, capture_output=True, text=True, timeout=5400)
    took = time.time() - started
    (OUT / f"{name}-mac-ssh.txt").write_text(r.stdout + r.stderr)
    if r.returncode != 0:
        raise RuntimeError(f"{name}: scripts/mac-ssh failed (exit {r.returncode}): {(r.stdout + r.stderr)[-2500:]}")
    report = ROOT / r.stdout.strip().splitlines()[-1]
    out = (report / "stdout.txt").read_text(errors="replace") if (report / "stdout.txt").exists() else ""
    log = (report / "log.txt").read_text(errors="replace") if (report / "log.txt").exists() else ""
    bad = [l for l in (out + "\n" + log).splitlines() if "TEST: " in l and "TEST: done" not in l]
    say(f"{name}: ran in {took:.0f} s, report {report.relative_to(ROOT)}" + (f"; {len(bad)} TEST problems" if bad else ""))
    if bad:
        raise RuntimeError(f"{name}: a step didn't apply: {bad[:6]}")
    if "exit 0" not in r.stdout:
        raise RuntimeError(f"{name}: the app didn't end cleanly: {r.stdout[-1500:]}")
    return out + "\n" + log, report


def rects(out, prefix):
    found = {}
    for m in TAG.finditer(out):
        tag = m.group(1)
        if tag.startswith(prefix) and tag[len(prefix):] not in found:
            found[tag[len(prefix):]] = [int(m.group(i)) for i in range(2, 6)]
    return found


def shot_of(out, report, name):
    """The shot the steps took (fetched back in the report's out/): copied to docs/goals/106/c2-mac-<name>.png;
    (its file name there, the window's size in points, pixels per point)."""
    m = [x for x in SHOT.finditer(out) if x.group(1).endswith(f"/{name}.png")]
    src = report / "out" / f"{name}.png"
    if not m or not src.exists():
        raise RuntimeError(f"{name}: no screenshot came back ({src})")
    m = m[-1]
    dst = EVID / f"c2-mac-{name}.png"
    shutil.copyfile(src, dst)
    return dst.name, (int(m.group(4)), int(m.group(5))), int(m.group(2)) / max(1, int(m.group(4)))


def inside(rect, size):
    x, y, w, h = rect
    return w > 4 and h > 4 and x >= 0 and y >= 0 and x + w <= size[0] + 1 and y + h <= size[1] + 1


def inked(shot_name, rect, scale):
    """The share of the rect's pixels in the screenshot that are strongly coloured (max - min channel > 60): a drawn
    Gauge's arc. Its box alone isn't proof: on Android the box was there while the arc was missing (goal 106 C3)."""
    from PIL import Image
    x, y, w, h = rect
    im = Image.open(EVID / shot_name).convert("RGB").crop((int(x * scale), int(y * scale), int((x + w) * scale), int((y + h) * scale)))
    b = im.tobytes()
    n = len(b) // 3
    return sum(1 for i in range(0, 3 * n, 3) if max(b[i:i + 3]) - min(b[i:i + 3]) > 60) / max(1, n)


def outline(shot, boxes, scale, name):
    from PIL import Image, ImageDraw
    im = Image.open(EVID / shot).convert("RGB")
    d = ImageDraw.Draw(im)
    for label, (x, y, w, h) in boxes.items():
        d.rectangle([x * scale, y * scale, (x + w) * scale - 1, (y + h) * scale - 1], outline=(255, 0, 160), width=3)
        d.text((x * scale + 6, y * scale + 6), label, fill=(255, 0, 160))
    dst = EVID / f"c2-mac-{name}-rects.png"
    im.save(dst)
    return dst.name


# ---------------------------------------------------------------------------------------------------------------------

def agentstart():
    import agui_agent
    with agui_agent.Server(scenario="start", record=True) as srv, Tunnel(srv.httpd.server_address[1]):
        steps = (f"type:Agent URL={srv.url};type:Message=Plan a day in Lisbon;tap:Send;pause:3000;tags:own:;"
                 f"words:chat-transcript;shot:{{out}}/agentstart.png")
        out, report = run_app("agentstart", "agentstart", steps, {"AGUI_URL": srv.url, "OMX_DATA": "{data}/g106-agentstart-%d" % time.time()})
        inputs = list(srv.inputs)
    shot, size, scale = shot_of(out, report, "agentstart")
    boxes = rects(out, "own:")
    said = [m.group(2) for m in WORDS.finditer(out) if m.group(1) == "chat-transcript"]
    transcript = said[-1] if said else ""
    missing = [w for w in CARD_WORDS if w not in transcript]
    on = "PriceTag" in boxes and inside(boxes["PriceTag"], size)
    res = {"card": bool(on and not missing), "rects_pt": boxes, "window_pt": list(size), "transcript": transcript,
           "card_words_missing": missing, "runs": len(inputs), "shot": shot, "report": str(report.relative_to(ROOT))}
    if boxes:
        res["shot_rects"] = outline(shot, boxes, scale, "agentstart")
    return res


def agentcustom():
    import agui_agent
    kinds = {"PriceTag": "composed", "Gauge": "drawn"}
    with agui_agent.Server(scenario="custom", record=True) as srv, Tunnel(srv.httpd.server_address[1]):
        steps = f"type:Agent URL={srv.url};type:Message=Plan my Lisbon budget;tap:Send;pause:3000;tags:own:;shot:{{out}}/agentcustom.png"
        out, report = run_app("agentcustom", "agentcustom", steps, {"AGUI_URL": srv.url, "OMX_DATA": "{data}/g106-agentcustom-%d" % time.time()})
        inputs = list(srv.inputs)
    shot, size, scale = shot_of(out, report, "agentcustom")
    boxes = rects(out, "own:")
    tools = [t for i in inputs for t in (i.get("tools") or []) if t.get("name") == "render_ui"]
    offered = sorted(set(((tools[0].get("parameters") or {}).get("$defs") or {}).get("components", {})) & set(kinds)) if tools else []
    answers = [m.get("content", "") for i in inputs for m in i.get("messages", []) if m.get("role") == "tool"]
    refused = [a for a in answers if "error" in a]
    ok = lambda n: n in boxes and inside(boxes[n], size) and n in offered and not refused
    ink = round(inked(shot, boxes["Gauge"], scale), 4) if "Gauge" in boxes else 0.0
    return {"composed": ok("PriceTag"), "drawn": ok("Gauge") and ink >= 0.01, "gauge_ink_share": ink, "components": kinds, "rects_pt": boxes, "window_pt": list(size),
            "offered": offered, "refused": refused, "runs": len(inputs), "shot": shot,
            "shot_rects": outline(shot, {k: v for k, v in boxes.items() if k in kinds}, scale, "agentcustom"),
            "report": str(report.relative_to(ROOT))}


def agenta2ui():
    import agui_agent
    import jsonschema
    with agui_agent.Server(scenario="a2ui", record=True) as srv, Tunnel(srv.httpd.server_address[1]):
        steps = (f"type:Agent URL={srv.url};type:Message=Show my balance;tap:Send;pause:3000;say:{BALANCE};tags:a2ui:;"
                 f"shot:{{out}}/agenta2ui.png;type:Message=Refresh;tap:Send;pause:3000;say:{BALANCE};"
                 f"shot:{{out}}/agenta2ui-after.png;tap:Pay Bill;pause:3000")
        out, report = run_app("agenta2ui", "agenta2ui", steps, {"AGUI_URL": srv.url, "OMX_DATA": "{data}/g106-agenta2ui-%d" % time.time()})
        inputs = list(srv.inputs)
    shot, size, scale = shot_of(out, report, "agenta2ui")
    after, _, _ = shot_of(out, report, "agenta2ui-after")
    said = [m.group(2).strip() for m in SAYS.finditer(out) if m.group(1) == BALANCE]
    events = [((((i.get("forwardedProps") or {}).get("copilotkit") or {}).get("ui") or {}).get("metadata") or {}).get("extensions", {}).get("copilotkit_action")
              for i in inputs]
    events = [e for e in events if e]
    schema_file = ROOT / "tests" / "fixtures" / "a2ui" / "schema" / "a2ui_client_to_server.json"
    valid, why = False, "no run carried the click's action"
    if events:
        try:
            jsonschema.validate(events[-1], json.loads(schema_file.read_text()))
            valid, why = True, ""
        except jsonschema.ValidationError as e:
            why = e.message[:300]
    boxes = rects(out, "a2ui:")
    return {"bound_text_changed": len(said) >= 2 and bool(said[0]) and said[0] != said[1],
            "bound_before": said[0] if said else None, "bound_after": said[1] if len(said) > 1 else None,
            "event_valid": valid, "event_invalid_why": why, "client_event": events[-1] if events else None,
            "schema": str(schema_file.relative_to(ROOT)), "runs": len(inputs), "rects_pt": boxes, "window_pt": list(size),
            # (C7 on the Mac: the sample's Divider against its card's content column, as GTK's gui.py reads them)
            "divider_rect": boxes.get("gallery-account-balance:divider"), "card_content_rect": boxes.get("gallery-account-balance:main_column"),
            "shot": shot, "shot_after_update": after,
            "shot_rects": outline(shot, {k: v for k, v in boxes.items() if k.count(":") == 1}, scale, "agenta2ui"),
            "report": str(report.relative_to(ROOT))}


def threads():
    """gui.py's m4 on the Mac: two mac-ssh runs (two processes, the second built by the first: MAC_NOBUILD), one data
    folder on the Mac."""
    import agui_agent
    data = "{data}/g106-threads-%d" % time.time()
    with agui_agent.Server(scenario="threads", record=True) as srv, Tunnel(srv.httpd.server_address[1]):
        env = {"AGUI_URL": srv.url, "OMX_DATA": data}
        first = (f"type:Agent URL={srv.url};type:Message=Hello there;tap:Send;pause:2500;"
                 f"tap:chat-new;type:Message=Budget for three days in Lisbon;tap:Send;pause:3500;"
                 f"tap:chat-threads;tags:thread:;tap:chat-threads;words:chat-transcript")
        out1, rep1 = run_app("agentcustom", "threads-1", first, env)
        second = (f"pause:1500;tap:chat-threads;tags:thread:;tap:chat-threads;words:chat-transcript;tags:own:;"
                  f"shot:{{out}}/threads.png;tap:chat-threads;tap:Hello there;pause:800;words:chat-transcript")
        out2, rep2 = run_app("agentcustom", "threads-2", second, env, nobuild=True)
        inputs = list(srv.inputs)
    shot, size, scale = shot_of(out2, rep2, "threads")
    ids1, ids2 = list(rects(out1, "thread:")), list(rects(out2, "thread:"))
    said1 = [m.group(2) for m in WORDS.finditer(out1) if m.group(1) == "chat-transcript"]
    said2 = [m.group(2) for m in WORDS.finditer(out2) if m.group(1) == "chat-transcript"]
    sent = sorted(set(i.get("threadId") for i in inputs))
    other = said2[1] if len(said2) > 1 else ""
    problems = []
    if len(ids1) < 2:
        problems.append(f"fewer than 2 threads listed: {ids1}")
    if sorted(ids1) != sent:
        problems.append(f"the runs came on threads {sent}, the list shows {ids1}")
    if sorted(ids1) != sorted(ids2):
        problems.append(f"threads {ids1} before, {ids2} after the restart")
    if not said1 or not said2 or said1[0] != said2[0]:
        problems.append("the open thread's transcript changed across the restart")
    if "Hello there" not in other or (ids1 and ids1[-1] not in other):
        problems.append(f"the other thread, opened from the list after the restart, reads {other!r}")
    boxes = rects(out2, "own:")
    return {"same_transcript": not problems, "problems": problems,
            "before": {"threads": ids1, "transcript": said1[0] if said1 else None, "report": str(rep1.relative_to(ROOT))},
            "after_restart": {"threads": ids2, "transcript": said2[0] if said2 else None, "other_thread": other,
                              "report": str(rep2.relative_to(ROOT))},
            "relaunched": "two mac-ssh runs: the app quit after the first (its closing() saves), a new process for the second",
            "data_folder": data, "run_thread_ids": sent, "runs": len(inputs), "own_rects_pt": boxes, "window_pt": list(size),
            "shot": shot}


APPS = {"agentstart": agentstart, "agentcustom": agentcustom, "agenta2ui": agenta2ui, "threads": threads}

if __name__ == "__main__":
    want = sys.argv[1:] or list(APPS)
    for a in want:
        if a not in APPS:
            sys.exit(f"usage: mac.py [{' | '.join(APPS)}]")
    wake()
    machine = mac("echo \"$(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion), $(hostname -s)\"").stdout.strip()
    h = source_hash()
    say(f"Mac: {machine}; source hash {h}")
    old = json.loads(JSON.read_text()) if JSON.exists() and len(want) < len(APPS) else {}
    apps = old.get("apps", {}) if old.get("source_hash") == h else {}
    failed = []
    for a in want:
        try:
            apps[a] = APPS[a]()
        except Exception as e:
            apps[a] = {"error": str(e)[-3000:]}
        flags = {k: v for k, v in apps[a].items() if isinstance(v, bool) and k != "relaunched"}
        say(f"{a}: {flags or apps[a].get('error')}")
        if not flags or not all(flags.values()):
            failed.append(a)
    now = source_hash()
    res = {"milestone": "C2", "machine": machine, "host": "AppKit (mojoui/hosts/appkit.mojo), native arm64 build on the Mac",
           "agent": "scripts/agui_agent.py on this box, reached from the Mac through ssh -R",
           "source_hash": h, "rerun": "pixi run python docs/goals/106/mac.py", "when": time.strftime("%Y-%m-%d %H:%M:%S"),
           "apps": apps}
    if now != h:
        res["note"] = f"the sources changed during the run (hash {h} -> {now}): re-run"
        say(res["note"])
    JSON.write_text(json.dumps(res, indent=1, ensure_ascii=False) + "\n")
    say(f"wrote {JSON.relative_to(ROOT)}" + (f"; not proven: {failed}" if failed else "; all proven: " + ", ".join(want)))
    sys.exit(1 if failed or now != h else 0)
