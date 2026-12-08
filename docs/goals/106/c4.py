"""Goal 106 C4: a real model (Qwen3.8-27B on omx-local's llama-server) drives a 1,000-component catalog. Writes
docs/goals/106/c4-model.json, which docs/goals/106-check.py (c4) reads.

    pixi run python docs/goals/106/c4.py [--note "what changed since the last run"]

1. The catalog: genui's 43 built-ins + 957 app components (docs/goals/106/c4-catalog.json, regenerated here by c4_catalog.py
   with seed 106 and required to be byte-identical to the committed file), each registered with Catalog.compose().
2. The tasks: docs/goals/106/c4-tasks.json, 20 fixed requests written before any run (their sha256 is recorded).
3. Each task runs through omxcode's own agent path: docs/goals/106/c4_agent.mojo builds one LlmAgent per task (mojoui.llmagent,
   unchanged) whose mojoui.llm engine is the chat API shim (bridge/llm_http_shim.cpp -> build/llm/libmojoui_llm_http.so),
   so the model gets exactly the tools LlmAgent sends (render_ui as names only past 48 KB, describe_components answered in the
   run) at temperature 0 with seed 106. Every request is gated by scripts/gpu-free (the owner's override, D-10659); a "no"
   waits a minute and asks again.
4. The same 20 tasks against the small catalog (baseline_48: the built-ins and the 20 intended components, every prop inline).
A re-run keeps the previous run's numbers under "history". The llama-server is another project's resident service: this
only sends it requests.
"""
import datetime
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
HERE = ROOT / "docs" / "goals" / "106"
OUT = HERE / "c4-model.json"
CATALOG = HERE / "c4-catalog.json"
TASKS = HERE / "c4-tasks.json"
EXE = ROOT / "build" / "g106" / "c4_agent"
SHIM = ROOT / "build" / "llm" / "libmojoui_llm_http.so"
URL = os.environ.get("C4_URL", "http://127.0.0.1:8181")
SEED = 106
BUILD = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
GATE_ENV = dict(os.environ, OMX_GPU_OWNER_OK="owner 12-08: gpu is relatively free")
RERUN = "pixi run python docs/goals/106/c4.py"


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def gate():
    """Waits until scripts/gpu-free says yes (it never waits itself)."""
    for tries in range(240):
        r = subprocess.run(["scripts/gpu-free"], cwd=ROOT, env=GATE_ENV, capture_output=True, text=True)
        if r.returncode == 0:
            return
        if r.returncode != 75:
            sys.exit("gpu-free failed: " + r.stdout + r.stderr)
        if tries % 5 == 0:
            print("  gpu-free: no (%s); asking again in a minute" % (r.stdout + r.stderr).strip()[-120:], flush=True)
        time.sleep(60)
    sys.exit("gpu-free said no for four hours")


