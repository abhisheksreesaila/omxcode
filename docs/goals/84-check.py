"""Milestone checker for goal 84 (docs/goals/84.md): phone foundations, the first real iPhone and Android runtime.
Prints "Mn: PASS|FAIL|BLOCKED  why" per milestone.

    scripts/check 84 [M1 M2 M2M M3 M4 M4A M4M M5]      (pixi run python docs/goals/84-check.py …; default: all)

  M1   the acid test's fixes landed: tests/test_hold.mojo, lints, `mojo precompile mojoui`, hello + phonecheck built for
       linux, web, mac, ios, sim and android, the Apple binaries audited against apple/sdk/*.tbd, the APK's libraries
  M2   the paper cuts: http_apple keeps nothing per request (source), the web's Scroll content spans as GTK's (phonecheck
       measured on both, hello/layout/gallery pages unchanged against the base's web.py), the UIKit driver's steps
  M2M  the Mac half of M2: tests/http_apple_probe.mojo on the owner's Mac, malloc growth per request, new against old
  M3   examples/phonecheck: under 300 lines, no game words, every foundation used, six platforms
  M4   GTK (Xvfb) and the web (headless Chromium) at 390×844 driven by the same MOJOUI_TEST steps
  M4A  the Android emulator (AVD mojoui): real adb long-presses and taps on phonecheck
  M4M  the owner's Mac: phonecheck in the iOS Simulator driven by SIMCTL_CHILD_MOJOUI_TEST through UIKit's own host, and
       the Linux-made AppKit build run with MOJOUI_TEST (both HTTPS through NSURLSession)
  M5   docs: components.md current, EXPERIMENTS.md, decisions D-9001…, the report with the reviewer's verdict, goals 85–87

Written from docs/goals/84.md before the milestones were judged; never edited to make one pass (add, don't weaken). A Mac
that doesn't answer is BLOCKED (Mac unreachable), never a PASS. Every Mac run holds ~/.cache/omx-mac.lock (as scripts/mac-ssh)
and leaves nothing on the Mac's Desktop (AppKit's report goes to MOJOUI_REPORT_DIR in ~/omxcode-g84).
G84_NOBUILD=1: M1 reuses builds whose stamp (app.sha256) matches the example's source.
"""
import concurrent.futures
import fcntl
import http.server
import os
import re
import shutil
import struct
import subprocess
import sys
import threading
import time
import zipfile
import zlib
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g84"
SHOTS = ROOT / "docs" / "goals" / "84"
BASE = "b03d81c9"
TARGETS = ["linux", "web", "mac", "ios", "sim", "android"]
EXAMPLES = ["hello", "phonecheck"]
MAC = os.environ.get("MAC_SSH", "bhoomijaprasad@10.0.0.74")
MAC_KEY = os.path.expanduser(os.environ.get("MAC_SSH_KEY", "~/.ssh/edx_mac"))
MAC_DIR = "omxcode-g84"
LOCK = Path.home() / ".cache" / "omx-mac.lock"
sys.path.insert(0, str(ROOT / "scripts"))
os.environ["DRIVE_LINES"] = "PHONECHECK"  # (before scripts/drive.py is imported: it reads the prefixes it forwards once)

# ---- the bars, from docs/goals/84.md ----
CANVAS_MIN_PX = 300      # M2/M4: a filling canvas in an unfilled VStack at a 390-point-wide phone
COLLAPSED_PX = 100       # M4: no canvas narrower than this
TAB_TOLERANCE = 2        # M4: tab widths equal within
TAB_MIN = 44             # M4: Apple's touch target
CONFIRM_MS = 600         # M3/M4: hold-to-confirm threshold
APP_LINES_MAX = 300      # M3
LEAK_NEW_MAX = 40        # M2M: bytes a request may keep, the new transport (after the sessions settle)
LEAK_OLD_MIN = 100       # M2M: the old block's own leak must show, or the probe proves nothing
GAME_WORDS = re.compile(r"\b(soak|splash|agent|target|purge|squad|dossier)\b", re.I)


def run(cmd, timeout, env=None, cwd=ROOT):
    e = dict(os.environ)
    e.update(env or {})
    try:
        return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=timeout, env=e)
    except subprocess.TimeoutExpired as x:
        return subprocess.CompletedProcess(cmd, 124, str(x.stdout or ""), str(x.stderr or "") + f"\ntimeout after {timeout}s")


def tail(s, n=300):
    return (s or "").strip()[-n:].replace("\n", " | ")


def ints(pattern, text):
    return [int(m) for m in re.findall(pattern, text)]


def tags(text):
    """{tag: (x, y, w, h)} from `TAG: name x,y wxh` lines (the last one for each tag wins)."""
    out = {}
    for m in re.finditer(r"^TAG: (\S+) (-?\d+),(-?\d+) (\d+)x(\d+)", text, re.M):
        out[m[1]] = tuple(int(v) for v in m.groups()[1:])
    return out


def png_ok(path, w=None, h=None):
    """A valid PNG (signature, IHDR, IDAT inflating to the size its header says, 8-bit RGBA): (ok, why)."""
    try:
        b = Path(path).read_bytes()
    except OSError as e:
        return False, f"can't read {path}: {e}"
    if b[:8] != b"\x89PNG\r\n\x1a\n":
        return False, f"{path}: no PNG signature"
    pos, ihdr, idat = 8, None, b""
    while pos < len(b):
        n, kind = struct.unpack(">I4s", b[pos:pos + 8])
        data = b[pos + 8:pos + 8 + n]
        if zlib.crc32(kind + data) & 0xFFFFFFFF != struct.unpack(">I", b[pos + 8 + n:pos + 12 + n])[0]:
            return False, f"{path}: bad CRC in {kind}"
        if kind == b"IHDR":
            ihdr = struct.unpack(">IIBBBBB", data)
        elif kind == b"IDAT":
            idat += data
        pos += 12 + n
    if not ihdr or ihdr[2] != 8 or ihdr[3] != 6:
        return False, f"{path}: not 8-bit RGBA ({ihdr})"
    if (w and ihdr[0] != w) or (h and ihdr[1] != h):
        return False, f"{path}: {ihdr[0]}x{ihdr[1]}, want {w}x{h}"
    if len(zlib.decompress(idat)) != ihdr[1] * (1 + 4 * ihdr[0]):
        return False, f"{path}: pixel data doesn't match its size"
    return True, f"{ihdr[0]}x{ihdr[1]}"


def small(src, dst, scale=1.0):
    """A copy for docs/goals/84, PNG-compressed (mojoui.png stores its pixels uncompressed: 12 MB a Simulator picture)."""
    from PIL import Image
    with Image.open(src) as im:
        im = im.convert("RGB")
        if scale != 1.0:
            im = im.resize((int(im.width * scale), int(im.height * scale)))
        im.save(dst, optimize=True)


