# Goal 106 report: AG-UI at CopilotKit 2.0's level, and past it

**End goal (owner, 2026-12-07):** "AG-UI support in omxcode is good, but needs to be this good or better to be relevant"
(CopilotKit 2.0's candidate release). **Result:** all seven milestones pass; the four gaps against CopilotKit 2.0 are closed
on Linux (GTK) and the web host. Branch `goal-106-agui`, not merged, not pushed.

## The checker (`scripts/check 106`, Colab L4 VM, 2026-12-08)
```
M0: PASS  disk /home 243 GB, build/ 243 GB; 6 AG-UI tests pass
M1: PASS  PriceTag (composed), Gauge (drawn) on GTK and web; schema, validation, preview tested
M2: PASS  1000 components: tools 13853 bytes, validate 1.236 ms, describe then render ok
M3: PASS  44 samples render (checked against upstream); bound text updates and the click's event validates on GTK and web
M4: PASS  threads and transcripts survive a restart on GTK and web
M5: PASS  13 lines of app code; fresh checkout to a card on screen in 185 s
M6: PASS  matrix current, lints clean, old tests pass, comparison written, reviewer PASS
```
M0–M2 and M4–M5 at 7d141240; M3 and M6 re-run after the review's last two should-fixes. The reviewer (Gemini Neon, the
other family) passed it in round 3 after two NEEDS WORK rounds: docs/goals/106-review.md.

## What a developer gets
| | API | Proof |
|---|---|---|
| Your own components | `Catalog().compose(name, about, props, template)`; `kit.add[MyDrawn]()`; `chat.set_catalog(kit^)` | tests/test_genui_custom.mojo, examples/agentcustom ([m1-gtk.png](106/m1-gtk.png)) |
| Catalogs of any size | automatic past 48 KB: names only + `describe_components`, answered in the app | 1,000 components: 13,853 B of tools (full: 618,371), validate 1.24 ms; tests/test_genui_big.mojo |
| A2UI v1.0 | `mojoui.a2ui`; surfaces arrive over AG-UI activity events as CopilotKit 2.0 sends them | 44 official samples; [before](106/m3-gtk.png) / [after a data update](106/m3-gtk-after.png); the click validates against the official schema |
| Threads that last | `chat.keep_threads("myapp")` | restart on GTK and web, same transcript and screens ([m4-web.png](106/m4-web.png)) |
| Five-minute start | docs/quickstart.md, `AgentApp[chat, theme]` | examples/agentstart (13 lines): fresh checkout to a card in ~185 s (171 s of it the first Mojo build) |

The honest comparison table is in docs/agui.md, "Against CopilotKit 2.0".

## 30-second demo (after `pixi install`)
```bash
pixi run python scripts/agui_agent.py --serve --scenario start &   # the scripted agent on :8765
scripts/build.sh agentstart linux && build/agentstart/linux/agentstart
```
Or follow docs/quickstart.md. A2UI: `--scenario a2ui` with `examples/agenta2ui`; your own components: `--scenario custom` with
`examples/agentcustom`.

## Three decisions worth a second look
1. **D-10610: the GTK host's segmented control looks up `adw_toggle_*` at run time** (falls back to linked toggle buttons on
   libadwaita < 1.7). It made the VM build possible, and the reviewer checked the ABI, but **it has never run on libadwaita ≥ 1.7,
   your Arch machine**. Build one GTK example here once the GPU gate is free.
2. **D-10628: A2UI clicks go back in CopilotKit's envelope** (a field named `copilotkit` in forwardedProps), opt-in. It means
   CopilotKit-built agents work unchanged; the cost is their name on our wire. A neutral default is a small change if you prefer.
3. **D-10618/D-10622: past 48 KB the agent sees only component names** (plain text, not an enum) and asks for details. It beats
   CopilotKit on size; no real model has yet been measured choosing well from 994 bare names.

## Not done / unverified
Mac, iPhone, Android not run; no real model or real CopilotKit runtime in the loop; MCP Apps parked (D-10602); A2UI `@checks`,
media, inline catalogs unsupported; the GTK Divider in A2UI cards stops short of full width; goal 48's speed numbers are
against CopilotKit 1.84.1, not 2.0.

**Next:** prove the GTK path on libadwaita ≥ 1.7 here, then race CopilotKit 2.0 itself.

## Continuation (2026-12-08): the open items
Owner, after the report: "gpu is relatively free. mac is accessible. run speed comparison where possible.. addressing all
open items". The click envelope (D-10628) stays as it is: the owner asked what it meant and asked for no change.

