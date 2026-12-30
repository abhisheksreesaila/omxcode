# omxplorer — Senior Robotics Engineer Review (Round 1)

*Persona: Senior robotics engineer (8 yrs manipulation + mobile robots, ~15-person ROS 2 shop). Daily Foxglove for field triage, Rerun for robot-learning datasets, LeRobot policy training on a 2× GPU workstation + shared GPU box.*

---

## 1. First reaction

No, I wouldn't install it this week. The speed is real (16.8M telemetry rows in ~40 ms on a 3090, 6 bags in ~2 s), and I want a free local SQL-over-fleet tool so I don't pay Foxglove per query-hour to triage bags on our NAS. Today it breaks on real shop layouts—it only reads the first `.mcap` in a split rosbag2 folder (`mojoui/bag.mojo`), can't open a raw LeRobot folder in-app without a prep script (and its decoder is AV1-only), and gives me no handoff back to Foxglove or PyTorch once I find the bad moments.

---

## 2. The ONE moment where Foxglove + Rerun + notebooks fail me

Monday morning after weekend runs: 60 split ROS 2 bags (~90 GB on our GPU box) or a 1,500-episode LeRobot dataset after a policy checkpoint drops from 84% to 69% grasp success. I need every moment across all 60 bags where gripper effort spiked or base velocity stalled near zero while a task was active, failure rates by robot/firmware, 30 clips scrubbed in two minutes, and the 3 weirdest timestamps sent to Foxglove 3D (or bad episode IDs dropped from training).

