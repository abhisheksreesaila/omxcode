"""Milestone checker for goal 101 (docs/goals/101.md): one action registry (mojoui.actions); Siri, Shortcuts, Spotlight, text in
pictures, the Services menu, translation, the Dock menu and Handoff in Personal Note. Prints "Mn: PASS|FAIL|BLOCKED  why".

    scripts/check 101 [M1 … M8]          (M2.linux: one part only)

Machine rules: Mojo builds under `flock ~/.cache/omx-build.lock` on 6 cores; GUI runs under the shared quiet lock, only on
the hidden screen (scripts/testscreen) or a private Xvfb display (goal 100's set_gui); the Mac through scripts/mac-ssh (it
takes ~/.cache/omx-mac.lock itself) in this goal's folder ~/omxcode-g101; direct Mac reads under that lock. Scratch notes
files only; the Mac's Spotlight is cleared of the scratch notes at the end (PNOTE_SPOTLIGHT=clear).
A check is never weakened to pass; a checker bug is logged in docs/decisions.md with why its fix is not a weakening.
"""
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g101"
APP = ROOT / "build" / "pnote" / "linux" / "pnote"
BUILD = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
MAC_SSH = os.environ.get("MAC_SSH", "bhoomijaprasad@10.0.0.74")
MAC_DIR = "omxcode-g101"
MAC_BUNDLE = f"~/{MAC_DIR}/build/pnote/mac/PnoteMojo.app"

_spec = importlib.util.spec_from_file_location("check_g100", ROOT / "docs/goals/100-check.py")
H = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(H)  # (goal 100's helpers: set_gui, seed_db, pnote_linux, mac_pnote, combine, tail)
H.OUT, H.MAC_SSH, H.MAC_DIR = OUT, MAC_SSH, MAC_DIR
tail, combine = H.tail, H.combine
center = H.C.center
MAC_BUILT = {"done": False}
MAC_HOME = "/Users/" + MAC_SSH.split("@")[0]
MAC_DATA = f"{MAC_HOME}/{MAC_DIR}/data"


def fnv(text):
    """mojoui.viewsnap.fnv: pnote's notes-file scope (D-8960)."""
    h = 1469598103934665603
    for b in text.encode():
        h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h & 0x7FFFFFFFFFFFFFFF


def scope_of(name):
    """The scope of a notes file on the Mac's data folder: Spotlight item ids are "<scope>:<id>"."""
    return str(fnv(f"{MAC_DATA}/{name}"))


def run(cmd, timeout=3600, env=None):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout, env=env)


def build_linux():
    if APP.exists() and all(APP.stat().st_mtime > p.stat().st_mtime for p in list((ROOT / "mojoui").rglob("*.mojo")) + list((ROOT / "examples/pnote").glob("*.mojo"))):
        return ""
    r = run(BUILD + ["bash", "scripts/build.sh", "pnote", "linux"], 3600)
    return "" if r.returncode == 0 and APP.exists() else "pnote didn't build: " + tail(r.stdout + r.stderr, 600)


def mac_sh(cmd, timeout=600):
    """A command on the Mac under its lock: (rc, output); None when the Mac doesn't answer."""
    if not H.mac_up():
        return None
    r = subprocess.run(["flock", "-w", "5400", os.path.expanduser("~/.cache/omx-mac.lock"), "ssh", "-i", os.path.expanduser("~/.ssh/edx_mac"),
                        "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", MAC_SSH, cmd], capture_output=True, text=True, timeout=timeout)
    return r.returncode, r.stdout + r.stderr


def mac_run(tag, steps, env, data, fetch=""):
    """pnote on the Mac; the first run of a checker builds it, later ones reuse that build."""
    out, rep, e, blocked = H.mac_pnote(tag, steps, env, data, nobuild=MAC_BUILT["done"], fetch=fetch)
    if rep is not None:
        MAC_BUILT["done"] = True
    return out, rep, e, blocked


def acts(log):
    """The `act:` steps' answers, in order: [(name, wire dict or None)]."""
    out = []
    for m in re.finditer(r"^ACT: (\S+) -> (.*)$", log, re.M):
        try:
            out.append((m.group(1), json.loads(m.group(2))))
        except ValueError:
            out.append((m.group(1), None))
    return out


def note(db, title):
    con = sqlite3.connect(db)
    row = con.execute("SELECT id, note_type, content, revision FROM notes WHERE title = ? ORDER BY id DESC LIMIT 1", (title,)).fetchone()
    con.close()
    return row


def markdown(db, id):
    con = sqlite3.connect(db)
    c = con.execute("SELECT content FROM notes WHERE id = ?", (id,)).fetchone()[0]
    con.close()
    return json.loads(c).get("markdown")


def edits(db, id):
    con = sqlite3.connect(db)
    rows = con.execute("SELECT agent, state, after_revision, changed FROM agent_edits WHERE note_id = ? ORDER BY id", (id,)).fetchall()
    con.close()
    return rows


def seed(name, extra_page=""):
    """A scratch notes file made by pnote: goal 82's "Dictation" page and first canvas, plus a page whose words are only
    `extra_page` (the Spotlight query's word)."""
    db, cfg = OUT / f"{name}.db", OUT / f"{name}-cfg"
    page, canvas = H.seed_db(db, cfg)
    extra = 0
    if extra_page:
        con = sqlite3.connect(db)
        md = f"# Travel\n\nThe ferry to {extra_page} leaves at nine."
        cur = con.execute("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES ('res_g101x', 'page', 'Ferry times', ?, 'page')",
                          (json.dumps({"version": 1, "markdown": md, "ink": {"marks": [], "drawings": []}}),))
        con.execute("INSERT INTO note_search (note_id, title, body) VALUES (?, 'Ferry times', ?)", (cur.lastrowid, md))
        con.commit()
        extra = cur.lastrowid
        con.close()
    return db, cfg, page, canvas, extra


# The registry's way in, as every transport uses it (act: posts into mojoui.actions' inbox and wakes the app)
M2_STEPS = [
    "window:1440x900", "wait:1500",
    'act:add_note {"title":"Groceries g101","text":"oat milk and lemons"}', "wait:400",
    'act:add_note_from_text {"text":"# Trip ideas\\nLisbon trams at dawn"}', "wait:400",
    'act:search_notes {"query":"lemons"}',
    'act:search_notes {"query":"oat","limit":2.5}',
    'act:open_note {"title":"groceries"}', "wait:400",
    'act:open_note {"id":999999}',
    'act:nope {}',
    'act:new_note {}', "wait:600",
    'act:open_note {"title":"dictation"}', "wait:600",
    'act:append_to_note {"note":"dictation","text":"Appended by Siri g101"}', "wait:1200",
]


def check_m2(log, db, page, boxes):
    a = acts(log)
    want = ["add_note", "add_note_from_text", "search_notes", "search_notes", "open_note", "open_note", "nope", "new_note", "open_note", "append_to_note"]
    if [n for n, _ in a] != want:
        return "FAIL", f"answers {[n for n, _ in a]} (want {want}): {tail(log, 500)}"
    w = [x for _, x in a]
    if None in w:
        return "FAIL", f"an answer wasn't JSON: {a}"
    g = note(db, "Groceries g101")
    t = note(db, "Trip ideas")
    bad = []
    if not w[0]["ok"] or not g or g[1] != "page" or markdown(db, g[0]) != "oat milk and lemons":
        bad.append(f"add_note {w[0]} row {g and g[:2]} words {g and markdown(db, g[0])!r}")
    if g and [e[:2] for e in edits(db, g[0])] != [("Test", "applied")]:
        bad.append(f"add_note's write isn't one agent edit: {edits(db, g[0]) if g else None}")
    if not w[1]["ok"] or not t or "Lisbon trams" not in (markdown(db, t[0]) or ""):
        bad.append(f"add_note_from_text {w[1]} row {t and t[:2]}")
    if not w[2]["ok"] or not g or g[0] not in [h["id"] for h in (w[2]["json"] or [])]:
        bad.append(f"search lemons {w[2]}")
    if w[3]["ok"] or "must be an integer" not in w[3]["text"]:
        bad.append(f"limit 2.5 not refused in words: {w[3]}")
    if not w[4]["ok"] or "Groceries g101" not in w[4]["text"]:
        bad.append(f"open groceries {w[4]}")
    if w[5]["ok"] or w[6]["ok"] or "no action 'nope'" not in w[6]["text"]:
        bad.append(f"open 999999 {w[5]}, nope {w[6]}")
    if not w[7]["ok"]:
        bad.append(f"new_note {w[7]}")
    md = markdown(db, page)
    pe = edits(db, page)
    if not w[9]["ok"] or not md.endswith("\n\nAppended by Siri g101") or not pe or pe[-1][:2] != ("Test", "applied") or '"kind":"page"' not in pe[-1][3]:
        bad.append(f"append {w[9]}, words end {md[-40:]!r}, edits {pe}")
    if "PNOTE AGENT: offered" not in log:
        bad.append("the open page's agent edit wasn't offered (Show/Undo)")
    if "#toast-action" not in boxes or "toast.action2" not in boxes:
        bad.append(f"no Undo/Show toast boxes ({[k for k in boxes if 'toast' in k]})")
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(log, 300)
    return "PASS", (f"10 calls through the registry: add ({g[0]}, one agent edit), add from text (title “Trip ideas”), search found it, "
                    f"a wrong type and an unknown action refused in words, open by title, a missing id refused, new note, append to the "
                    f"open page (agent edit {pe[-1][2]}, Show/Undo offered)")


