"""Goal 108: omxconsole, ready to lose "alpha" (docs/goals/108-GOAL.md). Prints PASS, FAIL or BLOCKED per milestone.
  scripts/check 108          every milestone;   scripts/check 108 M3 M4   only those
Builds are the caller's (scripts/build.sh console linux; build/test_compat), so nothing here takes the machine's build
lock. Everything runs on a throwaway MXC_HOME under build/g108 and free ports; never :11435, never ~/.mxc."""
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
spec = importlib.util.spec_from_file_location("g64check", ROOT / "docs/goals/64-check.py")
g64 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g64)
body, new_key, wrapper, BLOCKED = g64.body, g64.new_key, g64.wrapper, g64.BLOCKED
BIN = ROOT / "build/console/linux"
G = ROOT / "build/g108"
MAX = os.environ.get("MXC_MAX", "/mnt/data/tools/max-26.8/.pixi/envs/default/bin/max")
NOGPU = {"CUDA_VISIBLE_DEVICES": ""}
LLMS = ROOT / "docs/omxconsole-llms.txt"


class Daemon(g64.Daemon):
    def start(self):
        self.home.mkdir(parents=True, exist_ok=True)
        self.log_path = G / (self.home.name + ".log")
        self.log = open(self.log_path, "w")
        self.p = subprocess.Popen([str(BIN / "consoled")], cwd=ROOT, env=self.env(), stdout=self.log, stderr=subprocess.STDOUT)
        return g64.wait_port(self.port, 30)


def fresh(name):
    home = G / name
    if home.exists():
        shutil.rmtree(home)  # (made by this script, under build/g108)
    return home


def seed(home, *names):
    """Models in the store without a download: the fake max serves any name."""
    with Daemon(home, NOGPU | {"MXC_MAX": wrapper(G / "bin/max-seed", g64.FIX / "fake_max.py")}):
        pass
    db = sqlite3.connect(home / "mst.db")
    for n in names:
        db.execute("INSERT INTO models (name, repo_id, revision, source, architecture, created_at) VALUES (?, ?, 'main', 'hf', 'LlamaForCausalLM', ?)",
                   (n, "acme/" + n, time.time()))
    db.commit()
    db.close()


def omxc(d, *args, timeout=900):
    r = subprocess.run([str(BIN / "omxc"), *args], env=dict(os.environ, MXC_PORT=str(d.port), MXC_ADMIN_KEY=d.admin),
                       capture_output=True, text=True, timeout=timeout)
    try:
        return r.returncode, json.loads(r.stdout)
    except ValueError:
        return r.returncode, r.stdout + r.stderr