def pixel(path, x, y):
    from PIL import Image
    with Image.open(path) as im:
        return im.convert("RGB").getpixel((int(x), int(y)))


class LocalServer:
    """A plain-HTTP server on 127.0.0.1 answering every GET with a 14-byte body (GTK and the web: no TLS needed)."""

    BODY = b"phonecheck ok\n"

    def __enter__(self):
        body = self.BODY

        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}/"
        return self

    def __exit__(self, *a):
        self.srv.shutdown()


# ---------------------------------------------------------------- M1

def artifact(example, target):
    name = example[0].upper() + example[1:] + "Mojo"
    d = ROOT / "build" / example / target
    return {"linux": d / example, "web": d / "mojoui_app.so", "mac": d / f"{name}.app/Contents/MacOS/{name}",
            "ios": d / f"{name}.ipa", "sim": d / f"{name}.app/{name}", "android": d / f"{name}.apk"}[target]


def fresh(example, target):
    stamp = ROOT / "build" / example / target / "app.sha256"
    if not stamp.exists() or not artifact(example, target).exists():
        return False
    import hashlib
    return stamp.read_text().strip() == hashlib.sha256((ROOT / "examples" / example / "app.mojo").read_bytes()).hexdigest()


def build_all():
    """scripts/build.sh for each example × target, three at a time: {(example, target): problem or None}."""
    jobs = [(e, t) for e in EXAMPLES for t in TARGETS]
    nobuild = os.environ.get("G84_NOBUILD") == "1"

    def one(job):
        e, t = job
        if nobuild and fresh(e, t):
            return job, None
        r = run(["bash", "scripts/build.sh", e, t], 1800)
        if r.returncode != 0 or not artifact(e, t).exists():
            return job, f"{e} {t}: rc {r.returncode} {tail(r.stdout + r.stderr, 400)}"
        return job, None

    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        return dict(pool.map(one, jobs))


def tbd_symbols(folder):
    out = set()
    for f in Path(folder).glob("*.tbd"):
        for block in re.findall(r"symbols:\s*\[([^\]]*)\]", f.read_text()):
            out |= {s.strip().strip("'") for s in block.split(",") if s.strip()}
    return out


def macho_audit(exe, platform, tbd_dir):
    """(problems, imports): a Mach-O arm64 executable for `platform`, every imported symbol listed by our .tbd stubs."""
    problems = []
    desc = run(["file", str(exe)], 30).stdout
    if "Mach-O 64-bit arm64 executable" not in desc:
        problems.append(f"{exe.name}: not a Mach-O arm64 executable ({tail(desc, 80)})")
    heads = run(["llvm-objdump", "--macho", "--private-headers", str(exe)], 60).stdout
    m = re.search(r"cmd LC_BUILD_VERSION.*?platform (\S+)", heads, re.S)
    if not m or m[1] != platform:
        problems.append(f"{exe.name}: platform {m[1] if m else '?'}, want {platform}")
    imports = {s for s in run(["llvm-nm", "-u", "-j", str(exe)], 60).stdout.split() if s}
    missing = sorted(imports - tbd_symbols(tbd_dir))
    if missing:
        problems.append(f"{exe.name}: {len(missing)} imports no stub lists: {missing[:8]}")
    return problems, imports


def kgen_audit(objdir):
    """The Modular runtime symbols the app's object needs, all defined by the stand-ins linked beside it."""
    objs = sorted(Path(objdir).glob("*.o"))
    app = [o for o in objs if o.name == "app.o"]
    if not app:
        return [f"no app.o in {objdir}"], set()
    need = {s for s in run(["llvm-nm", "-u", "-j", str(app[0])], 60).stdout.split() if s.startswith(("_KGEN_", "_AsyncRT_"))}
    have = set()
    for o in objs:
        if o.name != "app.o":
            have |= set(run(["llvm-nm", "-j", "--defined-only", str(o)], 60).stdout.split())
    missing = sorted(need - have)
    return ([f"{objdir}: runtime symbols no stand-in defines: {missing}"] if missing else []), need


def apk_audit(apk):
    problems = []
    with zipfile.ZipFile(apk) as z:
        names = z.namelist()
        for abi in ("arm64-v8a", "x86_64"):
            if f"lib/{abi}/libmojoui.so" not in names:
                problems.append(f"{apk.name}: no lib/{abi}/libmojoui.so")
        if "classes.dex" not in names:
            problems.append(f"{apk.name}: no classes.dex")
        if not problems:
            tmp = OUT / "apk-lib.so"
            tmp.write_bytes(z.read("lib/arm64-v8a/libmojoui.so"))
            syms = run(["llvm-nm", "-D", "--defined-only", "-j", str(tmp)], 60).stdout.split()
            for want in ("Java_dev_mojoui_MojoActivity_effects", "Java_dev_mojoui_MojoActivity_wakeIn", "Java_dev_mojoui_MojoActivity_touch"):
                if want not in syms:
                    problems.append(f"{apk.name}: libmojoui.so doesn't export {want}")
    return problems


def m1():
    problems, facts = [], []
    r = run(["pixi", "run", "mojo", "run", "-I", ".", "tests/test_hold.mojo"], 600)
    passes = len(re.findall(r"^PASS ", r.stdout, re.M))
    if "HOLD TESTS PASS" not in r.stdout or passes < 8:
        problems.append(f"test_hold: {passes} cases passed: {tail(r.stdout + r.stderr)}")
    facts.append(f"test_hold {passes}/8")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout + r.stderr))
    # libc lint: nothing in a file this goal touched (it fails at the base already, in files this goal leaves alone)
    touched = set(run(["git", "diff", "--name-only", BASE, "--", "mojoui"], 60).stdout.split())
    r = run(["pixi", "run", "python", "scripts/libc_lint.py"], 300)
    mine = [l for l in (r.stdout + r.stderr).splitlines() if any(l.replace(str(ROOT) + "/", "").startswith(t + ":") for t in touched)]
    if mine:
        problems.append(f"libc lint in files goal 84 touched: {mine[:4]}")
    facts.append(f"libc lint: 0 findings in the {len(touched)} mojoui files touched")
    r = run(["pixi", "run", "mojo", "precompile", "mojoui", "-I", ".", "-I", "vendor", "-o", str(OUT / "mojoui.mojoc")], 1200)
    if r.returncode != 0 or not (OUT / "mojoui.mojoc").exists():
        problems.append("mojo precompile mojoui: " + tail("\n".join(l for l in (r.stdout + r.stderr).splitlines() if "error" in l)))
    built = build_all()
    bad = [v for v in built.values() if v]
    problems += bad
    facts.append(f"{len(built) - len(bad)}/{len(built)} builds")
    if not bad:
        n_imports = {}
        for e in EXAMPLES:
            name = e[0].upper() + e[1:] + "Mojo"
            ipa = artifact(e, "ios")
            payload = OUT / f"ipa-{e}"
            shutil.rmtree(payload, ignore_errors=True)
            with zipfile.ZipFile(ipa) as z:
                z.extractall(payload)
            for t, exe, plat, stubs in (("ios", payload / f"Payload/{name}.app/{name}", "ios", ROOT / "apple/sdk/ios"),
                                        ("sim", artifact(e, "sim"), "iossimulator", ROOT / "build" / e / "sim" / "sdk"),
                                        ("mac", artifact(e, "mac"), "macos", ROOT / "apple/sdk/macos")):
                p, imports = macho_audit(exe, plat, stubs)
                problems += p
                n_imports[f"{e}/{t}"] = len(imports)
                kp, _ = kgen_audit(ROOT / "build" / e / t)
                problems += kp
            problems += apk_audit(artifact(e, "android"))
        facts.append("imports " + " ".join(f"{k}={v}" for k, v in sorted(n_imports.items())) + ", 0 unresolved")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M2

