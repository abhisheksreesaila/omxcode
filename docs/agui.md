# AG-UI in mojoui (goal 35; goal 48: as good as CopilotKit, and faster)

The public walkthrough, with the gallery and the numbers: [docs/agents.html](agents.html). This file is the reference.
New to omxcode? [quickstart.md](quickstart.md): an agent chat app, with one component of its own, running in five minutes.

AG-UI (https://docs.ag-ui.com) is an open event protocol between an agent backend and a UI. The app POSTs a
`RunAgentInput` (thread, run, messages, state, tools, context); the run comes back as server-sent events. mojoui speaks
it with generic pieces any app can use; `examples/agentchat` (60 lines) only composes them.

| Piece | What it does |
|---|---|
| `mojoui.http` streams | `Request.stream(END)`: each SSE event is its own Event in `update()`, then the end (docs/http.md) |
| `mojoui.jsonpatch` | `JDoc`, a JSON document you can change, and RFC 6902 JSON Patch on it (atomic) |
| `mojoui.agui` | `Agent`: runs the agent, reads every event, keeps the conversation, the shared state and the run's steps, frontend tools, `resume()` for interrupts, `context`; `LocalAgent`: an agent in the app's own process |
| `mojoui.genui` | the catalog (38 components, plus the app's own: `Catalog`) → JSON Schema, the validated "UI from data" renderer, `partial_ui` (a screen still streaming, drawable) |
| `mojoui.partialjson` | `complete()`: JSON still arriving, cut to its last whole value and closed |
| `mojoui.agentui` | `Screens`: an agent's render_ui calls previewed while they stream, shown or refused (told why), their actions answered |
| `mojoui.agentchat` | `AgentChat`: the chat any app drops in (panel, sidebar, popup) with everything below |
| `mojoui.agentapp` | `AgentApp[chat, theme]`: an `AgentChat` as a whole app, the five-minute start ([quickstart.md](quickstart.md), goal 106 M5) |
| `mojoui.datahub`, `mojoui.sheethub` | datasets the app holds that an agent's UI names instead of sending rows (MX frame sheets, the GPU) |

## Goal 48: what a person gets (AgentChat)

```mojo
var chat = AgentChat[SheetHub](url, base=20_000, canvas_base=2000, layout=CHAT_PANEL, title="Assistant")
chat.suggest("Chart a million orders")                        # chips on the welcome screen (the agent's CUSTOM "suggestions" replace them)

**Points** (goal 77): a voice app that shows a card and talks about it sends the CUSTOM event `point` while the audio that names a part plays: `{"type":"CUSTOM","name":"point","value":{"card":"card2","part":"meaning","at_ms":420}}` (`mojoui.pointer.point_event`; `at_ms` = how far into the clause's audio the name is said). A client that plays the audio itself shows the ring at that moment; omx's hosts draw it as a ring on the part tagged `card2.meaning`.
chat.offer(Tool("refund_order", "Refund an order", schema), confirm=True)   # asks the person first
var hub = SheetHub(); hub.add("orders", sheet^); chat.set_hub(hub^)          # datasets: rows stay here
# App: requests() → chat.requests(); update(e) → chat.update(e); view() → chat.view() (or chat.over(content): a popup)
#      draw(c, s) → chat.draw(c, s, palette)
```

- **Streaming words** as Markdown (headings, lists, tables, inline code), code blocks cut out with their own **Copy**; a
  **typing indicator** until the agent says or starts anything; **Send becomes Stop** (cancels the run; "Stopped."
  stays); the list **follows the newest words and lets go** when the reader scrolls up; every message **arrives on a
  spring** (`View.arrive()`: libadwaita's AdwSpringAnimation on GTK, a CSS spring on the web; none under reduced motion).
- **Copy and Regenerate** on replies; an **error card with Retry**; **suggestion chips**.
- **Generative UI while it streams**: render_ui's arguments are drawn as they arrive (`partial_ui`: props not yet whole
  left out, a **Skeleton** where more is coming, a loading card before anything is whole); the final screen replaces the
  preview; each chart redraws only when its own data changed.
- **Tool calls with their stage**: in progress (arguments streaming), executing (complete, no result yet), complete (with
  its result); three or more in a row fold into one card ("Used 3 tools · web_search ×3"). The run's **steps**
  (STEP_STARTED / STEP_FINISHED) are a live progress list.
- **Human in the loop**: a tool offered with `confirm=True` shows a **Confirm** card (what it will do, its arguments,
  Reject / Approve) and runs nothing until answered; the answer is the call's result (`{"decision": "approved" |
  "rejected", "arguments": …}`). An **interrupt** (CUSTOM `interrupt`, or LangGraph's and CopilotKit's `on_interrupt`,
  `{question, options}`) shows a choice card; the pick resumes the run with `forwardedProps {"command": {"resume": pick}}`.
- **Datasets**: a DataGrid or ChartView can name a dataset the app holds (`"dataset": "orders"`, with `group_by`, `value`,
  `combine`, `top` for a chart): the agent sends a few hundred bytes, the app shows a million rows; the chart's numbers are
  MX frame's group-by (0.3 ms on the GPU for 1M rows here), its caption says so. The agent hears of the datasets in each
  run's `context`.
- **An agent in the app's process** (`LocalAgent`): no HTTP, no other language; its events go through the same handler
  (2,004 events in 26 ms here, tests/test_local_agent.mojo).

## The LLM agent in the app's own process (goal 72 M3, mojoui.llmagent)

`LlmAgent` is a `LocalAgent` whose brain is `mojoui.llm` (Qwen3.8-27B through libllama, no server): every reply is AG-UI
events, as the model produces them. The same agent is served over AG-UI's HTTP/SSE transport, so any client can use it.

```mojo
var agent = LlmAgent(Llm("models/Qwen3.8-27B-UD-Q4_K_M.gguf", gpu=1))
agent.add_function(ToolFn("get_time", "The time now.", '{"type":"object","properties":{}}', clock))   # a plain Mojo function
var runner = AppRunner[Shopping](Shopping())          # the app's own buttons, text fields and toggles are tools (D-162)
var events = agent.run_with(input, runner)            # a whole run, blocking: tests, tools
# an app steps it instead: var out = agent.begin(input); then, when the LLM's wake byte arrives: agent.poll(),
# for c in agent.take_calls(): agent.answer(c.id, result), agent.cancel() for barge-in
var served = serve_llm_agent(agent^, runner^, port=8765)     # POST http://127.0.0.1:8765/ (RunAgentInput) -> text/event-stream
```

- **Events** (D-7221): RUN_STARTED, STATE_DELTA (`/agent`: the step and the tools used), TEXT_MESSAGE_START/CONTENT/END
  (words as they stream; tool-call markup is never text; the thinking is dropped), TOOL_CALL_START/ARGS/END/RESULT, RUN_FINISHED
  (or RUN_ERROR). Up to 5 model steps a run: a call's result goes back to the model, which answers or calls again.
- **Tools** (D-7222): the run's frontend tools (`render_ui`: validated by the catalog, the model reads the refusal and
  corrects itself; any other frontend tool ends the run with its call and the client answers in the next), the app's own
  controls named as the agent host names them (the tag, else a slug of the words; the tooltip describes; a call is the
  tap's event; the result says what is on screen now) and plain Mojo functions. `view_tools(view)` is the list; the app
  writes nothing for its buttons to be tools.
- **Conversation** (D-7223): the agent keeps the thread and the prompt cache (sequence 0); a run adds only the messages it
  hasn't seen, so a client that resends everything costs nothing. A second sequence stays free for background work.
- **Barge-in** (D-7225): `cancel()` ends the run with RUN_FINISHED `result {"cancelled": true}` in 11-25 ms; the words
  said stay in the conversation, marked as interrupted. Over HTTP the client closing the connection is the cancel.
- **The endpoint** (D-7224): POST `/` or `/agent`, one run at a time (409 otherwise), loopback and local-only by default
  (403 for a foreign Origin, 415 for a non-JSON body). Proved with the official `ag-ui-protocol` SDK: every event the
  endpoint sends validates with its `Event` models (scripts/agui_llm_check.py).
- **Numbers** (build/g72/agent-bench.json, Qwen3.8-27B Q4_K_M on one RTX 3090, warm prompt cache, median of 3): first
  TEXT_MESSAGE_CONTENT 106-112 ms in the process, 111 ms through the endpoint (the HTTP and SSE hop adds about 5 ms).

## The client

```mojo
var agent = Agent("http://127.0.0.1:8765/", PIECE, END)      # PIECE / END: the app's two messages for the stream
agent.offer(Tool("ask_user", "Ask the user", '{"type":"object",…}'))
agent.say("Hello")                                            # a user message
agent.run(self.http)                                          # POST RunAgentInput, streamed back
# update(): if e.message == PIECE or e.message == END: var what = agent.handle(e)    (EV_TEXT, EV_TOOL_END, EV_STATE…)
for c in agent.pending(): agent.answer(c.id, '{"answer": "blue"}')                  # frontend tool calls
agent.run(self.http)                                          # the answer and the state go with the next run
```

- What's sent fits one budget: a RunAgentInput is at most 6 MB (`mojoui.agui.MAX_INPUT_BYTES`: the state, ≤ 4 MB, plus
  the newest messages that fit; the oldest are left out first and `agent.trimmed` says how many). The agent backend
  (scripts/agui_agent.py) accepts up to 8 MB (`MAX_BODY`), so a long chat is trimmed, never refused with a 413
  (tests/test_agui_agent.py checks the two numbers).
- Events read: RUN_STARTED/FINISHED/ERROR, TEXT_MESSAGE_START/CONTENT/END/CHUNK, TOOL_CALL_START/ARGS/END/CHUNK/RESULT,
  STATE_SNAPSHOT, STATE_DELTA (JSON Patch; a delta that doesn't apply leaves the state as it was: `EV_STATE_REFUSED`,
  `state_error`), MESSAGES_SNAPSHOT, STEP_STARTED/FINISHED, CUSTOM, REASONING_START/MESSAGE_START/CONTENT/END/CHUNK/END
  (the model's thinking: a `reasoning` message, sent back with the next run; AgentChat shows "Thinking…" over its newest
  words, then a folded "Thought", mojoui.disclosure). Chunks follow @ag-ui/client 1.0: only the first names its message or
  call; a chunk without an id goes on the open one; a new id, or the next event of another kind, ends it (a tool call
  sent as chunks is then whole; `agent.closed_call` says the event ended one: answer `pending()` as after EV_TOOL_END).
  Others (REASONING_ENCRYPTED_VALUE, RAW, ACTIVITY_*, SUBAGENT_*) are counted and ignored (tests/test_agui_chunks.mojo).
- Proved by tests/test_agui.mojo against five streams recorded with the official AG-UI Python SDK (`ag-ui-protocol`
  1.0.0; `scripts/agui_agent.py --record`), compared with an independent reading in scripts/check.py, and live against
  the scripted agent, whose received RunAgentInputs validate with the SDK's own models (goal 35 M1).

## The agent backend (scripts/agui_agent.py)

The official SDK's events and `EventEncoder` over HTTP. `--serve --scenario chat|ui|bad|tools` is the scripted,
deterministic agent every check uses; `--serve --live` is a real model (below).

## UI from data (mojoui.genui)

An agent builds UI by calling the frontend tool `render_ui` with `{"ui": node}`; a node is one catalogued component:

```json
{"ui": {"component": "Card", "title": "Signup", "children": [
  {"component": "TextField", "placeholder": "Your name", "bind": "/form/name"},
  {"component": "Toggle", "label": "Subscribe", "bind": "/form/subscribe"},
  {"component": "Button", "label": "Submit", "action": "submit", "style": "prominent"}]}}
```

- The components (goal 48 M0: 36; 38 with Disclosure and Picture, D-4759; each the real mojoui component, one catalog: `mojoui.genui.catalog()`, printed as a
  JSON Schema in docs/genui.schema.json, the tool's parameters; `scripts/genui_schema.py` regenerates it):
  - layout: Card, VStack, HStack, Grid, Tabs, Disclosure (folds; the person opens it), Divider, Spacer
  - words: Text, Paragraph, Markdown, CodeBlock (with Copy), Chip, Alert, Skeleton
  - data: Table, DataGrid, ChartView (bars, line), Sparkline, KpiView, Meter, ProgressBar, Timeline, MapView, Breadcrumbs, Icon, Picture (one the app holds, by name: mojoui.album)
  - inputs: Button, TextField, TextArea, Toggle, Checkbox, Dropdown, Slider, Segmented, Radio, DatePicker
  - asking: Confirm (approve or reject)
- Refused, with a message to the agent (a tool result `{"error": "refused: …"}`): an unknown component (WebFrame,
  Script, "card"…), a bad prop (unknown, wrong type, out of range, missing, an action that isn't one word, a bind that
  isn't a state path), more than 8 levels, more than 200 components or 32 KB.
- Text is text: `<script>` an agent writes is shown as words on every host. No component the agent can name runs code,
  loads a page or draws pixels it brings: a Picture is one the app put in its Album (`chat.set_album`), named; the
  agent hears the names and what each shows in the run's context, and an unknown name, or a link, is refused.
- `bind` reads and edits the shared state at a JSON pointer; `action` reports a word back: the first one is render_ui's
  tool result (`{"action": "submit"}`), and the edited state goes with the run.

### The app's own components (goal 106 M1, D-10601, D-10612..D-10617)

An app adds components to the agent's catalog at run time, two ways, and hands the `Catalog` to the chat:

```mojo
var kit = Catalog()
kit.compose("PriceTag", "a product with its price as a tag",            # composed: catalog components with slots,
    [text("name", 60, True), text("price", 20, True), text("note", 120)],    # no drawing code: every host draws it
    '{"component":"Card","title":"${name}","children":[{"component":"Chip","text":"${price}"},{"component":"Text","text":"${note}"}]}')
kit.add[Gauge]()                     # drawn: struct Gauge(Drawn) with static spec() -> Spec, view(props, canvas, version) -> View, draw(props, surface, palette, font)
chat.set_catalog(kit^)               # render_ui's schema lists them; the chat validates, previews and renders them
```

- `schema(kit)`, `validate(args, kit)`, `partial_ui(args, kit)`, `GenUi(args, …, kit=kit)` and `Screens.kit` all read it;
  without one they are the built-in catalog, unchanged.
- A slot that is exactly `"${p}"` takes the prop's value as sent (a `kids()` prop's components splice into a list);
  `"${p}"` inside text takes its words. A slot whose prop wasn't given drops its key, and the part that then misses a
  required prop isn't shown. Composed templates may hold controls (a Button's action reaches the agent) and the app's
  drawn components.
- Bad props are refused with the component's own reason first (`PriceTag needs "price"`, `Gauge's value must be a number
  from 0 to 100`), then the filled-in tree against the catalog. A bad template, a taken name or a slot naming no prop
  raises when it is registered (it is tried with sample props).
- Each one's view is tagged `own:<Name>` (tests and checkers read its box). Drawn components take no input yet.
- Example: `examples/agentcustom` with the scripted agent's `custom` scenario; proof `tests/test_genui_custom.mojo`,
  `docs/goals/106/gui.py M1`. The in-process `LlmAgent` takes the same catalog: `agent.set_catalog(kit)` (goal 106 M2).

### Catalogs of any size (goal 106 M2, D-10618..D-10622)

CopilotKit 2.0 sends every component's schema with every run (research §3), so its cost grows with the catalog. Ours
doesn't past a point:

- A small catalog goes whole, as before: `ui_schema(kit)` is `schema(kit)` while that is ≤ 48 KB
  (`INLINE_SCHEMA_BYTES`; the built-ins alone are ~40 KB), so the model sees every prop and needs no extra turn.
- Past it, render_ui's parameters are the compact form (`compact_schema(kit)`): the node's shape and the component
  names (up to 12 KB of names, `NAMES_BUDGET`; more are found by a query), and the chat offers a second frontend tool,
  `describe_components`: `{"names": [...]}` (≤ 20) answers those components' JSON Schemas, `{"query": "words"}` the
  best-matching names with their one-line descriptions. `AgentChat.set_catalog` picks the form and offers or withdraws
  the tool; the chat answers each call from the catalog the moment it ends (`Screens.describe`: no server, no model)
  and runs the agent again so it reads the answer (at most 8 a turn). `LlmAgent` answers it inside its own run.
- The catalog is shared by its copies (an `ArcPointer`, copied on write by `compose`/`add`) and indexed by name, so a
  screen's copy is a reference count and validation is one look-up per component, whatever the size.
- An in-process agent's follow-up runs (`AgentChat.run_local`) now stay in the process (before, they went to the URL).

Measured (tests/test_genui_big.mojo, Colab L4 VM, 1,000 own components: 990 composed, 10 drawn, on the 43 built-ins):
the whole schema would be 618,371 bytes; the tools a RunAgentInput carries are 13,853 (render_ui naming 994 of the
1,043 components, plus describe_components). Validating a 200-component UI (16 KB) takes 1.26 ms (median of 31; it was
3.0 ms before refusal text became lazy and templates were parsed once); building its screen (GenUi) 1.6 ms; a catalog
copy 19 ns; registering the 1,000 36 ms. A scripted agent asks describe_components for one component, reads its props
from the answer and renders it: two runs, both through AgentChat's own event handling.

### A2UI v1.0 (goal 106 M3, mojoui.a2ui, D-10623..D-10630)

Agents written for Google's declarative UI format ([A2UI](https://a2ui.org), v1.0, the version the official repo marks
current) drive our screens. `A2ui.apply(message)` takes the agent-to-renderer messages (`createSurface`,
`updateComponents`, `updateDataModel`, `deleteSurface`; `callRendererFunction` is answered with
`INVALID_FUNCTION_CALL`); each surface is translated into render_ui's JSON and goes through **the same catalog,
validator and renderer** as the agent's own UI (`GenUi(…, tagged=True)`), so nothing is drawn the catalog couldn't draw.
In a chat (`AgentChat`): surfaces arrive as AG-UI activities, the way CopilotKit 2.0's runtime sends them
(`ACTIVITY_SNAPSHOT` / `ACTIVITY_DELTA`, activity type `generative-ui-surface`, operations appended at `/operations/-`;
the older `a2ui-surface` with `a2ui_operations` too), and sit in the transcript where they arrived. `chat.speak_a2ui()`
puts CopilotKit's envelope in every run's `forwardedProps.copilotkit.ui` (A2UI renderer capabilities: the basic
catalog's id). A button's action goes back as CopilotKit sends it: a visible user message (its `buildActionMessageText`
words) and the A2UI client event `{"version":"1.0","action":{name, surfaceId, sourceComponentId, timestamp, context}}`
in `forwardedProps.copilotkit.ui.metadata.extensions.copilotkit_action` (plus `forwardedProps.a2uiAction.userAction`
for an `a2ui-surface`, and `a2uiRendererDataModel` for surfaces made with `sendDataModel`).

| Basic catalog | Ours | Notes |
|---|---|---|
| Text | Text / Markdown | `# ` headings → title or headline style; `**`, lists, code, line breaks → Markdown; `caption` → caption |
| Row, Column, List | HStack, VStack | a Row's `justify` (end, center, spaceBetween/Around/Evenly) → Spacers; `align`, `weight` ignored |
| Card | Card | its `child` |
| Tabs | Tabs | up to 8; one tab → its title over its child |
| Modal | Disclosure | titled with the trigger's words: a section that opens in place, not a dialog |
| Divider | Divider | `axis: vertical` stands upright (genui's Divider `axis`; every host draws it); a horizontal one spans its card on GTK |
| Icon | Icon | the 59 Material names → the nearest of the hosts' Lucide icons (some approximate: mail → file-text, volume → mic) |
| Image, Video, AudioPlayer | an Icon and a caption (HStack); an Image becomes a Picture when the app allows fetching | off by default: nothing is fetched and the description shows. `chat.fetch_a2ui_images(max_bytes, cache_dir)` (or `A2ui.allow_images`) fetches http(s) Image URLs off the UI thread (mojoui.webcache), refuses files past the cap (4 MB by default) and decodes them on a thread (mojoui.picture); the app forwards `chat.every()` to poll. Video and audio are never fetched |
| Button | Button | label = the first Text in its child, icon = the first Icon; `primary` → prominent; disabled (greyed, its press sends nothing) while one of its `@checks` fails |
| TextField | TextField / TextArea | `longText` → TextArea; `number` writes a number back; `obscured` isn't hidden (genui has no secure field) |
| CheckBox | Checkbox | |
| ChoicePicker | Radio, Segmented (`chips`), Dropdown (> 8), or Checkboxes (`multipleSelection`) | the value stays A2UI's list of strings |
| Slider | Slider | `steps` → step size |
| DateTimeInput | DatePicker (date) / TextField (time only) | a date edit keeps the value's time part |

Bindings: `{"@path"}` (absolute, or relative inside a template), `{"@call"}` with the basic functions (`formatString`
with nested `${…}`, `formatNumber`, `formatCurrency`, `formatDate` (TR35 tokens, shown as written: no zone
conversion), `pluralize` (English rules), `required`, `email`, `length`, `numeric`, `and`, `or`, `not`, `@index`), child
templates `{componentId, path}` (up to 40 items), two-way inputs (an edit writes the data model and re-renders).
`updateDataModel` replaces at a pointer, adds past a list's end, removes on a missing or null value.
**Checks** (`@checks`, and the older `checks`): on TextField, CheckBox, ChoicePicker, Slider and DateTimeInput the first
failing rule's message shows under the input as a caption in the theme's warn tone (once the input holds a value or was
edited, so an empty form doesn't open on a column of errors); a Button whose checks fail is disabled. Conditions follow
the spec's DynamicBoolean coercion (`"true"` strings, numbers, ValidationResult's `valid`), and `regex` runs the
pattern through vendor/json's I-Regexp engine (a Thompson NFA: no pattern runs long; `^`/`$` anchor it; patterns past
512 bytes or texts past 10,000 fail the check).
**Your own components** (an **inline catalog**): with `chat.set_catalog(catalog)` and an agent that says
`acceptsInlineCatalogs` (`chat.a2ui_agent(capabilities)`), the renderer capabilities in the envelope list
`omxcode/app@1` in `supportedCatalogIds` and describe it in `inlineCatalogs` (each composed or drawn component as a JSON
Schema, `component` its constant; children are A2UI ChildLists): validated against the official
`catalog_definition.json` and `renderer_capabilities.json` by `scripts/a2ui_catalog_check.py`. A surface on that
catalogId draws through the app's own components; basic components join it only with their `@catalogId` (the spec has
no fallback).
Refused, as the spec says, with its error message for the agent (`A2ui.errors`, sent in the next run's envelope as
`omx_a2ui_errors`): a catalog other than the basic one (surface or component, both `@catalogId` and `catalogId`
spellings: D-10604), a component outside the basic catalog, a second `createSurface` (`INTEGRITY_ERROR`), a version other
than 1.0, a component inside itself. A missing child shows as a placeholder; nothing shows until `root` exists.

