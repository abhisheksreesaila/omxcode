"""Milestone checker for goal 106 (docs/goals/106.md): AG-UI at CopilotKit 2.0's level, and past it.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 106 [M0 M1 …]

The checker owns the thresholds. The GUI halves are driven by docs/goals/106/gui.py (written while building: it builds the
example, runs it on GTK and the web host against the scripted agent and writes build/g106/<milestone>.json); the checker runs
it fresh every time, then checks the numbers, the screenshots and the rects itself. A check is never weakened to pass; a
checker bug is logged in docs/decisions.md with why its fix is not a weakening.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g106"
BUILD = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
GUI_PY = ROOT / "docs" / "goals" / "106" / "gui.py"
OLD_MOJO_TESTS = ["test_agui", "test_agui_chunks", "test_agui_stream", "test_genui", "test_agentchat"]


def run(cmd, timeout=3600, env=None):
    try:
        return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired as e:
        return subprocess.CompletedProcess(cmd, 124, e.stdout or "", (e.stderr or "") + "\ntimed out")


def tail(s, n=300):
    s = (s or "").strip().replace("\n", " | ")
    return s[-n:]


def mojo_test(name, timeout=1800, args=(), env=None):
    """Builds and runs tests/<name>.mojo with args (and extra environment); (ok, output)."""
    path = ROOT / "tests" / (name + ".mojo")
    if not path.exists():
        return False, "tests/%s.mojo isn't written yet" % name
    exe = OUT / "tests" / name
    exe.parent.mkdir(parents=True, exist_ok=True)
    b = run(BUILD + ["scripts/mxbuild.sh", str(path), "-o", str(exe)], timeout)  # (-I . -I vendor + the engine's link flags: D-10608)
    if b.returncode != 0:
        return False, "doesn't build: " + (b.stdout + b.stderr)
    r = run([str(exe)] + [str(a) for a in args], timeout, env=dict(os.environ, **env) if env else None)
    out = r.stdout + r.stderr
    return r.returncode == 0, out


def g106_line(out):
    """The test's `G106 {json}` line, parsed (None when absent)."""
    for line in out.splitlines():
        if line.startswith("G106 "):
            try:
                return json.loads(line[5:])
            except ValueError:
                return None
    return None


def gui(milestone, timeout=2400):
    """Runs gui.py for a milestone and returns its JSON (written after this call started), or raises with why not."""
    if not GUI_PY.exists():
        raise RuntimeError("docs/goals/106/gui.py isn't written yet")
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / (milestone.lower() + ".json")
    started = time.time()
    r = run(["pixi", "run", "python", str(GUI_PY), milestone], timeout)
    if r.returncode != 0:
        raise RuntimeError("gui.py %s failed: %s" % (milestone, tail(r.stdout + r.stderr)))
    if not out.exists() or out.stat().st_mtime < started:
        raise RuntimeError("gui.py %s wrote no fresh %s" % (milestone, out.name))
    return json.loads(out.read_text())


def check_shot(path, label):
    """A screenshot that exists, is at least 300x300 and isn't one flat colour. Returns its size."""
    from PIL import Image
    p = Path(path)
    if not p.is_absolute():
        p = ROOT / p
    if not p.exists():
        raise RuntimeError("%s: no screenshot at %s" % (label, path))
    im = Image.open(p).convert("RGB")
    w, h = im.size
    if w < 300 or h < 300:
        raise RuntimeError("%s: screenshot only %dx%d" % (label, w, h))
    colours = im.resize((64, 64)).getcolors(64 * 64)
    if colours is None or len(colours) < 8:
        raise RuntimeError("%s: screenshot is nearly one colour" % label)
    return w, h


def check_rect(rect, size, label):
    x, y, w, h = rect
    if w <= 4 or h <= 4:
        raise RuntimeError("%s: rect %s is empty" % (label, rect))
    if x < 0 or y < 0 or x + w > size[0] + 1 or y + h > size[1] + 1:
        raise RuntimeError("%s: rect %s lies outside the %dx%d window" % (label, rect, size[0], size[1]))


