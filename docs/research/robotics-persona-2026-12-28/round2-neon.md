# omxplorer — Senior Robotics Engineer Review (Round 2)

Good catch on H.264 playback and Robot Search's LeRobot export. Still, checking `mojoui/fleet.mojo` and `mojoui/fleetjobs.mojo` surfaced snags in tonight's plan that will bite on day one unless fixed alongside R1–R3.

---

## 1. Does this get me to try it tomorrow? Ranking & misses

**Yes—for solo ROS 2 bag triage on my workstation, R1+R2+R3 gets me to install and run it on last weekend's bags tomorrow.** Not for LeRobot yet (raw folder open is deferred), and **not** for rolling out omxplorer Server to my 15-person shop (single-process crash-all-sessions is still deferred).

**Ranking (most → least impact on my decision):**
**R1 > R2 > R3 > S2 > S1**

- **R1 (blocker):** Fixes silent 95% split-bag loss and silent topic drops. In `mojoui/fleet.mojo`, `Run.note` records unread topics then drops them before building `runs_table`—put `skipped_topics` into `runs` too, not just a toast.
- **R2 (blocker):** Closes the loop to Foxglove and Python. **Hidden dependency:** `fleet.mojo` rounds `time_s` to 3 decimals (ms) and drops `bag_file`. R1 must keep `int64` `t_ns` and each split's `[start_ns, end_ns]` so R2 hands me the exact nanosecond and split file.
- **R3 (strong want):** `omxplorer /data/bags` launches from a terminal or eval script.
- **S2 (useful solo on my GPU box, not team-ready):** Pre-warms Monday bags, *only* if `FleetJob` stops writing `<bags_dir>/fleet` inside `--data` (real NAS mounts are `:ro`).
- **S1 (wrong for tonight):** A desktop Publish button pointing at a single-process server I won't give my team adds zero adoption value tomorrow. Drop S1 before cutting corners on R1/R2.

---

## 2. Exact shapes for R2

### Copied text ("Copy bag + time")
Default action **"Copy Foxglove command"** — one line, shell-safe single quotes, pastes straight into a terminal and opens the exact split `.mcap`, with exact nanosecond + ISO + relative time in a trailing comment for Foxglove's seek bar:
```sh
foxglove-studio '/abs/path/bags/r2b_run04/r2b_run04_3.mcap'  # t_ns=1735362142815000000 (2024-12-28T05:02:22.815Z, +42.8s)
```
Sibling actions in the same menu:
- **"Copy Rerun command"**: `rerun '/abs/path/bags/r2b_run04/r2b_run04_3.mcap'  # t_ns=1735362142815000000 (+42.8s)`
- **"Copy path + t_ns"** (tab-separated, for Slack/scripts): `/abs/path/bags/r2b_run04/r2b_run04_3.mcap	1735362142815000000`

### Exported files ("Export rows")
Write two files to a user-chosen folder (default `./exports/`), named from the active table/query slug and UTC stamp:
1. **`<slug>_<YYYYMMDD-HHMMSS>.parquet`** — filtered rows with native types (not CSV), always including provenance columns:
   - *ROS 2 fleet (`runs`/`moments`/`stops`):* `run` (utf8), `robot` (utf8), `bag_dir` (utf8, abs), `bag_file` (utf8, abs split `.mcap`/`.db3`), `t_ns` (int64), `t_start_ns` (int64), `t_end_ns` (int64), `t_rel_s` (float64), plus all visible columns. (`moments`: `t_start_ns = t_end_ns = t_ns`; `stops`: stop span; `runs`: bag span.)
   - *LeRobot sheets:* `episode_index` (int64), `frame_index` (int64, nullable if episode-level), `timestamp_s` (float64), `dataset_root` (utf8), plus visible columns.
2. **`<slug>_<YYYYMMDD-HHMMSS>.windows.json`** (ROS 2) or **`.episodes.json`** (LeRobot):
   - *ROS 2:* `{"schema": "omxplorer.windows.v1", "source": "/data/bags", "query": "SELECT ...", "runs": ["r2b_run04"], "windows": [{"run": "r2b_run04", "robot": "r2b", "bag_file": "/data/bags/r2b_run04/r2b_run04_3.mcap", "t_start_ns": 1735362142000000000, "t_end_ns": 1735362145500000000}]}`
   - *LeRobot:* `{"schema": "omxplorer.episodes.v1", "dataset_root": "/data/droid", "query": "SELECT ...", "episodes": [12, 47, 108], "frames": [{"episode_index": 12, "from_frame": 140, "to_frame": 210}]}`

With that exact shape, `pl.read_parquet(...)` and `LeRobotDataset(..., episodes=json.load(f)["episodes"])` need zero glue.

---

## 3. Exact requirements for S2 (watcher ingest)

**Safety rules first:** Never write derived outputs into `--data`; write to `OMX_STATE_DIR/fleets/<watch_name>/` via temp dir + atomic swap. Ignore `*.part`/`*.tmp`, wait until `metadata.yaml` exists and split file sizes/mtimes are stable for ≥10 s (so `rsync` doesn't race the watcher), and skip unchanged bags incrementally instead of re-decoding all 60 bags on every new arrival.

**Ingest report (`OMX_STATE_DIR/fleets/<watch_name>/ingest_report.json` + append-only `ingest.jsonl`):**
- *Batch header:* `started_at`, `finished_at`, `total_ms`, `bags_ok`, `bags_partial`, `bags_failed`, `bags_skipped_unchanged`, `moments_rows`.
- *Per-bag entry:* `bag`, `status` (`ok` | `partial` | `failed` | `skipped_unchanged`), `splits_read` (ordered filenames + total bytes), `duration_s`, `messages_read`, `cameras_extracted` (topics), `skipped_topics` (`[{"topic", "type", "encoding", "reason", "msg_count"}]`), `ingest_ms`, `error`.

**Where the team sees it:**
1. **Top of `#mojoui-server-drawer` under a new `Fleets` section** (above `Data`), one row per watched folder: `bags · 58 ok · 2 partial · 0 failed · 06:14`—one click opens the live fleet.
2. **A persistent Ingest Health pill inside the opened fleet** (`"2 partial · 7 skipped topics"`) that opens the per-bag report table, plus `skipped_topics` as a column in `runs`.
3. **A stable URL (`/fleet/<name>`)** that always serves the latest committed ingest, plus one JSON summary line on stdout (or `--on-complete <cmd>`) so we can trigger Slack ourselves.

---

## 4. Strongest objection to this plan

Splitting a single pre-freeze night between the local robotics loop (R1–R3) and server polish (S1–S2) risks shipping a half-finished server no team can deploy while leaving subtle data bugs in R1–R2. Because per-session crash isolation and reverse-proxy auth are deferred, I still cannot put omxplorer Server in front of 15 engineers—which makes a desktop Publish button (S1) dead weight tomorrow, and makes an overnight watcher (S2) dangerous if it reuses `FleetJob`'s write-into-source-folder and full-reingest behavior on a read-only NAS. Meanwhile, `fleet.mojo` still truncates timestamps to milliseconds (`time_s`), omits `bag_file` and `Run.note` from tables, and writes CSVs—meaning R2 will be subtly broken unless R1 fixes the fleet schema underneath it first. Cut S1 tonight, keep S2 strictly read-only-safe and atomic, and put the saved hours into making R1+R2+R3 airtight.
