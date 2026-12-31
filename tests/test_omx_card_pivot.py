"""omxplorer: a pivot of a table card (a file added with Insert > Table, a query's answer), driven through the real Linux
app over its agent link on the private headless display, CPU only.

  pixi run python tests/test_omx_card_pivot.py [omxplorer binary] [screenshot dir]

Proves: the pivot reads the card last picked (not the sheet's own blank table) and says so; its Table, Rows, Columns and
Value choices are that card's columns; all 13 labs are in it (a fleet the size of the demo's); it follows a query that
replaces its card; it goes when its card is closed; a table too long to read on the UI thread, or two columns of too many
values, is refused with what to do and the pivot and its dropdowns stay as they were; a card replaced by a longer answer
takes its pivot with it; a card pivot draws at most 200 rows while the sheet's own draws every one; and a long sheet's
own pivot gets its numbers from a background job (OMX_BIG_ROWS moves the line).
"""

import importlib.util
import os
import shutil
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
os.environ["CUDA_VISIBLE_DEVICES"] = ""  # (a state check: no GPU)
import covers  # noqa: E402

LABS = ["AUTOLab", "CLVR", "GuptaLab", "ILIAD", "IPRL", "IRIS", "PennPAL", "RAD", "RAIL", "REAL", "RPL", "TRI", "WEIRD"]


FLEET_ROWS = 63_344  # the agent demo's fleet
LONG_ROWS = 200_001  # one past what a card's pivot reads (SCAN_MOST)


def fleet_rows():
    """The demo's size: lab k gets a share of k + 1 parts; every third run of a lab is a failure."""
    share = [k for k in range(len(LABS)) for _ in range(k + 1)]
    seen = Counter()
    out = []
    for i in range(FLEET_ROWS):
        lab = LABS[share[i % len(share)]]
        out.append((f"E{i:05d}", lab, "failure" if seen[lab] % 3 == 0 else "success"))
        seen[lab] += 1
    return out


def pivot_cells(app, tag):
    """The texts of the pivot in card `tag` (from the host's view tree: the grid's labels, row by row)."""
    nodes = app.c_link.call({"op": "view"})["nodes"]
    cards = [i for i, n in enumerate(nodes) if n["name"] == tag]
    if not cards:
        return None
    todo, grid = [cards[0]], None
    while todo and grid is None:
        n = nodes[todo.pop(0)]
        if n["name"] == "pivot":
            grid = n
        todo += n["children"]
    assert grid is not None, f"{tag} has no pivot grid"
    texts = [nodes[c]["text"] for c in grid["children"]]
    cols = texts.index("Total") + 1
    return {row[0]: row[1:] for row in (texts[i:i + cols] for i in range(0, len(texts), cols))}


def texts_on_screen(app):
    return [n["text"] for n in app.c_link.call({"op": "view"})["nodes"] if n["text"]]


def said(app, fragment, timeout=20.0):
    """The screen (its status line) says `fragment`."""
    t0 = time.time()
    while True:
        texts = texts_on_screen(app)
        if any(fragment in t for t in texts):
            return
        assert time.time() - t0 < timeout, f"never said {fragment!r}; long texts: {[t for t in texts if len(t) > 40]}"
        time.sleep(0.3)


def pivots(app):
    return [i for i in range(6) if pivot_cells(app, f"pivot{i}") is not None]


def shows(app, tag, ok, timeout=30.0):
    """Card `tag`'s cells, once `ok(cells)` (a job's numbers land when they land)."""
    t0 = time.time()
    while True:
        cells = pivot_cells(app, tag)
        if cells is not None and ok(cells):
            return cells
        assert time.time() - t0 < timeout, f"{tag} never showed it: {str(cells)[:600]}"
        time.sleep(0.3)


def card_title(app, tag):
    nodes = app.c_link.call({"op": "view"})["nodes"]
    todo = [i for i, n in enumerate(nodes) if n["name"] == tag]
    while todo:
        n = nodes[todo.pop(0)]
        if n["text"].count(" · ") >= 1 and n["kind"] == 2:  # (the title button)
            return n["text"]
        todo += n["children"]
    return ""


def act(app, name, **value):
    return app.call(name, **value)


def settings(app, tag):
    """Open card `tag`'s inspector as a person does: its title."""
    app.call(app.slug(card_title(app, tag)), pause=0.5)


