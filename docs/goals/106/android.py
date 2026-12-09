"""Goal 106 C3 (docs/goals/106.md, Continuation): the four agent apps on the Android emulator (the Android host:
mojoui/hosts/android.mojo and MojoActivity.java), against the scripted AG-UI agent, end to end:

    pixi run python docs/goals/106/android.py            # all four; writes docs/goals/106/c3-android.json
    pixi run python docs/goals/106/android.py agentstart # one app (the others keep their last result, same hash)

Local GPU work (the emulator, the builds): run it only when `scripts/gpu-free` says yes (it checks and stops otherwise).
Each app is built for Android (scripts/build.sh <app> android), installed on the AVD `mojoui` and driven with real input
(scripts/android_drive.py: adb taps and typed keys); the scripted agent (scripts/agui_agent.py, record=True) runs on this
box and the app reaches it at the same 127.0.0.1 URL through `adb reverse`, typed into its Agent URL field.
What's on screen is read back from the real views (uiautomator; each tagged view carries its tag as its accessibility
description, as every host's tests use): tags (boxes in dp from the screen's top left), say (a tagged text's words),
words (every text inside a tagged view, in order) and screenshots (screencap). The proof per app is what
docs/goals/106-check.py's c3() reads (the same keys as C2's; see docs/goals/106/mac.py).
Threads need SQLite: Android lets an app load only the NDK's public libraries (no libsqlite) and its own lib/<abi>/, so
scripts/build.sh packs lib/<abi>/libsqlite3.so (the official amalgamation, built with the NDK's clang) when an NDK is
installed (docs/android.md). If the threads run fails and no SQLite library is reachable by the app (none in the APK,
none in the system's public libraries), the evidence says "blocked" with that missing piece, and the three other apps'
results.
"""
import json
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
sys.path.insert(0, str(ROOT / "scripts"))
import android_drive as ad  # noqa: E402

EVID = ROOT / "docs" / "goals" / "106"
OUT = ROOT / "build" / "g106" / "android"
JSON = EVID / "c3-android.json"
LOCK = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
GATE_OK = "owner 12-08: gpu is relatively free"
BALANCE = "a2ui:gallery-account-balance:balance"
CARD_WORDS = ["A day in Lisbon", "Tram 28, day pass", "€6.40"]
REPLY = "Here is a day in Lisbon, priced with your app's own PriceTag."  # (the agent's words: Markdown, which drew nothing on Android once)
HIDDEN = re.compile("[⁠​]")  # (the joiners and breaks mojoui.linebreak puts in a label's words)


def say(*a):
    print(*a, flush=True)


def gate(wait_s=1800):
    """Waits (checking every 30 s, at most wait_s) until scripts/gpu-free says the GPUs may be used; stops otherwise."""
    deadline = time.time() + wait_s
    while True:
        r = subprocess.run(["scripts/gpu-free"], cwd=ROOT, env=dict(os.environ, OMX_GPU_OWNER_OK=GATE_OK), capture_output=True, text=True)
        if r.returncode == 0:
            return
        if time.time() > deadline:
            sys.exit(f"scripts/gpu-free says not now (exit {r.returncode}): {(r.stdout + r.stderr).strip()[-300:]}")
        time.sleep(30)


def source_hash():
    r = subprocess.run(["pixi", "run", "python", "docs/goals/106-check.py", "--hash"], cwd=ROOT, capture_output=True, text=True)
    return r.stdout.strip().splitlines()[-1]


def build(app):
    gate()
    r = subprocess.run(LOCK + ["scripts/build.sh", app, "android"], cwd=ROOT, capture_output=True, text=True, timeout=3600)
    (OUT / f"{app}-build.txt").write_text(r.stdout + r.stderr)
    if r.returncode != 0:
        raise RuntimeError(f"{app} doesn't build for Android: " + (r.stdout + r.stderr)[-1500:])


# ---- reading the screen back ----------------------------------------------------------------------------------------

def tree():
    return ad.dump()


