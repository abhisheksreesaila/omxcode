"""A big table's times, days and yes/no in the desktop app: the inspector's figures come from a background job there
(OMX_BIG_ROWS moves the line), as many as a small table shows and the same ones. A column of times once had a mean of 0.00
and a median in billionths of a second, or no figures and no word; a figure that can't be worked out is said.
    pixi run python tests/test_big_times_app.py [omxplorer binary]     private display, CPU only
"""
import csv
import sys
import tempfile
import time
from pathlib import Path

from test_sql_answers_app import ROOT

HEAD = ["id", "at", "day", "ok", "amount", "t_ns", "robot"]
ROWS = [(1, "2026-05-01 09:05:00", "2026-05-01", "true", 10, 4 * 10**18, "a"), (2, "2026-05-01 14:30:15", "2026-05-01", "false", 20, 4 * 10**18, "b"),
        (3, "1980-05-02 00:00:00", "2026-05-03", "true", 40, 4 * 10**18 + 2, "a"), (4, "", "", "", "", "", "a"), (5, "1980-05-02 00:00:00", "2026-05-03", "true", 40, 5, "b")]
COUNTS = {"at": {"Empty": "1", "Distinct": "3"}, "day": {"Empty": "1", "Distinct": "2"}, "ok": {"Empty": "1", "Distinct": "2"},
          "amount": {"Mean": "27.50", "Median": "30", "Empty": "1", "Distinct": "3"},
          "t_ns": {"Mean": "—", "Median": "—", "Empty": "1", "Distinct": "3"},  # (their sum passes 64 bits, and so does a median with its extra decimal)
          "robot": {}}
NAMES = ("Mean", "Median", "Empty", "Distinct")


def nodes(app):
    return app.c_link.call({"op": "view"})["nodes"]


def figures(app):
    texts = [n["text"] for n in nodes(app) if n["text"]]
    return {t: texts[i + 1] for i, t in enumerate(texts[:-1]) if t in NAMES}


def grid(app):
    for i, n in enumerate(nodes(app)):
        if n["kind"] == app.canvas_kind and app.c_link.call({"op": "describe", "node": i, "first": 0, "count": 5}).get("text", "").startswith("\t".join(HEAD)):
            return i
    raise AssertionError("no grid says what it shows")


def look(binary, tmp, big):
    from test_omx_card_pivot import start
    run = tmp / "run.sh"
    run.write_text(f'#!/bin/sh\nexec "{Path(binary).resolve()}" "{tmp}/times.csv"\n')
    run.chmod(0o755)
    app = start(run, tmp / big, {"OMX_CONFIG": f"{tmp}/config-{big}", "XDG_DATA_HOME": f"{tmp}/data-{big}", "OMX_DOCUMENTS": str(tmp), "OMX_BIG_ROWS": big})
    out = {}
    try:
        app.until("create-table")
        app.call("create-table", pause=1.0)
        app.call(next(t for t in app.tools() if "inspector" in t))
        for name in HEAD[1:]:
            app.c_link.call({"op": "key", "node": grid(app), "name": "ArrowRight", "modifiers": 0})
            t0, got = time.time(), {}
            while time.time() - t0 < 6 and (time.time() - t0 < 0.8 or got != COUNTS[name]):
                time.sleep(0.2)
                got = figures(app)
            out[name] = got
            total = " ".join(n["text"] for n in nodes(app) if "Couldn't total" in n["text"])
            if ("Couldn't total t_ns" in total) != (name == "t_ns") and name != "robot" or "total robot" in total:
                out[name] = f"it says {total!r}"
    finally:
        app.close()
    return out


def main():
    binary = sys.argv[1] if len(sys.argv) > 1 else "build/omxplorer/linux/omxplorer"
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="big-times-") as d:
        tmp = Path(d)
        with open(tmp / "times.csv", "w", newline="") as f:
            csv.writer(f, lineterminator="\n").writerows([HEAD, *ROWS])
        for what, big in (("a small table", "1000"), ("a big table", "1")):
            for name, got in look(binary, tmp, big).items():
                ok = got == COUNTS[name]
                bad += not ok
                print(f"{what}, {name}: " + ("ok" if ok else f"WRONG {got}, not {COUNTS[name]}"), flush=True)
    if bad:
        raise SystemExit(f"big times: {bad} of {2 * len(COUNTS)} wrong")
    print("big times: ok")


if __name__ == "__main__":
    main()
