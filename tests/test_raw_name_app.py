"""Linux takes any bytes as a file's name. One that isn't UTF-8 (an old archive's, in Latin-1 or Shift-JIS) used to end the
program or open by luck: the app says what is wrong and goes on, and the same file renamed opens.
  pixi run python tests/test_raw_name_app.py [binary]"""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "scripts")]
from test_omx_card_pivot import start  # noqa: E402

BINARY = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/omxplorer/linux/omxplorer").resolve()
NAMES = {"Latin-1": b"caf\xe9.csv", "Shift-JIS": b"\x83f\x81[\x83^.csv", "renamed": "café データ.csv".encode()}

bad = []
with tempfile.TemporaryDirectory(prefix="raw-name-") as tmp:
    for what, name in NAMES.items():
        file = tmp.encode() + b"/" + name
        with open(file, "wb") as f:
            f.write(b"id,n\n1,2\n")
        run = Path(tmp) / "run.sh"
        run.write_bytes(b'#!/bin/sh\nexec "' + os.fsencode(BINARY) + b'" "' + file + b'"\n')
        run.chmod(0o755)
        home = Path(tmp) / what
        app = start(run, home, {"OMX_CONFIG": f"{home}/config", "XDG_DATA_HOME": f"{home}/data", "OMX_DOCUMENTS": f"{home}/docs"})
        try:
            if what == "renamed":
                app.until("create-table")
                good, said = True, "opens"
            else:
                said = " ".join(n["text"] for n in app.c_link.call({"op": "view"})["nodes"] if "UTF-8" in n.get("text", ""))
                good = "rename it" in said and "create-table" not in app.tools()
        except Exception as e:  # (the app is gone)
            good, said = False, str(e)
        finally:
            app.close()
        print(f"{what}: {'ok' if good else 'WRONG'} {said}", flush=True)
        if not good:
            bad.append(what)
sys.exit(1 if bad else 0)
