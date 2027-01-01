"""A package that is refused leaves nothing in dist/ that looks like one, and one that was never run as on an Intel processor says so in
its name (scripts/package.sh). With a small C program in an app's place.
    pixi run python tests/test_package_left.py
"""
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = "packageleft"  # (no example has this name)
BUILD, DIST = ROOT / "build" / APP, ROOT / "dist"
TAR, UNRUN = DIST / f"{APP}-linux-x86_64.tar.gz", DIST / f"{APP}-linux-x86_64-NOT-FOR-RELEASE.tar.gz"
PROGRAM = '#include <stdio.h>\nint main(void) { %s puts("ran"); return 0; }\n'
SSE4A = '__asm__ volatile("insertq $0x18, $0x8, %xmm1, %xmm3");'


def package(body):
    """(exit code, what it said) of packaging a program with `body` in it, a package from before lying there."""
    (BUILD / "linux").mkdir(parents=True, exist_ok=True)
    DIST.mkdir(exist_ok=True)
    (BUILD / "p.c").write_text(PROGRAM % body)
    subprocess.run(["cc", BUILD / "p.c", "-o", BUILD / "linux" / APP], check=True)
    TAR.write_text("the one before")
    r = subprocess.run(["scripts/package.sh", APP, "linux"], cwd=ROOT, env=dict(os.environ, INTEL_RUN="skip"), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def clean():
    shutil.rmtree(BUILD, ignore_errors=True)
    shutil.rmtree(DIST / f"{APP}-linux-x86_64", ignore_errors=True)
    TAR.unlink(missing_ok=True)
    UNRUN.unlink(missing_ok=True)


def main():
    try:
        code, said = package(SSE4A)
        if code == 0 or "only AMD's" not in said or TAR.exists() or UNRUN.exists():
            return f"package left: WRONG a refused package leaves {[p.name for p in (TAR, UNRUN) if p.exists()]} (exit {code})\n{said[-800:]}"
        (BUILD / "linux" / APP).unlink()  # (a build that failed leaves no program)
        TAR.write_text("the one before")
        r = subprocess.run(["scripts/package.sh", APP, "linux"], cwd=ROOT, capture_output=True, text=True)
        if r.returncode == 0 or "build it first" not in r.stdout or TAR.exists():
            return f"package left: WRONG without a program the package before is still there (exit {r.returncode})\n{r.stdout[-400:]}"
        code, said = package("")
        if code != 0 or TAR.exists() or not UNRUN.exists():
            return f"package left: WRONG a package nobody ran is called {[p.name for p in (TAR, UNRUN) if p.exists()]} (exit {code})\n{said[-800:]}"
    finally:
        clean()
    print("package left: ok")


if __name__ == "__main__":
    sys.exit(main())
