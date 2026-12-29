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

---

# Plan: omxplorer Server & Fast Web Canvas Transport

Brief: `docs/briefs/omxplorer-server.md` (`Status: approved`, 2026-12-18)
Second opinion: Claude Opus 5.5 (`2026-12-18`, incorporated below — two-process team/share isolation, immutable share snapshots, `App.open_document` + `allowed_paths` hooks, extending `pairing.py`, `shape`/`cid` WS framing + plain-HTTP WebP fallback)
Risk: `high` (serves real customer data over a live query engine; team access key + anonymous share links)
Ship: `direct` (commit after each passing reviewed slice; never push without owner go)

## Components first (`docs/components.md` lookup)

| Component / Capability | Where | Linux (GTK) | Web | Mac | Status & Action |
|---|---|---|---|---|---|
| `App.open_document` + `App.set_allowed_paths` host hooks | `mojoui/app.mojo`, `mojoui/hosts/web.mojo`, `hosts/web_main.mojo` | ✅ | ❌ → ✅ | ✅ | **S-000**: per-session document open & per-share allowed-path allowlist before first `view()`; boot preserves `location.pathname` |
| `omxfile` (`.omx` investigation format 3) | `mojoui/omxfile.mojo` | ✅ | ✅ | 🔨 | **S-001**: full investigation save/restore (tables, inline query answers, big-table ref save, media + playhead, docs, tracks, links, QueryBook, card-sourced charts/pivots/tiles, relative `OMX_DATA_DIR` refs, path-traversal guard, graceful missing refs) |
| Server Mode & Team Auth (extending `pairing.py`) | `mojoui/hosts/pairing.py`, `mojoui/hosts/web.py`, `scripts/omxplorer-server`, `Dockerfile.server` | — | ❌ → ✅ | — | **S-003**: `OMX_SERVER=1` multi-user team mode, login form + fixed-window rate limit + opaque `HttpOnly`/`SameSite=Lax` cookie tied to `sid`, no loopback exemption, `OMX_DATA_DIR` browser panel + API, GPU enabled when available |
| Two-Process Share & Publish Registry | `mojoui/hosts/shares.py`, `mojoui/hosts/web.py`, `scripts/omx-publish` | — | ❌ → ✅ | — | **S-004**: SQLite SHA-256 hashed tokens + immutable `shares/<id>.omx` snapshots + per-share `allowed_paths` manifests; isolated `MOJOUI_PUBLIC=1` share worker proxied on `/s/{token}` & `sh_*` sessions (dual secrets, streaming body, env allowlist); pre-publish missing-file check + out-of-process `prlimit`-capped `pyarrow.parquet` footer validation |
| Fast Compressed Web Canvas Transport | `mojoui/hosts/canvas_stream.py`, `mojoui/hosts/web.py` | — | ❌ → ✅ | — | **S-002**: binary WS `/canvas-ws/{sid}` with 20-byte `(shape, cid_hash, node, seq)` framing, pre-encode frame drop, zero-latency H.264 AVCC + `avcC` (`h264_nvenc` unverified / `libx264` verified) → `WebCodecs` `VideoDecoder` on secure contexts, binary WebP on plain HTTP LAN, lossless PNG stills/transparent, global encoder cap, WS Origin/auth/cap enforcement |

## Tickets

### S-000 · Web host per-session open hook, boot path preservation & multi-user server switch
- **Status:** `done`
- **Goal:** Lay the Mojo/web-host hooks that S-003 and S-004 require:
  1. Add default no-op `App.open_document(mut self, path: String)` and `App.set_allowed_paths(mut self, paths_json: String)` to `mojoui/app.mojo`, wire through `mojoui/hosts/web.mojo` and `hosts/web_main.mojo` (`open_path`, `set_allowed_paths`).
  2. Fix `mojoui/hosts/web.py` boot script (`BOOT_JS`) and busy page so `location.pathname` is preserved (`/s/{token}` never redirects to `/`).
  3. Enable multi-user sessions (`keep = MAX_SESSIONS`, ignoring single-user `audio` eviction), `/push` canvas streaming, `BodyLimit`, `SessionRequests`, and non-loopback `HOST` when `OMX_SERVER=1`.
- **Checks:**
  - [x] `examples/omxplorer` + `examples/hello` build cleanly for `linux` and `web`
  - [x] Unit test proves `mod.open_path` opens a `.omx` before first `view()`, `BOOT_JS` preserves `/s/<token>`, and two concurrent sessions survive in `OMX_SERVER=1` mode (`tests/test_web_s000.py`)
  - [x] `scripts/ptr_lifetime.py`, `tests/test_shared_slots.py` pass
  - [x] Claude Sonnet ticket review PASS (round 2)

### S-001 · Save Everything (`.omx` format 3 in `mojoui/omxfile.mojo` + `examples/omxplorer/app.mojo`)
- **Status:** `done`
- **Goal:** Upgrade `.omx` from format 2 to format 3 (100% backward-compatible with format 2; clear error on future format > 3):
  - Separate `self.data_source` (original data file, keeping `near_file` working!) from `self.doc_path` (saved `.omx`).
  - Save & restore full investigation: `source_ref` (relative to `OMX_DATA_DIR`), big-table ref+edits mode (avoiding duplicating multi-GB tables), secondary `TableCards` (ref, SQL, and capped inline query results ≤ 2,000 rows / 2 MB so visitors see complex SQL results without re-running refused queries), `MediaCards` (ref + playhead `time`), `DocumentSet` (ref + file/page), `TrackCards` (ref + video + metric), `Links`, `QueryBook`, card-sourced charts/pivots/report tiles, view destination + sidecar state.
  - Explicit restore queue in `omxplorer` (cards → links → playhead → ready), path-traversal guard (`relativize_path`, `resolve_data_path`), graceful `missing_refs` list, and per-session `allowed_paths` enforcement in `omxplorer` (`media_path_ok` / table / doc opens).
