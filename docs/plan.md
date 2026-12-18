# Plan: Guided Story Tour ("Why did the robot drop it?")

Brief: `docs/briefs/guided-story-tour.md` (`Status: approved`)
Glossary: `GLOSSARY.md`

## Components first (`docs/components.md` lookup)

| Component / Capability | Where | Linux (GTK) | Web | Mac | Status & Action |
|---|---|---|---|---|---|
| `Board` + `SET_TONES` (`DIM=1`, `LIFT=2`) | `mojoui/view.mojo`, `mojoui/boardlook.mojo` | ✅ | ✅ | 🔨 | Exists: dims un-spotlighted cards and rings/lifts the active card(s) |
| `Overlay` (floating island over Board) | `mojoui/view.mojo` | ✅ | ✅ | 🔨 | Exists: hosts the floating `Coachmark` without stealing sidebar width |
| `Starter` + `share_starter` | `mojoui/starter.mojo` | ✅ | ✅ | 🔨 | Extend (`🔨`): optional `steps` array in `story.json` (spotlight targets, seek time, question to run, copy); `share_starter()` shares columns for fast SQL |
| `Links` (`LINK_TIME` ↔ `REACT_SELECT` / `REACT_SEEK`) + `TableCard.select_at_time` | `mojoui/links.mojo`, `mojoui/tablecard.mojo` | ❌ → ✅ | ❌ → ✅ | 🔨 | **Extend `Links` + `TableCard`**: `LINK_TIME` maps playhead `t` (using `scale` & `offset`) to `TableCard.select_at_time(col, target_t)` (0-based row `191` = displayed row `192` at `12.73 s`, non-reentrant so it never loops `follow_row`), while clicking a table row fires `REACT_SEEK` on the linked video |
| `StarterPanel` (`Coachmark`, `StoryRail`, `ConclusionCard`, step chain) | `mojoui/starterpanel.mojo` | ❌ → ✅ | ❌ → ✅ | 🔨 | **New component retiring `docs/components.md` debt line 620**: extracts the starter story state machine out of `omxplorer` and adds progressive 4-step tour + `Coachmark` + `ConclusionCard` |
| `MediaCards` + `Player` (`seek`, `pause`, lane) | `mojoui/mediacard.mojo`, `mojoui/player.mojo` | ✅ | ✅ | 🔨 | Exists: plays/seeks `F00118.mp4` to `12.73 s` and paints the 1-line gripper trace on the scrubber |

## Tickets

### F-001 · Design options artboard (Coachmark, Step 3 side-by-side, Step 4 Conclusion)
- **Status:** `done`
- **Goal:** Compare 3 distinct `omxqua` layout options (`Option A` Bottom Bar, `Option B` Top 4-Step Rail + Callout, `Option C` Combined Top Rail + Bottom Bar) across Steps 1–4 on Desktop (`1440×900` / `1280×800`) and Phone (`390×844`), and record the owner's pick in `docs/design/guided-story-tour.md` and `~/.claude/design-taste.md`.
- **Checks:**
  - [x] Interactive artboard saved at `design/guided-story-tour.html` and rendered inline
  - [x] Owner selects `Option B` (Top 4-Step Story Rail + Anchored Callout)

### F-002 · Framework components (`mojoui/links.mojo` time-row sync + `mojoui/starterpanel.mojo` retiring debt)
- **Status:** `done`
- **Goal:** Build and unit-test the reusable `mojoui/` components first:
  1. Bidirectional `LINK_TIME` table sync in `mojoui/links.mojo` (respecting `scale` and `offset`) + `TableCard.select_at_time(col, t)` in `mojoui/tablecard.mojo` (selects & reveals nearest row without re-entering `follow_row`; human row click emits `REACT_SEEK`).
  2. Extract starter story state + step tour into `mojoui/starterpanel.mojo` (`Coachmark`, optional `StoryRail`, `ConclusionCard`, collapsed `Show SQL`), retiring `Starter story` from `docs/components.md`'s debt table.
  3. Extend `mojoui/starter.mojo` to parse `steps` from `story.json` while keeping existing starters backward-compatible.
  4. Regenerate `docs/components.md` via `pixi run python scripts/components.py`.
