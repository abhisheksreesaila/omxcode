"""scripts/char_cuts.py names the cuts that can end inside a character, and leaves alone those that can't.
    pixi run python tests/test_char_cuts.py
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BLIND = ["String(t[byte = :40])", "String(t[byte=0:1]).upper()", "String(t[byte = : min(300, t.byte_length())])", "String(t[byte = at : min(n, at + 40)])",
         "String(low[byte = i : i + m]) == w", "String(b[h + 64][byte = 3 : 9])", "t[byte = i : i + word.byte_length()] != word",
         "label[byte=0:keep]", "one[byte=0:most]", "l[byte = : min(keep, l.byte_length())]", "f[byte = f.byte_length() - 400 :]", "t[byte = t.byte_length() - 1 :]",
         "t[byte = : FEEDBACK_CHARS]", "listdir(folder)",
         "String(now[byte = 10 :])", "String(now[byte = : now.byte_length() - 4])", "now[byte = 3]", "String(now[byte = 3 : at])"]
FOUND = ["String(t[byte = :at])", "String(t[byte = at + 1 :])", "String(t[byte = a:b]) == w", "String(t[byte = : min(at, n)])", "String(t[byte = d : d + 1])",
         "String(t[byte = : t.byte_length() - 1]) if t.endswith(\"/\") else t", "t[byte = i]", "b[3:9]", "listdir(cache)  # (raw: only deleted)", "t[byte = t.byte_length() - n.byte_length() :]", "my_listdir(folder)", "String(hash[byte = :8])  # (ascii: hex)", "pass  # t[byte = :40]"]


def main():
    with tempfile.TemporaryDirectory() as d:
        guarded = ["pass"] * 4 + ["String(t[byte = 5 :]) if t.startswith(\"hf://\") else t", "String(t[byte = 5 :])"]  # (said on the line, or just above)
        for lines, count in [(BLIND, len(BLIND)), (FOUND, 0), (guarded, 0), (guarded + ["pass"] * 4 + ["String(t[byte = 5 :])"], 1)]:
            f = Path(d) / "a.mojo"
            f.write_text("\n".join("    x = " + line for line in lines) + "\n")
            r = subprocess.run([sys.executable, ROOT / "scripts/char_cuts.py", f], capture_output=True, text=True)
            named = [line for line in r.stdout.splitlines() if line.startswith(str(f))]
            if len(named) != count or (r.returncode != 0) != (count > 0):
                raise SystemExit(f"char_cuts: {len(named)} named, not {count}:\n{r.stdout}{r.stderr}")
    print("char_cuts test: ok")


if __name__ == "__main__":
    main()
