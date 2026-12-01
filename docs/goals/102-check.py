"""Milestone checker for goal 102 (docs/goals/102.md): the app as an MCP server and a command line, from its action registry.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 102 [M1 … M6 GUARD]        (M3.mac: one part only)

M1  mojoui.mcp: tests/test_mcp; the official MCP Inspector lists and calls tests/mcp_demo's tools.
M2  pnservice: tests/test_pnservice; the window performs the new tools through it (act: steps); goal 101's M2 (Siri/Shortcuts
    calls, agent edits, Show/Undo) still passes, Linux and Mac.
M3  `pnote --mcp` with no display: the Inspector (Linux) and a stdio client (both) list 13 tools and resources and call them;
    refused when the plug-in is off; with the window open on the same file, an MCP append is offered for Undo and Undo takes it back.
M4  A real client: Claude Code, asked in plain words, finds a note, appends to it and files it (Linux); the Mac has no Node
    or Claude Code (no system-wide installs there), so its client is M3's stdio client.
M5  `pnote tools` / `pnote do`: results on stdout, reasons on stderr, exit codes 0 / 1 / 2.
M6  Settings → Plugins: the AI assistants switch (off: `--mcp` refuses), the command, copy buttons (Linux; the Mac by its log).
GUARD  goal 101's typing rows against origin/main 5f391cc6 (goal 101), Linux and the Mac; ptr_lifetime 0 new.

Machine rules as goal 101's checker: Mojo builds under the build lock, GUI runs on the hidden screen or Xvfb, the Mac through
scripts/mac-ssh (which takes the Mac lock itself) in ~/omxcode-g102, GUI on the Mac only when it has been idle 10 minutes.
Scratch notes files only: every run names its file (--database / PNOTE_DB) and OMX_DATA / OMX_CONFIG point at scratch folders.
"""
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

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g102"
APP = ROOT / "build" / "pnote" / "linux" / "pnote"
MAC_DIR = "omxcode-g102"
CLIENT = ROOT / "docs" / "goals" / "102" / "mcp_client.py"
TOOLS = ["add_note", "add_note_from_text", "append_to_note", "search_notes", "status", "list_notebooks", "create_notebook", "list_notes",
         "read_note", "write_note", "update_note", "move_note", "delete_note"]

_spec = importlib.util.spec_from_file_location("check_g101", ROOT / "docs/goals/101-check.py")
G = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(G)  # (goal 101's helpers: seed, acts, markdown, edits, m2_linux/m2_mac, guards; goal 100's through G.H)
G.OUT, G.MAC_DIR, G.BASE = OUT, MAC_DIR, "5f391cc6"
G.MAC_BUNDLE = f"~/{MAC_DIR}/build/pnote/mac/PnoteMojo.app"
G.H.OUT, G.H.MAC_DIR = OUT, MAC_DIR
H, tail, combine, center = G.H, G.tail, G.combine, G.center
MAC_BIN = f"{MAC_DIR}/build/pnote/mac/PnoteMojo.app/Contents/MacOS/PnoteMojo"


def run(cmd, timeout=3600, env=None, cwd=ROOT):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout, env=env)


def scratch_env(tag, **extra):
    """An environment whose default notes file, settings and data are scratch, with no display (headless parts)."""
    stamp = time.strftime("%H%M%S") + f"-{os.getpid()}"  # (a fresh pair per run: nothing left from an earlier one counts)
    cfg, data = OUT / "scratch" / f"{tag}-cfg-{stamp}", OUT / "scratch" / f"{tag}-data-{stamp}"
    cfg.mkdir(parents=True, exist_ok=True)
    data.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, OMX_CONFIG=str(cfg), OMX_DATA=str(data), **extra)
    for k in ("DISPLAY", "WAYLAND_DISPLAY", "MOJOUI_TEST", "PNOTE_DB"):
        env.pop(k, None)
    return env, cfg


def fresh_db(tag):
    db = OUT / f"{tag}.db"
    for f in [db, Path(str(db) + "-wal"), Path(str(db) + "-shm")]:
        f.unlink(missing_ok=True)
    return db


def cli(tag, db, *words, env=None):
    e = env or scratch_env(tag)[0]
    return run([str(APP), "--database", str(db), *words], 120, env=e)


