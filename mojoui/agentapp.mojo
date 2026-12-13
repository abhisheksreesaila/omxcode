"""An agent chat as a whole app (goal 106 M5, docs/quickstart.md, D-10638): the five-minute start.

    def chat() raises -> AgentChat[]:
        var chat = AgentChat[]("http://127.0.0.1:8765/", title="My first agent")
        chat.keep_threads("myapp")
        return chat^

    comptime Main = AgentApp[chat, omxqua]     # the app: that chat filling the window, in that theme

The app builds its `AgentChat` (the same one a bigger app drops into its own view: URL, catalog, tools, threads) and
`AgentApp` does the rest of the App: the HTTP outbox, events, canvases (the agent's charts and drawn components), the
theme in light and dark. When `chat()` raises (a template the catalog refuses), the window still opens and says why.
$AGUI_URL, when set, points the chat at another agent without a rebuild (a second agent, a test's free port).
An app that needs more than the chat (its own screens beside it) writes its own App: examples/agentcustom.
"""

from mojoui.view import View
from mojoui.app import App, Event
from mojoui.canvas import Surface
from mojoui.theme import Theme
from mojoui.http import Request
from mojoui.shared import environment
from mojoui.agentchat import AgentChat


def _made[make: def() thin raises -> AgentChat[]]() -> AgentChat[]:
    """The app's chat, or a chat that says why it couldn't be made (no agent behind it)."""
    try:
        var chat = make()
        var url = environment("AGUI_URL")
        if url.byte_length() > 0:
            chat.agent.url = url
        return chat^
    except e:
        return AgentChat[](environment("AGUI_URL"), title="Agent chat", welcome="This app's chat couldn't start: " + String(e))


struct AgentApp[make: def() thin raises -> AgentChat[], look: def(Bool) thin -> Theme](App):
    comptime HTTP = True
    var chat: AgentChat[]
    var themed: Theme

    def __init__(out self):
        self.chat = _made[Self.make]()
        self.themed = Self.look(False)

    def title(self) -> String:
        return self.chat.title

    def window_size(self) -> Tuple[Int, Int]:
        return (900, 820)

    def appearance(mut self, dark: Bool):
        self.themed = Self.look(dark)

    def theme(self) -> Theme:
        return self.themed.copy()

    def requests(mut self) -> List[Request]:
        return self.chat.requests()

    def closing(mut self):
        self.chat.flush()  # (the thread's last save lands before the process ends)

    def update(mut self, e: Event):
        _ = self.chat.update(e)

    def draw(mut self, canvas: Int, mut surface: Surface):
        self.chat.draw(canvas, surface, self.themed.palette)

    def view(self) -> View:
        return self.chat.view().padding(28)
