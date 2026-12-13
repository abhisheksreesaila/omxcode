"""Goal 106 C5: omxcode's AgentChat against an agent served by CopilotKit 2.0's own runtime.

    pixi run python docs/goals/106/c5.py            (writes docs/goals/106/c5-runtime.json and its screenshots)

What runs: the scripted AG-UI agent (scripts/agui_agent.py, scenario `a2ui`) behind CopilotKit 2.0's runtime
(bench/copilotkit2/server.mjs: `CopilotKitRuntime` + `createCopilotKitRuntimeHandler`, multi-route, the agent as an
@ag-ui/client `HttpAgent`, CopilotKit's default generative-UI settings). examples/agenta2ui's GTK build (headless Xvfb)
is pointed at the runtime's own run route, `POST /api/copilotkit/agent/bench/run`: no request-shape change, the route
takes the AG-UI RunAgentInput AgentChat already sends and streams AG-UI events back as SSE. Every request the runtime
answers is logged by the server (RUN_LOG=1: route, status, SSE events streamed back).

Steps (as gui.py's M3, through the runtime): "Show my balance" (the agent's A2UI surface, the official account-balance
sample, drawn natively; the bound balance read back from the running app; screenshot), "Refresh" (an updateDataModel:
the balance read again; screenshot), then the surface's Pay Bill button is tapped: its follow-up run must reach the
runtime and be accepted (HTTP 200, events streamed back), the agent must receive the click's A2UI action through the
runtime (forwardedProps.copilotkit.ui.metadata.extensions.copilotkit_action), and its reply must be drawn.
"""
import importlib.util
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
HERE = ROOT / "docs" / "goals" / "106"
APP = ROOT / "bench" / "copilotkit2"
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(HERE))
import gui  # noqa: E402  (build, gtk, rects, outline, SAYS, BALANCE)

RERUN = "pixi run python docs/goals/106/c5.py"
QWEN_URL = os.environ.get("QWEN_URL", "http://127.0.0.1:8181/v1")
QWEN_ASK = "Call render_ui to show a Card titled Lisbon day with a Table of three sights and their ticket prices. Reply in one short sentence."