def inspector(args, env, timeout=300):
    """The official MCP Inspector's CLI (npx): (parsed JSON or None, raw output)."""
    r = run(["npx", "-y", "@modelcontextprotocol/inspector", "--cli", *args], timeout, env=env)
    try:
        return json.loads(r.stdout), r.stdout + r.stderr
    except ValueError:
        return None, r.stdout + r.stderr


def client(cmd, calls, env):
    r = run([sys.executable, str(CLIENT), json.dumps(calls), "--", *cmd], 300, env=env)
    try:
        return json.loads(r.stdout.strip().splitlines()[-1]), r.stdout + r.stderr
    except (ValueError, IndexError):
        return None, r.stdout + r.stderr


def build_test(name):
    OUT.mkdir(parents=True, exist_ok=True)
    r = run(G.BUILD + ["pixi", "run", "mojo", "build", "-j", "6", "-I", ".", "-I", "vendor", "-I", "examples/pnote", f"tests/{name}.mojo", "-o", str(OUT / name)], 1800)
    if r.returncode or not (OUT / name).exists():
        return f"{name} didn't build: " + tail("\n".join(l for l in (r.stdout + r.stderr).splitlines() if "error" in l), 800)
    return ""


# ---------------------------------------------------------------- M1

def m1_unit():
    err = build_test("test_mcp")
    if err:
        return "FAIL", err
    r = run(H.QUIET + [str(OUT / "test_mcp")], 300)
    ok = r.returncode == 0 and ": ok" in r.stdout
    return ("PASS" if ok else "FAIL"), tail(r.stdout + r.stderr, 300)


def m1_inspector():
    err = build_test("mcp_demo")
    if err:
        return "FAIL", err
    env = scratch_env("m1")[0]
    tl, raw = inspector([str(OUT / "mcp_demo"), "--method", "tools/list"], env)
    if not tl:
        return "FAIL", "tools/list: " + tail(raw)
    names = sorted(t["name"] for t in tl.get("tools", []))
    add, raw2 = inspector([str(OUT / "mcp_demo"), "--method", "tools/call", "--tool-name", "add", "--tool-arg", "a=2", "--tool-arg", "b=3"], env)
    bad = []
    if names != ["add", "echo", "keep_thing", "list_things"]:
        bad.append(f"tools {names} (want add, echo, keep_thing, list_things; open_window hidden)")
    if not add or add.get("structuredContent", {}).get("sum") != 5 or add.get("isError"):
        bad.append("add 2 3: " + tail(raw2, 300))
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or f"the Inspector lists {names} and add(2, 3) answers structuredContent {add['structuredContent']}")


def m1():
    return combine([("unit", m1_unit), ("inspector", m1_inspector)])


# ---------------------------------------------------------------- M2

M2_STEPS = ["window:1440x900", "wait:1500",
            'act:status {}', 'act:list_notebooks {}', 'act:create_notebook {"name":"Launch g102"}', "wait:300",
            'act:list_notes {"limit":5}', 'act:read_note {"note":"dictation"}',
            'act:update_note {"note":"x","id":0}', "wait:300", "quit:"]


def m2_unit():
    err = build_test("test_pnservice")
    if err:
        return "FAIL", err
    d = OUT / "pnservice"
    d.mkdir(parents=True, exist_ok=True)
    r = run(H.QUIET + [str(OUT / "test_pnservice"), str(d)], 300)
    return ("PASS" if r.returncode == 0 and "PASS" in r.stdout else "FAIL"), tail(r.stdout + r.stderr, 300)


def m2_window():
    """The window performs the new tools through pnservice (as Shortcuts calls them): status, notebooks, notes, read."""
    err = G.build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas, _ = G.seed("m2w")
    log, _, _ = H.pnote_linux("m2w", db, cfg, page, M2_STEPS)
    a = G.acts(log)
    names = [n for n, _ in a]
    want = ["status", "list_notebooks", "create_notebook", "list_notes", "read_note", "update_note"]
    if names != want:
        return "FAIL", f"answers {names} (want {want}): {tail(log, 400)}"
    w = [x for _, x in a]
    bad = []
    if not all(x and x["ok"] for x in w[:5]):
        bad.append(f"refused: {[x for x in w[:5] if not (x and x['ok'])]}")
    if w[4] and "Notes:" not in (w[4].get("text") or ""):
        bad.append(f"read_note said {w[4]}")
    if not w[5] or w[5]["ok"]:
        bad.append(f"update_note on note 0 should be refused: {w[5]}")
    con = sqlite3.connect(db)
    made = con.execute("SELECT COUNT(*) FROM notebooks WHERE name = 'Launch g102'").fetchone()[0]
    con.close()
    if made != 1:
        bad.append("create_notebook made no row")
    if "PNOTE REFRESH: notebooks changed in another app" not in log:
        bad.append("the window didn't take in the new notebook (no note changed: review finding 3)")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or "the window answered status, list_notebooks, create_notebook (row made), list_notes, read_note (the page's words) and refused update_note on a missing note")


