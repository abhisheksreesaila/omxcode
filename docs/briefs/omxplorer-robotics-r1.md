# omxplorer for robotics, round 1: no silent loss, exit ramps, a server that does the night's work

Status: approved
<!-- Approved 2026-12-28 by owner: "this should be part of the Jan 1st release for sure, there's no doubt and it has to make
a robotics engineer download." Built overnight 12-28 on side branch `omxplorer-robotics-r1`; goes to main for the 01-01 release. -->

## Why
- **In one sentence:** a robotics lead would try omxplorer on Monday's bags if it never drops data silently, hands
  the moment back to Foxglove/Rerun/Python, and if the team's box has already read the weekend's bags.
- **Where it came from:** two rounds with Neon playing a senior robotics lead (Foxglove daily, Rerun for datasets,
  LeRobot training): /mnt/data/robotics-persona-1228/round1-neon.md, round2-neon.md. Its verdict on today's build:
  "No, I wouldn't install it this week": split bags read only their first file (mojoui/bag.mojo Bag.open), unread
  topics are dropped quietly, and found moments are trapped in .omx files and PDFs.
- **The pitch stays:** "question across the whole fleet → the moment". We don't compete on 3D, TF, URDF, live
  streaming or a logging SDK: Foxglove and Rerun own those, and we hand off to them.

## Who
A robotics engineer with a folder of ROS 2 bags (split with `--max-bag-size`) on a workstation or a shared GPU box,
the Monday after weekend runs.

## What it does (tickets in docs/plan.md, "Robotics round 1")
1. **R1 No silent loss.** A split rosbag2 folder is one bag (every split, in metadata.yaml's order). Every topic not
   read is listed with its reason (in the runs table and on screen). Fleet tables keep exact times (`t_ns` int64)
   and the split file each moment came from.
2. **R2 Exit ramps.** From a fleet row: copy a Foxglove / Rerun command for the exact split file with the time in
   ns; export the visible rows as Parquet (or CSV if no Parquet writer) plus a `windows.json` a dataloader reads.
3. **R3 Open from the terminal.** `omxplorer /data/bags` opens the folder as a fleet.
4. **S2 The server reads new bags overnight.** `omxplorer-server --data D --watch bags` ingests each new or changed
   bag folder headless, never writing into `--data`, and shows a Fleets section with an ingest report.
5. **S1 (stretch) Publish from the desktop.** A "Publish to server…" item instead of the CLI.

## Not in this round
Raw LeRobot folders in the app, native-rate drill-down, XCDR2/protobuf decoding, server crash isolation per session,
reverse-proxy identity, 3D and live (never).

## How we'll know it worked
- A split bag made from a real CC BY 4.0 MCAP reads the same messages as the unsplit file, checked against the
  official decoders (mcap_ros2 / rosbags).
- On the running app (headless GTK + web): open a bag folder from the command line, see "N topics not read: why",
  copy a Foxglove line that names the right split and ns, export rows that polars reads with the provenance columns.
- On a server started with `--watch`: drop a bag folder in, see it ingested once (not again when unchanged), the
  report lists splits, skipped topics and time taken, `--data` untouched (mounted read-only in the test).

## Risks
- Fleet schema changes (new columns) could break goal 68's checks and stories: rerun them.
- A watcher racing an rsync: wait for stable sizes, ignore *.part / *.tmp.
- The server's single process still ends everyone's session on a crash: named, not fixed here.