- **Checks:**
  - [x] `tests/test_omx_investigation.mojo` & `tests/test_omx_files.mojo` prove format 2 compatibility, format 3 full round-trip, relative `data_dir` portability, big-table ref save + allowlist guard, path-traversal refusal, and missing-ref handling
  - [x] `tests/test_s001_roundtrip.py` proves live `omxplorer` open & re-save preserving inline query tables, links, QueryBook, card charts, and `source_ref`
  - [x] Claude Sonnet ticket review PASS (round 4)

### S-003 · Server Mode, Team Access Key & Data Folder (`mojoui/hosts/pairing.py`, `mojoui/hosts/web.py`, `scripts/omxplorer-server`, `Dockerfile.server`)
- **Status:** `done`
- **Goal:** Run omxplorer on a team's data/GPU machine with one command (`scripts/omxplorer-server --data /path/to/data`):
  - Extend `mojoui/hosts/pairing.py` (no duplicate auth module): `0600` auto-generated or `OMX_ACCESS_KEY` (≥ 24 chars), constant-time compare, NO loopback exemption in `OMX_SERVER=1` mode, `/login` + `/logout` form/API, atomic fixed-window per-IP rate limit, server-side opaque session cookies (`HttpOnly`, `SameSite=Lax`, `Secure` when behind proxy/HTTPS), CSRF/Origin enforcement, every team `sid` bound to its login session (logout closes live tabs).
  - `OMX_DATA_DIR` browser API (`/api/data`, `/api/open/{sid}`) + lightweight web-host Data Folder drawer + POSIX `realpath` containment inside Mojo (`mojoui/libc.mojo`, `mojoui/omxfile.mojo`, `examples/omxplorer/app.mojo`), per-session isolated `recent.txt`/`settings.txt`, and engine-boundary read-only SQL guard (`mojoui/sqlname.mojo` enforced in `tablecard.mojo` and `script.mojo`).
  - `Dockerfile.server` + `.dockerignore` (GPU-capable + `OMX_SERVER=1`, read-only `/data` mount ready; Docker image build itself unverified in this session).
- **Checks:**
  - [x] `tests/test_server_mode.py` proves unauth refusal, concurrent rate limit, min-24-char key, cookie flags, CSRF, `sid`-to-login binding & logout eviction, two concurrent team users over plain HTTP LAN IP, `realpath` traversal/symlink refusal, H1–H4 + COPY-TO regressions, opening a data-folder file, real Save to `OMX_INVESTIGATIONS_DIR`, Data Folder drawer, and `scripts/omxplorer-server` launcher
  - [x] Claude Sonnet ticket review PASS (round 2)
  - [x] **Claude Opus Security Audit of S-003 (`Risk: high`) PASS (round 4)**

### S-004 · Two-Process Share & Publish Links (`/s/{token}`, Revoke, Expiry, Save Copy — `Risk: high`)
- **Status:** `done`
- **Goal:** Share any saved investigation with an unguessable live link, and publish from desktop/CLI to the server:
  - **Two-process isolation:** Team server (`MOJOUI_PUBLIC=0`, `OMX_SERVER=1`) spawns and proxies an internal isolated Share worker (`MOJOUI_PUBLIC=1`, `OMX_SHARE_WORKER=1`, `127.0.0.1` only, `sh_*` session IDs) — reusing all reviewed Mojo public-mode limits unchanged and preventing any visitor crash from affecting team sessions.
  - `mojoui/hosts/shares.py`: SQLite registry storing `SHA-256(token)` (256-bit `secrets.token_urlsafe(32)` shown only on creation), copy-before-validate immutable `0444` snapshot `shares/<id>.omx` + `0444` manifest `shares/<id>.meta.json` inside `0700` `shares/`, per-share `allowed_paths` (canonical single-realpath, blocks post-publish symlink swaps), strict `parse_share_route` + dual 256-bit secrets (`proxy_secret` vs `admin_secret`), streaming body proxy, strict worker env allowlist.
  - Authenticated APIs: `POST /api/shares`, `GET /api/shares`, `POST /api/shares/{id}/revoke` (immediately kills link + evicts live `sh_` sessions for that share), `POST /api/publish/check` (lists matched & missing refs BEFORE publish!), `POST /api/publish` (size-capped streaming upload + out-of-process `prlimit`-capped `pyarrow.parquet` footer validation, writes immutable 0444 snapshot & manifest, returns share link).
  - Anonymous `GET /s/{token}`: opens immutable `shares/<id>.omx` in the isolated `MOJOUI_PUBLIC=1` worker with per-share `allowed_paths`, read-only original, visitor explores/asks/downloads Save Copy.
  - `scripts/omx-publish` CLI for publishing desktop `.omx` investigations (pre-flight missing-ref check + confirm/flag + link output).