def m2_apple():
    """The registry's Apple files (Intents.swift for Shortcuts, Info.extra.plist) match it: checked here, not first on the Mac."""
    r = run(["bash", "scripts/gen_apple.sh", "pnote", "--check"], 1800)
    return ("PASS" if r.returncode == 0 else "FAIL"), tail(r.stdout + r.stderr, 200)


def m2():
    return combine([("apple", m2_apple), ("unit", m2_unit), ("window", m2_window), ("g101-linux", G.m2_linux), ("g101-mac", mac_gui(G.m2_mac))])


def mac_gui(f):
    """A Mac part that opens windows: only when nobody has touched the Mac for 10 minutes."""
    def g():
        idle = G.mac_idle_s()
        if idle < 0:
            return "BLOCKED", "the Mac didn't answer"
        if idle < 600:
            return "BLOCKED", f"someone is using the Mac (idle {idle} s)"
        return f()
    return g


# ---------------------------------------------------------------- M3

CALLS = [["status", {}], ["search_notes", {"query": "tiers"}], ["read_note", {"note": "pricing"}],
         ["append_to_note", {"note": "pricing", "text": "Added over MCP g102."}], ["open_note", {"id": 1}], ["read_note", {"bogus": 1}]]


def judge_report(rep, where):
    if not rep:
        return ["no report"]
    bad = []
    if rep.get("error"):
        bad.append("client: " + rep["error"])
    init = rep.get("initialize") or {}
    if init.get("protocolVersion") != "2025-06-18" or init.get("serverInfo", {}).get("name") != "Personal Note":
        bad.append(f"initialize {init}")
    names = [t["name"] for t in rep.get("tools", [])]
    if names != TOOLS:
        bad.append(f"tools {names}")
    if not isinstance(rep.get("resources"), list) or not any(r.get("uri", "").startswith("note:///") for r in rep["resources"]):
        bad.append(f"resources {str(rep.get('resources'))[:200]}")
    contents = (rep.get("read") or {}).get("contents") or [{}]
    if contents[0].get("text") != "Three tiers." or contents[0].get("mimeType") != "text/markdown":
        bad.append(f"resources/read {rep.get('read')}")
    if (rep.get("read_missing") or {}).get("code") != -32002:
        bad.append(f"resources/read of a missing note {rep.get('read_missing')}")
    c = rep.get("calls", [])
    if len(c) != 6:
        return bad + [f"{len(c)} call answers"]
    if c[0].get("isError") or c[0].get("structuredContent", {}).get("notes") != 1:
        bad.append(f"status {c[0]}")
    items = c[1].get("structuredContent", {}).get("items")
    if c[1].get("isError") or not items or items[0]["title"] != "Pricing review":
        bad.append(f"search {c[1]}")
    if c[2].get("isError") or c[2].get("structuredContent", {}).get("text") != "Three tiers.":
        bad.append(f"read {c[2]}")
    if c[3].get("isError"):
        bad.append(f"append {c[3]}")
    if not c[4].get("isError") or not c[5].get("isError"):
        bad.append(f"open_note (window only) and a bad parameter should be tool errors: {c[4]} {c[5]}")
    if (rep.get("unknown_method") or {}).get("code") != -32601:
        bad.append(f"unknown method {rep.get('unknown_method')}")
    if rep.get("exit") != 0:
        bad.append(f"exit {rep.get('exit')}")
    return bad