def number(s):
    return int(s.replace(",", "") or 0)


def query(app, name, sql):
    act(app, "query")
    app.until("sql")
    act(app, "sql", text=sql)
    act(app, "query-name", text=name)
    act(app, "run-query")
    app.until("table-" + name.lower())
    time.sleep(0.5)


def start(binary, out, env=None):
    app = covers.Rec(binary, env or {}, out, size=(1920, 1080))
    spec = importlib.util.spec_from_file_location("agent_host", ROOT / "mojoui/hosts/agent.py")
    agent = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(agent)
    app.c_link = agent.Link(app.sock)
    app.slug = agent.slug
    app.canvas_kind = agent.CANVAS
    return app


def add_table(app, path):
    """Insert > Table with the file's path (with a table card already there, that tool is insert-table-2)."""
    app.call("insert-table-2" if "insert-table-2" in app.tools() else "insert-table", path=str(path))
    app.until("table-" + path.stem)
    time.sleep(1.0)


def open_as_sheet(app, path):
    app.call(next(t for t in ("open", "file-open", "open-file") if t in app.tools()), path=str(path))
    t0 = time.time()
    while not {"import-create", "create-table"} & set(app.tools()):
        assert time.time() - t0 < 60, f"{path.name} never reached the Import step: {sorted(app.tools())}"
        time.sleep(0.3)
    act(app, "import-create" if "import-create" in app.tools() else "create-table", pause=1.0)


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/omxplorer/linux/omxplorer").resolve()
    shots = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
    rows = fleet_rows()
    want = Counter((lab, outcome) for _, lab, outcome in rows)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        fleet = tmp / "fleet.csv"
        fleet.write_text("episode,lab,outcome,n\n" + "".join(f"{e},{l},{o},1\n" for e, l, o in rows))
        parts = tmp / "parts.csv"
        parts.write_text("part,bin,qty\nbolt,a,4\nnut,a,6\nbolt,b,1\n")
        long = tmp / "long.csv"
        long.write_text("episode,lab,outcome,n\n" + "".join(f"L{i % 500},{LABS[i % 13]},{'failure' if i % 4 == 0 else 'success'},1\n" for i in range(LONG_ROWS)))
        wide = tmp / "wide.csv"
        wide.write_text("item,grp,n\n" + "".join(f"i{i:03d},{'ab'[i % 2]},{i}\n" for i in range(300)))
        os.environ["OMX_DOCUMENTS"] = str(tmp)
        for part, env in (("cards", {}), ("limits", {}), ("long sheet", {}), ("sheet jobs", {"OMX_BIG_ROWS": "1"})):
            print(f"== {part}", flush=True)
            out = tmp / part.replace(" ", "-")
            app = start(binary, out, dict(env, OMX_CONFIG=f"{out}-config", XDG_DATA_HOME=f"{out}-data"))  # (its own settings and data: never the person's)
            try:
                if part == "cards":
                    run(app, fleet, parts, rows, want, shots)
                elif part == "limits":
                    limits(app, fleet, long, want)
                elif part == "long sheet":
                    long_sheet(app, long, fleet, want)
                else:
                    sheet_jobs(app, wide)
            finally:
                app.close()
    print("card pivot: ok")


def labs_in(cells):
    return [l for l in LABS if l in cells]


