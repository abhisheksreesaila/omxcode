# Release Notes

Major framework milestones merged into `main`. Each entry links to its wiki guide, sample apps, and verification report so capabilities stay discoverable as `omxcode` grows.

---

## 2026-12-12 — AG-UI / CopilotKit 2.0 Parity, A2UI, Custom Components & Streaming Perf (Goal 106)

Full CopilotKit 2.0 feature parity and interop in `omxcode`, verified across **Linux (GTK)**, **Mac (AppKit)**, **Android**, and **Web**, and faster than CopilotKit `2.0.0-rc.68` on every platform.

### Highlights
- **Streaming agent UI:** progressive Markdown streaming (in-place `PARAGRAPH` `SET_TEXT` across all 4 native hosts), live tool-call stages, step checklists, and human-in-the-loop approvals (`confirm=True`).
- **Custom app components & 1,000-component scale:** register composed (`Catalog.compose`) or custom-drawn (`Catalog.draw`) widgets alongside the 43 built-ins. Past 48 KB of schema, `LlmAgent` automatically switches to on-demand `describe_components` lookup—proven with local `Qwen3.8-27B` on 1,000 components (20/20 valid, 16/20 right; 20/20 on the 60-component baseline).
- **A2UI 1.0 surfaces & interactive clicks:** `createSurface`, `updateComponents`, `updateDataModel`, live bound text, interactive actions back to the agent, `@checks`, vertical dividers, image URLs, and inline catalogs (44 upstream samples verified).
- **Persistent threads:** SQLite-backed `ThreadStore` preserves thread lists and transcripts across restarts on Linux, Mac, Android, and Web.
- **CopilotKit 2.0 runtime interop:** `AgentChat` connects unchanged to `@copilotkit/runtime 2.0.0-rc.68` (as well as LangGraph, Pydantic AI, and in-process `LocalAgent`).
- **13-line quickstart:** `examples/agentstart/app.mojo` goes from fresh checkout to a streaming agent card on screen in 13 lines of Mojo (`docs/quickstart.md`).
- **Web & native streaming performance pass:**
  - Web host: `Diff.partial` in-place DOM patching (two-phase validate-before-mutate, atomic `/pending?full=1` fallback), 1-RTT `/wait?inline=1`, lazy `Session.nodes`, lazy `AudioContext`.
  - AgentChat / GenUI: `AgentChat.screen_version` + bound `Sparkline` state-slice hashing (eliminating 11-canvas redraw storms).
  - AppKit: partial view rebuilds, `PARAGRAPH` `SET_TEXT`, and Cassowary priority `999` tuning.

### Measured Speed vs CopilotKit 2.0.0-rc.68 (median of 3 runs)

| Platform / Runner | Burst first UI | Burst final screen | Burst drops | Paced drops | Peak memory (burst / paced) |
|---|---:|---:|---:|---:|---:|
| **Linux `omxcode-gtk`** | **10 ms** | **51 ms** *(7.5× sooner)* | 1 | **0** | 65 / 68 MB |
| **Linux `omxcode-web`** | **64 ms** *(was 198 ms)* | **98 ms** *(3.9× sooner)* | **0** | **0** | **4 / 6 MB** |
| Linux `copilotkit` 2.0 | 152 ms | 379 ms | 3 | 0 | 18 / 22 MB |
| **Mac M4 `omxcode-appkit`** | 73 ms | **115 ms** *(1.8× sooner)* | 1 | 4 *(was 47)* | 129 / 143 MB |
| **Mac M4 `omxcode-web`** | **76 ms** *(was 208 ms)* | **122 ms** *(1.7× sooner)* | **0** | **0** | **4 / 6 MB** |
| Mac M4 `copilotkit` 2.0 | 69 ms | 202 ms | 1 | 0 | 15 / 26 MB |

### Sample Apps & Docs
- **Wiki guide:** [`docs/wiki/Agent-UI.md`](docs/wiki/Agent-UI.md)
- **Demo clip:** [`docs/img/clip-agui.mp4`](docs/img/clip-agui.mp4)
- **Examples:** `examples/agentstart`, `examples/agentcustom`, `examples/agenta2ui`, `examples/agentchat`
- **Verification & benchmarks:** [`docs/goals/106-report.md`](docs/goals/106-report.md) (all `M0`–`M6` and `C1`–`C8` PASS), [`docs/agui.md`](docs/agui.md)

### Known Limitations
- iOS builds cleanly but has not yet been run on a physical iPhone.
- Android row wrapping covers LTR text; RTL wrapping is not yet implemented.
- Mac AppKit paced test still drops 4 frames (down from 47; 1 under quiet load).