```
C1: PASS at 5c3edb0d (12-10): libadwaita 1.10.0, M0, M1, M3, M4 pass here; segmented controls took adw_toggle_* (blocked on disk 12-09; models moved to /mnt/data and old Playwright builds removed to free /home)
C2: PASS  on Apple M4, macOS 27.2.1: card, both custom components, A2UI update and click, threads after a restart; the Apple transport streams (8 pieces over ~2.2 s)
C3: PASS  Android 16 emulator (x86_64), portrait: card with the reply, both custom components, A2UI update and a schema-valid click, threads after a restart (SQLite on Android)
C4: PASS  Qwen3.8-27B, 1,000 components: 20/20 validated, 16/20 the named component (baseline, its 60 components: 20/20, 20/20)
C5: PASS  AgentChat through @copilotkit/runtime 2.0.0-rc.68 (our agent behind CopilotKitRuntime + HttpAgent): drawn natively, the click's run accepted
C6: PASS  raced CopilotKit 2.0.0-rc.68 on Linux; Mac raced too
C7: PASS  checks, vertical dividers, image URLs, inline catalogs tested; the GTK Divider spans its card
C8: PASS at 5c3edb0d (12-10): matrix current, lints clean, M0 passes, docs and report updated, reviewer PASS on the continuation (round C8)
```
Evidence for C2–C6 is stamped with the source hash 5c3edb0d92c8134a (660f3d87, the wrap-up's last code change) and was all re-run at it (2026-12-09).
Reviewer: Neon, five rounds on the continuation (NEEDS WORK, NEEDS WORK, PASS, then NEEDS WORK, PASS after Android's threads landed): docs/goals/106-review.md.

### What each open item became
| Open item (first report) | Now |
|---|---|
| GTK path on libadwaita ≥ 1.7 never run | Runs here (1.10): M0, M1, M3, M4 pass and the host reports the `adw_toggle_*` path (C1) |
| Mac not run | All four agent apps on your M4 (C2). Getting there fixed four real Mac bugs: the Apple HTTP transport didn't stream (a chat showed nothing until the run ended; now 8 events arrive as 8 pieces), the window shrank to its content (1100 pt → 435), the transcript didn't follow its end, and a card's Divider stood 280 pt |
| Android not run | agentstart, agentcustom, agenta2ui and threads on the emulator (C3). No agent app had ever loaded there: std file and time calls, a full-height Spacer, `closing()` never called, 8 sin/cos pairs in the icon code that Android computes wrong (D-9403's trap), no SQLite in the APK (now built with the NDK, so threads survive a restart), and rows that stood the screen's height (a new two-pass `Stack` measure in MojoActivity) |
| No real model in the loop | Qwen3.8-27B (local) on a 1,000-component catalog: 20/20 valid screens, 16/20 the intended component after one generic fix (the app's components listed first; word-start search); 10/10 when the request names it, 6/10 when it only describes it (C4) |
| No real CopilotKit runtime | Its 2.0 runtime serves our agent and AgentChat talks to it with no change: its run route is plain AG-UI (C5) |
| Speed numbers against 1.84 | Re-raced against 2.0.0-rc.68 on Linux and on the Mac (C6, table below) |
| A2UI `@checks`, media, inline catalogs, vertical and full-width dividers | Done (C7): checks enforced (message shown, Button disabled, on every host), regex bounded, `Image` from a URL when the app allows it (4 MB, pixel cap), your components offered as an A2UI inline catalog, a nothing-picked segmented control |

### The race against CopilotKit 2.0.0-rc.68 (median of 3, same recorded stream)
| | First UI | Final screen | Dropped frames, paced | |
|---|---|---|---|---|
| Linux, omxcode GTK | 12 ms | **48 ms** | 0 | 8.1× sooner than CopilotKit |
| Linux, omxcode web host | 198 ms | **198 ms** | 0 | 2.0× sooner |
| Linux, CopilotKit 2.0 | 207 ms | 390 ms | 0 | |
| Mac, omxcode AppKit | **50 ms** | **116 ms** | 5 | 1.1× sooner (first UI 1.5× sooner) |
| Mac, omxcode web host | 208 ms | 295 ms | 1 | slower than CopilotKit |
| Mac, CopilotKit 2.0 | 74 ms | 130 ms | 0 | |

Losses, all in docs/agui.md: on the Mac the web host is slower than CopilotKit (295 vs 130 ms); AppKit still drops 5
frames on a steady stream (CopilotKit 0; each slow turn is one new KPI card's views being built, 17–25 ms). On Linux, paced,
CopilotKit's first UI beats the web host's by 116 ms (1,432 vs 1,548 ms). The Mac numbers move between runs (CopilotKit's
final screen was 212 ms in the run before), so read the Mac rows as ±30 %.

Before the wrap-up, AppKit rebuilt the whole window for every new component: 47 dropped frames paced, a 447 MB peak, final
screen 142 ms. GTK's partial rebuild, ported (D-10716), took it to 5, 145 MB and 116 ms.

### Wrap-up (2026-12-09): what was left
| Left after the continuation | Now |
|---|---|
| AppKit partial rebuild (D-10701) | Done (D-10716..D-10734): kept views stay, only new nodes are built, changed stacks re-laid; ids stable across renumbering. Mac paced drops 47 → 5, peak 447 → 145 MB, final screen 142 → 116 ms. Partial and whole rebuilds give identical tags on the dashboard, A2UI and pnote. Found on the way: an Icon text patch that silently ended the turn (hung pnote after "New map"), labels built empty fitted one letter wide |
| Android portrait header overflow | Done: Android rows wrap when their children don't fit, as the web's do (D-10740, D-10744..D-10747, D-10760..D-10764); C3's threads step is back in portrait and fails if Chats or New chat is off screen |
| Agent chat's thread list on a phone | The count sits under the title; the list shows four rows, then scrolls (D-10743) |
| Neon's leftover nits (D-10705, round C5) | Done: a `max_width` Divider keeps its column's edge, `Card.padding(0)` has no insets on the Mac, LayoutParams restored in a `finally`, a sized Divider in an Android row keeps its width, the NDK fast path |

Reviewer: Neon, rounds C6–C8 on the wrap-up (NEEDS WORK, NEEDS WORK, PASS): 8 must-fixes found and fixed, among them a late
mouse event on a replaced view reaching the new node (proven with a probe on the M4), and Android wrapped lines collapsing
or not stretching.

### Still open
- AppKit's last 5 paced dropped frames: each is one new KPI card's views being built (a styled label 0.3–1.5 ms, a shadow
  chip ~1 ms); next would be building a card's views off the critical turn or cheaper styled labels.
- Neon's round-C8 should-fixes (D-10770): focus when two new Fields appear beside a focused one; LazyList callbacks checking
  the table is current. No current screen hits either.
- Android: right-to-left wrapping not done.
- iPhone: builds and links; never run (needs your device). A fetched image won't decode there (ffmpeg pipe).
- MCP Apps: parked (D-10602).
- The click envelope keeps CopilotKit's field name (your call, unchanged).
- CopilotKit's BuiltInAgent on the local Qwen failed at llama-server ("failed to parse grammar" on its tool schemas): their
  stack against llama.cpp, not ours; recorded in c5-runtime.json's bonus.

### AG-UI streaming & web/native perf pass (2026-12-11, source hash `373016632be3e438`)
Closed the remaining web-host losses against CopilotKit 2.0.0-rc.68 on both Linux and Mac, and eliminated the streaming redraw/layout storms across GTK and AppKit:

| Change | Files | Root cause fixed |
|---|---|---|
| Web `Diff.partial` DOM patching + 1-RTT `/wait?inline=1` | `mojoui/hosts/web.py`, `mojoui/hosts/web.mojo`, `mojoui/hosts/static/mojoui-audio.js` | Every streamed AG-UI token previously triggered a 2-RTT `/wait` → `/pending` full `#mojoui-root` swap, destroying/recreating canvases, re-serializing `nodes` in every diff, and spinning up an eager `AudioContext`. Now `Diff.partial` patches kept DOM nodes in place (two-phase validate-before-mutate, atomic fallback to `POST /pending?full=1`), `/wait?inline=1` delivers JSON partial updates in 1 RTT, `Session.nodes` is lazy, and `AudioContext` is created lazily on first audio use. |
| `AgentChat.screen_version` + bound `Sparkline` state-slice hash | `mojoui/agentchat.mojo`, `mojoui/genui.mojo` | `EV_STATE` deltas bumped `self.version` every 40 ms and forced all 11 unbound canvases (8 KPI sparklines, bar chart, DataGrid, Sparkline) to redraw. Now `screen_version` only bumps on `reset()` and `screens.owns(e.message)`, while bound `Sparkline` hashes its own bound numeric slice in `state`. |
| `PARAGRAPH` in-place `SET_TEXT` patching | `mojoui/diff.mojo`, `mojoui/hosts/{appkit,gtk,uikit,android}.mojo`, `tests/test_diff_random.mojo` | Streamed assistant tokens (`Paragraph`) previously rebuilt the parent stack on every word. Now `diff` emits `SET_TEXT` in place across all 4 native hosts (and AppKit skips duplicate `NSAttributedString` construction on tracked skinned labels and releases per-token attributed strings). |
| AppKit Cassowary priority 999 | `mojoui/hosts/appkit.mojo` | Lowered `child_fit` (`c2`, non-`max_w`), `grid_items` (`rw`), and `hold_insets` default from required `1000` to `999` (strictly above `HOLD_SIZE = 990` and hugging/resistance `740–760`), cutting AppKit `bench_paced` partial rebuilds `301 → 48` (-84%) and layout/fit time by ~4×. |

#### Race against CopilotKit 2.0.0-rc.68 after perf pass (median of 3, `373016632be3e438`)
| Runner | First UI (burst) | Final screen (burst) | Dropped frames (burst) | Dropped frames (paced) | Peak memory (burst / paced) |
|---|---|---|---|---|---|
| Linux, omxcode GTK | **10 ms** (was 12 ms) | **51 ms** (7.5× sooner than CK2) | 1 (23 ms) | **0** (worst 1.7 ms) | **65 / 68 MB** (was 77 / 81 MB) |
| Linux, omxcode web host | **64 ms** (was 198 ms, **3.1× faster**) | **98 ms** (was 198 ms, **3.9× sooner than CK2**) | **0** (17 ms) | **0** (17 ms) | **4 / 6 MB** (vs CK2 18 / 22 MB) |
| Linux, CopilotKit 2.0.0-rc.68 | 152 ms | 379 ms | 3 (167 ms) | 0 (17 ms) | 18 / 22 MB |
| Mac, omxcode AppKit | 73 ms (sample 3: 46 ms) | **115 ms** (**1.8× sooner than CK2**) | **1** (was 2) | **4** (was 5, 47 pre-partial) | **129 / 143 MB** (was 133 / 145 MB) |
| Mac, omxcode web host | **76 ms** (was 208 ms, **2.7× faster**) | **122 ms** (was 295 ms, **1.7× sooner than CK2**) | **0** (was 1 / 150 ms) | **0** (was 1 / 117 ms) | **4 / 6 MB** (vs CK2 15 / 26 MB) |
| Mac, CopilotKit 2.0.0-rc.68 | 69 ms | 202 ms | 1 (117 ms) | 0 (17 ms) | 15 / 26 MB |

**Verification & review (2026-12-12, source hash `373016632be3e438`):**
- Independent Claude Sonnet review: **PASS** on round 2 (all 8 round-1 must-fixes resolved; `tests/test_web_partial.py` assertions tightened and passing; `tests/test_agui_stream.mojo` `CANVAS` import and `forget_view()` fixed and passing).
- **All Goal 106 checks PASS at `373016632be3e438`:**
  - `M0`–`M6`: all PASS (64 GB free on `/home`, 2728 GB on `build/`, 6 AG-UI tests, custom components, 1,000-component catalog, 44 A2UI samples, threads across restart, 13-line quickstart, matrix & lints).
  - `C1`: PASS (libadwaita 1.10.0, `adw_toggle_*`).
  - `C2`: PASS (Apple M4: all 4 Mac apps + Apple streaming, 8 pieces over 2148 ms).
  - `C3`: PASS (Android emulator AVD `mojoui`, Android 16 x86_64: all 4 apps, card, custom components, A2UI update + click, threads after restart).
  - `C4`: PASS (`Qwen3.8-27B` Q4_K_M on `omx-local` `llama-server`, 1,000 components: 20/20 valid, 16/20 right; 60-component baseline: 20/20, 20/20).
  - `C5`: PASS (`AgentChat` through `@copilotkit/runtime 2.0.0-rc.68`: drawn natively, balance updated `$12,458.32 → $11,958.32`, click action accepted).
  - `C6`: PASS (raced CopilotKit 2.0.0-rc.68 on Linux and Mac M4; `docs/agui.md` regenerated).
  - `C7`: PASS (checks, vertical dividers, image URLs, inline catalogs, GTK Divider span).
  - `C8`: PASS (matrix current, lints clean, `M0` passes, docs & report updated, continuation reviewer PASS).
- One non-blocking follow-up noted by the reviewer: invoke `whole()` after the inline `/wait` `applyPart` path if an `omxqua_kit` Beacon pill streams width updates over `/wait`.