def run(app, fleet, parts, rows, want, shots):
    add_table(app, fleet)

    # 1. a pivot with the card as the only table with anything in it
    app.call("insert-pivot-table", pause=1.0)
    assert pivot_cells(app, "pivot0") is not None, "no pivot was made from the table card"
    assert card_title(app, "pivot0").endswith("from fleet"), card_title(app, "pivot0")
    cells = pivot_cells(app, "pivot0")  # (as inserted: the labs down the rows, every one of them, nothing cut)
    assert labs_in(cells) == LABS, f"the new pivot shows: {labs_in(cells)}"
    assert not any(t.startswith("Showing ") for t in texts_on_screen(app)), "the new pivot is cut"
    settings(app, "pivot0")
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    time.sleep(1.0)
    cells = pivot_cells(app, "pivot0")
    assert labs_in(cells) == LABS, f"labs shown: {labs_in(cells)}"
    head = cells["lab"]
    for lab in LABS:
        got = {h: number(v) for h, v in zip(head, cells[lab])}
        assert got["failure"] == want[(lab, "failure")] and got["success"] == want[(lab, "success")], (lab, got)
    assert number(cells["Total"][-1]) == len(rows), cells["Total"]
    if shots:
        shot(app, shots / "card-pivot.png")
    act(app, "pivot-rows", option="outcome")  # (the labs across: all 13 fit this card too)
    act(app, "pivot-columns", option="lab")
    time.sleep(1.0)
    assert pivot_cells(app, "pivot0")["outcome"][:len(LABS)] == LABS, pivot_cells(app, "pivot0")["outcome"]
    if shots:
        shot(app, shots / "card-pivot-across.png")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    time.sleep(1.0)

    # 2. another card picked: a new pivot reads that one; Table switches a pivot's source
    add_table(app, parts)
    act(app, "table-parts", gesture="set", value=1)
    app.call("insert-pivot-table", pause=1.0)
    assert card_title(app, "pivot1").endswith("from parts"), card_title(app, "pivot1")
    assert "bolt" in pivot_cells(app, "pivot1"), pivot_cells(app, "pivot1")
    assert labs_in(pivot_cells(app, "pivot0")) == LABS, "the first pivot changed"
    settings(app, "pivot1")
    act(app, "pivot-source", option="fleet")
    time.sleep(0.8)
    assert card_title(app, "pivot1").endswith("from fleet"), card_title(app, "pivot1")
    act(app, "close-parts", pause=0.8)

    # 3. a query that replaces its card: the pivot follows
    query(app, "Sample", "SELECT episode, lab, outcome, n FROM fleet WHERE lab <> 'WEIRD'")
    act(app, "table-sample", gesture="set", value=1)
    before = set(app.tools())
    app.call("insert-pivot-table", pause=1.0)
    k = max(i for i in range(4) if pivot_cells(app, f"pivot{i}") is not None)
    tag = f"pivot{k}"
    assert card_title(app, tag).endswith("from Sample"), card_title(app, tag)
    settings(app, tag)
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    time.sleep(0.5)
    assert "WEIRD" not in pivot_cells(app, tag) and "TRI" in pivot_cells(app, tag), pivot_cells(app, tag)
    query(app, "Sample", "SELECT episode, lab, outcome, n FROM fleet WHERE lab = 'WEIRD'")
    time.sleep(1.0)
    cells = pivot_cells(app, tag)
    assert "WEIRD" in cells and "TRI" not in cells, f"the pivot didn't follow its replaced card: {cells}"

    # 4. its card closed: that pivot goes, the others stay
    act(app, "close-sample", pause=1.0)
    titles = [card_title(app, f"pivot{i}") for i in range(4)]
    assert not any(t.endswith("from Sample") for t in titles), titles
    assert labs_in(pivot_cells(app, "pivot0")) == LABS, "closing another card changed the first pivot"

    # 5. the sheet's own table, as before
    open_as_sheet(app, parts)
    app.call("insert-pivot-table", pause=1.0)
    cells = pivot_cells(app, "pivot0")
    assert card_title(app, "pivot0").count("from") == 0, card_title(app, "pivot0")
    assert "bolt" in cells or "a" in cells, cells


def is_fleet(cells, want):
    """The pivot of the fleet by lab × outcome, every lab with the right counts."""
    if "lab" not in cells or labs_in(cells) != LABS:
        return False
    head = cells["lab"]
    return all({h: number(v) for h, v in zip(head, cells[lab])}.get(o) == want[(lab, o)] for lab in LABS for o in ("failure", "success"))


