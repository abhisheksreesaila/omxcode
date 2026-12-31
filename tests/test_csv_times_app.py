"""A CSV whose dates have times, through the whole app: the grid shows the time, and hours, groups and a comparison inside
one day come out as SQLite has them. An engine before omxcore 1.0.2 read each as its date alone, without an error;
tests/test_csv_times.mojo asks the framework the same, and the workbook file too.
    pixi run python tests/test_csv_times_app.py linux [omxplorer binary]     the desktop app, private display, CPU only
    pixi run python tests/test_csv_times_app.py web [web build folder]       the web host in headless Chromium
"""
import csv
import sqlite3
import sys
import tempfile
from pathlib import Path

from test_sql_answers_app import ROOT, linux, web

ROWS = [(1, "2026-05-01 09:05:00", "2026-05-01", 10), (2, "2026-05-01 14:30:15", "2026-05-01", 20), (3, "2026-05-01 09:05:00", "2026-05-02", 30),
        (4, None, None, 40), (5, "2026-05-02 00:00:00", "2026-05-03", 50), (6, "1969-12-31 23:59:59", "1969-12-31", 60)]
# our SQL → SQLite's words for it (its times are text)
QUESTIONS = {
    "every time": ("SELECT id, at FROM small ORDER BY id", None),
    "hour": ("SELECT id, hour(at) AS h FROM small ORDER BY id", "SELECT id, CAST(strftime('%H', at) AS INTEGER) AS h FROM small ORDER BY id"),
    "GROUP BY": ("SELECT at, COUNT(*) AS n FROM small WHERE id <> 4 GROUP BY at ORDER BY at", None),
    "inside one day": ("SELECT id FROM small WHERE at >= TIMESTAMP '2026-05-01 12:00:00' AND at < TIMESTAMP '2026-05-02 00:00:00'",
                       "SELECT id FROM small WHERE at >= '2026-05-01 12:00:00' AND at < '2026-05-02 00:00:00'"),
    "a plain date": ("SELECT day, COUNT(*) AS n FROM small WHERE day = DATE '2026-05-01' GROUP BY day", "SELECT day, COUNT(*) AS n FROM small WHERE day = '2026-05-01' GROUP BY day"),
}


def expected():
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE small (id INTEGER, at TEXT, day TEXT, amount INTEGER)")
    db.executemany("INSERT INTO small VALUES (?, ?, ?, ?)", ROWS)
    out = {}
    for name, (ours, theirs) in QUESTIONS.items():
        cur = db.execute(theirs or ours)
        out[name] = ([c[0] for c in cur.description], [list(r) for r in cur])
    return out


def grid(app):
    """The sheet's rows as they're drawn."""
    for i, n in enumerate(app.c_link.call({"op": "view"})["nodes"]):
        if n["kind"] != app.canvas_kind:
            continue
        text = app.c_link.call({"op": "describe", "node": i, "first": 0, "count": 25}).get("text", "")
        if text.startswith("id\tat\tday\tamount\n"):
            assert text.splitlines()[1:] == ["\t".join("" if v is None else str(v) for v in r) for r in ROWS], text
            print("grid: ok", flush=True)
            return
    raise AssertionError("no grid says what it shows")


def main():
    host = sys.argv[1]
    what = sys.argv[2] if len(sys.argv) > 2 else f"build/omxplorer/{host}" + ("/omxplorer" if host == "linux" else "")
    with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="csv-times-") as d:
        tmp = Path(d)
        docs = tmp / "docs"
        docs.mkdir()
        with open(tmp / "small.csv", "w", newline="") as f:
            w = csv.writer(f, lineterminator="\n")
            w.writerow(["id", "at", "day", "amount"])
            w.writerows([["" if c is None else c for c in r] for r in ROWS])
        questions = {name: ours for name, (ours, _) in QUESTIONS.items()}
        if host == "linux":
            bad = linux(what, tmp, docs, questions, expected(), grid)
        else:  # (the grid is a picture there: kept for a look)
            bad = web(what, tmp, docs, questions, expected(), lambda page: page.screenshot(path=str(ROOT / "build/csv-times-web.png")))
    if bad:
        raise SystemExit(f"csv times ({host}): {len(bad)} of {len(QUESTIONS)} wrong")
    print(f"csv times ({host}): ok")


if __name__ == "__main__":
    main()