def m1():
    if not Path(MAX).exists():
        return BLOCKED, f"no MAX at {MAX}"
    env = dict(os.environ, **NOGPU)
    procs = [subprocess.Popen([MAX, *a], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
             for a in (["--version"], ["serve", "--help"], ["list", "--json"])]
    version, usage, listed = [p.communicate(timeout=300)[0] for p in procs]
    src = (ROOT / "examples/consoled/supervisor.mojo").read_text()
    argv = src[src.index("The `max serve` argv"):src.index("def child_env")]
    flags = sorted(set(re.findall(r'"(--[a-z-]+)"', argv)))
    accepted = set(re.findall(r"--[a-z][a-z-]+", usage))
    for f in list(accepted):  # (a click pair is printed "--a / --no-a")
        accepted.add(f)
    missing = [f for f in flags if f not in accepted]
    designs = json.loads(listed[listed.index("{"):])["architectures"]
    want = [a for a in ("Qwen3ForCausalLM", "Gemma3ForConditionalGeneration", "LlamaForCausalLM") if not any(k.startswith(a) for k in designs)]
    ok = "26.8" in version and len(flags) >= 5 and not missing and not want
    return ok, f"{version.strip()}; {len(flags)} flags, not accepted: {missing or 'none'}; {len(designs)} designs, missing: {want or 'none'}"


def serve_real(d, ref, words):
    code, got = omxc(d, "pull", ref, "--wait", timeout=1800)
    if code != 0:
        return False, f"pull {ref}: {str(got)[:300]}"
    name = got["model"]
    t0 = time.time()
    code, got = omxc(d, "serve", name)
    if code != 0:
        return False, f"serve {name}: {str(got)[:300]}"
    took = time.time() - t0
    code, got = omxc(d, "chat", name, "What is the capital of France? Answer in one short sentence.")
    text = json.dumps(got)
    log = (d.home / "logs" / f"{name}.log")
    code2, tail = omxc(d, "log", name)
    engine = "Mach" if "mach" in json.dumps(tail).lower() else "engine not named"
    return code == 0 and words in text, f"{name}: ready in {took:.0f} s, answers {'with' if words in text else 'WITHOUT'} {words} ({engine})"


def m2():
    """On the GPU. Run by hand it may take several minutes; blocked, not failed, while another project has the GPU."""
    if subprocess.run([str(ROOT / "scripts/gpu-free")], capture_output=True).returncode != 0:
        return BLOCKED, "another project is using the GPUs (scripts/gpu-free)"
    out = []
    with Daemon(G / "home-gpu", {"MXC_MAX": MAX}) as d:
        for ref in ("Qwen/Qwen2.5-0.5B-Instruct", "Qwen/Qwen3-0.6B"):
            ok, msg = serve_real(d, ref, "Paris")
            out.append((ok, msg))
            if ok:
                omxc(d, "stop", msg.split(":")[0])
        _, got = omxc(d, "search", "")  # (the ones we suggest, the Hub not asked: each must say whether it fits)
        fits = {r["id"]: r["fit"] for r in got["results"]} if isinstance(got, dict) else {}
        out.append((len(fits) == 6 and set(fits.values()) <= {"ok", "tight"}, f"suggested: {fits or got}"))
    return all(o for o, _ in out), "; ".join(m for _, m in out)


def m2c():
    """The same without a GPU: slow, but it proves the pull, load, call path on the real MAX."""
    with Daemon(G / "home-cpu", NOGPU | {"MXC_MAX": MAX}) as d:
        return serve_real(d, os.environ.get("G108_CPU_MODEL", "HuggingFaceTB/SmolLM2-135M-Instruct"), "Paris")


def m3():
    out, good = [], True
    cases = {"one": ({}, 200.0), "ten": ({"FAKE_MAX_CHUNK_TOKENS": "10"}, 200.0),
             "think": ({"FAKE_MAX_CHUNK_TOKENS": "10", "FAKE_MAX_REASONING": "5"}, 200.0),
             "allthink": ({"FAKE_MAX_REASONING": "999"}, 200.0)}
    for name, (knobs, true) in cases.items():
        per = int(knobs.get("FAKE_MAX_CHUNK_TOKENS", "1"))
        home = fresh("home-bench-" + name)
        seed(home, name)
        fake = wrapper(G / f"bin/max-{name}", g64.FIX / "fake_max.py",
                       {"FAKE_MAX_TOKENS_OUT": "128", "FAKE_MAX_USAGE": "1", "FAKE_MAX_CHUNK_DELAY": str(per / true)} | knobs)
        with Daemon(home, NOGPU | {"MXC_MAX": fake}) as d:
            code, got = omxc(d, "bench", name, "--runs", "2", "--wait", timeout=120)
        try:
            tps = got["latest"]["results"][0]["decode_tps"]
        except (KeyError, IndexError, TypeError):
            return False, f"{name}: exit {code} {str(got)[:300]}"
        off = abs(tps - true) / true
        good = good and code == 0 and off <= 0.05
        out.append(f"{name} {tps:.0f}/{true:.0f} tok/s")
    return good, ", ".join(out)


def m4():
    exe = ROOT / "build/test_compat"
    if not exe.exists():
        return False, "build/test_compat isn't built"
    r = subprocess.run([str(exe)], cwd=ROOT, capture_output=True, text=True, timeout=120)
    return r.returncode == 0, (r.stdout + r.stderr).strip()[-300:]


def m5():
    """The page and the program agree: each command is one omxc has, each route one the service serves; and the commands
    the page leads with work. The other half, an agent that had only this page, is docs/goals/108/agent-run.md."""
    text = LLMS.read_text()
    helps = subprocess.run([str(BIN / "omxc"), "help"], capture_output=True, text=True).stdout
    known = set(re.findall(r"omxc ([a-z][a-z-]*)", helps)) | {"help"}
    said = set(re.findall(r"`?omxc ([a-z][a-z-]*)", "\n".join(re.findall(r"```sh\n.*?```|`omxc [^`]*`", text, re.S))))
    bad = sorted(said - known)
    undocumented = sorted(known - said - {"call"})
    routes = set(re.findall(r"^- `(?:GET|POST) (/v1/[a-z/]+)`", text, re.M))
    daemon = (ROOT / "examples/consoled/daemon.mojo").read_text()
    bad += sorted(r for r in routes if f'"{r}"' not in daemon)
    home = fresh("home-omxc")
    seed(home, "tiny")
    fake = wrapper(G / "bin/max-plain", g64.FIX / "fake_max.py")
    caddy = {"MXC_EXPOSE_PORT": str(g64.free_port()), "XDG_DATA_HOME": str(home / "xdg")}  # (its own certificate authority)
    steps = []
    with Daemon(home, NOGPU | caddy | {"MXC_MAX": fake}) as d:
        def step(name, ok):
            steps.append((name, bool(ok)))
        c, j = omxc(d, "status"); step("status", c == 0)
        c, j = omxc(d, "models"); step("models", c == 0 and "tiny" in json.dumps(j))
        c, j = omxc(d, "serve", "tiny"); step("serve", c == 0)
        c, j = omxc(d, "keys", "create", "agent"); step("keys", c == 0)
        key = j["key"]
        s = g64.http("POST", d.url + "/v1/chat/completions", {"model": "tiny", "messages": [{"role": "user", "content": "hi"}]}, {"Authorization": "Bearer " + key})
        step("call", s[0] == 200 and b"hello from tiny" in s[1])
        s = g64.http("POST", d.url + "/v1/chat/completions", {"model": "tiny", "messages": []})
        step("no key: 401", s[0] == 401)
        import socket  # (two requests in one packet, the second one handed to a thread: each gets its own answer, in order)
        ask = json.dumps({"model": "tiny", "messages": [{"role": "user", "content": "hi"}]})
        with socket.create_connection(("127.0.0.1", d.port), 10) as two:
            two.sendall(("GET /health HTTP/1.1\r\nHost: localhost\r\n\r\n" + f"POST /v1/chat/completions HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {key}\r\n"
                         f"Content-Type: application/json\r\nContent-Length: {len(ask)}\r\n\r\n{ask}").encode())
            got = b""
            while chunk := two.recv(65536):
                got += chunk
        step("two requests at once", got.count(b"HTTP/1.1 200") == 2 and got.index(b"hello from tiny") > got.rindex(b"HTTP/1.1 200"))
        c, j = omxc(d, "share", "--help"); c2, j2 = omxc(d, "share", "10.0.0.1"); c3, j3 = omxc(d, "share", "--host")
        step("a question or a slip opens nothing", (c, c2, c3) == (0, 2, 2) and omxc(d, "network")[1]["exposed"] is False)
        c, j = omxc(d, "bench", "nope"); step("bench unknown: 1", c == 1)
        c, j = omxc(d, "bench", "--runs"); step("bench usage: 2", c == 2)
        if shutil.which("caddy"):
            c, j = omxc(d, "share", "--host", "localhost"); step("share", c == 0 and j.get("lan_endpoint", "").startswith("https://localhost"))
            c, n = omxc(d, "network"); step("network", c == 0 and Path(n["ca_path"]).exists())
            url = j["lan_endpoint"] + "/models"
            for _ in range(20):  # (a new Caddy makes its certificate first: a second or two; curl says 000 until then)
                if subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "--cacert", n["ca_path"], url], capture_output=True, text=True).stdout != "000":
                    break
                time.sleep(0.5)
            r = subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "--cacert", n["ca_path"], "-H", "Authorization: Bearer " + key, url], capture_output=True, text=True)
            step("https with a key", r.stdout == "200")
            r = subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "--cacert", n["ca_path"], url], capture_output=True, text=True)
            step("https without: 401", r.stdout == "401")
            r = subprocess.run([sys.executable, "tests/h2c_tunnel.py", "localhost", caddy["MXC_EXPOSE_PORT"], n["ca_path"], d.admin], cwd=ROOT, capture_output=True, text=True)
            step("no way past Caddy by a change of protocol", r.returncode == 0 and "SAFE" in r.stdout)
            c, j = omxc(d, "unshare"); step("unshare", c == 0)
        r = subprocess.run([sys.executable, "tests/h2c_tunnel.py", "127.0.0.1", str(d.port), "-", d.admin], cwd=ROOT, capture_output=True, text=True)
        step("nor to the daemon itself", r.returncode == 0 and "SAFE" in r.stdout)
    # one key asks 40 times at once for a model that takes 5 s to start: 32 wait, 8 are told, and another key still gets in
    slow = wrapper(G / "bin/max-slow", g64.FIX / "fake_max.py", {"FAKE_MAX_DELAY": "5"})
    with Daemon(home, NOGPU | {"MXC_MAX": slow}) as d:
        from concurrent.futures import ThreadPoolExecutor
        keys = [omxc(d, "keys", "create", a)[1]["key"] for a in ("greedy", "other")]
        def ask(key):
            return g64.http("POST", d.url + "/v1/chat/completions", {"model": "tiny", "messages": [{"role": "user", "content": "hi"}]}, {"Authorization": "Bearer " + key}, timeout=60)[0]
        with ThreadPoolExecutor(41) as pool:
            many = [pool.submit(ask, keys[0]) for _ in range(40)]
            time.sleep(2)
            other = pool.submit(ask, keys[1])
            got = sorted(f.result() for f in many)
            step(f"32 of 40 calls by one key ({got.count(200)} answered, {got.count(429)} told to wait)", got == [200] * 32 + [429] * 8)
            step("another key meanwhile", other.result() == 200)
    run = ROOT / "docs/goals/108/agent-run.md"
    failed = [n for n, ok in steps if not ok]
    agent = run.exists() and "Result: worked" in run.read_text()
    return not bad and not undocumented and not failed and agent, \
        f"{len(said)} commands and {len(routes)} routes on the page, unknown: {bad or 'none'}, left out: {undocumented or 'none'}; " \
        f"{len(steps)} steps through omxc, failed: {failed or 'none'}; another family's agent, from the page alone: {'worked' if agent else 'NOT RECORDED'}"


