"""Milestone checker for goal 83 (docs/goals/83.md: a Swift bridge for mojoui). Prints "Mn: PASS|FAIL|BLOCKED  why".

    pixi run python docs/goals/83-check.py [M1 M2 ...]          (scripts/check 83 [M1 …] runs this)

Written before each milestone's work from 83.md's words; never edited to make a milestone pass (add, don't weaken;
checker bugs are logged in docs/decisions.md with why the fix is not a weakening). Tests print lines; this file judges.

Load rules (the Linux machine hard-stopped seven times this week): Mojo builds under ~/.cache/omx-build.lock on CORES;
GUI runs under a shared ~/.cache/omx-quiet.lock on Xvfb (scripts/headless.py); no GPU. Mac steps take
~/.cache/omx-mac.lock through scripts/mac-ssh and scripts/mac-swift-test. G83_NO_MAC=1 runs the Linux halves only.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g83"
CORES = os.environ.get("G83_CORES", "0-5")
MAC = os.environ.get("MAC_SSH", "bhoomijaprasad@100.76.9.101")
MAC_DIR = os.environ.get("MAC_SSH_DIR", "omxcode-g83")
NO_MAC = os.environ.get("G83_NO_MAC", "") == "1"
BRANCH_82C = os.environ.get("G83_82C", "goal-82-c")  # the AI client and dictation engine this goal's modules mirror

# ---- the bars, from 83.md ----
STREAMS_FREED = 300          # M1: streams started and freed: live and pending bytes back to 0
BIG_EVENT = 200000           # M1: one event's bytes (Mojo's buffer grows)
LLM_PARTS_MIN = 2            # M2: a streamed answer's parts before it is done
CANCEL_S = 1.0               # M2: cancel ends a long answer within this
WER_MAX = 0.10               # M3: word errors over the clips' words
CLIPS = ["1284-1180-0000", "2094-142345-0001", "2300-131720-0000", "1089-134686-0000"]  # goal 82-c's M5 clips

sys.path.insert(0, str(ROOT / "scripts"))


def sh(cmd, timeout, env=None, lock=None, shared=False, cores=True):
    e = dict(os.environ, **(env or {}))
    pre = []
    if lock:
        pre = ["flock"] + (["-s"] if shared else []) + [os.path.expanduser(lock)]
    if cores:
        pre += ["taskset", "-c", CORES]
    try:
        return subprocess.run(pre + cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout, env=e)
    except subprocess.TimeoutExpired as x:
        return subprocess.CompletedProcess(cmd, 124, (x.stdout or b"").decode() if isinstance(x.stdout, bytes) else (x.stdout or ""), "TIMEOUT")


def tail(s, n=400):
    s = "\n".join(l for l in s.splitlines() if "warning" not in l and "unsafe_ptr" not in l and l.strip() not in ("ptr", "^"))
    return s[-n:].replace("\n", " | ")


def mojo_run(test, timeout=600):
    return sh(["pixi", "run", "mojo", "run", "-I", ".", test], timeout, lock="~/.cache/omx-build.lock")


def build_linux(app):
    return sh(["scripts/build.sh", app, "linux"], 1800, lock="~/.cache/omx-build.lock")


def gtk_run(exe, steps, env=None, timeout=120):
    """The app on Xvfb with MOJOUI_TEST steps; its stdout (SAYS: lines)."""
    code = ("import sys,os,subprocess; sys.path.insert(0,'scripts'); import headless; headless.ensure();"
            f"r=subprocess.run([{str(exe)!r}],env=dict(os.environ,MOJOUI_TEST={steps!r},**{env or {}!r}),capture_output=True,text=True,"
            f"timeout={timeout},preexec_fn=headless.with_parent); print(r.stdout+r.stderr); print('EXIT', r.returncode)")
    return sh(["pixi", "run", "python", "-c", code], timeout + 60, lock="~/.cache/omx-quiet.lock", shared=True)


def says(out, tag):
    m = re.findall(rf"^SAYS: {re.escape(tag)} = (.*)$", out, re.M)
    return m[-1] if m else None


def mac_ok():
    if NO_MAC:
        return "G83_NO_MAC=1"
    host = MAC.split("@")[-1]
    r = sh(["ssh", "-i", os.path.expanduser("~/.ssh/edx_mac"), "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", MAC, "true"], 30, cores=False)
    return "" if r.returncode == 0 else f"the Mac ({host}) doesn't answer over SSH (asleep? ping it, then caffeinate)"


def mac_test(test, modules, envs=(), files=(), build=False, timeout=2400, include=""):
    env = {"MAC_SSH": MAC, "MAC_SSH_DIR": MAC_DIR, "MAC_TEST_I": include}
    if build:
        env["MAC_TEST_BUILD"] = "1"
    cmd = ["scripts/mac-swift-test", test, modules] + list(envs) + (["--"] + list(files) if files else [])
    r = sh(cmd, timeout, env=env, cores=False)
    return r.stdout + r.stderr


def mac_app(app, steps, envs="", files=(), timeout=2400):
    env = {"MAC_SSH": MAC, "MAC_SSH_DIR": MAC_DIR, "MAC_QUIET": "0"}
    if envs:
        env["MAC_ENV"] = envs
    r = sh(["scripts/mac-ssh", app, steps] + list(files), timeout, env=env, cores=False)
    return r.stdout + r.stderr


def combine(parts):
    worst, notes = "PASS", []
    rank = {"PASS": 0, "BLOCKED": 1, "FAIL": 2}
    for name, f in parts:
        v, why = f()
        notes.append(f"{name}: {v} {why}")
        if rank[v] > rank[worst]:
            worst = v
    return worst, " · ".join(notes)


def git_show(rev_path):
    r = subprocess.run(["git", "show", rev_path], cwd=ROOT, capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


# ---------------------------------------------------------------- M1 bridge

def m1_linux():
    r = mojo_run("tests/test_swiftbridge.mojo")
    out = r.stdout + r.stderr
    if r.returncode != 0 or "unavailable here" not in out or ": ok" not in out:
        return "FAIL", "test_swiftbridge on Linux: " + tail(out)
    b = build_linux("swiftdemo")
    exe = ROOT / "build/swiftdemo/linux/swiftdemo"
    if b.returncode != 0 or not exe.exists():
        return "FAIL", "swiftdemo Linux build: " + tail(b.stdout + b.stderr)
    g = gtk_run(exe, "wait:800;say:hello;tap:Stream;wait:400;say:ticks-final;quit:")
    hello = says(g.stdout, "hello") or ""
    if "macOS only" not in hello or says(g.stdout, "ticks-final") != "no Swift here":
        return "FAIL", "swiftdemo on GTK: " + tail(g.stdout + g.stderr)
    return "PASS", f"stubs say why ({hello!r}); swiftdemo builds and runs on GTK"


def m1_mac():
    why = mac_ok()
    if why:
        return "BLOCKED", why
    out = mac_test("tests/test_swiftbridge.mojo", "core")
    (OUT / "m1-mac-test.txt").write_text(out)
    m = re.search(r"(\d+) streams freed → live (-?\d+) pending bytes (-?\d+)", out)
    if "swift bridge: ok" not in out or not m or int(m.group(1)) < STREAMS_FREED or m.group(2) != "0" or m.group(3) != "0":
        return "FAIL", "test_swiftbridge on the Mac: " + tail(out)
    a = mac_app("swiftdemo", "docs/goals/83/m1.steps")
    (OUT / "m1-mac-app.txt").write_text(a)
    hello, ticks, final, wakes = says(a, "hello"), says(a, "ticks"), says(a, "ticks-final"), says(a, "wakes")
    w = int(re.sub(r"\D", "", wakes or "") or 0)
    if not (hello or "").startswith("Hello, swiftdemo, from Swift") or ticks != "tick 1 tick 2 tick 3 tick 4 tick 5" or final != "done: 5 ticks" or w < 1:
        return "FAIL", f"swiftdemo on the Mac: hello={hello!r} ticks={ticks!r} final={final!r} wakes={wakes!r} " + tail(a)
    hl = re.search(r"swift hello: (.*)", out)
    st = re.search(r"swift stream: (.*): ok", out)
    return "PASS", (f"test: {hl.group(1) if hl else ''}; {st.group(1) if st else ''}; {m.group(1)} streams → live 0, 0 bytes; "
                    f"swiftdemo: {hello!r}, 5 parts + final over {w} Swift wakes (no timer)")


def m1():
    return combine([("linux", m1_linux), ("mac", m1_mac)])


# ---------------------------------------------------------------- M2 Foundation Models

def m2_shape():
    src = (ROOT / "mojoui/applellm.mojo").read_text() if (ROOT / "mojoui/applellm.mojo").exists() else ""
    if not src:
        return "FAIL", "no mojoui/applellm.mojo"
    ais = git_show(f"{BRANCH_82C}:mojoui/aisettings.mojo")
    if not ais:
        return "BLOCKED", f"branch {BRANCH_82C} has no mojoui/aisettings.mojo to compare with"
    for name in ("ASK_RUNNING", "ASK_DONE", "ASK_FAILED"):
        theirs = re.search(rf"^comptime {name} = (\d+)", ais, re.M)
        ours = re.search(rf"^comptime {name} = (\d+)", src, re.M)
        if not theirs or not ours or theirs.group(1) != ours.group(1):
            return "FAIL", f"{name}: ours {ours and ours.group(1)} vs 82-c's {theirs and theirs.group(1)}"
    need = [r"struct AppleLlmCall\(Movable\)", r"def start\(system: String, user: String", r"def poll\(mut self\) -> Int",
            r"def cancel\(mut self\)", r"def seconds\(self\) -> Float64", r"var answer: String", r"var error: String", r"var state: Int"]
    miss = [n for n in need if not re.search(n, src)]
    return ("FAIL", "missing " + ", ".join(miss)) if miss else ("PASS", "BrainCall's face, ASK_* equal to 82-c's")


def m2_linux():
    r = mojo_run("tests/test_applellm.mojo")
    out = r.stdout + r.stderr
    if r.returncode != 0 or "applellm: unavailable here" not in out:
        return "FAIL", tail(out)
    return "PASS", re.search(r"applellm: unavailable here.*", out).group(0)


def m2_mac():
    why = mac_ok()
    if why:
        return "BLOCKED", why
    out = mac_test("tests/test_applellm.mojo", "llm", timeout=1800)
    (OUT / "m2-mac-test.txt").write_text(out)
    if "applellm: BLOCKED" in out:
        return "BLOCKED", re.search(r"applellm: BLOCKED.*", out).group(0)
    facts = dict(re.findall(r"^FACT (\S+) (.*)$", out, re.M))
    bad = []
    if int(facts.get("stream_parts", "0")) < LLM_PARTS_MIN:
        bad.append(f"stream parts {facts.get('stream_parts')}")
    if facts.get("system_obeyed") != "1":
        bad.append(f"system prompt not obeyed ({facts.get('system_answer')})")
    if float(facts.get("cancel_s", "99")) > CANCEL_S or facts.get("cancel_live") != "0":
        bad.append(f"cancel {facts.get('cancel_s')} s, live {facts.get('cancel_live')}")
    try:
        g = json.loads(facts.get("guided_json", ""))
        if not (isinstance(g.get("city"), str) and isinstance(g.get("population"), int) and isinstance(g.get("landmarks"), list)):
            bad.append(f"guided keys/types: {g}")
    except Exception:
        bad.append(f"guided output not JSON: {facts.get('guided_json')!r}")
    if "applellm: ok" not in out:
        bad.append("no 'applellm: ok'")
    if bad:
        return "FAIL", "; ".join(bad) + " :: " + tail(out)
    a = mac_app("swiftdemo", "docs/goals/83/m2.steps")
    (OUT / "m2-mac-app.txt").write_text(a)
    ans = says(a, "llm-answer") or ""
    st = says(a, "llm-state") or ""
    if "BLOCKED" in st or "unavailable" in st.lower():
        return "BLOCKED", f"swiftdemo: {st}"
    if len(ans) < 10 or st != "done":
        return "FAIL", f"swiftdemo Ask: state {st!r} answer {ans!r} " + tail(a)
    return "PASS", (f"{facts.get('stream_parts')} parts, first at {facts.get('first_ms')} ms, done {facts.get('done_ms')} ms; system "
                    f"word {facts.get('system_answer')!r}; cancel {facts.get('cancel_s')} s; guided {facts.get('guided_json')}; "
                    f"swiftdemo answered {ans[:60]!r}")


def m2():
    return combine([("shape", m2_shape), ("linux", m2_linux), ("mac", m2_mac)])


# ---------------------------------------------------------------- M3 SpeechAnalyzer

def _sig(src, name):
    m = re.search(rf"^def {name}\((.*?)\)( -> [^:]+)?:", src, re.M)
    if not m:
        return None
    args = re.sub(r"\b\w+:", ":", m.group(1))  # (parameter names may differ; the types and order may not)
    return args + (m.group(2) or "")


def m3_shape():
    ours = (ROOT / "mojoui/applespeech2.mojo").read_text() if (ROOT / "mojoui/applespeech2.mojo").exists() else ""
    theirs = git_show(f"{BRANCH_82C}:mojoui/applespeech.mojo")
    if not ours:
        return "FAIL", "no mojoui/applespeech2.mojo"
    if not theirs:
        return "BLOCKED", f"branch {BRANCH_82C} has no mojoui/applespeech.mojo"
    diffs = []
    for op in ("begin", "feed", "end", "poll", "free"):
        a, b = _sig(ours, "analyzer_" + op), _sig(theirs, "apple_" + op)
        if a is None or a != b:
            diffs.append(f"{op}: ours {a} vs {b}")
    return ("FAIL", "; ".join(diffs)) if diffs else ("PASS", "analyzer_begin/feed/end/poll/free = apple_*'s signatures")


def m3_linux():
    r = mojo_run("tests/test_applespeech2.mojo")
    out = r.stdout + r.stderr
    if r.returncode != 0 or "applespeech2: unavailable here" not in out:
        return "FAIL", tail(out)
    return "PASS", re.search(r"applespeech2: unavailable here.*", out).group(0)


def _clip_files():
    files = []
    for c in CLIPS:
        files += [str(ROOT / f"docs/goals/43/clips/{c}.wav"), str(ROOT / f"docs/goals/43/clips/{c}.txt")]
    return files


def m3_mac():
    why = mac_ok()
    if why:
        return "BLOCKED", why
    out = mac_test("tests/test_applespeech2.mojo", "speech", envs=["SPEECH2_FOLDER={data}", "SPEECH2_CLIPS=" + ",".join(CLIPS)],
                   files=_clip_files(), timeout=2400)
    (OUT / "m3-mac-test.txt").write_text(out)
    if "applespeech2: BLOCKED" in out:
        return "BLOCKED", re.search(r"applespeech2: BLOCKED.*", out).group(0)
    m = re.search(r"^FACT analyzer_wer (\d+) (\d+)", out, re.M)
    parts = re.search(r"^FACT analyzer_partials (\d+)", out, re.M)
    each = re.search(r"^FACT analyzer_min_clip_partials (\d+)", out, re.M)  # (review: partials before the final on EVERY clip)
    if not m or "applespeech2: ok" not in out:
        return "FAIL", tail(out)
    rate = int(m.group(1)) / max(int(m.group(2)), 1)
    if rate > WER_MAX or not parts or int(parts.group(1)) < 1 or not each or int(each.group(1)) < 1:
        return "FAIL", f"WER {rate:.3f}, partials {parts and parts.group(1)} :: " + tail(out)
    facts = dict(re.findall(r"^FACT (\S+) (.*)$", out, re.M))
    # the comparison: goal 82-c's SFSpeechRecognizer engine on the same clips (reported, not a bar)
    cmp_out = mac_compare()
    (OUT / "m3-mac-compare.txt").write_text(cmp_out)
    cf = dict(re.findall(r"^FACT (\S+) (.*)$", cmp_out, re.M))
    if "sfspeech: BLOCKED" in cmp_out:
        cmp = "SFSpeechRecognizer: BLOCKED (" + re.search(r"sfspeech: BLOCKED(.*)", cmp_out).group(1).strip() + ")"
    elif "sfwer" in cf:
        e, n = cf["sfwer"].split()
        cmp = f"SFSpeechRecognizer WER {e}/{n} = {int(e) / max(int(n), 1):.3f}, rtf {cf.get('sf_rtf')}, final after end {cf.get('sf_final_ms')} ms"
    else:
        cmp = "SFSpeechRecognizer: no result :: " + tail(cmp_out, 200)
    a = mac_app("swiftdemo", "docs/goals/83/m3.steps", envs="SWIFTDEMO_CLIP={data}/" + CLIPS[0] + ".wav",
                files=[str(ROOT / f"docs/goals/43/clips/{CLIPS[0]}.wav")])
    (OUT / "m3-mac-app.txt").write_text(a)
    heard = says(a, "speech-text") or ""
    sys.path.insert(0, str(ROOT / "docs/goals"))
    ref = (ROOT / f"docs/goals/43/clips/{CLIPS[0]}.txt").read_text()
    e, n = wer(ref, heard)
    app_part = f"swiftdemo heard {heard[:50]!r}… WER {e}/{n}"
    if n == 0 or e / n > WER_MAX:
        return "FAIL", f"SpeechAnalyzer WER {rate:.3f} ok, but {app_part} :: " + tail(a)
    return "PASS", (f"SpeechAnalyzer WER {m.group(1)}/{m.group(2)} = {rate:.3f}, {parts.group(1)} partials, rtf {facts.get('analyzer_rtf')}, "
                    f"first words {facts.get('analyzer_first_ms')} ms, final after end {facts.get('analyzer_final_ms')} ms; {cmp}; {app_part}")


def mac_compare():
    """Goal 82-c's applespeech.mojo (read from its branch, never edited) on the same clips, through the same test."""
    src = git_show(f"{BRANCH_82C}:mojoui/applespeech.mojo")
    if not src:
        return "sfspeech: BLOCKED no applespeech.mojo on " + BRANCH_82C
    (ROOT / "build/g83").mkdir(parents=True, exist_ok=True)
    return mac_test("docs/goals/83/compare_sfspeech.mojo", "core",
                    envs=["SPEECH2_FOLDER={data}", "SPEECH2_CLIPS=" + ",".join(CLIPS), "MOJOUI_SPEECH_ASK=0"],
                    files=_clip_files() + [str(stage_82c())], timeout=2400, include="{data}")