def build():
    before = sha(CATALOG)
    subprocess.run(["pixi", "run", "python", str(HERE / "c4_catalog.py")], cwd=ROOT, check=True)
    if sha(CATALOG) != before:
        sys.exit("c4_catalog.py no longer writes the committed c4-catalog.json")
    gate()
    subprocess.run(BUILD + ["scripts/build_llm_http_shim.sh"], cwd=ROOT, check=True)
    gate()
    r = subprocess.run(BUILD + ["scripts/mxbuild.sh", str(HERE / "c4_agent.mojo"), "-o", str(EXE)], cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0 or not EXE.exists():
        sys.exit("c4_agent doesn't build: " + (r.stdout + r.stderr)[-2000:])


def lines(out, tag):
    return [json.loads(l[len(tag) + 1:]) for l in out.splitlines() if l.startswith(tag + " ")]


def run_mode(mode, ids):
    env = dict(os.environ, MOJOUI_LLM_LIB=str(SHIM), MOJOUI_LLM_SEED=str(SEED))
    info, tasks = None, []
    for tid in ids:
        gate()
        r = subprocess.run(["taskset", "-c", "0-5", str(EXE), str(CATALOG), str(TASKS), mode, URL, tid], cwd=ROOT, env=env,
                           capture_output=True, text=True, timeout=3600)
        got = lines(r.stdout, "C4TASK")
        if r.returncode != 0 or len(got) != 1:
            sys.exit("c4_agent %s %s failed (exit %d): %s" % (mode, tid, r.returncode, (r.stdout + r.stderr)[-1500:]))
        info = info or lines(r.stdout, "C4INFO")[0]
        t = got[0]
        tasks.append(t)
        print("  %s %s: %s, %s, used %s (%d turns, %.0f s)" % (mode, tid, "valid" if t["valid"] else "NOT valid",
              "right" if t["right"] else "wrong", t["used"], t["turns"], t["ms"] / 1000), flush=True)
    return info, tasks


def server():
    try:
        with urllib.request.urlopen(URL + "/props", timeout=10) as r:
            p = json.load(r)
        return {"model_path": p.get("model_path"), "build": p.get("build_info"), "slots": p.get("total_slots"),
                "n_ctx_per_slot": p.get("default_generation_settings", {}).get("n_ctx")}
    except Exception as e:  # (the record says so; the run itself would have failed without a server)
        return {"error": str(e)}


def summary(d):
    keep = ("written", "source_hash", "valid", "right", "note")
    s = {k: d.get(k) for k in keep}
    s["tasks"] = [{k: t.get(k) for k in ("id", "used", "valid", "right", "turns", "describe_calls")} for t in d.get("tasks", [])]
    b = d.get("baseline_48", {})
    s["baseline_48"] = {"valid": b.get("valid"), "right": b.get("right")}
    return s


def main(argv):
    note = argv[argv.index("--note") + 1] if "--note" in argv else "first run"
    build()
    ids = [t["id"] for t in json.loads(TASKS.read_text())["tasks"]]
    src = subprocess.run(["pixi", "run", "python", "docs/goals/106-check.py", "--hash"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()
    started = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    srv = server()
    print("C4: 1,000 components, 20 tasks, %s (source hash %s)" % (srv.get("model_path"), src), flush=True)
    info, tasks = run_mode("big", ids)
    binfo, btasks = run_mode("baseline", ids)
    end = subprocess.run(["pixi", "run", "python", "docs/goals/106-check.py", "--hash"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    if end != src:  # (kept, stamped with the hash it started on: the checker calls it stale, and the numbers aren't lost)
        print("the source changed during the run (%s -> %s): saved as stale; run it again" % (src, end), flush=True)
    history = []
    if OUT.exists():
        old = json.loads(OUT.read_text())
        history = old.get("history", []) + [summary(old)]
    count = lambda ts, k: sum(1 for t in ts if t[k] is True)
    doc = {
        "model": "Qwen3.8-27B (Q4_K_M GGUF on omx-local's llama-server)",
        "server": dict(srv, url=URL),
        "source_hash": src,
        "source_hash_at_end": end,
        "rerun": RERUN,
        "written": started,
        "note": note,
        "how": ("one LlmAgent per task (mojoui.llmagent, unchanged) on mojoui.llm.Llm with the chat API shim "
                "(bridge/llm_http_shim.cpp: the engine ABI over /v1/chat/completions); RunAgentInput offers render_ui with "
                "genui.ui_schema(kit); agent.respond() runs the turn; describe_components answered in the run from the catalog; "
                "render_ui validated by genui.validate, a refusal's reason sent back to the model. temperature 0, seed 106, "
                "thinking off. Harness docs/goals/106/c4_agent.mojo."),
        "seed": SEED,
        "temperature": 0,
        "catalog": {"file": "docs/goals/106/c4-catalog.json", "sha256": sha(CATALOG), "generator": "docs/goals/106/c4_catalog.py (seed 106)",
                    **{k: info[k] for k in ("components", "own", "names_only", "tools_bytes", "render_ui_schema_bytes")}},
        "tasks_file": {"file": "docs/goals/106/c4-tasks.json", "sha256": sha(TASKS),
                       "written_before_any_run": json.loads(TASKS.read_text()).get("written_before_any_run")},
        "system": info["system"], "max_steps": info["max_steps"], "max_tokens": info["max_tokens"],
        "tools_sent": info["tools"],
        "valid": count(tasks, "valid"),
        "right": count(tasks, "right"),
        "tasks": tasks,
        "baseline_48": {
            "what": ("the same 20 tasks on the small catalog: genui's 43 built-ins (a Catalog always holds them) + the 17 intended "
                     "app components = %d components, %d KB of schema: under genui.INLINE_SCHEMA_BYTES, so every prop goes inline "
                     "and no describe_components. Not 48 components: the built-ins can't be left out (20 intended + 40 others)."
                     % (binfo["components"], binfo["render_ui_schema_bytes"] // 1024)),
            **{k: binfo[k] for k in ("components", "own", "names_only", "tools_bytes", "render_ui_schema_bytes")},
            "tools_sent": binfo["tools"],
            "valid": count(btasks, "valid"),
            "right": count(btasks, "right"),
            "tasks": btasks,
        },
        "history": history,
    }
    OUT.write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")
    print("C4: 1,000 components %d/20 valid, %d/20 right; baseline (%d components) %d/20 valid, %d/20 right -> %s"
          % (doc["valid"], doc["right"], binfo["components"], doc["baseline_48"]["valid"], doc["baseline_48"]["right"], OUT.relative_to(ROOT)))


if __name__ == "__main__":
    main(sys.argv[1:])