def m3_linux():
    err = G.build_linux()
    if err:
        return "FAIL", err
    db = fresh_db("m3")
    env, cfg = scratch_env("m3")
    r = cli("m3", db, "do", "add_note", "title=Pricing review", "text=Three tiers.", env=env)
    if r.returncode:
        return "FAIL", "seed: " + tail(r.stdout + r.stderr)
    rep, raw = client([str(APP), "--mcp", "--database", str(db)], CALLS, env)
    bad = judge_report(rep, "Linux")
    tl, raw2 = inspector([str(APP), "--mcp", "--database", str(db), "--method", "tools/list"], env)
    if not tl or [t["name"] for t in tl.get("tools", [])] != TOOLS:
        bad.append("Inspector tools/list: " + tail(raw2, 300))
    con = sqlite3.connect(db)
    md = json.loads(con.execute("SELECT content FROM notes WHERE title = 'Pricing review'").fetchone()[0])["markdown"]
    ed = con.execute("SELECT agent FROM agent_edits ORDER BY id DESC LIMIT 1").fetchone()
    con.close()
    if md != "Three tiers.\n\nAdded over MCP g102." or not ed or ed[0] != "Omxcode Check via MCP":
        bad.append(f"the append: words {md!r}, last agent edit by {ed}")
    # off: refused before anything opens
    (cfg / "settings.txt").write_text("mcp=off\n")
    off = run([str(APP), "--mcp", "--database", str(db)], 60, env=env)
    (cfg / "settings.txt").unlink()
    if off.returncode != 3 or "turned off" not in off.stderr:
        bad.append(f"plug-in off: exit {off.returncode}, said {off.stderr[-200:]!r}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) + " | " + tail(raw, 200) if bad else
                                         "no display: initialize (2025-06-18, Personal Note), 13 tools (Inspector and the stdio client), note:/// resources, "
                                         "status/search/read/append answered, window-only and malformed calls are tool errors, -32601 for an unknown method, "
                                         "the append is an agent edit by “Omxcode Check via MCP”; off in Settings: exit 3 in words")