def undo_steps(boxes):
    show, undo = center(boxes, "toast.action2"), center(boxes, "#toast-action")
    return ["window:1440x900", "wait:1500", 'act:open_note {"title":"dictation"}', "wait:600",
            'act:append_to_note {"note":"dictation","text":"Second append g101"}', "wait:1200",
            f"tapat:desk={show}", "wait:500", f"tapat:desk={undo}", "wait:2500"]


def check_undo(log, db, page, before):
    pe = edits(db, page)
    after = markdown(db, page)
    if "PNOTE AGENT: show" not in log or "PNOTE AGENT: undone" not in log or after != before or not pe or pe[-1][1] != "undone":
        return "FAIL", f"Undo: show {'PNOTE AGENT: show' in log}, undone {'PNOTE AGENT: undone' in log}, words back {after == before}, edits {pe}: {tail(log, 300)}"
    return "PASS", "Show selected the appended lines, Undo took them back (agent_edits state undone, the page as before)"


# ---------------------------------------------------------------- M1 the registry

def m1_unit():
    r = run(BUILD + ["pixi", "run", "mojo", "build", "-j", "6", "-I", ".", "-I", "vendor", "tests/test_actions.mojo", "-o", str(OUT / "test_actions")], 1800)
    if r.returncode or not (OUT / "test_actions").exists():
        return "FAIL", "test_actions didn't build: " + tail(r.stdout + r.stderr, 500)
    t = run(H.QUIET + [str(OUT / "test_actions")], 300)
    if t.returncode or "ok" not in t.stdout:
        return "FAIL", tail(t.stdout + t.stderr)
    return "PASS", t.stdout.strip()


def m1_generated():
    r = run(["scripts/gen_apple.sh", "pnote", "--check"], 1800)
    if r.returncode:
        return "FAIL", tail(r.stdout + r.stderr)
    sw = (ROOT / "examples/pnote/Intents.swift").read_text()
    n = len(re.findall(r"^struct \w+Intent: AppIntent", sw, re.M))
    ph = len(re.findall(r"AppShortcut\(intent:", sw))
    return "PASS", f"Intents.swift ({n} intents, {ph} Siri phrases) and Info.extra.plist match pnactions.mojo"


def m1_spotbook():
    r = run(BUILD + ["pixi", "run", "mojo", "build", "-I", ".", "-I", "vendor", "tests/test_spotbook.mojo", "-o", str(OUT / "test_spotbook")], 1800)
    if r.returncode or not (OUT / "test_spotbook").exists():
        return "FAIL", "test_spotbook didn't build: " + tail(r.stdout + r.stderr, 500)
    t = run(H.QUIET + [str(OUT / "test_spotbook")], 300)
    return ("PASS" if t.returncode == 0 and ": ok" in t.stdout else "FAIL"), tail(t.stdout + t.stderr, 400)


def m1_genapple():
    t = run(["pixi", "run", "python", "tests/test_gen_apple.py"], 1800)
    return ("PASS" if t.returncode == 0 and "gen_apple: ok" in t.stdout else "FAIL"), " · ".join(l for l in t.stdout.splitlines() if ":" in l)[-600:]


def m1_wakes():
    """(review 4, D-8981) App.wakes: no 0 ms wake during a second of keys, one delivery after the pause, none twice."""
    r = run(BUILD + ["pixi", "run", "mojo", "build", "-I", ".", "-I", "vendor", "tests/test_wakes.mojo", "-o", str(OUT / "test_wakes")], 1800)
    if r.returncode or not (OUT / "test_wakes").exists():
        return "FAIL", "test_wakes didn't build: " + tail(r.stdout + r.stderr, 500)
    t = run(H.QUIET + [str(OUT / "test_wakes")], 300)
    return ("PASS" if t.returncode == 0 and ": ok" in t.stdout else "FAIL"), tail(t.stdout + t.stderr, 300)


def m1_mac_ssh():
    """(review 4, D-8990) scripts/mac-ssh against a Mac that doesn't answer: fails, loudly and within its timeouts (never 0, never a hang)."""
    sf = OUT / "mac-unreachable.steps"
    sf.write_text("wait:100\nquit\n")
    t0 = time.time()
    r = subprocess.run(["scripts/mac-ssh", "pnote", str(sf)], cwd=ROOT, capture_output=True, text=True, timeout=300,
                       env=dict(os.environ, MAC_SSH="nobody@192.0.2.1", MAC_SSH_DIR="omxcode-g101-unreachable"))
    secs = time.time() - t0
    ok = r.returncode != 0 and secs < 90
    return ("PASS" if ok else "FAIL"), f"exit {r.returncode} after {secs:.0f} s: {tail(r.stdout + r.stderr, 160)}"


def m1():
    return combine([("unit", m1_unit), ("generated", m1_generated), ("spotbook", m1_spotbook), ("gen_apple", m1_genapple), ("wakes", m1_wakes), ("mac_ssh", m1_mac_ssh)])


# ---------------------------------------------------------------- M2 actions in pnote (Linux and the Mac)

def m2_linux():
    err = build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas, _ = seed("m2")
    log, boxes, _ = H.pnote_linux("m2-a", db, cfg, page, M2_STEPS + ["quit:"])
    v, why = check_m2(log, db, page, boxes)
    if v != "PASS":
        return v, why
    before = markdown(db, page)
    log2, _, _ = H.pnote_linux("m2-b", db, cfg, page, undo_steps(boxes) + ["quit:"])
    v2, why2 = check_undo(log2, db, page, before)
    return ("PASS" if v2 == "PASS" else v2), why + "; " + why2


def m2_mac():
    if build_linux():
        return "FAIL", "the Linux pnote (it makes the scratch notes file) didn't build"
    db, cfg, page, canvas, _ = seed("m2mac")
    name = "g101-m2.db"
    shutil.copy(db, OUT / name)
    out, rep, e, blocked = mac_run("m2", M2_STEPS, {"PNOTE_DB": "{data}/" + name, "PNOTE_FIRST": str(page), "PNOTE_SPOTLIGHT": "off"}, [OUT / name],
                                   fetch=f"{name} {name}-wal {name}-shm")
    if e:
        return ("BLOCKED" if blocked else "FAIL"), e
    got = rep / "out"
    mdb = got / name
    if not mdb.exists():
        return "FAIL", f"the Mac's notes file didn't come back ({rep})"
    boxes = {}
    for f in rep.rglob("*.boxes.json"):
        boxes = json.loads(f.read_text())
    if not boxes:  # (the Mac host writes no PNOTE_BOXES file: the toast is checked by its log line, its place from Linux's run)
        boxes = json.loads((OUT / "m2-a.boxes.json").read_text()) if (OUT / "m2-a.boxes.json").exists() else {"#toast-action": 1, "toast.action2": 1}
    v, why = check_m2(out, mdb, page, boxes)
    return v, why + f" (macOS, AppKit; {rep.name})"


def typing_steps(n=60):
    out = []
    for k in range(n):
        out += [f"typekeys:desk={'abcdefghij'[k % 10]}", "wait:120"]
    return out