def gtk_run(example, steps, env=None, timeout=180):
    import headless
    headless.ensure()
    exe = ROOT / "build" / example / "linux" / example
    if not exe.exists():
        return None, f"no {exe}"
    r = run([str(exe)], timeout, env=dict({"MOJOUI_TEST": steps, "MOJOUI_WINDOW": "390x844", "MOJOUI_ASK_DRY": "1"}, **(env or {})))
    out = r.stdout + r.stderr
    if r.returncode != 0 or "CRITICAL" in out or re.search(r"^TEST: ", out, re.M):
        return None, f"GTK run failed (rc {r.returncode}): {tail(out, 500)}"
    return r, out


def web_run(example, steps, env=None, viewport=(390, 844)):
    import drive
    old = {k: os.environ.get(k) for k in (env or {})}
    os.environ.update(env or {})
    try:
        r, out = drive.web_run(ROOT / "build" / example / "web", steps, viewport=viewport)
    except Exception as e:
        return None, f"web run crashed: {e!r}"
    finally:
        for k, v in old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
    if r.returncode != 0:
        return None, "web page errors: " + tail(out, 500)
    return r, out


BOXES_JS = ("js:[...document.querySelectorAll('#mojoui-root [data-kind]')].map(e => [e.dataset.kind, e.dataset.tag || '-', "
            "...((b) => [Math.round(b.x), Math.round(b.y), Math.round(b.width), Math.round(b.height)])(e.getBoundingClientRect())]"
            ".join(' ')).join('|')")


def m2():
    problems, facts = [], []
    # (a) http_apple: one session and one delegate class, nothing made per request that outlives it
    src = (ROOT / "mojoui/http_apple.mojo").read_text()
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    for bad in ("data_block(", "global_block(", "sessionWithConfiguration:\"", "completionHandler"):
        if bad in code:
            problems.append(f"http_apple still calls {bad}")
    for want in ("objc_sync_enter", "sessionWithConfiguration:delegate:delegateQueue:", "objc_setAssociatedObject", "URLSession:task:didCompleteWithError:"):
        if want not in code:
            problems.append(f"http_apple: no {want}")
    if code.count("sessionWithConfiguration:delegate:delegateQueue:") != 1:
        problems.append("http_apple: more than one place makes a session")
    # (b) web vs GTK: phonecheck's unfilled VStack of filling canvases, measured on both
    widths = {}
    for host, fn in (("gtk", gtk_run), ("web", web_run)):
        r, out = fn("phonecheck", "wait:2000;tags:reveal" + (";quit" if host == "gtk" else ""), {"PHONECHECK_URL": "http://127.0.0.1:9/"})  # (2 s: a loaded machine lays the first screen out late)
        if r is None:
            problems.append(f"{host}: {out}")
            continue
        t = tags(out).get("reveal")
        widths[host] = t[2] if t else 0
        if not t or t[2] < CANVAS_MIN_PX:
            problems.append(f"{host}: the reveal canvas is {t[2] if t else 'not'} px wide at 390 (want ≥ {CANVAS_MIN_PX})")
    if len(widths) == 2 and abs(widths["gtk"] - widths["web"]) > TAB_TOLERANCE:
        problems.append(f"web {widths['web']} px vs GTK {widths['gtk']} px")
    facts.append("reveal canvas " + " ".join(f"{k}={v}px" for k, v in widths.items()))
    # the pages that were right stay right: hello, layout, gallery on the web as with the base's web.py (docs/goals/84/web-base-*)
    for e in ("hello", "layout", "gallery"):
        if not artifact(e, "web").exists() and run(["bash", "scripts/build.sh", e, "web"], 900).returncode != 0:
            problems.append(f"couldn't build {e} for the web")
            continue
        r, out = web_run(e, "")
        if r is None:
            problems.append(f"{e} web: {out}")
            continue
        now = [l for l in out.splitlines() if not l.startswith(("NATIVE:", "CSP:", "PHONECHECK:", "ASK:"))]
        base = (SHOTS / f"web-base-{e}.txt").read_text().splitlines()
        if now != base:
            diff = [f"{a!r}→{b!r}" for a, b in zip(base, now) if a != b][:3]
            problems.append(f"{e} web page changed against the base: {diff or (len(base), len(now))}")
    # and their geometry: every view's kind, tag and box on the page, as the base's web.py laid it out (git show b03d81c9:…,
    # docs/goals/84/web-base-*-boxes.txt); todo's Scroll of rows among them (goal 84 review: text alone can't see layout)
    for e in ("hello", "layout", "gallery", "todo"):
        if not artifact(e, "web").exists() and run(["bash", "scripts/build.sh", e, "web"], 900).returncode != 0:
            problems.append(f"couldn't build {e} for the web")
            continue
        r, out = web_run(e, BOXES_JS)
        line = next((l for l in out.splitlines() if l.startswith("JS: ")), None) if r is not None else None
        if line is None:
            problems.append(f"{e} web geometry: {tail(out)}")
            continue
        import json
        now = json.loads(line[4:]).split("|")
        base = (SHOTS / f"web-base-{e}-boxes.txt").read_text().splitlines()
        if now != base:
            diff = [f"{a!r}→{b!r}" for a, b in zip(base, now) if a != b][:3]
            problems.append(f"{e}'s web geometry changed against the base: {diff or (len(base), len(now))}")
    facts.append("hello/layout/gallery web pages and hello/layout/gallery/todo geometry identical to the base's")
    # GTK smoke: hello's taps and layout's screen as before
    r, out = gtk_run("hello", "tap:Greet;tap:Greet")
    if r is None or "Hello, Ada! (click 2)" not in out:
        problems.append("GTK hello: " + tail(out))
    if not artifact("layout", "linux").exists():
        run(["bash", "scripts/build.sh", "layout", "linux"], 1200)
    r, out = gtk_run("layout", "wait:500")
    if r is None or "LABEL:" not in out:
        problems.append("GTK layout: " + tail(out))
    facts.append("GTK hello (click 2) and layout up")
    # (c) the UIKit driver: GTK's step words in UIKit's own host (run for real in M4M)
    ui = (ROOT / "mojoui/hosts/uikit.mojo").read_text()
    for want in ('"tap"', '"pressat"', '"liftat"', '"holdat"', '"wait"', '"shot"', '"tags"', '"quit"', '"VIEW: "', '"TAG: "', "MOJOUI_TEST",
                 "drawViewHierarchyInRect:afterScreenUpdates:", "sendActionsForControlEvents:"):
        if want not in ui:
            problems.append(f"uikit.mojo: no {want}")
    facts.append("UIKit MOJOUI_TEST driver in source (its run: M4M)")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- the Mac

