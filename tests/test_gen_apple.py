"""scripts/gen_apple.sh (goal 101 review, D-8958): a generator that doesn't build fails, even with an old binary of it left in
build/ that would write matching files; a committed file that differs fails --check; matching files pass; and scripts/build.sh's
Mac build refuses to start when the app's Apple files fail the check.
    pixi run python tests/test_gen_apple.py
"""
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "build" / "test-gen-apple"

GOOD = '''from std.sys import argv


def main() raises:
    var out = String(argv()[1])
    with open(out + "/Intents.swift", "w") as f:
        f.write("// generated\\n")
    with open(out + "/Info.extra.plist", "w") as f:
        f.write("<!-- generated -->\\n")
'''


def case(name, gen_src, intents, plist):
    d = BASE / name
    d.mkdir(parents=True, exist_ok=True)
    (d / "gen_apple.mojo").write_text(gen_src)
    (d / "Intents.swift").write_text(intents)
    (d / "Info.extra.plist").write_text(plist)
    return d


def gen(app, d, *args):
    r = subprocess.run(["bash", "scripts/gen_apple.sh", app, *args], cwd=ROOT, capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, GEN_APPLE_DIR=str(d)))
    return r.returncode, r.stdout + r.stderr


def main():
    BASE.mkdir(parents=True, exist_ok=True)
    bad = []
    # 1. a generator that doesn't compile, and an old binary of it that writes exactly the committed files
    d = case("broken", "def main() raises:\n    this is not mojo\n", "// generated\n", "<!-- generated -->\n")
    out = ROOT / "build" / "gen-apple" / "g101-broken"
    out.mkdir(parents=True, exist_ok=True)
    stale = out / "gen"
    stale.write_text(f"#!/bin/sh\ncp {d}/Intents.swift {d}/Info.extra.plist \"$1\"/\n")
    stale.chmod(stale.stat().st_mode | stat.S_IXUSR)
    rc, said = gen("g101-broken", d, "--check")
    print(f"broken generator: exit {rc}: {said.strip().splitlines()[-1] if said.strip() else ''}")
    if rc != 2:
        bad.append(f"a generator that doesn't build passed --check (exit {rc}): {said[-300:]}")
    # 2. a committed file that differs
    d = case("stale", GOOD, "// an older registry\n", "<!-- generated -->\n")
    rc, said = gen("g101-stale", d, "--check")
    print(f"stale file: exit {rc}")
    if rc != 1 or "Intents.swift is stale" not in said:
        bad.append(f"a stale Intents.swift wasn't caught (exit {rc}): {said[-300:]}")
    # 3. matching files
    d = case("match", GOOD, "// generated\n", "<!-- generated -->\n")
    rc, said = gen("g101-match", d, "--check")
    print(f"matching files: exit {rc}")
    if rc != 0:
        bad.append(f"matching files failed (exit {rc}): {said[-300:]}")
    # 4. the Mac build's gate: pnote's build refuses before it builds anything when its Apple files fail the check
    r = subprocess.run(["bash", "scripts/build.sh", "pnote", "mac"], cwd=ROOT, capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, GEN_APPLE_DIR=str(BASE / "stale")))
    said = r.stdout + r.stderr
    print(f"build.sh pnote mac with stale Apple files: exit {r.returncode}")
    if r.returncode == 0 or "don't match its actions" not in said or "== Mac (pnote): AppKit" in said:
        bad.append(f"build.sh mac didn't refuse first (exit {r.returncode}): {said[-400:]}")
    if bad:
        print("gen_apple: FAIL\n  " + "\n  ".join(bad))
        sys.exit(1)
    print("gen_apple: ok")


if __name__ == "__main__":
    main()