# ---------------------------------------------------------------------------------------------------------------------

def m0():
    home = shutil.disk_usage(os.path.expanduser("~")).free / 1e9
    OUT.mkdir(parents=True, exist_ok=True)
    data = shutil.disk_usage(OUT.resolve()).free / 1e9  # (build/: /mnt/data here, /content on the Colab VM: D-10607)
    if home < 8 or data < 50:
        return "BLOCKED", "disk: /home %.1f GB free (need 8), build/ %.1f GB (need 50)" % (home, data)
    # (the old tests' own arguments, as goals 35 and 48 run them: test_agui reads the recorded streams and the scripted
    # agent's "tools" scenario live; test_genui also reads the generated cases)
    sys.path.insert(0, str(ROOT / "scripts"))
    import agui_agent
    for t in OLD_MOJO_TESTS:
        if t == "test_agui":
            with agui_agent.Server(scenario="tools", record=True) as srv:
                ok, out = mojo_test(t, args=[ROOT / "tests/fixtures/agui"], env={"AGUI_TEST_URL": srv.url})
            ok = ok and "test_agui: all passed" in out
        elif t == "test_genui":
            ok, out = mojo_test(t, args=[ROOT / "tests/fixtures/genui/cases.json"])
        else:
            ok, out = mojo_test(t)
        if not ok:
            return "FAIL", "%s: %s" % (t, tail(out))
    r = run(["pixi", "run", "python", "tests/test_agui_agent.py"], 600)
    if r.returncode != 0:
        return "FAIL", "test_agui_agent.py: " + tail(r.stdout + r.stderr)
    return "PASS", "disk /home %.0f GB, build/ %.0f GB; %d AG-UI tests pass" % (home, data, len(OLD_MOJO_TESTS) + 1)


def m1():
    ok, out = mojo_test("test_genui_custom")
    if not ok:
        return "FAIL", "test_genui_custom: " + tail(out)
    app = ROOT / "examples" / "agentcustom" / "app.mojo"
    if not app.exists():
        return "FAIL", "examples/agentcustom/app.mojo isn't written yet"
    try:
        res = gui("M1")
    except Exception as e:
        return "FAIL", str(e)
    names = res.get("components") or {}
    kinds = sorted(set(names.values()))
    if kinds != ["composed", "drawn"]:
        return "FAIL", "M1 needs one composed and one drawn component, got %s" % names
    for name in names:
        if not re.fullmatch(r"[A-Z][A-Za-z0-9]{2,39}", name):
            return "FAIL", "component name %r isn't a component name" % name
        hits = run(["git", "grep", "-l", "-w", name, "--", "mojoui/"]).stdout.strip()
        if hits:
            return "FAIL", "%s is named in mojoui/ (%s): the app must register it" % (name, hits.replace("\n", ", "))
        if name not in app.read_text():
            return "FAIL", "%s isn't registered in examples/agentcustom/app.mojo" % name
    for host in ["gtk", "web"]:
        h = (res.get("hosts") or {}).get(host)
        if not h:
            return "FAIL", "no %s run in m1.json" % host
        try:
            size = check_shot(h["shot"], host)
            for name in names:
                if name not in h.get("rects", {}):
                    return "FAIL", "%s: %s wasn't found on screen" % (host, name)
                check_rect(h["rects"][name], size, "%s %s" % (host, name))
        except Exception as e:
            return "FAIL", str(e)
    return "PASS", "%s on GTK and web; schema, validation, preview tested" % ", ".join("%s (%s)" % kv for kv in names.items())


def m2():
    ok, out = mojo_test("test_genui_big")
    if not ok:
        return "FAIL", "test_genui_big: " + tail(out)
    g = g106_line(out)
    if not g:
        return "FAIL", "test_genui_big printed no G106 line"
    why = []
    if g.get("components", 0) < 1000:
        why.append("only %s components" % g.get("components"))
    if g.get("tool_bytes", 1 << 30) > 16384:
        why.append("tools are %s bytes (≤ 16384)" % g.get("tool_bytes"))
    if g.get("validate_ms", 1e9) > 2.0:
        why.append("validation %s ms (≤ 2)" % g.get("validate_ms"))
    if g.get("describe_ok") is not True:
        why.append("the describe-then-render run failed")
    if why:
        return "FAIL", "; ".join(why)
    return "PASS", "%d components: tools %d bytes, validate %.3f ms, describe then render ok" % (
        g["components"], g["tool_bytes"], g["validate_ms"])