def walk(el):
    """Every view node under the app's content, in document order (the views' order)."""
    inside = []

    def go(e, on):
        if e.tag == "node":
            on = on or e.get("resource-id") == "android:id/content"
            if on and e.get("resource-id") != "android:id/content":
                inside.append(e)
        for c in e:
            go(c, on)
    go(el, False)
    return inside


def box(e, scale):
    x1, y1, x2, y2 = [int(v) for v in re.findall(r"-?\d+", e.get("bounds", "[0,0][0,0]"))]
    return [round(x1 / scale), round(y1 / scale), round((x2 - x1) / scale), round((y2 - y1) / scale)]


def tags(prefix, scale):
    """{tag without prefix: [x, y, w, h] in dp} of the first view tagged prefix+name (`tags:` on the other hosts)."""
    found = {}
    for e in walk(tree()):
        d = e.get("content-desc", "")
        if d.startswith(prefix) and d[len(prefix):] not in found:
            found[d[len(prefix):]] = box(e, scale)
    return found


def says(tag):
    """The words of the first text tagged `tag` (`say:`)."""
    for e in walk(tree()):
        if e.get("content-desc", "") == tag:
            return HIDDEN.sub("", e.get("text", ""))
    return None


def words(tag):
    """Every text's words inside the first view tagged `tag`, in reading order (`words:`), " | " between them."""
    def find(e):
        if e.tag == "node" and e.get("content-desc", "") == tag:
            return e
        for c in e:
            f = find(c)
            if f is not None:
                return f
        return None
    top = find(tree())
    if top is None:
        return None
    said = [HIDDEN.sub("", e.get("text", "")) for e in top.iter("node") if e.get("class", "").endswith(".TextView")]
    return " | ".join(s for s in said if s)


def shot(name):
    p = EVID / f"c3-android-{name}.png"
    p.write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True, timeout=60).stdout)
    return p.name


def screen_dp(scale):
    m = re.search(r"(\d+)x(\d+)", ad.adb("shell", "wm", "size").split("Override size:")[-1])
    return [round(int(m.group(1)) / scale), round(int(m.group(2)) / scale)]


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


def outline(shot_name, boxes, scale, name):
    from PIL import Image, ImageDraw
    im = Image.open(EVID / shot_name).convert("RGB")
    d = ImageDraw.Draw(im)
    for label, (x, y, w, h) in boxes.items():
        d.rectangle([x * scale, y * scale, (x + w) * scale - 1, (y + h) * scale - 1], outline=(255, 0, 160), width=4)
        d.text((x * scale + 8, y * scale + 8), label, fill=(255, 0, 160))
    dst = EVID / f"c3-android-{name}-rects.png"
    im.save(dst)
    return dst.name


def act(steps, scale):
    """android_drive's steps (tap:, type:…), plus pause:ms."""
    for s in [s for s in steps.split(";") if s]:
        if s.startswith("pause:"):
            time.sleep(int(s[6:]) / 1000)
        else:
            ad.step(s, scale)


def reverse(srv):
    """adb reverse: the emulator's 127.0.0.1:<port> is this box's agent, so the app calls the same URL as on every other
    host (the agent refuses a run whose Host isn't this machine's: 10.0.2.2 got a 403, its DNS-rebinding guard)."""
    port = srv.httpd.server_address[1]
    ad.adb("reverse", f"tcp:{port}", f"tcp:{port}", check=True)
    return srv.url


def pid(pkg):
    return ad.adb("shell", "pidof", pkg).strip()


def started(app, clear, landscape=False):
    pkg = ad.launch(app, landscape=landscape, clear=clear)
    return pkg, ad.density(), pid(pkg)


def no_crash(name):
    c = ad.crash_lines()
    if c:
        raise RuntimeError(f"{name}: the app crashed: {' | '.join(c[:6])}")


# ---- the four apps ----------------------------------------------------------------------------------------------------

