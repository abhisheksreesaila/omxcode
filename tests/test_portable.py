"""The gate a Linux package goes through (scripts/portable.py): it takes a program any x86-64 processor with AVX2 runs, and
refuses AMD's SSE4A, AVX-512 in a program of ours, and GPU code finished for one card. Needs cc and objdump.
    python3 tests/test_portable.py [FOLDER]     FOLDER: a package that must pass too (dist/omxplorer-linux-x86_64)
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BODY = '#include <stdio.h>\n%s\nint main(void) { %s puts("ran"); return 0; }\n'
CUBIN = "__attribute__((used)) const unsigned char gpu[64] = {0x7f, 'E', 'L', 'F', 2, 1, 1, [18] = %d};"
SSE4A = '__asm__ volatile("insertq $0x18, $0x8, %%xmm1, %%xmm3" ::: "xmm3");'
AVX = '__asm__ volatile("vpextrq $1, %%xmm1, %%rax" ::: "rax");'
ZMM = '__asm__ volatile("vpxorq %%zmm1, %%zmm1, %%zmm1" ::: "xmm1");'

CASES = [  # what, file name, top of the file, in main, the reason it's refused for ("": taken)
    ("a plain program", "app", "", "", ""),
    ("AVX's vpextrq", "app", "", AVX, ""),
    ("SSE4A", "app", "", SSE4A, "only AMD's"),
    ("SSE4A in a library", "libother.so.1", "", SSE4A, "only AMD's"),
    ("AVX-512 in a program", "app", "", ZMM, "AVX-512"),
    ("AVX-512 in a library that chooses", "libother.so.1", "", ZMM, ""),
    ("GPU code for one card", "app", CUBIN % 190, "", "one kind of card"),
    ("another ELF image", "app", CUBIN % 62, "", ""),
]


def gate(folder):
    r = subprocess.run([sys.executable, "scripts/portable.py", str(folder)], cwd=ROOT, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def main():
    bad = 0
    for what, name, top, body, why in CASES:
        with tempfile.TemporaryDirectory(prefix="portable-") as d:
            src = Path(d) / "p.c"
            src.write_text(BODY % (top, body))
            (Path(d) / "package").mkdir()
            subprocess.run(["cc", str(src), "-o", str(Path(d) / "package" / name)], check=True)
            code, said = gate(Path(d) / "package")
        ok = (code == 0) if why == "" else (code != 0 and why in said)
        bad += not ok
        print(f"{what}: " + ("ok" if ok else "WRONG " + said))
    with tempfile.TemporaryDirectory(prefix="portable-") as d:
        ok = gate(d)[0] != 0
        bad += not ok
        print("an empty folder: " + ("ok" if ok else "WRONG: taken"))
    for folder in sys.argv[1:]:
        code, said = gate(folder)
        bad += code != 0
        print(f"{folder}: " + ("ok" if code == 0 else "WRONG " + said))
    if bad:
        raise SystemExit(f"portable: {bad} wrong")
    print("portable: ok")


if __name__ == "__main__":
    main()