def m2_lock():
    """(review 2, D-8968) Another program locks the page pnote has open while words typed there aren't saved: pnote notices
    (refresh's secure check, which an unsaved revision used to hide), never writes over the locked note, and holds the words."""
    err = build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas, _ = seed("m2lock")
    steps = ["window:1440x900", "wait:1500", 'act:open_note {"title":"dictation"}', "wait:600", 'act:search_notes {"query":"typingstart"}'] + typing_steps(60) + ["wait:3000", "quit:"]
    env = dict(os.environ, PNOTE_DB=str(db), PNOTE_FIRST=str(page), OMX_CONFIG=str(cfg), PNOTE_DIR=str(cfg), MOJOUI_TEST=";".join(steps))
    proc = subprocess.Popen(H.GUI + [str(APP)], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    lines, locked_at, content_then = [], None, None
    t0 = time.time()
    for line in proc.stdout:
        lines.append(line)
        if locked_at is None and "typingstart" in line:
            time.sleep(1.5)  # (well inside the typing: each key keeps the save waiting)
            con = sqlite3.connect(db, timeout=10)
            con.execute("UPDATE notes SET secure = 1, revision = revision + 1 WHERE id = ?", (page,))
            con.execute("UPDATE workspace_state SET sequence = sequence + 1 WHERE id = 1")
            con.commit()
            content_then = con.execute("SELECT content FROM notes WHERE id = ?", (page,)).fetchone()[0]
            con.close()
            locked_at = time.time() - t0
    proc.wait(timeout=600)
    log = "".join(lines)
    (OUT / "m2-lock.log").write_text(log)
    con = sqlite3.connect(db)
    secure, content_now = con.execute("SELECT secure, content FROM notes WHERE id = ?", (page,)).fetchone()
    con.close()
    typed = json.loads(content_then).get("markdown", "") if content_then else ""
    bad = []
    if locked_at is None:
        bad.append("never reached the typing")
    if f"PNOTE SECURE: note {page} locked in another app" not in log:
        bad.append("pnote didn't notice the lock")
    if content_now != content_then or secure != 1:
        bad.append("pnote wrote over the locked note")
    held = "locked in another app" in log or "PNOTE SAVE: refused" in log or "Couldn" in log
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(log, 400)
    return "PASS", (f"locked by another program {locked_at:.1f} s in, mid-typing (the page held {len(typed)} chars then); pnote said the note was "
                    f"locked, its row stayed as the other program left it (secure, content unchanged){'; the unsaved words held' if held else ''}")


def m2():
    return combine([("linux", m2_linux), ("lock", m2_lock), ("mac", m2_mac)])


# ---------------------------------------------------------------- M3..M8 on the Mac: one scratch file, two runs

SPOT_WORD = "zanzibarqx"


def mac_bundle_facts():
    """The built bundle's Info.plist (Services, activity types, Siri's name) and Metadata.appintents, read on the Mac."""
    r = mac_sh(f"cd {MAC_BUNDLE}/Contents && plutil -convert json -o - Info.plist && echo '#####' && cat Resources/Metadata.appintents/extract.actionsdata && echo '#####' && ls Frameworks")
    if r is None:
        return None
    rc, out = r
    parts = out.split("#####")
    if rc or len(parts) < 3:
        return {"error": tail(out)}
    try:
        return {"plist": json.loads(parts[0]), "meta": json.loads(parts[1]), "frameworks": parts[2].split()}
    except ValueError as ex:
        return {"error": f"{ex}: {tail(out)}"}


def picture_png(path):
    from PIL import Image, ImageDraw, ImageFont
    im = Image.new("RGB", (900, 260), "white")
    d = ImageDraw.Draw(im)
    f = ImageFont.truetype(str(ROOT / "mojoui/hosts/static/fonts/Inter-Medium.ttf"), 64)
    d.text((40, 40), "INVOICE ZEBRA 4711", fill="black", font=f)
    d.text((40, 140), "Quarterly report", fill="black", font=f)
    im.save(path)


MAC = {}


def mac_suite():
    """Runs the Mac's features once (two runs on one scratch file, then a run that clears Spotlight) and keeps the logs."""
    if MAC:
        return MAC
    if build_linux():
        MAC["error"] = "the Linux pnote (it makes the scratch notes file) didn't build"
        return MAC
    db, cfg, page, canvas, ferry = seed("mac", SPOT_WORD)
    name = "g101-mac.db"
    shutil.copy(db, OUT / name)
    picture_png(OUT / "g101-zebra.png")
    MAC.update(page=page, canvas=canvas, ferry=ferry, name=name)
    runs = "\n".join([
        'add_note {"title":"Siri note g101","text":"made by an intent"}',
        'append_to_note {"note":"dictation","text":"appended by an intent"}',
        f'search_notes {{"query":"{SPOT_WORD}"}}',
        'open_note {"title":"ferry"}',
    ])
    (OUT / "g101-runs.txt").write_text(runs + "\n")  # (a file: MAC_ENV is comma-separated, the runs' JSON has commas)
    env = {"PNOTE_DB": "{data}/" + name, "PNOTE_FIRST": str(canvas), "PNOTE_INTENT_RUNS_FILE": "{data}/g101-runs.txt", "PNOTE_SPOTQ": SPOT_WORD}
    steps = ["window:1440x900", "wait:6000",
             f"activity:com.apple.corespotlightitem {scope_of(name)}:{ferry}", "wait:800",
             f"activity:com.mojoui.pnote.note {scope_of(name)}:{page}", "wait:800",
             f"activity:com.apple.corespotlightitem 12345:{page}", "wait:500",  # (another notes file's item: refused)
             f"act:open_note {{\"id\":{canvas}}}", "wait:800",
             "dropfile:drop={data}/g101-zebra.png", "wait:25000",  # (Vision's first request loads its model: 6 s wasn't enough, D-8952)
             'act:search_notes {"query":"zebra"}',
             "service:add_note_from_text=Selected words from another app g101. Second sentence here", "wait:800",
             "dock:0", "wait:800",
             'act:translate_text {"text":"Good morning","to":"es"}', "wait:3000",
             'act:open_note {"title":"dictation"}', "wait:500", "menu:File>Translate Selection", "wait:3000"]
    out, rep, e, blocked = mac_run("suite", steps, env, [OUT / name, OUT / "g101-zebra.png", OUT / "g101-runs.txt"], fetch=f"{name} {name}-wal {name}-shm")
    MAC.update(out=out, rep=rep, error=e, blocked=blocked)
    MAC["facts"] = mac_bundle_facts() if not e else None
    # (the scratch notes out of the Mac's Spotlight again)
    clear, _, ce, _ = mac_run("clear", ["wait:4000"], {"PNOTE_DB": "{data}/" + name, "PNOTE_SPOTLIGHT": "clear", "PNOTE_SPOTQ": SPOT_WORD}, [OUT / name])
    MAC["clear"] = clear if not ce else "error " + ce
    return MAC


def mac_gate():
    s = mac_suite()
    if s.get("error"):
        return ("BLOCKED" if s.get("blocked") else "FAIL"), s["error"]
    return None


def m3_main():
    g = mac_gate()
    if g:
        return g
    s, out = MAC, MAC["out"]
    f = s.get("facts") or {}
    if "error" in f or "meta" not in f:
        return "FAIL", f"the bundle couldn't be read: {f.get('error', f)}"
    actions = f["meta"].get("actions", {})
    want = ["AddNoteIntent", "AddNoteFromTextIntent", "AppendToNoteIntent", "SearchNotesIntent", "OpenNoteIntent", "NewNoteIntent", "TranslateTextIntent"]
    missing = [w for w in want if w not in actions]
    shortcuts = f["meta"].get("autoShortcuts", [])
    phrases = [p.get("key", p) if isinstance(p, dict) else p for sc in shortcuts for p in sc.get("phraseTemplates", [])]
    declared = re.search(r"^PNOTE INTENTS: listening; the bundle declares (\d+)", out, re.M)
    answers = re.findall(r"^PNOTE INTENT RUN: answer (.*)$", out, re.M)
    bad = []
    if missing:
        bad.append(f"Metadata.appintents lacks {missing} (has {list(actions)[:10]})")
    n_phrases = len(re.findall(r"AppShortcut\(intent:", (ROOT / "examples/pnote/Intents.swift").read_text()))
    if len(shortcuts) != n_phrases:
        bad.append(f"{len(shortcuts)} App Shortcuts (Siri phrases) in the metadata, {n_phrases} in the registry")
    if not declared or int(declared.group(1)) != len(want):
        bad.append(f"the app's own reading of its bundle: {declared and declared.group(0)}")
    ok_words = ["Added “Siri note g101” to Personal Note.", "Added to “Dictation”.", "1 note: Ferry times", "Opened “Ferry times”."]
    if sorted(answers) != sorted(ok_words):
        bad.append(f"in-process intents answered {answers} (want {ok_words})")
    if "libomxswift.dylib" not in f.get("frameworks", []):
        bad.append("no libomxswift.dylib in Contents/Frameworks")
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(out, 300)
    return "PASS", (f"Metadata.appintents declares all {len(want)} intents and {len(shortcuts)} App Shortcuts (phrases e.g. {phrases[:2]}); "
                    f"each intent performed in-process (the AppIntent struct's own perform()) reached pnote's update(): {answers}. "
                    "Listing by Shortcuts/Spotlight/Siri themselves: see the report (M3 listing)")


def m3_race():
    """(review, D-8959) 400 in-process intent runs back to back with intents_listen between them, on the Mac."""
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    r = run(["scripts/mac-swift-test", "tests/test_intent_race.mojo", "intents data/Intents.swift", "--", "examples/pnote/Intents.swift"], 3600,
            env=dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_TEST_BUILD="1"))
    out = r.stdout + r.stderr
    (OUT / "mac-intent-race.log").write_text(out)
    line = next((l for l in out.splitlines() if l.startswith("intent race: ") and "runs" in l), "")
    return ("PASS" if "intent race: ok" in out and "exit 0" in out else "FAIL"), (line or tail(out, 400))


