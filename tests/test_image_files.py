"""The public copy's image (Dockerfile.web) copies the web host's files one by one: a new module that web.py needs and the
Dockerfile doesn't name ends the site at its next deploy. A folder with only the image's files starts the public copy
(Neon on S2's round 3: ModuleNotFoundError: bagjail).

    CUDA_VISIBLE_DEVICES= .pixi/envs/default/bin/python tests/test_image_files.py [build/omxplorer/web STARTER]
With the module's folder and a robot starter the copy is also served from there and answers /health."""
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def staged(out, dockerfile):
    """What the image has of this repo's own sources, at the same places."""
    for src, dst in re.findall(r"^COPY --from=build /app/(\S+) /app/(\S+)$", (ROOT / dockerfile).read_text(), re.M):
        if src.startswith((".pixi", "build/")):
            continue
        to = out / dst
        to.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(ROOT / src, to, ignore=shutil.ignore_patterns("__pycache__")) if (ROOT / src).is_dir() else shutil.copy(ROOT / src, to)
    return out


def imports(app, code, **env):
    r = subprocess.run([sys.executable, "-c", code], cwd=app / "mojoui/hosts", capture_output=True, text=True, timeout=60,
                       env={"PATH": os.environ["PATH"], "HOME": str(app), "PYTHONDONTWRITEBYTECODE": "1", "CUDA_VISIBLE_DEVICES": "", **env})
    return r.stderr.strip().splitlines()[-1:] if r.returncode else []


def main():
    with tempfile.TemporaryDirectory() as td:
        app = staged(Path(td) / "app", "Dockerfile.web")
        bad = imports(app, "import web", MOJOUI_PUBLIC="1")
        assert not bad, f"the public copy doesn't start from Dockerfile.web's files: {bad}"
        # every module of ours that web.py names, at the top or later, is in each image
        ours = {p.stem for p in (ROOT / "mojoui/hosts").glob("*.py")}
        for d in ("Dockerfile.web", "Dockerfile.hf", "Dockerfile.server"):
            there = staged(Path(td) / d, d) / "mojoui/hosts"
            seen, todo = set(), ["web"]
            while todo:
                m = todo.pop()
                if m in seen:
                    continue
                seen.add(m)
                assert (there / f"{m}.py").is_file(), f"{d} doesn't copy mojoui/hosts/{m}.py"
                for names in re.findall(r"^\s*(?:import|from) ([\w, ]+)", (there / f"{m}.py").read_text(), re.M):
                    todo += [n for n in re.findall(r"\w+", names) if n in ours]
            print(f"  {d}: {', '.join(sorted(seen))}")
        # and the public copy itself doesn't need the watcher's (they are a server's)
        for m in ("bagjail", "bagwatch", "bagjoin"):
            (app / f"mojoui/hosts/{m}.py").unlink()
        bad = imports(app, "import web", MOJOUI_PUBLIC="1")
        assert not bad, bad
        if len(sys.argv) > 2:
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                port = s.getsockname()[1]
            log = open(Path(td) / "log", "w+")
            p = subprocess.Popen([app / "scripts/web-start"], stdout=log, stderr=subprocess.STDOUT, env=dict(
                os.environ, HOST="127.0.0.1", PORT=str(port), MOJOUI_PYTHON=sys.executable, MOJOUI_MODULE=str(Path(sys.argv[1]).resolve()),
                OMX_STARTER=str(Path(sys.argv[2]).resolve()), OMXCODE_UPLOADS=str(Path(td) / "uploads"), HOME=td, CUDA_VISIBLE_DEVICES=""))
            try:
                for _ in range(300):
                    assert p.poll() is None, Path(log.name).read_text()[-2000:]
                    try:
                        said = urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2).status
                        break
                    except OSError:
                        time.sleep(0.1)
                assert said == 200
                print("  served from the image's files: /health 200")
            finally:
                p.terminate()
                p.wait(20)
    print("IMAGE FILES TEST PASSED")


if __name__ == "__main__":
    main()
