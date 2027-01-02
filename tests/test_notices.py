"""Nothing of others leaves in a package without its name and its licence (scripts/notices.py): what a person who opens NOTICE.txt
finds for each library beside the program, and a library nobody knows stops the packaging.
    python3 tests/test_notices.py [FOLDER]     FOLDER: a Linux package whose lib/ must be named whole (dist/omxconsole-linux-x86_64)
"""
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LINUX_ONLY = {"scripts/intel_run.py", "scripts/portable.py", "scripts/saas_keys.sh"}  # (package.sh's Linux part; the last is named in a README)
bad = []


def note(ok, what):
    print(("ok   " if ok else "WRONG ") + what)
    if not ok:
        bad.append(what)


def run(what, source, notice, licences):
    r = subprocess.run([sys.executable, "-B", "scripts/notices.py", what, str(source), str(notice), str(licences)], cwd=ROOT, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def main():
    with tempfile.TemporaryDirectory(prefix="notices-") as d:
        d = Path(d)
        (d / "lib").mkdir()
        for n in ("libKGENCompilerRTShared.so", "libssl.so.3", "libcrypto.3.dylib", "libz.so.1", "libgcc_s.so.1", "libstdc++.so.6", "libbrotlidec.so.1", "libdeflate.so.0", "libzstd.so.1", "libflare_tls.so"):
            (d / "lib" / n).touch()
        head = "It carries\n  libKGENCompilerRTShared.so    from mojo-compiler\nand libzstd.so.1 (zstd, BSD).\n"
        (d / "NOTICE.txt").write_text(head)
        code, said = run("libraries", d / "lib", d / "NOTICE.txt", d / "licenses")
        text = (d / "NOTICE.txt").read_text()
        note(code == 0 and text.startswith(head) and all(f.name in text for f in (d / "lib").iterdir()), "every library is named: " + said.strip())
        for name, words in {"OPENSSL-LICENSE.txt": "Apache License", "BROTLI-LICENSE.txt": "Brotli Authors", "LIBDEFLATE-COPYING.txt": "Eric Biggers", "ZLIB-LICENSE.txt": "Jean-loup Gailly",
                            "GCC-RUNTIME-LIBRARY-EXCEPTION.txt": "RUNTIME LIBRARY EXCEPTION", "GPL-3.0.txt": "GNU GENERAL PUBLIC LICENSE", "FLARE-LICENSE.txt": "Permission is hereby granted"}.items():
            f = d / "licenses" / name
            note(name in text and f.exists() and words in f.read_text(), name)
        note(text.count("libzstd.so.1") == 1, "what the notice names already isn't named twice")
        (d / "lib/libmystery.so.2").touch()
        code, said = run("libraries", d / "lib", d / "NOTICE.txt", d / "licenses")
        note(code != 0 and "libmystery.so.2" in said, "a library nobody knows: " + said.strip())
        (d / "lib/libz.so.12").touch()
        (d / "lib/libmystery.so.2").unlink()
        run("libraries", d / "lib", d / "NOTICE.txt", d / "licenses")
        note("libz.so.12" in (d / "NOTICE.txt").read_text(), "libz.so.12 isn't libz.so.1")
        m = d / "npm/node_modules"
        for name, files in {"echarts": ("LICENSE", "NOTICE"), "@codemirror/view": ("LICENSE",)}.items():
            (m / name).mkdir(parents=True)
            (m / name / "package.json").write_text(json.dumps({"name": name, "version": "1.2.3", "license": "MIT"}))
            for f in files:
                (m / name / f).write_text(f"{name}'s {f}")
        code, said = run("scripts", m, d / "NOTICE.txt", d / "licenses")
        texts = (d / "licenses/SCRIPTS-LICENSES.txt").read_text() if code == 0 else said
        note(code == 0 and all(w in texts for w in ("echarts's LICENSE", "echarts's NOTICE", "@codemirror/view's LICENSE")) and "@codemirror/view 1.2.3" in (d / "NOTICE.txt").read_text(), "a widget's npm packages")
        (m / "@codemirror/view/LICENSE").unlink()
        code, said = run("scripts", m, d / "NOTICE.txt", d / "licenses")
        note(code != 0 and "@codemirror/view" in said, "one without its licence: " + said.strip())
    with tempfile.TemporaryDirectory(prefix="notices-mac-") as d:  # a Mac app's own libraries, and the scripts a Mac needs to package it
        d = Path(d)
        built = set(re.findall(r"Contents/Frameworks/(lib\w+\.dylib)", (ROOT / "scripts/build.sh").read_text()))
        (d / "lib").mkdir()
        for n in built:
            (d / "lib" / n).touch()
        (d / "NOTICE.txt").write_text("It carries\n")
        code, said = run("libraries", d / "lib", d / "NOTICE.txt", d / "licenses")
        note("libomxmetal.dylib" in built and code == 0, f"what scripts/build.sh puts in a Mac app is known ({', '.join(sorted(built))}): " + said.strip())
    sys.path.insert(0, str(ROOT / "scripts"))
    import notices
    mine = [k for k in notices.KNOWN if re.fullmatch(k[0], "libc++.1.dylib")]  # (conda-forge's, in every Mac app with Flare; not in a Linux environment)
    note(len(mine) == 1 and all(notices.text_of(x).exists() for x in mine[0][4]), "a Mac app's libc++ is known, with its licence")
    code_of = "\n".join(line.split("#")[0] for line in (ROOT / "scripts/package.sh").read_text().splitlines())
    needed = set(re.findall(r"scripts/\w+\.(?:py|sh)", code_of)) - LINUX_ONLY
    for sender in ("scripts/mac-package", "scripts/mac-ci"):
        sent = (ROOT / sender).read_text()
        missing = sorted(s for s in needed if s not in sent)
        note(not missing, f"{sender} sends what scripts/package.sh runs" + (", but not " + ", ".join(missing) if missing else ""))
    for folder in map(Path, sys.argv[1:]):
        text = (folder / "NOTICE.txt").read_text()
        missing = [f.name for f in (folder / "lib").iterdir() if f.name not in text]
        note(not missing, f"{folder.name}: every library in lib/ is in its notice" + (", but " + ", ".join(sorted(missing)) if missing else ""))
    if bad:
        raise SystemExit(f"notices: {len(bad)} wrong")
    print("notices: ok")


if __name__ == "__main__":
    main()