- **Checks:**
  - [x] `tests/test_shares.py` proves create → anonymous open in incognito Chromium → explore + real SQL SELECT + Save Copy (original untouched) → expiry killing parked `/wait` → revoke killing link & live worker sessions → `omx-publish` pre-check & publish → hostile visitor tests (raw-socket `../`/`%2f` traversal, post-publish symlink swap with positive control, `source_abs`, file-picker injection, team `sid` without cookie, over-limit 413, 16 s slow-POST survival, worker kill/restart)
  - [x] Claude Sonnet ticket review PASS (round 2)
  - [x] **Claude Opus Security Audit of S-004 (`Risk: high`) PASS (round 3)**

### S-002 · Fast Compressed Canvas Transport (`mojoui/hosts/canvas_stream.py` + `mojoui/hosts/web.py`)
- **Status:** `done`
- **Goal:** Framework-first fast compressed canvas streaming for ALL omxcode web apps:
  - Binary WebSocket `/canvas-ws/{sid}` enforcing Origin, auth/session ownership, and per-session connection cap (`<= 2`); share visitors via `ShareProxy` gracefully fall back to HTTP `/push`.
  - 20-byte binary header includes `(msg_type, shape, node, seq, w, h, flags, cid_hash)` so stale shapes/canvases can never paint onto the wrong element.
  - Pre-encode frame drop (never drop encoded H.264 deltas); even dimensions enforced; exact length-prefixed AVCC + `avcC` framing via `ffmpeg` FLV pipe (`-probesize 32 -analyzeduration 0`) with zero extra frame latency.
  - **Codec selection:**
    - Secure context (`VideoDecoder` present): H.264 AVCC (`h264_nvenc` verified on Colab Tesla T4 with `-zerolatency 1 -delay 0 -rc-lookahead 0`; `libx264` ultrafast zerolatency verified locally) for live animating opaque canvases, with global `MAX_ENCODERS=16` cap.
    - Plain HTTP LAN (no `VideoDecoder`): binary WebP over the same WebSocket (zero per-frame HTTP overhead).
    - Still / transparent (`clear`) canvases: lossless PNG for crisp text & charts.
  - Guaranteed encoder process cleanup on disconnect, `/bye`, eviction, or session close (zero orphan `ffmpeg`).
- **Checks:**
  - [x] `tests/test_canvas_stream.py` proves framing, `shape`/`cid` guard, odd dims, resize keyframe reset, global encoder cap, WS Origin/auth/cap checks (SERVER + PUBLIC), mid-stream reconnect, `/bye` cleanup (zero orphan `ffmpeg`), and real byte-rate measurements (UI/chart synthetic: 13.6× smaller; dense `examples/particles`: 1.8× smaller; `omxplorer` video: ~680 B/frame)
  - [x] Headless Chromium Playwright verifies live decoded pixels on BOTH `examples/omxplorer` AND `examples/particles`, over localhost (WebCodecs H.264) and WebP fallback (`?codec=webp`)
  - [x] Claude Sonnet ticket review PASS (round 2)

### S-005 · Framework Proof Prototype & Full Verification
- **Status:** `done`
- **Goal:** Prove the full stack end-to-end without overfitting to omxplorer:
  - Full omxplorer Server workflow (2 team users + 1 anonymous visitor simultaneously, plain HTTP LAN address + localhost, desktop `1440×900` + phone `390×844` viewports).
  - Non-omxplorer animated app (`examples/particles`) over the new WebSocket + H.264 WebCodecs & WebP canvas streamer with real measured numbers.
  - All repo guardrails: `scripts/ptr_lifetime.py`, `tests/test_shared_slots.py`, `tests/test_web_mid_rebuild_click.py`, `tests/test_web_spotlight.py`.
  - Respect `scripts/gpu-free`: GPU 0 held 6321 MiB (exit 75), so all builds/tests ran CPU-only (`CUDA_VISIBLE_DEVICES=""`) and NVENC + Docker build are explicitly marked unverified with exact commands for the owner.
- **Checks:**
  - [x] All 12 unit, Playwright, security, and regression suites pass (`test_omx_files`, `test_omx_investigation`, `test_web_s000`, `test_s001_roundtrip`, `test_server_mode`, `test_shares`, `test_canvas_stream`, `test_s005_e2e`, `test_web_spotlight`, `test_web_mid_rebuild_click`, `ptr_lifetime`, `test_shared_slots`)
  - [x] Decisions logged in `docs/decisions.md` (`D-10778`–`D-10781`) and concise morning summary prepared


# Plan: omxplorer for robotics, round 1

