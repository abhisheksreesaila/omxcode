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
from collections import Counter
from pathlib import Path

DEF = re.compile(r"^(\s*)def\s")
VAR = re.compile(r"\bvar\s+(\w+)\b")
PTR = re.compile(r"\b(\w+)(?:\.(?:as_c_string_span|as_bytes|as_string_slice)\(\))?\.(?:unsafe_ptr|unsafe_cstr_ptr|ptr)\(\)")
# (`.ptr()`: a C string's since Mojo 1.3. `s.as_c_string_span().ptr()` borrows s's buffer just the same: mojoui.sqlite opened a freed path on Android, goal 106 C3)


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


STACK = re.compile(r"\bvar\s+(\w+)\s*=\s*(?:unsafe_)?stack_allocation\[")
# (Mojo 1.3 drops what is written into stack memory through a pointer made again from its address: E1's keep-alive pool polled
# a record nobody had filled in. Write through the pointer itself: `p.unsafe_bitcast[…]()[] = …`)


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
        stack = {m.group(1) for i in body for m in STACK.finditer(code(lines[i]))}
        for i in body:
            if "ptr-ok" in lines[i]:
                continue
            c = code(lines[i])
            for m in re.finditer(r"unsafe_from_address=Int\((\w+)\)[^\]]*\)(?:\.unsafe_offset\([^)]*\))?\[\]\s*=[^=]", c):
                if m.group(1) in stack:
                    found.append(f"{path}:{i + 1}: a write into stack memory `{m.group(1)}` through its address as an Int: Mojo 1.3 drops it (write through `{m.group(1)}` itself)")
            for m in PTR.finditer(c):
                name = m.group(1)
                if name not in locals_:
                    continue
                rest = c[m.end():]
                if re.search(r"\b" + re.escape(name) + r"\b", rest):
                    continue  # (named again later on the same line)
                ind_i = len(lines[i]) - len(lines[i].lstrip())
                nk = next((k for k in range(i + 1, end) if code(lines[k]).strip()), None)
                nxt = code(lines[nk]).strip() if nk is not None and len(lines[nk]) - len(lines[nk].lstrip()) >= ind_i else ""  # (the same block's next line)
                leaves = c.strip().startswith("return") or nxt.startswith(("break", "return"))
                if not leaves and in_loop_after_decl(lines, start, i, name):
                    continue  # (a line that leaves the loop gets no next pass: not exempt)
                later = any(re.search(r"\b" + re.escape(name) + r"\b", code(lines[k])) for k in range(i + 1, end))
                if not later:
                    found.append(f"{path}:{i + 1}: `{m.group(0)}` and no later use of `{name}`: it may be freed before the address is used (add `_ = {name}` after the call)")
    return found


BASELINE = Path(__file__).with_name("ptr_lifetime.baseline")


def main(args):
    show_all = "--all" in args
    args = [a for a in args if a != "--all"]
    known = Counter()
    if BASELINE.exists() and not show_all:
        known = Counter(tuple(l.split("\t", 1)) for l in BASELINE.read_text().splitlines() if "\t" in l)
    roots = [Path(a) for a in args] or [Path(p) for p in ("mojoui", "examples", "tests", "hosts")]
    files = []
    for r in roots:
        files += [r] if r.is_file() else sorted(r.rglob("*.mojo"))
    found = [f for p in files for f in scan(p)]
    new = []
    left = Counter(known)  # (counted: two known copies of a line excuse two, not any number)
    for f in found:
        path, line = f.split(":", 2)[:2]
        text = Path(path).read_text(errors="ignore").splitlines()[int(line) - 1].strip()
        if left[(path, text)] > 0:
            left[(path, text)] -= 1
        else:
            new.append(f)
    scanned = {str(p) for p in files}
    stale = [k for k, n in left.items() if n > 0 and k[0] in scanned]  # (fixed cases leave the baseline: it only shrinks)
    for f in new:
        print(f)
    for path, text in stale:
        print(f"{path}: fixed, so remove it from scripts/ptr_lifetime.baseline (the baseline only shrinks): {text}")
    label = "finding(s)" if show_all else "new finding(s)"
    print(f"ptr_lifetime: {len(new)} {label}, {len(found) - len(new)} known, {len(stale)} stale baseline entr(ies), {len(files)} files")
    return 1 if new or stale else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
