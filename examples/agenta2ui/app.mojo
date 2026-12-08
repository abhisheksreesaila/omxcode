# agenta2ui: an agent chat that renders A2UI v1.0 surfaces (goal 106 M3, D-10623). The agent sends Google's declarative UI
# format the way CopilotKit 2.0 does over AG-UI (ACTIVITY_SNAPSHOT / ACTIVITY_DELTA, activity type
# "generative-ui-surface"); mojoui.a2ui maps the basic catalog's components onto mojoui's own and draws them through the
# same catalog as render_ui. The data model is bound (an update changes the words on screen) and a button's action goes
# back to the agent as CopilotKit sends it.
#
#   scripts/build.sh agenta2ui linux && pixi run python scripts/agui_agent.py --serve --scenario a2ui   (then run the app)

from mojoui.view import View
from mojoui.app import App, Event
from mojoui.canvas import Surface
from mojoui.theme import Theme
from mojoui.http import Request
from mojoui.shared import environment
from mojoui.agentchat import AgentChat, CHAT_PANEL
from themes.omxqua import omxqua


struct Main(App):
    comptime HTTP = True
    var chat: AgentChat[]
    var themed: Theme

    def __init__(out self):
        var url = environment("AGUI_URL")
        self.chat = AgentChat[](url if url != "" else String("http://127.0.0.1:8765/"), base=20_000, canvas_base=2000, layout=CHAT_PANEL,
                              title="A2UI surfaces", welcome="Ask for your balance: the agent answers with an A2UI surface.",
                              show_url=True)
        self.chat.speak_a2ui()  # (every run tells the agent: A2UI v1.0, the basic catalog)
        self.chat.suggest("Show my balance")
        self.themed = omxqua(False)

    def title(self) -> String:
        return "agenta2ui"

    def window_size(self) -> Tuple[Int, Int]:
        return (980, 820)

    def appearance(mut self, dark: Bool):
        self.themed = omxqua(dark)

    def theme(self) -> Theme:
        return self.themed.copy()

    def requests(mut self) -> List[Request]:
        return self.chat.requests()

    def update(mut self, e: Event):
        _ = self.chat.update(e)

    def draw(mut self, canvas: Int, mut surface: Surface):
        self.chat.draw(canvas, surface, self.themed.palette)

    def view(self) -> View:
        return self.chat.view().padding(28)