def check_module():
    spec = importlib.util.spec_from_file_location("check106", ROOT / "docs" / "goals" / "106-check.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def runtime_version():
    return json.loads((APP / "node_modules" / "@copilotkit" / "runtime" / "package.json").read_text())["version"]


class Runtime:
    """bench/copilotkit2/server.mjs in front of `agent_url`; `log` = its per-request JSON lines."""

    def __init__(self, agent_url, extra=None):
        self.port = free_port()
        self.url = f"http://127.0.0.1:{self.port}/api/copilotkit"
        env = dict(os.environ, AGUI_URL=agent_url, PORT=str(self.port), RUN_LOG="1", **(extra or {}))
        self.p = subprocess.Popen(["node", "server.mjs"], cwd=APP, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for _ in range(150):
            try:
                urllib.request.urlopen(self.url + "/info", timeout=1).read()
                return
            except Exception:
                if self.p.poll() is not None:
                    raise RuntimeError("the CopilotKit runtime didn't start: " + self.p.stdout.read()[-1500:])
                time.sleep(0.1)
        raise RuntimeError("the CopilotKit runtime didn't answer /info in 15 s")

    def stop(self):
        self.p.terminate()
        out, _ = self.p.communicate(timeout=10)
        self.out = out
        self.log = []
        for l in out.splitlines():
            try:
                v = json.loads(l)
            except ValueError:
                continue
            if isinstance(v, dict) and "route" in v:
                self.log.append(v)
        return self.log


def qwen_bonus():
    """agentchat (GTK) -> the runtime's /agent/qwen/run -> CopilotKit's BuiltInAgent -> the local Qwen: what was drawn."""
    try:
        models = json.loads(urllib.request.urlopen(QWEN_URL + "/models", timeout=5).read())
        model = (models.get("data") or [{}])[0].get("id")
    except Exception as e:
        return {"skipped": f"{QWEN_URL} didn't answer /models: {e}"}
    gui.build("agentchat", "linux")
    shot = HERE / "c5-qwen-gtk.png"
    if shot.exists():
        shot.unlink()
    with __import__("agui_agent").Server(scenario="chat") as srv:  # (agent "bench" must exist; unused here)
        rt = Runtime(srv.url, {"QWEN_URL": QWEN_URL, "QWEN_MODEL": model})
        run_url = rt.url + "/agent/qwen/run"
        try:
            steps = f"type:Agent URL={run_url};type:Message={QWEN_ASK};tap:Send;watch:Lisbon day|Lisbon day=240000;pause:1500;words:chat-transcript;shot:{shot}"
            os.environ["AGUI_URL"] = run_url
            try:
                out = subprocess.run([str(gui.BUILD / "agentchat" / "linux" / "agentchat")], cwd=ROOT, capture_output=True, text=True, timeout=400,
                                     env=dict(os.environ, MOJOUI_TEST=steps, AGENTCHAT_ORDERS="0"))
                out = out.stdout + out.stderr
            finally:
                os.environ.pop("AGUI_URL", None)
        finally:
            log = rt.stop()
    watch = re.search(r"WATCH: first=([\d.-]+) last=([\d.-]+)", out)
    words = [m.group(2) for m in gui.WORDS.finditer(out) if m.group(1) == "chat-transcript"]
    res = {"model": model, "url": QWEN_URL, "asked": QWEN_ASK, "runtime_requests": log,
           "card_drawn_ms": float(watch.group(1)) if watch and float(watch.group(1)) >= 0 else None,
           "transcript": (words[-1] if words else "")[-600:],
           "runtime_output": "\n".join(l for l in rt.out.splitlines() if '"route"' not in l)[-1500:]}
    if shot.exists():
        res["shot_qwen"] = shot.name
    return res


def safe_bonus():
    if "--no-qwen" in sys.argv:
        return {"skipped": "--no-qwen"}
    try:
        return qwen_bonus()
    except Exception as e:  # (a bonus never fails the milestone; what went wrong is kept)
        return {"failed": str(e)[-800:]}


def main():
    gate = subprocess.run(["scripts/gpu-free"], cwd=ROOT, capture_output=True, text=True)
    if gate.returncode != 0:
        sys.exit(f"scripts/gpu-free says not now (exit {gate.returncode}): {(gate.stdout + gate.stderr).strip()}")
    if not (APP / "node_modules").exists():
        subprocess.run(["npm", "ci", "--no-audit", "--no-fund"], cwd=APP, check=True)
    import agui_agent
    source_hash = check_module().source_hash()
    gui.build("agenta2ui", "linux")
    data = gui.fresh_data("c5-data")
    shot, after = HERE / "c5-gtk.png", HERE / "c5-gtk-after.png"
    for p in (shot, after):
        if p.exists():
            p.unlink()
    with agui_agent.Server(scenario="a2ui", record=True) as srv:
        rt = Runtime(srv.url)
        run_url = rt.url + "/agent/bench/run"
        try:
            os.environ["AGUI_URL"] = run_url
            os.environ["OMX_DATA"] = str(data)
            steps = (f"type:Agent URL={run_url};type:Message=Show my balance;tap:Send;pause:3000;say:{gui.BALANCE};tags:a2ui:;shot:{shot};"
                     f"type:Message=Refresh;tap:Send;pause:3000;say:{gui.BALANCE};shot:{after};tap:Pay Bill;pause:3000;"
                     f"words:chat-transcript")
            try:
                out = gui.gtk("agenta2ui", steps)
            finally:
                os.environ.pop("AGUI_URL", None)
                os.environ.pop("OMX_DATA", None)
        finally:
            log = rt.stop()
        inputs = list(srv.inputs)
    said = [m.group(2).strip() for m in gui.SAYS.finditer(out) if m.group(1) == gui.BALANCE]
    words = [m.group(2) for m in gui.WORDS.finditer(out) if m.group(1) == "chat-transcript"]
    boxes = gui.rects(out, "a2ui:")
    runs = [l for l in log if l.get("route") == "run"]
    actions = [((((i.get("forwardedProps") or {}).get("copilotkit") or {}).get("ui") or {}).get("metadata") or {}).get("extensions", {}).get("copilotkit_action")
               for i in inputs]
    click = actions[-1] if inputs else None
    reply = words[-1] if words else ""
    rendered = bool(said) and bool(boxes) and shot.exists() and bool(runs) and runs[0]["status"] == 200 and runs[0]["events"] > 0
    click_accepted = (len(runs) >= 3 and runs[2]["status"] == 200 and runs[2]["events"] > 0 and bool(click)
                      and (click.get("action") or {}).get("name") is not None and "Got your action" in reply)
    if shot.exists():
        gui.outline(shot, {k: v for k, v in boxes.items() if k.count(":") == 1}, HERE / "c5-gtk-rects.png")
    res = {
        "copilotkit_runtime": runtime_version(),
        "agent": "scripts/agui_agent.py scenario a2ui behind CopilotKit 2.0's runtime (CopilotKitRuntime, an @ag-ui/client HttpAgent, "
                 "createCopilotKitRuntimeHandler multi-route; bench/copilotkit2/server.mjs)",
        "client": "examples/agenta2ui on GTK (headless Xvfb), AgentChat's URL = the runtime's POST /api/copilotkit/agent/bench/run",
        "rendered": rendered,
        "click_accepted": click_accepted,
        "bound_before": said[0] if said else None,
        "bound_after": said[1] if len(said) > 1 else None,
        "runtime_requests": log,
        "agent_runs": len(inputs),
        "click_event": click,
        "reply_drawn": reply,
        "rects": boxes,
        "shot": shot.name,
        "shot_after_update": after.name,
        "shot_rects": "c5-gtk-rects.png",
        "bonus_qwen": safe_bonus(),
        "source_hash": source_hash,
        "rerun": RERUN,
    }
    (HERE / "c5-runtime.json").write_text(json.dumps(res, indent=1) + "\n")
    print(f"runtime {res['copilotkit_runtime']}: runs {[(r['status'], r['events']) for r in runs]}; balance {said}; click {json.dumps(click)}")
    print(f"reply drawn: {reply[-160:]!r}")
    print(f"rendered={rendered} click_accepted={click_accepted} -> docs/goals/106/c5-runtime.json")
    if not (rendered and click_accepted):
        print(out[-2000:])
        sys.exit(1)


if __name__ == "__main__":
    main()