How my stack fails today:
- **Foxglove**: Local Studio opens one bag at a time. Foxglove Data Platform has real fleet search—message content search, events, 2026 Semantic Search via NVIDIA Cosmos-Embed1, and an Agent sidebar/MCP ([Foxglove Data Platform](https://foxglove.dev/data-platform), [Foxglove Pricing](https://foxglove.dev/pricing)). Free caps at 10 GB storage and **1 hr/month query time** (streaming + search both count); Pro meters query-hours and indexing on top of $42/dev seats; on-prem self-hosting is Enterprise-only. I'm not uploading 90 GB of internal weekend bags to a metered cloud for five exploratory queries.
- **Rerun**: Open-source Rerun is my daily driver for one `.rrd` or LeRobot v2.1/v3.0 episode in 3D ([Rerun docs](https://rerun.io/docs)), plus `rerun-lerobot`. Fleet cataloging and dataframe queries over object storage live in commercial Rerun DB / Redap ([Rerun](https://rerun.io)), not as a zero-setup local SQL browser over raw ROS 2 bags on NFS.
- **Python notebook**: Every Monday I write a throwaway 80-line `mcap_ros2` + `polars`/`duckdb` script, wait 10–15 min to scan 60 bags, dump timestamps to CSV, paste them into Foxglove one by one, and hack an HTML video grid. That burns 2–4 hours a week and rots by Friday.

**Does omxplorer's pitch hit that pain?** Yes—dead center. "Question across the whole fleet → the moment" is the exact gap between single-recording viewers and metered clouds. The pitch is right; ingestion and handoff plumbing aren't ready yet.

---

## 3. "Make me use it tomorrow": 3 smallest things (ranked)

1. **One-command open of multi-split rosbag2 folders AND raw LeRobot datasets (`omxplorer /data/bags`, `omxplorer /data/my_lerobot`) with H.264/HEVC video.**
   - `Bag.open` (`mojoui/bag.mojo:810`) sorts `.mcap` files in a bag folder and opens only `names[0]`. Every ROS 2 shop records with `--max-bag-size` (`run_0.mcap`…`run_24.mcap`), so omxplorer silently drops ~95% of a real mission.
   - LeRobot isn't openable directly in-app (DROID needed `scripts/robot_data.py` offline), and `omxcore`'s decoder is AV1-only (`facts.md`) while most LeRobot MP4s are H.264. Stitch split MCAPs, play H.264/HEVC, and make `omxplorer <dir>` land in the sheet in <5 s.

2. **One-click handoff back to Foxglove, Rerun, and PyTorch/LeRobot.**
   - PDF/clip packs help a PM, not TF debugging or retraining. Add two actions on any row or filtered query:
     - **"Open / copy in Foxglove"** (exact split `.mcap` path + `timestamp_ns`, or local `foxglove-studio` / `rerun` CLI command).
     - **"Export subset → Parquet / `episodes.json`"** (filtered `episode_index` IDs or `(bag_path, t_start_ns, t_end_ns)` windows straight into `lerobot` or Python eval).

3. **No silent topic drops and no 10 Hz aliasing on high-rate events.**
   - Hardcoded **10 Hz** (`moments`, `facts.md`) aliases past 100 Hz contact spikes, gripper slips, and IMU jolts. Silently skipping `XCDR2`, protobuf, or unjoined topics means I can't trust "0 matches."
   - Add a **"Skipped topics & why"** banner on load, plus native-rate (or `--rate 50`) drill-down for the selected bag.

---

## 4. Deal-breakers

**Must have to even try (5-minute kill switches):**
- **Silent data loss**: Reading only `bag_0.mcap`, silently skipping XCDR2/custom topics, or refusing H.264 LeRobot MP4s. If a triage tool omits data quietly, I uninstall it.
- **Install friction**: Anything beyond a self-contained Linux binary/tarball on Ubuntu 22.04/24.04 (no Mojo/pixi toolchain setup or brittle CUDA pinning).
- **No exit ramp**: Results trapped in `.omx` and PDFs instead of Parquet/JSON + Foxglove timestamps.

**Must have to keep using (week-2 kill switches):**
- **Bus-factor / lock-in**: 15 stars, 7 downloads, solo founder. Acceptable *only* if it stays MIT, reads raw MCAP/Parquet/LeRobot in place, and `.omx` stays transparent.
- **Scriptability**: Don't need a live `rr.log` SDK, *do* need `omxplorer --open <dir>` or a tiny Python launcher so eval scripts pop open failed rollouts automatically.
- **Server crash isolation**: "One crash ends everyone's session" (`facts.md`) is fine solo, fatal on a 15-person box.

**NOT deal-breakers:** No 3D/URDF/TF/point clouds, no live ROS 2 streaming, no Windows, no plugin marketplace. Foxglove and Rerun own 3D and live.

---

## 5. Gap table vs Foxglove and Rerun

| Capability | Foxglove (2026) | Rerun (2026) | omxplorer today | Importance / Compete? |
|---|---|---|---|---|
| **Free local/on-prem fleet SQL + video scrub** | Cloud metered (Free: 10 GB, 1 hr query/mo; on-prem Enterprise) | Commercial Rerun DB / Redap; local viewer is single-file | **Strongest asset** (40 ms / 16.8M rows, GPU, MIT) | **Blocker — WIN HERE** |
| **Multi-split MCAP + XCDR1/2 + skip warnings** | Gold standard | MCAP import | Fast XCDR1/sqlite3; 1st split `.mcap` only, no XCDR2, silent skips | **Blocker** |
| **Raw LeRobot open + H.264/HEVC** | Conversion | Native v2.1 & v3.0 + `rerun-lerobot` | Offline script; AV1-only engine | **Blocker** |
| **Training export + jump to Foxglove/Rerun** | Episodes API / Studio | `rerun-lerobot` + Arrow SDK | PDF/clip pack only | **Blocker** |
| **Fast labeling → readable rules** | Manual Events + API | External scripts | **Unique win** (20 labels → rule in 55 ms) | **Strong want — WIN HERE** |
| **Drop-in local GPU model columns** | Cloud automations / Cosmos | External Python | Works (YOLO/ViT/XGBoost/ONNX); phrase search FAIL (P@10 0.36) | **Strong want** |
| **3D scene, URDF, TF, point clouds** | Best in class (ROS 2) | Best in class (spatial AI) | None | **DO NOT COMPETE** |
| **Live streaming / logging SDK** | `foxglove_bridge` | `rr.log` (Py/Rust/C++) | None | **DO NOT COMPETE** |
| **Layout/panel marketplace** | Mature | Blueprints | Fixed sheet + cards | **DO NOT COMPETE** |

---

## 6. Desktop + Server (team lead view)

Today I would **not** ask IT for a box for omxplorer Server. Single-process crash-all-sessions, one shared key, unverified Docker image, and CLI-only publish (`scripts/omx-publish`) aren't team infrastructure.

**What the server must do that a laptop can't:**
1. **Isolated, read-only access next to 20 TB of raw data.** Per-session worker isolation so one bad query never kills ten teammates; verified Docker image mounted `:ro` over our NAS/NFS archive.
2. **Unattended headless GPU jobs** (the actual reason to get a server box):
   - **Folder watcher / nightly ingest**: index newly synced bags into `runs`/`moments`/`stops` Parquet caches + H.264 seek tables overnight so Monday triage opens in 1 s.
   - **Overnight GPU sweeps**: run YOLO/OWLv2 or vision embedders at 2 AM on spare GPUs over new bags/episodes, writing feature columns alongside the dataset, and re-embed when models change.
   - **Auto-triage sheets**: run last week's saved learned classifier on incoming bags and post a fresh "Weekend anomalies" link to Slack by 8 AM.
3. **Minimal auth sanity**: accept reverse-proxy identity (`X-Forwarded-User` from Tailscale/OAuth2-Proxy) instead of one shared password.

**What "desktop and server are in sync" means concretely:**
Not Figma co-editing. It means:
- My local desktop app connects to `https://fleet-box.internal` and queries 20 TB in place—SQL/GPU run on the box, only the 300 matching rows and scrubbed frames stream to my laptop.
- **"Cache slice locally"** pulls just 15 failing episodes (~150 MB) for offline debugging or Python work.
- **"Publish & copy link"** sits in the desktop toolbar (no CLI step); a teammate opens `/s/{token}`, lands on my exact cursor/query, and can click **"Open in desktop"** or **"Copy Foxglove timestamp"**.

---

## 7. The spark (<60 s demo on a public dataset)

- **Dataset:** **DROID (all 63,344 episodes, raw LeRobot v3 folder)**—every manipulation engineer knows it and knows it's noisy.
- **Question:** *"Find every 'success' episode where the gripper never closed or the arm stood idle for >40% of the episode, by lab—label 15 bad demos and export a clean training split."*
- **55-second flow:**
  - `0:00` `omxplorer /data/droid_lerobot` (no prep script) → 63,344 episodes / 16.8M rows in <2 s.
  - `0:08` Run query → 40 ms → bar chart by lab exposes hundreds of idle/mislabeled "success" demos.
  - `0:20` Click 5 rows → wrist + exterior video and gripper/velocity lanes jump to the stall instant.
  - `0:32` Label 12 rows (`dirty`/`clean`) → **Learn** (55 ms) → readable rule flags ~1,200 dirty episodes across 13 labs.
  - `0:48` **Export clean IDs (`droid_clean.json`)** → straight into `lerobot` training.

Not a staged single-clip replay—saving $500 of wasted GPU training in under a minute.

---

## Pushback I expect from the builder

Arguing against my own top 3—the cheapest version that still gets me to try it tomorrow:

1. **Against #1 (split MCAP + raw LeRobot + H.264/HEVC):**
   - *Pushback:* "NVDEC H.264/HEVC plus legacy LeRobot v2.1 is weeks of codec work."
   - *Cheapest version:* Fix multi-split `.mcap` stitching in `mojoui/bag.mojo` (1-day bug fix, non-negotiable). Auto-detect LeRobot v3 in `omxplorer <dir>` and fall back to system `ffmpeg` for H.264/HEVC until NVDEC lands. Skip v2.1 and print the 1-line v2→v3 converter command.

2. **Against #2 (Foxglove deep-link + LeRobot export):**
   - *Pushback:* "Foxglove has no reliable local-file URI on Linux, and a LeRobot writer is scope creep."
   - *Cheapest version:* Don't serialize LeRobot. Just add (a) **"Copy bag + timestamp"** (`<abs_path.mcap> @ <t_ns>` + `foxglove-studio <path>`) and (b) **"Export selected rows → Parquet / JSON"** (20 lines—my dataloader only needs `episode_index` ints).

3. **Against #3 (configurable rates + XCDR2 + raw images):**
   - *Pushback:* "Full XCDR2 and arbitrary-rate fleet joins blow up RAM when 10 Hz covers 90% of scans."
   - *Cheapest version:* Keep 10 Hz for fleet-wide `moments`. Add (a) a loud **"Skipped topics"** banner on load so XCDR2/protobuf never vanish silently, and (b) native-rate decode only for the *one* selected bag when I click a row.
