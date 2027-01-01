"""SQL answers through the whole app, compared with SQLite's: a CSV opened, a question typed and run, its answer exported.
The questions once came back wrong without an error (totals of an INT and a DOUBLE in one COALESCE or CASE; SELECT * with a
filter and a correlated EXISTS); tests/test_sql_answers.mojo asks the engine the same. Then a question that fails: the answer
before it stays on screen, says so, and can't be exported as this one's (on the desktop also after a save and a reopening).
The same again with letters outside ASCII in the file's name, its columns, its values and the questions: one such letter in a
question once ended the program, for a web host's every visitor.
    pixi run python tests/test_sql_answers_app.py linux [omxplorer binary]     the desktop app, private display, CPU only
    pixi run python tests/test_sql_answers_app.py web [web build folder]       the web host in headless Chromium
"""
import csv
import os
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""

# (each answer differs from the one before it: an app that answers a question with the last one's rows is caught)
QUESTIONS = {
    "COALESCE": "SELECT k, COALESCE(SUM(n), AVG(x)) AS v FROM small GROUP BY k ORDER BY k",
    "CASE": "SELECT k, CASE WHEN COUNT(*) > 300 THEN AVG(x) ELSE SUM(n) END AS w FROM small GROUP BY k ORDER BY k",
    "CASE or nothing": "SELECT k, CASE WHEN COUNT(*) > 300 THEN AVG(x) ELSE NULL END AS v FROM small GROUP BY k ORDER BY k",
    "COALESCE per row": "SELECT k, SUM(COALESCE(n, x)) AS v FROM small GROUP BY k ORDER BY k",
    "a rate": "SELECT k, AVG(CASE WHEN n > 250 THEN 1 ELSE 0 END) AS v FROM small GROUP BY k ORDER BY k",
    "HAVING": "SELECT k, COUNT(*) AS v FROM small GROUP BY k HAVING COALESCE(SUM(n), AVG(x)) > 1000 ORDER BY k",
    "EXISTS": "SELECT * FROM small o WHERE m > 900 AND EXISTS (SELECT 1 FROM small i WHERE i.k = o.k AND i.m = 0) ORDER BY m",
    "no match": "SELECT DISTINCT k, m FROM small o WHERE m > 900 AND m > (SELECT COALESCE(SUM(n), 0) FROM small i WHERE i.m - 1 = o.m) ORDER BY k, m",
    "plain": "SELECT k, SUM(n) AS s, AVG(x) AS a, COUNT(*) AS c FROM small GROUP BY k ORDER BY k",
}

# (the table of a file called café 日本.csv: SQL knows it as caf)
ALPHABETS = {
    "é in quotes": "SELECT \"città\", COUNT(*) AS n FROM caf WHERE \"città\" = 'café' GROUP BY \"città\"",
    "many in quotes": "SELECT \"città\", MIN(id) AS a, MAX(id) AS b FROM caf WHERE \"città\" IN ('a, \"b\", café', 'naïve, \"test\" 日本語', '😀') GROUP BY \"città\" ORDER BY a",
    "in a comment": "SELECT COUNT(*) AS n FROM caf WHERE id > 3 -- né 日本語 😀",
    "a comment in front": "-- 😀日本語é\nSELECT SUM(id) AS s FROM caf",
    "column names": "SELECT \"数 😀\" AS \"größe é\", \"città\" AS \"日本\" FROM caf WHERE \"数 😀\" > 20 ORDER BY id",
    "LIKE": "SELECT id FROM caf WHERE \"città\" LIKE '%日本%' ORDER BY id",
    "plain": "SELECT id, \"città\" FROM caf ORDER BY id",
}
NO_COLUMN = "SELECT \"né日\" FROM caf WHERE \"città\" = 'é'"


def other_table():
    words = ["café", "日本語", "😀", 'a, "b", café', 'naïve, "test" 日本語', "plain", "é"]
    return [(i, words[i * 5 % 7], i * 7 % 50) for i in range(30)]


def table():
    """k: four groups, d with no int at all (its SUM is NULL); n an INT, x a DOUBLE; m numbers the rows."""
    return [("abcd"[min(i % 5, 3)], None if i % 5 >= 3 else i * 37 % 500, i * 13 % 800 + 0.12345678, i) for i in range(1000)]


def expected(questions):
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE small (k TEXT, n INTEGER, x REAL, m INTEGER)")
    db.executemany("INSERT INTO small VALUES (?, ?, ?, ?)", table())
    db.execute('CREATE TABLE caf (id INTEGER, "città" TEXT, "数 😀" INTEGER)')
    db.executemany("INSERT INTO caf VALUES (?, ?, ?)", other_table())
    out = {}
    for name, sql in questions.items():
        cur = db.execute(sql)
        out[name] = ([c[0] for c in cur.description], [list(r) for r in cur])
    return out


