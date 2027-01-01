"""A workbook with a formula this version can't build, in the desktop app: opened, saved over itself and opened again. The other
formula and its charts are there, the message says what isn't, and the file still has all of it (D-12624). The workbook is one an
earlier version made (tests/test_moments.mojo writes it). Then one whose only chart waits: Undo right after opening keeps the
formula that chart reads, and the save keeps both.
    scripts/mxbuild.sh tests/test_moments.mojo -o build/test_moments
    pixi run python tests/test_waiting_app.py [omxplorer binary]     private display, CPU only
"""
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from test_sql_answers_app import ROOT


def saved(path):
    """What the workbook's file says: its formulas, and its charts and tiles as the names of the columns they read."""
    import pyarrow.parquet as pq
    meta = json.loads(pq.read_metadata(path).metadata[b"omx"])
    names = [c["name"] for c in meta["columns"]] + [f["text"].split("=")[0].strip() for f in meta["formulas"]]
    read = [[names[o[k]] for k in ("value", "col", "group", "num_col") if o.get(k, -1) >= 0] for o in meta["objects"] + meta["report"]["tiles"]]
    return sorted(f["text"] for f in meta["formulas"]), sorted(map(" ".join, read))


def seen(binary, tmp, book, save, undo=False):
    from test_omx_card_pivot import start, texts_on_screen
    run = tmp / "run.sh"
    run.write_text(f'#!/bin/sh\nexec "{binary}" "{book}"\n')
    run.chmod(0o755)
    app = start(run, tmp / ("save" if save else "again"), {"OMX_CONFIG": f"{tmp}/config", "XDG_DATA_HOME": f"{tmp}/data", "OMX_DOCUMENTS": str(book.parent)})
    try:
        def said(*words):
            t0 = time.time()
            while time.time() - t0 < 20:
                texts = texts_on_screen(app)
                hit = [t for t in ([texts] if isinstance(texts, str) else texts) if all(w in t for w in words)]
                if hit:
                    return hit[0]
                time.sleep(0.3)
            raise SystemExit(f"not on the screen: {words}\n" + (texts if isinstance(texts, str) else "\n".join(texts))[:3000])
        said("Opened", "not rebuilt: secs, mins", "4 charts and tiles")
        if undo:
            app.call("edit-undo", pause=0.8)
            if not said("undo the formula column margin", "a chart that isn't shown reads it").startswith("Can't"):
                raise SystemExit("waiting: undo says something else")
        if save:
            app.call("file-save", pause=1.5)
            said("Saved", "not rebuilt: secs, mins", "Saving keeps them")
    finally:
        app.close()


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else "build/omxplorer/linux/omxplorer").resolve()
    for kind, undo in [("older", False), ("alone", True)]:
        with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="waiting-") as d:
            d = Path(d)
            (d / "docs").mkdir()
            book = d / f"docs/{kind}.omx"
            subprocess.run([ROOT / "build/test_moments", kind, book], check=True, cwd=ROOT, env={"CUDA_VISIBLE_DEVICES": ""})
            before = saved(book)
            stamp = book.stat().st_mtime_ns
            seen(binary, d, book, True, undo)
            after = saved(book)
            if book.stat().st_mtime_ns == stamp:
                raise SystemExit("waiting: the workbook wasn't saved")
            if after != before:
                raise SystemExit(f"waiting ({kind}): WRONG, saving took something away or changed it:\n  before {before}\n  after  {after}")
            seen(binary, d, book, False)
        print(f"waiting ({kind}): ok ({len(before[0])} formulas, {len(before[1])} charts and tiles, all still in the file)", flush=True)


if __name__ == "__main__":
    main()
