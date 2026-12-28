"""The bags' tables (hosts/fleet_ingest_main.mojo wrote each) → one fleet's: run by mojoui/hosts/bagwatch.py under bagjail.py, so
what a bag put into its tables is parsed there and not in the server.

    python -I bagjoin.py OUT    # OUT/join.json: {"parts": [folders], "data": the data folder, "most": bytes a table, "all": bytes of
                                # them together, "memory": bytes one takes to open (0: not asked), "kept": [the parts in the fleet
                                # already]} → OUT's tables, and join.json: {"bad": {part's place: why it can't be in}, "largest": the
                                # part to blame when the writing itself fails}

A fleet has a size: MAX_MOMENTS rows, MAX_COLUMNS columns, bytes on the disk and in the memory of who opens it. It's worked out
before anything is written (every row carries a comma for each column it lacks), and the bags there's no room for are left out by
name: those already in the fleet have their place first, then the cheapest, so a new bag never pushes out one that was there.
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
CELL = 40  # bytes of memory a cell takes as its table is opened, an empty one too, beside 3 times the file (measured)
FIELD_MAX = 4 << 20  # characters in one cell
TEXT_CELL = 320  # … and one with a text of its own, beside 4 times the file (measured: 272 to 310 and less)
TEXTS = ("runs.csv", "skipped.csv")  # rows of names, paths and lists; the others are numbers but for a few repeated words


def to_open(table, cells, size):
    """The memory opening a table takes, at most."""
    return (4 << 20) + cells * TEXT_CELL + 4 * size if table in TEXTS else cells * CELL + 3 * size


def open_table(path):
    return open(path, newline="", encoding="utf-8", errors="replace")


def rows_of(path):
    """Its lines but the first (a line break inside a cell counts too: never fewer rows than there are)."""
    with open(path, "rb") as f:
        return max(0, sum(block.count(b"\n") for block in iter(lambda: f.read(1 << 20), b"")) - 1)


def choose(heads, rows, sizes, kept, bad, most, all_most, memory):
    """Adds to `bad` the parts the fleet has no room for → the last one it had room for (the costliest newcomer)."""
    ks = [k for k in dict.fromkeys(k for k, _ in heads) if k not in bad]
    total, having = {t: sum(rows[k, t] for k in ks) for t in TABLES}, {t: {} for t in TABLES}
    for t in TABLES:
        for k in ks:
            for c in heads[k, t]:
                having[t][c] = having[t].get(c, 0) + rows[k, t]
    cost = {k: sum(sizes[k, t] + sum(total[t] - having[t][c] for c in heads[k, t]) for t in TABLES) for k in ks}  # (the commas are whose column it is)
    have = {t: (0, 0, 0, set()) for t in TABLES}  # rows, bytes, cells that are written, columns
    last = None
    for k in sorted(ks, key=lambda k: (k not in kept, cost[k], k)):
        new, bytes_, why = {}, 0, ""
        for t in TABLES:
            r, s, full, columns = have[t]
            head, n = heads[k, t], rows[k, t]
            r, s, full, columns = new[t] = r + n, s + sizes[k, t], full + n * len(head), columns | set(head)
            size = s + r * len(columns) - full
            bytes_ += size
            if len(columns) > MAX_COLUMNS:
                why = f"the fleet would have more than {MAX_COLUMNS} columns with its topics"
            elif t == "moments.csv" and r > MAX_MOMENTS:
                why = f"left out: the fleet would have more than {MAX_MOMENTS:,} moments with it (it has {n:,})"
            elif size > most:
                why = f"left out: the fleet's {t} would be over {most >> 20:,} MB with it (its topics have {len(head):,} columns)"
            elif memory and to_open(t, r * len(columns), size) > memory:
                why = f"left out: the fleet's {t} would take more than {memory >> 20:,} MB of memory to open with it (its part has {len(head):,} columns and {n:,} rows)"
            if why:
                break
        if not why and bytes_ > all_most:
            why = f"left out: there is no room on the server's disk for the fleet with it (over {all_most >> 20:,} MB)"
        if why:
            bad[k] = why
        else:
            have, last = new, k
    return last


def join_tables(parts, out, data, kept=(), most=MAX_BYTES, all_most=4 * MAX_BYTES, memory=0, about_to=lambda largest: None):
    """Each bag's tables → one of each: the columns are the bags' together, in first-seen order, empty where a bag has none
    (what mojoui.fleet does for a folder read whole), its paths relative to `data`. → {part's place: why it can't be in};
    any: nothing was joined. about_to(the part to blame): called before the writing starts."""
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
    about_to(choose(heads, rows, sizes, set(kept), bad, most, all_most, memory))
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

    say(join_tables([Path(p) for p in asked["parts"]], here, asked["data"], asked["kept"], asked["most"], asked["all"], asked["memory"], lambda largest: say({}, largest)), None)
