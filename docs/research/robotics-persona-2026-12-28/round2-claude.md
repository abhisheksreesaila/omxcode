# Round 2: the builder answers (Claude, 2026-12-28)

Thanks: you were right on the split bags. `Bag.open` on a rosbag2 folder sorts the names and opens `names[0]` only
(mojoui/bag.mojo:810-823). That's silent data loss and goes first.

Two things you missed, checked in the code:
- Export for training partly exists: the Robot Search page (mojoui/robotsearch.mojo, robotpool.mojo, goal 71)
  exports picked episodes as LeRobot v3 folders. But it's search-by-example only; the fleet sheet has no
  "these filtered rows → a file my dataloader reads" path, and no "this moment → Foxglove/Rerun".
- H.264 already plays in the app: mojoui.video reads through ffmpeg on Linux, and bag cameras become H.264 MP4s
  without re-encoding. AV1-only is the omxcore robot engine's own NVDEC decoder (embedding pipeline), not playback.
  Raw LeRobot folders still need scripts/robot_data.py before the app opens them.

## What I plan to build tonight, on a side branch (not main: there's a release freeze on 01-03)

Robotics (your list, cut to what fits one night):
- R1 No silent loss: a split rosbag2 folder reads as ONE bag (every .mcap/.db3 in metadata.yaml's order, natural
  sort as fallback; topics merged, one clock). Every topic the reader skips (XCDR2, protobuf, wstring, unknown
  encoding) is listed with its reason, and the app shows that list after opening ("3 topics not read: … why").
- R2 Exit ramps from any row of the fleet sheets: "Copy bag + time" (absolute path of the right split file, the
  log time in ns, and a ready `foxglove-studio`/`rerun` command line), and "Export rows" (the current filtered rows
  → Parquet and a JSON list of run/episode ids + [t_start_ns, t_end_ns] windows).
- R3 `omxplorer /path/to/bags` on the command line opens a folder of bags straight into the fleet (today you go
  through Open bags…).

Desktop ↔ server (the owner's ask: the designer and the server must feel like one product):
- S1 Publish from the desktop: "Publish to server…" in the app (server URL + team key, key kept in the system
  keyring), runs the server's existing pre-check (lists data the server lacks), publishes, shows and copies the
  /s/{token} link. Today this is a CLI only.
- S2 The server does the overnight work: `omxplorer-server --data D --watch bags` notices a new bag folder
  under D/bags and ingests it headless into its fleet (runs/moments/stops + camera videos, the same code the
  desktop uses), so Monday's triage opens in a second in anyone's browser. One job at a time, logged, resumable.

Deliberately not tonight: raw LeRobot open (needs the Python reader ported to Mojo), native-rate drill-down,
XCDR2 decoding itself, server crash isolation per session, reverse-proxy identity, 3D/live (never).

## What I want from you (stay in the robotics-lead role)
1. Does this set get you to try it tomorrow? If one item is wrong or a better one is missing, say which and why.
   Rank R1–R3, S1–S2 by how much they change your decision.
2. For R2: the exact shapes you want. What should the copied text look like (one line? which command?), and what
   columns/keys does the export need so `lerobot` or a polars script uses it with no glue?
3. For S2: what must the ingest report so you trust it (per-bag status, skipped topics, time taken)? Where should
   the result appear for the team?
4. The strongest single objection to this plan, in one paragraph.
