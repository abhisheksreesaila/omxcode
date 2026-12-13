"""Claude drives the Linux omxplorer through its own tools (no screen scraping) while the window is filmed.

The app runs on the private headless display (scripts/headless.py) with its agent link (MOJOUI_AGENT_SOCKET) and fresh
settings, documents and data folders, so nothing from an earlier run is on screen. Claude Code runs headless (`claude -p`)
with ONE MCP server: mojoui/hosts/agent.py --attach <that socket>, no built-in tools, no project or user instructions, no
memory and no skills, from an empty folder. Each stream-json event is stamped with seconds into the recording.

  pixi run python scripts/agentdemo.py <droid data dir> <out dir> --mode guided|unguided [--model sonnet] [--minutes 15]

guided: Claude is given a six-step plan. unguided: only the question and where the files are.

Writes <out>/agent.mp4 (the window), <out>/events.jsonl (Claude's text and tool calls, stamped), <out>/stream.jsonl (the
raw stream), <out>/prompt.txt (exactly what Claude was asked), <out>/init.json (what Claude had: its tools and servers),
<out>/run.json, <out>/tools.json (the tools on screen over the run), <out>/final.png and <out>/replay.html.
"""

import argparse
import datetime
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import covers  # noqa: E402

GUIDED = """You are looking at omxplorer, a data app, through its tools. Every button and control in the app is one of your tools;
call `screen` to see what is on it. Nobody else is using it.

DROID is a dataset of robot runs from 13 labs, all with the same Franka arm:
- {data}/fleet.csv: one row per run (episode, lab, task, outcome = success or failure, clip = its video file, n = 1, ...)
- {data}/telemetry.parquet: the arm's sensors, 15 rows a second per run (episode, t, gripper_event = close/open, pos_z = hand height in metres, speed, ...)
- {data}/clips/: clips for runs with a nonempty clip field

Question: why do robot runs fail?

Do it the way an analyst would, in the app, so a viewer can watch:
1. Add fleet.csv as a table (Insert > Table).
2. Add telemetry.parquet as a second table, and link them: fleet.episode = telemetry.episode, fleet.clip = episode.file
   (the video card is called `episode`), and telemetry.t ~ episode.t +0 (the same clock).
3. Pick failed run F00118 in the fleet table so its video and telemetry open. Seek the video to the moment it lets go of the
   object (the gripper opens) and read how high the hand is.
4. Test a hunch over all runs with one query (ask in words, then SQL with JOIN LINKED): do runs that let go above 0.6 m fail more?
5. Compare the observed rates without drawing conclusions about causation. Make a pivot of the fleet table: count of runs by lab and outcome. Tap a cell of the fleet table first,
   so that Pivot table reads that card (its title says which table it reads; the pivot's inspector has pivot-source,
   pivot-value, pivot-rows and pivot-columns: sum n, rows lab, columns outcome). Read every lab's failure rate.
6. TRI is a big lab that looks very good. Check its failures over time with a query on the fleet: the date of its last
   failure, then how many TRI runs and failures there are up to that date and after it.
Then answer the question in two or three sentences, with the numbers you read. Say only what the app showed you: if failures
stop being recorded, say that, not why.
Keep going without asking me anything."""

UNGUIDED = """Why do robot runs fail?

{data}/fleet.csv
{data}/telemetry.parquet
{data}/clips/"""

PROMPTS = {"guided": GUIDED, "unguided": UNGUIDED}


def fresh_state(out):
    """The app's settings, documents and data folders for this run only (the usual light look, nothing recent)."""
    state = out / "state"
    for d in ("config", "documents", "data"):
        (state / d).mkdir(parents=True, exist_ok=True)
    (state / "config" / "settings.txt").write_text("skin=liquid\ntimings=yes\nappearance=light\ncanvas=free\n")
    for k in [k for k in os.environ if k.startswith("OMX_")]:  # (a starter story or another run's folders)
        del os.environ[k]
    return {"OMX_CONFIG": str(state / "config"), "OMX_DOCUMENTS": str(state / "documents"), "XDG_DATA_HOME": str(state / "data")}


def claude_env():
    """Claude's environment: this session's Claude variables dropped (all but where it signs in), instructions and memory off."""
    env = {k: v for k, v in os.environ.items() if not (k.startswith("CLAUDE") and k != "CLAUDE_CONFIG_DIR") and not k.startswith("OMX_")}
    env.update(CLAUDE_CODE_DISABLE_CLAUDE_MDS="1", CLAUDE_CODE_DISABLE_AUTO_MEMORY="1")
    return env


def claude_cmd(prompt, model, cfg):
    return ["claude", "-p", prompt, "--model", model, "--mcp-config", str(cfg), "--strict-mcp-config", "--tools", "",
            "--allowedTools", "mcp__omxplorer", "--setting-sources", "", "--disable-slash-commands",
            "--output-format", "stream-json", "--verbose"]