Brief: `docs/briefs/omxplorer-robotics-r1.md` (`Status: draft`, built overnight 2026-12-28 on the owner's go-ahead)
Persona rounds: /mnt/data/robotics-persona-1228/round1-neon.md, round2-neon.md (Neon as a senior robotics lead)

## The fleet schema contract (R1 makes it, R2 and S2 rely on it)
- `runs`: existing columns, plus `bag_dir` (TEXT, absolute), `splits` (INT, files read), `bytes` (INT),
  `start_ns`, `end_ns` (INT, int64 ns, the bag's log clock), `skipped_topics` (INT), `skipped` (TEXT:
  `topic (reason); …`, empty when none).
- `moments`: existing columns, plus `t_ns` (INT, int64 ns, exact log time of the moment) and `bag_file` (TEXT,
  absolute path of the split file holding that time).
- `stops`: existing columns, plus `t_start_ns`, `t_end_ns` (INT) and `bag_file` (TEXT).
- `skipped.csv` (new, beside runs.csv): run, topic, type, encoding, reason, messages.
- `read_fleet(folder, ctl)` + `Fleet.write(out_dir)`: out_dir is the caller's; nothing writes into the bag folder
  unless the caller asks (the desktop's Open bags may keep `<folder>/fleet`; the server never does).
- **A server's fleet differs:** `bag_dir` and `bag_file` are relative to the server's data folder (D-12051), such as
  `bags/walk_1/walk_1_0.mcap`. For R2's copy lines on a server fleet: join the value with `OMX_DATA_DIR` when it doesn't start
  with "/" (`handoff.safe_path` takes only absolute paths, so until then it offers no line there), or show it as it is, since a
  server's path is no use on the visitor's machine. On a share link never join it.

## Tickets

### R1 · Split bags read whole, unread topics named, exact times kept (`mojoui/bag.mojo`, `mojoui/fleet.mojo`)
- **Status:** `done` (2026-12-28; Neon PASS on 6997ebc4, merged be2ee340)
- **Goal:** `Bag.open(folder)` reads every split of a rosbag2 folder in metadata.yaml's `relative_file_paths` order
  (natural sort when there is no metadata.yaml), as one bag: topics merged by name (+ type), counts summed, one
  clock, `scan`/`tables`/`camera_frames` over every split in order. Each topic the reader can't decode carries a
  reason (`xcdr2`, `protobuf`, `wstring`, `unknown encoding: …`). The fleet schema contract above.
- **Checks:** (`tests/split_bags.py` makes the bags; `tests/test_bag_splits.mojo`)
  - [x] the split bag (NavWareSet 15 cut into 4 files + 1 empty, zstd/lz4/stored, channels numbered differently in each)
        reads as the unsplit file, row for row. Against mcap_ros2 and rosbags' CDR decoder over every split:
        "BAGREF: 7 topics, 2466 messages, 3525 rows, 54126 fields compared, 0 differences"
  - [x] no metadata.yaml: `nav15_2` before `nav15_10`, 12 files in time order ("split-order: ok")
  - [x] the split fleet equals the unsplit one ("split-fleet: ok 111 moments, 16 stops, 4293 cells alike"; `bag_file`,
        `bag_dir`, `splits`, `bytes` differ by nature); `t_ns` exact, also through the CSV and the app's reader
  - [x] NavWareSet's protobuf topics are in `skipped.csv` and the runs row; xcdr2, wstring, an unknown encoding and a
        message cut short too ("split-unread: ok 5 topics named", a made-up bag)
  - [x] tests/test_bag.mojo, tests/test_fleet.mojo and goal 68's M3 PASS (6 bags, 31727 messages, 919328 fields, 0
        differences). The old code's runs, moments and stops: every existing column's cells the same, story.json too
  - [x] review fixes: nothing outside the bag's folder is read (paths in metadata.yaml, links out), a listed file that
        is missing fails the bag, every error names its split ("split-refused: ok", 11 bags and a loose link; the code
        before got 9 of the 11 wrong, and read the loose link). A split .db3 bag against rosbags: "BAGREF: 4 topics, 1620 messages, 2577 rows, 43085
        fields compared, 0 differences". The ns columns are INT through read_csv
  - [ ] goal 68's M4 FAILS, and not from R1: test_fleet passes and the app reads the fleet (6 runs, 19 cameras), but the
        check then taps `label-stops` and `table-moments`, which the tabs + Sidecar redesign no longer shows. The Dec 23
        app (before R1) fails on the same four steps. So "Label and learn" on stops can't be reached from the check:
        needs its own ticket

### R2 · Exit ramps from fleet rows: copy a Foxglove/Rerun line, export rows (`examples/omxplorer/app.mojo`, a small framework helper)
- **Status:** `done` (2026-12-28; Neon PASS on a0d47926, merged d30853a2)
- **Goal:** On a selected row of a fleet table (runs/moments/stops): "Copy Foxglove command"
  (`foxglove-studio '/abs/split.mcap'  # t_ns=… (ISO UTC, +12.8s)`), "Copy Rerun command" (`rerun '/abs/split.mcap'  # t_ns=… (+12.8s)`),
  "Copy path + t_ns" (tab-separated). Shell-safe quoting. And "Export rows": the visible (filtered) rows as
  `<table>_<UTC stamp>.parquet` when the engine can write Parquet, else `.csv` (said honestly in the message), plus
  `<table>_<stamp>.windows.json` = `{"schema": "omxplorer.windows.v1", "source", "query", "runs", "windows":
  [{"run", "robot", "bag_file", "t_start_ns", "t_end_ns"}]}`. Every action is an agent (MCP) tool like the rest.
- **Checks:** (`mojoui/handoff.mojo`; the app shows it as Hand off on the table's title bar, a Row menu and right click)
  - [x] the line builder: `tests/test_handoff.mojo` → "handoff-text: ok", "handoff-lines: ok", "handoff-provenance: ok",
        "handoff-export: ok"; `tests/test_handoff.py` → "handoff-polars: ok (3, 6)", "handoff-shell: ok" (a real shell
        reads the quoted path back)
  - [x] GTK (`tests/test_robotics_app.py`, by agent tools, the X clipboard read back): "copy-lines: ok foxglove-studio
        '…/nav15/nav15_2.mcap'  # t_ns=1730212216826333810 (2024-10-29T14:30:16.826333810Z, +5.6s)"; "export-rows: ok
        (16, 6)" (Parquet read by polars, each row's window in the JSON). Web (`tests/test_robotics_web.py`, Chromium):
        "web-copy: ok rerun '…/nav15_0.mcap'  # t_ns=1730212211626333810 (+0.4s)", "web-export: ok (220, 38)"
  - [x] a table without bag columns has no hand-off tool: "no-provenance: ok"
  - [x] Neon's review (NEEDS WORK, 2026-12-28), fixed: names and cells that ran a command when pasted
        (`tests/test_handoff_attack.mojo`: 6 ways in on the old code, "handoff-attack: ok" now); a run's split by
        metadata.yaml and its start ("in-file: ok"); unique names, the runs rule, no rows for no rows ("handoff-names: ok");
        both files handed over on the public copy and a server, no Bags button there (`tests/test_robotics_away.py`:
        "away-server: ok", "away-public: ok"); the sidecar on the video's time ("sidecar-time: ok moments: 4 lanes over
        0:10", build/r3/shots/6-sidecar.png). Not reviewed again yet
  - Unverified: the commands weren't run in Foxglove or Rerun (neither is given a seek time: the time is a comment);
    Mac, iPhone and Android

### R3 · `omxplorer /path/to/bags` opens a fleet (`examples/omxplorer/app.mojo`)
- **Status:** `done` (2026-12-28; Neon PASS on a0d47926, merged d30853a2)
- **Goal:** `file_argument` / OMX_OPEN accept a folder holding .mcap/.db3 (or a bag folder of folders), an .mcap
  or a .db3 and start the Open bags job on it; after opening, "N topics not read" with the reasons is on screen
  (status line + a list the user can open), from R1's `skipped`.
- **Checks:**
  - [x] GTK started with a bag folder lands on the fleet: "open-from-argument: ok ['nav15', 'navwareset_25']"
        (build/r3/shots/1-fleet.png); web by OMX_OPEN; a folder without bags says so ("no-bags: ok"); which arguments
        are bags: `tests/test_fleetopen.mojo` → "bag-argument: ok", "fleet-out: ok", "not-read: ok"
  - [x] "2 topics not read" and its list: "not-read: ok ['/annotations/pedestrians', '/annotations/robot_pose']", protobuf
        (2-not-read.png, web-1-not-read.png)
  - Left: the fleet is written to `<folder>/fleet`, so a read-only bag folder doesn't open

### S2 · The server reads new bags on its own (`scripts/omxplorer-server`, `mojoui/hosts/web.py`, a headless ingest tool)
- **Status:** `done` (2026-12-28; security audit PASS on round 7 and review PASS on 335931a3, merged 6bf90da9)
- **Goal:** `omxplorer-server --data D --watch bags` (repeatable): a headless ingest (a small Mojo program on
  `read_fleet` + `Fleet.write`, one bag folder at a time, ≤ 6 cores, CPU only) runs for each new or changed bag
  folder under D/bags once its files are stable for 10 s (ignoring *.part, *.tmp). Output to
  `OMX_STATE_DIR/fleets/<name>/` via a temp folder and an atomic rename; never into `--data`. Unchanged bags
  (same names, sizes, mtimes) are skipped. `ingest_report.json` (batch: started_at, finished_at, total_ms, bags_ok,
  bags_partial, bags_failed, bags_skipped_unchanged; per bag: bag, status, splits_read, bytes, duration_s,
  messages_read, cameras, skipped_topics, ingest_ms, error) + append-only `ingest.jsonl` + one JSON summary line on
  stdout. The server's data drawer gets a Fleets section (one line per watch: "bags · 58 ok · 2 partial · 0 failed
  · 06:14") that opens the fleet.
- **Checks:**
  - [x] a test: drop a bag folder (copied in slowly, with a .part file first) → ingested once; touched nothing →
        skipped; a bad bag → failed with its error, others still ok; `--data` mounted or chmod'ed read-only
  - [x] on the running server (headless Chromium): the Fleets line appears and opens the fleet; screenshot
  - [x] tests/test_server_mode.py and tests/test_shares.py still pass
- **Proof** (R1 merged in, CPU only, two real NavWareSet slices, the first in two splits):
  - `pixi run python tests/test_bagwatch.py`: inside, joined, sqlite, server all pass. On the running server: each split
    copied over 4 s as a `.part`; one ingest (`splits_read` 2, `skipped_topics` from skipped.csv: two protobuf topics);
    then a broken bag beside a good one: 1 failed, 1 partial, 1 unchanged; after a restart 3 unchanged, no new version;
    `--data` chmod a-w and its tree the same before and after. Bags read one at a time equal the folder read whole, row for row
  - with the default 10 s: a 190 MB bag began reading 10.0 s after the server was up; the server killed (SIGKILL) while
    reading left no reader and no half fleet; restarted, it read the bag in 0.4 s
  - headless Chromium: docs/img/server-fleets-line.png (the drawer's line and what wasn't read), docs/img/server-fleet-open.png
  - tests/test_server_mode.py and tests/test_shares.py pass
- **Known limits:** no camera videos on the server (D-12038); an investigation saved from a fleet keeps small tables
  inside the .omx, but its big `moments` table points at a version that is deleted after two newer ones; the drawer
  loads when it's opened, it doesn't refresh itself; Dockerfile.server builds the reader but the image wasn't built.
- **Links (coordinator, 12-28):** a run folder, bag file or metadata.yaml under a watched folder that is a link is never read: it's
  reported failed ("link outside the watched folder"; one that stays inside: "a link: not read"). `tests/test_bagwatch.py links`, `server`.
- **Security audit (Opus, 12-28: 2 high, 5 medium, 5 low), fixed:** each attack is a test that worked on the code before:
  `tests/test_bag_attacks.py` (spans, sizes, files, swap, names, jail, room, log, story). D-12047 to D-12052.
  **Limits left:** without Landlock (a Linux before 5.13, some containers) the reader can read the server's other files, and the server says so
  as it starts; many bad bags still take their turn, up to 5 minutes each.
- **Neon's review (12-28), fixed:** a stop while reading leaves the bag for next time (`tests/test_bagwatch.py stopped`: SIGTERM to the server, and to it and its
  reader); nothing written beside a `.db3` with an empty `-wal`, loose ones looked at too (`sqlite`); a bag still being copied counts as unchanged
  (`copying`); joined columns in `read_fleet`'s order (`joined`). D-12056, D-12057. **Kept:** two versions of a fleet, so a tab whose fleet is two versions
  old and hasn't read a table yet has to open it again.
- **Security audit, round 2, fixed (12-28):** a fleet has a size and moments only where something was recorded (D-12059, D-12060: `tests/test_bag_attacks.py
  gaps fleet heavy many`), folders take turns and back off (`turns`, D-12061), a tab opens no table the server hasn't the memory for (`open`), `--watch` starts on a 2 GB machine (`small`, D-12065), no sockets, chmod or signals in the jail (`jail`, D-12066).
- **Security audit, round 3, and Neon's notes, fixed (12-28):** every table, CSV, Parquet or `.omx`, is measured in a process of its own before a tab opens it,
  loads in progress count together (`tests/test_bag_attacks.py tables open`, `tests/test_table_limit.mojo`, D-12067, D-12068); the join counts memory and
  keeps the fleet's own bags first (`heavy newcomers`, D-12069); a folder's share of the disk (`disk`, D-12070); no signal by any call, no other process's
  limits (`jail`); a warning at the start where there is no system-call filter; a chunk's own message times (`gaps`, D-12071).
  **Limits left:** the share links' process counts its loads apart from the server's; what open tables go on holding is only seen in the free memory the
  next one is held to; a bag's memory is looked at five times a second, so one can
  hold more for that long; on a processor other than x86-64 and arm64 there is no system-call filter (said as the server starts). Run the server as a user of its own, with
  nothing else in its home and no desktop session's bus: what the jail doesn't stop, that does.
- **Neon's review of round 3, fixed (12-28):** the public copy starts from only its image's files (`tests/test_image_files.py`, D-12072); a big `.omx` or Parquet read
  a row group at a time opens under a small limit, one oversized group doesn't, and a file the measure couldn't read is refused with its reason
  (`tests/test_table_limit.mojo`, D-12073, D-12074); a lowered limit makes the fleet anew and every bag left out is tried again (`tests/test_bag_attacks.py restart`, D-12075).
- **Security audit, round 4, fixed (12-28):** a server reads its own copy of each table (`tests/test_bag_attacks.py cut`, D-12076), measures an `.omx` with all it
  describes and opens it in a job (`described`, D-12077, D-12078), runs its checker in the jail (`checker`, D-12079); no signal by fcntl, no other process's
  scheduling (`jail`, D-12080); runs.csv in a fleet's memory (`runs`, D-12081). H2 (robot bags opened in the server) is fixed on the integration branch.
  **Limits left:** tables kept inside an `.omx` are made on the page's thread (16 MB of
  description at most); a document describing more than that opens on a desktop only.