def limits(app, fleet, long, want):
    """What a card pivot refuses, and that a refusal changes nothing."""
    add_table(app, fleet)
    act(app, "table-fleet", gesture="set", value=1)
    app.call("insert-pivot-table", pause=1.5)
    tag = f"pivot{max(pivots(app))}"
    assert card_title(app, tag).endswith("from fleet"), card_title(app, tag)
    settings(app, tag)
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    good = shows(app, tag, lambda c: is_fleet(c, want))
    title = card_title(app, tag)

    # a table too long for a card: neither a new pivot nor a switch of this one
    add_table(app, long)
    before = pivots(app)
    act(app, "table-long", gesture="set", value=1)
    app.call("insert-pivot-table", pause=1.0)
    said(app, "long has 200,001 rows and a table card's pivot reads up to 200,000: group it with a query first")
    assert pivots(app) == before, (before, pivots(app))
    settings(app, tag)
    act(app, "pivot-source", option="long")
    time.sleep(0.8)
    said(app, "long has 200,001 rows")
    assert card_title(app, tag) == title and pivot_cells(app, tag) == good, "a refused table changed the pivot"
    act(app, "pivot-rows", option="outcome")  # (its dropdowns are still the fleet's)
    shows(app, tag, lambda c: "failure" in c and "success" in c and not labs_in(c))
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    shows(app, tag, lambda c: is_fleet(c, want))

    # too many columns for the card: the first ones drawn, and it says so; too many cells: refused, nothing changes
    act(app, "pivot-columns", option="episode")
    said(app, "of 63,344 columns (widen the card)")
    capped = shows(app, tag, lambda c: labs_in(c) == LABS)
    title = card_title(app, tag)
    act(app, "pivot-rows", option="episode")
    time.sleep(1.0)
    said(app, "cells: pick a column with fewer values")
    assert card_title(app, tag) == title and pivot_cells(app, tag) == capped, "a refused column changed the pivot"
    act(app, "pivot-columns", option="outcome")  # (rows is still lab: the refused choice didn't stick)
    shows(app, tag, lambda c: is_fleet(c, want))

    # a card replaced by a longer answer: its pivot goes, with the reason; the others stay
    query(app, "Sample", "SELECT episode, lab, outcome, n FROM fleet WHERE lab = 'TRI'")
    act(app, "table-sample", gesture="set", value=1)
    before = pivots(app)
    app.call("insert-pivot-table", pause=1.5)
    assert len(pivots(app)) == len(before) + 1, (before, pivots(app))
    query(app, "Sample", "SELECT episode, lab, outcome, n FROM long")
    said(app, "Removed the pivot of Sample: Sample has 200,001 rows")
    assert len(pivots(app)) == len(before), (before, pivots(app))
    assert is_fleet(pivot_cells(app, tag), want), "another card's replacement changed this pivot"


def long_sheet(app, long, fleet, want):
    """The sheet's own table is long (200,001 rows): a card pivot switches to it and back, its numbers from a job."""
    open_as_sheet(app, long)
    add_table(app, fleet)
    act(app, "table-fleet", gesture="set", value=1)
    app.call("insert-pivot-table", pause=1.5)
    settings(app, "pivot0")
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    shows(app, "pivot0", lambda c: is_fleet(c, want))
    act(app, "pivot-source", option="long")  # (the sheet's own, by its name)
    cells = shows(app, "pivot0", lambda c: "Total" in c and number(c["Total"][-1]) == LONG_ROWS)
    assert "from" not in card_title(app, "pivot0"), card_title(app, "pivot0")
    act(app, "pivot-source", option="fleet")
    time.sleep(1.0)
    assert card_title(app, "pivot0").endswith("from fleet"), card_title(app, "pivot0")
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="lab")
    act(app, "pivot-columns", option="outcome")
    shows(app, "pivot0", lambda c: is_fleet(c, want))
    assert cells


def sheet_jobs(app, wide):
    """Every number of the sheet's own table from a job (OMX_BIG_ROWS=1): the pivot's choices land, and it draws all
    300 rows (no 200-row cap on the sheet's own)."""
    open_as_sheet(app, wide)
    app.call("insert-pivot-table", pause=1.5)
    settings(app, "pivot0")
    act(app, "pivot-value", option="n")
    act(app, "pivot-rows", option="item")
    act(app, "pivot-columns", option="None")
    cells = shows(app, "pivot0", lambda c: "i299" in c)
    assert sum(1 for k in cells if k.startswith("i") and k[1:].isdigit()) == 300, len(cells)
    assert number(cells["Total"][-1]) == sum(range(300)), cells["Total"]
    assert not any(t.startswith("Showing ") for t in texts_on_screen(app)), "the sheet's own pivot is cut"
    act(app, "pivot-columns", option="grp")
    cells = shows(app, "pivot0", lambda c: c.get("item", [])[:2] == ["a", "b"])
    said(app, "Pivot: n · item × grp")
    assert "i299" in cells and number(cells["Total"][-1]) == sum(range(300))


def shot(app, path):
    from PIL import Image
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(app.frame()).save(path)


if __name__ == "__main__":
    main()
