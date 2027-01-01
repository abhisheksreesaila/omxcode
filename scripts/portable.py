"""Refuses a Linux package that only runs on machines like the one it was built on (scripts/package.sh; D-12637).
  python3 scripts/portable.py FOLDER     exit 1 and the reasons when a program in it holds
    - SSE4A (insertq, extrq, movntss, movntsd): AMD's own, Intel's processors stop there. Looked for in the libraries too.
    - AVX-512 in our own programs, on zmm registers or on the smaller ones: few desktop processors have it. The libraries of Modular, OpenSSL and
      libdeflate have such code and choose at run time.
    - GPU code finished for one card (a cubin, ELF machine 190): it must be PTX, which the driver compiles for the card it finds.
    - PTX for cards newer than a T4 or an RTX 20 (.target sm_80): a driver refuses it on those.
    - a system library newer than Ubuntu 24.04's (glibc 2.39): the program doesn't start there. Looked for in the libraries too."""
import re
import subprocess
import sys
from pathlib import Path

SSE4A = r"[[:space:]](insertq|extrq|movntss|movntsd)[[:space:]]"  # (whole words: vpextrq is AVX and fine)


AVX512 = (r"%zmm|%[xy]mm(1[6-9]|2[0-9]|3[01])|%k[0-7]"  # (its registers: AVX2 has xmm and ymm 0 to 15 and no masks)
          r"|[[:space:]](vpmullq|vextract[fi](32x4|64x2)|vinsert[fi](32x4|64x2)|vpternlog[dq]|vperm[ti]2(b|w|d|q|ps|pd)|vpabsq|vpsraq|vp(min|max)[su]q|vprolv?[dq]|vprorv?[dq]"
          r"|vmovdq[au](8|16|32|64)|vcvt(u?qq2p[sd]|t?p[sd]2u?qq|udq2p[sd]|t?p[sd]2udq|usi2s[sd]|t?s[sd]2usi))[lq]?[[:space:]]")  # (its instructions on those)


def found(path, pattern):
    """The first disassembled line of `path` that matches ("" none)."""
    dis = subprocess.Popen(["objdump", "-d", "--no-show-raw-insn", str(path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    hit = subprocess.run(["grep", "-aE", pattern], stdin=dis.stdout, capture_output=True, text=True)
    dis.stdout.close()
    said = dis.stderr.read().decode(errors="replace")
    if dis.wait() != 0:
        raise SystemExit(f"portable: objdump can't read {path}: {said[:200]}")
    return hit.stdout.splitlines()[0].strip() if hit.stdout else ""


def cubins(data):
    """How many finished GPU programs (ELF images for machine 190) lie inside a program."""
    return sum(1 for m in re.finditer(rb"\x7fELF\x02", data) if m.start() > 0 and int.from_bytes(data[m.start() + 18:m.start() + 20], "little") == 190)


SM_MOST = 75  # a T4's and an RTX 20's (scripts/target.sh builds for it)
GLIBC_MOST = 39  # 2.39: Ubuntu 24.04's


def newest_card(data):
    """The newest card the PTX in a program is written for (0: it holds none)."""
    return max((int(n) for n in re.findall(rb"\.target\s+sm_(\d+)", data)), default=0)


def newest_glibc(path):
    """N of the newest GLIBC_2.N a program or library asks for (0: none)."""
    asks = subprocess.run(["objdump", "-T", str(path)], capture_output=True, text=True, errors="replace").stdout
    return max((int(n) for line in asks.splitlines() if "*UND*" in line for n in re.findall(r"GLIBC_2\.(\d+)", line)), default=0)


def problems(folder):
    out, seen = [], 0
    for f in sorted(p for p in Path(folder).rglob("*") if p.is_file() and not p.is_symlink()):
        with f.open("rb") as h:
            if h.read(4) != b"\x7fELF":
                continue
        seen += 1
        ours = ".so" not in f.name or f.name.startswith("libflare_")
        if hit := found(f, SSE4A):
            out.append(f"{f.name}: an instruction only AMD's processors have: {hit}")
        if ours and (hit := found(f, AVX512)):
            out.append(f"{f.name}: AVX-512, which most desktop processors don't have: {hit}")
        if ours and (n := cubins(f.read_bytes())):
            out.append(f"{f.name}: {n} GPU programs finished for one kind of card (no PTX a driver could compile for another)")
        if ours and (n := newest_card(f.read_bytes())) > SM_MOST:
            out.append(f"{f.name}: GPU code for sm_{n} cards and newer: a T4 or an RTX 20 (sm_{SM_MOST}) is refused it")
        if (n := newest_glibc(f)) > GLIBC_MOST:
            out.append(f"{f.name}: asks for glibc 2.{n}: Ubuntu 24.04 has 2.{GLIBC_MOST}")
    if not seen:
        out.append(f"no program in {folder}")
    return out, seen


if __name__ == "__main__":
    bad, seen = problems(sys.argv[1])
    for b in bad:
        print("portable: " + b, file=sys.stderr)
    if bad:
        sys.exit("portable: not to be packaged. Build with scripts/build.sh, which targets every x86-64 processor with AVX2 (scripts/target.sh)")
    print(f"portable: ok ({seen} programs and libraries: no SSE4A, no AVX-512 of ours, GPU code a T4's driver and every newer one can compile, glibc 2.39 or older)")
