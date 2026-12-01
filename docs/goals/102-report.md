# Goal 102 report: Personal Note is an MCP server and a command line, from its action registry (2026-11-30)

Branch `goal-102` from origin/main 5f391cc6. Checks `scripts/check 102` (docs/goals/102-check.py). Decisions D-12003–D-12005.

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
| M6 Settings | PASS: build/g102/m6-plugins.png | PASS: Off turned it off (log) |
| GUARD | see below | see below |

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
