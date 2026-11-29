"""Milestone checker for goal 100, first numbered 84 (docs/goals/100.md): the Swift bridge borrowed into pnote, and two goal 82 review fixes.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 100 [M1 M2 M3 M4]        (M2.mac_pnote: one part only)

M1  Apple on-device AI in pnote: provider "apple" in Settings → AI (Mac only; hidden on Linux, shown with its reason when a
    Mac's settings file names it); real calls on the Mac: Test, and a Jam turn guided by JAM_SCHEMA; pnote's own Test.
M2  The speech analyser as pnote's dictation engine on the Mac (the default, no Speech Recognition permission), the
    recogniser as its fallback; pnote dictates a recording into a page through it. D-8813's repro, informational.
M3  Pasted pictures: a private 0700 folder per user, each file 0600 and deleted once the app copied it (GTK and AppKit).
M4  The keyring off the UI thread: Settings → AI never waits for it (a stuck keyring, an unlock prompt nobody answers).

Machine rules: Mojo builds under `flock ~/.cache/omx-build.lock` on 6 cores; tests and GUI runs under the shared quiet
lock, GUI only on the hidden screen (scripts/testscreen); the Mac through scripts/mac-ssh, mac-swift-test and mac-test,
which take ~/.cache/omx-mac.lock themselves, in this goal's folder ~/omxcode-g84. Scratch databases and folders only.
A check is never weakened to pass; a checker bug is logged in docs/decisions.md with why its fix is not a weakening.
"""
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import time
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g84"
APP = ROOT / "build" / "pnote" / "linux" / "pnote"
QUIET = ["flock", "-s", os.path.expanduser("~/.cache/omx-quiet.lock")]
BUILD = ["flock", os.path.expanduser("~/.cache/omx-build.lock"), "taskset", "-c", "0-5"]
MAC_SSH = os.environ.get("MAC_SSH", "bhoomijaprasad@100.76.9.101")
MAC_DIR = "omxcode-g84"
WER_MAX = 0.10

_spec = importlib.util.spec_from_file_location("check_c82", ROOT / "docs/goals/82/check_c.py")
C = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(C)  # (goal 82's helpers: seed_db, wer, clip_seconds, center, note_text; its OUT is build/g82)
CLIPS = C.CLIPS


GUI = QUIET + ["scripts/testscreen"]  # (set_gui: Xvfb with software drawing when another project holds the GPU)
GUI_WHERE = "the hidden Hyprland screen"


def set_gui():
    """The hidden Hyprland screen draws on the GPU, so scripts/testscreen refuses while another project's GPU job runs
    (scripts/gpu-free). Then the windows go to a private Xvfb display drawn by the CPU only (scripts/headless.py: cairo,
    GL and Vulkan off; MOJOUI_GPU2D=0 and no CUDA device here), which touches no GPU (D-8931). No Xvfb: no GUI runs."""
    global GUI, GUI_WHERE
    if subprocess.run([str(ROOT / "scripts" / "gpu-free")], capture_output=True).returncode == 0:
        return True
    sys.path.insert(0, str(ROOT / "scripts"))
    import headless
    if not headless.ensure():
        return False
    os.environ.update({"MOJOUI_GPU2D": "0", "CUDA_VISIBLE_DEVICES": "", "MOJOUI_TESTSCREEN": "0"})
    GUI = QUIET
    GUI_WHERE = "a private Xvfb display (CPU drawing; another project holds the GPU)"
    return True


def seed_db(db, cfg):
    """goal 82's seed_db (a page "Dictation" ending in "Notes:", and the first canvas) through this checker's GUI runner."""
    for f in [db, Path(str(db) + "-wal"), Path(str(db) + "-shm")]:
        f.unlink(missing_ok=True)
    shutil.rmtree(cfg, ignore_errors=True)
    cfg.mkdir(parents=True)
    env = dict(os.environ, PNOTE_DB=str(db), OMX_CONFIG=str(cfg), PNOTE_DIR=str(cfg), MOJOUI_TEST="wait:300;quit:")
    r = run(GUI + [str(APP)], 300, env=env)
    if not db.exists():
        raise RuntimeError("pnote made no notes file: " + tail(r.stdout + r.stderr))
    con = sqlite3.connect(db)
    md = "# Dictation\n\nNotes:"
    content = json.dumps({"version": 1, "markdown": md, "ink": {"marks": [], "drawings": []}})
    cur = con.execute("INSERT INTO notes (resource_id, note_type, title, content, content_format) VALUES ('res_g84page', 'page', 'Dictation', ?, 'page')", (content,))
    con.execute("INSERT INTO note_search (note_id, title, body) VALUES (?, 'Dictation', ?)", (cur.lastrowid, md))
    con.commit()
    page = cur.lastrowid
    canvas = con.execute("SELECT id FROM notes WHERE note_type = 'canvas'").fetchone()[0]
    con.close()
    return page, canvas


