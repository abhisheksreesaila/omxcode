"""Claude drives the Linux omxplorer through its own tools (no screen scraping) while the window is filmed.

The app runs on the private headless display (scripts/headless.py) with its agent link (MOJOUI_AGENT_SOCKET). Claude Code runs
headless (`claude -p`) with ONE MCP server: mojoui/hosts/agent.py --attach <that socket>, and no built-in tools, so everything it
does goes through the app's tools. Each stream-json event is stamped with seconds into the recording.

  pixi run python scripts/agentdemo.py <droid data dir> <out dir> [--model sonnet] [--minutes 12]

Writes <out>/agent.mp4 (the window), <out>/events.jsonl (Claude's text and tool calls, stamped), <out>/tools.json (the tools on
screen over the run) and <out>/replay.html (the window next to the tool list, lighting up as Claude calls them).
"""

import argparse
import json
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import covers  # noqa: E402

GOAL = """You are looking at omxplorer, a data app, through its tools. Every button and control in the app is one of your tools;
call `screen` to see what is on it. Nobody else is using it.

DROID is a dataset of 63,344 real robot runs from 13 labs, all with the same Franka arm:
- {data}/fleet.csv: one row per run (episode, lab, task, outcome = success or failure, clip = its video file, ...)
- {data}/telemetry.parquet: the arm's sensors, 15 rows a second per run (episode, t, gripper_event = close/open, pos_z = hand height in metres, speed, ...)
- {data}/clips/: one video per run

Question: why do runs fail?

Do it the way an analyst would, in the app, so a viewer can watch:
1. Open fleet.csv as a table.
2. Add telemetry.parquet as a second table, and link them: fleet.episode = telemetry.episode, fleet.clip = episode.file
   (the video card is called `episode`), and telemetry.t ~ episode.t +0 (the same clock).
3. Pick failed run F00118 in the fleet sheet so its video and telemetry open. Seek the video to the moment it lets go of the
   object (the gripper opens) and read how high the hand is.
4. Test a hunch over all runs with one query (ask in words, then SQL with JOIN LINKED): do runs that let go above 0.6 m fail more?
5. If height isn't it, make a pivot of the fleet: count of runs by lab and outcome (the pivot's inspector has pivot-value,
   pivot-rows and pivot-columns). Read every lab's failure rate.
6. TRI is a big lab that looks very good. Check its failures over time with a query on the fleet: the date of its last
   failure, then how many TRI runs and failures there are up to that date and after it.
Then answer the question in two or three sentences, with the numbers you read. Say only what the app showed you: if failures
stop being recorded, say that, not why.
Keep going without asking me anything."""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("out")
    ap.add_argument("--model", default="sonnet")
    ap.add_argument("--minutes", type=float, default=12)
    a = ap.parse_args()
    data, out = Path(a.data).resolve(), Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    app = covers.copy_app("omxplorer", out)
    r = covers.Rec(app, {}, out / "agent", size=(1920, 1080))
    tools_seen = {}  # name → first second it was on screen
    stop = threading.Event()

    def watch_tools():
        while not stop.is_set():
            try:
                for name in r.tools():
                    tools_seen.setdefault(name, round(time.time() - r.t0, 2) if r.t0 else 0.0)
            except Exception:
                pass
            stop.wait(1.0)

    cfg = out / "mcp.json"
    cfg.write_text(json.dumps({"mcpServers": {"omxplorer": {
        "command": "pixi", "args": ["run", "--manifest-path", str(ROOT / "pixi.toml"), "python", str(ROOT / "mojoui/hosts/agent.py"),
                                    "--attach", str(r.sock)]}}}))
    cmd = ["claude", "-p", GOAL.format(data=data), "--model", a.model, "--mcp-config", str(cfg), "--strict-mcp-config",
           "--tools", "", "--allowedTools", "mcp__omxplorer", "--setting-sources", "", "--output-format", "stream-json", "--verbose"]
    events = open(out / "events.jsonl", "w")
    try:
        r.record()
        threading.Thread(target=watch_tools, daemon=True).start()
        proc = subprocess.Popen(cmd, cwd=out, stdout=subprocess.PIPE, stderr=open(out / "claude.err", "w"), text=True)
        deadline = time.time() + a.minutes * 60
        for line in proc.stdout:
            t = round(time.time() - r.t0, 2)
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            for kind, body in summarise(ev):
                print(f"{t:7.1f}s {kind}: {body[:160]}", flush=True)
                events.write(json.dumps({"t": t, "kind": kind, "body": body}) + "\n")
                events.flush()
            if time.time() > deadline:
                proc.kill()
                print("time's up", flush=True)
                break
        proc.wait(timeout=30)
        time.sleep(3)
    finally:
        stop.set()
        events.close()
        r.close()
    (out / "tools.json").write_text(json.dumps(tools_seen, indent=1))
    if r.raw.exists():
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(r.raw), "-an", "-c:v", "libx264", "-preset", "medium",
                        "-crf", "23", "-movflags", "+faststart", str(out / "agent.mp4")], check=True)
        r.raw.unlink()
    import agentreplay
    agentreplay.build(out)


def summarise(ev):
    """stream-json event → (kind, text) pairs: the model's words, its tool calls (name + args), and short tool results."""
    if ev.get("type") == "assistant":
        for c in ev["message"].get("content", []):
            if c.get("type") == "text" and c["text"].strip():
                yield "say", c["text"].strip()
            elif c.get("type") == "tool_use":
                yield "call", json.dumps({"tool": c["name"].removeprefix("mcp__omxplorer__"), "args": c.get("input", {})})
    elif ev.get("type") == "user":
        for c in ev["message"].get("content", []):
            if isinstance(c, dict) and c.get("type") == "tool_result":
                body = c.get("content")
                if isinstance(body, list):
                    body = " ".join(x.get("text", "") for x in body if isinstance(x, dict))
                yield "result", ("ERROR " if c.get("is_error") else "") + str(body)[:400]
    elif ev.get("type") == "result":
        yield "done", json.dumps({k: ev.get(k) for k in ("subtype", "duration_ms", "num_turns", "total_cost_usd")})
    elif ev.get("type") == "system" and ev.get("subtype") == "init":
        yield "init", json.dumps({"model": ev.get("model"), "tools": len(ev.get("tools", []))})


if __name__ == "__main__":
    main()
