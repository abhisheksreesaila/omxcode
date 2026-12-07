# GOAL 106: AG-UI at CopilotKit 2.0's level, and past it

**End goal (owner, 2026-12-07):** "AG-UI support in omxcode is good, but needs to be this good or better to be relevant"
(CopilotKit 2.0's candidate release, the same day). Then: "you can continue with this in another branch; I can work to submit
what we have."

Where we stood (comparison 2026-12-07, in the chat): our chat, streaming, tool stages, human in the loop, the agent in the
app's process and datasets by name already match or pass CopilotKit. We are behind on four things, and this goal closes
them, framework first (every piece in `mojoui/`, apps only compose):
1. apps can't bring their own components (our catalog is a fixed list of 38);
2. no A2UI (agents written for Google's declarative UI format can't drive our screens);
3. threads don't survive a restart;
4. no five-minute start.

Base: main b7a0ccd4. Worktree `~/.abode/home/worktrees/mojo-ui/goal-106-agui`, branch `goal-106-agui` (build/ lives on
/mnt/data/build/g106: the SSD is 99 % full). Decisions D-10601 onward in docs/decisions.md; attempts in docs/journal.md.
Research: docs/research/agui-copilotkit2-a2ui.md.

## Milestones
| # | Milestone | Proof (`scripts/check 106 [Mn]`, docs/goals/106-check.py; PASS, FAIL or BLOCKED each) |
|---|---|---|
| M0 | Ground | /home ≥ 8 GB free, /mnt/data ≥ 50 GB; the AG-UI tests already on main pass on this base (test_agui, test_agui_chunks, test_agui_stream, test_genui, test_agentchat, test_agui_agent.py) |
| M1 | Your own components | An app adds components to the agent's catalog at run time, two ways: **composed** (a template of catalog components with prop slots: no drawing code, so it works on every host at once) and **drawn** (a Mojo type the app writes). The schema, the validator, the streaming preview and the renderer all read the app's catalog. Proof: tests/test_genui_custom.mojo (both kinds: in the schema with their props, good props shown, bad props refused with a reason naming the prop, half-streamed arguments previewed); `examples/agentcustom` against the scripted agent's `custom` scenario on GTK and the web host: screenshots, each custom component's rect read back from the running app; neither component's name appears anywhere in `mojoui/` (the app registers them) |
| M2 | Catalogs of any size | 1,000 registered components: the tools sent in a RunAgentInput stay ≤ 16 KB (the full props of any component reachable within the run, answered in the app, no server round trip); validating a 200-component UI against the 1,000 takes ≤ 2 ms (median); a scripted run where the agent asks for one component's props and then renders it. Proof: tests/test_genui_big.mojo prints `G106 {json}` with `components`, `tool_bytes`, `validate_ms`, `describe_ok` |
| M3 | A2UI | The current A2UI version's messages (official spec) render through the same catalog: the standard components mapped onto ours, the data model bound, a surface created, updated and deleted; a button's action goes back to the agent as the spec's client event. Proof: ≥ 3 sample streams copied from the official A2UI repo (tests/fixtures/a2ui/, SOURCE.md naming each raw URL and commit; the checker compares them with upstream when online) render with no refusal (tests/test_a2ui.mojo); GTK and web screenshots of one; a data-model update changes a bound text on screen; the click's event validates against the official client-to-server JSON schema (stored beside the fixtures) |
| M4 | Threads that last | `AgentChat` keeps threads in SQLite (one file in the app's data folder): new, list, switch, delete; messages, shared state and generated screens come back after the app restarts; the thread id rides in RunAgentInput. Proof: tests/test_agent_threads.mojo; on GTK and the web host: two threads made, the app quit and relaunched, both listed, the opened thread's transcript (read from the running app) identical to before; screenshots |
| M5 | Five-minute start | docs/quickstart.md and `examples/agentstart` (≤ 25 lines of app code): the doc's commands, followed literally in a fresh checkout of this branch (with the shared pixi environment), build and run an agent chat against the scripted agent with a generated card on screen in ≤ 5 minutes wall clock; the doc's code block is the example's code. Proof: scripts/quickstart_time.py, timed by the checker |
| M6 | Ship | the component matrix current; lints; the M0 tests still pass; docs/agui.md has an honest CopilotKit 2.0 comparison (where we win, where we lose); a reviewer from the other family (Neon, `second-opinion` skill) gives PASS, recorded in docs/goals/106-review.md (`Verdict: PASS`) |

## Done means
`scripts/check 106` PASS for M0–M6 (a BLOCKED says exactly what is missing), docs/goals/106-report.md with numbers and
screenshots, an EXPERIMENTS.md entry. Committed after each passing milestone. Not merged to main and not pushed: the owner is
submitting from main this week; they merge when they choose.

## Out of bounds
main and every other worktree (the owner works on the submission there; `../mojo-ui-apple-test` is frozen); pushing; pip
(pixi only); deploying; secrets; lowering a proof, skipping or deleting a test; web calls except fetching the A2UI spec,
schemas and samples (copied in, with their source). MCP Apps are out (they are HTML in an iframe; a native host would need a
web view: parked, D-10602).

## Assumptions (instead of asking)
- "This good or better" = CopilotKit 2.0's generative UI and DX, judged on what they shipped, not on React-specific packaging.
- A2UI version: whichever the official repo marks current on 2026-12-07 (research picks it; logged as a decision).
- Composed components come first because they reach every host with no per-host code; drawn components reach GTK and web in
  this goal, Mac unverified (the owner's Mac is not part of an unattended run).
- Budget: 150 turns, as far as it gets, reported honestly.