def run(cmd, timeout=3600, env=None):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout, env=env)


def tail(s, n=500):
    return s[-n:].replace("\n", " | ")


def build_test(name):
    OUT.mkdir(parents=True, exist_ok=True)
    r = run(BUILD + ["pixi", "run", "mojo", "build", "-j", "6", "-I", ".", "-I", "vendor", f"tests/{name}.mojo", "-o", str(OUT / name)], 1800)
    if r.returncode or not (OUT / name).exists():
        return f"{name} didn't build: " + tail("\n".join(l for l in (r.stdout + r.stderr).splitlines() if "error" in l), 800)
    return ""


def mac_up():
    return subprocess.run(["ping", "-c", "2", "-W", "3", MAC_SSH.split("@")[-1]], capture_output=True).returncode == 0 or \
        subprocess.run(["ping", "-c", "2", "-W", "3", "10.0.0.74"], capture_output=True).returncode == 0


def mac_swift(test, mods, envs=(), files=(), build=True, timeout=3000):
    """A Mojo test with the bridge on the Mac (scripts/mac-swift-test): its output, or None when the Mac didn't answer."""
    if not mac_up():
        return None
    e = dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_TEST_BUILD="1" if build else "0")
    r = run(["scripts/mac-swift-test", test, mods, *envs, "--", *[str(f) for f in files]], timeout, env=e)
    out = r.stdout + r.stderr
    (OUT / f"mac-{Path(test).stem}-{int(time.time())}.log").write_text(out)
    if "Connection timed out" in out or "No route" in out or "Could not resolve" in out:
        return None
    return out


def mac_pnote(tag, steps, env, data, nobuild=False, fetch=""):
    """pnote on the Mac (scripts/mac-ssh): (stdout, report folder, error, blocked)."""
    if not mac_up():
        return "", None, "the Mac didn't answer", True
    sf = OUT / f"mac-{tag}.steps"
    sf.write_text("\n".join(steps + ["quit"]) + "\n")
    e = dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_ENV=",".join(f"{k}={v}" for k, v in env.items()),
             MAC_NOBUILD="1" if nobuild else "0", MAC_FETCH=fetch)
    r = subprocess.run(["scripts/mac-ssh", "pnote", str(sf)] + [str(x) for x in data], cwd=ROOT, capture_output=True, text=True, timeout=5400, env=e)
    said = r.stdout + r.stderr
    lines = said.strip().splitlines()
    rep = ROOT / lines[-1] if lines else None
    if r.returncode or not rep or not (rep / "stdout.txt").exists():
        return "", None, f"mac-ssh exit {r.returncode}: {tail(said, 400)}", "UNREACHABLE" in said or "timed out" in said
    out = (rep / "stdout.txt").read_text(errors="replace")
    (OUT / f"mac-{tag}.log").write_text(out)
    return out, rep, "", False


def pnote_linux(tag, db, cfg, first, steps, extra=None, timeout=600):
    if GUI == QUIET:  # (Xvfb: with no compositor pnote draws only when a step asks for a picture, and its boxes, which taps
        drawn = []    # hit, come from its last drawing; so a picture after each wait, the same for every run compared: D-8931)
        for st in steps:
            if st.startswith("quit"):
                drawn.append(f"render:desk={OUT / ('xv-' + tag + '.png')}")
            drawn.append(st)
            if st.startswith("wait:") or st.startswith("window:"):
                drawn.append(f"render:desk={OUT / ('xv-' + tag + '.png')}")
        steps = drawn
    boxes = OUT / f"{tag}.boxes.json"
    boxes.unlink(missing_ok=True)
    env = dict(os.environ, PNOTE_DB=str(db), PNOTE_FIRST=str(first), OMX_CONFIG=str(cfg), PNOTE_DIR=str(cfg), PNOTE_BOXES=str(boxes),
               MOJOUI_TEST=";".join(steps), MOJOUI_AI_SERVICE="omxcode g84 check", **(extra or {}))
    t0 = time.time()
    r = run(GUI + [str(APP)], timeout, env=env)
    secs = time.time() - t0
    log = r.stdout + r.stderr
    (OUT / f"{tag}.log").write_text(log)
    return log, (json.loads(boxes.read_text()) if boxes.exists() else {}), secs