def same(got, want):
    if want is None:
        return got == ""
    if isinstance(want, str):
        return got == want
    try:
        return abs(float(got) - want) <= 1e-6 * max(1.0, abs(want))
    except ValueError:
        return False


def judge(name, text, want):
    """None when the exported CSV holds SQLite's answer, else what's different."""
    head, *rows = list(csv.reader(text.splitlines()))
    if head != want[0]:
        return f"{name}: columns {head}, not {want[0]}"
    if len(rows) != len(want[1]):
        return f"{name}: {len(rows)} rows, not {len(want[1])}"
    for g, w in zip(rows, want[1]):
        if len(g) != len(w) or not all(same(a, b) for a, b in zip(g, w)):
            return f"{name}: {g}, not {w}"
    return None


REFUSED = "SELECT k, nosuch FROM small"  # (no such column)


def exported(docs, had, t0, patience=20):
    """The CSV an export wrote (whole: its size stays the same twice)."""
    size = -1
    while time.time() - t0 < patience:
        new = [p for p in docs.rglob("*.csv") if p not in had]
        if new:
            n = new[0].stat().st_size
            if n == size and n > 0:
                text = new[0].read_text()
                new[0].unlink()
                return text
            size = n
        time.sleep(0.15)
    raise AssertionError("no export came")


def failed_question(ask, error, old, offered, refused, good):
    """After a question that fails the card says it still shows the answer before, and offers no Export; an answer brings it back."""
    ask(refused)
    t0 = time.time()
    while not error() and time.time() - t0 < 10:
        time.sleep(0.3)
    bad = []
    if not error():
        bad.append("failed question: no error is shown")
    if "question before" not in old():
        bad.append(f"failed question: the old answer says {old()!r}, not that it's the question before's")
    if offered():
        bad.append("failed question: Export still writes the answer before it")
    ask(good)
    t0 = time.time()
    while (error() or old() or not offered()) and time.time() - t0 < 10:
        time.sleep(0.3)
    if error() or old() or not offered():
        bad.append(f"the question after a failed one: error {error()!r}, old {old()!r}, Export {offered()}")
    print("a failed question: " + ("ok" if not bad else "WRONG " + "; ".join(bad)), flush=True)
    return bad


def ask_all(docs, ask, save, error, questions, want, patience=20):
    """ask(sql) runs it in the open query; save() exports its answer; error() is what the query says went wrong ("" nothing).
    A question that fails, or is still running, leaves the last one's rows on screen: they're looked at again for half of `patience` seconds."""
    bad = []
    for name, sql in questions.items():
        ask(sql)
        t0 = time.time()
        while True:
            had = set(docs.rglob("*.csv"))
            save()
            wrong = judge(name, exported(docs, had, time.time(), patience), want[name])
            said = error()
            if said:
                wrong = f"{name}: the query says {said!r}"
            if wrong is None or time.time() - t0 > patience / 2:
                break
            time.sleep(0.5)
        print(f"{name}: " + ("ok" if wrong is None else "WRONG " + wrong), flush=True)
        if wrong:
            bad.append(wrong)
    return bad


def linux(binary, tmp, docs, questions, want, look=None, refused="", file="small.csv"):
    """The questions through the desktop app over <tmp>/<file>; look(app) first, once its table is on the sheet. Last `refused`,
    a question that fails."""
    from test_omx_card_pivot import start
    run = tmp / "run.sh"
    run.write_text(f'#!/bin/sh\nexec "{Path(binary).resolve()}" "{tmp}/{file}"\n')
    run.chmod(0o755)
    app = start(run, tmp / "linux", {"OMX_CONFIG": f"{tmp}/config", "XDG_DATA_HOME": f"{tmp}/data", "OMX_DOCUMENTS": str(docs)})
    try:
        app.until("create-table")
        app.call("create-table", pause=1.0)
        if look:
            look(app)

        app.call("insert-sql-query", pause=0.5)
        app.until("sql")

        def ask(sql):
            app.call("sql", text=sql)
            app.call("run-query", pause=0.6)
            app.until("table-query-1")

        def said(name):
            return " ".join(n["text"] for n in app.c_link.call({"op": "view"})["nodes"] if n["name"] == name)

        def offered():
            return "export-query-1" in app.tools()

        bad = ask_all(docs, ask, lambda: app.call("export-query-1"), lambda: said("query-said"), questions, want)
        if not refused:
            return bad
        bad += failed_question(ask, lambda: said("query-said"), lambda: said("old-answer"), offered, refused, questions["plain"])
        ask(refused)
        app.call("file-save", pause=2.0)
        saved = sorted(docs.rglob("*.omx"))
    finally:
        app.close()
    if len(saved) != 1:
        return bad + [f"{len(saved)} workbooks saved, not one"]
    run.write_text(f'#!/bin/sh\nexec "{Path(binary).resolve()}" "{saved[0]}"\n')
    app = start(run, tmp / "again", {"OMX_CONFIG": f"{tmp}/config2", "XDG_DATA_HOME": f"{tmp}/data", "OMX_DOCUMENTS": str(docs)})
    try:
        app.until("table-query-1")
        again = "question before" in said("old-answer") and "export-query-1" not in app.tools()
        print("reopened after a failed question: " + ("ok" if again else f"WRONG old answer {said('old-answer')!r}, Export {offered()}"), flush=True)
        return bad if again else bad + ["reopened after a failed question"]
    finally:
        app.close()