- **Checks:**
  - [x] `tests/test_starterpanel.mojo` & `tests/test_links.mojo` (0-based row `191` / displayed row `192` selected at `12.73 s` with non-zero `offset` case too; row click seeks video; step transitions `1↔4`, `Skip`, `Restart`; live computed conclusion math on both 5k and 63k counts)
  - [x] `scripts/components.py` clean (`StarterPanel` registered in `COMPOSITES`; `APP_LOCAL` `Starter story` retired in F-003 when `omxplorer` switches over)
  - [x] Sonnet ticket review PASS

### F-003 · Compose 4-step Guided Story in `omxplorer` + instant HTML load header
- **Status:** `done`
- **Goal:** Wire `mojoui.starterpanel` and `LINK_TIME` row sync in `examples/omxplorer/app.mojo` and `mojoui/hosts/web.py`:
  - 0-click entry into Step 1 when `OMX_STARTER` defines `steps` (remove double-gate `MOJOUI_NOTICE`; render instant HTML story header during initial load; warm engine query path in `App.init_shared()` with zero phantom sessions).
  - Step 1: `fleet` (`F00118` selected, inspector closed).
  - Step 2: run `story.json`'s Episode Slice query (`SELECT t, gripper, gripper_event, pos_z, speed FROM telemetry WHERE episode = 'F00118' ORDER BY t`) via `run_question` → places `F00118` video (left) + 244-row `episode_telemetry` `TableCard` (right), links `episode_telemetry.t ~ episode.t +0`, compacts `fleet` at top, omits PDF and `track0`, applies `Board` `SET_TONES`.
  - Step 3: play/seek to `12.73 s` and pause; `poll_media` / `PLAYER_SCRUB` drives `select_at_time` to highlight displayed row `192` (`0`-based `191`: `gripper = 0.965`, `pos_z = 0.629 m`), and clicking any row in `episode_telemetry` seeks the video.
  - Step 4: run live grip-loss + speed-limit queries (`missed_grasp > 0 OR regrasps > 0 OR slipped > 0`) and pin `ConclusionCard` with computed counts (`712 / 1,240 = 57%` on 5k sample; `6,729 / 13,746 = 49%` on 63,344 runs; `0` over `2.175 rad/s`) + `Explore freely`, `Download GPU app`, `Restart tour`.
- **Checks:**
  - [x] Headless GTK + Web Playwright check across `1440×900`, `1280×800`, and `390×844` proves all 4 steps fit cleanly, Step 2 slice lands `< 200 ms` (`1.6 ms` SQL, `~175 ms` round-trip), Step 3 highlights displayed row `192` (`0`-based `191`, `0:12 / 0:16`), clicking a telemetry row seeks the video live (`0:13 / 0:16`), Step 4 computes `712 / 1,240 (57%)` & `0 violations` matching `grip_failures` (`712 rows`), zero page errors
  - [x] Unrelated apps (`todo`, `gallery`) pass headless GTK + `scripts/msgs.py` + `scripts/ptr_lifetime.py` + `scripts/components.py --check`
  - [x] Sonnet ticket review PASS

### F-004 · Starter repackage & local Docker proof
- **Status:** `done`
- **Goal:** Update `scripts/starter.py` (`story.json` 4-step tour + Episode Slice & grip-loss SQL, no PDF required for tour), rebuild `build/starter/robot-small`, build `Dockerfile.web` locally, and run the Playwright check against the local container under 8 GB / 8 vCPU limits.
- **Checks:**
  - [x] Local Docker container builds and passes all 4 guided tour steps + session-cap checks with zero page errors
  - [x] Sonnet ticket review PASS

