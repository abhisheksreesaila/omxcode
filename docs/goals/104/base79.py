"""Goal 104 M0: goal 79's M1-M4 run on this tree, their scores written to the file named (docs/goals/104/base79.json at the base)."""
import importlib.util, json, sys
from pathlib import Path
ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
spec = importlib.util.spec_from_file_location("c104", ROOT / "docs/goals/104-check.py")
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
verdicts, sc = c.run79()
out = {"rev": c.run(["git", "rev-parse", "--short", "HEAD"]).stdout.strip(), "verdicts": verdicts, **sc}
Path(sys.argv[1]).write_text(json.dumps(out, indent=1) + "\n")
for k, v in verdicts.items(): print(k, v[0], v[1][:300])
print(json.dumps(sc))
