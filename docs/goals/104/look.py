"""Goal 104 M5: before/after pictures from real windows. "before" is the base commit's own build (a checkout at
f8a6d2ce, ../mojo-ui-g104-base), "after" this tree's, same steps, same data (goal 79's seeded notes).
    pixi run python docs/goals/104/look.py mac  <tree> <tag>    Personal Note (a page) and the workbook's grid on the M4
    pixi run python docs/goals/104/look.py linux <tree> <tag>   the same on the hidden test screen (GL; scripts/gpu-free)
    pixi run python docs/goals/104/look.py crops                 docs/goals/104/look/<name>-<before|after>.png
Pictures land in build/g104/look/<tag>/; the steps open the page the way goal 79's checker does (its boxes)."""
import importlib.util
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "build" / "g104" / "look"
spec = importlib.util.spec_from_file_location("g79", ROOT / "docs/goals/79-check.py")
G = importlib.util.module_from_spec(spec)
spec.loader.exec_module(G)
REF = G.REF
MAC_SSH = os.environ.get("MAC_SSH", "bhoomijaprasad@100.76.9.101")


def mac_app(tree, app, steps, env, data, fetch):
    sf = OUT / f"{app}.steps"
    sf.parent.mkdir(parents=True, exist_ok=True)
    sf.write_text("\n".join(steps + ["quit"]) + "\n")
    e = dict(os.environ, MAC_SSH=MAC_SSH, MAC_ENV=",".join(f"{k}={v}" for k, v in env.items()), MAC_FETCH=" ".join(fetch))
    r = subprocess.run([str(Path(tree) / "scripts/mac-ssh"), app, str(sf)] + [str(d) for d in data], cwd=tree, env=e,
                       capture_output=True, text=True, timeout=3600)
    lines = (r.stdout + r.stderr).strip().splitlines()
    rep = Path(tree) / lines[-1] if lines else None
    if r.returncode or not rep or not rep.exists():
        raise SystemExit(f"mac-ssh {app} exit {r.returncode}: {(r.stdout + r.stderr)[-800:]}")
    return rep


def mac(tree, tag):
    out = OUT / tag
    out.mkdir(parents=True, exist_ok=True)
    steps = ["wait:800"] + G.screen_steps("page", REF) + ["wait:600", "gpushot:desk={data}/pnote-mac.png"]
    rep = mac_app(tree, "pnote", steps, {"PNOTE_DB": "{data}/pn.db", "PNOTE_SKIN": "paper", "OMX_CONFIG": "{data}/cfg-look-" + tag}, [REF / "pn.db"], ["pnote-mac.png"])
    for p in rep.rglob("pnote-mac.png"):
        shutil.copy(p, out / "pnote-mac.png")
    rep = mac_app(tree, "workbook", ["wait:4000", "gpushot:0={data}/grid-mac.png", "render:0={data}/grid-mac-cpu.png"], {}, [], ["grid-mac.png", "grid-mac-cpu.png"])
    for n in ("grid-mac.png", "grid-mac-cpu.png"):
        for p in rep.rglob(n):
            shutil.copy(p, out / n)
    print(tag, sorted(x.name for x in out.iterdir()))


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[0] == "mac":
        mac(a[1], a[2])


CROPS = {  # name: (picture in build/g104/look/<tag>/, box in its device px); shown 2× nearest, so pixels can be seen
    "pnote-mac": ("pnote-mac.png", (390, 230, 1010, 530)),
    "grid-mac": ("grid-mac-cpu.png", (0, 0, 620, 140)),
    "pnote-linux": ("pnote-linux.png", (300, 180, 800, 420)),
    "pnote-night-linux": ("pnote-night-linux.png", (300, 180, 800, 420)),
    "grid-linux": ("grid-linux.png", (0, 0, 500, 120)),
}


def crops():
    from PIL import Image
    look = ROOT / "docs/goals/104/look"
    look.mkdir(parents=True, exist_ok=True)
    for name, (pic, box) in CROPS.items():
        for tag in ("before", "after"):
            p = OUT / tag / pic
            if not p.exists():
                print(f"  {name}-{tag}: no {p.relative_to(ROOT)} yet")
                continue
            im = Image.open(p).convert("RGB").crop(box)
            im.resize((im.width * 2, im.height * 2), Image.NEAREST).save(look / f"{name}-{tag}.png")
            print(f"  {name}-{tag}.png")


if __name__ == "__main__" and sys.argv[1] == "crops":
    crops()