def web(folder, tmp, docs, questions, want, look=None, refused="", file="small.csv"):
    """The same through the web host in headless Chromium; look(page) first."""
    import headless
    from playwright.sync_api import sync_playwright
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    env = dict(os.environ, OMX_OPEN=f"{tmp}/{file}", OMX_CONFIG=f"{tmp}/config", XDG_DATA_HOME=f"{tmp}/data", OMX_DOCUMENTS=str(docs))
    log = tmp / "web.log"
    srv = subprocess.Popen([sys.executable, "mojoui/hosts/web.py", folder, str(port)], cwd=ROOT, env=env, stdout=open(log, "w"), stderr=subprocess.STDOUT,
                           preexec_fn=headless.with_parent)
    try:
        for _ in range(200):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=5)
                break
            except OSError:
                time.sleep(0.1)
        with sync_playwright() as p:
            b = p.chromium.launch()
            page = b.new_page(viewport={"width": 1920, "height": 1080})
            try:
                page.goto(f"http://127.0.0.1:{port}/")
                page.get_by_role("button", name="Create table").click(timeout=30_000)
                page.wait_for_timeout(1000)
                if look:
                    look(page)

                page.get_by_text("Queries", exact=True).filter(visible=True).first.click(timeout=10_000)
                page.locator("[data-tag=run-query]").first.wait_for(timeout=10_000)
                page.wait_for_timeout(800)

                def ask(sql):
                    page.locator("textarea[data-tag=sql], [data-tag=sql] textarea").first.fill(sql)
                    page.locator("[data-tag=run-query]").first.click()
                    page.wait_for_timeout(1000)
                    page.locator("[data-tag=table-query-1]").first.wait_for(timeout=20_000)

                def said(name):
                    return " ".join(page.locator(f"[data-tag={name}]").all_inner_texts())

                bad = ask_all(docs, ask, lambda: page.locator("[data-tag=export-query-1]").first.click(), lambda: said("query-said"), questions, want)
                if refused:
                    bad += failed_question(ask, lambda: said("query-said"), lambda: said("old-answer"),
                                           lambda: page.locator("[data-tag=export-query-1]").count() > 0, refused, questions["plain"])
                return bad
            except BaseException:
                page.screenshot(path=str(ROOT / "build/sql-answers-web-failed.png"))
                raise
            finally:
                b.close()
    except BaseException:
        print(log.read_text()[-2500:])
        raise
    finally:
        srv.send_signal(signal.SIGTERM)
        srv.wait(timeout=15)


def main():
    host = sys.argv[1]
    what = sys.argv[2] if len(sys.argv) > 2 else f"build/omxplorer/{host}" + ("/omxplorer" if host == "linux" else "")
    bad = []
    for file, columns, rows, questions, refused in [("small.csv", ["k", "n", "x", "m"], table(), QUESTIONS, REFUSED),
                                                    ("café 日本.csv", ["id", "città", "数 😀"], other_table(), ALPHABETS, NO_COLUMN)]:
        with tempfile.TemporaryDirectory(dir=ROOT / "build", prefix="sql-answers-") as d:
            tmp = Path(d)
            docs = tmp / "docs"
            docs.mkdir()
            with open(tmp / file, "w", newline="") as f:
                w = csv.writer(f, lineterminator="\n")
                w.writerow(columns)
                w.writerows([["" if c is None else c for c in r] for r in rows])
            bad += {"linux": linux, "web": web}[host](what, tmp, docs, questions, expected(questions), refused=refused, file=file)
    if bad:
        raise SystemExit(f"sql answers ({host}): {len(bad)} wrong")
    print(f"sql answers ({host}): ok")


if __name__ == "__main__":
    main()
