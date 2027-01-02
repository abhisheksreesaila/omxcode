"""The libraries and scripts of others that travel BESIDE a packaged program, named in its NOTICE with their licence texts
(scripts/package.sh; D-12625). What Modular ships has its own lines there already.
  python3 scripts/notices.py libraries LIB_FOLDER NOTICE LICENCES     names each library of LIB_FOLDER in NOTICE and copies its
        licence into LICENCES (its version from this environment, its text from vendor/LICENSES); exit 1 when a file in
        LIB_FOLDER is neither known here nor named in NOTICE: nothing leaves without its licence
  python3 scripts/notices.py scripts NODE_MODULES NOTICE LICENCES     the npm packages a widget's scripts were bundled from
        (NODE_MODULES: what npm ci installed for them), each with the licence and notice files it came with"""
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TEXTS = ROOT / "vendor/LICENSES"
META = ROOT / ".pixi/envs/default/conda-meta"

KNOWN = [  # files, whose they are, the conda package their version is read from ("": built from vendor/ or the app's own), licence, its texts
    (r"lib(ssl|crypto)\b.*", "OpenSSL", "openssl", "Apache License 2.0", ["OPENSSL-LICENSE.txt"]),
    (r"libbrotli(common|dec|enc)\b.*", "Brotli", "libbrotlicommon", "MIT", ["BROTLI-LICENSE.txt"]),
    (r"libdeflate\b.*", "libdeflate", "libdeflate", "MIT", ["LIBDEFLATE-COPYING.txt"]),
    (r"libz\.(so|\d|dylib).*", "zlib", "libzlib", "zlib licence", ["ZLIB-LICENSE.txt"]),
    (r"lib(stdc\+\+|gcc_s)\..*", "GCC's runtime libraries", "libstdcxx",
     "GPL 3.0 with the GCC Runtime Library Exception 3.1, their source at https://gcc.gnu.org/releases.html", ["GCC-RUNTIME-LIBRARY-EXCEPTION.txt", "GPL-3.0.txt"]),
    (r"libc\+\+\..*", "LLVM's C++ library", "libcxx", "Apache License 2.0 with LLVM Exceptions", ["LLVM-LICENSE.txt"]),
    (r"libzstd\..*", "zstd", "zstd", "BSD", ["ZSTD-LICENSE.txt"]),
    (r"libsnappy\..*", "snappy", "snappy", "BSD 3-Clause", ["SNAPPY-COPYING.txt"]),
    (r"libflare_\w+\.so", "Flare's native parts, built from its source", "", "MIT", ["FLARE-LICENSE.txt"]),
    (r"libomxswift\.dylib", "this app's own bridge to Swift", "", "MIT, as the app", []),
    (r"libomxmetal\.dylib", "omxcore's compiler for a Mac's GPU, built from its source", "", "MIT, as the app", []),
]


def text_of(name):
    for f in (TEXTS / "bundled" / name, ROOT / "linux/licenses" / name, TEXTS / (name.removesuffix("-LICENSE.txt").lower() + ".txt")):
        if f.exists():
            return f
    raise SystemExit(f"notices: no text for {name} in vendor/LICENSES")


def version(package):
    got = sorted(json.loads(f.read_text())["version"] for f in META.glob(package + "-*.json") if json.loads(f.read_text())["name"] == package)
    if len(got) != 1:
        raise SystemExit(f"notices: {package} isn't in this environment, whose copy of it is in the package")
    return got[0]


def named(name, notice):
    """`notice` says it by its whole name (libz.so.1 isn't named by libz.so.12)."""
    return re.search(r"(?<![\w.+-])" + re.escape(name) + r"(?![\w+-]|\.\w)", notice) is not None


def libraries(folder, notice, licences):
    names = sorted(f.name for f in Path(folder).iterdir()) if Path(folder).is_dir() else []
    said, lines, unknown = notice.read_text(), [], []
    left = [n for n in names if not named(n, said)]
    for pattern, whose, package, licence, texts in KNOWN:
        mine = [n for n in left if re.fullmatch(pattern, n)]
        if not mine:
            continue
        left = [n for n in left if n not in mine]
        lines.append(f"  {', '.join(mine)}: {whose}{' ' + version(package) if package else ''}, {licence}" + (": " + ", ".join(texts) if texts else ""))
        for t in texts:
            shutil.copy(text_of(t), licences / t)
    if left:
        raise SystemExit("notices: not to be packaged: nobody says whose these are or under what licence (scripts/notices.py): " + ", ".join(left))
    if lines:
        with notice.open("a") as f:
            f.write(f"\nIt also carries, beside Modular's, these libraries from conda-forge and from source, with the licence texts in {licences.name}/:\n" + "\n".join(lines) + "\n")
    print(f"notices: {len(names)} libraries, each named with its licence")


def scripts(modules, notice, licences):
    out, lines = [], []
    for f in sorted(Path(modules).glob("**/package.json")):
        d = f.parent
        if d.parent.name != "node_modules" and d.parent.parent.name != "node_modules":  # (a package's own folders have such files too)
            continue
        p = json.loads(f.read_text())
        if "name" not in p or "version" not in p:
            continue
        texts = sorted(t for t in d.iterdir() if t.is_file() and re.match(r"(licen[cs]e|notice|copying)", t.name, re.I))
        if not any(re.match(r"(licen[cs]e|copying)", t.name, re.I) for t in texts):
            raise SystemExit(f"notices: {p['name']} {p['version']} came without its licence")
        lines.append(f"  {p['name']} {p['version']}, {p.get('license', 'see its text')}")
        out.append("\n\n".join([f"{'=' * 100}\n{p['name']} {p['version']}"] + [t.read_text(errors="replace").strip() for t in texts]))
    if not lines:
        raise SystemExit(f"notices: no npm packages in {modules}")
    (licences / "SCRIPTS-LICENSES.txt").write_text("\n\n".join(out) + "\n")
    with notice.open("a") as f:
        f.write("\nIts widgets' scripts (webview/) are bundled from these npm packages, their licences and notices in "
                + licences.name + "/SCRIPTS-LICENSES.txt:\n" + "\n".join(lines) + "\n")
    print(f"notices: {len(lines)} npm packages, each with its licence")


if __name__ == "__main__":
    what, source, notice, licences = sys.argv[1], sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])
    licences.mkdir(parents=True, exist_ok=True)
    {"libraries": libraries, "scripts": scripts}[what](source, notice, licences)