OPEN_SETTINGS = ["window:1440x900", "wait:1500", "key:desk=ctrl+k", "wait:400", "typekeys:desk=Open settings", "wait:300", "typekeys:desk=⏎", "wait:800"]


def ai_settings(cfg, provider, base_url=""):
    (cfg / "ai-settings.json").write_text(json.dumps({"provider": provider, "claudeModel": "sonnet", "endpoint": "", "deployment": "",
                                                      "apiVersion": "2024-10-21", "baseUrl": base_url, "model": "test-model"}, indent=2))


def fresh(name):
    """A scratch notes file made by pnote (seed_db: a page "Dictation" ending in "Notes:" and the first canvas)."""
    db, cfg = OUT / f"{name}.db", OUT / f"{name}-cfg"
    page, canvas = seed_db(db, cfg)
    return db, cfg, page, canvas


def combine(parts):
    verdicts, whys = [], []
    for name, f in parts:
        try:
            v, why = f()
        except Exception as ex:  # (a checker crash is a FAIL with its reason, never a pass)
            v, why = "FAIL", f"checker error {type(ex).__name__}: {ex}"
        verdicts.append(v)
        whys.append(f"[{name} {v}] {why}")
        print(f"   {name}: {v}  {why}", flush=True)
    v = "FAIL" if "FAIL" in verdicts else ("BLOCKED" if "BLOCKED" in verdicts else "PASS")
    return v, " ".join(whys)


# ---------------------------------------------------------------- M1 Apple on-device AI

def m1_linux():
    err = C.build_linux() or build_test("test_applebrain")
    if err:
        return "FAIL", err
    r = run(QUIET + [str(OUT / "test_applebrain")], 120)
    if r.returncode or "applebrain: ok" not in r.stdout:
        return "FAIL", "test_applebrain: " + tail(r.stdout + r.stderr)
    db, cfg, page, _ = fresh("m1")
    ai_settings(cfg, "openai", "http://127.0.0.1:9/v1")
    _, bx, _ = pnote_linux("m1-a", db, cfg, page, OPEN_SETTINGS + ["quit:"])
    ai_item = C.center(bx, ".sw-item:AI")
    _, bx, _ = pnote_linux("m1-b", db, cfg, page, OPEN_SETTINGS + [f"tapat:desk={ai_item}", "wait:800", f"render:desk={OUT / 'm1-linux-ai.png'}", "quit:"])
    pills = sorted(k for k in bx if k.startswith("settings.choice:provider:"))
    if len(pills) != 4 or "settings.choice:provider:4" in bx:
        return "FAIL", f"Linux offers {pills}: want the four providers, no Apple on-device"
    ai_settings(cfg, "apple")  # (a settings file written on a Mac)
    _, bx2, _ = pnote_linux("m1-c", db, cfg, page, OPEN_SETTINGS + [f"tapat:desk={ai_item}", "wait:800", "quit:"])
    log, _, _ = pnote_linux("m1-d", db, cfg, page, OPEN_SETTINGS + [f"tapat:desk={ai_item}", "wait:800", f"tapat:desk={C.center(bx2, 'settings.button:actions:1')}",
                                                                   "wait:1500", f"render:desk={OUT / 'm1-linux-apple.png'}", "quit:"])
    tested = re.search(r"^PNOTE AI: test (.*)$", log, re.M)
    if "settings.choice:provider:4" not in bx2 or "settings.form.apple-note" not in bx2:
        return "FAIL", f"a Mac's settings file: the fifth choice and its reason weren't shown ({sorted(k for k in bx2 if k.startswith('settings.'))[:12]})"
    if not tested or "macOS only" not in tested.group(1):
        return "FAIL", f"Test with provider apple on Linux: {tested and tested.group(1)}: {tail(log, 300)}"
    return "PASS", f"Linux: four providers offered (no Apple); a Mac's 'apple' file shows the fifth choice with its reason; Test says \"{tested.group(1)}\"; {r.stdout.splitlines()[0]}"


