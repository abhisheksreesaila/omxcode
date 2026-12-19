"""S-001 live integration test: verify omxplorer web module opens a format-3 investigation .omx
(with inline query table card, links, QueryBook queries, card-sourced chart, and data_dir ref resolution),
handles missing external refs gracefully without crashing, and keeps data_source intact across Save."""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "build" / "omxplorer" / "web"


def test_format3_live_open_and_save():
    assert (MOD_DIR / "mojoui_app.so").exists(), f"missing {MOD_DIR / 'mojoui_app.so'}"
    with tempfile.TemporaryDirectory() as td:
        data_dir = Path(td) / "data"
        docs_dir = Path(td) / "docs"
        cfg_dir = Path(td) / "cfg"
        data_dir.mkdir()
        (data_dir / "robot").mkdir()
        (data_dir / "robot" / "fleet.parquet").write_bytes(b"placeholder")
        docs_dir.mkdir()
        cfg_dir.mkdir()

        # Build a format-3 .omx using our real Mojo test binary? Even better: write one via pyarrow matching format-3 schema
        # AND then trigger SAVE inside omxplorer to verify omxplorer itself writes format-3 with all investigation fields!
        import pyarrow as pa
        import pyarrow.parquet as pq

        omx_in = docs_dir / "fleet_inv.omx"
        inline_q = {
            "cols": [{"n": "lab", "k": 2, "s": 0}, {"n": "failures", "k": 0, "s": 0}],
            "data": [{"w": ["AUTOLab", "TRI"], "i": [0, 1]}, [42, 7]],
        }
        meta = {
            "omx": 3,
            "columns": [
                {"name": "episode", "format": {"style": 0, "decimals": -1, "thousands": True, "parens": False, "symbol": "$"}, "style": 0},
                {"name": "outcome", "format": {"style": 0, "decimals": -1, "thousands": True, "parens": False, "symbol": "$"}, "style": 0},
            ],
            "formulas": [],
            "cells": [],
            "tabs": ["Fleet", "Report"],
            "objects": [],
            "report": {"tiles": [], "filter": {"col": -1, "word": ""}},
            "investigation": {
                "source_ref": "robot/fleet.parquet",
                "source_abs": str(data_dir / "robot" / "fleet.parquet"),
                "ref_only": False,
                "dest": 0,
                "sidecar_mode": 0,
                "sidecar_tab": 0,
                "qb_active": 1,
                "tables": [
                    {
                        "name": "lab_failures",
                        "source_ref": "",
                        "abs_path": "",
                        "sql": "SELECT lab, COUNT(*) AS failures FROM fleet GROUP BY lab",
                        "note": "Query result",
                        "x": 40, "y": 420, "w": 520, "h": 300,
                        "inline": inline_q,
                    }
                ],
                "media": [
                    {
                        "name": "missing_clip",
                        "source_ref": "robot/does_not_exist.mp4",
                        "abs_path": "",
                        "kind": 3, "x": 600, "y": 40, "w": 480, "h": 320, "time": 5.5,
                    }
                ],
                "docs": [],
                "tracks": [],
                "links": [
                    {
                        "kind": 1,
                        "a_card": "Fleet", "a_col": "episode", "a_table": "",
                        "b_card": "lab_failures", "b_col": "lab", "b_table": "",
                        "scale": 1.0, "offset": 0.0, "scale_y": 1.0, "offset_y": 0.0, "by": 0,
                    }
                ],
                "queries": [
                    {"name": "All runs", "sql": "SELECT * FROM fleet", "ask": "", "result_table": ""},
                    {"name": "Lab failures", "sql": "SELECT lab, COUNT(*) AS failures FROM fleet GROUP BY lab", "ask": "failures by lab", "result_table": "lab_failures"},
                ],
                "card_objects": [
                    {
                        "source": "lab_failures", "kind": 1, "x": 600, "y": 420, "w": 480, "h": 300,
                        "value_col": "failures", "group_col": "lab", "across_col": "",
                        "style": 0, "combine": 0, "order": 0, "top": 0, "part": 0,
                    }
                ],
                "card_tiles": [],
            },
        }
        tbl = pa.table({"episode": ["F00118", "F00119"], "outcome": ["fail", "ok"]})
        tbl = tbl.replace_schema_metadata({b"omx": json.dumps(meta).encode()})
        pq.write_table(tbl, omx_in, compression="NONE")

        code = f"""
import json, sys, pyarrow.parquet as pq
sys.path.insert(0, {str(MOD_DIR)!r})
import mojoui_app as mod
h = mod.new_session()
mod.hosted(h, {str(docs_dir)!r}, 0)
mod.open_path(h, {str(omx_in)!r})
v = mod.view(h)
assert "fleet_inv.omx" in v, f"missing opened filename in view"
assert "1 missing ref" in v, f"missing ref count not reported in status bar"
assert "lab_failures" in v, f"inline query table card not restored"

# Trigger SAVE menu item (find Save button/item node msg)
nodes = json.loads(v)
save_node = None
for idx, n in enumerate(nodes):
    if n.get("text") == "Save" and n.get("msg", 0) > 0:
        save_node = idx
        break
assert save_node is not None, "Save menu item not found"
mod.event(h, save_node, 0, "", 0)
mod.close(h)

# Read back the saved Parquet metadata and verify format 3 preserved tables, links, queries, card_objects!
pf = pq.read_metadata({str(omx_in)!r})
raw = pf.metadata.get(b"omx")
assert raw, "saved .omx missing omx metadata"
saved = json.loads(raw.decode())
assert saved["omx"] == 3, f"expected format 3, got {{saved['omx']}}"
inv = saved["investigation"]
assert len(inv["tables"]) == 1 and inv["tables"][0]["name"] == "lab_failures", f"tables lost: {{inv['tables']}}"
assert "inline" in inv["tables"][0], "inline table snapshot lost on re-save"
assert len(inv["links"]) == 1 and inv["links"][0]["b_card"] == "lab_failures", f"links lost: {{inv['links']}}"
assert len(inv["queries"]) == 2 and inv["queries"][1]["name"] == "Lab failures", f"queries lost: {{inv['queries']}}"
assert len(inv["card_objects"]) == 1 and inv["card_objects"][0]["source"] == "lab_failures", f"card_objects lost: {{inv['card_objects']}}"
assert inv["source_ref"] == "robot/fleet.parquet", f"source_ref clobbered by save: {{inv['source_ref']}}"
print("OK_S001_LIVE")
"""
        env = dict(os.environ, CUDA_VISIBLE_DEVICES="", OMX_DATA_DIR=str(data_dir), OMX_CONFIG=str(cfg_dir), OMX_DOCUMENTS=str(docs_dir))
        r = subprocess.run([sys.executable, "-c", code], env=env, capture_output=True, text=True, timeout=30)
        assert r.returncode == 0, f"S-001 live test failed:\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}"
        assert "OK_S001_LIVE" in r.stdout


if __name__ == "__main__":
    test_format3_live_open_and_save()
    print("ALL S-001 LIVE ROUNDTRIP TESTS PASSED")