def m6():
    page = re.sub(r"<[^>]+>", " ", (ROOT / "docs/omxconsole.html").read_text())
    problems = []
    if re.search(r"\balpha\b", page, re.I):
        problems.append("says alpha")
    if not re.search(r"\blabs\b", re.sub("omxlabs", "", page), re.I):
        problems.append("no Labs section")
    for want in ("omxconsole-llms.txt",):
        if want not in (ROOT / "docs/omxconsole.html").read_text():
            problems.append("no link to " + want)
    for f in ("docs/llms.txt",):
        if "omxconsole-llms.txt" not in (ROOT / f).read_text():
            problems.append(f + " doesn't point to it")
    if re.search(r"LM Studio|Ollama|fastest", page, re.I):
        problems.append("names a rival or claims a speed")
    return not problems, "; ".join(problems) or "no alpha, a Labs section, the agents' page linked, no rival named"


def m7():
    f = ROOT / "docs/goals/108/mojo-1.3.md"
    if not f.exists():
        return False, "no record yet (docs/goals/108/mojo-1.3.md)"
    line = next((l for l in f.read_text().splitlines() if l.startswith("Result:")), "")
    return bool(line), line or "no Result line"


def m8():
    """What a person reads when a model can't start is the reason, never "send better JSON"; a guessed token count makes no speed."""
    home = fresh("home-reason")
    seed(home, "one")
    with Daemon(home, NOGPU | {"MXC_MAX": str(G / "bin/no-such-max")}) as d:
        code, said, *_ = d.call("POST", "/admin/try/chat", {"model": "one", "messages": [{"role": "user", "content": "hi"}]})
    said = str(said)
    good = code >= 500 and "Send JSON" not in said and "max" in said.lower()
    speeds = {}
    for usage in ("1", ""):
        knobs = {"FAKE_MAX_TOKENS_OUT": "40", "FAKE_MAX_CHUNK_DELAY": "0.005"} | ({"FAKE_MAX_USAGE": usage} if usage else {})
        home = fresh("home-guess" + usage)
        seed(home, "one")
        with Daemon(home, NOGPU | {"MXC_MAX": wrapper(G / ("bin/max-guess" + usage), g64.FIX / "fake_max.py", knobs)}) as d:
            code2, _ = omxc(d, "call", "POST", "/admin/try/chat", json.dumps({"model": "one", "stream": True, "messages": [{"role": "user", "content": "hi"}]}))
            time.sleep(0.5)
            _, got = omxc(d, "call", "GET", "/admin/metrics")
        speeds["counted" if usage else "guessed"] = got.get("decode_tps_p50") if isinstance(got, dict) else got
    good = good and isinstance(speeds["counted"], float) and speeds["guessed"] is None
    return good, f"{code} {said[:200]} | tok/s {speeds}"


