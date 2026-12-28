"""The bags' tables (hosts/fleet_ingest_main.mojo wrote each) → one fleet's: run by mojoui/hosts/bagwatch.py under bagjail.py, so
what a bag put into its tables is parsed there and not in the server.

    python -I bagjoin.py OUT    # OUT/join.json: {"parts": [folders], "data": the data folder, "most": bytes a table} →
                                # OUT's tables, and join.json:
                                # {"bad": {part's place: why it can't be in}, "largest": the part that costs the most}

A fleet has a size: MAX_MOMENTS rows, MAX_BYTES a table (less on a small server). Before anything is written each table's size is worked out (every row
carries a comma for each column it lacks), and over it the bags that cost the most are left out, by name, until it fits.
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
MAX_MOMENTS = 5_000_000
MAX_BYTES = 1 << 30  # one table
FIELD_MAX = 4 << 20  # characters in one cell


def open_table(path):
    return open(path, newline="", encoding="utf-8", errors="replace")


def rows_of(path):
    """Its lines but the first (a line break inside a cell counts too: never fewer rows than there are)."""
    with open(path, "rb") as f:
        return max(0, sum(block.count(b"\n") for block in iter(lambda: f.read(1 << 20), b"")) - 1)


def costs(ks, heads, rows, sizes):
    """One table of the parts `ks` put together → (its bytes, {part: what it costs}). Every row lacks some columns, a comma
    each: they are the cost of whoever brought the column, not of the rows."""
    total, have = sum(rows[k] for k in ks), {}
    for k in ks:
        for c in heads[k]:
            have[c] = have.get(c, 0) + rows[k]
    lacking = {c: total - n for c, n in have.items()}
    return sum(sizes[k] for k in ks) + sum(lacking.values()), {k: sizes[k] + sum(lacking[c] for c in heads[k]) for k in ks}


def too_much(heads, rows, sizes, bad, most):
    """Adds to `bad` the parts to leave out so that no table is over `most` bytes → the part that costs the most of those left."""
    largest = None
    for table in TABLES:
        ks = [k for k, t in heads if t == table and k not in bad]
        h, r, z = ({k: x[k, table] for k in ks} for x in (heads, rows, sizes))
        if table == "moments.csv":
            total = sum(r.values())
            for k in sorted(ks, key=lambda k: (-r[k], k)):  # (the longest first)
                if total <= MAX_MOMENTS:
                    break
                bad[k] = f"left out: the fleet would have more than {MAX_MOMENTS:,} moments with it (it has {r[k]:,})"
                total -= r[k]
            ks = [k for k in ks if k not in bad]
        cost = costs(ks, h, r, z)[1]
        ks.sort(key=lambda k: (cost[k], k))
        fit, over = 0, len(ks) + 1  # (as many of the cheapest as fit: another part only ever adds, so halving finds where)
        while over - fit > 1:
            middle = (fit + over) // 2
            fit, over = (middle, over) if costs(ks[:middle], h, r, z)[0] <= most else (fit, middle)
        for k in ks[fit:]:
            bad[k] = f"left out: the fleet's {table} would be over {most >> 20:,} MB with it (its topics have {len(h[k]):,} columns)"
        if fit and table == "moments.csv":
            largest = ks[fit - 1]
    return largest


def join_tables(parts, out, data, most=MAX_BYTES, about_to=lambda largest: None):
    """Each bag's tables → one of each: the columns are the bags' together, in first-seen order, empty where a bag has none
    (what mojoui.fleet does for a folder read whole), its paths relative to `data`. → {part's place: why it can't be in};
    any: nothing was joined. about_to(the largest part): called before the writing starts."""
    csv.field_size_limit(FIELD_MAX)
    heads, rows, sizes, bad = {}, {}, {}, {}
    for k, p in enumerate(parts):
        try:
            for table in TABLES:
                with open_table(p / table) as f:
                    heads[k, table] = next(csv.reader(f), [])
                rows[k, table], sizes[k, table] = rows_of(p / table), (p / table).stat().st_size
        except (OSError, csv.Error) as e:
            bad[k] = f"its tables can't be read back ({e})"
    for table in TABLES:
        every = set()
        for k in sorted((k for k in range(len(parts)) if k not in bad), key=lambda k: len(heads[k, table])):  # (the widest is the one left out)
            if len(every | set(heads[k, table])) > MAX_COLUMNS:
                bad[k] = f"the fleet would have more than {MAX_COLUMNS} columns with its topics"
            else:
                every.update(heads[k, table])
    about_to(too_much(heads, rows, sizes, bad, most))
    root = data.rstrip("/") + "/"
    for table in TABLES if not bad else ():
        columns = dict.fromkeys(c for k in range(len(parts)) for c in heads[k, table])
        if table == "moments.csv":  # (a later bag's own topics go before them too, as in a folder read whole)
            columns = [c for c in columns if c not in LAST] + [c for c in LAST if c in columns]
        with open(out / table, "w", newline="", encoding="utf-8") as g:
            w = csv.writer(g, lineterminator="\n")
            w.writerow(columns)
            for k, p in enumerate(parts):
                head = heads[k, table]
                from_ = [head.index(c) if c in head else len(head) for c in columns]  # (the last cell of `row` below: empty)
                paths = [head.index(c) for c in PLACES if c in head]
                try:
                    with open_table(p / table) as f:
                        lines = csv.reader(f)
                        next(lines, None)
                        for row in lines:
                            row += [""] * (len(head) + 1 - len(row))
                            row[len(head)] = ""
                            for c in paths:
                                row[c] = "." if row[c] == root[:-1] else row[c].removeprefix(root)  # (a loose file's folder can be the data folder itself)
                            w.writerow([row[c] for c in from_])
                except (csv.Error, ValueError) as e:
                    return {k: f"its {table} can't be read back ({e})"}
    return bad


if __name__ == "__main__":
    signal.signal(signal.SIGXFSZ, signal.SIG_DFL)  # (a table over the limit ends it with that signal: bagwatch says so)
    here = Path(sys.argv[1])
    asked = json.loads((here / "join.json").read_text())

    def say(bad, largest):
        (here / "join.json").write_text(json.dumps({"bad": bad, "largest": largest}))

    say(join_tables([Path(p) for p in asked["parts"]], here, asked["data"], asked["most"], lambda largest: say({}, largest)), None)
