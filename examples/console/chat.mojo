# The model page's Chat tab (goal 108): talk to this model, here. The screen is mojoui's own chat (mojoui.agentchat:
# streaming words, Markdown, Stop, Copy, Regenerate); the model is this console's, through the daemon's POST
# /admin/try/chat, so a cold model starts by itself on the first message. mojoui's chat speaks AG-UI and `max serve`
# speaks OpenAI: requests() turns one call into the other, and update() turns the pieces back.

from mojoui.view import View, Text, VStack, HStack, CAPTION, START, CENTER
from mojoui.agentchat import AgentChat, C_PIECE, C_ENDED, C_STOP
from mojoui.app import Event
from mojoui.http import Request
from mojoui.canvas import Surface
from mojoui.theme import Palette
from mojoui.json import Json, json_string, J_STRING
from mojoui.panel import CardNote
from mojoui.feedback import Note
from api import Api, LOAD_TIMEOUT_MS
from data import Model
from msgs import CHAT_BASE, CHAT_SPAN, CHAT_CANVAS


def chat_body(model: String, roles: List[String], texts: List[String]) -> String:
    """The OpenAI call for a conversation so far (only what was said: no empty turns)."""
    var out = '{"model": ' + json_string(model) + ', "stream": true, "messages": ['
    var n = 0
    for k in range(len(roles)):
        if texts[k] == "" or (roles[k] != "user" and roles[k] != "assistant"):
            continue
        out += (", " if n > 0 else "") + '{"role": ' + json_string(roles[k]) + ', "content": ' + json_string(texts[k]) + "}"
        n += 1
    return out + "]}"


def delta_of(data: String) -> Tuple[String, String, String]:
    """A stream's piece: (the words it adds, the thinking it adds, what went wrong)."""
    try:
        var j = Json.parse(data)
        var bad = j.get(0, "error")
        if bad >= 0:
            var said = j.text(bad) if j.kind(bad) == J_STRING else j.text(j.get(bad, "message"))
            return ("", "", said if said != "" else String("The model stopped with an error."))
        var choices = j.get(0, "choices")
        if choices < 0 or j.size(choices) == 0:
            return ("", "", "")
        var d = j.get(j.at(choices, 0), "delta")
        var thought = j.text(j.get(d, "reasoning_content"))
        if thought == "":
            thought = j.text(j.get(d, "reasoning"))
        return (j.text(j.get(d, "content")), thought, "")
    except:
        return ("", "", "")


def finished(data: String) -> Bool:
    """A stream's piece says the reply is whole: its finish_reason, or OpenAI's [DONE]."""
    if data.strip() == "[DONE]":
        return True
    try:
        var j = Json.parse(data)
        var choices = j.get(0, "choices")
        return choices >= 0 and j.size(choices) > 0 and j.text(j.get(j.at(choices, 0), "finish_reason")) != ""
    except:
        return False


