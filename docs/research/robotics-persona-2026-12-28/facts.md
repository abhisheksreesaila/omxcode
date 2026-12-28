# omxplorer: fact sheet for the robotics-engineer interview (2026-12-28)

Everything here is checked against the code or a report in the omxcode repo (main checkout:
/home/abhisheksreesaila/Projects/mxapp/mojo-ui-omxcode). Where a claim has a limit, the limit is written next to it.

## What it is
- A desktop data app ("investigation" workbench) written in Mojo on the omxcode UI framework and the omxcore engine
  (SQL + vector index + GPU group-bys, linked into the app's process like SQLite). Free, MIT.
- Runs: Linux (GTK, released download), web host (same app served to a browser; canvases streamed as H.264), Mac
  (builds and runs on GitHub's macOS runners and the owner's M4; CPU build is the download). No Windows. Phones later.
- Positioning on its page: "Robotics viewers replay one recording. omxplorer starts from a question across the whole
  fleet, then shows you the moment."

## What works today (measured, with the report that proves it)
- Fleet as a sheet: 63,344 DROID episodes (13 labs), 16.8M telemetry rows; a question in words / SQL over all of it in
  ~40 ms on an RTX 3090; tap an answer row → its video + telemetry open on one shared cursor. (goal 47)
- 1M-row chart in 0.6 ms; 1M-row grid scroll 0.8 ms/frame p95; 100M-row file first rows on screen in 0.2 s, fully in
  memory from Parquet in 1.8 s; filter over 100M rows 30 ms input-to-pixels (Rust+Polars 37 ms, JS+DuckDB 105 ms).
- Explicit links: drag a column onto a card, confirm "Link these?" by key, time or place. JOIN LINKED uses only
  confirmed links. Documents (PDF papers/manuals, bills of lading via local OCR) join by key, passage highlighted.
- ROS 2 bags in Mojo (goal 68): MCAP (zstd, lz4, stored) and rosbag2 sqlite3; CDR (XCDR1 only) and JSON channels;
  31,727 messages / 919,328 fields equal to the official mcap_ros2 and rosbags decoders. A folder of bags becomes a
  fleet: runs (one row per bag), moments (every topic joined at 10 Hz), stops (each half-second a robot stood still).
  H.264 and JPEG camera topics become playable videos without re-encoding. 6 bags, 1.42 GB read in ~2 s.
  NOT read: protobuf channels (e.g. foxglove.SceneUpdate), XCDR2, wstring. TF, point clouds and camera calibration
  are not joined into moments.
- Learn from my labels: label ~20 rows, it learns a readable rule ("waiting when speed < 0.2 and person_m ≥ 1.5"),
  right on 19/20 held-out rows, relearns in ~55 ms.
- Add a model: paste a Hugging Face id or drop a file (XGBoost, LightGBM, ONNX, skops, MAX, torch); asks consent
  before running a model's own code; "Run it on all" fills a column/table (YOLOS 1,620 boxes in 6.7 s).
- Video becomes rows: ~400 frames/s on GPU (detections table), reels cut from rows. Models in-app use classic vision;
  OWLv2/SAM 2.1 run in framework tests only, NVIDIA only. Footage in demos is generated (truth known), not real-world.
- Every button is an MCP tool: an agent calls exactly what a person can tap (disabled = no tool). scripts/agent.sh.
- Export pack: a PDF per failure (the frame, the telemetry there, the paper's page) + a short clip.
- The sentence chart: "Sum of revenue by product, top 5, as bars": each word is a setting you tap to change.
- omxcore robot C API (ABI v2): LeRobot v3 built in; NVDEC zero-copy frames to native embedders; search by example
  R-precision 0.744 over 1,851 episodes; phrase search P@10 0.36 (below its own 0.6 bar, marked FAIL). AV1 only in the
  engine's own decoder (H.264/HEVC planned); one GPU only; no VideoToolbox.

## The server product (omxplorer Server, brief approved 2026-12-18, tickets S-000…S-005 all done)
- One command on the data machine: `scripts/omxplorer-server --data /path` (Dockerfile.server exists; image build
  unverified). Team access key (no accounts, no SSO), rate-limited login, HttpOnly cookies, CSRF checks.
- The team opens omxplorer in a browser there, works on the big data in place, on that machine's GPU.
- Save everything: one `.omx` file (format 3) holds tables, videos, documents, links, questions, charts, the board,
  with edits; data named by its place inside the data folder so it reopens on another machine with that folder.
- Share links `/s/{token}`: unguessable, revocable, expiring; open as the same live board (not a picture), in an
  isolated worker process; a visitor can explore, filter, ask, and save a copy; the original never changes.
- Publish from the desktop: ONLY via a CLI, `scripts/omx-publish file.omx` (pre-flight lists data the server lacks).
  There is NO Publish button in the desktop app, NO "open from server" in the desktop app, NO desktop "Connect"
  (asking questions of server data from the desktop: deferred to its own brief), NO scheduled/headless runs, NO
  co-editing, NO accounts/permissions/audit.
- Known limits: one crash ends everyone's session; ~12 people playing video at once is the smooth limit.

## What it does NOT have (vs Foxglove / Rerun)
- No 3D scene: no URDF, TF tree, point clouds, markers, camera frustums (the framework has a 20M-point GPU point-cloud
  canvas in another example, but omxplorer doesn't use it).
- No live data: no ROS 2 live topic subscription, no WebSocket/foxglove_bridge, no streaming logging SDK like
  `rr.log`. Everything is recorded files.
- No Python logging SDK; no notebook integration.
- No layouts/panels marketplace; no plot-juggler-style ad-hoc message-path plots (it's a sheet + charts).
- No Windows; Mac release is CPU-only.
- 15 GitHub stars, 7 omxplorer downloads, a one-person company.

## Rivals in one paragraph each (from a 12-month-old research note; check anything you rely on)
- Foxglove: the fleet/field-ops standard around MCAP; panels (3D, plot, image, raw messages, maps), live via
  foxglove_bridge, cloud data platform (upload agents, search by time/topic/events, 2026: semantic search with
  Cosmos-Embed1 on LanceDB), Agent sidebar + MCP server, automations. Free tier limited; teams pay per seat.
- Rerun: open-source (MIT/Apache) logging SDK (`rr.log` from Python/Rust/C++), a fast native/wasm viewer (egui/wgpu)
  with 3D, time-series, images, video; Arrow chunk store; MCAP and LeRobot import; blueprints; a commercial data
  platform (Rerun DB / catalog) for datasets; dataframe queries over recordings.
