# omxplorer vs Foxglove and Rerun: where we stand, where we win, what we fill (2026-12-28)

The one page to read. Sources: the December research note (robotics-workbench-and-physical-ai-2026-12.md, written
for the Modular application, breathless in places: check before quoting), two rounds with Neon playing a senior
robotics lead (robotics-persona-2026-12-28/), and the code on main c344b0fd.

## The verdict from the robotics lead
"No, I wouldn't install it this week." Not because of 3D or live: it called those "not deal-breakers: Foxglove and
Rerun own 3D and live". Because of three trust problems:
1. **Silent data loss.** A split rosbag2 folder (every shop records with `--max-bag-size`) read only its first file.
   Unread topics (XCDR2, protobuf) vanished without a word. "If a triage tool omits data quietly, I uninstall it."
2. **No exit ramp.** Found moments end in .omx files and PDFs; it needs "this moment → Foxglove" and "these rows →
   my dataloader".
3. **Not one command.** `omxplorer /data/bags` should just open the fleet.

With those fixed: "R1+R2+R3 gets me to install and run it on last weekend's bags tomorrow."

## Where we win (keep and say it)
| | Foxglove | Rerun | omxplorer |
|---|---|---|---|
| Free local SQL over the whole fleet, with video | cloud, metered (free: 10 GB, 1 h query/month; on-prem = Enterprise) | Rerun DB / catalog is commercial; OSS viewer is one recording | in process, GPU, MIT: 16.8M rows in ~40 ms |
| Label 20 rows → a readable rule | manual events | external scripts | 55 ms, right on 19/20 held out |
| A model as a column (drop a file / paste an id) | cloud automations | external Python | in app, consent first |
| Every button is an agent tool | Agent sidebar + MCP over the cloud | SDK scripting | by construction |
| Documents in the same join | no | no | PDFs by key, passage marked |

## Where we don't compete (on purpose)
3D scene, URDF, TF trees, point clouds, markers; live ROS topics / foxglove_bridge; a logging SDK like `rr.log`;
a panel marketplace. We hand off to them instead (R2).

## Gaps, ranked by the robotics lead
| Gap | Matters | Round |
|---|---|---|
| Split bags, named skipped topics, exact ns times | blocker | R1 (done 12-28) |
| Copy a Foxglove/Rerun line for the exact split and ns; export rows + windows.json | blocker | R2 (done 12-28) |
| `omxplorer /data/bags` | strong want | R3 (done 12-28) |
| Raw LeRobot folder in the app (today needs scripts/robot_data.py) | blocker for dataset work | next |
| Native-rate drill-down for one bag (fleet is 10 Hz) | strong want | next |
| XCDR2 and protobuf decoding | strong want | next |
| H.264/HEVC in the engine's own decoder (playback already works through ffmpeg) | for embedding only | next |
| Phrase search quality (P@10 0.36, below its own bar) | nice, until it's good | later |

## Desktop and server: are they in sync?
Before 12-28: not really. The server ran the same app in a browser on the data machine, Save wrote one `.omx`, share
links opened the live board, and `scripts/omx-publish` pushed a desktop `.omx` to the server, CLI only.

Built 12-28 (branch omxplorer-robotics-r1, merge 6bf90da9; 7 security-audit rounds, PASS on round 7):
- **S2, the server reads new bags on its own.** A watcher looks at the data folder every 5 s; each new bag is read by a
  jailed process of its own (memory, time and file limits, Landlock, a syscall filter), into the server's state folder,
  never the data folder; Monday's fleet is already joined. Every table a server session opens is a private copy,
  measured first by a capped, jailed checker, so one hostile or huge file can't end everyone's session.
- **S1, Publish from the desktop.** File > Publish to server… checks what the server is missing, then publishes; the
  key lives in the keyring.
- On the public copy and a team's server: no Open robot bags, no robot search Export, no visitor pools.

Still missing: the desktop opening anything from the server, "Connect" (desktop asking the server's data), the overnight
model sweep and "weekend anomalies", per-session crash isolation, identity from the team's proxy.

What would make a lead ask IT for a box (the lead's words): work a laptop can't do unattended. Nightly ingest of
new bags so Monday opens in a second (S2 now); overnight model sweeps over new bags on spare GPUs; last week's learned
rule run on incoming bags, posting "weekend anomalies". And: one crash must not end ten people's sessions, and
identity from the team's proxy, not one shared key.

## The spark (the 60-second demo the lead would stop for)
DROID, all 63,344 episodes as a raw LeRobot folder: `omxplorer /data/droid` → "success episodes where the gripper
never closed or the arm stood idle > 40 %, by lab" in 40 ms → tap 5 rows, the stall on video → label 12 → Learn
flags ~1,200 dirty demos → export `droid_clean.json` into training. Needs raw LeRobot open (next round).
