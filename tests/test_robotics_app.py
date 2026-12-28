"""omxplorer for robotics, round 1 (R2, R3) on the real Linux app: `omxplorer /path/to/bags` opens a fleet and says what
it couldn't read; a picked row copies a Foxglove / Rerun line for its split file; the rows on screen export for polars.
Driven over the agent link (every step is an MCP tool) on the private headless display, CPU only.

  pixi run python tests/test_robotics_app.py BAGS [omxplorer binary] [screenshot dir]

BAGS: a folder of bags, a protobuf topic among them (scripts/fetch_bags.py's NavWareSet), one of them split
(tests/split_bags.py). The fleet is written to BAGS/fleet, as Open bags does.
"""
import csv
import os
import re
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
os.environ["CUDA_VISIBLE_DEVICES"] = ""  # (a state check: no GPU)
import covers  # noqa: E402
from test_handoff import read_export, shell_word  # noqa: E402
from test_omx_card_pivot import said, shot, start, texts_on_screen  # noqa: E402


def clipboard():
    """The display's clipboard, as another program pastes it (an X selection request: no xclip needed)."""
    from Xlib import X, display
    d = display.Display(os.environ["DISPLAY"])
    try:
        w = d.screen().root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
        at = d.intern_atom("PASTED")
        w.convert_selection(d.intern_atom("CLIPBOARD"), d.intern_atom("UTF8_STRING"), at, X.CurrentTime)
        d.flush()
        t0 = time.time()
        while time.time() - t0 < 5:
            while d.pending_events():
                e = d.next_event()
                if e.type == X.SelectionNotify:
                    assert e.property != X.NONE, "the clipboard holds no text"
                    return w.get_full_property(at, X.AnyPropertyType).value.decode()
            time.sleep(0.02)
        raise AssertionError("the clipboard's owner never answered")
    finally:
        d.close()