def stage_82c():
    p = ROOT / "build/g83/applespeech_82c.mojo"
    p.write_text(git_show(f"{BRANCH_82C}:mojoui/applespeech.mojo"))
    return p


def _words(t):
    return re.findall(r"[a-z0-9']+", t.lower())


def wer(ref, hyp):
    r, h = _words(ref), _words(hyp)
    prev = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        cur = [i] + [0] * len(h)
        for j in range(1, len(h) + 1):
            cur[j] = min(prev[j - 1] + (r[i - 1] != h[j - 1]), prev[j] + 1, cur[j - 1] + 1)
        prev = cur
    return prev[len(h)], len(r)


def m3():
    return combine([("shape", m3_shape), ("linux", m3_linux), ("mac", m3_mac)])


# ---------------------------------------------------------------- M4 App Intents (stretch)

def m4():
    why = mac_ok()
    if why:
        return "BLOCKED", why
    a = mac_app("swiftdemo", "docs/goals/83/m4.steps", envs="SWIFTDEMO_INTENTS_SELFTEST=1")
    (OUT / "m4-mac-app.txt").write_text(a)
    meta = says(a, "intents-meta") or ""
    added = says(a, "intent-add") or ""
    found = says(a, "intent-search") or ""
    notes = says(a, "notes") or ""
    if "AddNoteIntent" not in meta or "SearchNotesIntent" not in meta:
        return "FAIL", f"metadata: {meta!r} :: " + tail(a)
    if "Buy oat milk" not in notes or not added.startswith("Added"):
        return "FAIL", f"Add note: {added!r}, notes {notes!r}"
    if "Buy oat milk" not in found:
        return "FAIL", f"Search notes: {found!r}"
    return "PASS", f"metadata {meta}; add → {added!r}; search 'milk' → {found!r} (in-process perform → Mojo update → reply)"


