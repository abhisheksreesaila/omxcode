"""Local replay checks with synthetic recordings. Run with pixi run python tests/test_agentreplay.py."""

import json
import sys
import tempfile
import unittest
from pathlib import Path

import duckdb
from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import agentreplay


class ReplayTest(unittest.TestCase):
    def test_height_coverage_counts_distinct_runs(self):
        rows = [dict(episode=e, outcome="success" if e in "ab" else "failure") for e in "abcd"]
        events = [{"kind": "result", "body": "0.6 m or below\nabove 0.6 m"}]
        with tempfile.TemporaryDirectory() as tmp, duckdb.connect() as db:
            data = Path(tmp)
            db.execute("""COPY (SELECT * FROM (VALUES ('a','open'),('a','open'),('b','open'),('c','close'))
                          AS t(episode, gripper_event)) TO ? (FORMAT PARQUET)""", [str(data / "telemetry.parquet")])
            note = agentreplay.review_note(rows, data, events, True)
            self.assertIn("2 runs had no recorded", note["headline"])
            self.assertIn("2 failures", note["detail"])
            self.assertIsNone(agentreplay.review_note(rows, data, [], True))

    def test_blind_uses_the_recorded_categories(self):
        # Logged results are truncated. The category names also appear in the original call.
        events = [{"kind": "call", "body": "E nothing flagged"}, {"kind": "result", "body": "A short or barely moved"}]
        base = dict(duration_s="5", peak_speed="0.1", outcome="failure", grasps="1", missed_grasp="0", slipped="0", clip="")
        rows = [dict(base, **fields) for fields in ({"duration_s": "4"}, {"peak_speed": "0.09"}, {"clip": "a.mp4"},
                                                   {"clip": "b.mp4"}, {"clip": "absent.mp4"}, {"grasps": "0"}, {"missed_grasp": "1"},
                                                   {"slipped": "1"}, {"outcome": "success"})]
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp)
            (data / "a.mp4").touch()
            (data / "b.mp4").touch()
            note = agentreplay.review_note(rows, data, events, False)
            self.assertIn("2 of 2", note["headline"])
            self.assertIn("3 failures outside all four groups, 2 have video", note["detail"])
            self.assertIsNone(agentreplay.review_note(rows, data, [], False))

    def test_one_error_per_query_and_portable_fonts(self):
        with tempfile.TemporaryDirectory(dir=Path.home()) as tmp, sync_playwright() as p:
            root = Path(tmp)
            (root / "fleet.csv").write_text("episode,outcome\na,failure\n")
            (root / "prompt.txt").write_text("Why?\n" + tmp)
            (root / "run.json").write_text(json.dumps(dict(data=tmp, mode="unguided")))
            events = []
            for i, tool in enumerate(["run-query", "screen"]):
                events.append(dict(t=i, kind="call", id=str(i), body=json.dumps(dict(tool=tool, args={}))))
                events.append(dict(t=i, kind="result", id=str(i), body="ERROR status-bar: SQL error" if i == 0 else "status-bar: SQL error"))
            (root / "events.jsonl").write_text("".join(json.dumps(e) + "\n" for e in events))
            agentreplay.build(root)
            page = root / "replay.html"
            self.assertNotIn(str(Path.home()), page.read_text())
            browser = p.chromium.launch(executable_path="/usr/bin/chromium")
            tab = browser.new_page()
            tab.goto(page.as_uri() + "#bake")
            self.assertEqual(tab.evaluate("[calls.length, sqlErrors, errors, REVIEW, CHART]"), [2, 1, 0, 0, 0])
            browser.close()


if __name__ == "__main__":
    unittest.main()