- **Security audit, round 5, fixed (12-28):** no robot search on a team's server, and in the public copy a pool's dataset is opened from the Hugging Face cache only (a desktop opens any folder, D-12089)
  (`tests/test_robot_away.py`, D-12082, D-12083); no server without prlimit (`tests/test_shares.py`, D-12084); a copy always leaves 1 GB free (`tests/test_table_limit.mojo`, D-12085).
- **Review (Neon) on round 4, fixed (12-28):** a file that grows while it's copied leaves the disk its room, and a cancel is heard whatever the
  reads give; nobody's copy reaches another tab's checker; the copies' folder is cut from answers (`tests/test_private_copy.py`, `checker` in
  `tests/test_bag_attacks.py`, D-12087, D-12088).
- **Security audit, round 6, fixed (12-28):** every private copy is measured, whatever the file's times say (`tests/test_table_limit.mojo`, D-12090);
  in the public copy robot search exports nothing and opens only its own pool (`tests/test_robot_away.py`, `tests/test_robotsearch.mojo`, D-12091; a cloned copy
  keeps the disk's room and the largest file too (Neon; `clone` in `tests/test_private_copy.py`, D-12092).

### S1 · (stretch) Publish from the desktop (`examples/omxplorer/app.mojo`, `mojoui/http.mojo` client)
- **Status:** `done` (2026-12-28; reviewed with S2, merged 6bf90da9; S1 PUBLISH TESTS PASSED on the merge)
- **Goal:** "Publish to server…": server URL + team key (key in the system keyring via mojoui.secrets), the
  server's `/api/publish/check` result shown (matched / missing), then `/api/publish`, the link shown and copied.
- **Checks:** against a local `omxplorer-server`: publish the failed-shirt investigation from the desktop, open
  the link in headless Chromium.
- **Proof:** `tests/test_publish.py --starter …/robot-lean`: "S1 PUBLISH TESTS PASSED". The failed-shirt investigation (63,344
  runs, F00118) from the GTK app to a local `omxplorer-server`: a wrong key refused in words, "Missing: clips/F00118.mp4" while the
  server lacks it, nothing published by a check; then, with the key from a keyring of the test's own, published, the link copied
  and opened in Chromium without a sign-in: the runs, the sensor log, the failed run's video. The key is in no file or output.
  `tests/test_publish.mojo`: addresses, late, stale and failed answers. `docs/img/publish-{missing,link,shared}.png`.
- **Found on the way:** an unset environment variable reached GTK as text without an end (`environment()`, tests/test_environment.mojo).
- **Security audit, fixed (12-28):** M4, M5, L5: D-12053 to D-12055; `tests/test_publish_plain.py` (counted where it arrives: nothing before the
  yes, names only from Check), `tests/test_agent_person_only.py`, and in `tests/test_publish.py` an agent attached to the running GTK app.
- **Neon's review, fixed (12-28):** no publish tool in omxplorer's own agent session either; a matched folder counts once and is named as what the link
  gives away; an answer about a file the dialog was open for before is dropped (D-12058).
- **Security audit, round 2, fixed (12-28):** what was checked is what is sent, an attached agent changes nothing and sees nothing typed while the dialog is
  open (D-12063: `tests/test_publish.py`, `test_publish_plain.py`, `test_agent_person_only.py`), the address judged is the one connected to (D-12064), brackets
  nested 200,000 deep are a 400. **Limit left:** Apple's own networking looks the name up itself, so there the address isn't pinned.
- **Known limits:** http:// only on Linux (https needs Flare in the build), so a server on the public internet can't be published to from the
  Linux app: the dialog says to use scripts/omx-publish; never run on a Mac; the .omx carries the desktop's
  absolute paths to the server, as `scripts/omx-publish` always did; the link opens at row 1 with the Sidecar (the video) closed:
  an .omx doesn't keep the selection.

---

# Plan: omxplorer robotics round 2, "DROID says success. Look closer." (release 2027-01-01)

Brief: `docs/briefs/omxplorer-robotics-r2.md`. Research: `docs/research/robotics-pain-points-2026-12.md`.
Data: `lerobot/droid_1.0.1` tables (meta + data, 15.0 GB, 166 files) at `/mnt/data/datasets/droid_1.0.1`; a v3 subset with
video at `~/data/robot-scout/droid720*`.

## Components first
| Component / capability | Where | Status & action |
|---|---|---|
| LeRobot v3 reader (episodes, frames, tasks as SharedTables; SQL catalog; frames_at with NVDEC / dav1d) | `omxcore.robot` (`open_dataset`, vendored) | ✅ exists (robot search uses it); used here for frames and video |
| Fleet (tables + story.json, opened by the starter) | `mojoui/fleet.mojo`, `mojoui/starter.mojo` | extend: a LeRobot source beside bags |
| Hub client (repo files, download with progress, resume) | `mojoui/hf.mojo`, `mojoui/hfcache.mojo` | ✅ models; extend to datasets and partial (range) fetches |
| Exit ramps (Parquet + windows, copy lines) | `mojoui/handoff.mojo` (R2) | ✅ reuse for the keep list |

## Tickets

## Second opinion (Carbon, 12-28) and what changed
- **Strongest objection:** the loop breaks after the table opens: the player scrubs DROID's packed 90-min files, Label and learn is only on
  `stops`, the exit ramps need bag times, v2.1 datasets don't open. **Taken:** L1 now cuts the watched episode's slice into a small cached
  clip, offers Label and learn on episodes, exports episode indices (+ a `lerobot-edit-dataset` line if verified), v2.1 if cheap (D-12097).
- **Taken:** never write partial files into `~/.cache/huggingface/hub` (it would break LeRobotDataset and other tools): omxplorer's own cache.
  The Linux build has no Flare (HTTP only), so L2 fetches with curl / ffmpeg, which every Linux and Mac has.
- **Taken:** a no-install link matters more than `omxplorer://`: W1 below; Z1's scheme handler moves after it.
- **Not taken:** "4 scattered clips pull ~1.8 GB": measured, ffmpeg pulls one episode's 13 s out of a 457 MB file on the Hub by range.
  "Label and learn is broken": not found (learn_sheet is generic); the developer checks by running it.

### L1 · A LeRobot v3 folder opens as a fleet, tables first (`mojoui/lerobotfleet.mojo`, `examples/omxplorer/app.mojo` open_path)
- **Status:** `done` (2026-12-28; Neon: NEEDS WORK ×2 → fixed; final pass with L2 on 6747401a; merged into omxplorer-robotics-r1)
- **Goal:** `omxplorer /path/to/dataset`, Open… and Open robot bags… on a LeRobot v3 folder (meta/info.json with
  codebase_version v3.x) open it as a fleet: one row per episode from `meta/episodes/*.parquet` only (episode, task, success when the
  dataset has one, length, seconds, gripper min/max/range, building/collector/date when present, the camera clip refs), named columns
  for what it doesn't read (R1's rule). Frames (`data/`) only when a question or a watched row needs them; video only for the watched
  episode at its moment (`omxcore.robot` frames / the existing Sidecar path). Nothing written into the dataset folder.
