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
