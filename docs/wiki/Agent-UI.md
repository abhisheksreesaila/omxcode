# Agent UI (AG-UI, A2UI & CopilotKit 2.0 parity)

![agenta2ui running live: A2UI account-balance surface updated from $12,458.32 to $11,958.32 and Pay Bill action confirmed by the agent](images/agent-ui.jpg)

*Recorded live on Linux web (`docs/img/clip-agui.mp4`): `examples/agenta2ui` streaming an A2UI card, updating bound data in place, and round-tripping a button click back to the agent. The same Mojo code runs natively on Linux (GTK), Mac (AppKit), Android, and Web.*

## Why this matters

Most AI apps stop at a chat box of plain text, or tie you to a React/JS toolkit like CopilotKit. In `omxcode`, `AgentChat` gives any Mojo app full **CopilotKit 2.0 feature parity**—natively on Linux, Mac, Android, and Web—while running **1.7× to 7.5× faster** and using a fraction of the memory.

## What's built in

- **Streaming agent text & tool calls.** Assistant replies stream as Markdown token-by-token (in-place `PARAGRAPH` patching, no whole-screen flicker). Tool calls show their live stage (running, complete, result), fold into one card when several run in a row, and support `confirm=True` human-in-the-loop approvals.
- **Generative UI (`render_ui`).** An agent sends a screen as data using **43 built-in components** (cards, charts, sparklines, tables, data grids, maps, timelines, forms, KPIs). Every screen is validated against the catalog before drawing—no untrusted code runs—and renders progressively while its JSON arguments stream in.
- **Custom app components (`Catalog.compose` & `Catalog.draw`).** Register your own domain widgets (composed from built-ins like `PriceTag`, or custom-drawn on a `Canvas` like `Gauge`). For large apps, the framework switches to on-demand `describe_components` lookup past 48 KB of schema—proven with local `Qwen3.8-27B` on a **1,000-component catalog** (20/20 valid, 16/20 right; 20/20 on the 60-component baseline).
- **A2UI 1.0 surfaces & interactive clicks.** Full support for A2UI surfaces (`createSurface`, `updateComponents`, `updateDataModel`), live data-bound text updates, interactive button actions routed back to the agent, `@checks` validation, vertical dividers, image URLs, and inline catalogs. Tested across 44 upstream samples.
- **Persistent threads.** `ThreadStore` saves conversations and transcripts in SQLite so the thread list and chat history survive restarts on Linux, Mac, Android, and Web.
- **CopilotKit 2.0 runtime interop.** `AgentChat` speaks standard AG-UI SSE and connects unchanged to `@copilotkit/runtime 2.0.0-rc.68`, Pydantic AI, LangGraph, or an in-process `LocalAgent`.
- **Measured speed vs CopilotKit 2.0.0-rc.68** (median of 3 runs, burst final screen):
  - **Linux GTK:** `51 ms` vs `379 ms` (**7.5× faster**), `0` paced frame drops.
  - **Linux Web:** `98 ms` vs `379 ms` (**3.9× faster**), `0` drops, `4 MB` JS heap (vs `18 MB`).
  - **Mac AppKit:** `115 ms` vs `202 ms` (**1.8× faster**), `143 MB` peak RSS.
  - **Mac Web:** `122 ms` vs `202 ms` (**1.7× faster**), `0` drops, `4 MB` JS heap (vs `15 MB`).

## Sample apps — how to try it

Start the scripted AG-UI mock agent in one terminal (no API keys required):

```sh
pixi run python scripts/agui_agent.py --serve --scenario start   # or: custom, a2ui, chat
```

Then build and run any of the four sample apps on Linux (`linux`) or Web (`web`):

```sh
# 1. 13-line quickstart (streaming text + generative UI card)
scripts/build.sh agentstart linux && ./build/agentstart/linux/agentstart

# 2. Custom app components (composed PriceTag + custom-drawn Gauge)
scripts/build.sh agentcustom linux && ./build/agentcustom/linux/agentcustom

# 3. A2UI surfaces (live bound balance update + interactive Pay Bill click)
scripts/build.sh agenta2ui web && pixi run python mojoui/hosts/web.py build/agenta2ui/web

# 4. Full AgentChat (streaming, tools, threads, datasets, approvals)
scripts/build.sh agentchat linux && ./build/agentchat/linux/agentchat
```

Watch the recorded Linux demo clip: [`docs/img/clip-agui.mp4`](../img/clip-agui.mp4).

## Not there yet

- **Physical iPhone run:** iOS builds cleanly, but hasn't been exercised on a physical iPhone yet.
- **Android RTL wrapping:** portrait rows wrap for left-to-right text; right-to-left wrapping is not implemented yet.
- **Mac AppKit paced frames:** reduced from 47 drops to 4 (1 under quiet CPU load), not yet 0.

<sub>Source: `docs/goals/106-report.md` (M0–M6, C1–C8), `docs/agui.md`, `docs/quickstart.md`, `docs/goals/48-report.md`.</sub>