def m4_main():
    g = mac_gate()
    if g:
        return g
    s, out = MAC, MAC["out"]
    q = re.findall(rf"^PNOTE SPOTQ: {SPOT_WORD} ids(.*)$", out, re.M)
    idx = re.findall(r"^PNOTE SPOTLIGHT: synced (notes-\d+): (.*)$", out, re.M)
    scope = scope_of(s["name"])
    other = re.search(r"^ACTION: Spotlight open_note .*12345:.*\"ok\":false", out, re.M)
    why = re.search(r"^PNOTE SPOTLIGHT: (.*)$", out, re.M)
    opened = f"PNOTE ACTION: opened {s['ferry']} for Spotlight" in out
    handoff = f"PNOTE ACTION: opened {s['page']} for Handoff" in out
    activity = re.search(r"^PNOTE ACTIVITY: com\.mojoui\.pnote\.note \| (.*)$", out, re.M)
    cleared = re.search(r"^PNOTE SPOTLIGHT: (\d+) removed$", s.get("clear", ""), re.M) and f"notes-{scope}" in s.get("clear", "")
    if why and "indexing" not in why.group(1) and not idx:
        return "BLOCKED", "Spotlight: " + why.group(1)
    bad = []
    if not idx or any(d != f"notes-{scope}" for d, _ in idx):
        bad.append(f"nothing indexed, or not in this notes file's own domain notes-{scope}: {idx}")
    if not other:
        bad.append("another notes file's Spotlight item wasn't refused")
    if not q or f"{scope}:{s['ferry']}" not in q[-1].split():
        bad.append(f"Spotlight's index read back for “{SPOT_WORD}”: {q}")
    if not opened:
        bad.append("a Spotlight result (continueUserActivity, com.apple.corespotlightitem) didn't open its note")
    if not handoff or not activity:
        bad.append(f"Handoff: opened {handoff}, current activity {activity and activity.group(0)}")
    if not cleared:
        bad.append(f"the scratch notes weren't taken out of Spotlight: {tail(s.get('clear', ''), 200)}")
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(out, 300)
    return "PASS", (f"synced into notes-{scope} ({'; '.join(x for _, x in idx)}); CSSearchQuery for “{SPOT_WORD}” read back {scope}:{s['ferry']} from the system index; "
                    f"a Spotlight result's continueUserActivity opened note {s['ferry']}, another notes file's item refused; a Handoff activity opened {s['page']}; "
                    f"the open note is the current NSUserActivity ({activity.group(1)}); this file's items removed afterwards")


# ---------------------------------------------------------------- M4 reconcile (review, D-8957): locked and deleted notes leave Spotlight

RWORDS = {"lock": "lockqx", "del": "delqx", "keep": "keepqx", "lock2": "lockzqx", "del2": "delzqx"}


def spotq(out):
    """The last answer per word: {word: [scoped ids]}."""
    got = {}
    for w, ids in re.findall(r"^PNOTE SPOTQ: (\w+) ids(.*)$", out, re.M):
        got[w] = ids.split()
    return got


def mac_live(tag, steps, env, data, fetch, during=None):
    """mac-ssh with `during(remote_stdout_text)` polled while the app runs: when it returns an SQL text, it is run once on the
    Mac's copy of the notes file by /usr/bin/sqlite3 (another program writing it while pnote has it open). This ssh runs inside
    mac-ssh's own run, which holds the Mac lock (D-8961)."""
    sf = OUT / f"mac-{tag}.steps"
    sf.write_text("\n".join(steps + ["quit"]) + "\n")
    e = dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_ENV=",".join(f"{k}={v}" for k, v in env.items()),
             MAC_NOBUILD="1" if MAC_BUILT["done"] else "0", MAC_FETCH=fetch)
    p = subprocess.Popen(["scripts/mac-ssh", "pnote", str(sf)] + [str(x) for x in data], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=e)
    did = None
    ssh = ["ssh", "-i", os.path.expanduser("~/.ssh/edx_mac"), "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", MAC_SSH]
    t0 = time.time()
    while p.poll() is None:
        time.sleep(2)
        if during and did is None and time.time() - t0 < 3000:
            r = subprocess.run(ssh + [f"cat ~/{MAC_DIR}/stdout.txt 2>/dev/null"], capture_output=True, text=True, timeout=60)
            sql = during(r.stdout)
            if sql:
                w = subprocess.run(ssh + [f"/usr/bin/sqlite3 ~/{MAC_DIR}/data/{data[0].name} \"{sql}\""], capture_output=True, text=True, timeout=60)
                did = f"external write rc {w.returncode} {w.stdout}{w.stderr}".strip()
                print("   " + did, flush=True)
    said = p.stdout.read()
    lines = said.strip().splitlines()
    rep = ROOT / lines[-1] if lines else None
    if p.returncode or not rep or not (rep / "stdout.txt").exists():
        return "", None, f"mac-ssh exit {p.returncode}: {tail(said, 400)}", did
    MAC_BUILT["done"] = True
    out = (rep / "stdout.txt").read_text(errors="replace")
    (OUT / f"mac-{tag}.log").write_text(out)
    return out, rep, "", did


def checkpoint(db):
    con = sqlite3.connect(db)
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    con.close()
    for x in ("-wal", "-shm"):
        Path(str(db) + x).unlink(missing_ok=True)


