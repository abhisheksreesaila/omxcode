# Feature Brief: Guided Story Tour ("Why did the robot drop it?")

Status: approved

## Why (the mission)
- **Why this exists:** Turn `app.omxlabs.tech` (and native `omxplorer`) from an unexplained multi-card dump into a self-guided 45-second walkthrough proving that joining video + spreadsheet rows turns hours of robot footage into an instant root-cause answer.
- **Why now:** Ahead of the Dec 15 `.TECH` No Excuses Fund deadline and launch videos, visitors on MacBooks land cold on `app.omxlabs.tech` — where two intro gates, an off-screen video, `joint_vel_1..7` columns hiding `gripper`, and a 26-page PDF currently obscure the story.
- **If it vanished:** First-time visitors and judges bounce at a 5,000-row grid without seeing video↔spreadsheet sync or understanding why `F00118` failed.

## Who it's for
- **First user:** A judge, robotics engineer, or technical investor opening `app.omxlabs.tech` on a laptop with 60 seconds of attention.
- **Trigger:** Clicking **Try in browser** from `omxlabs.tech` or a launch post.
- **Today's gap:** Even the author has to hunt around the canvas to reconstruct the narrative because everything loads at once with raw SQL instead of a step-by-step guide.

## What it does
- **Core job:** Walk a visitor in 4 steps from a failed robot run to the exact spreadsheet row where the drop begins and its computed fleet-wide prevalence.
- **What v1 does (4 steps):**
  1. **Step 1 — Fleet sheet (0-click entry):** Opens straight into `fleet` with row `F00118` (*"Place the peach shirt… → failure"*) selected, a `CPU sample` pill (when `MOJOUI_PUBLIC=1`), and `Skip tour`.
  2. **Step 2 — Join video + telemetry sheet side-by-side:** Compacts `fleet` at top and places `F00118` video (left) beside `F00118`'s 244-row Episode Slice table (right, columns `[t, gripper, gripper_event, pos_z, speed, …]`, *"244 of N rows linked"*).
  3. **Step 3 — Freeze at `12.73 s` & highlight the row:** Plays to the drop and pauses at `t = 12.73 s`, auto-scrolling & highlighting **row 192** (`gripper` opening from `0.974` at `12.67 s` → `0.965` → `0.912` → `0.070 open` while `pos_z = 0.629 m` stays above the box rim), with reusable two-way playhead↔row sync live (*"Try clicking any row to jump the video"*).
  4. **Step 4 — Fleet check & Conclusion Card:** Runs the fleet grip-loss query + speed-limit check live (computed from the loaded dataset, never hardcoded — `712 / 1,240 = 57%` on the 5,000-run sample (`6,729 / 13,746 = 49%` on 63,344 runs), `0` runs over the `2.175 rad/s` Franka speed limit) and pins a **Conclusion Card** with `Explore freely`, `Download native GPU app (63,344 runs)`, and `Restart tour`.
- **Out of scope:** 26-page PDF card, 16-channel `track0` waveform card during the tour, forced scavenger-hunt clicks to unlock `Next`, unmeasured force/torque claims, and raw SQL walls (collapsed behind `Show SQL`).

## How it should look and feel
- **Three words:** Focused, self-evident, tactile.
- **Style:** `omxqua` dark ledger, inspector closed for full width, glowing accent ring on the active card + floating **Coachmark** (`1–4` dots, `← Back` / `Next →` / `Skip tour`).
- **Hero screen (Step 3):** `F00118` video paused as the shirt slips over the box rim on the left; row `192` (`t = 12.73 s`, `gripper = 0.965`, `pos_z = 0.629 m`) highlighted in the spreadsheet on the right, both above the fold at `1440×900` and `1280×800`.

## How we'll know it worked
- **Behaviour / numbers:** Instant HTML story header during load + `init_shared()` boot warm-up (zero phantom visitor sessions); 3 clicks on `Next →` reach the computed Conclusion Card in `< 45 s` with `< 200 ms` Episode Slice (pre-indexed in `init_shared()`) and zero page errors.
- **Done for v1:** Reusable playhead↔table-row highlight component + Mojo guided story state, proven locally in Docker and live on `https://app.omxlabs.tech` via Playwright check.

## Constraints and risks
- **Limits:** Railway CPU container (`8 GB` RAM, `MAX_SESSIONS=6`, `PER_IP=2`, `UNTOUCHED_S=25s` untouched); keep all public-mode session caps intact.
- **Riskiest assumption & test:** Side-by-side video + 5-column sheet + floating Coachmark fitting cleanly on `1280×800` without hiding the highlighted row — verify in Playwright at `1440×900` and `1280×800` before deploy.

## Decisions and trade-offs
- **0-click entry into Step 1 + `init_shared()` boot warm-up:** Fast first paint without breaking `web.py`'s per-IP session limits; hides blank Start screen unless `Skip tour` / `File > New` is clicked.
- **4-step progressive Mojo tour + floating Coachmark:** Works identically on web (`5,000` runs) and desktop (`63,344` runs) because all counts compute live; requires a ~6 min Railway Docker redeploy.
- **Reusable playhead↔row table sync + `[t, gripper, gripper_event, pos_z, speed]` column order:** Delivers literal "video + spreadsheet line highlighted" clarity; adds a small reusable `mojoui` table-cursor seam instead of reusing `track0` waveforms.
- **Drop PDF & hide `track0` during tour:** Keeps every step above the fold; leaves document OCR and multi-lane waveforms out of the default story.

## Open questions
- None.