- **Checks:** DROID 1.0.1 local: 95,658 rows, open to first rows ≤ 2 s warm (time it, print it); a question over all rows; tapping a row
  of the droid720 subset plays its camera at the moment; counts match a pyarrow reading of the same files; GTK + web tests headless.

### L2 · Open from a link (`hf://owner/name`, the dataset's huggingface.co URL) (`mojoui/hf.mojo`, `mojoui/lerobotfleet.mojo`)
- **Status:** `done` (2026-12-28; Neon: NEEDS WORK on 142895ef (7 findings) → fixed 6747401a → PASS; merged into omxplorer-robotics-r1. Real Hub: 95,658 rows in 3.4 s from 11.5 MB / 53 requests; clips of 18124 and 4185 in ~2 s, then ~10 ms)
- **Goal:** only `meta/info.json`, `meta/tasks.parquet` and the needed columns of `meta/episodes` are fetched (Parquet footer, then
  those column chunks by HTTP range, into the Hugging Face cache layout so `hf_snapshot` finds them); then L1 opens it. A watched
  episode fetches its clip; a question needing frames fetches those data files, with progress and cancel. Public repos need nothing;
  HF_TOKEN by name when set. Refused where others share the app (`away()`), as robot search's pool is.
- **Checks:** `omxplorer hf://lerobot/droid_1.0.1` from an empty cache: 95,658 rows, time to first rows and bytes fetched printed (goal
  under 10 s, under ~100 MB); a second open is local; a fake hub (MOJOUI_HF_BASE) for the test.