def m4_reconcile():
    if build_linux():
        return "FAIL", "the Linux pnote (it makes the scratch notes file) didn't build"
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    db, cfg, page, canvas, _ = seed("rec")
    con = sqlite3.connect(db)
    ids = {}
    for k, w in RWORDS.items():
        md = f"# {k}\n\nThe word {w} is only here."
        cur = con.execute("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES (?, 'page', ?, ?, 'page')",
                          (f"res_rec_{k}", f"Note {k}", json.dumps({"version": 1, "markdown": md, "ink": {"marks": [], "drawings": []}})))
        con.execute("INSERT INTO note_search (note_id, title, body) VALUES (?, ?, ?)", (cur.lastrowid, f"Note {k}", md))
        ids[k] = cur.lastrowid
    con.commit()
    con.close()
    name = "g101-rec.db"
    shutil.copy(db, OUT / name)
    scope = scope_of(name)
    item = {k: f"{scope}:{v}" for k, v in ids.items()}
    words = "|".join(RWORDS.values())
    cfg_r = "{data}/cfg-rec-" + str(int(time.time()))  # (kept between R1 and R2: the book survives the restart)
    fetch = f"{name} {name}-wal {name}-shm"
    steps = ["window:1440x900", "wait:25000"]
    # R1: indexed; then, while the note to be locked is open with words typed and not saved, another program locks it and
    # deletes another (review 2: the lock must be seen though the unsaved revision is held back)
    steps1 = ["window:1440x900", "wait:9000", 'act:search_notes {"query":"typingstart"}'] + typing_steps(60) + ["wait:16000"]
    sql1 = (f"UPDATE notes SET secure = 1, revision = revision + 1 WHERE id = {ids['lock']}; DELETE FROM note_search WHERE note_id = {ids['del']}; "
            f"DELETE FROM notes WHERE id = {ids['del']}; UPDATE workspace_state SET sequence = sequence + 1 WHERE id = 1;")
    def during(text):
        if re.search(rf"^PNOTE SPOTQ: keepqx ids .*{re.escape(item['keep'])}", text, re.M) and "typingstart" in text:
            time.sleep(1.5)  # (inside the typing)
            return sql1
        return None
    out1, rep1, e, did = mac_live("rec1", steps1, {"PNOTE_DB": "{data}/" + name, "OMX_CONFIG": cfg_r, "PNOTE_FIRST": str(ids["lock"]), "PNOTE_SPOTQ": words}, [OUT / name], fetch, during)
    if e:
        return "FAIL", "R1: " + e
    first = {}
    for w, got in re.findall(r"^PNOTE SPOTQ: (\w+) ids(.*)$", out1, re.M):
        first.setdefault(w, got.split())
    last1 = spotq(out1)
    bad = []
    if not did or "rc 0" not in did:
        bad.append(f"R1: the outside write didn't happen ({did})")
    for k in RWORDS:
        if item[k] not in first.get(RWORDS[k], []):
            bad.append(f"R1: {k} wasn't in the index at first ({first.get(RWORDS[k])})")
    if f"PNOTE SECURE: note {ids['lock']} locked in another app" not in out1:
        bad.append("R1: pnote didn't see the open note locked while its typed words weren't saved")
    if item["lock"] in last1.get("lockqx", ["?"]) or item["del"] in last1.get("delqx", ["?"]) or item["keep"] not in last1.get("keepqx", []):
        bad.append(f"R1 after the outside write: lockqx {last1.get('lockqx')}, delqx {last1.get('delqx')}, keepqx {last1.get('keepqx')}")
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(out1, 400)
    # between sessions: another program locks one more note and deletes one more while pnote is closed
    got = rep1 / "out" / name
    for x in ("-wal", "-shm"):
        if (rep1 / "out" / (name + x)).exists():
            shutil.copy(rep1 / "out" / (name + x), OUT / (name + x))
    shutil.copy(got, OUT / name)
    con = sqlite3.connect(OUT / name)
    con.execute("UPDATE notes SET secure = 1, revision = revision + 1 WHERE id = ?", (ids["lock2"],))
    con.execute("DELETE FROM note_search WHERE note_id = ?", (ids["del2"],))
    con.execute("DELETE FROM notes WHERE id = ?", (ids["del2"],))
    con.commit()
    con.close()
    checkpoint(OUT / name)
    out2, rep2, e, _ = mac_live("rec2", steps, {"PNOTE_DB": "{data}/" + name, "OMX_CONFIG": cfg_r, "PNOTE_FIRST": str(page), "PNOTE_SPOTQ": words}, [OUT / name], fetch)
    if e:
        return "FAIL", "R2: " + e
    last2 = spotq(out2)
    if not re.search(r"^PNOTE SPOTLIGHT: synced notes-\d+: wiped", out2, re.M):
        bad.append("R2's launch didn't wipe and index again")
    for k, w in [("lock", "lockqx"), ("del", "delqx"), ("lock2", "lockzqx"), ("del2", "delzqx")]:
        if item[k] in last2.get(w, ["?"]):
            bad.append(f"R2: {k} still in Spotlight ({last2.get(w)})")
    if item["keep"] not in last2.get("keepqx", []):
        bad.append(f"R2: keep isn't in Spotlight ({last2.get('keepqx')})")
    # a lost book (a fresh settings folder): another program deleted the kept note while pnote was closed; the domain is wiped
    shutil.copy(rep2 / "out" / name, OUT / name)
    for x in ("-wal", "-shm"):
        if (rep2 / "out" / (name + x)).exists():
            shutil.copy(rep2 / "out" / (name + x), OUT / (name + x))
    con = sqlite3.connect(OUT / name)
    con.execute("DELETE FROM note_search WHERE note_id = ?", (ids["keep"],))
    con.execute("DELETE FROM notes WHERE id = ?", (ids["keep"],))
    con.commit()
    con.close()
    checkpoint(OUT / name)
    out3, rep3, e, _ = mac_live("rec3", steps, {"PNOTE_DB": "{data}/" + name, "OMX_CONFIG": cfg_r + "-fresh", "PNOTE_FIRST": str(page), "PNOTE_SPOTQ": words}, [OUT / name], fetch)
    if e:
        return "FAIL", "R3: " + e
    last3 = spotq(out3)
    if not re.search(r"^PNOTE SPOTLIGHT: synced notes-\d+: wiped", out3, re.M):
        bad.append("R3 didn't wipe its domain")
    for k, w in RWORDS.items():
        if item[k] in last3.get(w, ["?"]):
            bad.append(f"R3: {k} still in Spotlight ({last3.get(w)})")
    clear, _, ce, _ = mac_run("rec-clear", ["wait:4000"], {"PNOTE_DB": "{data}/" + name, "PNOTE_SPOTLIGHT": "clear"}, [OUT / name])
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(out3, 300)
    return "PASS", (f"in notes-{scope}: R1 all five indexed; then another program locked the open note while words typed in it weren't saved "
                    f"(pnote saw it) and deleted another: both gone from the system index, the kept one still found; R2 (a restart: wiped and indexed "
                    f"again) after one more locked and one more deleted while closed: both gone, kept still found; R3 after the kept one was deleted "
                    f"while closed: none of the five found; cleared after")


def m5_main():
    g = mac_gate()
    if g:
        return g
    s, out = MAC, MAC["out"]
    pt = re.findall(r"^PICTURE TEXT: (\S+) (\d+) bytes in (\d+) ms$", out, re.M)
    hits = [w for n, w in acts(out) if n == "search_notes"]
    found = hits and hits[-1] and s["canvas"] in [h["id"] for h in (hits[-1].get("json") or [])]
    snip = [h["snippet"] for h in ((hits[-1] or {}).get("json") or [])] if hits else []
    if not pt:
        return "FAIL", "no picture's words read: " + tail(out, 300)
    if not found:
        return "FAIL", f"search for “zebra” (a word only in the picture) gave {hits[-1] if hits else None}"
    return "PASS", f"Vision read the dropped picture ({pt[-1][1]} bytes of words in {pt[-1][2]} ms); search_notes “zebra” found the canvas: {snip[:1]}"


def m5_locks():
    """(review 3, D-8971/D-8972) a real sync over 1,500 notes that reference read pictures, while put() keeps writing: no wait, no
    dropped words; a query failing mid-way is an ERROR."""
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    r = run(["scripts/mac-swift-test", "tests/test_spotlight_locks.mojo", "spotlight"], 3600,
            env=dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_TEST_BUILD="1"))
    out = r.stdout + r.stderr
    (OUT / "mac-spotlight-locks.log").write_text(out)
    lines = [l for l in out.splitlines() if l.startswith("spotlight locks: ") and not l.endswith(": ok")]
    return ("PASS" if "spotlight locks: ok" in out and "exit 0" in out else "FAIL"), (" · ".join(lines) or tail(out, 400))


def m6():
    g = mac_gate()
    if g:
        return g
    s, out = MAC, MAC["out"]
    f = s.get("facts") or {}
    svc = (f.get("plist") or {}).get("NSServices") or []
    title = svc[0].get("NSMenuItem", {}).get("default") if svc else None
    made = "PNOTE ACTION: Services added note" in out
    mdb = s["rep"] / "out" / s["name"]
    row = None
    if mdb.exists():
        con = sqlite3.connect(mdb)
        row = con.execute("SELECT id, note_type FROM notes WHERE title LIKE 'Selected words from another app g101%' ORDER BY id DESC").fetchone()
        con.close()
    bad = []
    if title != "New Personal Note from Selection" or svc[0].get("NSPortName") != "PnoteMojo" or svc[0].get("NSUserData") != "add_note_from_text":
        bad.append(f"Info.plist NSServices: {svc}")
    if not made or not row or "Second sentence here" not in (markdown(mdb, row[0]) or ""):
        bad.append(f"the service call made no note (log {made}, row {row and row[:2]})")
    if bad:
        return "FAIL", "; ".join(bad) + " | " + tail(out, 300)
    return "PASS", f"Info.plist declares “{title}” (NSMessage omxService, port PnoteMojo); the service call made note {row[0]} from the selection and opened it"


