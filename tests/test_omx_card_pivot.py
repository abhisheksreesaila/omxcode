"""omxplorer: a pivot of a table card (a file added with Insert > Table, a query's answer), driven through the real Linux
app over its agent link on the private headless display, CPU only.

  pixi run python tests/test_omx_card_pivot.py [omxplorer binary] [screenshot dir]

Proves: the pivot reads the card last picked (not the sheet's own blank table) and says so; its Table, Rows, Columns and
Value choices are that card's columns; all 13 labs are in it; it follows a query that replaces its card; it goes when its
card is closed; and a pivot of the sheet's own table works as before.
"""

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


def fleet_rows():
    """Lab k has 3 + k runs; every third one is a failure."""
    out = []
    for k, lab in enumerate(LABS):
        for i in range(3 + k):
            out.append((f"E{len(out):04d}", lab, "failure" if i % 3 == 0 else "success"))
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
        os.environ["OMX_DOCUMENTS"] = str(tmp)
        os.environ["XDG_CONFIG_HOME"] = str(tmp / "config")
        app = covers.Rec(binary, {}, tmp / "run", size=(1920, 1080))
        import importlib.util
        spec = importlib.util.spec_from_file_location("agent_host", ROOT / "mojoui/hosts/agent.py")
        agent = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(agent)
        app.c_link = agent.Link(app.sock)
        app.slug = agent.slug
        try:
            run(app, fleet, parts, rows, want, shots)
        finally:
            app.close()
    print("card pivot: ok")


def labs_in(cells):
    return [l for l in LABS if l in cells]


def run(app, fleet, parts, rows, want, shots):
    app.call("insert-table", path=str(fleet))
    app.until("table-fleet")
    time.sleep(1.0)

    # 1. a pivot with the card as the only table with anything in it
    app.call("insert-pivot-table", pause=1.0)
    assert pivot_cells(app, "pivot0") is not None, "no pivot was made from the table card"
    assert card_title(app, "pivot0").endswith("from fleet"), card_title(app, "pivot0")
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

    # 2. another card picked: a new pivot reads that one; Table switches a pivot's source
    app.call("insert-table-2" if "insert-table-2" in app.tools() else "insert-table", path=str(parts))
    app.until("table-parts")
    time.sleep(1.0)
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
    app.call("open" if "open" in app.tools() else "file-open", path=str(parts))
    app.until("import-create" if "import-create" in app.tools() else "create-table")
    act(app, "import-create" if "import-create" in app.tools() else "create-table", pause=1.0)
    app.call("insert-pivot-table", pause=1.0)
    cells = pivot_cells(app, "pivot0")
    assert card_title(app, "pivot0").count("from") == 0, card_title(app, "pivot0")
    assert "bolt" in cells or "a" in cells, cells


def shot(app, path):
    from PIL import Image
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(app.frame()).save(path)


if __name__ == "__main__":
    main()