def upstream_matches(fixtures):
    """Compares each fixture with the raw URL SOURCE.md gives for it; (checked, mismatches). Offline part-way (no answer):
    what was checked and found so far; an HTTP error from the server is a mismatch."""
    src = (fixtures / "SOURCE.md").read_text()
    checked, bad = 0, []
    for f in sorted(fixtures.glob("*.json*")):
        m = re.search(r"`?%s`?[^\n]*?(https://raw\.githubusercontent\.com/\S+)" % re.escape(f.name), src)
        if not m:
            bad.append(f.name + " (no raw URL in SOURCE.md)")
            continue
        try:
            with urllib.request.urlopen(m.group(1).rstrip(")>`"), timeout=20) as r:
                remote = r.read()
        except urllib.error.HTTPError as e:  # (the server answered: a 404 or 500 is a mismatch, not "offline": D-10657)
            bad.append("%s (upstream answered HTTP %d)" % (f.name, e.code))
            continue
        except Exception:
            return checked, bad  # (offline part-way: what was already found wrong still counts, review round 2)
        checked += 1
        def norm(b):
            try:
                return json.dumps(json.loads(b), sort_keys=True)
            except ValueError:
                return b"\n".join(x.strip() for x in b.strip().splitlines())
        if norm(remote) != norm(f.read_bytes()):
            bad.append(f.name)
    return checked, bad


def m3():
    fixtures = ROOT / "tests" / "fixtures" / "a2ui"
    samples = sorted(fixtures.glob("*.json*")) if fixtures.exists() else []
    if len(samples) < 3 or not (fixtures / "SOURCE.md").exists():
        return "FAIL", "need ≥ 3 official A2UI samples and SOURCE.md in tests/fixtures/a2ui (have %d)" % len(samples)
    checked, bad = upstream_matches(fixtures)
    if bad:
        return "FAIL", "fixtures differ from upstream or lack a source: " + ", ".join(bad)
    ok, out = mojo_test("test_a2ui")
    if not ok:
        return "FAIL", "test_a2ui: " + tail(out)
    g = g106_line(out) or {}
    rendered = g.get("rendered", {})
    for f in samples:
        r = rendered.get(f.name)
        if r is None or r.get("refused") or r.get("components", 0) < 1:
            return "FAIL", "%s: %s" % (f.name, r)
    schemas = sorted((fixtures / "schema").glob("*.json")) if (fixtures / "schema").exists() else []
    client_schema = [s for s in schemas if re.search(r"client.?to.?server|client_to_server|client-event", s.name, re.I)]
    if not client_schema:
        return "FAIL", "the official client-to-server schema isn't stored in tests/fixtures/a2ui/schema/"
    try:
        res = gui("M3")
    except Exception as e:
        return "FAIL", str(e)
    import jsonschema
    schema = json.loads(client_schema[0].read_text())
    for host in ["gtk", "web"]:
        h = (res.get("hosts") or {}).get(host)
        if not h:
            return "FAIL", "no %s run in m3.json" % host
        try:
            check_shot(h["shot"], host)
            check_shot(h["shot_after_update"], host + " after the data update")
        except Exception as e:
            return "FAIL", str(e)
        if not h.get("bound_before") or h.get("bound_before") == h.get("bound_after"):
            return "FAIL", "%s: the bound text didn't change with the data model (%r → %r)" % (
                host, h.get("bound_before"), h.get("bound_after"))
        ev = h.get("client_event")
        if not ev:
            return "FAIL", "%s: no client event from the click" % host
        try:
            jsonschema.validate(ev, schema)
        except jsonschema.ValidationError as e:
            return "FAIL", "%s: the click's event breaks %s: %s" % (host, client_schema[0].name, e.message[:200])
    note = ("checked against upstream" if checked == len(samples) else
            "%d of %d checked against upstream (then offline)" % (checked, len(samples)) if checked else
            "upstream not reachable: not compared")
    return "PASS", "%d samples render (%s); bound text updates and the click's event validates on GTK and web" % (len(samples), note)