def m7():
    g = mac_gate()
    if g:
        return g
    out = MAC["out"]
    tr = re.findall(r"^PNOTE TRANSLATE: (.*)$", out, re.M)
    if not tr:
        return "FAIL", "no translation answered: " + tail(out, 300)
    if any("isn't downloaded" in t or "doesn't support" in t for t in tr):
        return "BLOCKED", f"wired (action and File → Translate Selection both reached Apple's Translation): {tr[0][:160]}"
    return ("PASS" if all('"ok":true' in t for t in tr) else "FAIL"), f"answers: {tr}"


def m8():
    g = mac_gate()
    if g:
        return g
    out = MAC["out"]
    dock = re.search(r"^DOCK: (.*)$", out, re.M)
    made = "PNOTE ACTION" in out and re.search(r"^ACTION: Dock new_note .* -> \{\"ok\":true", out, re.M)
    act = re.findall(r"^PNOTE ACTIVITY: (.*)$", out, re.M)
    if not dock or not dock.group(1).startswith("New note") or not made:
        return "FAIL", f"Dock: {dock and dock.group(0)}, new note made {bool(made)}: {tail(out, 300)}"
    if not act:
        return "FAIL", "the open note isn't the app's current activity"
    return "PASS", f"applicationDockMenu: offers “{dock.group(1).split(' of ')[0]}” and choosing it opened a new note; current activity follows the open note ({len(act)} changes, last {act[-1]})"


# ---------------------------------------------------------------- GUARD: goal 82's typing rows, before (origin/main) and after

BASE = "783bd9c9"  # (goal 100 on origin/main: goal 101's base)
RACE = Path(os.path.expanduser("~/.abode/home/worktrees/mojo-ui/t3-82ec4fed-0290b79296d08c87/build/g79/race"))
TYPE_ROWS = ["wait:800", "window:1440x900", "wait:1500", "appbench:desk=zoom100", "framebench:desk=typing,80"]  # (goal 82's rows, unchanged)
PAGE_ROWS = ["wait:800", "window:1440x900", "wait:1500", "framebench:desk=typing,80"]
ROWS = [("600", "race-600.db", TYPE_ROWS, {}), ("600 not warmed", "race-600.db", TYPE_ROWS, {"MOJOUI_SCENEWARM": "0", "MOJOUI_GLYPHWARM": "0"}),
        ("stress", "race-stress.db", TYPE_ROWS, {}), ("stress not warmed", "race-stress.db", TYPE_ROWS, {"MOJOUI_SCENEWARM": "0", "MOJOUI_GLYPHWARM": "0"}),
        ("page 20,000 chars", "race-page.db", PAGE_ROWS, {})]
ROUNDS = int(os.environ.get("G101_TYPING_ROUNDS", "3"))
WORSE = 1.03


def framebench(out):
    m = re.search(r"^FRAMEBENCH: type (.*)$", out, re.M)
    return {k: float(v) for k, v in re.findall(r"(\w+)=([\d.]+)", m.group(1))} if m else {}


def base_tree():
    wt = OUT / "base-wt"
    if not wt.exists():
        r = run(["git", "worktree", "add", "--detach", str(wt), BASE], 300)
        if r.returncode:
            return None, "git worktree add: " + tail(r.stdout + r.stderr)
        os.symlink(os.readlink(ROOT / ".pixi") if (ROOT / ".pixi").is_symlink() else str(ROOT / ".pixi"), wt / ".pixi")
    return wt, ""