def m1_mac_brain():
    out = mac_swift("tests/test_applebrain.mojo", "llm speech")
    if out is None:
        return "BLOCKED", "the Mac didn't answer"
    if "applebrain: unavailable" in out:
        return "BLOCKED", "the Mac's model can't answer: " + re.search(r"applebrain: unavailable.*", out).group(0)
    t = re.search(r"^applebrain test: ([\d.]+) s (.*)$", out, re.M)
    j = re.search(r"^applebrain jam turns: (\d+) / (\d+) accepted, slowest ([\d.]+) s", out, re.M)
    first = re.search(r"^applebrain jam: [\d.]+ s (\d+) edits (.*)$", out, re.M)
    if "applebrain: ok" not in out or not t or not j:
        return "FAIL", "Mac: " + tail(out)
    return "PASS", (f"Mac, Apple's on-device model through BrainCall: Test answered in {float(t.group(1)):.2f} s ({t.group(2)[:40]}); "
                    f"{j.group(1)}/{j.group(2)} Jam turns guided by jam_schema(map) passed mojoui.jam's rules, slowest {float(j.group(3)):.1f} s; "
                    f"the first: {first.group(2)[:140] if first else '?'}")


def m1_mac_pnote():
    """pnote itself on the Mac: Settings → AI with the settings file saying "apple": the fifth choice, its note, Test."""
    if not APP.exists():
        return "FAIL", "build pnote on Linux first (its boxes find the settings page)"
    d = OUT / "m1-mac"
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    db, cfg, page, _ = fresh("m1m")
    shutil.copy(db, d / "g84-m1.db")
    ai_settings(d, "apple")
    _, bx, _ = pnote_linux("m1-mac-boxes", db, cfg, page, OPEN_SETTINGS + ["quit:"])
    ai_item = C.center(bx, ".sw-item:AI")
    env = {"PNOTE_DB": "{data}/g84-m1.db", "PNOTE_FIRST": str(page), "OMX_CONFIG": "{data}", "PNOTE_BOXES": "{out}/boxes.json"}
    first = ["window:1440x900", "wait:2500"] + OPEN_SETTINGS[2:] + [f"tapat:desk={ai_item}", "wait:1000"]
    out, rep, e, blocked = mac_pnote("m1-a", first, env, [d / "g84-m1.db", d / "ai-settings.json"])
    if e:
        return ("BLOCKED" if blocked else "FAIL"), "Mac pnote: " + e
    mb = json.loads((rep / "out" / "boxes.json").read_text()) if (rep / "out" / "boxes.json").exists() else {}
    if "settings.choice:provider:4" not in mb:
        return "FAIL", f"the Mac's Settings → AI has no fifth choice: {sorted(k for k in mb if k.startswith('settings.'))[:12]}"
    test = C.center(mb, "settings.button:actions:1")
    out, rep, e, blocked = mac_pnote("m1-b", first + [f"tapat:desk={test}", "wait:9000", "render:desk={out}/apple-test.png"], env, [d / "g84-m1.db", d / "ai-settings.json"], nobuild=True)
    if e:
        return ("BLOCKED" if blocked else "FAIL"), "Mac pnote: " + e
    tested = re.search(r"^PNOTE AI: test (.*)$", out, re.M)
    answer = re.search(r"^PNOTE AI: answer provider=apple (.*)$", out, re.M)
    if not tested or not tested.group(1).startswith("Answered in") or not answer:
        return "FAIL", f"pnote's Test on the Mac: {tested and tested.group(1)}: {tail(out, 300)}"
    return "PASS", f"pnote on the Mac, Settings → AI → Apple on-device → Test: \"{tested.group(1)}\", the model said {answer.group(1)[:60]!r}"


def m1():
    return combine([("linux", m1_linux), ("mac-brain", m1_mac_brain), ("mac-pnote", m1_mac_pnote)])


# ---------------------------------------------------------------- M2 the speech analyser

def m2_linux():
    err = build_test("test_dictation_engines")
    if err:
        return "FAIL", err
    r = run(QUIET + [str(OUT / "test_dictation_engines")], 120)
    if r.returncode or "engines: ok" not in r.stdout:
        return "FAIL", tail(r.stdout + r.stderr)
    return "PASS", "Linux keeps Parakeet as the default; the recogniser's names map to the Mac's own language"