def m4():
    ok, out = mojo_test("test_agent_threads")
    if not ok:
        return "FAIL", "test_agent_threads: " + tail(out)
    try:
        res = gui("M4")
    except Exception as e:
        return "FAIL", str(e)
    for host in ["gtk", "web"]:
        h = (res.get("hosts") or {}).get(host)
        if not h:
            return "FAIL", "no %s run in m4.json" % host
        before, after = h.get("before") or {}, h.get("after_restart") or {}
        if len(before.get("threads", [])) < 2:
            return "FAIL", "%s: fewer than 2 threads made" % host
        if sorted(before["threads"]) != sorted(after.get("threads", [])):
            return "FAIL", "%s: threads %s before, %s after the restart" % (host, before["threads"], after.get("threads"))
        if not before.get("transcript") or before.get("transcript") != after.get("transcript"):
            return "FAIL", "%s: the opened thread's transcript changed across the restart" % host
        if after.get("pid") == before.get("pid"):
            return "FAIL", "%s: the app wasn't relaunched (same process)" % host
        try:
            check_shot(h["shot"], host)
        except Exception as e:
            return "FAIL", str(e)
    return "PASS", "threads and transcripts survive a restart on GTK and web"


def code_lines(text):
    return [l for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]


def m5():
    doc = ROOT / "docs" / "quickstart.md"
    app = ROOT / "examples" / "agentstart" / "app.mojo"
    script = ROOT / "scripts" / "quickstart_time.py"
    for p in [doc, app, script]:
        if not p.exists():
            return "FAIL", "%s isn't written yet" % p.relative_to(ROOT)
    n = len(code_lines(app.read_text()))
    if n > 25:
        return "FAIL", "examples/agentstart has %d lines of app code (≤ 25)" % n
    blocks = re.findall(r"```mojo\n(.*?)```", doc.read_text(), re.S)
    if not any(b.strip() == app.read_text().strip() for b in blocks):
        return "FAIL", "docs/quickstart.md has no code block equal to examples/agentstart/app.mojo"
    started = time.time()
    r = run(["pixi", "run", "python", str(script)], 900)
    took = time.time() - started
    m = re.search(r"QUICKSTART card_on_screen=(\w+)", r.stdout)
    if r.returncode != 0 or not m or m.group(1) != "true":
        return "FAIL", "quickstart run failed: " + tail(r.stdout + r.stderr)
    if took > 300:
        return "FAIL", "the quickstart took %.0f s (≤ 300)" % took
    return "PASS", "%d lines of app code; fresh checkout to a card on screen in %.0f s" % (n, took)


def m6():
    regen = run(["pixi", "run", "python", "scripts/components.py"], 600)
    if regen.returncode != 0:
        return "FAIL", "scripts/components.py: " + tail(regen.stdout + regen.stderr)
    if run(["git", "diff", "--quiet", "HEAD", "--", "docs/components.md"]).returncode != 0:
        return "FAIL", "the component matrix was stale (regenerated: commit docs/components.md)"
    for lint in [["pixi", "run", "python", "scripts/ptr_lifetime.py"], ["pixi", "run", "python", "scripts/decisions_lint.py"]]:
        if (ROOT / lint[3]).exists():
            l = run(lint, 600)
            if l.returncode != 0:
                return "FAIL", "%s: %s" % (lint[3], tail(l.stdout + l.stderr))
    st, why = m0()
    if st != "PASS":
        return st, "M0's tests: " + why
    agui = (ROOT / "docs" / "agui.md").read_text()
    if "CopilotKit 2.0" not in agui:
        return "FAIL", "docs/agui.md has no CopilotKit 2.0 comparison"
    review = ROOT / "docs" / "goals" / "106-review.md"
    if not review.exists() or not re.search(r"^Verdict: PASS\b", review.read_text(), re.M):
        return "FAIL", "no reviewer PASS in docs/goals/106-review.md"
    return "PASS", "matrix current, lints clean, old tests pass, comparison written, reviewer PASS"


