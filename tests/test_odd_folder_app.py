"""A folder holding files whose names aren't UTF-8 (Linux takes any bytes), opened in the real app: each used to end it. Now
the files with a name are there, and the screen says that the others have to be renamed (D-12632).
  pixi run python tests/test_odd_folder_app.py [binary] [part]
parts: bags (a folder of bags: one named so, one whose metadata.yaml is), documents (Insert > Docs on a folder of PDFs)"""
import os
import shutil
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "scripts")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""
from test_omx_card_pivot import said, start  # noqa: E402

BINARY = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/omxplorer/linux/omxplorer").resolve()
BAG = ROOT / "build/bags/navwareset_15_sqlite"  # (a real one, when this machine has it: then it opens beside the two others)
DATA, RUN, BILL = b"\x83f\x81[", b"\x91\x96", b"\x90\xbf"


def pdf(path, words):
    """One page with `words`: the smallest whole PDF."""
    page = f"BT /F1 24 Tf 72 700 Td ({words}) Tj ET".encode()
    parts = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Kids[3 0 R]/Count 1>>",
             b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>",
             b"<</Length %d>>stream\n%s\nendstream" % (len(page), page), b"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
    out, at = b"%PDF-1.4\n", []
    for i, part in enumerate(parts, 1):
        at.append(len(out))
        out += b"%d 0 obj%s\nendobj\n" % (i, part)
    table = b"".join(b"%010d 00000 n \n" % x for x in at)
    end = b"xref\n0 6\n0000000000 65535 f \n" + table + b"trailer<</Size 6/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n" % len(out)
    with open(path, "wb") as f:
        f.write(out + end)


def app_on(tmp, name, file):
    run = tmp / f"{name}.sh"
    run.write_bytes(b'#!/bin/sh\nexec "' + os.fsencode(BINARY) + b'" "' + os.fsencode(file) + b'"\n')
    run.chmod(0o755)
    home = tmp / f"{name}-home"
    return start(run, home, {"OMX_CONFIG": f"{home}/config", "XDG_DATA_HOME": f"{home}/data", "XDG_CACHE_HOME": f"{home}/cache", "OMX_DOCUMENTS": f"{home}/docs"})


def shown_document(app):
    """The file the document card shows: its dropdown's chosen option (a name there is in no node's text)."""
    for n in app.c_link.call({"op": "view"})["nodes"]:
        if n.get("name") == "document-file":
            return n["options"][n["value"]]
    return ""


def bags(tmp):
    folder = tmp / "bags"
    for name in (DATA, b"listed"):
        os.makedirs(os.fsencode(folder) + b"/" + name)
        with open(os.fsencode(folder) + b"/" + name + b"/run_0.mcap", "wb") as f:
            f.write(b"not a bag")
    (folder / "listed/metadata.yaml").write_bytes(b"rosbag2_bagfile_information:\n  relative_file_paths:\n    - " + RUN + b"_0.mcap\n")
    good = BAG.exists()
    if good:
        shutil.copytree(BAG, folder / "walk")
    app = app_on(tmp, "bags", folder)
    try:
        if good:
            said(app, "2 files not read", 60)
            tool = next(t for t in app.tools() if "not-read" in t)
            app.call(tool, pause=0.8)
        said(app, "rename it", 30)
        said(app, "rename the file", 5)
    finally:
        app.close()
    return "opened beside a real bag" if good else "said (no real bag on this machine)"


def documents(tmp):
    folder = tmp / "bills"
    folder.mkdir()
    pdf(folder / "INV-1.pdf", "Invoice no. 1")
    pdf(folder / "INV-2.pdf", "Invoice no. 2")
    pdf(os.fsencode(folder) + b"/" + BILL + b".pdf", "Invoice no. 3")
    table = tmp / "t.csv"
    table.write_text("id,n\n1,2\n")
    app = app_on(tmp, "documents", table)
    try:
        app.until("create-table")
        app.call("create-table", pause=1.0)
        app.call("insert-documents", path=str(folder))
        said(app, "1 file has a name this app can't read: rename it", 60)
        app.call("document-next", pause=1.0)
        t0 = time.time()
        while shown_document(app) != "INV-2.pdf":
            assert time.time() - t0 < 20, f"the card shows {shown_document(app)}, not INV-2.pdf"
            time.sleep(0.2)
    finally:
        app.close()
    return "two PDFs shown, the third said"


if __name__ == "__main__":
    bad = []
    for part in ([globals()[sys.argv[2]]] if len(sys.argv) > 2 else [bags, documents]):
        with tempfile.TemporaryDirectory(prefix="odd-folder-", ignore_cleanup_errors=True) as tmp:
            try:
                print(f"{part.__name__}: ok, {part(Path(tmp))}", flush=True)
            except (Exception, SystemExit) as e:  # (the app is gone)
                bad.append(part.__name__)
                print(f"{part.__name__}: WRONG {type(e).__name__}: {e}", flush=True)
                for log in sorted(Path(tmp).glob("*.log")):  # (gone with the folder: how it ended is said here)
                    lines = log.read_text(errors="replace").splitlines()
                    print("  " + "\n  ".join([line for line in lines[:-8] if "Assert Error" in line] + lines[-8:]), flush=True)
    sys.exit(1 if bad else 0)
