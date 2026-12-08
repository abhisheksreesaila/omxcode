"""The GUI halves of goal 106's milestones (docs/goals/106.md), run by docs/goals/106-check.py:

    pixi run python docs/goals/106/gui.py M1

Each milestone builds its example for GTK and the web host, runs it against the scripted AG-UI agent
(scripts/agui_agent.py), reads what is on screen back from the running app (the hosts' `tags:` step: each tagged view's
box in window pixels) and writes build/g106/<milestone>.json with the screenshots' paths. The checker judges the numbers.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
sys.path.insert(0, str(ROOT / "scripts"))
BUILD = ROOT / "build"
OUT = BUILD / "g106"
LOCK = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
TAG = re.compile(r"^TAG: (\S+) (-?\d+),(-?\d+) (\d+)x(\d+)$", re.M)


def build(example, *hosts):
    for host in hosts:
        r = subprocess.run(LOCK + ["scripts/build.sh", example, host], cwd=ROOT, capture_output=True, text=True, timeout=3600)
        if r.returncode != 0:
            raise RuntimeError(f"{example} doesn't build for {host}: " + (r.stdout + r.stderr)[-1500:])


def gtk(example, steps):
    """The example's GTK build on a headless X display, driven by MOJOUI_TEST steps: its output."""
    import headless
    headless.ensure()
    exe = BUILD / example / "linux" / example
    r = subprocess.run([str(exe)], cwd=ROOT, env=dict(os.environ, MOJOUI_TEST=steps), capture_output=True, text=True, timeout=300)
    out = r.stdout + r.stderr
    if r.returncode != 0 or "CRITICAL" in out or "TEST: " in out:  # (a crash, a GTK error, or a step that didn't apply)
        raise RuntimeError(f"GTK run failed (exit {r.returncode}): {out[-1500:]}")
    return out


def web(example, steps):
    """The example's web build in headless Chromium (scripts/drive.py), driven by the same steps: its output."""
    import drive
    r, out = drive.web_run(BUILD / example / "web", steps)
    if r.returncode != 0 or "PAGE ERRORS" in out:
        raise RuntimeError("web run failed: " + out[-1500:])
    return out


def rects(out, prefix):
    """{name: [x, y, w, h]} of the views whose tag is prefix + name (the first of each), from the `tags:` step's lines."""
    found = {}
    for m in TAG.finditer(out):
        tag = m.group(1)
        if tag.startswith(prefix) and tag[len(prefix):] not in found:
            found[tag[len(prefix):]] = [int(m.group(i)) for i in range(2, 6)]
    return found


def outline(shot, boxes, path):
    """A copy of the screenshot with each rect outlined (for a person to see that the boxes sit on the components)."""
    from PIL import Image, ImageDraw
    im = Image.open(shot).convert("RGB")
    d = ImageDraw.Draw(im)
    for name, (x, y, w, h) in boxes.items():
        d.rectangle([x, y, x + w - 1, y + h - 1], outline=(255, 0, 160), width=2)
        d.text((x + 4, y + 4), name, fill=(255, 0, 160))
    im.save(path)


# ---------------------------------------------------------------------------------------------------------------------

def m1():
    """Your own components: examples/agentcustom registers PriceTag (composed) and Gauge (drawn); the scripted agent's
    `custom` scenario renders both (only if render_ui's schema lists them); their boxes are read from the running app."""
    import agui_agent
    kinds = {"PriceTag": "composed", "Gauge": "drawn"}
    build("agentcustom", "linux", "web")
    res = {"components": kinds, "hosts": {}}
    for host in ("gtk", "web"):
        shot = OUT / f"m1-{host}.png"
        if shot.exists():
            shot.unlink()
        with agui_agent.Server(scenario="custom", record=True) as srv:
            os.environ["AGUI_URL"] = srv.url  # (the app reads it at start; the step sets the field too)
            steps = (f"type:Agent URL={srv.url};type:Message=Plan my Lisbon budget;tap:Send;pause:3000;"
                     f"tags:own:;shot:{shot}")
            try:
                out = gtk("agentcustom", steps) if host == "gtk" else web("agentcustom", steps)
            finally:
                os.environ.pop("AGUI_URL", None)
            inputs = list(srv.inputs)
        boxes = rects(out, "own:")
        tools = [t for i in inputs for t in (i.get("tools") or []) if t.get("name") == "render_ui"]
        offered = sorted(set(((tools[0].get("parameters") or {}).get("$defs") or {}).get("components", {})) & set(kinds)) if tools else []
        answers = [m.get("content", "") for i in inputs for m in i.get("messages", []) if m.get("role") == "tool"]
        if any("error" in a for a in answers):
            raise RuntimeError(f"{host}: the app refused the agent's UI: {answers}")
        if not shot.exists():
            raise RuntimeError(f"{host}: no screenshot at {shot}: {out[-800:]}")
        outline(shot, boxes, OUT / f"m1-{host}-rects.png")
        res["hosts"][host] = {"shot": str(shot.relative_to(ROOT)), "rects": boxes, "offered": offered, "runs": len(inputs)}
        print(f"{host}: {boxes} (render_ui offered {offered}; {len(inputs)} runs)", flush=True)
    (OUT / "m1.json").write_text(json.dumps(res, indent=1) + "\n")
    return res