- **Proof** (CPU only, headless):
  - [x] `omxplorer hf://lerobot/droid_1.0.1`, empty cache (`tests/test_hfdataset_app.py live`): 95,658 rows, first rows 2.5 s (SSD) to 3.7 s (USB disk), 11.5 MB in 53 requests; again 0 bytes, 0.7 s (SSD).
  - [x] values equal to pyarrow's on the local copy; stop and resume, token, bad links, templates, sizes and servers (`tests/test_hfdataset.py`, a fake hub).
  - [x] episodes 18124 and 4185 play from the Hub with their gripper, 1.5 to 2.4 s; refused away, GTK and web (`tests/test_hfdataset_app.py fake`, `web`).
  - [x] L1's second review round on this branch (D-12131 to D-12136): tiny ranges, playlists called .mp4, a team's server, a NULL task, links out of the dataset, redirects to other hosts; each seen failing first (`tests/test_lerobot_hostile.py`, `test_lerobot_away.py`, `test_hfdataset.py`).
  - [x] L2's own review, round 1 (D-12137 to D-12141): lengths and sums before a file is made, curl's exit code, no file patterns, row groups, two windows, paths without features, full pages of a listing; each seen failing first (`tests/test_hfdataset.py`).
  - Changed from the plan: the files go in omxplorer's own cache, not the Hugging Face one (D-12120); no question reads frames yet, so nothing but a picked episode fetches data files.