def rows_of(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def open_app(binary, bags, tmp, name):
    run = tmp / f"{name}.sh"
    run.write_text(f'#!/bin/sh\nexec "{binary}" "{bags}"\n')
    run.chmod(0o755)
    return start(run, tmp / name, {"OMX_CONFIG": str(tmp / f"{name}-config"), "XDG_DATA_HOME": str(tmp / f"{name}-data"), "OMX_DOCUMENTS": str(tmp / "docs")})


def pick(app, tag, row):
    app.call(tag, gesture="set", value=row, pause=0.4)


def tab(app, name):
    """The data tab called `name`."""
    nodes = app.c_link.call({"op": "view"})["nodes"]
    app.call(next(n["name"] for n in nodes if n["name"].startswith("tab-") and n["text"] == name), pause=0.6)


def copied(app, tool, want):
    app.call(tool, pause=0.4)
    said(app, "Copied " + want.replace("\t", "  "))
    assert clipboard() == want, (clipboard(), want)


def export(app, tool, docs):
    had = set(docs.glob("*.parquet"))
    app.call(tool)
    for _ in range(300):
        new = set(docs.glob("*.parquet")) - had
        if new and new.copy().pop().with_suffix("").with_suffix(".windows.json").exists():
            said(app, "Exported ")
            return read_export(new.pop())
        time.sleep(0.1)
    raise AssertionError("no export came")


def query(app, name, sql):
    app.call("insert-sql-query")
    app.until("sql")
    app.call("sql", text=sql)
    app.call("query-name", text=name)
    app.call("run-query")
    app.until("table-" + name.lower())
    app.call("view-data", pause=0.6)  # (the answer opens in Queries)
    tab(app, name)


def fleet(app, bags, docs, shots):
    app.until("not-read", timeout=120)
    time.sleep(1.5)
    out = bags / "fleet"
    runs, moments = rows_of(out / "runs.csv"), rows_of(out / "moments.csv")
    assert len(runs) >= 2, runs
    screen = app.c.call("screen")[0]
    for r in runs:
        assert r["run"] in app.c.call("read", name="grid", count=20)[0], r["run"]
    print("open-from-argument: ok", [r["run"] for r in runs], flush=True)

    # what wasn't read: said on its own, and listed with the reason and the runs
    skipped = sorted({t for r in runs for t in re.findall(r"(/\S+) \(", r["skipped"])})
    assert skipped, "the test's bags hold a topic nothing decodes"
    said(app, f"{len(skipped)} topic" + ("" if len(skipped) == 1 else "s") + " not read")
    shot(app, shots / "1-fleet.png")
    app.call("not-read", pause=1.0)
    app.dialogs_centred()
    time.sleep(0.5)
    shot(app, shots / "2-not-read.png")
    texts = texts_on_screen(app)
    assert all(t in texts for t in skipped) and "protobuf" in texts, texts
    app.call("close-dialog", pause=0.5)
    print("not-read: ok", skipped, flush=True)

    # a run: its first split
    split = max(runs, key=lambda r: int(r["splits"]))
    assert int(split["splits"]) >= 3, "one of the bags is split"
    pick(app, "grid", runs.index(split) + 1)
    first = f"{split['bag_dir']}/{split['run']}_0.mcap"
    assert Path(first).exists(), first
    copied(app, "row-copy-path-t-ns", f"{first}\t{split['start_ns']}")

    # a moment in a later split: the line names that file and that nanosecond
    tab(app, "moments")
    k = next(i for i, m in enumerate(moments) if m["bag_file"].endswith("_2.mcap") and m["run"] == split["run"])
    m = moments[k]
    pick(app, "table-moments", k + 1)
    # the run's lanes run on the video's time, not the bag's clock (it read 480614:30:15), and stand at the picked moment
    words = app.c.call("read", name="moments-chart")[0]
    assert re.search(r"over 0:1\d", words) and re.search(r"at the playhead 0:0[56]", words), words
    shot(app, shots / "6-sidecar.png")
    print("sidecar-time: ok", words[:120], flush=True)
    app.call("hand-off", pause=0.8)
    shot(app, shots / "3-hand-off.png")
    app.call("copy-foxglove", pause=0.4)
    line = clipboard()
    assert re.fullmatch(rf"foxglove-studio '{re.escape(m['bag_file'])}'  # t_ns={m['t_ns']} \(\d{{4}}-\d\d-\d\dT[\d:.]+Z, \+{m['t']}s\)", line), line
    copied(app, "row-copy-rerun-command", f"rerun '{m['bag_file']}'  # t_ns={m['t_ns']} (+{m['t']}s)")
    assert shell_word(f"rerun '{m['bag_file']}'  # t_ns=1") == ["rerun", m["bag_file"]]
    app.call("table-moments", gesture="secondary", x=300, y=150, pause=0.8)
    shot(app, shots / "4-row-menu.png")
    assert "copy-foxglove-command" in app.tools(), sorted(app.tools())
    app.call("close-menu", pause=0.4)
    print("copy-lines: ok", line.strip()[:200], flush=True)

    # the rows, read back
    df, w = export(app, "row-export-rows", docs)
    assert df.height == len(moments) == len(w["windows"]) and df["t_ns"].to_list() == [int(x["t_ns"]) for x in moments]
    assert df["bag_file"].to_list() == [x["bag_file"] for x in moments] and w["query"] == "" and w["source"] == str(bags)
    sql = f"SELECT run, robot, t, t_start_ns, t_end_ns, bag_file FROM stops WHERE run = '{split['run']}'"
    query(app, "Halts", sql)
    df, w = export(app, "row-export-rows", docs)
    want = [s for s in rows_of(out / "stops.csv") if s["run"] == split["run"]]
    assert want and [(x["t_start_ns"], x["t_end_ns"], x["bag_file"]) for x in w["windows"]] == [(int(s["t_start_ns"]), int(s["t_end_ns"]), s["bag_file"]) for s in want]
    assert w["query"] == sql and w["runs"] == [split["run"]], w["query"]
    print("export-rows: ok", df.shape, flush=True)

    # a table that doesn't say its bags: no tool, no button
    query(app, "Plain", "SELECT run, stops FROM runs")
    pick(app, "table-plain", 1)
    left = [t for t in app.tools() if t.startswith("row-") or t == "hand-off"]
    assert not left, left
    print("no-provenance: ok", flush=True)


def main():
    bags = Path(sys.argv[1]).resolve()
    binary = Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "build/omxplorer/linux/omxplorer").resolve()
    shots = Path(sys.argv[3] if len(sys.argv) > 3 else ROOT / "build/r3/shots").resolve()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        tmp = Path(tmp)
        (tmp / "docs").mkdir()
        app = open_app(binary, bags, tmp, "fleet")
        try:
            fleet(app, bags, tmp / "docs", shots)
        except BaseException:
            shot(app, shots / "failed.png")
            print(Path(app.log.name).read_text()[-3000:])
            raise
        finally:
            app.close()
        (tmp / "none").mkdir()  # (a folder without bags says so, never a silent Start screen)
        app = open_app(binary, tmp / "none", tmp, "empty")
        try:
            said(app, "holds no ROS 2 bags")
            shot(app, shots / "5-no-bags.png")
            print("no-bags: ok", flush=True)
        finally:
            app.close()
    print("robotics app: ok")


if __name__ == "__main__":
    main()