def m2_mac_engines():
    clip = C.M5_CLIPS[2]
    files = [CLIPS / f"{clip}.wav", CLIPS / f"{clip}.txt"]
    secs = int(C.clip_seconds(clip) + 1.5)
    out = mac_swift("tests/test_dictation_engines.mojo", "llm speech", [f"ENGINES_CLIP={{data}}/{clip}.wav", f"ENGINES_SECONDS={secs}"], files)
    if out is None:
        return "BLOCKED", "the Mac didn't answer"
    w = re.search(r"^engines wer: (\d+) / (\d+)", out, re.M)
    if "engines: ok" not in out or "engines default: analyzer" not in out or not w:
        return "FAIL", "Mac with the analyser: " + tail(out)
    out2 = mac_swift("tests/test_dictation_engines.mojo", "llm speech", ["ENGINES_EXPECT=fallback", "OMX_SWIFT_LIB=off",
                                                                            "MOJOUI_SPEECH_ASK=0", f"ENGINES_CLIP={{data}}/{clip}.wav"], files)
    if out2 is None:
        return "BLOCKED", "the Mac didn't answer"
    used = re.search(r"^engines used: (.*)$", out2, re.M)
    if "engines: ok" not in out2 or "engines default: recogniser" not in out2:
        return "FAIL", "Mac without the analyser: " + tail(out2)
    return "PASS", (f"Mac: the analyser is the default and transcribed {clip} through Dictation with WER {w.group(1)}/{w.group(2)}; "
                    f"with no bridge the default is the recogniser and an analyser engine falls back to it ({used.group(1)[:120] if used else '?'})")


def m2_mac_pnote():
    """pnote on the Mac, nothing set: hold the page's mic while two clips play as the microphone; the words land at the
    caret through the analyser, saved in the notes file."""
    d = OUT / "m2-mac"
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    db, cfg, page, _ = fresh("m2m")
    shutil.copy(db, d / "g84-m2.db")
    clips = C.M5_CLIPS[:2]
    import wave
    two = d / "g84-m2-two.wav"  # (both clips in one recording, 1.5 s of quiet after each: mac-ssh's MAC_ENV can't hold the comma a list needs)
    frames = b""
    for c in clips:
        with wave.open(str(CLIPS / f"{c}.wav")) as w:
            params = w.getparams()
            frames += w.readframes(w.getnframes()) + b"\x00\x00" * int(1.5 * w.getframerate())
    with wave.open(str(two), "wb") as w:
        w.setparams(params)
        w.writeframes(frames)
    at = sum(C.clip_seconds(c) + 1.5 for c in clips)
    mic = "972,956"  # (the page's mic at 1440×900, as goal 82's M5)
    steps = ["window:1440x900", "wait:2500", f"tapat:desk={mic}", f"wait:{int(at * 1000) + 1500}", f"tapat:desk={mic}", "wait:4000", "render:desk={out}/page.png"]
    env = {"PNOTE_DB": "{data}/g84-m2.db", "PNOTE_FIRST": str(page), "OMX_CONFIG": "{data}/cfg-g84-m2-" + str(int(time.time())),
           "PNOTE_VOICE_SOURCE": "file:{data}/g84-m2-two.wav@0.00"}
    out, rep, e, blocked = mac_pnote("m2", steps, env, [d / "g84-m2.db", two], fetch="g84-m2.db g84-m2.db-wal g84-m2.db-shm")  # (the WAL too: the words may still be there)
    if e:
        return ("BLOCKED" if blocked else "FAIL"), "Mac pnote: " + e
    fetched = rep / "out" / "g84-m2.db"
    if not fetched.exists():
        return "FAIL", "the notes file didn't come back"
    text = C.note_text(fetched, page)
    if not text.startswith("# Dictation\n\nNotes:"):
        return "FAIL", f"the page lost its words: {text[:120]!r}"
    said = text[len("# Dictation\n\nNotes:"):]
    ref = " ".join((CLIPS / f"{c}.txt").read_text() for c in clips)
    e1, n1 = C.wer(ref, said)
    engine = re.search(r"^PNOTE VOICE: engine (\S+)", out, re.M)
    first = re.findall(r"^PNOTE VOICE: words ms=(\d+)", out, re.M)
    if not engine or engine.group(1) != "analyzer":
        return "FAIL", f"pnote listened with {engine and engine.group(1)}, not the analyser: {tail(out, 300)}"
    if "can't listen" in out or e1 / max(n1, 1) > WER_MAX:
        return "FAIL", f"page: WER {e1}/{n1} on {said!r}: {tail(out, 300)}"
    return "PASS", (f"pnote on the Mac with nothing set listened through the speech analyser (no Speech Recognition permission asked): "
                    f"page WER {e1}/{n1}, first words {first[0] if first else '?'} ms after the press, saved at the caret")