struct ModelChat(Movable):
    var chat: AgentChat[]
    var model: String
    var turn: Int
    var thinking: Bool  # the reply's thinking is open
    var talking: Bool  # the reply's words are open
    var said_why: Bool  # the reply brought its own error: its end doesn't make it whole
    var complete: Bool  # the model said it had finished (finish_reason)
    var left: List[Request]  # the last conversation's stop, to send
    var odd: Bool  # which of the two message ranges this conversation has: what still comes for the one before isn't this one's

    def __init__(out self, model: String = "", odd: Bool = False):
        self.chat = AgentChat[]("model:", base=CHAT_BASE + (CHAT_SPAN if odd else 0), canvas_base=CHAT_CANVAS, title=model, welcome="Runs on this computer. Nothing you write here leaves it.",
                              offer_ui=False)
        self.chat.suggest("Explain what you can help with")
        self.chat.suggest("Write a short poem about the sea")
        self.model = model
        self.turn = 0
        self.thinking = False
        self.talking = False
        self.said_why = False
        self.complete = False
        self.left = List[Request]()
        self.odd = odd

    def enter(mut self, model: String):
        """The tab of `model` opens: its conversation if it's the one that was here, else a new one."""
        if self.model != model:
            _ = self.chat.update(Event(self.chat.base + C_STOP, "", 0))  # (a reply still coming stops: nobody reads it)
            var left = self.chat.requests()
            self = ModelChat(model, not self.odd)
            self.left = left^

    def requests(mut self, api: Api) -> List[Request]:
        var out = self.left^
        self.left = List[Request]()
        for r in self.chat.requests():
            if r.cancels:
                out.append(r.copy())
                continue
            var roles = List[String]()
            var texts = List[String]()
            for m in self.chat.agent.messages:
                roles.append(m.role)
                texts.append(m.content)
            self.turn += 1
            self.thinking = False
            self.talking = False
            self.said_why = False
            self.complete = False
            out.append(api.admin(Request.post_json(r.msg, api.base + "/admin/try/chat", chat_body(self.model, roles, texts))
                                 .header("Accept", "text/event-stream").stream(self.chat.base + C_ENDED).tagged(r.id).limit(64 << 20, 3_600_000), LOAD_TIMEOUT_MS))
        return out^

    def say(mut self, json: String):
        _ = self.chat.update(Event(self.chat.base + C_PIECE, json, 0))

    def close(mut self):
        """What is open in the reply ends."""
        var id = json_string("reply-" + String(self.turn))
        if self.thinking:
            self.say('{"type": "REASONING_MESSAGE_END", "messageId": "thought-' + String(self.turn) + '"}')
            self.thinking = False
        if self.talking:
            self.say('{"type": "TEXT_MESSAGE_END", "messageId": ' + id + "}")
            self.talking = False

    def update(mut self, e: Event) -> Bool:
        """The chat's messages (False: not the chat's)."""
        if not self.chat.owns(e.message):
            return False
        if e.message == self.chat.base + C_PIECE:
            var d = delta_of(e.text)
            var id = json_string("reply-" + String(self.turn))
            self.complete = self.complete or finished(e.text)
            if d[2] != "" and not self.said_why:
                self.close()
                self.said_why = True
                self.say('{"type": "RUN_ERROR", "message": ' + json_string(d[2]) + "}")
            if d[1] != "":
                var thought = '"thought-' + String(self.turn) + '"'
                if not self.thinking:
                    self.thinking = True
                    self.say('{"type": "REASONING_MESSAGE_START", "messageId": ' + thought + "}")
                self.say('{"type": "REASONING_MESSAGE_CONTENT", "messageId": ' + thought + ', "delta": ' + json_string(d[1]) + "}")
            if d[0] != "":
                if self.thinking:
                    self.close()
                if not self.talking:
                    self.talking = True
                    self.say('{"type": "TEXT_MESSAGE_START", "messageId": ' + id + ', "role": "assistant"}')
                self.say('{"type": "TEXT_MESSAGE_CONTENT", "messageId": ' + id + ', "delta": ' + json_string(d[0]) + "}")
            return True
        if e.message == self.chat.base + C_ENDED:
            var whole = e.error == "" and e.number >= 200 and e.number < 300
            self.close()
            if self.said_why:
                pass
            elif whole and not self.complete:  # (the stream just stopped: `max serve` went away)
                self.say('{"type": "RUN_ERROR", "message": "The model stopped before it finished. Its log says why."}')
            elif whole:
                self.say('{"type": "RUN_FINISHED"}')
            elif e.error == "":  # (the daemon or MAX said no, and why)
                var why = delta_of(e.text)[2]
                self.say('{"type": "RUN_ERROR", "message": ' + json_string(why if why != "" else "The service answered " + String(e.number) + ".") + "}")
        return self.chat.update(e)

    def draw(mut self, canvas: Int, mut surface: Surface, p: Palette):
        self.chat.draw(canvas, surface, p)


def chat_view(mc: ModelChat, m: Model, max_missing: Bool) -> View:
    if m.kind == "embeddings":
        return CardNote("This model turns text into numbers for search. It doesn't chat.")
    if max_missing:
        return CardNote("Install MAX first: the button is on My models.")
    var parts = List[View]()
    if mc.chat.agent.running and m.state != "ready":
        parts.append(Note([Text("Starting the model. The first answer can take a minute or two; the next ones start right away.", style=CAPTION)]).fill().tag("chat-starting"))
    parts.append(mc.chat.view())
    return VStack(parts^).align(START).fill().grow().padding(20).tag("chat-tab")
