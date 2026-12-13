# CopilotKit 2.0 runner (goal 106 C5 and C6)

Two jobs, one Node server (`server.mjs`):
- **C5**: CopilotKit 2.0's own runtime in front of an AG-UI agent, so omxcode's `AgentChat` talks to CopilotKit's
  runtime code (docs/goals/106/c5.py).
- **C6**: goal 48's race app (bench/copilotkit, CopilotKit 1.84.1) ported to 2.0's packages and API
  (`scripts/agui_bench.py --copilotkit2`).

## Versions (pinned exactly in package.json)
@copilotkit/runtime and @copilotkit/react-core **2.0.0-rc.68** · @ag-ui/client 1.0.5 (what the runtime depends on) ·
@tanstack/ai-openai 1.3.0 (only for the optional Qwen agent) · zod 4.6.7 · React 19.3.1 · Vite 8.3.5 · Node 26.

Why rc.68 and not npm's `next` (2.0.0-rc.69): rc.69 was published on 2026-12-08 at 17:13 UTC, partially: react-core
rc.69 depends on `@copilotkit/web-inspector@2.0.0-rc.69`, which wasn't on npm, so it couldn't be installed. rc.68
(2026-11-20) is complete and is the version goal 106's research read (docs/research/agui-copilotkit2-a2ui.md).
There is no `@copilotkit/react-ui` 2.0: the chat lives in react-core.

## Build and run
    npm ci
    npm run build
    AGUI_URL=http://127.0.0.1:8799/ PORT=5190 npm start     # http://127.0.0.1:5190

Env: `AGUI_URL` (required): the AG-UI agent, served as agent `bench`. `PORT` (default 5190). `GENUI=off`: the runtime's
`generativeUI: false` (the race). `QWEN_URL` (+ `QWEN_MODEL`): also serve agent `qwen`, a `BuiltInAgent` on an
OpenAI-compatible server. `RUN_LOG=1`: one JSON line per agent request (route, agent, HTTP status, SSE events streamed
back, ms). Runtime telemetry is off (`COPILOTKIT_TELEMETRY_DISABLED=true`, `DO_NOT_TRACK=1` unless you set them).

## How the 2.0 runtime serves agents (read from its source, verified by running)
- `new CopilotKitRuntime({ agents: { bench: new HttpAgent({ url }) } })` (`CopilotRuntime` throws
  `CopilotKitRemovedApiError` in 2.0), wrapped by `createCopilotKitRuntimeHandler({ runtime, basePath })` (a Fetch
  handler) and `createCopilotKitNodeHandler` from `@copilotkit/runtime/node` (`copilotRuntimeNodeHttpEndpoint` is a
  removed export).
- Multi-route (the default mode; `runtime/core/fetch-router.ts`): `GET <base>/info`, `POST <base>/agent/<id>/run`,
  `POST <base>/agent/<id>/connect`, `POST <base>/agent/<id>/stop/<threadId>`, `threads/...`. Single-route mode takes
  `{method, params, body}` envelopes at the base path instead.
- **`agent/<id>/run` is plain AG-UI over HTTP**: the body is an AG-UI `RunAgentInput` (`parseRunAgentInput`), the
  answer `text/event-stream` with one `data: <event JSON>` frame per AG-UI event (`@ag-ui/encoder`), keep-alives between.
  Its `RUN_STARTED` also carries the `input`. So any AG-UI client can use the route as its agent URL: omxcode's
  `AgentChat` needs no change, its URL is `http://…/api/copilotkit/agent/bench/run`.
- Per run (`handlers/shared/agent-utils.ts`, `configureAgentForRequest`): when the request's
  `forwardedProps.copilotkit.ui` envelope says `copilotkit_transport: "tool"` (CopilotKit's React client and omxcode's
  `speak_a2ui()` both send it), the runtime adds its `A2UIV09BridgeMiddleware` and `A2UIMiddleware`, and
  `GenerativeUIMiddleware`; the last only acts when the envelope carries an inline catalog with components (it then adds
  its own `render_ui` tool and turns its streamed A2UI operations into `ACTIVITY_SNAPSHOT`/`ACTIVITY_DELTA`). Otherwise
  the agent's events pass through.

## The race app (src/)
- `main.jsx`: `<CopilotKitProvider runtimeUrl="/api/copilotkit" agentId="bench" enableInspector={false}>` and
  `<CopilotChat agentId="bench">` filling the window (styles injected by the provider).
- `RenderUiTool.jsx`: 2.0's `useFrontendTool({ name: "render_ui", parameters: z.object({ ui: … }), handler, render })`;
  `render({ args, status })` gets the partial arguments while they stream.
- `components.jsx`, `app.css`: copied unchanged from bench/copilotkit, so both CopilotKit apps draw the same dashboard.
- The race runs the runtime with `GENUI=off`: with generative UI on, a run whose envelope said transport "tool" would get
  CopilotKit's own `render_ui` (A2UI operations) in place of the app's tool of the same name.
