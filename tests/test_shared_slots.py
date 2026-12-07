"""Process-wide mojoui.shared slot audit (F-004):
1. Framework slots in mojoui/ and hosts/ must use named `SLOT_*` constants (no bare numeric literals), lie in
   87 .. _SLOTS - 1 (leaving 0 .. 86 for apps), and never collide across modules (e.g. pygil vs sqlite/dbus).
2. App slots in examples/ must lie in 0 .. 86 so an app never overwrites a framework handle, pool, or counter.
Run: pixi run python tests/test_shared_slots.py
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_LIMIT = 87  # 0 .. 86 belong to apps; 87 .. _SLOTS - 1 belong to mojoui/ and hosts/

shared_src = (ROOT / "mojoui/shared.mojo").read_text()
m_slots = re.search(r"^comptime _SLOTS = (\d+)\b", shared_src, re.M)
assert m_slots, "_SLOTS missing from mojoui/shared.mojo"
MAX_SLOTS = int(m_slots.group(1))

CALL_RE = re.compile(r"\b(?:get_shared|put_shared|count_at|count_add|count_of)\(\s*([A-Za-z0-9_]+)")
DEF_RE = re.compile(r"^comptime (SLOT_[A-Z0-9_]+)\s*=\s*(\d+)\b", re.M)
SHARED_IMPORT_RE = re.compile(r"from mojoui\.shared import .*\b(?:get_shared|put_shared|count_at|count_add|count_of)\b")

# Collect all integer SLOT_* definitions across mojoui/ and hosts/
defs_by_file: dict[Path, dict[str, int]] = {}
global_defs: dict[str, list[tuple[Path, int]]] = {}
for folder in ("mojoui", "hosts"):
    for p in sorted((ROOT / folder).rglob("*.mojo")):
        txt = p.read_text()
        local = {}
        for name, val in DEF_RE.findall(txt):
            n = int(val)
            local[name] = n
            global_defs.setdefault(name, []).append((p, n))
        if local:
            defs_by_file[p] = local

bad: list[str] = []
used_framework_slots: dict[str, tuple[Path, int]] = {}

for folder in ("mojoui", "hosts"):
    for p in sorted((ROOT / folder).rglob("*.mojo")):
        txt = p.read_text()
        if p.name != "shared.mojo" and not SHARED_IMPORT_RE.search(txt):
            continue
        code = "\n".join(line.split("#", 1)[0] for line in txt.splitlines())
        for m in CALL_RE.finditer(code):
            arg = m.group(1)
            if p.name == "shared.mojo" and arg == "slot":
                continue
            if arg.isdigit():
                bad.append(f"{p.relative_to(ROOT)}: bare numeric shared slot {arg} (define a named SLOT_* constant)")
                continue
            if not arg.startswith("SLOT_"):
                bad.append(f"{p.relative_to(ROOT)}: unexpected shared slot argument {arg!r}")
                continue
            # Resolve SLOT_* locally first, else from unique framework export
            if p in defs_by_file and arg in defs_by_file[p]:
                owner, val = p, defs_by_file[p][arg]
            elif arg in global_defs and len(global_defs[arg]) == 1:
                owner, val = global_defs[arg][0]
            else:
                bad.append(f"{p.relative_to(ROOT)}: cannot uniquely resolve {arg}")
                continue
            used_framework_slots[arg] = (owner, val)

by_num: dict[int, tuple[str, Path]] = {}
for name, (owner, val) in sorted(used_framework_slots.items(), key=lambda kv: (kv[1][1], kv[0])):
    if not (APP_LIMIT <= val < MAX_SLOTS):
        bad.append(f"{owner.relative_to(ROOT)}: {name} = {val} outside framework range {APP_LIMIT}..{MAX_SLOTS - 1}")
    if val in by_num:
        prev_name, prev_owner = by_num[val]
        bad.append(
            f"slot {val} collision: {name} ({owner.relative_to(ROOT)}) and {prev_name} ({prev_owner.relative_to(ROOT)})"
        )
    else:
        by_num[val] = (name, owner)

for p in sorted((ROOT / "examples").rglob("*.mojo")):
    txt = p.read_text()
    if not SHARED_IMPORT_RE.search(txt):
        continue
    local = {name: int(val) for name, val in DEF_RE.findall(txt)}
    code = "\n".join(line.split("#", 1)[0] for line in txt.splitlines())
    for m in CALL_RE.finditer(code):
        arg = m.group(1)
        val = int(arg) if arg.isdigit() else local.get(arg)
        if val is None:
            bad.append(f"{p.relative_to(ROOT)}: unresolved app shared slot {arg!r}")
        elif not (0 <= val < APP_LIMIT):
            bad.append(f"{p.relative_to(ROOT)}: app slot {arg} = {val} outside app range 0..{APP_LIMIT - 1}")

for b in bad:
    print("BAD ", b)
print(f"shared slots: ok ({len(used_framework_slots)} framework slots in {APP_LIMIT}..{MAX_SLOTS - 1})" if not bad else "shared slots: FAIL")
sys.exit(1 if bad else 0)
