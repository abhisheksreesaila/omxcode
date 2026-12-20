# Goal 102 report: Personal Note is an MCP server and a command line, from its action registry (2026-11-30)

Branch `goal-102` from origin/main 5f391cc6. Checks `scripts/check 102` (docs/goals/102-check.py). Decisions D-12003–D-12010. Reviews: Carbon (design, D-12003); Neon ×3 (NEEDS WORK, NEEDS WORK, PASS).

## What was built

- **`mojoui/mcp.mojo`** (framework): MCP over stdio from any app's registry: tools (from `Action`s a windowless transport can
  do), resources (an optional provider), the JSON-RPC errors; friendly client labels ("claude-code" → "Claude Code").
- **`mojoui/actioncli.mojo`** (framework): `<app> tools` and `<app> do <tool> key=value … | --json … [--out json]`, exit codes
  0 / 1 refused / 2 malformed / 64 usage, reasons on stderr.
- **`App.command_line(args)`** (framework): both hosts ask it before any GTK or AppKit start; an exit code ends the process.
  `Action.needs_app()` / `Action.headless()` mark what only the window can do.
- **`examples/pnote/pnservice.mojo`**: 13 tools straight on the notes file (status, notebooks, list/read/add/append/write/
  rename/icon/move/delete notes, search) plus `note:///<id>` resources. Secure notes: titles only. Writes are agent edits
  (Show/Undo in the window); `write_note` refuses a stale revision; `delete_note` needs the exact title. The window performs
  the new tools through it too, so Shortcuts has all 16 actions (Intents.swift regenerated).