### F-005 · Deploy to `app.omxlabs.tech` & live verification (needs owner `go` before deploy)
- **Status:** `done`
- **Goal:** Publish `starter-robot-small-2` release tar, deploy `omxplorer-web` on Railway without `MOJOUI_NOTICE`, and run live Playwright verification + screenshots on `https://app.omxlabs.tech`.
- **Checks:**
  - [x] `https://app.omxlabs.tech/health` `200 OK`
  - [x] Live Playwright tour completes Steps 1–4 in `< 45 s` with strict single clicks (`3` clicks to Conclusion Card, `0` retries) and verified screenshots in `build/g62/live-f005-shots/` (`14.48 s` at `1440×900`, `26.06 s` at `1280×800`, `27.07 s` at `390×844`, `1.78 s` `--skip-tour`; `0` script errors)
  - [x] Sonnet ticket review PASS

### F-006 · Type-to-filter on a table (after the fund videos)
- **Status:** `todo` (owner 2026-12-14: wanted, not for the demo; the demo sorts by episode and picks F00118)
- **Goal:** Type in a filter and the grid shows only the matching rows (e.g. `F001…` narrows to the F00100s), with Sort still working and the status bar saying "N of 63,344 rows"; Clear brings every row back. The grid already shows a subset through `DataGrid.order`. Agents get it as tools (`filter-column`, `filter-value`).
- **Checks:**
  - [ ] Typing `F00118` in the fleet table leaves one row; clicking it plays its video and follows its telemetry
  - [ ] `clip is not blank` leaves the 3,546 runs with a video
  - [ ] Same on GTK and web; reviewer PASS

### F-007 · The web tour tells the pitch deck's story
- **Status:** `done` (live 2026-12-17)
- **Why:** The owner submitted the deck to the No Excuses Fund; its "Try the four-step demo" link opens app.omxlabs.tech, which still told the older grip-loss story. A judge who clicks should meet the same story as in the PDF.
- **Scope:** The four steps (the failed run; the release at 13.53 s and 62 cm; every run: release height and TRI's recorded failures; agent-native, with a link to Claude's replay), the web copy's data (`scripts/starter.py --lean`), and the home page's hero and section 01 (the omxlabs site's own repo). The PDF stays as submitted.
- **Checks:**
  - [x] The web copy's answers are the deck's: 6,237 of 45,622 and 350 of 2,722; TRI 1,707 of 9,690, then 0 of 7,631 (the old 5,000-run sample said the opposite: 17.5 % and 20.4 %)
  - [x] `docs/goals/62/story.py` passes at 1440×900, 1280×800, 1920×1080 and (tour only) 390×844
  - [x] A window other than 1440 px never shows a screen built for 1440 (`tests/test_web_viewport.py`)
  - [x] Neon ticket review PASS (round 3; rounds 1 and 2 found the restart, resize and failed-clip bugs)
  - [x] Deployed (Railway f1f823da) and played live on 2026-12-17: every beat at 1440×900 and 1280×800, the tour at 390×844

### F-008 · A spotlight walkthrough: the demo explains itself
- **Status:** `done` (2026-12-17: deployment 64b4aad1, then 42b161c4 with 30 visitors at once)
- **Why:** The owner opened app.omxlabs.tech as a stranger would and couldn't follow it: it opens on panels with no word on what the data is, how it's connected or where to look. People who ask for "a live demo, no deck" get only this link, so it has to carry the story alone.
- **Scope:** `Spotlight` in `mojoui.overlays` (the screen goes dark but for the named views; a card of words beside them; connectors between lit views), drawn on the web, an anchored card over dimmed cards on GTK. omxplorer: a welcome, the three imports and how they connect, then the deck's four chapters one lit thing at a time; "Explore on my own" gets a short look around; a Walkthrough button always brings it back. The words live in story.json (`scripts/starter.py`).
- **Checks:**
  - [x] `tests/test_overlays.mojo`, `tests/test_starterpanel.mojo`, `tests/test_web_spotlight.py` (what's lit can be used, what's dark can't; keyboard; the card never covers a lit view when there's room); Escape in story.py
  - [x] `docs/goals/62/story.py` passes at 1440×900, 1280×800, 1920×1080 and 390×844 (tour only); `docs/goals/62/story_gtk.py` walks it in the Linux app
  - [x] Neon review PASS (round 3, 75c1c2e4; rounds 1–2 found 7 issues, all fixed with tests)
  - [x] Deployed and played live (owner's go): story.py passes on app.omxlabs.tech at 1440×900 and 390×844
