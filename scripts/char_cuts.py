"""Text cut at a byte nobody looked for: `text[byte = a:b]` stops the whole program when a or b is in the middle of a character
("String span ends on N which is not a codepoint boundary"), in a release build too, and a é in a file's name is enough. An end
that was found (find(), a loop that stopped at an ASCII byte) is never there; a number of bytes is. So this names the cuts whose
end is a number, or a place plus a number or a length, and mojoui/utf8.mojo has what to write instead (one byte alone,
`[byte = i : i + 1]`, isn't named: nearly all are digits; first(text, i) is the whole character there). A size that has a name
counts as a number (most, keep, limit, a constant), and so do a start or an end counted from the end, a start at a number, and one
byte at a number ([byte = 3]), unless a startswith() or endswith() on the line or the four before it says what stands there:

  text[byte = :40], text[byte = a : min(n, a + 40)]   head(text, 40), or boundary(text, a + 40) as the end
  text[byte = 0:1], text[byte = :1]                    first(text); with .upper() and the rest behind it: capital(text)
  text[byte = i : i + m] == word                       same_at(text, i, word)
  text[byte = text.byte_length() - 40 :]                tail(text, 40), or last(text) for one character
  text[byte = 10 :], text[byte = : text.byte_length() - 4]   removeprefix(), removesuffix(), or look first at what stands there

What it can't see: a size under any other name (`text[byte = : room]`, `[byte = : n]`): such a cut is read by a person.

It also names std's listdir, whose names are a folder's own bytes: a cut beside one that isn't UTF-8 stops the program too.
mojoui.folder.names_in gives those that are text and counts the others; where every entry matters and nothing is shown or cut (a
folder deleted, a size added up) the line says so: `# (raw: why)`.

  pixi run python scripts/char_cuts.py [files or folders…]     # default: mojoui/ themes/ examples/ hosts/

A cut that can only be beside ASCII (a hash, a date the program wrote, our own JSON's brace) may say so on its line: `# (ascii: why)`. Exit 1 with a
finding."""
import re
import sys
from pathlib import Path

CUT = re.compile(r"\[\s*byte\s*=\s*([^\[\]]*(?:\[[^\[\]]*\][^\[\]]*)*)\]")
NUMBER = re.compile(r"^\d+$")
GUARD = re.compile(r"(starts|ends)with\(")
FROM_END = re.compile(r"byte_length\(\)\s*-\s*\w+$")
SIZE = re.compile(r"^((\w+_)?(most|keep|limit|max|cap|chars|bytes)|[A-Z][A-Z0-9_]*)$")  # a size by its name: most, FEEDBACK_CHARS
LISTING = re.compile(r"(?<!\w)listdir\(")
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


def unseen(a, b):
    """A place that is only right when something known stands before or after it, "" for none (`b` None: one byte alone)."""
    if NUMBER.match(a) and a != "0":
        return f"its {'start' if b is not None else 'byte'} is {a}"
    return "its end is counted from the end" if b and re.search(r"byte_length\(\)\s*-\s*\d+$", b) else ""


def blind(a, b, line):
    """Why one of the cut's ends is one nobody looked at, "" when none is."""
    if NUMBER.match(b) and b != "0" or SIZE.match(b):
        return f"its end is byte {b}"
    if FROM_END.search(a):
        return "its start is counted from the end"
    low = re.match(r"^min\((.*)\)$", b)
    if low and ("byte_length()" in low.group(1) or re.search(r"(^|[,+]\s*)\d{2,}\s*($|,)", low.group(1))):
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
            if LISTING.search(text) and "(raw:" not in line:
                bad += 1
                print(f"{f}:{i + 1}: listdir: names as their own bytes: mojoui.folder.names_in, or say why each is needed\n    {line.strip()[:170]}")
            for m in CUT.finditer(text):
                two = ends(m.group(1))
                guarded = GUARD.search("\n".join(lines[max(0, i - 4):i + 1]))
                if two is None:
                    why = "" if guarded else unseen(m.group(1).strip(), None)
                else:
                    seen += 1
                    why = blind(two[0], two[1], text) or ("" if guarded else unseen(two[0], two[1]))
                if why and "(ascii:" not in line:
                    bad += 1
                    print(f"{f}:{i + 1}: {m.group(0)}: {why}\n    {line.strip()[:170]}")
    print(f"char_cuts: {bad} places in {len(files)} files ({seen} cuts)" if bad else f"char_cuts: ok ({seen} cuts in {len(files)} files)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