- **`pnote --mcp [--database p]`, `pnote tools`, `pnote do …`**, and **Settings → Plugins** (no longer a placeholder): the
  AI assistants switch (off: `--mcp` exits 3 in words), copy buttons for Claude Code (`claude mcp add personal-note -- …`)
  and Claude Desktop (its JSON), the path shell-quoted (a Mac app's path has a space).
- Carbon's second opinion replaced the first design (a socket into the running window) with this one (D-12003).

## Results

| Milestone | Linux | Mac |
|---|---|---|
| M1 Protocol | PASS: test_mcp; the MCP Inspector lists and calls mcp_demo | (no Node on the Mac) |
| M2 Service | PASS: test_pnservice; the window's new tools; goal 101's M2 (Siri/Shortcuts calls, Show/Undo) | PASS: goal 101's M2 on AppKit |
| M3 Headless | PASS: no display, Inspector + stdio client, 13 tools, resources, errors; off → exit 3; live: an MCP append on the open page offered and undone | PASS: over SSH, no window, the Mac's own Python as client; off → exit 3 |
| M4 Real client | PASS: Claude Code (Sonnet 5.5) found the note, appended, filed it in Launch plan; edit by "Claude Code via MCP" | M3's client (no Node or Claude Code on the Mac; no system-wide installs) |
| M5 Command line | PASS | (same binary; M3 used `do` to seed) |
| M6 Settings | PASS: build/g102/m6-plugins.png; both copied setups checked | PASS: one run, both copies (different texts) then Off, tapped by name; found and fixed a real AppKit exception (D-12010) |
| GUARD | PASS: lint 0 new; typing, 5 rounds, no row worse than 3 % | FAIL by the rule on 0.1 ms steps (two runs: 5 rounds, then 7; the flagged rows differ but the page row's +0.1 ms repeats); the owner rules |


## GUARD (final code, 3ba098d9 vs origin/main 5f391cc6)

**Linux** (Xvfb, CPU drawing; another project holds the GPU), median of 5 alternated: no row worse than 3 %.
- 600: p95 54.7 → 54.2, max 54.9 → 54.6, lat_p95 54.8 → 54.5, lat_max 66.6 → 66.5
- 600 not warmed: p95 54.0 → 54.2, max 55.3 → 54.4, lat_p95 54.2 → 54.4, lat_max 66.3 → 66.0
- stress: p95 678.7 → 677.8, max 859.2 → 680.2, lat_p95 679.5 → 678.2, lat_max 859.4 → 685.8
- stress not warmed: p95 677.6 → 678.2, max 681.9 → 679.5, lat_p95 679.0 → 679.1, lat_max 684.0 → 698.1
- page 20,000 chars: p95 78.9 → 80.9, max 83.1 → 83.5, lat_p95 79.1 → 81.1, lat_max 105.6 → 105.6

**Mac** (M4, idle > 10 min each round), median of the 5 rounds that finished (round 6's report was lost to an scp drop: "scp: Connection closed"):
- 600: lat_p95 1.8 → 1.2, lat_code_p95 1.8 → 0.7, gap_p95 2.2 → 2.3, gap_max 9.2 → 9.4
- 600 not warmed: lat_p95 1.2 → 1.1, lat_code_p95 0.7 → 0.6, gap_p95 2.4 → 2.2, gap_max 10.1 → 9.6
- stress: lat_p95 1.6 → 1.5, lat_code_p95 1.4 → 0.8, gap_p95 2.8 → 2.8, gap_max 10.2 → 9.5
- stress not warmed: lat_p95 1.2 → 1.2, lat_code_p95 0.6 → 0.6, gap_p95 2.7 → 2.6, gap_max 8.7 → 9.8
- page 20,000 chars: lat_p95 1.9 → 1.9, lat_code_p95 0.9 → 1.0, gap_p95 3.7 → 3.7, gap_max 11.6 → 9.8

Past 3 %: 600 gap_p95 +0.1 ms, page lat_code +0.1 ms (the step the owner accepted for goal 101, D-12002), stress-not-warmed gap_max
+1.1 ms (one frame of 80). Goal 102 adds nothing to the typing path (MCP runs in its own process; the window's new work runs only
when another program writes the notes file).

**Mac, rerun: all 7 rounds** (FAIL by the rule): 600: lat_p95 1.3 → 1.4, lat_code_p95 0.6 → 0.7, gap_max 9.5 → 9.5 | 600 not warmed:
lat_p95 1.5 → 1.4, lat_code_p95 0.6 → 0.7, gap_max 9.8 → 8.1 | stress: lat_p95 2.1 → 1.5, lat_code_p95 2.1 → 0.8, gap_max 10.4 → 9.4 |
stress not warmed: lat_p95 1.6 → 1.5, lat_code_p95 0.8 → 0.7, gap_p95 2.7 → 2.8 | page 20,000 chars: lat_p95 1.8 → 1.9, lat_code_p95
0.9 → 1.0, gap_max 11.2 → 11.5. Every flagged step is one 0.1 ms step (the measurement's resolution), and which rows flag changes
between the two runs (600's code time went 1.8 → 0.7 in the first and 0.6 → 0.7 in the second); only the page row's +0.1 ms repeats,
as it did in goal 101 (D-12002). The stress row is faster in both. The owner accepted it (D-12011): "its ok. we keep iterating while the app is built."

## M1 notes (protocol, 2026-11-30)

- `mojoui/mcp.mojo`: `McpServer.handle(line, performer)` / `handle_with(line, performer, resources)` (one JSON-RPC line in,
  the reply line out, "" for notifications and client responses); traits `ActionPerformer` and `ResourceProvider`
  (`NoResources` offers none, and then no `resources` capability is declared); `serve_stdio(actions, performer[, resources])`.
- Versions: 2025-06-18, 2025-03-26, 2024-11-05 are echoed; anything else gets 2025-06-18. Older versions get no `title`,
  `outputSchema` or `structuredContent` (their specs have none).
- Tools: `Action.headless()` decides (opens_app and needs_app actions are hidden, and calling one is a tool error).
  `outputSchema` is `{"type":"object","additionalProperties":true}` for every JSON action (the registry doesn't declare
  result shapes). A JSON result returns two text blocks (the words, then the JSON) plus `structuredContent` (an object as
  is, a list as `{"items":…}`, a scalar as `{"value":…}`); JSON that doesn't parse is a tool error.
- Errors: -32700 (id null), -32600 (batches, no `jsonrpc`/method, bad id), -32601, -32602 (no name, unknown tool, params not
  an object, resources/read without uri), -32002 resource not found (with `data.uri`).
- Stdio: reads any line length (64 KB reads, split on `\n`, `\r\n` accepted, last unterminated line handled at EOF). fd 1 is
  pointed at stderr for the server's life and replies go to a private dup of the real stdout, so a stray `print()` in an
  app can't corrupt the stream.
- `ActionCall.source` is `"<clientInfo.name> via MCP"` (`McpServer.client` keeps the name). Claude Code sends
  `claude-code`, so the edit row would read "claude-code via MCP": M3 may want a friendlier label map.
- Proof: `tests/test_mcp` passes; the MCP Inspector CLI (`npx @modelcontextprotocol/inspector --cli build/mcp_demo`) lists the tools and
  calls add, list_things, a refused call, resources/list and resources/read; `claude -p --mcp-config … --strict-mcp-config` called
  `add` (answer 5) and `keep_thing`/`list_things`. Claude Code showed the model `structuredContent`, not the text blocks.