def agentstart():
    import agui_agent
    build("agentstart")
    with agui_agent.Server(scenario="start", record=True) as srv:
        url = reverse(srv)
        pkg, scale, p = started("agentstart", clear=True)
        act(f"type:Agent URL={url};type:Message=Plan a day in Lisbon;tap:Send;pause:4000", scale)
        boxes, transcript, s = tags("own:", scale), words("chat-transcript") or "", shot("agentstart")
        no_crash("agentstart")
        inputs = list(srv.inputs)
    size = screen_dp(scale)
    missing = [w for w in CARD_WORDS if w not in transcript]
    on = "PriceTag" in boxes and inside(boxes["PriceTag"], size)
    return {"card": bool(on and not missing), "reply": REPLY in transcript, "rects_dp": boxes, "screen_dp": size, "transcript": transcript,
            "card_words_missing": missing, "runs": len(inputs), "pid": p, "shot": s,
            "shot_rects": outline(s, boxes, scale, "agentstart")}


def agentcustom():
    import agui_agent
    kinds = {"PriceTag": "composed", "Gauge": "drawn"}
    build("agentcustom")
    with agui_agent.Server(scenario="custom", record=True) as srv:
        url = reverse(srv)
        pkg, scale, p = started("agentcustom", clear=True)
        act(f"type:Agent URL={url};type:Message=Plan my Lisbon budget;tap:Send;pause:4000", scale)
        boxes, s = tags("own:", scale), shot("agentcustom")
        no_crash("agentcustom")
        inputs = list(srv.inputs)
    size = screen_dp(scale)
    tools = [t for i in inputs for t in (i.get("tools") or []) if t.get("name") == "render_ui"]
    offered = sorted(set(((tools[0].get("parameters") or {}).get("$defs") or {}).get("components", {})) & set(kinds)) if tools else []
    refused = [m.get("content", "") for i in inputs for m in i.get("messages", []) if m.get("role") == "tool" and "error" in m.get("content", "")]
    ok = lambda n: n in boxes and inside(boxes[n], size) and n in offered and not refused
    ink = round(inked(s, boxes["Gauge"], scale), 4) if "Gauge" in boxes else 0.0
    return {"composed": ok("PriceTag"), "drawn": ok("Gauge") and ink >= 0.01, "gauge_ink_share": ink, "components": kinds, "rects_dp": boxes, "screen_dp": size,
            "offered": offered, "refused": refused, "runs": len(inputs), "pid": p, "shot": s,
            "shot_rects": outline(s, {k: v for k, v in boxes.items() if k in kinds}, scale, "agentcustom")}


def agenta2ui():
    import agui_agent
    import jsonschema
    build("agenta2ui")
    with agui_agent.Server(scenario="a2ui", record=True) as srv:
        url = reverse(srv)
        pkg, scale, p = started("agenta2ui", clear=True)
        act(f"type:Agent URL={url};type:Message=Show my balance;tap:Send;pause:4000", scale)
        before, boxes, s = says(BALANCE), tags("a2ui:", scale), shot("agenta2ui")
        act("type:Message=Refresh;tap:Send;pause:4000", scale)
        after, s2 = says(BALANCE), shot("agenta2ui-after")
        act("tap:Pay Bill;pause:4000", scale)
        no_crash("agenta2ui")
        inputs = list(srv.inputs)
    size = screen_dp(scale)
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
    return {"bound_text_changed": bool(before) and before != after, "bound_before": before, "bound_after": after,
            "event_valid": valid, "event_invalid_why": why, "client_event": events[-1] if events else None,
            "schema": str(schema_file.relative_to(ROOT)), "runs": len(inputs), "rects_dp": boxes, "screen_dp": size,
            "pid": p, "shot": s, "shot_after_update": s2,
            "shot_rects": outline(s, {k: v for k, v in boxes.items() if k.count(":") == 1}, scale, "agenta2ui")}


def thread_ids(scale, until=None):
    """Every listed thread's id, the list scrolled through by real swipes: agentchat's list is 64 pt a row and shows at
    most 4 (D-10743), so more threads, or a row taller than 64 pt on a phone, put rows below its edge, where uiautomator
    (which reads only views on screen) can't see them. until: stop once a button with these words is on screen (to tap it)."""
    seen = []
    for k in range(8):
        rows = tags("thread:", scale)
        seen += [r for r in rows if r not in seen]
        if until is not None and any(e.get("text", "") == until for e in walk(tree())):
            break
        if not rows or (k > 0 and list(rows) == last):
            break
        last = list(rows)
        x, y, w, h = rows[last[-1]]  # (the lowest row shown: drag it up by its height, inside the list)
        cx, top, bottom = round((x + w / 2) * scale), round((y + 4) * scale), round((y + h - 4) * scale)
        ad.adb("shell", "input", "swipe", str(cx), str(bottom), str(cx), str(top), "600")
        time.sleep(0.6)
    return seen


