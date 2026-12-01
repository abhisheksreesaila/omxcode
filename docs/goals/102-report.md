# Goal 102 report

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
