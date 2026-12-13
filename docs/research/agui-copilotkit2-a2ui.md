# A2UI 1.0, CopilotKit 2.0 generative UI, threads, MCP Apps

Research for goal 106 (AG-UI). Read 2026-12-07 from primary sources only: the A2UI repo
(`github.com/google/A2UI`, which now redirects to `a2ui-project/a2ui`), the CopilotKit source on
branch `2.0.0` (head `1fcd2d0`, 2026-11-23; npm `next` = `2.0.0-rc.68`), the AG-UI repo and docs,
and the MCP Apps spec (`modelcontextprotocol/ext-apps`). Line refs are to those trees.
"Unverified" marks anything I could not confirm in source.

## 0. Headlines

- **A2UI current = v1.0** (stable; "previously known as 0.10"). v0.9.1 / v0.9 = previous, v0.8 = deprecated
  ([versions.json](https://raw.githubusercontent.com/google/A2UI/main/specification/versions.json)).
  Messages: `createSurface`, `updateComponents`, `updateDataModel`, `deleteSurface`, plus new RPC
  `callRendererFunction` / `agentFunctionResponse` (agent to renderer) and `action`, `callAgentFunction`,
  `rendererFunctionResponse`, `error` (renderer to agent). Bindings are `{"@path": ...}` and `{"@call": ...}`.
- **The v1.0 spec is still moving.** CopilotKit pins revision `cbaa5ee` (2026-10-17). In that revision the
  component envelope keys are `accessibility`, `checks`, `catalogId`. On `main` today they are
  `@accessibility`, `@checks`, `@catalogId`, `@metadata`. **A renderer should accept both spellings.**
- **CopilotKit 2.0 carries A2UI as AG-UI `ACTIVITY_SNAPSHOT` / `ACTIVITY_DELTA`** with
  `activityType: "generative-ui-surface"`. One activity message per surface (`messageId: "genui:<surfaceId>"`).
  The model writes the operations through a `render_ui` tool call (the "tool" transport, the default) or in
  ```` ```a2ui ```` fences inside its text (the "markdown" transport).
- **No lazy catalog retrieval exists in the 2.0 source.** The whole catalog goes in every run, inline. Prompt
  size is kept down by: compact schema notations, hoisting props shared by many components, rule blocks
  that only appear when they apply, hiding bound props and matched events from the model, per-target
  component limits, `omit`, and `includeCatalog: false`. The phrase "component catalogs of any size" is
  **unverified**: I found it in no source or doc.
- **MCP Apps = HTML in a sandboxed iframe, and nothing else for now.** `mimeType` must be
  `text/html;profile=mcp-app`; other types are reserved. A native renderer needs a web view. The native
  route is the new **A2UI MCP extension** (`a2ui://` resources, `application/a2ui+json`, added 2026-12-07).

## 1. A2UI v1.0

Spec: [a2ui_protocol.md](https://github.com/google/A2UI/blob/main/specification/v1_0/docs/a2ui_protocol.md),
[evolution_guide.md](https://github.com/google/A2UI/blob/main/specification/v1_0/docs/evolution_guide.md) (v0.9 to v1.0).

### 1.1 Official JSON schemas (raw)
Base: `https://raw.githubusercontent.com/google/A2UI/main/specification/v1_0/json/`
- `agent_to_renderer.json`: the envelope. Every message has exactly one of the 6 keys above, plus `"version":"1.0"`
- `renderer_to_agent.json`: `action` | `callAgentFunction` | `rendererFunctionResponse` | `error`
- `common_types.json`: `DynamicString/Number/Boolean/StringList`, `DataBinding`, `FunctionCall`, `ChildList`, `ComponentId`, `AccessibilityAttributes`, `CheckRule`, `Surface`
- `catalog_definition.json`: the catalog format (`catalogId` is required; also `protocolVersion`, `instructions`, `components{}`, `functions{}`)
- `renderer_capabilities.json`, `agent_capabilities.json`, `renderer_data_model.json`, plus `*_list.json` wrappers
- Basic catalog: `https://raw.githubusercontent.com/google/A2UI/main/catalogs/basic/v1/catalog.json`
  (`catalogId` = `$id` = `https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json`)
- Validation: the envelope refers to `catalog.json#/$defs/anyComponent`. Point `catalog.json` at the basic
  catalog or at your own one. Child refs **must** use `$ref: common_types.json#/$defs/ComponentId` / `ChildList`,
  or validators treat them as plain strings.

### 1.2 Agent-to-renderer messages
```json
{"version":"1.0","createSurface":{"surfaceId":"user_profile_card",
  "catalogId":"https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json",
  "sendDataModel":true,
  "components":[{"id":"root","component":"Column","children":["user_name"]},
                {"id":"user_name","component":"Text","text":{"@path":"/name"}}],
  "dataModel":{"name":"John Doe"}}}
{"version":"1.0","updateComponents":{"surfaceId":"user_profile_card","components":[{"id":"user_title","component":"Text","text":"Engineer"}]}}
{"version":"1.0","updateDataModel":{"surfaceId":"user_profile_card","path":"/user/name","value":"Jane Doe"}}
{"version":"1.0","deleteSurface":{"surfaceId":"user_profile_card"}}
{"version":"1.0","callRendererFunction":{"functionCallId":"f1","surfaceId":"s1",
  "callFunction":{"@call":"getScreenResolution","catalogId":"<id>","args":{"screenIndex":0}}}}
{"version":"1.0","agentFunctionResponse":{"functionCallId":"f9","value":{"valid":true}}}
```
Rules (protocol doc §createSurface to §deleteSurface):
- `createSurface` makes an implicit `Surface` container whose `child` is `"root"`. Exactly one component must
  have `id:"root"`. Creating a surface id twice without deleting it first is `INTEGRITY_ERROR`. `surfaceId` and
  `catalogId` are fixed once created. v1.0 can send the tree and the data inline; `dataModel` is applied first.
  `theme` is **removed** in v1.0 (a `createSurface` with `theme` is invalid).
- `updateComponents` upserts a flat list. Missing refs render as placeholders. Nothing shows until `root` exists.
- `updateDataModel`: `path` is a JSON Pointer (default `/`). `value` replaces what is there. `value:null` deletes the key.
- `sendDataModel:true`: the renderer attaches the whole data model to the metadata of every message it sends to the agent.
- Each `callRendererFunction` must get a `rendererFunctionResponse` (`value` or `error`). The catalog's
  `allowedCallers` (`rendererOnly` is the default, `agentOnly`, `rendererOrAgent`) and `requiresUserActivation`
  are enforced by the renderer.

### 1.3 Component model (adjacency list)
A component is `{"id", "component", ...props, "@catalogId"?, "@accessibility"?, "@metadata"?, "@checks"?}`.
Ids follow UAX #31 identifier rules: `user_card` is valid, `user-card` is not. The tree is rebuilt from a
`Map<id, component>`.
- Single child: `"child":"id"` (`ComponentId`). Lists: `"children":["a","b"]`, or a template
  `"children":{"componentId":"row_tpl","path":"/items"}`.
- Inside a template, relative paths (`"name"`) resolve against the item. `{"@call":"@index"}` gives the item's position.
- Catalog composition rules: `allowedParents` / `allowedChildren` (errors `UNALLOWED_PARENT` / `UNALLOWED_CHILD`).

### 1.4 Data binding and functions
- A `Dynamic*` value is a literal, `{"@path":"/json/pointer"}`, or `{"@call":"fn","args":{...},"catalogId"?}`.
  (v0.9 used `{"path":...}`. v0.8 used `literalString` / `explicitList` adjacency, now gone.)
- Two-way binding: an input's `value` bound with `@path` writes the user's input back to that path.
- `@`-keys are reserved. Write `@@x` for a literal key `@x`. Plain `"path"` / `"call"` keys are literals in v1.0.
- Basic functions: `required regex length numeric email formatString formatNumber formatCurrency formatDate
  pluralize openUrl and or not` + system `@index`. `formatString` interpolates `${/path}` and `${fn(arg: /p)}`.
- Checks: `"@checks":[{"condition":{"@call":"email","args":{"value":{"@path":"/email"}}},"message":"..."}]`.

### 1.5 Basic catalog v1 (component: props; * = required)
| Component | Props |
|---|---|
| Text | text*(DynamicString), variant(caption, body) |
| Image | url*, description, fit(contain, cover, fill, none, scaleDown), variant(icon, avatar, smallFeature, mediumFeature, largeFeature, header) |
| Icon | name* |
| Video | url*, posterUrl |
| AudioPlayer | url*, description |
| Row / Column | children*(ChildList), justify(start, center, end, spaceBetween, spaceAround, spaceEvenly, stretch), align(start, center, end, stretch) |
| List | children*, direction(vertical, horizontal), align |
| Card | child* |
| Tabs | tabs*: [{title, child}] |
| Modal | trigger*(child), content*(child) |
| Divider | axis(horizontal, vertical) |
| Button | child*, action*, variant(default, primary, borderless) |
| TextField | label*, value*, placeholder, variant(shortText, longText, number, obscured) |
| CheckBox | label*, value*(DynamicBoolean) |
| ChoicePicker | options*[{label, value}], value*(DynamicStringList), label, variant(mutuallyExclusive, multipleSelection), displayStyle(checkbox, chips), filterable |
| Slider | value*(DynamicNumber), max*, min, steps, label |
| DateTimeInput | value*, enableDate, enableTime, min, max, label |
Every component also takes `weight` (flex grow). Text supports simple Markdown (`"# Title"`).

### 1.6 User actions back to the agent
In the component:
`"action":{"event":{"name":"submit_form","userMessage":"Submitted order #123","context":{"itemId":"123","email":{"@path":"/form/email"}}}}`
or a local call: `"action":{"functionCall":{"@call":"openUrl","args":{"url":{"@path":"/url"}}}}`.
The renderer resolves the bindings and sends:
```json
{"version":"1.0","action":{"name":"submitForm","surfaceId":"contact_form_1","sourceComponentId":"submit_button",
  "timestamp":"2026-06-02T08:57:23Z","userMessage":"Submitted contact form","context":{"isSubscribed":true}}}
```
A function the renderer can't run locally is sent as `callAgentFunction` (with the resolved `catalogId`); the
agent answers with `agentFunctionResponse`. Errors go back as `{"version":"1.0","error":{"code","message","surfaceId"|"functionCallId"}}`.

### 1.7 Catalog negotiation
- `catalogId` is an opaque string, conventionally a URI; it need not resolve to anything.
- Renderer to agent (`renderer_capabilities.json`, sent in transport metadata):
  `{"1.0":{"supportedCatalogIds":["..."],"inlineCatalogs":[<catalog_definition>]}}`.
  Send `inlineCatalogs` only if the agent advertises `{"1.0":{"acceptsInlineCatalogs":true}}`.
- Agent capabilities: `{"1.0":{"supportedCatalogIds":[...],"acceptsInlineCatalogs":bool}}`.
- Resolution: the component's `@catalogId`, then the surface's `catalogId`, else an error. There is **no fallback**
  to the advertised list. Several catalogs can be mixed in one surface if they share a spec version.
- A catalog may carry `instructions` (Markdown design rules for the LLM).

### 1.8 Test fixtures (raw)
- v1.0 contact form JSONL (4 lines, create/update/data/delete):
  https://raw.githubusercontent.com/google/A2UI/main/specification/v1_0/test/cases/contact_form_example.jsonl
- v1.0 basic-catalog gallery examples (`{name, description, messages:[...]}`), e.g.
  https://raw.githubusercontent.com/google/A2UI/main/catalogs/basic/v1/examples/child-list-template.json ,
  https://raw.githubusercontent.com/google/A2UI/main/catalogs/basic/v1/examples/incremental-dashboard.json ,
  https://raw.githubusercontent.com/google/A2UI/main/catalogs/basic/v1/examples/login-form.json
  (about 45 more in the same folder).
- Schema-conformance cases: `specification/v1_0/test/cases/*.json` (button_checks, tabs_checks,
  renderer_messages, composition_constraints, dynamic_value_validation...) and `test/testing_catalog.json`.
- v0.9 version of the contact form (for a back-compat path):
  https://raw.githubusercontent.com/google/A2UI/main/specification/v0_9/test/cases/contact_form_example.jsonl
- Real LLM markdown-transport output, recorded by CopilotKit:
  https://raw.githubusercontent.com/CopilotKit/CopilotKit/2.0.0/packages/core/src/__tests__/fixtures/a2ui-markdown/lg1.txt (also lg2, lg3, bi1, bi2).

## 2. How A2UI travels over AG-UI in CopilotKit 2.0

The A2UI spec names AG-UI as "the standard transport binding" but defines **no event mapping**. Neither does
docs.ag-ui.com/concepts/generative-ui-specs. The mapping below is CopilotKit's own.

**Client to server.** Each run sends the catalog in `RunAgentInput.forwardedProps.copilotkit.ui`, shaped as A2UI renderer
capabilities (`packages/core/src/generative-ui/manifest.ts`, `buildGenerativeUIEnvelope`):
```json
{"1.0":{"supportedCatalogIds":["acme/shop@1","copilotkit/standard@1"],
  "inlineCatalogs":[{"catalogId":"acme/shop@1","protocolVersion":"1.0","components":{...},"functions":{...}}]},
 "metadata":{"extensions":{"copilotkit_format":"...","copilotkit_transport":"tool",
   "copilotkit_targets":[{"id":"chat","kind":"chat"}],"copilotkit_surfaces":{...},
   "copilotkit_contextSent":false,"copilotkit_action":{"version":"1.0","action":{...}}}}}
```
**Server.** `GenerativeUIMiddleware` (`packages/runtime/src/runtime/generative-ui/generative-ui-middleware.ts`) adds
a `render_ui` tool `{target: enum(targets), operations: object[]}` and a context entry ("Generative UI guide",
built by `buildGenerativeUIPrompt`, `packages/shared/src/generative-ui/prompt.ts`). It parses the streamed
`TOOL_CALL_ARGS`, validates each finished operation against the catalog, and emits:
- `ACTIVITY_SNAPSHOT {messageId:"genui:<surfaceId>", activityType:"generative-ui-surface", replace:true,
  content:{surfaceId, target, catalogId, operations:[op], status:"streaming", rejected:[]}}` for a new surface;
- `ACTIVITY_DELTA {messageId, activityType, patch:[{"op":"add","path":"/operations/-","value":op}]}` for each later
  operation. Rejected ones go to `/rejected/-`, and at the end `{"op":"replace","path":"/status","value":"ready"}`;
- `activityType:"generative-ui-function-call"` snapshots (`genui-fn:<id>`) for `callRendererFunction`. This is
  **off in 2.0**: `GENERATIVE_UI_AGENT_FUNCTION_CALLS = false` in `shared/src/generative-ui/types.ts`;
- a synthetic `TOOL_CALL_RESULT` reporting applied and rejected counts to the model.

Constants: `shared/src/generative-ui/types.ts` (`A2UI_VERSION="1.0"`, `GENERATIVE_UI_RENDER_TOOL="render_ui"`,
`GENERATIVE_UI_CHAT_TARGET="chat"`). AG-UI drops activity messages from `RunAgentInput` (docs.ag-ui.com/concepts/events),
so surfaces never return to the model as messages. The model sees them as `copilotkit_surfaces` in the guide
("Existing surfaces", user values capped at 500 chars, rejected ops).

**Markdown transport.** The agent writes ```` ```a2ui ```` (or ```` ```a2ui target=<id> ````) fences with one
JSON operation per line. The client parses them (`packages/core/src/a2ui-markdown/fence-parser.ts`,
`core/src/generative-ui/markdown-source.ts`). No server validation.

**User actions.** A `{event}` action becomes (a) a visible **user message** whose text is
`userMessage` or the button label or the humanized name, followed by `key: value` lines
(`core/src/generative-ui/action-message.ts`, `buildActionMessageText`), and (b) the A2UI `action` message in
`forwardedProps.copilotkit.ui.metadata.extensions.copilotkit_action` (`react-core/src/generative-ui/use-generative-ui-root.ts`).

**Legacy v0.9 / agent-side path.** `@ag-ui/a2ui-middleware` (ag-ui repo `middlewares/a2ui-middleware`) uses
`activityType:"a2ui-surface"`, `messageId:"a2ui-surface-<key>"`, content `{a2ui_operations:[...]}` plus lifecycle
`status: building|retrying|failed`. The agent tool is `render_a2ui`, and actions arrive in
`forwardedProps.a2uiAction.userAction`. CopilotKit 2.0 upgrades these to its own format
(`runtime/.../a2ui-v09-operations.ts`) and downgrades clicks (`a2ui-v09-actions.ts`) when
`generativeUI.a2uiVersion` is `"0.9"`.

## 3. CopilotKit 2.0 generative UI APIs

Entry point `@copilotkit/react-core/generative-ui` (`packages/react-core/src/generative-ui/index.ts`). The core logic
has no framework code (`packages/shared/src/generative-ui/`); Angular, Vue and React Native wrap the same core.
- `createGenerativeUI({ id, extends?, state?, functions?, overrides?, components })`: the catalog
  (`react-core/src/generative-ui/catalog.ts`). It is marked "Experimental". Each component is
  `{ component, description, props: z.object(...) /* any Standard Schema with JSON Schema */,
  slots?: { children: "multiple", header: "single" }, bind?: { prop: (state, props) => v },
  writable?: ["value"] /* adds a setValue prop */, parameterOrder? }`. Event props bind to the function with the same
  name (`onAddToCart` becomes `addToCart`). `standardUI.omit([...])` drops components; `extends: [standardUI, cartUI]` merges catalogs.
- Hooks and components: `useGenerativeUIState`, `useGenerativeUIFunction`, `useGenerativeUIRuntime`,
  `useGenerativeUIAccessibility`, `<GenerativeUISurface>` (an inline, named target in the page), `<MarkdownSurfaces>`,
  `DefaultGenerativeUIChatCard`, `child()/childList()` refs, `exportA2UICatalog()` (writes an A2UI catalog JSON),
  `standardUI` (id `copilotkit/standard@1`).
- Provider: `<CopilotKitProvider generativeUI={{ ui, transport?: "tool"|"markdown", agentIds?, includeCatalog?, sendContext? }}>`.
  Runtime option: `new CopilotKitRuntime({ generativeUI: true | false | { agents:[...], a2uiVersion } })`.
  Docs: `showcase/shell-docs/src/content/docs/generative-ui/components/{catalogs,transports,markdown-mode,standard-catalog,from-a2ui,surfaces}.mdx`.
- Standard catalog (`shared/src/generative-ui/standard/*.ts`), 69 components. Layout: Box Card Carousel(+Item,
  MediaItem) Column Divider Flow(+Item) Grid(+Item) Row Spacer Tabs. Text: Badge Blockquote Bold Caption Code Italic Label
  Link Markdown Math ShimmerText Strikethrough Text Title Tooltip Underline. Inputs: Button CheckBox ChoicePicker
  DateTimeInput Form Pressable Radio RadioGroup SegmentedControl Select Slider TextArea TextField. Feedback: FlashcardFlip
  Modal Popover(+Content, Trigger) PulseIndicator. Data: Chart List ListItem Map Table(+Cell, Row, Section).
  Media: AudioPlayer Favicon HtmlView Icon Image Svg Video. Composites: Citation EntityCard FollowUp ImageGrid LinkCard.
  Extra functions: `calc` (an expression language) and `series` (builds lists).
  Note: its Button uses `onClick:{event|functionCall}`, **not** the basic catalog's `action`.
- **How they keep the prompt small** (all in `packages/shared/src/generative-ui/`):
  - `prompt-spec.ts` `GenerativeUISchemaSettings.notation`: `compact` | `json-schema` | `ts-signature` | `lines`
    ("one line per prop, bare enums, common props once: the fewest tokens");
  - `compact-schema.ts`: props that appear verbatim in at least 8 components are hoisted once as `commonProps`
    (`COMMON_PROP_MIN_COMPONENTS = 8`); objects deeper than 2 levels collapse to `object`;
  - `selectPromptItems`: rule blocks for events, functions, templates and checks are included only when the catalog uses them;
  - bound props and matched events are hidden from the model (catalog.ts doc comment);
  - targets can limit which components they allow; `includeCatalog:false` (markdown) for a backend that
    already has the schemas.
  - **Not found:** a "describe component" tool, retrieval, or names-only listing. So the cost per run grows
    roughly linearly with catalog size (my inference, not a measured number). **Opening for us:** names and
    descriptions in the prompt, plus a `describe_components(names[])` tool or retrieval.

## 4. Threads in 2.0
- `useThreads({ agentId, includeArchived?, limit? })` returns `{threads, isLoading, error, hasMoreThreads, fetchMoreThreads,
  refetchThreads, startNewThread, renameThread, archiveThread, unarchiveThread, deleteThread}`
  (`react-core/src/hooks/use-threads.tsx`). It is documented as **CopilotKit Intelligence** (their hosted platform),
  with a realtime WebSocket list. The current thread now comes from `useCopilotChatConfiguration()`.
  There is also a prebuilt threads drawer (`core/src/chat/threads-drawer.ts`).
- Runtime routes (`runtime/src/runtime/core/fetch-handler.ts`): `agent/run|connect|stop`, `threads/list|subscribe|update|
  archive|messages|events|state|clear`.
- Storage = `AgentRunner` (`runtime/src/runtime/runner/agent-runner.ts`: abstract `run/connect/isRunning/stop`).
  Implementations: `InMemoryAgentRunner`, `SqliteAgentRunner` (`packages/sqlite-runner`, tables `agent_runs`, `run_state`,
  `thread_owners`), and an Intelligence runner. A `LocalThreadEndpointRunner` adds `listThreads`, `getThreadMessages`, `getThreadEvents`,
  `getThreadState`, `clearThreads`, with per-owner scoping (`isThreadAccessible`).
- **Resume** = `agent/connect`, which replays the thread's stored events. Surfaces live in the event log as activity
  events, so a reopened thread rebuilds its UI. (Inference from `getThreadEvents` and connect; I did not run it end to end.)

## 5. MCP Apps (SEP-1865, `io.modelcontextprotocol/ui`)
Spec: https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx (stable) and
`specification/draft/apps.mdx`. SDK release v2.1.0 (2026-11-10).
- A tool links to a resource via `_meta.ui.resourceUri: "ui://..."` and `visibility: ["model","app"]`. The resource is
  `{uri:"ui://...", mimeType:"text/html;profile=mcp-app", text|blob, _meta.ui:{csp:{connectDomains, resourceDomains,
  frameDomains, baseUriDomains}, permissions, domain, prefersBorder}}`. **HTML5 only**; other mime types are "reserved for future extensions".
- A host must:
  - advertise `capabilities.extensions["io.modelcontextprotocol/ui"].mimeTypes`;
  - read the resource;
  - render it in a sandboxed iframe (web hosts: a double iframe with a sandbox proxy on another origin;
    `sandbox-proxy-ready` / `sandbox-resource-ready`);
  - enforce the CSP (restrictive default if none is declared);
  - speak JSON-RPC 2.0 over `postMessage` as an MCP-like server: `ui/initialize` (returns host context: theme,
    CSS variables, display modes, `platform: web|desktop|mobile`), then `ui/notifications/initialized`, then
    `tool-input-partial`*, `tool-input`, `tool-result` | `tool-cancelled`;
  - proxy `tools/call`, `resources/read`, `notifications/message`, `ping`;
  - handle `ui/open-link`, `ui/message`, `ui/request-display-mode`, `ui/update-model-context`, `size-changed`,
    `host-context-changed`, `ui/resource-teardown`.
  Desktop and native hosts may skip the proxy but still render "in an iframe", which for us means an embedded web view.
- CopilotKit: `@ag-ui/mcp-apps-middleware` 0.1.1 emits activities `activityType:"mcp-apps"` with content
  `{result: CallToolResult, resourceUri, serverHash, serverId?, toolInput?}` (`packages/mcp-apps-renderer/src/content-schema.ts`,
  `constants.ts`). `@copilotkit/mcp-apps-renderer` is a host with no framework code (`sandbox.ts`, `session.ts`).
- **A native alternative:** the [A2UI MCP extension v1.0](https://github.com/google/A2UI/blob/main/specification/v1_0/extensions/mcp/docs/a2ui_extension_specification.md)
  (2026-12-07). The server exposes `a2ui://` layout templates (`createSurface` + `updateComponents`) as resources. A tool links to one via
  `_meta["org.a2ui/ui"].resourceUri`, and its results carry `updateDataModel` as an `EmbeddedResource`
  (`mimeType:"application/a2ui+json"`) with a text fallback. Surfaces call server tools via `callMcpTool` (catalog
  `catalogs/mcp/v1/catalog.json`). This renders natively, with no web view.

## 6. What this means for our native renderer
1. Speak A2UI v1.0 (`@path`/`@call`), accept the old envelope keys without `@` (CopilotKit), and keep a v0.9 adapter.
2. Consume `ACTIVITY_SNAPSHOT/DELTA` for `generative-ui-surface` **and** `a2ui-surface`. Ops are appended through JSON Patch `/operations/-`.
3. Send actions both ways: as a visible user message plus `copilotkit_action`, or `a2uiAction.userAction` for v0.9 stacks.
4. Do better than CopilotKit on big catalogs (names-only prompt plus a describe tool) and on agent-callable renderer
   functions (switched off in their 2.0).
5. MCP Apps need a web view. Prefer the A2UI MCP extension for native.