# ---- continuation (2026-12-08): the open items. Remote evidence is stamped with source_hash() and stale when it differs.
EVID = ROOT / "docs" / "goals" / "106"
HASHED = ["mojoui", "hosts", "themes"]


def source_hash():
    import hashlib
    h = hashlib.sha256()
    files = []
    for d in HASHED:
        files += [p for p in (ROOT / d).rglob("*") if p.is_file() and "__pycache__" not in p.parts]
    files += [p for p in (ROOT / "examples").glob("agent*/**/*") if p.is_file()]
    for p in sorted(files):
        h.update(str(p.relative_to(ROOT)).encode() + b"\0" + p.read_bytes() + b"\0")
    return h.hexdigest()[:16]


def evidence(name):
    """(dict, None) for current evidence, or (None, (status, why))."""
    f = EVID / name
    if not f.exists():
        return None, ("FAIL", "no docs/goals/106/%s" % name)
    d = json.loads(f.read_text())
    if d.get("source_hash") != source_hash():
        return None, ("FAIL", "%s is stale (source hash %s, now %s): re-run %s" % (name, d.get("source_hash"), source_hash(), d.get("rerun", "its script")))
    if d.get("blocked"):
        return None, ("BLOCKED", d["blocked"])
    return d, None


def shots(d, label, need=1):
    """Checks every shot* picture in d (nested); raises unless at least `need` were found."""
    found = 0
    for k, v in d.items():
        if isinstance(v, dict):
            found += shots(v, label + "/" + k, 0)
        elif k.startswith("shot"):
            if not isinstance(v, str) or not v:
                raise AssertionError("%s %s names no picture" % (label, k))
            check_shot(str(EVID / v) if not os.path.isabs(v) else v, label + " " + k)
            found += 1
    if found < need:
        raise AssertionError("%s: %d screenshot(s), need at least %d" % (label, found, need))
    return found


def apps_ok(d, label):
    want = {"agentstart": ["card"], "agentcustom": ["composed", "drawn"], "agenta2ui": ["bound_text_changed", "event_valid"], "threads": ["same_transcript"]}
    bad = []
    for app, keys in want.items():
        a = d.get("apps", {}).get(app)
        if not a:
            bad.append(app + " missing")
            continue
        bad += ["%s.%s" % (app, k) for k in keys if a.get(k) is not True]
    if bad:
        return "FAIL", label + ": " + ", ".join(bad)
    for app in want:
        shots(d["apps"][app], "%s %s" % (label, app))
    return None


def c1():
    v = run(["pkg-config", "--modversion", "libadwaita-1"]).stdout.strip()
    if tuple(int(x) for x in (v or "0.0").split(".")[:2]) < (1, 7):
        return "BLOCKED", "libadwaita here is %r, not >= 1.7" % v
    for m in (m0, m1, m3, m4):
        st, why = m()
        if st != "PASS":
            return st, "%s on this machine: %s" % (m.__name__.upper(), why)
    paths = set()
    for m in ("m1", "m3"):
        f = OUT / (m + ".json")
        paths |= set(json.loads(f.read_text()).get("gtk", {}).get("segmented_paths", [])) if f.exists() else set()
    if paths != {"adw_toggle"}:
        return "FAIL", "the GTK host's segmented control took %s, not only adw_toggle" % (sorted(paths) or "no reported path")
    return "PASS", "libadwaita %s: M0, M1, M3, M4 pass here; segmented controls took adw_toggle_*" % v