def m2_d8813():
    """Informational (not judged): goal 82-c's tests/test_dictation on the Mac with the analyser (D-8813)."""
    files = []
    for c in C.M5_CLIPS:
        files += [CLIPS / f"{c}.wav", CLIPS / f"{c}.txt"]
    out = mac_swift("tests/test_dictation.mojo", "llm speech", ["DICTATION_ENGINE=analyzer:en-US", "DICTATION_FOLDER={data}"], files)
    if out is None:
        return "BLOCKED", "the Mac didn't answer"
    w = re.search(r"^dictation wer: (\d+) / (\d+)", out, re.M)
    if w and "dictation: ok" in out:
        return "PASS", f"(informational) test_dictation with the analyser ran: WER {w.group(1)}/{w.group(2)}"
    crash = "tcmalloc" in out or "exit 139" in out
    return "PASS", "(informational, not judged) test_dictation with the analyser: " + ("still crashes in tcmalloc (D-8813, D-8935)" if crash else tail(out, 200))


def m2():
    return combine([("linux", m2_linux), ("mac-engines", m2_mac_engines), ("mac-pnote", m2_mac_pnote), ("d8813", m2_d8813)])


# ---------------------------------------------------------------- M3 pasted pictures

def png(path, w=96, h=64):
    import struct
    import zlib
    raw = b"".join(b"\x00" + b"".join(bytes((x * 3 % 256, y * 4 % 256, 120)) for x in range(w)) for y in range(h))

    def chunk(k, d):
        return struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d) & 0xFFFFFFFF)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def m3_unit():
    err = build_test("test_pastefile")
    if err:
        return "FAIL", err
    d = OUT / "m3-unit"
    shutil.rmtree(d, ignore_errors=True)
    r = run(QUIET + [str(OUT / "test_pastefile")], 120, env=dict(os.environ, PASTE_TEST_DIR=str(d)))
    if r.returncode or "test_pastefile: all passed" not in r.stdout:
        return "FAIL", "Linux: " + tail(r.stdout + r.stderr)
    out = mac_swift("tests/test_pastefile.mojo", "core", ["PASTE_TEST_DIR={src}/build/pastetest-" + str(int(time.time()))])
    if out is None:
        return "BLOCKED", "Linux PASS; the Mac didn't answer"
    if "test_pastefile: all passed" not in out:
        return "FAIL", "Mac: " + tail(out)
    return "PASS", "tests/test_pastefile on Linux and the Mac: private folder (runtime dir or TMPDIR/…-<uid>), 0700, files 0600, a symlink or an open folder refused, only our own names released"


def m3_linux_pnote():
    err = C.build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, canvas = fresh("m3")
    run_dir = OUT / "m3-run"
    shutil.rmtree(run_dir, ignore_errors=True)
    run_dir.mkdir(parents=True)
    os.chmod(run_dir, 0o700)
    pic = OUT / "m3-pasted.png"
    png(pic)
    before = set(Path("/tmp").glob("mojoui-paste-*.png"))
    log, _, _ = pnote_linux("m3-paste", db, cfg, canvas, ["window:1440x900", "wait:2500", f"clipboardimage:{pic}", "key:desk=Escape", "key:desk=ctrl+v", "wait:2500", "quit:"],
                            {"XDG_RUNTIME_DIR": str(run_dir)})
    pasted = re.search(r"^PASTE: picture (\S+)", log, re.M)
    placed = re.findall(r"^PNOTE PICTURE: (media/\S+) (\d+)x(\d+)", log, re.M)
    folder = run_dir / "mojoui-paste"
    left = list(folder.glob("*")) if folder.exists() else ["(no folder)"]
    new_tmp = set(Path("/tmp").glob("mojoui-paste-*.png")) - before
    probs = []
    if not pasted or not pasted.group(1).startswith(str(folder) + "/"):
        probs.append(f"the paste wasn't written in the private folder: {pasted and pasted.group(1)}")
    if not placed or placed[0][1:] != ("96", "64"):
        probs.append(f"placed {placed}")
    if "PNOTE PICTURE: paste file released" not in log:
        probs.append("not released")
    if folder.exists() and stat.S_IMODE(folder.stat().st_mode) != 0o700:
        probs.append(f"folder mode {oct(stat.S_IMODE(folder.stat().st_mode))}")
    if left:
        probs.append(f"left behind: {left}")
    if new_tmp:
        probs.append(f"written to /tmp too: {new_tmp}")
    if probs:
        return "FAIL", "GTK: " + "; ".join(probs) + ": " + tail(log, 300)
    return "PASS", f"GTK pnote: Ctrl+V of a clipboard picture → written in $XDG_RUNTIME_DIR/mojoui-paste (0700), placed as {placed[0][0][:24]}… 96x64, then deleted; nothing in /tmp"