def m10():
    """MAX dies while a chat waits for its model: the chat hears why within seconds, not "wasn't ready" after ten minutes."""
    fake = G / "bin/max-dies"
    (G / "bin").mkdir(parents=True, exist_ok=True)
    n = G / "bin/max-dies.n"
    n.write_text("")
    # the first start dies with MAX's own lines, the second with one line, the third says nothing, the fourth hangs until it's stopped
    fake.write_text(f"#!/bin/sh\n[ \"$1\" = serve ] || exit 0\necho x >> {n}\ncase $(wc -l < {n} | tr -d ' ') in\n"
                    "1) sleep 2; echo 'LLVM ERROR: Cannot select: intrinsic %llvm.nvvm.ldmatrix'; echo '06:17:34.331 ERROR: Worker crashed (Aborted), shutting down...'; exit 1;;\n"
                    "2) sleep 2; echo 'Error: second'; exit 1;;\n3) sleep 2; exit 1;;\n*) exec sleep 60;;\nesac\n")
    fake.chmod(0o755)
    home = fresh("home-dies")
    seed(home, "one")
    said, good = [], True
    with Daemon(home, NOGPU | {"MXC_MAX": str(fake)}) as d:
        for want in ("Cannot select", "second", "without saying why", "was stopped"):
            if want == "was stopped":
                threading.Timer(3, lambda: d.call("POST", "/admin/models/one/stop")).start()
            t0 = time.time()
            r = d.call("POST", "/admin/try/chat", {"model": "one", "messages": [{"role": "user", "content": "hi"}]})
            took, text = time.time() - t0, str(r[1:])
            good = good and took < 15 and r[0] == 503 and want in text and ("Cannot" in text) == (want == "Cannot select")
            said.append(f"{r[0]} in {took:.1f} s: {text[:170]}")
        good = good and d.call("GET", "/admin/models")[0] == 200
    return good, " | ".join(said)