def c2():
    d, bad = evidence("c2-mac.json")
    if bad:
        return bad
    if "Apple" not in d.get("machine", ""):
        return "FAIL", "c2-mac.json wasn't recorded on the Apple machine (%r)" % d.get("machine")
    r = apps_ok(d, "Mac")
    if r:
        return r
    a2 = d["apps"]["agenta2ui"]
    div, card = a2.get("divider_rect"), a2.get("card_content_rect")
    if not div or not card or card[2] <= 0 or abs(div[2] - card[2]) > 4:
        return "FAIL", "Mac: the A2UI card's Divider (%s) isn't as wide as its content (%s)" % (div, card)
    s, bad = evidence("apple-stream.json")  # (the Apple transport streams: AgentChat draws during the run, not at its end)
    if bad:
        return bad[0], "Apple streaming: " + bad[1]
    a = s.get("arrivals_ms", [])
    want = ["every_event_its_own_piece", "first_within_one_gap", "spread_over_the_stream", "status_200", "cancel_returns_soon"]
    gap = s.get("gap_ms", 0)
    if (s.get("status") != "PASS" or any(s.get("checks", {}).get(k) is not True for k in want) or len(a) < 4 or len(a) != s.get("events")
            or type(gap) not in (int, float) or gap <= 0 or a[-1] - a[0] < (len(a) - 2) * gap):
        return "FAIL", "Apple streaming: events didn't arrive as separate, spread pieces (%s)" % a
    return "PASS", "on %s: card, both custom components, A2UI update and click, threads after a restart; the Apple transport streams (%d pieces over %d ms)" % (d["machine"], len(a), a[-1] - a[0])


def c3():
    d, bad = evidence("c3-android.json")
    if bad:
        return bad
    r = apps_ok(d, "Android")
    if not r and d["apps"]["agentstart"].get("reply") is not True:  # (the agent's reply drawn, not only the card: replies drew at 0 px once, D-10711)
        r = ("FAIL", "Android: agentstart's reply line isn't on screen")
    return r or ("PASS", "on the Android emulator: card, both custom components, A2UI update and click, threads after a restart")


def c4():
    d, bad = evidence("c4-model.json")
    if bad:
        return bad
    tasks = d.get("tasks", [])
    if len(tasks) != 20 or any("reply" not in t for t in tasks):
        return "FAIL", "c4-model.json needs 20 tasks, each with its replies kept"
    valid = sum(1 for t in tasks if t.get("valid") is True)
    right = sum(1 for t in tasks if t.get("right") is True)
    base = d.get("baseline_48", {})
    btasks = base.get("tasks", [])
    if len(btasks) != 20 or any("reply" not in t for t in btasks) or type(base.get("valid")) is not int or type(base.get("right")) is not int:
        return "FAIL", "the baseline needs its 20 tasks and integer valid/right counts"
    if base["valid"] != sum(1 for t in btasks if t.get("valid") is True) or base["right"] != sum(1 for t in btasks if t.get("right") is True):
        return "FAIL", "the baseline's counts don't match its tasks"
    if d.get("valid") not in (None, valid) or d.get("right") not in (None, right):
        return "FAIL", "c4-model.json's totals don't match its tasks"
    st = "PASS" if valid >= 16 and right >= 14 else "FAIL"
    return st, "%s, 1,000 components: %d/20 validated, %d/20 the named component (baseline, its %d components: %s/20, %s/20)" % (d.get("model"), valid, right, base.get("components", 0) or len(base.get("catalog", [])) or 0, base.get("valid"), base.get("right"))


def c5():
    d, bad = evidence("c5-runtime.json")
    if bad:
        return bad
    ver = d.get("copilotkit_runtime", "")
    if not ver.startswith("2."):
        return "FAIL", "the runtime was %r, not CopilotKit 2.x" % ver
    miss = [k for k in ("rendered", "click_accepted") if d.get(k) is not True]
    if miss:
        return "FAIL", "through CopilotKit's runtime: not " + ", ".join(miss)
    shots(d, "C5")
    return "PASS", "AgentChat through @copilotkit/runtime %s (%s): drawn natively, the click's run accepted" % (ver, d.get("agent", "?"))