def m3_mac_pnote():
    d = OUT / "m3-mac"
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    db, cfg, page, canvas = fresh("m3m")
    shutil.copy(db, d / "g84-m3.db")
    png(d / "pasted.png")
    env = {"PNOTE_DB": "{data}/g84-m3.db", "PNOTE_FIRST": str(canvas), "OMX_CONFIG": "{data}/cfg-g84-m3-" + str(int(time.time()))}
    steps = ["window:1440x900", "wait:2500", "clipboardimage:{data}/pasted.png", "key:desk=Escape", "key:desk=ctrl+v", "wait:2500"]
    out, rep, e, blocked = mac_pnote("m3", steps, env, [d / "g84-m3.db", d / "pasted.png"])
    if e:
        return ("BLOCKED" if blocked else "FAIL"), "Mac pnote: " + e
    pasted = re.search(r"^PASTE: picture (\S+)", out, re.M)
    placed = re.findall(r"^PNOTE PICTURE: (media/\S+) (\d+)x(\d+)", out, re.M)
    if not pasted or "/mojoui-paste-" not in pasted.group(1) or not placed or "PNOTE PICTURE: paste file released" not in out:
        return "FAIL", f"Mac: pasted {pasted and pasted.group(1)}, placed {placed}, released {'paste file released' in out}: {tail(out, 300)}"
    folder = str(Path(pasted.group(1)).parent)
    r = subprocess.run(["flock", os.path.expanduser("~/.cache/omx-mac.lock"), "ssh", "-i", os.path.expanduser("~/.ssh/edx_mac"), "-o", "BatchMode=yes", MAC_SSH, f"stat -f '%Lp %u' '{folder}'; ls -A '{folder}' | wc -l; id -u"],
                       capture_output=True, text=True, timeout=60)
    facts = r.stdout.split()
    if len(facts) < 4 or facts[0] != "700" or facts[1] != facts[3] or facts[2] != "0":
        return "FAIL", f"Mac folder {folder}: mode/owner/files/uid {facts}"
    return "PASS", f"AppKit pnote: the pasted picture went to {folder} (0700, the user's), was placed ({placed[0][1]}x{placed[0][2]}) and deleted"


def m3():
    return combine([("unit", m3_unit), ("linux-pnote", m3_linux_pnote), ("mac-pnote", m3_mac_pnote)])


# ---------------------------------------------------------------- M4 the keyring off the UI thread

def m4_unit():
    err = build_test("test_secretpresence")
    if err:
        return "FAIL", err
    fake = OUT / "m4-fake"
    shutil.rmtree(fake, ignore_errors=True)
    r = run(QUIET + [str(OUT / "test_secretpresence")], 180, env=dict(os.environ, SECRETS_FAKE_DIR=str(fake), SECRETS_REAL="0"))
    r2 = run(QUIET + [str(OUT / "test_secretpresence")], 180)
    out = r.stdout + r.stderr + r2.stdout + r2.stderr
    if r.returncode or r2.returncode or out.count("test_secretpresence: all passed") != 2:
        return "FAIL", "Linux: " + tail(out)
    kc = "/Users/bhoomijaprasad/g84-check.keychain-db"
    pre = f"security delete-keychain {kc} >/dev/null 2>&1; security create-keychain -p g84-throwaway {kc} && security set-keychain-settings {kc} && security unlock-keychain -p g84-throwaway {kc};"
    if not mac_up():
        return "BLOCKED", "Linux PASS; the Mac didn't answer"
    e = dict(os.environ, MAC_SSH=MAC_SSH, MAC_SSH_DIR=MAC_DIR, MAC_TEST_PRE=pre, MAC_TEST_ENV=f"SECRETS_TEST_KEYCHAIN={kc}")
    m = run(["scripts/mac-test", "tests/test_secretpresence.mojo"], 1800, env=e)
    mout = m.stdout + m.stderr
    (OUT / "m4-mac.log").write_text(mout)
    if "test_secretpresence: all passed" not in mout:
        return "FAIL", "Mac: " + tail(mout)
    lines = [l for l in out.splitlines() if l.startswith("presence")] + [l for l in mout.splitlines() if l.startswith("presence")]
    return "PASS", "; ".join(lines)


