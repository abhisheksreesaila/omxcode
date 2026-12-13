# agentcustom: an agent chat whose catalog has the app's own components (goal 106 M1, D-10601). The agent builds UI with
# render_ui from the built-in components plus two the app registers at start:
#   PriceTag  composed: a Card, a Chip and a caption with slots for its props (no drawing code: every host draws it)
#   Gauge     drawn: a Mojo type that conforms to mojoui.genui.Drawn (its Spec, its view, its canvas drawing)
# render_ui's schema lists both; the chat validates, previews (while the arguments stream) and renders them like the
# built-ins, and refuses bad props with a reason naming the prop.
#
#   scripts/build.sh agentcustom linux && pixi run python scripts/agui_agent.py --scenario custom   (then run the app)

from std.math import sin, pi
from mojoui.maths import cos_apart  # (cos beside a sin of the same angle: Android can't lower the fused pair, D-9403)
from mojoui.view import View, Text, Canvas, VStack, HStack, Spacer, CAPTION, HEADLINE, SPACE_XS, START
from mojoui.app import App, Event
from mojoui.canvas import Surface
from mojoui.theme import Theme, Palette
from mojoui.text import Font
from mojoui.draw import line, circle
from mojoui.http import Request
from mojoui.shared import environment
from mojoui.agentchat import AgentChat, CHAT_PANEL
from mojoui.genui import Catalog, Drawn, Props, Spec, text, number
from themes.omxqua import omxqua


struct Gauge(Drawn):
    """A dial from 0 to 100, drawn by the app."""

    @staticmethod
    def spec() -> Spec:
        return Spec("Gauge", "a dial showing how full something is, 0 to 100 (a budget used, a battery, a goal)", [
            text("label", 60, True), number("value", 0, 100, True, "0 to 100"), text("unit", 12, False, "after the number, e.g. %")])

    @staticmethod
    def view(props: Props, canvas: Int, version: Int) -> View:
        var figure = String(Int(props.number("value"))) + props.text("unit")
        return VStack(HStack(Text(props.text("label"), style=CAPTION), Spacer(), Text(figure, style=HEADLINE)).fill(),
                      Canvas(canvas, version).fill().height(110), spacing=SPACE_XS).align(START).fill()

    @staticmethod
    def draw(props: Props, mut surface: Surface, palette: Palette, font: Font):
        surface.fill(palette.card)
        var w = Float64(surface.width)
        var h = Float64(surface.height)
        var thick = 12 * surface.scale
        var edge = 6 * surface.scale  # (room between the stroke and the canvas's edges: the arc's top is never clipped)
        var cx = w / 2
        var cy = h - 10 * surface.scale
        var r = min(w / 2, cy) - thick / 2 - edge  # (the stroke's outer half lies outside r: keep it inside the canvas)
        var share = props.number("value") / 100.0
        for i in range(60):  # the track, then the value over it, as short strokes round the top half
            var a0 = pi + pi * Float64(i) / 60.0
            var a1 = pi + pi * Float64(i + 1) / 60.0
            var c = palette.data(0) if Float64(i) < share * 60.0 else palette.line
            line(surface, cx + r * cos_apart(a0), cy + r * sin(a0), cx + r * cos_apart(a1), cy + r * sin(a1), thick, c)
        var a = pi + pi * share
        line(surface, cx, cy, cx + (r - thick) * cos_apart(a), cy + (r - thick) * sin(a), 3 * surface.scale, palette.ink)
        circle(surface, cx, cy, 5 * surface.scale, palette.ink)


def own_components() -> Catalog:
    """The app's two components on top of the built-in catalog."""
    var kit = Catalog()
    try:
        kit.compose("PriceTag", "a product or ticket with its price as a tag, and an optional note", [
            text("name", 60, True), text("price", 20, True, "with its currency, e.g. €6.40"), text("note", 120)],
            '{"component":"Card","title":"${name}","children":[{"component":"HStack","children":['
            + '{"component":"Chip","text":"${price}","hue":2},{"component":"Text","text":"${note}","style":"caption"}]}]}')
        kit.add[Gauge]()
    except e:
        print("agentcustom: " + String(e))
    return kit^


struct Main(App):
    comptime HTTP = True
    var chat: AgentChat[]
    var themed: Theme

    def __init__(out self):
        var url = environment("AGUI_URL")
        self.chat = AgentChat[](url if url != "" else String("http://127.0.0.1:8765/"), base=20_000, canvas_base=2000, layout=CHAT_PANEL,
                              title="Your own components", welcome="Ask for a trip budget: the agent uses the app's PriceTag and Gauge.",
                              show_url=True)
        self.chat.set_catalog(own_components())  # (render_ui's schema now lists PriceTag and Gauge)
        self.chat.suggest("Plan my Lisbon budget")
        self.chat.keep_threads("agentcustom")  # (goal 106 M4: threads kept in the app's data folder, back after a restart)
        self.themed = omxqua(False)

    def title(self) -> String:
        return "agentcustom"

    def window_size(self) -> Tuple[Int, Int]:
        return (980, 820)

    def appearance(mut self, dark: Bool):
        self.themed = omxqua(dark)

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