SAYS = re.compile(r"^SAYS: (\S+) = (.*)$", re.M)
BALANCE = "a2ui:gallery-account-balance:balance"


def m3():
    """A2UI: examples/agenta2ui against the scripted agent's `a2ui` scenario, which sends the official account-balance
    sample (tests/fixtures/a2ui) as CopilotKit 2.0's AG-UI activities. A screenshot; "Refresh" makes the agent send an
    updateDataModel and the bound balance is read back from the running app before and after (a second screenshot); then
    Pay Bill is clicked and the client event the agent received (forwardedProps.copilotkit.ui.metadata.extensions
    .copilotkit_action, as CopilotKit sends it) goes into m3.json for the checker to validate against the official schema."""
    import agui_agent
    build("agenta2ui", "linux", "web")
    res = {"sample": "account-balance.json", "hosts": {}}
    for host in ("gtk", "web"):
        shot, after = OUT / f"m3-{host}.png", OUT / f"m3-{host}-after.png"
        for p in (shot, after):
            if p.exists():
                p.unlink()
        with agui_agent.Server(scenario="a2ui", record=True) as srv:
            os.environ["AGUI_URL"] = srv.url
            steps = (f"type:Agent URL={srv.url};type:Message=Show my balance;tap:Send;pause:3000;say:{BALANCE};tags:a2ui:;shot:{shot};"
                     f"type:Message=Refresh;tap:Send;pause:3000;say:{BALANCE};shot:{after};tap:Pay Bill;pause:3000")
            try:
                out = gtk("agenta2ui", steps) if host == "gtk" else web("agenta2ui", steps)
            finally:
                os.environ.pop("AGUI_URL", None)
            inputs = list(srv.inputs)
        said = [m.group(2).strip() for m in SAYS.finditer(out) if m.group(1) == BALANCE]
        if len(said) < 2:
            raise RuntimeError(f"{host}: the balance wasn't read twice: {out[-1200:]}")
        events = [((((i.get("forwardedProps") or {}).get("copilotkit") or {}).get("ui") or {}).get("metadata") or {}).get("extensions", {}).get("copilotkit_action")
                  for i in inputs]
        events = [e for e in events if e]
        if not events:
            raise RuntimeError(f"{host}: no run carried the click's action ({len(inputs)} runs)")
        users = [m.get("content", "") for m in inputs[-1].get("messages", []) if m.get("role") == "user"]
        boxes = rects(out, "a2ui:")
        if not shot.exists() or not after.exists():
            raise RuntimeError(f"{host}: a screenshot is missing: {out[-800:]}")
        outline(shot, {k: v for k, v in boxes.items() if k.count(":") == 1}, OUT / f"m3-{host}-rects.png")
        res["hosts"][host] = {"shot": str(shot.relative_to(ROOT)), "shot_after_update": str(after.relative_to(ROOT)),
                              "bound_before": said[0], "bound_after": said[1], "client_event": events[-1],
                              "user_message": users[-1] if users else "", "runs": len(inputs), "rects": boxes}
        print(f"{host}: balance {said[0]!r} -> {said[1]!r}; click sent {json.dumps(events[-1])}", flush=True)
    (OUT / "m3.json").write_text(json.dumps(res, indent=1) + "\n")
    return res


MILESTONES = {"M1": m1, "M3": m3}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    want = (sys.argv[1] if len(sys.argv) > 1 else "").upper()
    if want not in MILESTONES:
        sys.exit(f"usage: gui.py {'|'.join(MILESTONES)}")
    MILESTONES[want]()