**Not supported (yet):** `openUrl` and other local function-call actions aren't run; renderer functions the agent
calls are refused; other catalogs (CopilotKit's own `copilotkit/standard@1` included: its agents must target the basic
catalog or the app's inline one); `weight`, `align`, `Image.fit`; Video and AudioPlayer media; a check message in a
dedicated error colour (themes have no error role: the warn tone stands in); the image cap is checked after the
download, not while it streams; AG-UI has no standard place for the agent's own capabilities, so the app passes
them to `a2ui_agent()`; the markdown transport (`a2ui` fences in text). Hosts: GTK and the web run all of it
(checks, upright dividers, nothing-picked chips); the owner's M4 Mac (AppKit) and the Android emulator ran the A2UI card,
its data update and the click (goal 106 C2/C3: docs/goals/106/c2-mac.json, c3-android.json); the iPhone build compiles
and links but hasn't run; on the Mac and Android the disabled Button, the upright Divider and fetched images are built
but only seen where the scenario's card shows them; on the iPhone a fetched image won't decode (its picture path is an
ffmpeg pipe).

Proof: `tests/test_a2ui.mojo` renders all 44 official samples in `tests/fixtures/a2ui` (every v1.0 basic-catalog
gallery example and the spec's contact-form stream, byte for byte from the A2UI repo at a pinned commit:
`SOURCE.md`, `scripts/a2ui_fixtures.py`) with no refusal, and checks binding, edits, the click's event, deletion,
refusals and the AG-UI round trip, plus goal 106 C7's cases (`checks enforced` on the spec's own
button_checks and checkable_components cases, `vertical divider`, `image url` against a local server it starts,
`inline catalog` validated against the official schemas); `docs/goals/106/gui.py M3` runs `examples/agenta2ui` against the scripted agent's
`a2ui` scenario on GTK and the web (the official account-balance sample; "Refresh" sends an `updateDataModel` and the
balance on screen changes; Pay Bill's event validates against the official client-to-server schema).

## Threads that last (goal 106 M4, mojoui.agentthreads, D-10632..D-10637)

One line keeps every conversation:

```mojo
self.chat.keep_threads("myapp")   # <data folder>/myapp/agent-threads.db ($OMX_DATA moves it; a second argument names a file)
```

The header gains **Chats** (the thread list: each thread by its first message, the open one marked, its message count,
Delete) and **New chat**. On start the most recently used thread opens. Its messages, shared state, render_ui screens and
A2UI surfaces come back drawn, not as text: screens are made again from the render_ui calls in the saved messages
(`Screens.restore`: a call the catalog no longer accepts is left out), surfaces from a snapshot of each live surface
(`A2ui.snapshot`/`restore`: one createSurface with its components and data model). The thread id is the `threadId` of
every RunAgentInput, and run ids go on from the saved run count. For the app: `new_thread()`, `open_thread(id)`,
`delete_thread(id)`, `rename_thread(id, title)`, `thread_id()`, `threads` (the list), `flush()` (wait for saves: a test,
an app's closing()).

How it's kept (CopilotKit 2.0 keeps threads in its runtime's storage and replays stored events; here the client keeps them,
in the app's own SQLite file, so a desktop app needs no server):
- One row per thread: messages (RunAgentInput form), state, surfaces, run count, title, a save number. Schema versioned with
  `PRAGMA user_version` (1); a file from a newer version is left alone and threads aren't kept.
- Saved when the person sends and when a run ends, by a job on its own connection (`ThreadSaveJob`): no write on the UI
  thread. A save lands only if its number is newer than the row's; a deleted id is remembered, so a save still under way
  never brings it back. A thread opened before its save lands is read from that save.
- Bounded: the newest messages up to 2 MB a thread (never a tool result without its call), state up to 1 MB, surfaces up to
  1 MB; the 500 most recently used threads.
- A file that isn't a database is moved aside (`.damaged-<ms>`) and a new one made; a folder that can't be written turns
  the store off (`store.problem`) and the chat carries on in memory.

Not yet: search across threads, archive, syncing between devices, keeping which screen button was pressed (a reopened
screen's inputs show the shared state; an action already answered isn't marked).

Proof: `tests/test_agent_threads.mojo` (the store's round trip, the save number, rename, delete and `gone`; two threads
through AgentChat with the threadId in each run; a fresh chat on the same file showing the newest thread's screen and
surface drawn; switching through the list; delete; the size cap; a damaged, an empty, an unwritable and a newer file);
`docs/goals/106/gui.py M4` (examples/agentcustom on GTK and the web against the scripted agent's `threads` scenario: two
threads made, the app ended and started again as a new process, the list and the open thread's words read back the
same, the budget screen drawn again).

## Against CopilotKit 2.0 (goal 106, 2026-12-07)

CopilotKit 2.0's candidate release (npm `next`, 2.0.0-rc.68; docs/research/agui-copilotkit2-a2ui.md) is one React
package plus Vue, Angular and React Native on one core, the runtime as a fetch handler, its own catalog API
(`createGenerativeUI`, 69 standard components), A2UI over AG-UI activity events, pluggable thread storage, a 1 MB
gzipped chat and a migrate codemod. Goal 106 closed the four gaps we had; this is where that leaves us, judged on what
both actually ship, not on packaging.

| | CopilotKit 2.0 | omxcode (goal 106) |
|---|---|---|
| Where it draws | the browser: React, Vue, Angular; React Native | native GTK, AppKit (Mac), Android and the web host from one Mojo file: your own components, A2UI and the five-minute app ran on all four (goal 106 C2/C3); threads last on GTK, the web and the Mac, **not on Android** (no SQLite an app may load there); iPhone builds, not run |
| The app's own components | Zod-typed components in a catalog (`createGenerativeUI`) | `Catalog`: composed (a template of built-ins, no drawing code, every host at once) or drawn (a Mojo type) |
| Big catalogs | the whole catalog goes in every run (shortened schemas, shared props listed once) | names only past 48 KB plus a local `describe_components` tool: 1,000 components = 13,853 bytes of tools (the full schema: 618,371); a 200-component screen validates in 1.27 ms |
| A2UI | renders it; also inline catalogs, its own `copilotkit/standard@1`, A2UI inside chat text | v1.0 basic catalog drawn natively through our own components; all 44 official samples render; actions go back in CopilotKit's envelope. `@checks` enforced (messages, disabled Buttons), inline catalogs of the app's own components (schema-validated), Image URLs fetched when the app allows it. **Not yet**: other catalogs, video and audio, the in-text transport |
| MCP Apps | yes (HTML in a sandboxed iframe) | **no** (parked, D-10602: needs a web view) |
| Threads | list, rename, archive, delete; storage in memory, SQLite or their hosted platform; the list UI tied to the hosted platform | `keep_threads()`: SQLite in the app's own folder, list, rename, delete, generated screens and A2UI surfaces come back after a restart; **no** archive, search or sync between devices |
| The agent | any AG-UI server; built-in agent on TanStack AI | any AG-UI server (LangGraph, Pydantic AI proved, goal 48), or `LlmAgent` in the app's own process, no server (first words ~110 ms on an RTX 3090, goal 72) |
| Data | rows go through the model's context | datasets by name: the agent sends a few hundred bytes, the app shows a million rows (MX frame, GPU) |
| First run | `npm install` + a provider and a chat component | docs/quickstart.md: fresh checkout to a card on screen in ~3 min (13 lines; most of it the first Mojo build, 171 s), after a one-time 1.5 GB `pixi install` |
| What ships | ~1 MB gzipped JS for the chat, plus Node for the runtime | a native binary; no JS runtime on GTK |
| Speed | 2.0.0-rc.68: final screen 404 ms (the race below, 2026-12-08 16:29:25) | final screen GTK 50 ms, web host 214 ms (same stream; bench2.json) |
| Reach | large community, docs, a codemod | one team; the docs are this file and the quickstart |

Where we're ahead: native drawing, the agent in the same process, big catalogs, datasets by name, threads without a
hosted platform. Where we're behind: frameworks reached, MCP Apps, A2UI's other catalogs and media beyond images,
community. Speed against 2.0 is now raced (Benchmark below).

## Benchmark (goal 106 C6: the same stream into omxcode and CopilotKit 2.0.0-rc.68)

Written by `pixi run python scripts/agui_bench.py --copilotkit2` from docs/goals/106/bench2.json (written 2026-12-08 16:29:25, median of 3 runs,
ablearn · x86_64 · Linux 7.2.15-1-omarchy). Goal 48's race, re-run against CopilotKit 2.0: one recorded AG-UI stream (2302 events: 300
words, then a 40-component dashboard as render_ui's arguments three bytes at a time, state deltas between) replayed into
omxcode on GTK, omxcode on the web host, and a CopilotKit 2.0.0-rc.68 app (bench/copilotkit2: `CopilotKitProvider` and
`CopilotChat` from @copilotkit/react-core 2.0.0-rc.68, its Node runtime `CopilotKitRuntime` with an AG-UI `HttpAgent` in front
of the same agent, `useFrontendTool("render_ui")` drawing the partial arguments with the same plain React components as
the 1.84 app). Both web runners in the same headless Chromium at 1100×900; GTK in its own
window, the same size.

| Runner | First UI (burst) | Final screen (burst) | Dropped frames, burst | Dropped frames, paced (~250 events/s) | Peak memory |
|---|---|---|---|---|---|
| omxcode, native GTK | 21 ms | 50 ms | 1 (worst 22 ms) | 0 (worst 3 ms) | 77 MB (process) |
| omxcode, web host | 114 ms | 214 ms | 0 (worst 17 ms) | 0 (worst 17 ms) | 4 MB (JS heap) |
| CopilotKit 2.0.0-rc.68 (React) | 197 ms | 404 ms | 3 (worst 183 ms) | 0 (worst 17 ms) | 16 MB (JS heap) |

How it's measured, from the moment Send is pressed (the web host: a click, CopilotKit: Enter in its chat's text box):
first UI, the screen's first component ("Orders, live") is in the page's text (web, checked each animation frame) or the
widget tree (GTK, checked after each main-loop turn): not a paint timestamp. Final screen: its last component ("end of
dashboard") is there. Dropped frames: web, requestAnimationFrame gaps over 25 ms; GTK, main-loop turns over 16.7 ms.
Memory is not the same quantity: web rows are the tab's JS heap (omxcode's web host works in its server process, not
counted); the GTK row is the whole native process (GTK, fonts, the Mojo runtime). Paced, every runner ends when the stream
does, so that column is about smoothness, not speed. The runtime's generative-UI middleware is off for this app
(`generativeUI: false`): with it on, CopilotKit's own render_ui (A2UI operations) would claim the tool's name.

What it says:
- **Native GTK**: first UI 9.2× sooner and the final screen 8.0× sooner than
  CopilotKit 2.0.0-rc.68 (50 ms vs 404 ms); paced, 0 stalls (worst main-loop turn 2.9 ms).
- **The web host**: final screen in 214 ms vs CopilotKit's 404 ms (1.9×), JS heap 4 MB vs 16 MB.
- **Loss: paced, CopilotKit 2.0.0-rc.68 shows the first UI sooner than the omxcode web host** (1440 ms vs 1531 ms).
- **Loss (small): paced, CopilotKit 2.0.0-rc.68's final screen lands sooner** (8706 ms vs omxcode web host 8814 ms): the stream sets the pace there (every runner ends when it does), so this is the tail after its last event, not a speed race; reported, not hidden.
- **CopilotKit 2.0.0-rc.68's worst frame in a burst**: 183 ms.
- **Mac**: raced too, see the next section.
- **Against CopilotKit 1.84.1** (goal 48, 2026-11-04 16:57, docs/goals/48/bench.json, `scripts/agui_bench.py`): final screen GTK 70 ms, web host 131 ms, CopilotKit 1.84.1 553 ms; that run is kept, not repeated here.
- **Not measured**: a phone, a real model's pacing (the paced run stands in), CopilotKit's A2UI renderer (its
  `render_ui` with A2UI operations; this race uses a frontend tool, as goal 48 did), cold start.

### On the Mac (Bhoomijas-MacBook-Pro.local · Apple M4 · macOS 27.2.1)

Written by `pixi run python scripts/agui_bench.py --mac` into bench2.json's `mac` (written 2026-12-08 14:46:39 on the Mac, median of
3 runs). Everything ran on the Mac itself: the scripted agent (scripts/agui_agent.py, the same recorded bench stream); omxcode's AppKit build (its own window, 1100×900,
timed by the host's `watch:` step, GTK's mirrored: run-loop turns over 16.7 ms, peak RSS from getrusage); the web host and
CopilotKit 2.0.0-rc.68 (its runtime on the Mac's node) in the Mac's Google Chrome 158.0.8127.108, headless, driven by Playwright. Each
run waited for a quiet Mac first (1-minute load under 3, as scripts/mac-ssh does; loads seen 2.4 to 2.9).
AppKit's clock starts at the tap on Send, which sends the button's message at once (as GTK's step emits "clicked"; no performClick: highlight) and runs the watch in the same run-loop turn (the tap took 42.9 to 46.8 ms); the browsers' at the click. The agent is a Python process on the same Mac, so the paced stream itself runs longer than on Linux.

| Runner | First UI (burst) | Final screen (burst) | Dropped frames, burst | Dropped frames, paced | Peak memory |
|---|---|---|---|---|---|
| omxcode, native AppKit | 141 ms | 141 ms | 1 (worst 94 ms) | 46 (worst 72 ms) | 130 MB (process) |
| omxcode, web host | 195 ms | 294 ms | 1 (worst 117 ms) | 1 (worst 117 ms) | 5 MB (JS heap) |
| CopilotKit 2.0.0-rc.68 (React) | 64 ms | 208 ms | 1 (worst 133 ms) | 0 (worst 17 ms) | 16 MB (JS heap) |

- **Native AppKit**: final screen 1.5× sooner than CopilotKit (141 ms vs 208 ms); first UI 2.2× later (141 ms vs 64 ms).
- **The web host**: final screen 1.4× later than CopilotKit (294 ms vs 208 ms).
- **AppKit streams** (the Apple HTTP transport hands each SSE event on as didReceiveData: brings it, since goal 106's fix; proof: docs/goals/106/apple-stream.json): paced, its first UI at 2025 ms of a 12174 ms stream (CopilotKit 2031 ms).
- **AppKit's window kept its size** (1100 pt wide in every run, asked 1100): the host holds the window's content size above its rows' hugging (it had shrunk to 435 pt when the reply came, goal 106's fix).
- **Loss (Mac): CopilotKit 2.0.0-rc.68 shows the first UI sooner than omxcode AppKit** (64 ms vs 141 ms).
- **Loss (Mac): omxcode AppKit drops more frames under a steady stream** (46 vs 0) (worst 72 ms). Cause, measured (MOJOUI_PROFILE on the M4, docs/goals/106/appkit-profile.txt): each slow turn is one whole-window rebuild, since the AppKit host has no partial rebuild: a new component (a change of the screen's shape) builds every view again, 20-75 ms per turn (views made 9-48 ms, fit_tables/fit_wraps 5-18 ms; the runtime's poll 0.5 ms, patches 0, AppKit's own layout and display 2.5 ms), ~194 times in the run. GTK keeps its widgets through Diff.partial (only new views built, only changed stacks re-laid); porting that to AppKit is the fix, not done yet.
- **Loss (Mac): CopilotKit 2.0.0-rc.68 shows the first UI sooner than omxcode web host** (64 ms vs 195 ms).
- **Loss (Mac): CopilotKit 2.0.0-rc.68 reaches the final screen sooner than omxcode web host** (208 ms vs 294 ms).
- **Loss (Mac): omxcode web host drops more frames under a steady stream** (1 vs 0).
- **Loss (Mac): AppKit's process grows under a steady stream** (peak 446 MB paced vs 130 MB in a burst): the same whole-window rebuilds, whose replaced views aren't all let go before the run ends (unmeasured beyond the peak; the partial-rebuild port addresses both).

## Gallery (goal 48: scripted agents, our components, drawn natively)

Each is one prompt to the scripted agent (`scripts/agui_scenarios.py`); the agent answers with words and a `render_ui`
call built only from catalogued components; examples/agentchat draws it on GTK and the web. Regenerate with
`pixi run python scripts/agui_gallery.py` (the checks' own shots: docs/goals/48/ex-<scenario>-<host>.png).

| Prompt | What the agent built | GTK | Web |
|---|---|---|---|
| Plan a day in Lisbon | MapView (route and six places), chips, an itinerary Timeline, a weather Sparkline, an Alert, buttons | ![](goals/48/ex-trip-tall-gtk.png) | ![](goals/48/ex-trip-tall-web.png) |
| Show me this quarter's sales | four KpiViews, bar and line ChartViews, a DataGrid of products, Meters, an Alert | ![](goals/48/ex-dashboard-tall-gtk.png) | ![](goals/48/ex-dashboard-tall-web.png) |
| Book a table for dinner | TextField, Slider, Dropdown, Radio, Checkbox, DatePicker, TextArea; Book reports back with the values in the shared state | ![](goals/48/ex-booking-tall-gtk.png) | ![](goals/48/ex-booking-tall-web.png) |
| Refund order 1042 | a confirm tool: the approve/reject card, nothing runs until answered | ![](goals/48/ex-approval-tall-gtk.png) | ![](goals/48/ex-approval-tall-web.png) |
| Research home batteries | a plan as steps, three searches folded into one tool card, a ChartView, a Table | ![](goals/48/ex-research-tall-gtk.png) | ![](goals/48/ex-research-tall-web.png) |
| Write the release note for 2.4 | Markdown with a table and a code block (Copy), a rollout Timeline, Chips | ![](goals/48/ex-release-tall-gtk.png) | ![](goals/48/ex-release-tall-web.png) |
| Build me a dashboard | the same dashboard streamed: steps, a backend tool card, the screen growing piece by piece | ![](goals/48/ex-stream-tall-gtk.png) | ![](goals/48/ex-stream-tall-web.png) |
| Show every component | the catalog at a glance | ![](goals/48/ex-catalog-tall-gtk.png) | ![](goals/48/ex-catalog-tall-web.png) |

Mid-stream (GTK, 0.35 s, 0.85 s, done): ![](goals/48/m1-stream-gtk-0.png) ![](goals/48/m1-stream-gtk-1.png) ![](goals/48/m1-stream-gtk-2.png)

## Not for agents

Components an agent can't name, and why (the rest of docs/components.md):
- Code, pages or pixels it would bring: WebComponent, WebFrame, Canvas, Image, Clipboard (an agent's UI is data drawn
  natively; nothing it sends runs, loads or paints). Pictures only by name, from the app's Album.
- Windows and the app's own frame: MenuBar, Menu, ContextMenu, Dialog, Popover, Toast, Overlay, NavBar, Route, the
  shells, sidebars and toolbars (an agent's UI lives inside the conversation, not around it).
- App-only parts, bound to an app's engine or files: the workbook (PivotTable, Board, sheet objects, FormulaBar,
  Inspector, cell styles, the Island), video and media (VideoSource, Player, MediaTimeline, VideoTable, FrameFeed),
  documents and OCR (PdfSource, Document card, OcrModel), links and drags (Links, Link drag, Draggable, DropTarget,
  Peek), telemetry lanes, Ink strokes, LazyList (a DataGrid covers long lists).

## Run it

```bash
scripts/agentchat.sh            # the scripted agent and the app on GTK ("Hello", "Show me sales as a chart", "Make me a signup form")
scripts/agentchat.sh --web      # the same on the web
```

## The live demo (an agent backed by a real model)

One OpenAI-compatible path (owner, 2026-10-27, D-710). Every setting is an environment variable, read by name; no key
is printed, logged or stored, and none ever reaches the app (the backend holds it).

**The OMX Console (the default: local models, no cloud, no key leaves the machine).** The console serves models behind
an OpenAI-compatible endpoint at `http://127.0.0.1:11435/v1`, with a key per app:

```bash
cd ~/Projects/mxstudio/mxconsole
pixi run mxc serve qwen2.5-0.5b        # (or a bigger model: small ones are weak at tool calls)
pixi run mxc keys new agentchat        # prints a key once
export MXC_API_KEY=…                   # in the shell that runs the demo
cd ~/Projects/mxapp/mojo-ui-agui && scripts/agentchat.sh --live
```

| Variable | Default | What |
|---|---|---|
| `AGUI_LLM_BASE_URL` | `http://127.0.0.1:11435/v1` | any OpenAI-compatible chat API |
| `AGUI_LLM_MODEL` | `qwen2.5-0.5b` | a model the endpoint serves (`qwen2.5-7b-instruct` or larger builds UI more reliably) |
| `AGUI_LLM_KEY_VAR` | `MXC_API_KEY` | the NAME of the variable holding the key (sent as `Authorization: Bearer …`; unset: no header) |

Small models break tool-call JSON, so the backend repairs it before it reaches the app: code fences and chatter
stripped, single quotes, trailing commas and Python literals fixed, a bare node wrapped in `{"ui": …}`, component names
matched case-insensitively with common synonyms (chart → Sparkline, row → HStack), common prop synonyms (data →
values). A UI written into the words instead of a tool call is lifted out. The model sees a short render_ui schema and
an explicit list of the components in its system prompt; the app still validates the full schema and refuses the rest.

**Claude (optional, not run: there is no key here).** `AGUI_LLM_PROVIDER=anthropic` uses the Anthropic SDK's plain
Messages API (`messages.stream` with the tools), which reads `ANTHROPIC_API_KEY` itself; the model is `claude-opus-5-5`
unless `AGUI_LLM_MODEL` says otherwise:

```bash
export ANTHROPIC_API_KEY=…  AGUI_LLM_PROVIDER=anthropic
scripts/agentchat.sh --live
```

Proved without a model by scripts/check.py M3: a stand-in OpenAI-compatible server (scripts/fake_llm.py) answers like a
small model with broken tool JSON; the stream the backend sends validates with the AG-UI SDK, carries the repaired UI,
and the key arrives as a Bearer token and is printed nowhere. The live run against a real model is by hand (unverified
by the checks).