def m9():
    """Quitting frees the memory: a daemon told to stop takes its models with it, with a Mac's 256 open files, and a model
    that ignores SIGTERM is gone before the app stops waiting (10 s)."""
    import signal
    said, good = [], True
    for name, trap in (("polite", ""), ("stubborn", "trap '' TERM\n")):
        home = fresh("home-quit-" + name)
        seed(home, "one")
        pid_file = G / ("pid-" + name)
        pid_file.unlink(missing_ok=True)
        fake = Path(wrapper(G / ("bin/max-quit-" + name), g64.FIX / "fake_max.py", {"FAKE_MAX_PID_FILE": str(pid_file)}))
        fake.write_text(fake.read_text().replace("#!/bin/sh\n", "#!/bin/sh\n" + trap))
        d = Daemon(home, NOGPU | {"MXC_MAX": str(fake)})
        log = open(G / "quit.log", "w")
        d.p = subprocess.Popen(["/bin/sh", "-c", f'ulimit -n 256; exec "{BIN / "consoled"}"'], cwd=ROOT, env=d.env(), stdout=log, stderr=log)
        g64.wait_port(d.port, 30)
        code, _ = omxc(d, "serve", "one")
        pid = int(pid_file.read_text())
        t0 = time.time()
        d.p.send_signal(signal.SIGTERM)
        try:
            d.p.wait(30)
        except subprocess.TimeoutExpired:
            d.p.kill()
        took = time.time() - t0
        left = Path(f"/proc/{pid}").exists() and ") Z" not in Path(f"/proc/{pid}/stat").read_text()
        if left:
            os.kill(pid, signal.SIGKILL)
        good = good and code == 0 and not left and took < 9
        said.append(f"{name}: {'LEFT RUNNING' if left else 'gone'} after {took:.1f} s")
    return good, ", ".join(said)


MILESTONES = [("M1", m1), ("M2", m2), ("M2C", m2c), ("M3", m3), ("M4", m4), ("M5", m5), ("M6", m6), ("M7", m7), ("M8", m8), ("M9", m9), ("M10", m10)]


def main():
    G.mkdir(parents=True, exist_ok=True)
    only, good = sys.argv[1:], True
    for name, fn in MILESTONES:
        if only and name not in only:
            continue
        t0 = time.time()
        try:
            ok, msg = fn()
        except Exception as e:  # noqa: BLE001
            import traceback
            traceback.print_exc()
            ok, msg = False, f"crashed: {e!r}"
        good = good and (ok is True or ok == BLOCKED)
        print(f"{'PASS' if ok is True else 'BLOCKED' if ok == BLOCKED else 'FAIL'}  {name}  {msg}  ({time.time() - t0:.0f} s)", flush=True)
    sys.exit(0 if good else 1)


if __name__ == "__main__":
    main()