def isolated(init):
    """What's wrong with Claude's setup as its init event tells it ("" nothing)."""
    servers = [s.get("name") for s in init.get("mcp_servers", [])]
    other = [t for t in init.get("tools", []) if not t.startswith("mcp__omxplorer__")]
    if servers != ["omxplorer"]:
        return f"MCP servers {servers}"
    if other:
        return f"other tools {other}"
    for k in ("skills", "slash_commands", "memory_paths"):
        if init.get(k):
            return f"{k}: {init[k]}"
    mine = [p for p in init.get("plugins", []) if not str(p.get("source", "")).endswith("@builtin")]  # (Claude Code's own are fine)
    return f"plugins: {mine}" if mine else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    ap.add_argument("out")
    ap.add_argument("--mode", choices=sorted(PROMPTS), required=True)
    ap.add_argument("--model", default="sonnet")
    ap.add_argument("--minutes", type=float, default=15)
    a = ap.parse_args()
    data, out = Path(a.data).resolve(), Path(a.out).resolve()
    if (out / "events.jsonl").exists():
        raise SystemExit(f"{out} holds a run already: give a fresh folder")
    out.mkdir(parents=True, exist_ok=True)
    state = fresh_state(out)
    app = covers.copy_app("omxplorer", out)
    prompt = PROMPTS[a.mode].format(data=data)
    (out / "prompt.txt").write_text(prompt + "\n")
    r = covers.Rec(app, state, out / "agent", size=(1920, 1080))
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

    work = Path(tempfile.mkdtemp(prefix="run-"))  # (an empty folder, outside every project)
    cfg = work / "mcp.json"
    cfg.write_text(json.dumps({"mcpServers": {"omxplorer": {
        "command": "pixi", "args": ["run", "--manifest-path", str(ROOT / "pixi.toml"), "python", str(ROOT / "mojoui/hosts/agent.py"),
                                    "--attach", str(r.sock)]}}}))
    meta = {"mode": a.mode, "asked_model": a.model, "data": str(data), "started": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            "commit": subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
            "stopped_at_limit": False}
    events = open(out / "events.jsonl", "w")
    raw = open(out / "stream.jsonl", "w")
    try:
        r.record()
        threading.Thread(target=watch_tools, daemon=True).start()
        proc = subprocess.Popen(claude_cmd(prompt, a.model, cfg), cwd=work, env=claude_env(), stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=open(out / "claude.err", "w"), text=True)
        deadline = time.time() + a.minutes * 60

        def limit():
            if proc.poll() is None:
                meta["stopped_at_limit"] = True
                proc.kill()
                print("time's up", flush=True)

        timer = threading.Timer(a.minutes * 60, limit)
        timer.start()
        for line in proc.stdout:
            t = round(time.time() - r.t0, 2)
            raw.write(line)
            raw.flush()
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if ev.get("type") == "system" and ev.get("subtype") == "init":
                (out / "init.json").write_text(json.dumps(ev, indent=1))
                wrong = isolated(ev)
                if wrong:
                    proc.kill()
                    raise SystemExit("Claude's setup isn't isolated: " + wrong)
            for kind, body, ident in summarise(ev):
                print(f"{t:7.1f}s {kind}: {body[:160]}", flush=True)
                events.write(json.dumps({"t": t, "kind": kind, "body": body, "id": ident}) + "\n")
                events.flush()
        timer.cancel()
        proc.wait(timeout=30)
        time.sleep(3)
        from PIL import Image
        Image.fromarray(r.frame()).save(out / "final.png")
    finally:
        stop.set()
        events.close()
        raw.close()
        r.close()
    (out / "tools.json").write_text(json.dumps(tools_seen, indent=1))
    (out / "run.json").write_text(json.dumps(meta, indent=1))
    if r.raw.exists():
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(r.raw), "-an", "-c:v", "libx264", "-preset", "medium",
                        "-crf", "23", "-movflags", "+faststart", str(out / "agent.mp4")], check=True)
        r.raw.unlink()
    import agentreplay
    agentreplay.build(out)


def summarise(ev):
    """stream-json event → (kind, text, tool-call id) triples: the model's words, its tool calls (name + args), short tool
    results, and how it ended (with its final answer)."""
    if ev.get("type") == "assistant":
        for c in ev["message"].get("content", []):
            if c.get("type") == "text" and c["text"].strip():
                yield "say", c["text"].strip(), ""
            elif c.get("type") == "tool_use":
                yield "call", json.dumps({"tool": c["name"].removeprefix("mcp__omxplorer__"), "args": c.get("input", {})}), c.get("id", "")
    elif ev.get("type") == "user":
        for c in ev["message"].get("content", []):
            if isinstance(c, dict) and c.get("type") == "tool_result":
                body = c.get("content")
                if isinstance(body, list):
                    body = " ".join(x.get("text", "") for x in body if isinstance(x, dict))
                yield "result", ("ERROR " if c.get("is_error") else "") + str(body)[:400], c.get("tool_use_id", "")
    elif ev.get("type") == "result":
        yield "done", json.dumps({k: ev.get(k) for k in ("subtype", "duration_ms", "num_turns", "total_cost_usd", "result")}), ""
    elif ev.get("type") == "system" and ev.get("subtype") == "init":
        yield "init", json.dumps({"model": ev.get("model"), "tools": len(ev.get("tools", [])), "claude_code": ev.get("claude_code_version")}), ""


if __name__ == "__main__":
    main()
