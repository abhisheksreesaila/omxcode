"""The five-act drop story (the fifth: TRI logs no failure after Nov 30, 2023), driven only through omxplorer's agent tools on the private headless display; a still after
each beat.   pixi run python scripts/dropstory.py <DROID full set folder> <out folder>"""
import csv
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import covers  # noqa: E402
from PIL import Image  # noqa: E402

media, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
out.mkdir(parents=True, exist_ok=True)
docs = out / "docs"
(docs / "config").mkdir(parents=True, exist_ok=True)
(docs / "config" / "settings.txt").write_text("inspector=no\n")
HERO = "F00118"
rows = [r["episode"] for r in csv.DictReader(open(media / "fleet.csv"))]
hero_row = rows.index(HERO) + 1
WIN = (1920, 1080)
r = covers.Rec(covers.copy_app("omxplorer", out), {"OMX_DOCUMENTS": str(docs), "OMX_CONFIG": str(docs / "config"), "MOJOUI_BUDGET_MS": "50"},
               out / "take.mp4", size=WIN)
n = 0


def shot(name):
    global n
    n += 1
    time.sleep(0.8)
    Image.fromarray(r.frame()).save(out / f"{n:02d}-{name}.png")
    print(f"### SHOT {n:02d}-{name}", flush=True)


def new_tool(before, prefix):
    got = [t for t in r.tools() if t.startswith(prefix) and t not in before]
    return got[0] if got else None


def query(name, sql, words):
    before = set(r.tools())
    r.call("query", 0.4)
    ask = new_tool(before, "ask")
    if ask:
        r.call(ask, 0.0, text=words)
    r.call("sql", 0.2, text=sql)
    r.call("query-name", 0.0, text=name)
    r.call("run-query", 0.0)
    r.until(f"table-{name.replace('_', '-')}", 300)
    time.sleep(1.0)


try:
    # Act 1: the fleet, failures labelled
    r.call("open-file", 0.0, path=str(media / "fleet.csv"))
    r.until("create-table", 120)
    r.call("create-table", 1.0)
    shot("fleet")
    # Act 2: one failure, its video and telemetry, linked
    r.call("insert-table", 0.2)
    r.call("choose-table", 0.0, path=str(media / "telemetry.parquet"))
    r.until("table-telemetry", 300)
    r.call("links", 0.3)
    for l in ("fleet.episode = telemetry.episode", "fleet.clip = episode.file", "telemetry.t ~ episode.t +0"):
        r.call("link", 0.2, text=l, submit=True)
    shot("links")
    r.call("links", 0.2)
    r.call("grid", 0.3, value=float(hero_row + 1))
    r.call("grid", 0.0, value=float(hero_row))
    r.until("telemetry-chart", 120)
    time.sleep(2.0)
    if "pause" in r.tools():
        r.call("pause", 0.2)
    r.call("seek", 1.0, value=5.33)
    shot("grab-5s")
    r.call("seek", 1.0, value=13.53)
    shot("release-13s")
    print("RAW AT 13.5s:", r.c.call("read", name="formula-bar")[0][:200])
    print("RAW TABLE:", [l for l in r.c.call("read")[0].splitlines() if "telemetry" in l.lower()][:6])
    # Act 3: the hunch, tested across every run
    query("release_height",
          "SELECT fleet.outcome AS outcome, COUNT(*) AS releases FROM fleet JOIN LINKED WHERE telemetry.gripper_event = 'open' "
          "AND telemetry.pos_z > 0.6 GROUP BY fleet.outcome",
          "do runs that let go above 0.6 m fail more?")
    print(r.c.call("read", name="table-release-height", count=5)[0])
    shot("hunch-query")
    # Act 4: the pivot, lab by outcome
    before = set(r.tools())
    r.call("pivot", 0.5)
    r.call("inspector", 1.0)
    print("pivot tools:", sorted(t for t in r.tools() if t.startswith("pivot")))
    for name, option in (("pivot-value", "n"), ("pivot-rows", "lab"), ("pivot-columns", "outcome")):
        r.call(name, 0.6, option=option)
    shot("pivot-lab-outcome")
    r.call("inspector", 0.5)
    # Act 5: is it the labs, or the labels? TRI's failures by day
    before = set(r.tools())
    query("tri_before_after",
          "SELECT CASE WHEN date <= '2023-11-30' THEN 'to Nov 30, 2023' ELSE 'from Dec 1, 2023' END AS period, COUNT(*) AS runs, "
          "SUM(1 - success) AS failures FROM fleet WHERE lab = 'TRI' GROUP BY period ORDER BY period DESC",
          "TRI looks best: did its failures stop being logged?")
    print(r.c.call("read", name="table-tri-before-after", count=5)[0])
    shot("tri-before-after")
finally:
    r.close()