class MacLock:
    """~/.cache/omx-mac.lock, as scripts/mac-ssh holds it (one Mac, every worktree's checkers), 45 minutes at most."""

    def __enter__(self):
        LOCK.parent.mkdir(parents=True, exist_ok=True)
        self.f = open(LOCK, "a")
        deadline = time.time() + 2700
        while True:
            try:
                fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return self
            except OSError:
                if time.time() > deadline:
                    raise TimeoutError("the Mac lock stayed taken 45 minutes")
                time.sleep(5)

    def __exit__(self, *a):
        fcntl.flock(self.f, fcntl.LOCK_UN)
        self.f.close()


def ssh(cmd, timeout=600, stdin=None):
    try:
        return subprocess.run(["ssh", "-i", MAC_KEY, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", MAC, cmd],
                              capture_output=True, text=True, errors="replace", timeout=timeout, input=stdin)
    except subprocess.TimeoutExpired as x:
        return subprocess.CompletedProcess(cmd, 124, str(x.stdout or ""), "timeout")


def scp(src, dst, timeout=600):
    return subprocess.run(["scp", "-q", "-i", MAC_KEY, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", *src, dst],
                          capture_output=True, text=True, errors="replace", timeout=timeout)


def mac_up():
    r = ssh("uname -sm && sw_vers -productVersion", 30)
    return r.stdout.strip() if r.returncode == 0 and "Darwin" in r.stdout else None


def build_probe():
    """tests/http_apple_probe.mojo as a macOS command-line program, linked here (ld64.lld), signed ad hoc."""
    d = OUT / "probe"
    d.mkdir(parents=True, exist_ok=True)
    for o in d.glob("*.o"):
        o.unlink()
    steps = [["pixi", "run", "mojo", "build", "-I", ".", "-I", "vendor", "tests/http_apple_probe.mojo", "-D", "MOJOUI_APPLE_HTTP",
              "--target-triple", "arm64-apple-macosx14.0", "--emit", "object", "-o", str(d / "probe.o")]]
    for f in ("mojo_rt", "mac_rt", "no_gpu_rt"):
        steps.append(["pixi", "run", "mojo", "build", f"mojoui/hosts/{f}.mojo", "--target-triple", "arm64-apple-macosx14.0", "--emit", "object", "-o", str(d / f"{f}.o")])
    for s in steps:
        r = run(s, 900)
        if r.returncode != 0:
            return None, tail(r.stdout + r.stderr)
    exe = d / "http_apple_probe"
    r = run(["pixi", "run", "ld64.lld", "-arch", "arm64", "-e", "_mojo_entry", "-dead_strip", "-no_adhoc_codesign", "-platform_version", "macos", "14.0", "26.0",
             "-o", str(exe), *map(str, sorted(d.glob("*.o"))), *map(str, sorted((ROOT / "apple/sdk/macos").glob("*.tbd")))], 300)
    if r.returncode != 0:
        return None, "link: " + tail(r.stdout + r.stderr)
    run(["rcodesign", "sign", str(exe)], 120)
    return exe, ""


def m2m():
    if os.environ.get("G84_NO_MAC") == "1":
        return "BLOCKED", "G84_NO_MAC=1"
    exe, why = build_probe()
    if exe is None:
        return "FAIL", "the probe didn't build: " + why
    with MacLock():
        if not mac_up():
            return "BLOCKED", "Mac unreachable"
        ssh(f"mkdir -p {MAC_DIR}/www && echo hello-g84 > {MAC_DIR}/www/index.html")
        if scp([str(exe)], f"{MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        hang = "import socket; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', 8766)); s.listen(256); held = []\nwhile True: held.append(s.accept()[0])"
        r = ssh(f"cd {MAC_DIR} && (python3 -m http.server 8765 --bind 127.0.0.1 -d www >/dev/null 2>&1 & echo $! > srv.pid) && "
                f"(ulimit -n 4096; python3 -c \"{hang}\" >/dev/null 2>&1 & echo $! > hang.pid) && sleep 1.5 && "
                f"PROBE_N=1000 PROBE_HANG_URL=http://127.0.0.1:8766/ PROBE_REFUSED_URL=http://127.0.0.1:8767/ ./http_apple_probe; "
                f"kill $(cat srv.pid) $(cat hang.pid) 2>/dev/null; true", 1800)
    (OUT / "probe.txt").write_text(r.stdout + r.stderr)
    f = {m[0]: int(m[1]) for m in re.findall(r"^FACT (\S+) (-?\d+)", r.stdout, re.M)}
    problems = []
    # (each case: three rounds after a warm-up of its own kind, the median of the rounds per request; the worst case counts)
    want_ok = {"base_ok": 5000, "base_timeout_ok": 300, "base_refused_ok": 1200, "base_burst_ok": 16000, "new_ok": 5000, "old_block_ok": 3000, "timeout_ok": 300, "refused_ok": 1200, "burst_ok": 16000}
    bad_ok = {k: f.get(k, 0) for k, v in want_ok.items() if f.get(k, 0) != v}
    if bad_ok:
        problems.append(f"requests that didn't go as they should (want {want_ok}): {bad_ok}: {tail(r.stdout + r.stderr)}")
    # (beyond the control: the same shared session driven with nothing of ours allocated per request keeps Foundation's own
    # task bookkeeping; the transport is judged by what it keeps beyond that, D-9017)
    base = f.get("base_bytes_per_request", 1 << 30)
    control = {"new": "base", "timeout": "base_timeout", "refused": "base_refused", "burst": "base_burst"}
    kept = {k: f.get(f"{k}_bytes_per_request", 1 << 30) - f.get(f"{c}_bytes_per_request", 1 << 30) for k, c in control.items()}
    worst = max(kept.values())
    if worst > LEAK_NEW_MAX:
        problems.append(f"the new transport kept up to {worst} bytes a request beyond its control (want ≤ {LEAK_NEW_MAX}): {kept}")
    if min(kept.values()) < -LEAK_NEW_MAX:  # (far below its control: the control isn't measuring the same thing, and could hide a leak)
        problems.append(f"a case kept {min(kept.values())} bytes a request less than its control: the control doesn't match: {kept}")
    if f.get("old_block_bytes_per_request", 0) - base < LEAK_OLD_MIN:
        problems.append(f"the old block's leak didn't show beyond the control ({f.get('old_block_bytes_per_request')} vs {base}): the probe can't tell")
    rounds = {k: re.search(rf"^FACT {k}_rounds (\S+)", r.stdout, re.M) for k in ("base", "new", "old_block", "base_timeout", "timeout", "base_refused", "refused", "base_burst", "burst")}
    said = ("bytes kept per request after 8 s, median of the rounds (5 for the GETs and the bursts, 3 for the rest): "
            + ", ".join(f"{k} {f.get(k + '_bytes_per_request')} ({m[1] if m else '?'})" for k, m in rounds.items())
            + f"; beyond each control: {kept}; the acid test's session + block per request: {f.get('old_bytes_per_request')}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or said


# ---------------------------------------------------------------- M3

def m3():
    problems = []
    src = (ROOT / "examples/phonecheck/app.mojo").read_text()
    lines = src.count("\n")
    if lines >= APP_LINES_MAX:
        problems.append(f"{lines} lines (want < {APP_LINES_MAX})")
    code = "\n".join(l.split("#")[0] for l in src.splitlines())
    words = sorted({m.lower() for m in GAME_WORDS.findall(code)})
    if words:
        problems.append(f"game words in the code: {words}")
    for want, why in (("TabBar(", "TabBar"), ("Hold()", "Hold"), (".gesture(", "Hold reading gestures"), ("Http()", "Http"),
                      ("Every(", "App.every"), ("write_file(", "devicefile"), ("ensure_dir(", "devicefile folders"),
                      (".haptic(", "SystemAsks.haptic"), (".share(", "SystemAsks.share"), ("HOLD_CANCELLED", "a cancelled touch"),
                      ("on_frame=", "frames while held (confirm at 0.6 s)")):
        if want not in code:
            problems.append(f"no {why}")
    if "VStack(items, spacing=14)" not in code:
        problems.append("its tab bodies aren't the unfilled VStack D-9006 is about")
    plats = (ROOT / "examples/phonecheck/platforms").read_text().split()
    if sorted(plats) != sorted(TARGETS):
        problems.append(f"platforms file lists {plats}")
    missing = [t for t in TARGETS if not artifact("phonecheck", t).exists()]
    if missing:
        problems.append(f"not built for {missing} (M1 builds them)")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"{lines} lines; TabBar, Hold (reveal, 0.6 s confirm, cancel), Http + every, devicefile PNG, haptic, share; built for all six"


# ---------------------------------------------------------------- M4: GTK and the web

def steps_for(shot_dir, host):
    d = f"{shot_dir}/{host}"
    return ("wait:1500;tags:;pressat:reveal=500,500;wait:500;" f"shot:{d}-held.png;liftat:reveal=500,500;wait:300;shot:{d}-sealed.png;"
            "tap:Confirm;tags:confirm;holdat:confirm=500,500,100;holdat:confirm=500,500,900;" f"shot:{d}-confirm.png;"
            "tap:Net;wait:2500;" f"shot:{d}-net.png;tap:Files;tap:Write PNG;tap:Buzz;tags:;shot:{d}-files.png;tap:Share")


def judge_flow(out, host, http_bytes=None):
    """The phone flow's facts from `PHONECHECK:` and `ASK:` lines: problems."""
    p = []
    if "PHONECHECK: revealed while held" not in out:
        p.append("no reveal while held")
    sealed = ints(r"PHONECHECK: sealed after (\d+) ms", out)
    if not sealed or sealed[0] < 400:
        p.append(f"not sealed again after the hold ({sealed})")
    refused = ints(r"PHONECHECK: refused a (\d+) ms tap", out)
    if not refused or refused[0] >= CONFIRM_MS:
        p.append(f"a quick tap wasn't refused ({refused})")
    confirmed = ints(r"PHONECHECK: confirmed after (\d+) ms", out)
    if len(confirmed) != 1 or not CONFIRM_MS <= confirmed[0] < CONFIRM_MS + 250:
        p.append(f"the 0.9 s hold should confirm once, at 0.6 s, finger still down: {confirmed}")
    m = re.search(r"PHONECHECK: http (\d+) (\d+) bytes", out)
    if not m or m[1] != "200" or (http_bytes is not None and int(m[2]) != http_bytes) or int(m[2]) == 0:
        p.append(f"the GET didn't answer 200 ({m.group(0) if m else 'no reply'})")
    ticks = ints(r"PHONECHECK: tick (\d+)", out)
    if not ticks or max(ticks) < 3:
        p.append(f"the clock didn't tick ({max(ticks) if ticks else 0})")
    if len(re.findall(r"^ASK: haptic ", out, re.M)) < 4:
        p.append("fewer than 4 haptics asked")
    if not re.search(r"^ASK: share ", out, re.M):
        p.append("no share asked")
    return p, (max(ticks) if ticks else 0)


def judge_layout(t, width):
    p = []
    tabs = [t.get(f"tab-{k}") for k in ("hold", "confirm", "net", "files")]
    if None in tabs:
        return [f"tabs not all shown: {sorted(t)}"]
    ws = [x[2] for x in tabs]
    if max(ws) - min(ws) > TAB_TOLERANCE or min(ws) < TAB_MIN or min(x[3] for x in tabs) < TAB_MIN:
        p.append(f"tabs {ws} wide, {[x[3] for x in tabs]} tall (equal within {TAB_TOLERANCE}, ≥ {TAB_MIN})")
    if abs(sum(ws) - width) > 2 * TAB_TOLERANCE:
        p.append(f"the tabs span {sum(ws)} of {width}")
    for c in ("reveal", "picture"):
        if c in t and t[c][2] < max(COLLAPSED_PX, CANVAS_MIN_PX if width <= 402 else 0):
            p.append(f"{c} canvas {t[c][2]} px wide")
    return p


def judge_shots(held, sealed, rect, scale):
    """The reveal canvas shows the secret (blue) while held and the sealed bars after."""
    x, y = (rect[0] + 10) * scale, (rect[1] + rect[3] / 2) * scale
    a, b = pixel(held, x, y), pixel(sealed, x, y)
    p = []
    if not (a[2] > 110 and a[2] > a[0] + 60):
        p.append(f"held picture at the card isn't the revealed blue: {a}")
    if not (b[2] < 100):
        p.append(f"sealed picture at the card is still blue: {b}")
    return p


def m4():
    problems, facts = [], []
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = OUT / "m4"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    with LocalServer() as srv:
        for host, fn in (("gtk", gtk_run), ("web", web_run)):
            files = work / host
            files.mkdir()
            r, out = fn("phonecheck", steps_for(str(work), host), {"PHONECHECK_URL": srv.url, "PHONECHECK_OUT": str(files)})
            (OUT / f"m4-{host}.txt").write_text(out)
            if r is None:
                problems.append(f"{host}: {out}")
                continue
            p, ticks = judge_flow(out, host, len(LocalServer.BODY))
            t = tags(out)
            p += judge_layout(t, 390)
            ok, why = png_ok(files / "phonecheck.png", 120, 80)
            if not ok:
                p.append("the written PNG: " + why)
            held, sealed = work / f"{host}-held.png", work / f"{host}-sealed.png"
            if held.exists() and sealed.exists() and "reveal" in t:
                p += judge_shots(held, sealed, t["reveal"], 1)
            else:
                p.append("no held/sealed pictures")
            for f in sorted(work.glob(f"{host}-*.png")):
                shutil.copyfile(f, SHOTS / f.name)
            problems += [f"{host}: {x}" for x in p]
            facts.append(f"{host}: reveal {t.get('reveal', (0, 0, 0))[2]} px, tabs {[t[k][2] for k in t if k.startswith('tab-')]}, ticks {ticks}, PNG {why}")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4A: the Android emulator

def m4a():
    import android_drive as ad
    sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Android/Sdk"))
    if not (sdk / "emulator/emulator").exists():
        return "BLOCKED", f"no Android emulator in {sdk}"
    apk = artifact("phonecheck", "android")
    if not apk.exists():
        return "FAIL", "no phonecheck APK (M1)"
    others = run(["pgrep", "-fa", "qemu-system"], 10).stdout.strip()
    if others:  # (one this check didn't start belongs to another run: never installed on, never killed)
        return "BLOCKED", "an emulator is already running (another run's): not disturbed"
    started = True
    problems, facts = [], []
    try:
        r, out = ad.android_run("phonecheck", "", shot=str(SHOTS / "android-start.png"))
        if r.returncode != 0:
            return "FAIL", "phonecheck didn't come up: " + tail(out)
        scale = ad.density()

        def box(tag):
            for n in ad.nodes(ad.dump()):
                if n["desc"] == tag:
                    return n
            return None

        def labels():
            return [n["text"] for n in ad.nodes(ad.dump()) if n["cls"].endswith("TextView")]

        def hold(n, ms, shot=None):
            x, y = ad.centre(n)
            t = threading.Thread(target=lambda: ad.adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), str(ms), timeout=60))
            t.start()
            if shot:
                time.sleep(min(ms, 2000) / 2000)
                Path(shot).write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
            t.join()
            time.sleep(0.8)

        reveal = box("reveal")
        if reveal is None:
            return "FAIL", "no view tagged reveal on Android: " + tail(out)
        w = (reveal["bounds"][2] - reveal["bounds"][0]) / scale
        if w < CANVAS_MIN_PX:
            problems.append(f"reveal canvas {w:.0f} dp wide")
        hold(reveal, 1500, SHOTS / "android-held.png")
        if "Sealed again" not in labels():
            problems.append(f"after a 1.5 s long-press: {labels()}")
        x1, y1, x2, y2 = reveal["bounds"]  # (device pixels, as the screencap)
        held_px = pixel(SHOTS / "android-held.png", x1 + 12, (y1 + y2) / 2)
        if not (held_px[2] > 110 and held_px[2] > held_px[0] + 60):
            problems.append(f"mid-press the card isn't the revealed blue: {held_px}")
        Path(SHOTS / "android-sealed.png").write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
        sealed_px = pixel(SHOTS / "android-sealed.png", x1 + 12, (y1 + y2) / 2)
        if sealed_px[2] >= 100:
            problems.append(f"after the press the card is still blue: {sealed_px}")
        ad.step("tap:Confirm", scale)
        confirm = box("confirm")
        if confirm is None:
            problems.append("no confirm canvas")
        else:
            x, y = ad.centre(confirm)
            ad.adb("shell", "input", "tap", str(x), str(y))
            time.sleep(0.8)
            if "Hold 0.6 s to confirm" not in labels():
                problems.append(f"a quick tap wasn't refused: {labels()}")
            hold(confirm, 1300)
            ls = labels()
            if not any(l.startswith("Confirmed (1)") for l in ls) or "Confirmed 1 times" not in ls:
                problems.append(f"a 1.3 s long-press didn't confirm once: {ls}")
        ad.step("tap:Net", scale)
        time.sleep(3.5)
        ls = labels()
        tick = max([int(m) for l in ls for m in re.findall(r"^Tick (\d+)$", l)] or [0])
        if tick < 3:
            problems.append(f"the clock didn't tick on Android (Tick {tick}): no effects loop")
        reply = [l for l in ls if l.startswith(("HTTP ", "GET failed"))]
        if not reply:
            problems.append(f"no HTTP reply reached update(): {ls}")
        ad.step("tap:Files", scale)
        ad.step("tap:Write PNG", scale)
        ad.step("tap:Share", scale)
        time.sleep(0.8)
        ls = labels()
        written = [l for l in ls if l.endswith("phonecheck.png") and l.startswith("/")]
        if not written:
            problems.append(f"no PNG path shown after Write PNG: {ls}")
        else:  # (the file itself, read out of the app's private folder: run-as for a debuggable build, else the emulator's su)
            pulled = OUT / "android-phonecheck.png"
            got = subprocess.run([ad.ADB, "exec-out", "run-as", "dev.mojoui.phonecheck", "cat", written[0]], capture_output=True).stdout
            if not got.startswith(b"\x89PNG"):
                got = subprocess.run([ad.ADB, "exec-out", "su", "0", "cat", written[0]], capture_output=True).stdout
            pulled.write_bytes(got)
            ok, why = png_ok(pulled, 120, 80)
            if not ok:
                problems.append("the PNG written on Android: " + why)
        if not any(l == "Share: not on Android yet: share" for l in ls):
            problems.append(f"the share ask wasn't answered: {ls}")
        Path(SHOTS / "android-files.png").write_bytes(subprocess.run([ad.ADB, "exec-out", "screencap", "-p"], capture_output=True).stdout)
        log = ad.adb("logcat", "-d", "-s", "mojoui:*", timeout=60)
        if "ASK: haptic" not in log:
            problems.append("no ASK: haptic in logcat")
        facts.append(f"Android {ad.adb('shell', 'getprop', 'ro.build.version.release').strip()}: reveal {w:.0f} dp; 1.5 s long-press revealed and re-sealed; "
                     f"quick tap refused; 1.3 s press confirmed once; Tick {tick} (effects loop); {reply[0] if reply else ''}; "
                     f"PNG {written[0] if written else '?'} (120×80, valid), share answered 'not on Android yet'")
        # the Android host's other apps didn't change: goal 7's own Android checks (hello's taps, gallery and todo identical to
        # GTK after real input, layout's boxes against GTK's), run on this emulator against today's host (goal 84 review)
        ad.adb("shell", "am", "force-stop", "dev.mojoui.phonecheck")
        jobs = [(e, t) for e in ("hello", "gallery", "todo", "layout") for t in ("android", "linux") if not fresh(e, t)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            built = list(pool.map(lambda j: (j, run(["bash", "scripts/build.sh", j[0], j[1]], 1800).returncode), jobs))
        problems += [f"couldn't build {j[0]} for {j[1]}" for j, rc in built if rc != 0]
        import importlib.util
        spec = importlib.util.spec_from_file_location("goal7", ROOT / "docs/goals/07-check.py")
        g7 = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(g7)
        for name in ("m2", "m3", "m4", "m5"):
            try:
                ok, said = getattr(g7, name)()
            except Exception as e:
                ok, said = False, f"crashed: {e!r}"
            if not ok:
                problems.append(f"goal 7 {name.upper()} on today's Android host: {tail(said)}")
        facts.append("goal 7's Android M2–M5 (hello, gallery, todo, layout against GTK) still pass")
    finally:
        ad.adb("shell", "am", "force-stop", "dev.mojoui.phonecheck")
        if started:
            ad.adb("emu", "kill", timeout=60)
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M4M: the owner's Mac (iOS Simulator, AppKit)

SIM_STEPS = ("wait:1500;tags:;pressat:reveal=500,500;wait:500;shot:held.png;liftat:reveal=500,500;wait:300;shot:sealed.png;"
             "tap:Confirm;holdat:confirm=500,500,100;holdat:confirm=500,500,900;shot:confirm.png;tap:Net;wait:3000;shot:net.png;"
             "tap:Files;tap:Write PNG;tap:Buzz;tags:;shot:files.png;tap:Share;wait:1500;shot:share.png;quit")
MAC_STEPS = "wait:2500;tap:Net;wait:3500;tap:Files;tap:Write PNG;tap:Buzz;wait:1000"

SIM_SCRIPT = r"""set -u
cd ~/{dir}
mkdir -p sim && unzip -oq -d sim PhonecheckMojo-sim.zip  # (its own folder: the Mac's zip holds a PhonecheckMojo.app too)
UDID=$(xcrun simctl list devices booted | grep -o '[0-9A-F-]\{{36\}}' | head -1)
BOOTED=1
if [ -z "$UDID" ]; then BOOTED=0; UDID=$(xcrun simctl list devices available | grep -m1 'iPhone' | grep -o '[0-9A-F-]\{{36\}}'); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null; fi
echo "SIM: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"
echo "MACLOAD: $(uptime | sed 's/^ *//')"
xcrun simctl install "$UDID" sim/PhonecheckMojo.app
: > sim-out.txt; : > sim-err.txt
SIMCTL_CHILD_MOJOUI_TEST='{steps}' xcrun simctl launch --terminate-running-process --stdout="$PWD/sim-out.txt" --stderr="$PWD/sim-err.txt" "$UDID" com.mojoui.phonecheck
for i in $(seq 1 90); do grep -q 'TEST: done' sim-out.txt && break; sleep 1; done
sleep 1
mkdir -p simshots && find simshots -name '*.png' -delete
grep '^SHOT: ' sim-out.txt | awk '{{print $2}}' | while read -r f; do cp "$f" simshots/; done
xcrun simctl uninstall "$UDID" com.mojoui.phonecheck  # (its container, and the pictures in it, go with it: copied out first)
[ "$BOOTED" = 1 ] || xcrun simctl shutdown "$UDID"
cat sim-out.txt
echo "--- stderr"; tail -5 sim-err.txt
"""

MAC_SCRIPT = r"""set -u
cd ~/{dir}
mkdir -p mac && unzip -oq -d mac PhonecheckMojo-mac.zip
mkdir -p report
before=$(ls -d ~/Desktop/omxcode-report-* 2>/dev/null | wc -l)
env MOJOUI_TEST='{steps}' MOJOUI_REPORT_DIR="$PWD/report" MOJOUI_ASK_DRY=1 PHONECHECK_OUT="$PWD/macout" ./mac/PhonecheckMojo.app/Contents/MacOS/PhonecheckMojo > mac-out.txt 2>&1 &
pid=$!
for i in $(seq 1 60); do kill -0 $pid 2>/dev/null || break; sleep 1; done
kill $pid 2>/dev/null
after=$(ls -d ~/Desktop/omxcode-report-* 2>/dev/null | wc -l)
echo "DESKTOP: $before before, $after after"
cat mac-out.txt | grep -v '^ *$' | tail -60
"""


def m4m():
    if os.environ.get("G84_NO_MAC") == "1":
        return "BLOCKED", "G84_NO_MAC=1"
    sim_zip = ROOT / "build/phonecheck/sim/PhonecheckMojo-sim.zip"
    mac_zip = ROOT / "build/phonecheck/mac/PhonecheckMojo-mac.zip"
    if not sim_zip.exists() or not mac_zip.exists():
        return "FAIL", "no sim or mac build of phonecheck (M1)"
    problems, facts = [], []
    with MacLock():
        system = mac_up()
        if not system:
            return "BLOCKED", "Mac unreachable"
        ssh(f"mkdir -p {MAC_DIR}")
        if scp([str(sim_zip), str(mac_zip)], f"{MAC}:{MAC_DIR}/").returncode != 0:
            return "BLOCKED", "Mac unreachable (copy failed)"
        r = ssh("bash -s", 600, stdin=SIM_SCRIPT.format(dir=MAC_DIR, steps=SIM_STEPS))
        sim = r.stdout + r.stderr
        (OUT / "m4m-sim.txt").write_text(sim)
        shots = re.findall(r"^SHOT: (\S+) (\d+)x(\d+)", sim, re.M)
        got = OUT / "sim"
        shutil.rmtree(got, ignore_errors=True)
        got.mkdir(parents=True)
        for path, _, _ in shots:
            scp([f"{MAC}:{MAC_DIR}/simshots/{Path(path).name}"], str(got) + "/")
        r = ssh("bash -s", 300, stdin=MAC_SCRIPT.format(dir=MAC_DIR, steps=MAC_STEPS))
        mac = r.stdout + r.stderr
        (OUT / "m4m-mac.txt").write_text(mac)
    # the simulator
    if "TEST: done" not in sim:
        problems.append("sim: the steps didn't finish: " + tail(sim, 500))
    else:
        p, ticks = judge_flow(sim, "sim")
        if "PHONECHECK: shared shown" not in sim:
            p.append("the share sheet wasn't shown")
        t = tags(sim)
        width = t.get("tabbar", (0, 0, 402, 0))[2]
        p += judge_layout(t, width)
        held, sealed = got / "held.png", got / "sealed.png"
        if held.exists() and sealed.exists() and "reveal" in t:
            scale = int(shots[0][1]) / width if shots else 3
            p += judge_shots(held, sealed, t["reveal"], scale)
        else:
            p.append("the simulator's held/sealed pictures didn't come back")
        notes = re.findall(r'^VIEW: text note "([^"]*)"', sim, re.M)
        if not notes or notes[-1] != "Share: shown":  # (the tap set "Sharing…": the answer must land after it, D-9008 review)
            p.append(f"the share's answer didn't land last: note {notes[-1:] or '?'}")
        if not re.search(r"^PRESENTED: UIActivityViewController", sim, re.M):  # (UIKit's own word that the sheet is up)
            p.append("UIKit presented no UIActivityViewController")
        if (got / "share.png").exists() and (got / "files.png").exists():  # (and the picture: the sheet covers the lower screen;
            from PIL import Image, ImageChops, ImageStat  # iOS 27 sheets don't dim the app, so brightness says nothing)
            with Image.open(got / "files.png") as a, Image.open(got / "share.png") as b:
                box = (0, int(a.height * 0.6), a.width, int(a.height * 0.9))
                d = ImageChops.difference(a.convert("L").crop(box), b.convert("L").crop(box))
                changed = sum(d.point(lambda v: 255 if v > 30 else 0).histogram()[255:]) / (d.width * d.height)
            if changed < 0.05:  # (a white sheet over a white app: count the pixels that changed, not the mean)
                p.append(f"the lower screen didn't change under the share sheet ({changed:.1%} of its pixels)")
        else:
            p.append("no files/share pictures")
        for f in sorted(got.glob("*.png")):
            small(f, SHOTS / f"sim-{f.name}", 0.5)
        problems += [f"sim: {x}" for x in p]
        dev = re.search(r"^SIM: (.*)$", sim, re.M)
        m = re.search(r"PHONECHECK: http (\d+) (\d+) bytes", sim)
        facts.append(f"iOS Simulator ({dev[1] if dev else '?'}) driven by MOJOUI_TEST through UIKit's host: reveal/seal, refused tap, confirm at "
                     f"{ints(r'confirmed after (\d+) ms', sim)} ms, https://example.com {m[1] if m else '?'} ({m[2] if m else 0} bytes) via NSURLSession, "
                     f"Tick {ticks}, PNG, share sheet shown, {len(shots)} UIKit screenshots")
    # AppKit (the Linux-made .app)
    if "DESKTOP:" not in mac:
        problems.append("mac: no run: " + tail(mac))
    else:
        d = re.search(r"DESKTOP: (\d+) before, (\d+) after", mac)
        if d and d[1] != d[2]:
            problems.append("mac: a report folder appeared on the Desktop")
        m = re.search(r"PHONECHECK: http (\d+) (\d+) bytes", mac)
        ticks = ints(r"PHONECHECK: tick (\d+)", mac)
        if not m or m[1] != "200":
            problems.append(f"mac: https GET {m.group(0) if m else 'no reply'}")
        if not ticks or max(ticks) < 3:
            problems.append(f"mac: the clock didn't tick ({ticks[-1:] or 0})")
        if "PHONECHECK: png " not in mac:
            problems.append("mac: no PNG written")
        if not re.search(r"^ASK: haptic", mac, re.M):
            problems.append("mac: no haptic asked")
        facts.append(f"Mac ({system}) AppKit from the Linux-made .app: https {m[1] if m else '?'} via NSURLSession, Tick {max(ticks) if ticks else 0}, PNG written, no Desktop folder")
    return ("FAIL" if problems else "PASS"), "; ".join(problems or facts)


# ---------------------------------------------------------------- M5

def m5():
    problems = []
    r = run(["pixi", "run", "python", "scripts/components.py", "--check"], 300)
    if r.returncode != 0:
        problems.append("components.md stale: " + tail(r.stdout + r.stderr))
    comp = (ROOT / "docs/components.md").read_text()
    if "phonecheck" not in comp:
        problems.append("components.md doesn't cite phonecheck")
    exp = (ROOT / "EXPERIMENTS.md").read_text()
    if "Goal 84" not in exp[:20000] or "KGEN" not in exp[:20000] or "MOJOUI_TEST" not in exp[:20000]:
        problems.append("EXPERIMENTS.md has no goal 84 entry at the top (KGEN audit, the Simulator's MOJOUI_TEST run)")
    dec = (ROOT / "docs/decisions.md").read_text()
    ids = re.findall(r"^- (D-90\d\d) ", dec, re.M)
    if len(ids) < 8:
        problems.append(f"decisions D-9001…: {len(ids)}")
    r = run(["pixi", "run", "python", "scripts/decisions_lint.py"], 120)
    if r.returncode != 0:
        problems.append("decisions lint: " + tail(r.stdout))
    rep = ROOT / "docs/goals/84-report.md"
    if not rep.exists():
        problems.append("no docs/goals/84-report.md")
    else:
        t = rep.read_text()
        if not re.search(r"^Reviewer: PASS\b", t, re.M):  # (a line of its own, copied from the reviewer's verdict)
            problems.append("the report doesn't record the reviewer's PASS")
    for g in ("85", "86", "87"):
        if not (ROOT / f"docs/goals/{g}-draft.md").exists():
            problems.append(f"no docs/goals/{g}-draft.md")
    return ("FAIL" if problems else "PASS"), "; ".join(problems) or f"components.md current, EXPERIMENTS.md, {len(ids)} decisions, report with reviewer PASS, goals 85–87 drafted"


ALL = {"M1": m1, "M2": m2, "M2M": m2m, "M3": m3, "M4": m4, "M4A": m4a, "M4M": m4m, "M5": m5}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    bad = False
    for k in sys.argv[1:] or list(ALL):
        if k not in ALL:
            print(f"{k}: BLOCKED  no such milestone (have {' '.join(ALL)})", flush=True)
            continue
        t0 = time.time()
        try:
            verdict, why = ALL[k]()
        except TimeoutError as e:
            verdict, why = "BLOCKED", str(e)
        except Exception as e:
            import traceback
            traceback.print_exc()
            verdict, why = "FAIL", f"{type(e).__name__}: {e}"
        print(f"{k}: {verdict}  {why}  ({time.time() - t0:.0f} s)", flush=True)
        bad = bad or verdict == "FAIL"
    sys.exit(1 if bad else 0)
