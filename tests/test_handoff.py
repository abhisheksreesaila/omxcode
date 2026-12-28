"""The other half of tests/test_handoff.mojo: what it exported read by polars, and its quoting through a real shell.
    pixi run python tests/test_handoff.py build/r2/out          (any export: a .parquet with its .windows.json)
Used on the running app's exports too (tests/test_robotics_app.py)."""
import json
import subprocess
import sys
from pathlib import Path


def read_export(parquet: Path):
    """(frame, windows) of one export, its windows.json checked field by field."""
    import polars as pl

    df = pl.read_parquet(parquet)
    w = json.loads(parquet.with_suffix("").with_suffix(".windows.json").read_text())
    assert w["schema"] == "omxplorer.windows.v1", w["schema"]
    assert set(w) == {"schema", "source", "query", "runs", "windows"}, sorted(w)
    for x in w["windows"]:
        assert set(x) == {"run", "robot", "bag_file", "t_start_ns", "t_end_ns"}, x
        assert type(x["t_start_ns"]) is int and x["t_end_ns"] >= x["t_start_ns"], x
        assert x["bag_file"].startswith("/") and (x["run"] == "" or x["run"] in w["runs"]), x
    return df, w


def shell_word(line: str) -> list:
    """What a shell makes of a pasted line: its words, the comment gone."""
    return subprocess.run(["bash", "-c", "set -- " + line + "\nprintf '%s\\0' \"$@\""], capture_output=True, check=True).stdout.decode().split("\0")[:-1]


def main():
    import polars as pl

    out = Path(sys.argv[1] if len(sys.argv) > 1 else "build/r2/out")
    newest = max(out.glob("moments_*.parquet"), key=lambda p: p.stat().st_mtime)
    df, w = read_export(newest)
    assert df["t_ns"].dtype == pl.Int64 and df["t_ns"].to_list() == [None, 1709296496123456791, 1709296496123456789], df
    assert df["bag_file"].to_list()[1:] == ["/data/it's here/spot_2.mcap", "/data/it's here/spot_0.mcap"], df
    assert [float(v) for v in df["speed"]] == [0.75, 0.5, 0.0], df["speed"]
    assert [(x["run"], x["t_start_ns"], x["t_end_ns"] - x["t_start_ns"]) for x in w["windows"]] == [
        ("spot_b", 1709296496123456791, 100_000_000), ("spot_a", 1709296496123456789, 100_000_000)], w["windows"]
    print("handoff-polars: ok", df.shape)
    assert shell_word("rerun '/data/it'\\''s $HOME `id`.mcap'  # t_ns=1 (+12.8s)") == ["rerun", "/data/it's $HOME `id`.mcap"]
    print("handoff-shell: ok")


if __name__ == "__main__":
    main()
