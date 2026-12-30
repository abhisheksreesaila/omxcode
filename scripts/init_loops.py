"""Mojo 1.3 destroys what isn't there yet: in `__init__`, two loops one inside the other that use a field of `self` make the
compiler take every field for filled (comprehensions and `comptime for` count as loops), and the first assignment after them destroys the old "value", whatever lay in that
memory (a crash in AsyncRT_DeviceBuffer_release, or a free of an address nobody allocated). 1.2 does it right; the
smallest case is tests/fixtures/mojo13_init_loops.mojo. Until it's fixed: give each field its first value before such loops.

  pixi run python scripts/init_loops.py [files or folders…]     # default: mojoui/ themes/ examples/ tests/ hosts/ vendor/

Fields of plain numbers are left alone: destroying one does nothing. Exit 1 with a finding."""
import re
import sys
from pathlib import Path

PLAIN = re.compile(r"^(U?Int(8|16|32|64)?|Float(16|32|64)|Bool|Byte|c_\w+|SIMD\[.*|DType|Scalar\[.*)$")
LOOP = re.compile(r"^(comptime\s+)?(for|while)\b")
INNER = re.compile(r"\bfor\b")  # (a comprehension's: a loop too)


def code(line):
    """The line without its strings' insides and its comment."""
    return re.sub(r'"(\\.|[^"\\])*"', '""', line).split("#", 1)[0].rstrip()


def logical(lines, start):
    """(first line number, indent, text) of each statement from `start` on: brackets joined, blank lines and docstrings out."""
    i, n = start, len(lines)
    while i < n:
        raw = lines[i]
        if raw.strip().startswith('"""'):
            quotes = raw.count('"""')
            while quotes < 2 and i + 1 < n:
                i += 1
                quotes += lines[i].count('"""')
            i += 1
            continue
        text = code(raw)
        if not text.strip():
            i += 1
            continue
        first, indent = i, len(text) - len(text.lstrip())
        while (sum(map(text.count, "([{")) > sum(map(text.count, ")]}")) or text.endswith("\\")) and i + 1 < n:
            i += 1
            text = text.rstrip("\\") + " " + code(lines[i]).strip()
        yield first, indent, text.strip()
        i += 1


def findings(path):
    lines = path.read_text(errors="replace").split("\n")
    out, kinds = [], {}
    for i, line in enumerate(lines):
        if re.match(r"\s*struct\s+\w+", line):
            kinds = {}
        field = re.match(r"\s+var\s+(\w+)\s*:\s*([^#=]+)", line)
        if field:
            kinds.setdefault(field[1], field[2].strip())
        opened = re.match(r"(\s*)def\s+__init__\b", line)
        if not opened:
            continue
        stmts = list(logical(lines, i))
        me = re.search(r"\bout\s+(\w+)", stmts[0][2])
        if not me:
            continue
        me, base, body = me[1], len(opened[1]), []
        for s in stmts[1:]:
            if s[1] <= base:
                break
            body.append(s)
        uses, sets = re.compile(rf"\b{me}\."), re.compile(rf"^{me}\.(\w+)\s*(:[^=]*)?=(?!=)")
        filled, k = {}, 0
        nested = []  # (index after the outer loop, its line) of each pair of loops that uses a field
        for k, (at, indent, text) in enumerate(body):
            got = sets.match(text)
            if got:
                filled.setdefault(got[1], k)
            if not LOOP.match(text):
                if len(INNER.findall(text)) > 1 and uses.search(text.split("=", 1)[-1]):
                    nested.append((k, k + 1, at))  # (a comprehension with two loops)
                continue
            end = next((j for j in range(k + 1, len(body)) if body[j][1] <= indent), len(body))
            for j in range(k + 1, end):
                if LOOP.match(body[j][2]) or INNER.search(body[j][2]):
                    stop = next((q for q in range(j + 1, end) if body[q][1] <= body[j][1]), end)
                    if any(uses.search(body[q][2]) for q in range(k, stop)):
                        nested.append((k, end, at))
                        break
        for name, first in filled.items():
            for k0, end, at in nested:
                if first >= end and not PLAIN.match(kinds.get(name, "?")):
                    out.append((body[first][0] + 1, f"{path}:{body[first][0] + 1}: `{me}.{name}` ({kinds.get(name, '?')}) gets its first value after the loops of line {at + 1}"))
                    break
    return out


def main():
    where = [Path(a) for a in sys.argv[1:]] or [Path(p) for p in ("mojoui", "themes", "examples", "tests", "hosts", "vendor")]
    files = sorted(f for w in where for f in ([w] if w.is_file() else w.rglob("*.mojo")) if "fixtures" not in f.parts or w.is_file())
    found = [text for f in files for _, text in findings(f)]
    print("\n".join(found + [f"init_loops: {len(found)} finding(s), {len(files)} files"]))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