def header_rects(scale):
    """The chat header's box (tag chat-header) and its Chats and New chat buttons' (found by their accessible names), in dp."""
    found = {}
    for e in walk(tree()):
        d = e.get("content-desc", "")
        if d in ("chat-header", "Chats", "New chat") and d not in found:
            found[d] = box(e, scale)
    return found


def threads():
    """gui.py's m4 on Android: run 1 makes two threads, waits 2 s (the saves are jobs of milliseconds), and the process
    is ended (am force-stop: Android ends apps without a callback); run 2 is a new process on the same app data.
    Portrait: the chat header (title, the 280 dp Agent URL field, Chats, New chat) wraps onto more lines, as the web's
    flex row does (MojoActivity.Stack, D-10740); the header's own boxes are recorded to show Chats and New chat on screen.
    The header's icon buttons are tapped by their accessible names (Chats, New chat), as a screen reader finds them: on
    Android an icon-only button's description is its label, not its tag (android_drive, D-9408)."""
    import agui_agent
    build("agentcustom")
    with agui_agent.Server(scenario="threads", record=True) as srv:
        url = reverse(srv)
        pkg, scale, p1 = started("agentcustom", clear=True)
        act(f"type:Agent URL={url};type:Message=Hello there;tap:Send;pause:3000;tap:New chat;"
            f"type:Message=Budget for three days in Lisbon;tap:Send;pause:4000;tap:Chats", scale)
        ids1 = thread_ids(scale)
        act("tap:Chats", scale)
        said1 = words("chat-transcript")
        no_crash("threads run 1")
        time.sleep(2)
        ad.adb("shell", "am", "force-stop", pkg)
        pkg, scale, p2 = started("agentcustom", clear=False)
        act("pause:1500;tap:Chats", scale)
        ids2 = thread_ids(scale)
        act("tap:Chats", scale)
        said2 = words("chat-transcript")
        boxes, s = tags("own:", scale), shot("threads")
        header, size = header_rects(scale), screen_dp(scale)
        other = ""
        try:
            act("tap:Chats", scale)
            thread_ids(scale, until="Hello there")
            act("tap:Hello there;pause:1000", scale)
            other = words("chat-transcript") or ""
        except Exception as e:
            other = f"(couldn't open it: {e})"
        no_crash("threads run 2")
        inputs = list(srv.inputs)
    sent = sorted(set(i.get("threadId") for i in inputs))
    problems = []
    if len(ids1) < 2:
        problems.append(f"fewer than 2 threads listed: {ids1}")
    if sorted(ids1) != sent:
        problems.append(f"the runs came on threads {sent}, the list shows {ids1}")
    if sorted(ids1) != sorted(ids2):
        problems.append(f"threads {ids1} before, {ids2} after the restart")
    if not said1 or said1 != said2:
        problems.append(f"the open thread's transcript changed across the restart: {said1!r} -> {said2!r}")
    if "Hello there" not in other or (ids1 and ids1[-1] not in other):
        problems.append(f"the other thread, opened from the list after the restart, reads {other!r}")
    if p1 == p2:
        problems.append(f"the app wasn't relaunched (pid {p1} both times)")
    for b in ("Chats", "New chat"):  # (in portrait: the header row wraps rather than push them past the screen's edge)
        if b not in header or not inside(header[b], size):
            problems.append(f"the header's {b} button isn't on the {size} dp screen: {header.get(b)}")
    return {"same_transcript": not problems, "problems": problems,
            "before": {"threads": ids1, "transcript": said1, "pid": p1},
            "after_restart": {"threads": ids2, "transcript": said2, "pid": p2, "other_thread": other},
            "run_thread_ids": sent, "runs": len(inputs), "own_rects_dp": boxes, "header_rects_dp": header, "screen_dp": size, "shot": s,
            "ended_by": "am force-stop 2 s after the last step (a new process after)", "orientation": "portrait",
            "sqlite": sqlite_reachable("agentcustom")}


