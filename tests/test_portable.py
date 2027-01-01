"""The gate a Linux package goes through (scripts/portable.py): it takes a program any x86-64 processor with AVX2 runs, and
refuses AMD's SSE4A, AVX-512 in a program of ours, GPU code finished for one card or for newer ones, and a glibc newer than
Ubuntu 24.04's. Needs cc and objdump.
    python3 tests/test_portable.py [FOLDER]     FOLDER: a package that must pass too (dist/omxplorer-linux-x86_64)
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BODY = '#include <stdio.h>\n%s\nint main(void) { %s puts("ran"); return 0; }\n'
CUBIN = "__attribute__((used)) const unsigned char gpu[64] = {0x7f, 'E', 'L', 'F', 2, 1, 1, [18] = %d};"
PTX = '__attribute__((used)) const char ptx[] = ".version 8.1\\n.target sm_%d\\n.address_size 64\\n";'
SSE4A = '__asm__ volatile("insertq $0x18, $0x8, %%xmm1, %%xmm3" ::: "xmm3");'
AVX = '__asm__ volatile("vpextrq $1, %%xmm1, %%rax" ::: "rax");'
ZMM = '__asm__ volatile("vpxorq %%zmm1, %%zmm1, %%zmm1" ::: "xmm1");'
YMM = '__asm__ volatile("vpmullq %%ymm3, %%ymm1, %%ymm1" ::: "xmm1");'
YMM_HIGH = '__asm__ volatile("vpmovsxdq %%xmm2, %%ymm24" ::: "xmm1");'
MASK = '__asm__ volatile("kmovw %%eax, %%k1" ::: "eax");'
AVX2 = '__asm__ volatile("vpmulld %%ymm3, %%ymm1, %%ymm1; vextracti128 $1, %%ymm15, %%xmm2; vpermq $1, %%ymm1, %%ymm1; vcvtdq2pd %%xmm1, %%ymm1; vmovdqa %%ymm1, %%ymm2" ::: "xmm1", "xmm2");'

CASES = [  # what, file name, top of the file, in main, the reason it's refused for ("": taken)
    ("a plain program", "app", "", "", ""),
    ("AVX's vpextrq", "app", "", AVX, ""),
    ("SSE4A", "app", "", SSE4A, "only AMD's"),
    ("SSE4A in a library", "libother.so.1", "", SSE4A, "only AMD's"),
    ("AVX2's widest", "app", "", AVX2, ""),
    ("AVX-512 in a program", "app", "", ZMM, "AVX-512"),
    ("AVX-512 on a ymm register", "app", "", YMM, "AVX-512"),
    ("AVX-512's ymm24", "app", "", YMM_HIGH, "AVX-512"),
    ("AVX-512's masks", "app", "", MASK, "AVX-512"),
    ("AVX-512 in a library that chooses", "libother.so.1", "", ZMM, ""),
    ("GPU code for one card", "app", CUBIN % 190, "", "one kind of card"),
    ("GPU code for a T4", "app", PTX % 75, "", ""),
    ("GPU code for an RTX 30", "app", PTX % 86, "", "sm_86"),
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
    for n, taken in [(39, True), (41, False)]:  # (a library with a symbol of that glibc's, whatever this machine's own is)
        with tempfile.TemporaryDirectory(prefix="portable-") as d:
            at = Path(d)
            (at / "later.c").write_text("void later(void) {}\n")
            (at / "later.map").write_text("GLIBC_2.%d { global: later; };\n" % n)
            (at / "p.c").write_text("void later(void);\n" + BODY % ("", "later();"))
            (at / "package").mkdir()
            subprocess.run(["cc", "-shared", "-fPIC", at / "later.c", f"-Wl,--version-script={at / 'later.map'}", "-o", at / "liblater.so"], check=True)
            subprocess.run(["cc", at / "p.c", at / "liblater.so", "-o", at / "package/app"], check=True)
            code, said = gate(at / "package")
        ok = (code == 0) == taken and (taken or "glibc 2.41" in said)
        bad += not ok
        print(f"glibc 2.{n}: " + ("ok" if ok else "WRONG " + said))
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