def m3_live():
    """The window open on a page while an MCP client appends to it: the window offers the agent's edit, and Undo takes it back."""
    err = G.build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas, _ = G.seed("m3live")
    before = G.markdown(db, page)
    env = scratch_env("m3live")[0]

    def append_later():
        time.sleep(3.5)
        client([str(APP), "--mcp", "--database", str(db)], [["append_to_note", {"note": "dictation", "text": "Live from MCP g102"}]], env)

    t = threading.Thread(target=append_later)
    t.start()
    steps = ["window:1440x900", "wait:1500", "wait:4500", "tapbox:desk=#toast-action", "wait:2500", "quit:"]
    log, boxes, _ = H.pnote_linux("m3live", db, cfg, page, steps)
    t.join()
    after = G.markdown(db, page)
    ed = G.edits(db, page)
    bad = []
    if not re.search(r"^PNOTE AGENT: offered edit \d+ by Omxcode Check via MCP", log, re.M):
        bad.append("the window didn't offer the MCP edit: " + tail(log, 300))
    if after != before or not ed or ed[-1][1] != "undone":
        bad.append(f"Undo: words {after[-60:]!r} (want {before[-60:]!r}), edits {ed}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or f"an MCP append while the page was open: offered (Show/Undo) and Undo restored the page (edit state {ed[-1][1]})")


def m3_mac():
    """Headless on the Mac: the stdio client against the bundle's binary over SSH (no window, so no idle wait)."""
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    if build_mac():
        return "FAIL", build_mac()
    db = "/tmp/omx-g102-m3.db"
    pre = f"export OMX_CONFIG=/tmp/omx-g102-cfg OMX_DATA=/tmp/omx-g102-data; rm -f {db} {db}-wal {db}-shm; mkdir -p $OMX_CONFIG $OMX_DATA; cd ~ && "
    seed = f"{MAC_BIN} --database {db} do add_note 'title=Pricing review' 'text=Three tiers.' && "
    call = f"/usr/bin/python3 - '{json.dumps(CALLS)}' -- {MAC_BIN} --mcp --database {db} < ~/{MAC_DIR}/mcp_client.py"
    r = G.mac_sh(pre + seed + call, 600)
    if r is None:
        return "BLOCKED", "the Mac didn't answer"
    try:
        rep = json.loads(r[1].strip().splitlines()[-1])
    except (ValueError, IndexError):
        return "FAIL", "Mac: " + tail(r[1], 400)
    bad = judge_report(rep, "Mac")
    off = G.mac_sh(pre.replace("rm -f", "true") + f"echo mcp=off > $OMX_CONFIG/settings.txt; {MAC_BIN} --mcp --database {db} < /dev/null; echo EXIT=$?; rm $OMX_CONFIG/settings.txt", 120)
    if not off or "EXIT=3" not in off[1] or "turned off" not in off[1]:
        bad.append(f"plug-in off on the Mac: {off and tail(off[1], 200)}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or "macOS over SSH, no window: the stdio client (the Mac's own Python) saw 13 tools, resources, the same answers as Linux; off: exit 3")


MAC_STATE = {"built": None}


def build_mac():
    """goal 102's pnote built on the Mac in ~/omxcode-g102 (scripts/mac-ssh builds it before a short run), and the client copied there."""
    if MAC_STATE["built"] is not None:
        return MAC_STATE["built"]
    out, rep, e, blocked = G.mac_run("build", ["wait:300"], {"PNOTE_DB": "{data}/g102-build.db", "OMX_CONFIG": "{data}/cfg-build", "OMX_DATA": "{data}/data-build"}, [])
    if not e:
        r = subprocess.run(["scp", "-i", os.path.expanduser("~/.ssh/edx_mac"), "-o", "HostKeyAlias=100.76.9.101", str(CLIENT), f"{G.MAC_SSH}:{MAC_DIR}/mcp_client.py"],
                           capture_output=True, text=True, timeout=120)
        e = "" if r.returncode == 0 else "scp: " + r.stderr[-200:]
    MAC_STATE["built"] = e
    return e


def m3():
    return combine([("linux", m3_linux), ("live", m3_live), ("mac", m3_mac)])


# ---------------------------------------------------------------- M4

def m4():
    """Claude Code, asked in plain words, through pnote's MCP server on a scratch notes file."""
    err = G.build_linux()
    if err:
        return "FAIL", err
    if not shutil.which("claude"):
        return "BLOCKED", "no Claude Code here"
    db = fresh_db("m4")
    env, cfg = scratch_env("m4")
    for words in (["create_notebook", "name=Launch plan"], ["add_note", "title=Pricing review — Dec 1", "text=Sam wants three tiers. Priya thinks the free tier is too generous."],
                  ["add_note", "title=Groceries", "text=milk, eggs"], ["add_note", "title=Robot club", "text=Bring the lidar."]):
        r = cli("m4", db, "do", *words, env=env)
        if r.returncode:
            return "FAIL", "seed: " + tail(r.stderr)
    conf = OUT / "m4-mcp.json"
    conf.write_text(json.dumps({"mcpServers": {"pnote": {"command": str(APP), "args": ["--mcp", "--database", str(db)]}}}))
    tools = ",".join("mcp__pnote__" + t for t in ["search_notes", "read_note", "append_to_note", "list_notebooks", "move_note", "list_notes"])
    ask = ("In my Personal Note, find my note about the pricing review and add a line saying: Decision: test annual pricing first. "
           "Then move that note into my Launch plan notebook. Tell me briefly what you did.")
    r = run(["claude", "-p", ask, "--mcp-config", str(conf), "--strict-mcp-config", "--allowedTools", tools, "--model", "claude-sonnet-5-5"], 600, env=env, cwd=OUT)
    (OUT / "m4-claude.txt").write_text(r.stdout + r.stderr)
    con = sqlite3.connect(db)
    row = con.execute("SELECT id, IFNULL(notebook_id, 0), content FROM notes WHERE title LIKE 'Pricing review%'").fetchone()
    book = con.execute("SELECT id FROM notebooks WHERE name = 'Launch plan'").fetchone()[0]
    agents = [a for (a,) in con.execute("SELECT agent FROM agent_edits WHERE note_id = ? ORDER BY id", (row[0],))]
    con.close()
    md = json.loads(row[2])["markdown"]
    bad = []
    if not md.rstrip().rstrip(".").endswith("Decision: test annual pricing first") or not md.startswith("Sam wants three tiers."):  # (D-12005: the model's full stop is its own)
        bad.append(f"the note says {md!r}")
    if row[1] != book:
        bad.append(f"the note is in notebook {row[1]}, not Launch plan ({book})")
    if not agents or agents[-1] != "Claude Code via MCP":
        bad.append(f"agent edits {agents}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) + " | " + tail(r.stdout, 300) if bad else
                                         f"Claude Code (Sonnet 5.5) appended the decision and filed the note in Launch plan; the write is an agent edit by “Claude Code via MCP”. It said: {tail(r.stdout, 200)}")


# ---------------------------------------------------------------- M5

def m5():
    err = G.build_linux()
    if err:
        return "FAIL", err
    db = fresh_db("m5")
    env = scratch_env("m5")[0]
    bad = []
    t = cli("m5", db, "tools", env=env)
    listed = re.findall(r"^(\w+)", t.stdout, re.M)
    if t.returncode or listed != TOOLS:
        bad.append(f"tools: exit {t.returncode}, {listed}")
    a = cli("m5", db, "do", "add_note", "title=Pricing review", "text=Three tiers.", env=env)
    s = cli("m5", db, "do", "search_notes", "query=tiers", "--out", "json", env=env)
    try:
        hits = json.loads(s.stdout)["items"]
    except (ValueError, KeyError):
        hits = None
    if a.returncode or s.returncode or not hits or hits[0]["title"] != "Pricing review":
        bad.append(f"add/search: {a.returncode} {s.returncode} {s.stdout[:200]!r}")
    j = cli("m5", db, "do", "append_to_note", "--json", '{"note":"pricing","text":"More."}', env=env)
    if j.returncode or "Added to" not in j.stdout:
        bad.append(f"--json: {j.returncode} {j.stdout!r} {j.stderr!r}")
    refused = cli("m5", db, "do", "read_note", "id=99", env=env)
    malformed = cli("m5", db, "do", "read_note", "bogus=1", env=env)
    window = cli("m5", db, "do", "open_note", "id=1", env=env)
    typed = cli("m5", db, "do", "list_notes", "limit=many", env=env)
    if refused.returncode != 1 or "no such note" not in refused.stderr or refused.stdout:
        bad.append(f"refused: {refused.returncode} {refused.stderr!r}")
    if malformed.returncode != 2 or "no parameter" not in malformed.stderr:
        bad.append(f"malformed: {malformed.returncode} {malformed.stderr!r}")
    if window.returncode != 2 or typed.returncode != 2 or "whole number" not in typed.stderr:
        bad.append(f"window-only {window.returncode}, wrong type {typed.returncode} {typed.stderr!r}")
    # (D-12006) a command's slips never open the person's own notes file: OMX_DATA (where that file would go) stays empty
    data = Path(env["OMX_DATA"])
    for words in (["--mcp", "--database"], ["--mcp", "--db", str(db)], ["--mcp", "--database", str(db), "extra"], ["tools", "--frob"]):
        r = run([str(APP), *words], 60, env=env)
        if r.returncode != 64:
            bad.append(f"{words}: exit {r.returncode} (want 64)")
    eq = run([str(APP), f"--database={db}", "do", "status"], 60, env=env)
    if eq.returncode or str(db) not in eq.stdout:
        bad.append(f"--database=…: {eq.returncode} {eq.stdout!r}")
    if any(data.iterdir()):
        bad.append(f"a default notes file was made: {list(data.iterdir())}")
    nr = cli("m5", db, "do", "write_note", "id=1", "text=x", env=env)
    neg = cli("m5", db, "do", "write_note", "id=1", "text=x", "revision=-1", env=env)
    if nr.returncode != 2 or neg.returncode != 1:
        bad.append(f"write_note without a revision: exit {nr.returncode} (want 2), revision -1: {neg.returncode} (want 1)")
    o = cli("m5", db, "do", "status", "--out", "bogus", env=env)
    t2 = cli("m5", db, "do", "add_note", "title=T", "--out", "json", env=env)
    try:
        tj = json.loads(t2.stdout)
    except ValueError:
        tj = None
    if o.returncode != 64 or not tj or "text" not in tj:
        bad.append(f"--out bogus: {o.returncode}; --out json on a text tool: {t2.stdout!r}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or "tools lists the 13; do add/search (--out json)/append (--json) exit 0; a refusal exits 1, a malformed call 2, "
                                         "usage slips 64 (a dangling or unknown flag never opens the default notes file; --database=… works); write_note needs a revision ≥ 0")


# ---------------------------------------------------------------- M6

def plugins_steps(boxes=None):
    s = list(H.OPEN_SETTINGS)
    if boxes is None:
        return s + ["quit:"]
    item = next((k for k in boxes if k.startswith(".sw-item:Plugins")), None)
    return s + [f"tapat:desk={center(boxes, item)}", "wait:800"] if item else s


def m6_linux():
    err = G.build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas, _ = G.seed("m6")
    _, bx, _ = H.pnote_linux("m6-a", db, cfg, page, plugins_steps())
    s = plugins_steps(bx)
    if len(s) == len(H.OPEN_SETTINGS):
        return "FAIL", f"no Plugins item in the settings list ({[k for k in bx if k.startswith('.sw-item')]})"
    _, bx2, _ = H.pnote_linux("m6-b", db, cfg, page, s + [f"render:desk={OUT / 'm6-plugins.png'}", "quit:"])
    need = ["settings.choice:mcp:0", "settings.choice:mcp:1", "settings.button:mcp-actions:0", "settings.button:mcp-actions:1"]
    missing = [k for k in need if k not in bx2]
    if missing:
        return "FAIL", f"the Plugins page lacks {missing} (has {sorted(k for k in bx2 if k.startswith('settings.'))[:14]})"
    log, _, _ = H.pnote_linux("m6-c", db, cfg, page, s + [f"tapat:desk={center(bx2, 'settings.button:mcp-actions:0')}", "wait:400",
                                                          f"tapat:desk={center(bx2, 'settings.button:mcp-actions:1')}", "wait:400",
                                                          f"tapat:desk={center(bx2, 'settings.choice:mcp:1')}", "wait:600", f"render:desk={OUT / 'm6-off.png'}", "quit:"])
    setting = (cfg / "settings.txt").read_text() if (cfg / "settings.txt").exists() else ""
    env = dict(scratch_env("m6h")[0], OMX_CONFIG=str(cfg))
    off = run([str(APP), "--mcp", "--database", str(db)], 60, env=env)
    bad = copied_problems(log, str(APP), str(db))
    if "PNOTE MCP: off" not in log:
        bad.append("log: " + tail(log, 300))
    if "mcp=off" not in setting:
        bad.append(f"settings.txt {setting!r}")
    if off.returncode != 3:
        bad.append(f"--mcp after Off: exit {off.returncode}")
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or "Plugins page: switch, command, copy buttons (build/g102/m6-plugins.png); the Claude Code command "
                                         "and Claude Desktop's JSON copied with this app's path, --mcp and the notes file; Off saved (mcp=off) and `--mcp` then exits 3")


def copied_problems(log, exe, db):
    """The copied setups, from the log: Claude Code's command and Claude Desktop's JSON name this program with --mcp (and the notes file)."""
    bad = []
    cc = re.search(r"^PNOTE MCP: copied for Claude Code: (.*)$", log, re.M)
    cd = re.search(r"^PNOTE MCP: copied for Claude Desktop: (.*)$", log, re.M)
    if not cc or not cc.group(1).startswith("claude mcp add personal-note -- ") or "--mcp" not in cc.group(1):
        bad.append(f"Claude Code's command: {cc and cc.group(1)!r}")
    else:
        import shlex
        words = shlex.split(cc.group(1))
        if words[5:] != [exe, "--mcp", "--database", db]:
            bad.append(f"Claude Code's command runs {words[5:]} (want {[exe, '--mcp', '--database', db]})")
    try:
        conf = json.loads(cd.group(1)) if cd else None
        srv = conf["mcpServers"]["personal-note"]
        if srv["command"] != exe or srv["args"] != ["--mcp", "--database", db]:
            bad.append(f"Claude Desktop's setup {srv}")
    except (ValueError, KeyError, TypeError):
        bad.append(f"Claude Desktop's JSON: {cd and cd.group(1)!r}")
    return bad


def m6_mac():
    """Two runs (D-12009): Copy for Claude Code then Off; Copy for Claude Desktop alone. Each copy's text and Off are checked
    as on Linux; the two copies in one run stall the Mac's test steps (open, D-12009)."""
    if build_mac():
        return "FAIL", build_mac()
    a = OUT / "m6-a.boxes.json"
    if not a.exists():
        return "FAIL", "run M6.linux first (it names the Plugins item)"
    item = next((k for k in json.loads(a.read_text()) if k.startswith(".sw-item:Plugins")), None)
    if not item:
        return "FAIL", "no Plugins item in Linux's settings list"
    db, cfg, page, canvas, _ = G.seed("m6mac")
    logs = []
    for tag, taps in (("cc-off", ["tapbox:desk=settings.button:mcp-actions:0", "wait:400", "tapbox:desk=settings.choice:mcp:1", "wait:600", "render:desk={out}/m6-mac-off.png"]),
                      ("desk", ["tapbox:desk=settings.button:mcp-actions:1", "wait:600"])):
        name = f"g102-m6-{tag}.db"
        shutil.copy(db, OUT / name)
        steps = list(H.OPEN_SETTINGS) + [f"tapbox:desk={item}", "wait:800"] + taps + ["wait:300"]
        out, rep, e, blocked = G.mac_run("m6-" + tag, steps, {"PNOTE_DB": "{data}/" + name, "PNOTE_FIRST": str(page), "OMX_CONFIG": "{data}/cfg-g102-m6-" + tag + str(int(time.time())),
                                                              "PNOTE_SPOTLIGHT": "off", "PNOTE_PICTURE_TEXT": "off"}, [OUT / name])
        if e:
            return ("BLOCKED" if blocked else "FAIL"), f"{tag}: {e}"
        logs.append(out)
    both = "\n".join(logs)
    exe = re.search(r"^PNOTE MCP: copied for Claude Desktop: (.*)$", both, re.M)
    try:
        srv = json.loads(exe.group(1))["mcpServers"]["personal-note"] if exe else {}
    except (ValueError, KeyError):
        srv = {}
    exe_path = srv.get("command", "")
    bad = []
    if not exe_path.endswith("/Contents/MacOS/PnoteMojo"):
        bad.append(f"Claude Desktop's command {exe_path!r} isn't the bundle's program")
    else:
        cc = re.search(r"^PNOTE MCP: copied for Claude Code: (.*)$", logs[0], re.M)
        import shlex
        words = shlex.split(cc.group(1)) if cc else []
        want = [exe_path, "--mcp", "--database", srv["args"][2] if len(srv.get("args", [])) > 2 else "?"]
        if words[:5] != ["claude", "mcp", "add", "personal-note", "--"] or words[5:] != want[:1] + want[1:2] + ["--database", words[-1] if words else ""] or not words[-1].endswith("g102-m6-cc-off.db"):
            bad.append(f"Claude Code's command {words}")
        if srv.get("args", [])[:2] != ["--mcp", "--database"] or not srv["args"][2].endswith("g102-m6-desk.db"):
            bad.append(f"Claude Desktop's args {srv.get('args')}")
    if "PNOTE MCP: off" not in logs[0]:
        bad.append("no Off in the log: " + tail(logs[0], 300))
    return ("FAIL" if bad else "PASS"), ("; ".join(bad) or f"the Mac's Plugins page (tapped by name): Claude Code's command and Claude Desktop's JSON copied with the bundle's program {exe_path}; Off turned it off")


def m6():
    return combine([("linux", m6_linux), ("mac", mac_gui(m6_mac))])


# ---------------------------------------------------------------- GUARD

def guard_lint():
    r = run(["pixi", "run", "python", "scripts/ptr_lifetime.py"], 600)
    return ("PASS" if r.returncode == 0 else "FAIL"), tail(r.stdout + r.stderr, 300)


guard_typing_linux, guard_typing_mac = G.guard_linux, G.guard_mac


def guard():
    return combine([("lint", guard_lint), ("typing-linux", guard_typing_linux), ("typing-mac", guard_typing_mac)])


MILESTONES = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "M6": m6, "GUARD": guard}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    if not H.set_gui():
        print("GUI: no hidden screen and no Xvfb: the GUI parts will fail", flush=True)
    print(f"GUI runs on {H.GUI_WHERE}", flush=True)
    for name in sys.argv[1:] or list(MILESTONES):
        part = None
        if "." in name:
            name, part = name.split(".", 1)
        f = MILESTONES.get(name)
        if not f:
            print(f"{name}: FAIL  no such milestone")
            continue
        if part:
            g = globals().get(f"{name.lower()}_{part.replace('-', '_')}")
            v, why = g() if g else ("FAIL", "no such part")
        else:
            v, why = f()
        print(f"{name}: {v}  {why}", flush=True)