def sqlite_reachable(app):
    """Where the app could load SQLite from on this device: the APK's own lib/ or Android's public native libraries."""
    import zipfile
    apk = next((ROOT / "build" / app / "android").glob("*.apk"), None)
    bundled = [n for n in zipfile.ZipFile(apk).namelist() if "sqlite" in n] if apk else []
    public = [l for l in ad.adb("shell", "cat", "/system/etc/public.libraries.txt").split() if "sqlite" in l]
    return bundled + public


APPS = {"agentstart": agentstart, "agentcustom": agentcustom, "agenta2ui": agenta2ui, "threads": threads}

if __name__ == "__main__":
    want = sys.argv[1:] or list(APPS)
    for a in want:
        if a not in APPS:
            sys.exit(f"usage: android.py [{' | '.join(APPS)}]")
    OUT.mkdir(parents=True, exist_ok=True)
    gate()
    h = source_hash()
    ad.ensure_emulator()
    machine = "Android emulator, AVD mojoui, Android %s, %s" % (ad.adb("shell", "getprop", "ro.build.version.release").strip(),
                                                                 ad.adb("shell", "getprop", "ro.product.cpu.abi").strip())
    say(f"{machine}; source hash {h}")
    old = json.loads(JSON.read_text()) if JSON.exists() and len(want) < len(APPS) else {}
    apps = old.get("apps", {}) if old.get("source_hash") == h else {}
    failed = []
    for a in want:
        try:
            apps[a] = APPS[a]()
        except Exception as e:
            apps[a] = {"error": str(e)[-3000:]}
        flags = {k: v for k, v in apps[a].items() if isinstance(v, bool)}
        say(f"{a}: {flags or apps[a].get('error')}")
        if not flags or not all(flags.values()):
            failed.append(a)
    ad.adb("shell", "settings", "put", "system", "user_rotation", "0")
    ad.adb("reverse", "--remove-all")
    now = source_hash()
    res = {"milestone": "C3", "machine": machine, "host": "Android (mojoui/hosts/android.mojo + MojoActivity.java), x86_64 APK",
           "agent": "scripts/agui_agent.py on this box, reached from the emulator at 127.0.0.1 through adb reverse",
           "source_hash": h, "rerun": "pixi run python docs/goals/106/android.py", "when": time.strftime("%Y-%m-%d %H:%M:%S"),
           "apps": apps}
    t = apps.get("threads", {})
    if t and t.get("same_transcript") is not True:
        found = sqlite_reachable("agentcustom")
        res["sqlite_reachable"] = found
        if not found:
            res["blocked"] = ("threads on Android: no SQLite the app can load. mojoui.sqlite dlopens libsqlite3 (the system's on "
                              "Linux and the Mac), but Android's linker lets an app (targetSdk 36) load only the NDK's public "
                              "libraries (/system/etc/public.libraries.txt: no libsqlite) and the APK bundles none, so ThreadStore "
                              "turns itself off and threads live only while the app runs. Missing: an SQLite build for Android "
                              "in the APK: scripts/build.sh compiles the amalgamation with the NDK's clang and packs it as "
                              "lib/<abi>/libsqlite3.so (the name mojoui.sqlite dlopens) only when it finds an NDK "
                              "(ANDROID_NDK_HOME, /mnt/data/android-sdk-extra/ndk/* or $ANDROID_HOME/ndk/*: docs/android.md).")
    if now != h:
        res["note"] = f"the sources changed during the run (hash {h} -> {now}): re-run"
        say(res["note"])
    JSON.write_text(json.dumps(res, indent=1, ensure_ascii=False) + "\n")
    say(f"wrote {JSON.relative_to(ROOT)}" + (f"; not proven: {failed}" if failed else "; all proven: " + ", ".join(want))
        + (f"; BLOCKED: {res['blocked'][:120]}…" if res.get("blocked") else ""))
    sys.exit(1 if failed or now != h else 0)
