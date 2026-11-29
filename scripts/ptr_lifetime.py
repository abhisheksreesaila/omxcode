"""Lint: a local's address handed out with `.unsafe_ptr()` while nothing later in the function uses the local.

Mojo ends a value's life right after its last use (ASAP destruction), so in
    var pfd = List[Int32](length=2, fill=0)
    var r = libc.poll(Int(pfd.unsafe_ptr()), 1, 100)
the list may already be freed when poll() reads it, unless a later line still names it (`_ = pfd`, `pfd[0]`, ...).
This bit four times (docs/lessons.md, goal 84): the lesson became this check (Encode Lessons in Structure).

  pixi run python scripts/ptr_lifetime.py [files or folders…]   # default: mojoui/ examples/ tests/ hosts/
Exit 1 and one line per finding when a finding is new. A line can opt out with `# ptr-ok: <why>`.
scripts/ptr_lifetime.baseline lists the findings already in the tree when the lint was written (file + the line's code,
not its number, so edits elsewhere don't shift it). They are debt to work through, not exemptions for new code: a finding
not in it fails, and `--all` prints every finding.
"""
import re
import sys
from pathlib import Path

DEF = re.compile(r"^(\s*)def\s")
VAR = re.compile(r"\bvar\s+(\w+)\b")
PTR = re.compile(r"\b(\w+)\.unsafe_ptr\(\)")


def functions(lines):
    """(start, end) line ranges of each def body (nested defs end their parent's scan at their own start)."""
    out = []
    for i, ln in enumerate(lines):
        m = DEF.match(ln)
        if not m:
            continue
        ind = len(m.group(1))
        j = i + 1
        while j < len(lines):
            t = lines[j]
            if t.strip() and not t.lstrip().startswith("#") and len(t) - len(t.lstrip()) <= ind:
                break
            j += 1
        out.append((i, j))
    return out


def code(ln):
    """The line without its comment and string contents (rough: enough to stop a name in a comment counting as a use)."""
    ln = re.sub(r'"(?:[^"\\]|\\.)*"', '""', ln)
    ln = re.sub(r"'(?:[^'\\]|\\.)*'", "''", ln)
    return ln.split("#", 1)[0]


LOOP = re.compile(r"^\s*(while|for)\b")


def in_loop_after_decl(lines, start, i, name):
    """True when line i sits in a loop that began after `var name` was made: the value lives through the loop (the line
    runs again), so the next pass is a later use."""
    ind = len(lines[i]) - len(lines[i].lstrip())
    decl = next((k for k in range(start, i) if re.search(r"\bvar\s+" + re.escape(name) + r"\b", code(lines[k]))), None)
    for k in range(i - 1, start, -1):
        t = lines[k]
        if not t.strip():
            continue
        tind = len(t) - len(t.lstrip())
        if tind < ind:
            ind = tind
            if LOOP.match(t) and decl is not None and decl < k:
                return True
    return False


def scan(path):
    found = []
    lines = path.read_text(errors="ignore").splitlines()
    for start, end in functions(lines):
        body = range(start, end)
        locals_ = set()
        for i in body:
            for m in VAR.finditer(code(lines[i])):
                locals_.add(m.group(1))
        for i in body:
            if "ptr-ok" in lines[i]:
                continue
            c = code(lines[i])
            for m in PTR.finditer(c):
                name = m.group(1)
                if name not in locals_:
                    continue
                rest = c[m.end():]
                if re.search(r"\b" + re.escape(name) + r"\b", rest):
                    continue  # (named again later on the same line)
                if in_loop_after_decl(lines, start, i, name):
                    continue
                later = any(re.search(r"\b" + re.escape(name) + r"\b", code(lines[k])) for k in range(i + 1, end))
                if not later:
                    found.append(f"{path}:{i + 1}: `{name}.unsafe_ptr()` and no later use of `{name}`: it may be freed before the address is used (add `_ = {name}` after the call)")
    return found


BASELINE = Path(__file__).with_name("ptr_lifetime.baseline")


def main(args):
    show_all = "--all" in args
    args = [a for a in args if a != "--all"]
    known = set()
    if BASELINE.exists() and not show_all:
        known = {tuple(l.split("\t", 1)) for l in BASELINE.read_text().splitlines() if "\t" in l}
    roots = [Path(a) for a in args] or [Path(p) for p in ("mojoui", "examples", "tests", "hosts")]
    files = []
    for r in roots:
        files += [r] if r.is_file() else sorted(r.rglob("*.mojo"))
    found = [f for p in files for f in scan(p)]
    new = []
    for f in found:
        path, line = f.split(":", 2)[:2]
        text = Path(path).read_text(errors="ignore").splitlines()[int(line) - 1].strip()
        if (path, text) not in known:
            new.append(f)
    for f in new:
        print(f)
    print(f"ptr_lifetime: {len(new)} new finding(s), {len(found) - len(new)} known (scripts/ptr_lifetime.baseline), {len(files)} files")
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