# ---------------------------------------------------------------- M5 Translation (stretch)

def m5():
    lin = mojo_run("tests/test_appletranslate.mojo")
    if "appletranslate: unavailable here" not in lin.stdout + lin.stderr:
        return "FAIL", "Linux: " + tail(lin.stdout + lin.stderr)
    why = mac_ok()
    if why:
        return "BLOCKED", why
    out = mac_test("tests/test_appletranslate.mojo", "translate", timeout=1200)
    (OUT / "m5-mac-test.txt").write_text(out)
    if "appletranslate: BLOCKED" in out:
        return "BLOCKED", re.search(r"appletranslate: BLOCKED.*", out).group(0)
    m = re.search(r"^FACT translated (.*)$", out, re.M)
    if not m or "appletranslate: ok" not in out:
        return "FAIL", tail(out)
    t = m.group(1).lower()
    if not any(w in t for w in ("hola", "gracias", "buenos", "cómo", "como")):
        return "FAIL", f"not Spanish: {m.group(1)!r}"
    return "PASS", f"en → es on-device: {m.group(1)!r}"


# ---------------------------------------------------------------- M6 borrow guide

def m6():
    doc = ROOT / "docs/swift-bridge.md"
    if not doc.exists():
        return "FAIL", "no docs/swift-bridge.md"
    t = doc.read_text()
    need = {"imports": r"from mojoui\.applellm import", "speech import": r"from mojoui\.applespeech2 import",
            "build line": r"examples/\w+/swift", "Info.plist": r"NSMicrophoneUsageDescription", "speech key": r"NSSpeechRecognitionUsageDescription",
            "permission prompts": r"(?i)permission", "provider name": r'"apple"', "engine name": r'"analyzer', "pnote diff": r"(?m)^```diff"}
    miss = [k for k, rx in need.items() if not re.search(rx, t)]
    if miss:
        return "FAIL", "swift-bridge.md lacks: " + ", ".join(miss)
    # (review: the guide's pnote diffs must still apply to goal 82-c's files, not only be fenced as diffs)
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        arch = subprocess.run(["git", "archive", BRANCH_82C, "mojoui/aisettings.mojo", "mojoui/dictation.mojo"], cwd=ROOT, capture_output=True)
        if arch.returncode != 0:
            return "BLOCKED", f"no {BRANCH_82C} to apply the pnote diffs to"
        subprocess.run(["tar", "-x", "-C", tmp], input=arch.stdout, check=True)
        subprocess.run(["git", "init", "-q"], cwd=tmp, check=True)
        for d in ("docs/goals/83/pnote-aisettings.diff", "docs/goals/83/pnote-dictation.diff"):
            if (ROOT / d).read_text().strip() not in t:
                return "FAIL", f"{d} isn't the diff in swift-bridge.md"
            ap = subprocess.run(["git", "apply", "--check", str(ROOT / d)], cwd=tmp, capture_output=True, text=True)
            if ap.returncode != 0:
                return "FAIL", f"{d} doesn't apply to {BRANCH_82C}: {ap.stderr.strip()[:200]}"
    comp = (ROOT / "docs/components.md").read_text()
    lack = [n for n in ("swiftbridge", "applellm", "applespeech2") if n not in comp]
    if lack:
        return "FAIL", "components.md lacks " + ", ".join(lack)
    r = sh(["pixi", "run", "python", "scripts/components.py", "--check"], 300, cores=False)
    if r.returncode != 0:
        return "FAIL", "components.py --check: " + tail(r.stdout + r.stderr)
    return "PASS", f"docs/swift-bridge.md ({len(t.splitlines())} lines) has every part; both pnote diffs apply to {BRANCH_82C}; components matrix current"


MILESTONES = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "M6": m6}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    want = [a for a in sys.argv[1:] if a in MILESTONES] or list(MILESTONES)
    for k in want:
        try:
            v, why = MILESTONES[k]()
        except Exception as x:  # (a checker crash is a FAIL with its reason, never a silent skip)
            v, why = "FAIL", f"checker error: {type(x).__name__}: {x}"
        print(f"{k}: {v}  {why}", flush=True)


if __name__ == "__main__":
    main()
