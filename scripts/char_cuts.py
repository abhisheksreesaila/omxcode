"""Text cut at a byte nobody looked for: `text[byte = a:b]` stops the whole program when a or b is in the middle of a character
("String span ends on N which is not a codepoint boundary"), in a release build too, and a é in a file's name is enough. An end
that was found (find(), a loop that stopped at an ASCII byte) is never there; a number of bytes is. So this names the cuts whose
end is a number, or a place plus a number or a length, and mojoui/utf8.mojo has what to write instead (one byte alone,
`[byte = i : i + 1]`, isn't named: nearly all are digits; first(text, i) is the whole character there):

  text[byte = :40], text[byte = a : min(n, a + 40)]   head(text, 40), or boundary(text, a + 40) as the end
  text[byte = 0:1], text[byte = :1]                    first(text); with .upper() and the rest behind it: capital(text)
  text[byte = i : i + m] == word                       same_at(text, i, word)

  pixi run python scripts/char_cuts.py [files or folders…]     # default: mojoui/ themes/ examples/ hosts/

A text that can hold nothing but ASCII (a hash, a date the program wrote) may say so on its line: `# (ascii: why)`. Exit 1 with a
finding."""
import re
import sys
from pathlib import Path

CUT = re.compile(r"\[\s*byte\s*=\s*([^\[\]]*(?:\[[^\[\]]*\][^\[\]]*)*)\]")
NUMBER = re.compile(r"^\d+$")
PLUS = re.compile(r"^(?P<from>.+?)\s*\+\s*(?P<n>\w+(\.byte_length\(\))?)$")


def ends(inside):
    """The two ends of `a:b`, "" for one left out; None when there is no colon (one character, not a cut)."""
    depth, at = 0, -1
    for i, c in enumerate(inside):
        depth += c in "(["
        depth -= c in ")]"
        if c == ":" and depth == 0:
            at = i
            break
    return None if at < 0 else (inside[:at].strip(), inside[at + 1:].strip())


def blind(a, b, line):
    """Why the cut's end b is one nobody looked at, "" when it isn't."""
    if NUMBER.match(b) and b != "0":
        return f"its end is byte {b}"
    low = re.match(r"^min\((.*)\)$", b)
    if low and re.search(r"(^|[,+]\s*)\d{2,}\s*($|,)", low.group(1)):
        return f"its end is {b}"
    plus = PLUS.match(b)
    if plus and plus["from"].strip() == (a or "0") and re.search(r"\]\s*\)*\s*(==|!=)", line):
        return f"what stands at {a} is cut out to be compared"
    return ""


def main():
    args = sys.argv[1:] or ["mojoui", "themes", "examples", "hosts"]
    files = sorted(f for a in args for f in ([Path(a)] if Path(a).is_file() else Path(a).rglob("*.mojo")))
    bad = seen = 0
    for f in files:
        lines = f.read_text().split("\n")
        for i, line in enumerate(lines):
            text = line.split("  #")[0]
            if text.lstrip().startswith("#"):
                continue
            for m in CUT.finditer(text):
                two = ends(m.group(1))
                if two is None:
                    continue
                seen += 1
                why = blind(two[0], two[1], text)
                if why and "(ascii:" not in line:
                    bad += 1
                    print(f"{f}:{i + 1}: {m.group(0)}: {why}\n    {line.strip()[:170]}")
    print(f"char_cuts: {bad} of {seen} cuts at a byte nobody looked for" if bad else f"char_cuts: ok ({seen} cuts in {len(files)} files)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