def c6():
    d, bad = evidence("bench2.json")
    if bad:
        return bad
    ver = d.get("copilotkit_version", "")
    if not ver.startswith("2."):
        return "FAIL", "bench2.json raced CopilotKit %r, not 2.x" % ver
    res = d.get("linux", {})
    miss = [r for r in ("omxcode-gtk", "omxcode-web", "copilotkit") if not res.get(r)]
    if miss:
        return "FAIL", "bench2.json has no Linux result for " + ", ".join(miss)
    agui = (ROOT / "docs" / "agui.md").read_text()
    if ver not in agui or not d.get("written") or d["written"] not in agui:
        return "FAIL", "docs/agui.md's table isn't regenerated from bench2.json (no %s / its timestamp)" % ver
    shots(d, "C6")
    m = d.get("mac")
    if m:  # (the Mac race rides in the same file: it must be as current as the Linux one, review C2)
        if m.get("source_hash") != source_hash():
            return "FAIL", "bench2.json's Mac race is stale (source hash %s, now %s): re-run scripts/agui_bench.py --mac" % (m.get("source_hash"), source_hash())
        miss = [r for r in ("omxcode-appkit", "omxcode-web", "copilotkit") if not m.get("runners", {}).get(r)]
        if miss:
            return "FAIL", "bench2.json's Mac race has no result for " + ", ".join(miss)
        if not m.get("written") or m["written"] not in agui:
            return "FAIL", "docs/agui.md's Mac section isn't regenerated from bench2.json (no %s)" % m.get("written")
    mac = "; Mac raced too" if m else "; no Mac race (%s)" % d.get("mac_why", "no reason given")
    return "PASS", "raced CopilotKit %s on Linux%s" % (ver, mac)


def c7():
    st, out = mojo_test("test_a2ui", timeout=1800)
    if not st:
        return "FAIL", "test_a2ui: " + tail(out)
    need = ["checks enforced", "vertical divider", "image url", "inline catalog"]
    miss = [n for n in need if ("%s: ok" % n) not in out]
    if miss:
        return "FAIL", "test_a2ui lacks passing cases: " + ", ".join(miss)
    st, why = m3()  # (fresh every time: an old build/g106/m3.json says nothing about today's Divider)
    if st != "PASS":
        return st, "M3: " + why
    g = json.loads((OUT / "m3.json").read_text()).get("gtk", {})
    div, card = g.get("divider_rect"), g.get("card_content_rect")
    if not div or not card or abs(div[2] - card[2]) > 4:
        return "FAIL", "the GTK Divider (%s) isn't as wide as its card's content (%s)" % (div, card)
    return "PASS", "checks, vertical dividers, image URLs, inline catalogs tested; the GTK Divider spans its card"


def c8():
    st, why = m6()  # (the matrix current, lints, M0, the comparison, the first review's PASS)
    if st != "PASS":
        return st, "M6: " + why
    report = (ROOT / "docs" / "goals" / "106-report.md").read_text()
    if "Continuation" not in report:
        return "FAIL", "the report has no continuation section"
    review = (ROOT / "docs" / "goals" / "106-review.md").read_text()
    if not re.search(r"^Continuation verdict: PASS\b", review, re.M):
        return "FAIL", "no reviewer PASS on the continuation in docs/goals/106-review.md"
    return "PASS", "matrix current, lints clean, M0 passes, docs and report updated, reviewer PASS on the continuation"


CHECKS = {"M0": m0, "M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "M6": m6,
          "C1": c1, "C2": c2, "C3": c3, "C4": c4, "C5": c5, "C6": c6, "C7": c7, "C8": c8}

if __name__ == "__main__":
    if sys.argv[1:] == ["--hash"]:
        print(source_hash())
        sys.exit(0)
    wanted = [a.upper() for a in sys.argv[1:]] or list(CHECKS)
    worst = 0
    for k in wanted:
        if k not in CHECKS:
            print("%s: unknown milestone" % k)
            worst = 2
            continue
        try:
            status, why = CHECKS[k]()
        except Exception as e:
            status, why = "FAIL", "checker error: %r" % e
        print("%s: %s  %s" % (k, status, why), flush=True)
        if status != "PASS":
            worst = max(worst, 1)
    sys.exit(worst)