### Z1 · "Open in omxplorer" links and a fresh download (`scripts/package.sh`, the Linux install, `hosts/linux_main.mojo`)
- **Status:** `in review` (branch omx-z1-links, Neon's round 1 fixed; not uploaded, not deployed: both need the owner's yes)
- **Goal:** the Linux install registers `omxplorer://` (x-scheme-handler); `omxplorer://open?hf=lerobot/droid_1.0.1` opens as L2 does
  (`?path=` was dropped: a page must not choose a folder, D-12150); a link with anything else is refused in words. A badge snippet for READMEs / dataset cards. The package rebuilt with
  round 1 + 2; Mac build on the M4. **Upload to the release needs the owner's yes.**
- **Checks:** a clean user account installs the tarball, `xdg-open 'omxplorer://open?hf=lerobot/droid_100'` opens it; package_test.py.

### D1 · The demo's truth (`docs/research/`, no app code)
- **Status:** `todo`
- **Goal:** over all 95,658 episodes: successes whose instruction says put/take/remove/place and whose gripper never closed; true counts
  published; the suspicious episodes (46, 78980, 79206, 83332 and the new ones) watched and called (bad demo or sensor fault); FiftyOne
  and Hugging Face's visualizer tried on the same question; the 60 s film script timed with one person on both sides.

### W1 · Try it without installing: DROID on the hosted copy (`app.omxlabs.tech`, `scripts/stage-web`)
- **Status:** `todo` (after L1; **the deploy needs the owner's yes**)
- **Goal:** the hosted omxplorer opens the DROID episode table (95,658 rows, from meta/episodes: tens of MB) with pre-cut clips for the
  flagged episodes (~100, a few MB each), on the "look closer" question, within the public copy's limits. The cover page's button
  goes there; the download is the next step.
- **Checks:** the staged copy locally in headless Chromium: rows, the question, a flagged episode plays; the image size and memory on Railway's plan.

### V2 · A second clip in the same web video card can stay blank (`mojoui/hosts/web.py` picture stream)
- **Status:** `todo` (found during L1; main's 12-23 build does it too, whole files and parts; repro steps in EXPERIMENTS.md's L1 fix entry)
- **Goal:** on the web, playing another file in a video card shows its pictures every time; suspected: the picture stream keeps feeding the old canvas after a rebuild (unproven).

**Review leftovers (Neon, LOW, non-blocking):** a picture whose name has pattern characters is read by its magic bytes, but TIFF and animated
WebP aren't among them, so such names fail to open (normal names work); `check_paths` accepts a dot-prefixed `data_path` (`.lock/a.parquet`),
refused later at the first watched episode instead of at open.

### C1 · (after the release) Colab
- **Status:** `todo`
- **Goal:** a notebook that runs the headless server on Colab's GPU; keep only if the HTTP fallback works through Colab's proxy (no websockets).
