"""The bags' tables (hosts/fleet_ingest_main.mojo wrote each) → one fleet's: run by mojoui/hosts/bagwatch.py under bagjail.py, so
what a bag put into its tables is parsed there and not in the server.

    python -I bagjoin.py OUT    # OUT/join.json: {"parts": [folders], "data": the data folder} → OUT's tables, and join.json: {part's place: why it can't be in}
"""
import csv
import json
import signal
import sys
from pathlib import Path

TABLES = ("runs.csv", "moments.csv", "stops.csv", "skipped.csv")
PLACES = ("bag_dir", "bag_file")  # their columns holding a path
LAST = ("t_ns", "bag_file")  # moments.csv ends with these, after every topic's columns (mojoui.fleet)
MAX_COLUMNS = 4096  # of one table, all the bags' topics together
FIELD_MAX = 4 << 20  # characters in one cell


def open_table(path):
    return open(path, newline="", encoding="utf-8", errors="replace")


def join_tables(parts, out, data):
    """Each bag's tables → one of each: the columns are the bags' together, in first-seen order, empty where a bag has none
    (what mojoui.fleet does for a folder read whole), its paths relative to `data`. → {part's place: why it can't be in};
    any: nothing was joined."""
    csv.field_size_limit(FIELD_MAX)
    heads, bad = {}, {}
    for k, p in enumerate(parts):
        try:
            for table in TABLES:
                with open_table(p / table) as f:
                    heads[k, table] = next(csv.reader(f), [])
        except (OSError, csv.Error) as e:
            bad[k] = f"its tables can't be read back ({e})"
    for table in TABLES:
        every = set()
        for k in sorted((k for k in range(len(parts)) if k not in bad), key=lambda k: len(heads[k, table])):  # (the widest is the one left out)
            if len(every | set(heads[k, table])) > MAX_COLUMNS:
                bad[k] = f"the fleet would have more than {MAX_COLUMNS} columns with its topics"
            else:
                every.update(heads[k, table])
    root = data.rstrip("/") + "/"
    for table in TABLES if not bad else ():
        columns = dict.fromkeys(c for k in range(len(parts)) for c in heads[k, table])
        if table == "moments.csv":  # (a later bag's own topics go before them too, as in a folder read whole)
            columns = [c for c in columns if c not in LAST] + [c for c in LAST if c in columns]
        with open(out / table, "w", newline="", encoding="utf-8") as g:
            w = csv.DictWriter(g, list(columns), restval="", lineterminator="\n")
            w.writeheader()
            for k, p in enumerate(parts):
                paths = [c for c in PLACES if c in heads[k, table]]
                try:
                    with open_table(p / table) as f:
                        for row in csv.DictReader(f):
                            for c in paths:
                                row[c] = (row[c] or "").removeprefix(root)
                            w.writerow(row)
                except (csv.Error, ValueError) as e:
                    return {k: f"its {table} can't be read back ({e})"}
    return bad


if __name__ == "__main__":
    signal.signal(signal.SIGXFSZ, signal.SIG_DFL)  # (a table over the limit ends it with that signal: bagwatch says so)
    here = Path(sys.argv[1])
    asked = json.loads((here / "join.json").read_text())
    (here / "join.json").write_text(json.dumps(join_tables([Path(p) for p in asked["parts"]], here, asked["data"])))