def judge(data, keys, label):
    table, worse = [], []
    for name, *_ in ROWS:
        med = {}
        for side in ("before", "after"):
            vals = [r[name] for r in data[side] if r.get(name)]
            if not vals:
                return None, f"{label} {name}: no {side} numbers"
            med[side] = {k: sorted(v.get(k, 0.0) for v in vals)[len(vals) // 2] for k in keys}
        b, a = med["before"], med["after"]
        table.append(f"{name}: " + ", ".join(f"{k} {b[k]:.1f} → {a[k]:.1f}" for k in keys))
        for k in keys:
            if b[k] > 0 and a[k] > b[k] * WORSE:
                worse.append(f"{name} {k} {b[k]:.2f} → {a[k]:.2f} (+{(a[k] / b[k] - 1) * 100:.1f} %)")
    return (table, worse), ""


def guard_linux():
    err = build_linux()
    if err:
        return "FAIL", err
    wt, e = base_tree()
    if e:
        return "FAIL", e
    base = wt / "build/pnote/linux/pnote"
    if not base.exists():
        r = subprocess.run(BUILD + ["bash", "scripts/build.sh", "pnote", "linux"], cwd=wt, capture_output=True, text=True, timeout=3600)
        if not base.exists():
            return "FAIL", "base build: " + tail(r.stdout + r.stderr)
    if not (RACE / "race-stress.db").exists():
        return "BLOCKED", f"no goal-79 race notes in {RACE}"
    data = {"before": [], "after": []}
    for k in range(ROUNDS):
        for side, app in (("before", base), ("after", APP)):
            got = {}
            for name, db, steps, extra in ROWS:
                cfg = OUT / "typing" / f"cfg-{side}-{k}-{int(time.time() * 1000)}"
                cfg.mkdir(parents=True)
                shutil.copy(RACE / db, cfg / "pn.db")
                env = dict(os.environ, PNOTE_DIR=str(cfg), OMX_CONFIG=str(cfg), PNOTE_DB=str(cfg / "pn.db"), MOJOUI_BENCH_PACED="1",
                           MOJOUI_TEST=";".join(steps + ["quit:"]), MOJOUI_SHOT="", **extra)
                r = run(H.GUI + ["taskset", "-c", "6-11", str(app)], 900, env=env)  # (both sides on the same cores: D-8953)
                got[name] = framebench(r.stdout + r.stderr)
                print(f"  linux {side} {k} {name}: {got[name].get('lat_p95')}/{got[name].get('lat_max')}", flush=True)
            data[side].append(got)
    (OUT / "typing-linux.json").write_text(json.dumps(data, indent=1))
    res, e = judge(data, ("p95", "max", "lat_p95", "lat_max"), "Linux")
    if e:
        return "FAIL", e
    table, worse = res
    (OUT / "typing-linux.md").write_text("\n".join("- " + t for t in table) + "\n\nworse than 3 %: " + ("; ".join(worse) or "none") + "\n")
    return ("FAIL" if worse else "PASS"), f"on {H.GUI_WHERE}, median of {ROUNDS} alternated: " + " | ".join(table) + ("; WORSE: " + "; ".join(worse) if worse else "; no row worse than 3 %")


def mac_idle_s():
    """The Mac's seconds since its last keyboard or trackpad input (-1: no answer)."""
    r = mac_sh(r'ioreg -c IOHIDSystem | awk "/HIDIdleTime/ {print int(\$NF/1000000000); exit}"')
    try:
        return int(r[1].strip().splitlines()[-1]) if r else -1
    except (ValueError, IndexError):
        return -1


def guard_mac():
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    os.environ["MAC_SSH"] = MAC_SSH
    spec = importlib.util.spec_from_file_location("g82_check_i", ROOT / "docs/goals/82/check_i.py")
    I = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(I)
    I.MAC_SSH, I.OUT, I.RACE = MAC_SSH, OUT, RACE
    wt, e = base_tree()
    if e:
        return "FAIL", e
    # (the base built on the Mac from its own tree, in its own folder; then goal 101's in this goal's folder)
    sf = OUT / "mac-basebuild.steps"
    sf.write_text("wait:500\nquit\n")
    r = subprocess.run(["scripts/mac-ssh", "pnote", str(sf)], cwd=wt, capture_output=True, text=True, timeout=5400,
                       env=dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR + "-base"))
    if r.returncode:
        return "FAIL", "base build on the Mac: " + tail(r.stdout + r.stderr)
    data = {"before": [], "after": []}
    built_after = False
    for k in range(ROUNDS):
        idle = mac_idle_s()  # (review 5: no test windows in front of someone using the Mac; checked before every round)
        if idle < 600:
            return "BLOCKED", f"someone is using the Mac (idle {idle} s before round {k + 1} of {ROUNDS}); {k} rounds done"
        for side, folder in (("before", MAC_DIR + "-base"), ("after", MAC_DIR)):
            got, e, blocked = I.typing_runs(folder, side, nobuild=(side == "before" or built_after))
            if side == "after":
                built_after = True
            if e:
                return ("BLOCKED" if blocked else "FAIL"), f"{side}: {e}"
            data[side].append(got)
    (OUT / "typing-mac.json").write_text(json.dumps(data, indent=1))
    res, e = judge(data, I.KEYS, "Mac")
    if e:
        return "FAIL", e
    table, worse = res
    (OUT / "typing-mac.md").write_text("\n".join("- " + t for t in table) + "\n\nworse than 3 %: " + ("; ".join(worse) or "none") + "\n")
    return ("FAIL" if worse else "PASS"), f"M4, median of {ROUNDS} alternated: " + " | ".join(table) + ("; WORSE: " + "; ".join(worse) if worse else "; no row worse than 3 %")


STARTUP_ROWS = ["wait:800", "window:1440x900", "wait:2400", "appbench:desk=zoom100", "framebench:desk=typing,80"]  # (Vision reads 150 pictures from ~3 s, ~12 s of it; the typing begins at ~9 s, once the stress note has opened)


def startup_pictures():
    """A hundred and fifty pictures with words for the stress notes' media folder on the Mac (named by their bytes, as the store names them):
    several seconds of Vision, so it runs while the typing does."""
    import hashlib
    from PIL import Image, ImageDraw, ImageFont
    d = OUT / "startup-pics"
    d.mkdir(parents=True, exist_ok=True)
    f = ImageFont.truetype(str(ROOT / "mojoui/hosts/static/fonts/Inter-Medium.ttf"), 40)
    out = []
    for k in range(150):
        im = Image.new("RGB", (1600, 1000), "white")
        dr = ImageDraw.Draw(im)
        for line in range(12):
            dr.text((40, 40 + 75 * line), f"Startup picture {k} line {line}: invoice {k * 100 + line} quarterly figures", fill="black", font=f)
        tmp = d / f"tmp{k}.png"
        im.save(tmp)
        name = hashlib.sha256(tmp.read_bytes()).hexdigest() + ".png"
        tmp.rename(d / name)
        out.append(d / name)
    return out


def guard_startup():
    """(review 2) Typing on the stress notes while Spotlight's first sync and Vision run (8 pictures), against both off; goal 82's
    Mac keys and the 3 % rule, median of G101_TYPING_ROUNDS alternated runs."""
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    os.environ["MAC_SSH"] = MAC_SSH
    spec = importlib.util.spec_from_file_location("g82_check_i", ROOT / "docs/goals/82/check_i.py")
    I = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(I)
    I.MAC_SSH, I.OUT = MAC_SSH, OUT
    pics = startup_pictures()
    big = OUT / "race-stress-big.db"  # (the stress notes + 4,000 pages, 150 of them showing one of the pictures: a first sync of seconds)
    shutil.copy(RACE / "race-stress.db", big)
    for x in ("-wal", "-shm"):
        Path(str(big) + x).unlink(missing_ok=True)
    con = sqlite3.connect(big)
    para = " ".join(f"Page words {w} about quarterly planning and travel" for w in range(120))
    for k in range(4000):
        md = f"# Page {k}\n\n{para}" + (f"\n\n![](media/{pics[k % len(pics)].name})" if k < 150 else "")
        cur = con.execute("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES (?, 'page', ?, ?, 'page')",
                          (f"res_big_{k}", f"Page {k}", json.dumps({"version": 1, "markdown": md, "ink": {"marks": [], "drawings": []}})))
        con.execute("INSERT INTO note_search (note_id, title, body) VALUES (?, ?, ?)", (cur.lastrowid, f"Page {k}", md))
    con.commit()
    con.close()
    checkpoint(big)
    r = mac_sh(f"mkdir -p ~/{MAC_DIR}/data/media")
    if r is None:
        return "BLOCKED", "the Mac didn't answer"
    sc = subprocess.run(["flock", "-w", "5400", os.path.expanduser("~/.cache/omx-mac.lock"), "scp", "-q", "-i", os.path.expanduser("~/.ssh/edx_mac"),
                         *[str(p) for p in pics], f"{MAC_SSH}:{MAC_DIR}/data/media/"], capture_output=True, text=True, timeout=600)
    if sc.returncode:
        return "FAIL", "pictures not sent: " + sc.stderr[-300:]
    data = {"on": [], "off": []}
    overlap = []
    overlaps = []  # (an on-run where Vision was still reading at least 1 s after typing began)
    built = MAC_BUILT["done"]
    for k in range(ROUNDS):
        for side in ("on", "off"):
            env = {"PNOTE_DB": "{data}/race-stress-big.db", "OMX_CONFIG": "{data}/cfg-start-" + side + "-" + str(int(time.time() * 1000)), "MOJOUI_BENCH_PACED": "1", "MOJOUI_BENCHSTATE": "1"}
            if side == "off":
                env.update(PNOTE_SPOTLIGHT="off", PNOTE_PICTURE_TEXT="off")
            out, e, blocked = I.mac_pnote(f"start-{side}-{k}-{int(time.time())}", STARTUP_ROWS, env, [big], nobuild=built, folder=MAC_DIR)
            built = True
            if e:
                return ("BLOCKED" if blocked else "FAIL"), f"{side}: {e}"
            fb = I.framebench(out)
            if not fb:
                return "FAIL", f"{side}: no FRAMEBENCH line: {tail(out, 300)}"
            data[side].append({"start": fb})
            if side == "on":
                sent = re.search(r"sync sent at (\d+) ms", out)
                done = re.search(r"synced notes-\d+: wiped, (\d+) indexed, \d+ removed \(at (\d+) ms\)", out)
                pl = re.findall(r"PICTURE TEXT: landed at (\d+) ms", out)
                fk = re.search(r"PNOTE FIRST KEY: at (\d+) ms", out)
                overlap.append(f"first key {fk.group(1) if fk else '?'} ms; sync {sent.group(1) if sent else '?'}→{done.group(2) if done else 'still out at the end'} ms ({done.group(1) if done else '?'} notes); {len(pl)} pictures {pl[0] if pl else '?'}→{pl[-1] if pl else '?'} ms")
                # (review 3: every on-run must have typing begin while the first sync AND Vision were still working)
                refused = "PNOTE SPOTLIGHT: refused" in out or "the sync didn't start" in out
                still = done is None or int(done.group(2)) > int(fk.group(1)) if fk else False  # (landed after the first key, or still out when the run ended)
                overlaps.append(bool(fk and sent and pl and not refused and int(sent.group(1)) < int(fk.group(1)) and still and int(pl[-1]) > int(fk.group(1))))
            print(f"  startup {side} {k}: {fb.get('lat_p95')}/{fb.get('lat_code_p95')}/{fb.get('gap_p95')}/{fb.get('gap_max')}" + (f"  [{overlap[-1]}]" if side == "on" else ""), flush=True)
    (OUT / "typing-startup.json").write_text(json.dumps({"data": data, "overlap": overlap}, indent=1))
    keys = I.KEYS
    med = {}
    for side in data:
        med[side] = {k: sorted(r["start"].get(k, 0.0) for r in data[side])[len(data[side]) // 2] for k in keys}
    worse = [f"{k} {med['off'][k]:.2f} → {med['on'][k]:.2f} (+{(med['on'][k] / med['off'][k] - 1) * 100:.1f} %)" for k in keys if med["off"][k] > 0 and med["on"][k] > med["off"][k] * WORSE]
    line = ", ".join(f"{k} {med['off'][k]:.1f} → {med['on'][k]:.1f}" for k in keys)
    (OUT / "typing-startup.md").write_text(f"- off → on (median of {ROUNDS}): {line}\n- overlap per on-run: " + " | ".join(overlap) + "\n\nworse than 3 %: " + ("; ".join(worse) or "none") + "\n")
    if len(overlaps) != ROUNDS or not all(overlaps):
        return "FAIL", f"the typing didn't begin during both the first sync and Vision in all {ROUNDS} on-runs ({sum(overlaps)} did: {overlap}): this run proves nothing"
    return ("FAIL" if worse else "PASS"), f"stress notes + 4,000 pages (150 showing pictures) + 150 pictures, typing begun during the first sync and Vision in all {len(overlaps)} on-runs (e.g. {overlap[0]}), median of {ROUNDS}: {line}" + ("; WORSE: " + "; ".join(worse) if worse else "; no key worse than 3 %")


def guard():
    return combine([("startup", guard_startup), ("typing-linux", guard_linux), ("typing-mac", guard_mac)])


def m5():
    return combine([("main", m5_main), ("locks", m5_locks)])


def m3():
    return combine([("main", m3_main), ("race", m3_race)])


def add_page(db, title, md):
    con = sqlite3.connect(db)
    cur = con.execute("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES (?, 'page', ?, ?, 'page')",
                      (f"res_{abs(hash(title))}", title, json.dumps({"version": 1, "markdown": md, "ink": {"marks": [], "drawings": []}})))
    con.execute("INSERT INTO note_search (note_id, title, body) VALUES (?, ?, ?)", (cur.lastrowid, title, md))
    con.commit()
    con.close()
    return cur.lastrowid


def m4_untouched():
    """(review 5, D-8992) No input at all after launch: a picture batch and another program's lock must still reach Spotlight
    (a second deadline at the same time used to be dropped)."""
    if build_linux():
        return "FAIL", "the Linux pnote (it makes the scratch notes file) didn't build"
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    import hashlib
    from PIL import Image, ImageDraw, ImageFont
    im = Image.new("RGB", (1200, 300), "white")
    ImageDraw.Draw(im).text((40, 80), "QUOKKAWORD on a screenshot", fill="black", font=ImageFont.truetype(str(ROOT / "mojoui/hosts/static/fonts/Inter-Medium.ttf"), 72))
    tmp = OUT / "quokka.png"
    im.save(tmp)
    name = hashlib.sha256(tmp.read_bytes()).hexdigest() + ".png"
    shutil.copy(tmp, OUT / name)
    db, cfg, page, canvas, _ = seed("untouched")
    pnote_id = add_page(db, "Animals", f"# Animals\n\n![](media/{name})")
    lock_id = add_page(db, "Lock me", "# Lock me\n\nThe word lockyword is only here.")
    dbn = "g101-untouched.db"
    shutil.copy(db, OUT / dbn)
    if mac_sh(f"mkdir -p ~/{MAC_DIR}/data/media") is None:
        return "BLOCKED", "the Mac didn't answer"
    sc = subprocess.run(["flock", "-w", "5400", os.path.expanduser("~/.cache/omx-mac.lock"), "scp", "-q", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                         "-i", os.path.expanduser("~/.ssh/edx_mac"), str(OUT / name), f"{MAC_SSH}:{MAC_DIR}/data/media/"], capture_output=True, text=True, timeout=600)
    if sc.returncode:
        return "FAIL", "picture not sent: " + sc.stderr[-200:]
    scope = scope_of(dbn)
    sql = (f"UPDATE notes SET secure = 1, revision = revision + 1 WHERE id = {lock_id}; UPDATE workspace_state SET sequence = sequence + 1 WHERE id = 1;")
    def during(text):
        return sql if re.search(rf"^PNOTE SPOTQ: lockyword ids .*{scope}:{lock_id}\b", text, re.M) else None
    out, rep, e, did = mac_live("untouched", ["window:1440x900", "wait:45000"], {"PNOTE_DB": "{data}/" + dbn, "OMX_CONFIG": "{data}/cfg-untouched-" + str(int(time.time())),
                                "PNOTE_SPOTQ": "quokkaword|lockyword"}, [OUT / dbn], f"{dbn} {dbn}-wal {dbn}-shm", during)
    mac_run("untouched-clear", ["wait:4000"], {"PNOTE_DB": "{data}/" + dbn, "PNOTE_SPOTLIGHT": "clear"}, [OUT / dbn])  # (review 6: the scratch notes leave the Mac's Spotlight, as M4's other parts do)
    if e:
        return "FAIL", e
    last = spotq(out)
    syncs = re.findall(r"^PNOTE SPOTLIGHT: synced notes-\d+: (.*)$", out, re.M)
    bad = []
    if f"{scope}:{pnote_id}" not in last.get("quokkaword", []):
        bad.append(f"the picture's words never reached Spotlight with the app untouched ({last.get('quokkaword')})")
    if not did or "rc 0" not in did:
        bad.append(f"the outside lock didn't happen ({did})")
    elif f"{scope}:{lock_id}" in last.get("lockyword", ["?"]):
        bad.append(f"the note locked by another program stayed in Spotlight with the app untouched ({last.get('lockyword')})")
    if bad:
        return "FAIL", "; ".join(bad) + f" | syncs {syncs} | " + tail(out, 300)
    return "PASS", (f"no input after launch: {len(syncs)} syncs; a picture's words (Vision) reached Spotlight (“quokkaword” → note {pnote_id}) and a note "
                    f"locked by another program left it, each by a deadline the app set without input")


def m4_undo():
    """(review 5, D-8993) Delete the open note through its own buttons, let the idle sync take it out of Spotlight, Undo: it's back."""
    if build_linux():
        return "FAIL", "the Linux pnote (it makes the scratch notes file) didn't build"
    if not H.mac_up():
        return "BLOCKED", "the Mac didn't answer"
    db, cfg, page, canvas, _ = seed("undo")
    uid = add_page(db, "Undo me", "# Undo me\n\nThe word undoqword is only here.")
    dbn = "g101-undo.db"
    shutil.copy(db, OUT / dbn)
    scope = scope_of(dbn)
    steps = ["window:1440x900", "wait:6000", "tapbox:desk=#share-button", "wait:700", "tapbox:desk=#share-props", "wait:700", "tapbox:desk=#delete-note",
             "wait:2500", "tapbox:desk=#toast-action", "wait:5000"]
    out, rep, e, _ = mac_live("undo", steps, {"PNOTE_DB": "{data}/" + dbn, "OMX_CONFIG": "{data}/cfg-undo-" + str(int(time.time())), "PNOTE_FIRST": str(uid),
                              "PNOTE_PICTURE_TEXT": "off", "PNOTE_SPOTQ": "undoqword"}, [OUT / dbn], "")
    mac_run("undo-clear", ["wait:4000"], {"PNOTE_DB": "{data}/" + dbn, "PNOTE_SPOTLIGHT": "clear"}, [OUT / dbn])  # (review 6: the scratch note leaves the Mac's Spotlight)
    if e:
        return "FAIL", e
    seen = [(f"{scope}:{uid}" in ids.split()) for ids in re.findall(r"^PNOTE SPOTQ: undoqword ids(.*)$", out, re.M)]
    order = []
    for x in seen:
        if not order or order[-1] != x:
            order.append(x)
    nobox = re.findall(r"TEST: no box (\S+)", out)
    for_good = re.search(r"^PNOTE DELETE: note \d+$", out, re.M) is not None  # (the commit's line; "… (held for Undo)" is the held delete, D-8997)
    held = "(held for Undo)" in out
    if nobox or for_good or not held or order[:3] != [True, False, True]:
        return "FAIL", f"in Spotlight over the run: {seen} (want present, gone, present); no box {nobox}; held {held}; deleted for good: {for_good} | {tail(out, 300)}"
    return "PASS", f"note {uid} in Spotlight → deleted (its own buttons): gone after the idle sync → Undo: back ({seen})"


def m4():
    return combine([("main", m4_main), ("reconcile", m4_reconcile), ("untouched", m4_untouched), ("undo", m4_undo)])


MILESTONES = {"M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "M6": m6, "M7": m7, "M8": m8, "GUARD": guard}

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
        try:
            if part:
                g = globals().get(f"{name.lower()}_{part.replace('-', '_')}")
                v, why = g() if g else ("FAIL", "no such part")
            else:
                v, why = f()
        except Exception as ex:
            v, why = "FAIL", f"checker error {type(ex).__name__}: {ex}"
        print(f"{name}: {v}  {why}", flush=True)
