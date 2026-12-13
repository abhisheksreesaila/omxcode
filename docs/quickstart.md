# Five-minute start: an agent chat in Mojo

You will have a native window with a chat in it. An agent answers: its words stream in, and it builds screens in the
chat from your app's components, one of them your own. Chats are saved and come back after a restart. The same app
also runs in a browser.

The agent speaks [AG-UI](https://docs.ag-ui.com), the open protocol between agents and apps. Any AG-UI agent works:
the scripted one in this repo (no model, no key), one you write with LangGraph or Pydantic AI, or a real model.

## What you need

- x86-64 Linux with GTK 4 and libadwaita 1.5 or newer, with their headers (Ubuntu 24.04:
  `sudo apt install libgtk-4-dev libadwaita-1-dev`; Arch: `sudo pacman -S gtk4 libadwaita`).
- [pixi](https://pixi.sh) (`curl -fsSL https://pixi.sh/install.sh | bash`) and git.

pixi brings everything else: Mojo, Python, the web host, the AG-UI SDK.

## 1. Get the code

```bash
# quickstart: clone
git clone https://github.com/abhisheksreesaila/omxcode && cd omxcode
```

```bash
# quickstart: install
pixi install
```

The first `pixi install` downloads Mojo, MAX and the rest: about 1.5 GB (5.1 GB unpacked). That took 16.5 s on a
cloud VM's fast link; on 100 Mbit/s home internet, count about two minutes. After that, `pixi install` in a new
checkout takes seconds: the packages are linked from pixi's cache, not downloaded again.

## 2. Start an agent

In one terminal:

```bash
# quickstart: agent (leave it running)
pixi run python scripts/agui_agent.py --serve --scenario start
```

It prints `AG-UI agent (start) at http://127.0.0.1:8765/` and waits. It is scripted: the same answers every time, no
model, no key. Say "hello" and it greets you; ask for anything else and it plans a day in Lisbon, as a screen.

**Your own agent instead.** Any AG-UI server works. Point the app at its URL: type it in the chat's Agent URL field,
or start the app with `AGUI_URL=<its url>`. Two agents written with other frameworks are in this repo, both scripted:

```bash
pixi run python scripts/agui_pydantic.py      # Pydantic AI's AG-UI adapter, at http://127.0.0.1:8790/
pixi run python scripts/agui_langgraph.py     # LangGraph's AG-UI endpoint, at http://127.0.0.1:8791/
```

For a real model (local, OpenAI-compatible, or Claude), see "The live demo" in [agui.md](agui.md).

## 3. Build and run it

In a second terminal, in the same folder:

```bash
# quickstart: build
scripts/build.sh agentstart linux
```

```bash
# quickstart: run
build/agentstart/linux/agentstart
```

Type **Plan a day in Lisbon** and press **Send**. You should see:

1. the agent's words arrive a few at a time;
2. a card, "A day in Lisbon", drawn while its data streams in;
3. three rows in it, each a name and a price chip. That row is `PriceTag`, the component your app added.

![The quickstart app on GTK: the agent's card with three PriceTag rows](img/quickstart-gtk.png)

Close the window and start it again: the chat is still there.

### The same app in a browser

```bash
# quickstart: web-build
scripts/build.sh agentstart web
```

```bash
# quickstart: web-run
pixi run python mojoui/hosts/web.py build/agentstart/web
```

Open http://127.0.0.1:5001. It is the same Mojo code, drawn as HTML.

### On a Mac (unverified)

`scripts/build.sh agentstart mac` builds `build/agentstart/mac/AgentstartMojo.app` on an Apple Silicon Mac. This path
was not run for this guide.

## The code

This is the whole app, `examples/agentstart/app.mojo`:

```mojo
# agentstart: the smallest agent chat (docs/quickstart.md). An AG-UI agent streams its replies and builds screens in
# the chat from the component catalog: the built-in components, plus one of this app's own.
from mojoui.agentapp import AgentApp
from mojoui.agentchat import AgentChat
from mojoui.genui import Catalog, text
from themes.omxqua import omxqua


def chat() raises -> AgentChat[]:
    var chat = AgentChat[]("http://127.0.0.1:8765/", title="My first agent", show_url=True)
    # Your own component, made from built-in ones: the agent sees it and uses it like any other.
    var kit = Catalog()
    kit.compose("PriceTag", "something to buy, with its price", [text("name", 60, True), text("price", 20, True)],
                '{"component":"HStack","children":[{"component":"Text","text":"${name}"},{"component":"Chip","text":"${price}","hue":2}]}')
    chat.set_catalog(kit^)
    chat.keep_threads("agentstart")  # chats are saved, and come back when the app starts again
    return chat^


comptime Main = AgentApp[chat, omxqua]  # the whole app: that chat, in omxqua's look
```

Line by line:

- `AgentChat` is the chat: the agent's URL, its title, the Agent URL field (`show_url`).
- `Catalog` is what the agent may build with: about 40 built-in components (cards, tables, charts, forms), plus yours.
- `compose` makes a component from built-in ones. `${name}` and `${price}` are its props. No drawing code, so it
  works on every platform at once. The agent sees `PriceTag` in the tool's schema, with its props. If it sends a bad
  prop, the app refuses it and tells the agent which prop and why.
- `keep_threads` saves every chat in a SQLite file in the app's data folder.
- `AgentApp` turns the chat into a whole app, in a theme (`omxqua`, light and dark).

## How long it takes

`scripts/quickstart_time.py` follows this page's commands literally: it reads the blocks marked `# quickstart:` from
this file, clones the repo fresh, and runs them in order. It then types the message, reads the card back from the
running app, and takes the screenshot above. Measured on a Colab L4 VM (12 cores, Ubuntu 24.04):

| Step | Command | Seconds |
|---|---|---|
| Get the code | `git clone … && cd omxcode` | 1.4 |
| Install | `pixi install` (pixi's package cache already filled) | 1.6 |
| Start the agent | `pixi run python scripts/agui_agent.py --serve --scenario start` | 1.0 |
| Build | `scripts/build.sh agentstart linux` (Mojo's compile cache empty) | 172.4 |
| Run, send, card on screen | `build/agentstart/linux/agentstart` | 4.7 |
| **Total** | | **181.1** (3 min 1 s) |

Building is almost all of it: Mojo compiles the framework's GTK host and the chat from source. Building the same sources again
reuses Mojo's compile cache (in `~/.cache/modular`) and takes about 65 s. The web build, after the Linux one, took 97 s, and its page showed the same card 12 s after the host started.

What the five minutes include, honestly:

- They start from a machine where pixi has downloaded the packages once (the first `pixi install` above: add it on a
  new machine). Mojo's compile cache starts empty, as on a machine that never built an omxcode app.
- They don't include installing pixi and the GTK headers, or reading this page.
- The script changes three things and prints each: it clones from the local repo instead of GitHub (the same commit),
  it runs the agent in the background instead of a second terminal, and it drives the window on a hidden display with
  test steps instead of your hands.

## Next steps

- **More of your own components.** A component the app draws itself (a dial, a sparkline of its own), next to a
  composed one: [agui.md, "The app's own components"](agui.md#the-apps-own-components-goal-106-m1-d-10601-d-10612d-10617)
  and `examples/agentcustom`.
- **Big catalogs.** Register a thousand components: the agent gets their names and asks for the props it needs:
  [agui.md, "Catalogs of any size"](agui.md#catalogs-of-any-size-goal-106-m2-d-10618d-10622).
- **A2UI.** Agents written for Google's A2UI format draw through the same catalog:
  [agui.md, "A2UI v1.0"](agui.md#a2ui-v10-goal-106-m3-mojouia2ui-d-10623d-10630) and `examples/agenta2ui`.
- **Threads.** The thread list, switching, deleting, what is kept and its limits:
  [agui.md, "Threads that last"](agui.md#threads-that-last-goal-106-m4-mojouiagentthreads-d-10632d-10637).
- **An agent in the app's own process.** `LlmAgent` runs a local model inside the app, no server:
  [agui.md, "The LLM agent in the app's own process"](agui.md#the-llm-agent-in-the-apps-own-process-goal-72-m3-mojouillmagent).
- **The chat inside your own app.** A sidebar or a popup next to your screens, frontend tools that ask first,
  datasets the agent names instead of sending rows: `examples/agentchat` and [agui.md](agui.md).
