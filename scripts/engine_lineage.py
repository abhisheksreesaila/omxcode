"""Which omxcore engine (MX frame until its F-165 rename) is vendored, proved without byte equality (D-269): each stable commit includes the ones
before it (STABLE.md), and the package doesn't build byte for byte the same twice (two builds of 321870f differ by a
byte in size and ~400K bytes inside), so "vendor is the archive's build" means:
  - vendor/OMXCORE_COMMIT names the pinned commit or a later stable one;
  - build/omxcore-src holds exactly that commit's `git archive` (diffed file by file) and a package built from it;
  - vendor/omxcore.mojoc is that build's size within 0.1 % (builds of one commit differ by bytes; the stable
    commits' packages by megabytes: 2.2 MB at 1889b7f, 4.0 MB at 321870f).
Since d59d3d51 (Mojo 1.3.0) one commit builds the same bytes in any folder: vendor/omxcore.mojoc and
vendor/omxcore_robot.mojoc must be that build, byte for byte.
    pixi run python scripts/engine_lineage.py [commit]      the vendored engine (at least `commit`): says so, or what's wrong"""
import filecmp
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
LINEAGE = ["7cbcc04", "1889b7f", "321870f", "23edc59", "3d2455d", "2585dc9", "8017543", "5053a44", "5e4cdb1", "834ef9a",
           "a9a3c37", "5194d77", "10bf4b8", "f3908df", "548d1224", "d59d3d51", "fbf8a645"]  # (a9a3c37: omxcore main, not a STABLE.md commit; the owner asked for it, goal 70, D-7001; 5194d77: stable, goal 71; d59d3d51: 1.0.3, robotics is its own package from here; fbf8a645: 1.0.4, a query with a job runs once)
def engine_repo():
    """The omxcore checkout to read archives from: $OMXCORE_REPO (or the older $MXFRAME_REPO), else the first of
    ../../mxframe (next to the mxapp folder) and ~/Projects/mxframe that is a git checkout (a worktree elsewhere has
    no ../../mxframe: the 2026-10-29 regression's lesson)."""
    for v in ("OMXCORE_REPO", "MXFRAME_REPO"):
        if os.environ.get(v):
            return Path(os.environ[v])
    for p in (ROOT.parent.parent / "mxframe", Path.home() / "Projects" / "mxframe"):
        if (p / ".git").exists():
            return p
    return ROOT.parent.parent / "mxframe"


REPO = engine_repo()


def vendored_at_least(pin):
    """None when the vendored engine is `pin` or a later stable commit and is proved built from its archive; else why not."""
    commit = (ROOT / "vendor/OMXCORE_COMMIT").read_text().splitlines()[0]
    named = commit.split("(")[0]
    later = [c for c in LINEAGE[LINEAGE.index(pin):] if c in named]
    if not later:
        return f"vendor/OMXCORE_COMMIT isn't {pin} or a later stable commit: {commit[:120]}"
    want = later[0]
    src = BUILD / "omxcore-src"
    # (since d59d3d51 the engine is two packages, the core and robotics, both in build/packages)
    split = LINEAGE.index(want) >= LINEAGE.index("d59d3d51")
    names = ["omxcore.mojoc", "omxcore_robot.mojoc"] if split else ["omxcore.mojoc"]
    out = src / "build" / "packages" if split else src / "build"
    if not all((out / n).exists() for n in names):
        return "build/omxcore-src has no package built from the archive (the rebuild line in vendor/OMXCORE_COMMIT)"
    if not (REPO / ".git").exists():
        return f"no omxcore checkout at {REPO} ($OMXCORE_REPO) to compare build/omxcore-src with {want}'s archive"
    with tempfile.TemporaryDirectory() as tmp:
        a = subprocess.run(f"git -C {REPO} archive {want} | tar -x -C {tmp}",
                           shell=True, capture_output=True, text=True)
        if a.returncode != 0:
            return f"git archive {want} failed: {a.stderr[-200:]}"
        # goal 52: a stable commit can be vendored with patches of ours (vendor/patches/omxcore-<commit>-*.patch, as
        # Flare's are), applied to its archive before the comparison
        for p in sorted((ROOT / "vendor/patches").glob(f"omxcore-{want}-*.patch")):
            r = subprocess.run(["patch", "-p1", "-s", "-i", str(p)], cwd=tmp, capture_output=True, text=True)
            if r.returncode != 0:
                return f"{p.name} doesn't apply to {want}'s archive: {(r.stdout + r.stderr)[-200:]}"
        d = subprocess.run(["diff", "-rq", "-x", "build", "-x", ".omxcore-pkg.lock", "-x", ".mxframe-pkg.lock", "-x", "__pycache__", tmp, str(src)],
                           capture_output=True, text=True)
        if d.returncode != 0:
            return f"build/omxcore-src isn't {want}'s archive: {d.stdout[:200]}"
    for n in names:
        if not (ROOT / "vendor" / n).exists():
            return f"vendor/{n} is missing"
        if split and not filecmp.cmp(ROOT / "vendor" / n, out / n, shallow=False):
            return f"vendor/{n} isn't the package {want}'s archive builds: their bytes differ"
        vs, bs = (ROOT / "vendor" / n).stat().st_size, (out / n).stat().st_size
        if abs(vs - bs) > bs * 0.001:
            return f"vendor/{n} ({vs:,} bytes) isn't a build of {want} (its archive builds {bs:,})"
    jit = "omx_metal_jit.m"  # (the engine's Metal compiler, source: a Mac GPU build compiles it beside the app, scripts/build.sh)
    for f in ((ROOT / "vendor" / jit), (src / "c" / jit)) if split else ():
        if not f.exists():
            return f"{f.relative_to(ROOT)} is missing"
    if split and (ROOT / "vendor" / jit).read_bytes() != (src / "c" / jit).read_bytes():
        return f"vendor/{jit} isn't {want}'s c/{jit}"
    return None


if __name__ == "__main__":
    wrong = vendored_at_least(sys.argv[1] if len(sys.argv) > 1 else LINEAGE[-1])
    if wrong:
        raise SystemExit("engine lineage: " + wrong)
    print("engine lineage: vendor holds " + (ROOT / "vendor/OMXCORE_COMMIT").read_text().split()[0] + "'s build")