def m4_linux_pnote():
    """pnote with a keyring that never answers (a fake secret-tool that sleeps, as an unlock prompt nobody answers): opening
    Settings → AI and switching providers takes as long as with a keyring that answers at once. Before goal 84 each rebuild
    of the page waited up to 10 s on the UI thread."""
    err = C.build_linux()
    if err:
        return "FAIL", err
    db, cfg, page, _ = fresh("m4")
    ai_settings(cfg, "openai", "http://127.0.0.1:9/v1")
    _, bx, _ = pnote_linux("m4-boxes", db, cfg, page, OPEN_SETTINGS + ["quit:"])
    ai_item = C.center(bx, ".sw-item:AI")
    _, bx2, _ = pnote_linux("m4-boxes2", db, cfg, page, OPEN_SETTINGS + [f"tapat:desk={ai_item}", "wait:800", "quit:"])
    p2, p3 = C.center(bx2, "settings.choice:provider:2"), C.center(bx2, "settings.choice:provider:3")
    steps = OPEN_SETTINGS + [f"tapat:desk={ai_item}", "wait:300", f"tapat:desk={p2}", "wait:200", f"tapat:desk={p3}", "wait:200", f"tapat:desk={p2}", "wait:1500", "quit:"]
    times = {}
    logs = {}
    boxes = {}
    for name, body in [("answers", "printf 'sk-fake-saved'"), ("stuck", "sleep 60")]:
        fake = OUT / f"m4-{name}"
        shutil.rmtree(fake, ignore_errors=True)
        fake.mkdir(parents=True)
        (fake / "secret-tool").write_text(f"#!/bin/sh\necho run >> {fake}/runs\n{body}\n")
        os.chmod(fake / "secret-tool", 0o755)
        logs[name], boxes[name], times[name] = pnote_linux(f"m4-{name}", db, cfg, page, steps, {"PATH": f"{fake}:{os.environ['PATH']}"})
    runs = {n: len((OUT / f"m4-{n}" / "runs").read_text().splitlines()) if (OUT / f"m4-{n}" / "runs").exists() else 0 for n in times}
    extra = times["stuck"] - times["answers"]
    probs = []
    if extra > 3.0:
        probs.append(f"the stuck keyring cost {extra:.1f} s more ({times['stuck']:.1f} vs {times['answers']:.1f} s)")
    if "settings.button:actions:2" not in boxes["answers"]:
        probs.append("with a keyring that answers, the saved key's Remove key button never appeared (the answer didn't land)")
    if "settings.button:actions:2" in boxes["stuck"]:
        probs.append("a stuck keyring showed a saved key")
    if runs["answers"] > 2 or runs["stuck"] > 2:
        probs.append(f"the keyring was asked {runs} times (once per page, not per rebuild)")
    if probs:
        return "FAIL", "; ".join(probs)
    return "PASS", (f"Settings → AI opened and rebuilt 3 times: {times['answers']:.1f} s with a keyring that answers, {times['stuck']:.1f} s with one stuck "
                    f"for 60 s (+{extra:.1f} s); asked {runs['answers']}/{runs['stuck']} time(s); the answer landed as Remove key")


def m4():
    return combine([("unit", m4_unit), ("linux-pnote", m4_linux_pnote)])


MILESTONES = {"M1": m1, "M2": m2, "M3": m3, "M4": m4}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    if not set_gui():
        print("GUI: no hidden screen and no Xvfb: the GUI parts will fail", flush=True)
    print(f"GUI runs on {GUI_WHERE}", flush=True)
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
