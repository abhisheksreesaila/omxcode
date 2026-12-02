# mojoui.actions (goal 101): an app's actions, declared once, for every way in from outside the window. Siri, Shortcuts and
# Spotlight (mojoui.appleintents), the Mac's Services menu, its Dock menu and Spotlight results (the AppKit host), and next
# an MCP server and a command line all read the same list and call the same update(). This module knows no transport.
#
#   def actions(self) -> Actions:                                   # App.actions(): the registry, built on each ask (cheap)
#       var a = Actions("Personal Note")
#       a.add(Action("add_note", "Add note", "Adds a page note with a title and text.")
#             .text("title", "Title", "The note's title").text("text", "Text", "What the note says", required=False)
#             .changes_data().say("Add a note in {app}").symbol("note.text.badge.plus"))
#       a.selection = "add_note"; a.selection_param = "text"   # the Services menu's text goes here
#       a.opener = "open_note"; a.opener_param = "id"           # a Spotlight result's or Handoff's item id goes here
#       return a^
#   in update() on App.jobs_message:  for c in take_calls(...): reply(c, perform(c))   (mojoui.actiondesk)
#   perform(c): c.name, c.text("title"), c.integer("id"), … → ActionResult.done("Added “Milk”") / .data(text, json) / .failed(why)
#
# Parameters are a JSON Schema subset: string (with an optional list of choices), integer, number, boolean; required or not;
# no nesting. Arguments always travel as one JSON object, checked against the action's schema before update() sees them
# (unknown action, unknown or missing parameter, wrong type, a choice not on the list: refused in words). A result is text
# for people, plus JSON for programs when the action says it returns JSON (MCP's structuredContent next goal).
#
# The inbox: a host or a transport that runs on the UI thread posts a call (post_action) and wakes the app the way a finished
# job does; the app takes the calls (take_actions) and its answers wait for whoever asked (action_reply). UI thread only for
# now: a transport on another thread (the MCP server) adds a lock here.

from mojoui.json import Json, json_string, J_OBJECT, J_STRING, J_NUMBER, J_BOOL, J_NULL
from mojoui.shared import put_shared, get_shared
from std.memory import Pointer
from std.memory.alloc import alloc, Layout

comptime P_STRING = 0
comptime P_INTEGER = 1
comptime P_NUMBER = 2
comptime P_BOOLEAN = 3

comptime R_TEXT = 0
comptime R_JSON = 1

comptime SLOT_ACTION_INBOX = 240  # mojoui.shared slot: the process's action inbox (87-99, 180-182, 186, 197, 201, 230-239, 241 are taken)
comptime NAME_MAX = 64  # (MCP's tool names: letters, digits, _ and -, at most 64)


def kind_word(kind: Int) -> String:
    """A parameter kind as JSON Schema names it."""
    if kind == P_INTEGER:
        return "integer"
    if kind == P_NUMBER:
        return "number"
    if kind == P_BOOLEAN:
        return "boolean"
    return "string"


@fieldwise_init
struct ActionParam(Copyable, Movable):
    var name: String
    var kind: Int  # P_STRING, P_INTEGER, P_NUMBER, P_BOOLEAN
    var title: String  # a word or two, as a form or Shortcuts labels it
    var description: String
    var required: Bool
    var choices: List[String]  # a string's allowed values (JSON Schema enum); empty: any

    def schema(self) -> String:
        """This parameter as a JSON Schema property."""
        var s = '{"type":"' + kind_word(self.kind) + '","title":' + json_string(self.title)
        if self.description != "":
            s += ',"description":' + json_string(self.description)
        if len(self.choices) > 0:
            s += ',"enum":['
            for i in range(len(self.choices)):
                s += ("," if i > 0 else "") + json_string(self.choices[i])
            s += "]"
        return s + "}"


struct Action(Copyable, Movable):
    var name: String  # stable: transports publish it (an intent's kind, an MCP tool's name); never rename one
    var title: String  # a few words for people ("Add note")
    var description: String  # one line: what it does
    var params: List[ActionParam]
    var result: Int  # R_TEXT or R_JSON
    var writes: Bool  # it changes the person's data (transports may ask before; MCP marks it, and it is recorded as an agent's edit)
    var opens: Bool  # it brings the app forward to show what it did (opening a note)
    var phrase: String  # a natural phrase for Siri, "{app}" where the app's name goes ("" none)
    var icon: String  # a symbol name for system lists (SF Symbols on Apple; "" none)
    var dock: Bool  # offered in the Mac's Dock menu (takes no required parameter)
    var destroys: Bool  # it removes or replaces what the person wrote (MCP's destructiveHint: clients ask before)
    var app_only: Bool  # only the running window can do it (it needs the window or the system's run loop): headless transports (MCP, the command line) leave it out

    def __init__(out self, name: String, title: String, description: String):
        self.name = name
        self.title = title
        self.description = description
        self.params = List[ActionParam]()
        self.result = R_TEXT
        self.writes = False
        self.opens = False
        self.phrase = ""
        self.icon = ""
        self.dock = False
        self.app_only = False
        self.destroys = False

    def text(var self, name: String, title: String, description: String = "", required: Bool = True, var choices: List[String] = List[String]()) -> Self:
        self.params.append(ActionParam(name, P_STRING, title, description, required, choices^))
        return self^

    def integer(var self, name: String, title: String, description: String = "", required: Bool = True) -> Self:
        self.params.append(ActionParam(name, P_INTEGER, title, description, required, List[String]()))
        return self^

    def number(var self, name: String, title: String, description: String = "", required: Bool = True) -> Self:
        self.params.append(ActionParam(name, P_NUMBER, title, description, required, List[String]()))
        return self^

    def boolean(var self, name: String, title: String, description: String = "", required: Bool = True) -> Self:
        self.params.append(ActionParam(name, P_BOOLEAN, title, description, required, List[String]()))
        return self^

    def returns_json(var self) -> Self:
        self.result = R_JSON
        return self^

    def changes_data(var self) -> Self:
        self.writes = True
        return self^

    def opens_app(var self) -> Self:
        self.opens = True
        return self^

    def say(var self, phrase: String) -> Self:
        self.phrase = phrase
        return self^

    def symbol(var self, name: String) -> Self:
        self.icon = name
        return self^

    def in_dock(var self) -> Self:
        self.dock = True
        return self^

    def destructive(var self) -> Self:
        self.writes = True
        self.destroys = True
        return self^

    def needs_app(var self) -> Self:
        self.app_only = True
        return self^

    def headless(self) -> Bool:
        """A transport with no window (MCP, the command line) can offer it."""
        return not self.opens and not self.app_only

    def param(self, name: String) -> Int:
        for i in range(len(self.params)):
            if self.params[i].name == name:
                return i
        return -1

    def input_schema(self) -> String:
        """The arguments' JSON Schema: an object of these properties, the required ones listed, nothing else allowed."""
        var props = String("")
        var req = String("")
        for ref p in self.params:
            props += ("," if props != "" else "") + json_string(p.name) + ":" + p.schema()
            if p.required:
                req += ("," if req != "" else "") + json_string(p.name)
        return '{"type":"object","properties":{' + props + '},"required":[' + req + '],"additionalProperties":false}'

    def manifest(self) -> String:
        """This action as one JSON object: what a transport publishes (MCP's tools/list adds nothing it needs)."""
        return ('{"name":' + json_string(self.name) + ',"title":' + json_string(self.title) + ',"description":' + json_string(self.description)
                + ',"inputSchema":' + self.input_schema() + ',"result":"' + ("json" if self.result == R_JSON else "text") + '"'
                + ',"writes":' + ("true" if self.writes else "false") + ',"opens":' + ("true" if self.opens else "false")
                + ',"phrase":' + json_string(self.phrase) + "}")


struct ActionCall(Copyable, Movable):
    """One call of an action, its arguments already checked against the action's schema."""
    var id: Int  # the transport's number for it (the reply goes back with it)
    var name: String
    var args: String  # a JSON object
    var source: String  # who asked, in a word people read ("Shortcuts", "Services", "Spotlight", "Dock", "Test")
    var transport: Int  # which transport answers it (mojoui.actiondesk's T_*); 0: the inbox

    def __init__(out self, id: Int, name: String, args: String, source: String, transport: Int = 0):
        self.id = id
        self.name = name
        self.args = args
        self.source = source
        self.transport = transport

    def _node(self, name: String, mut j: Json) -> Int:
        try:
            j = Json.parse(self.args)
            return j.get(0, name)
        except:
            return -1

    def has(self, name: String) -> Bool:
        var j = Json()
        var n = self._node(name, j)
        return n >= 0 and j.kind(n) != J_NULL

    def text(self, name: String, default: String = "") -> String:
        var j = Json()
        var n = self._node(name, j)
        return j.text(n, default) if n >= 0 else default

    def integer(self, name: String, default: Int = 0) -> Int:
        var j = Json()
        var n = self._node(name, j)
        return j.number(n, default) if n >= 0 else default

    def number(self, name: String, default: Float64 = 0) -> Float64:
        var j = Json()
        var n = self._node(name, j)
        return j.real(n, default) if n >= 0 else default

    def flag(self, name: String, default: Bool = False) -> Bool:
        var j = Json()
        var n = self._node(name, j)
        return j.flag(n, default) if n >= 0 else default


struct ActionResult(Copyable, Movable):
    var ok: Bool
    var text: String  # for people (Siri says it, Shortcuts shows it); on failure, why
    var json: String  # for programs ("" when the action returns text only)

    def __init__(out self, ok: Bool, text: String, json: String = ""):
        self.ok = ok
        self.text = text
        self.json = json

    @staticmethod
    def done(text: String) -> ActionResult:
        return ActionResult(True, text)

    @staticmethod
    def data(text: String, json: String) -> ActionResult:
        return ActionResult(True, text, json)

    @staticmethod
    def failed(why: String) -> ActionResult:
        return ActionResult(False, why)

    def wire(self) -> String:
        """The result as one JSON object: {"ok", "text", "json"} (json: the action's own JSON, or null)."""
        return '{"ok":' + ("true" if self.ok else "false") + ',"text":' + json_string(self.text) + ',"json":' + (self.json if self.json != "" else String("null")) + "}"


struct Actions(Copyable, Movable):
    var app: String  # the app's name as people see it ("{app}" in a phrase)
    var list: List[Action]
    var selection: String  # the action a text selection goes to (the Services menu), "" none
    var selection_param: String  # its string parameter that takes the selected text
    var selection_title: String  # the Services menu item's words ("New Personal Note from Selection")
    var opener: String  # the action that opens one item by its id (a Spotlight result, Handoff), "" none
    var opener_param: String  # its parameter that takes the id (an integer one gets the id as a number)
    var activity: String  # the NSUserActivity type of the item open now (Handoff; its userInfo "id" goes to the opener), "" none

    def __init__(out self, app: String = ""):
        self.app = app
        self.list = List[Action]()
        self.selection = ""
        self.selection_param = ""
        self.selection_title = ""
        self.opener = ""
        self.opener_param = ""
        self.activity = ""

    def add(mut self, var a: Action) raises:
        """One more action; refused (raises) when its name isn't a stable name (a-z first, then a-z, 0-9, _; at most 64) or is
        taken, a parameter's name is taken twice, or a Dock action needs an argument."""
        if not good_name(a.name):
            raise Error("An action's name is a-z first, then a-z, 0-9 or _, at most " + String(NAME_MAX) + ": '" + a.name + "'")
        if self.find(a.name) >= 0:
            raise Error("Two actions are named '" + a.name + "'")
        for i in range(len(a.params)):
            if not good_name(a.params[i].name):
                raise Error(a.name + ": a parameter's name is a-z first, then a-z, 0-9 or _: '" + a.params[i].name + "'")
            for k in range(i):
                if a.params[k].name == a.params[i].name:
                    raise Error(a.name + ": two parameters are named '" + a.params[i].name + "'")
            if a.dock and a.params[i].required:
                raise Error(a.name + ": a Dock menu item can't ask for '" + a.params[i].name + "'")
        self.list.append(a^)

    def find(self, name: String) -> Int:
        for i in range(len(self.list)):
            if self.list[i].name == name:
                return i
        return -1

    def manifest(self) -> String:
        """Every action as a JSON array (Action.manifest each)."""
        var s = String("[")
        for i in range(len(self.list)):
            s += ("," if i > 0 else "") + self.list[i].manifest()
        return s + "]"

    def call(self, name: String, args: String, source: String, id: Int = 0, transport: Int = 0) raises -> ActionCall:
        """A call checked against the action's schema (raises, in words a person can read, when it doesn't fit)."""
        var i = self.find(name)
        if i < 0:
            raise Error("There's no action '" + name + "' in " + (self.app if self.app != "" else String("this app")) + ".")
        ref a = self.list[i]
        var text = String(args.strip())
        if text == "":
            text = "{}"
        var j: Json
        try:
            j = Json.parse(text)
        except:
            raise Error(a.title + ": the arguments aren't JSON.")
        if j.kind(0) != J_OBJECT:
            raise Error(a.title + ": the arguments must be a JSON object.")
        for k in range(j.size(0)):
            var key = j.key(0, k)
            var p = a.param(key)
            if p < 0:
                raise Error(a.title + " has no '" + key + "'.")
            var v = j.at(0, k)
            var kind = j.kind(v)
            if kind == J_NULL:  # (not given: refused below when it is required)
                continue
            var want = a.params[p].kind
            var fits = (want == P_STRING and kind == J_STRING) or (want == P_BOOLEAN and kind == J_BOOL) or (want == P_NUMBER and kind == J_NUMBER) or (want == P_INTEGER and j.is_whole(v))
            if not fits:
                raise Error(a.title + ": '" + key + "' must be " + ("an " if want == P_INTEGER else "a ") + kind_word(want) + ".")
            if want == P_STRING and len(a.params[p].choices) > 0 and j.text(v) not in a.params[p].choices:
                raise Error(a.title + ": '" + key + "' must be one of " + ", ".join(a.params[p].choices) + ".")
        for ref p in a.params:
            if p.required and (j.get(0, p.name) < 0 or j.kind(j.get(0, p.name)) == J_NULL):
                raise Error(a.title + " needs " + p.title.lower() + " ('" + p.name + "').")
        return ActionCall(id, name, text, source, transport)

    def open_args(self, id: String) -> String:
        """The opener's arguments for an item id (a Spotlight result's identifier): a number when its parameter is an integer."""
        var i = self.find(self.opener)
        if i < 0:
            return "{}"
        var p = self.list[i].param(self.opener_param)
        if p >= 0 and self.list[i].params[p].kind == P_INTEGER:
            try:
                return "{" + json_string(self.opener_param) + ":" + String(Int(id)) + "}"
            except:
                pass
        return "{" + json_string(self.opener_param) + ":" + json_string(id) + "}"

    def selection_args(self, text: String) -> String:
        """The selection action's arguments for a piece of selected text."""
        return "{" + json_string(self.selection_param) + ":" + json_string(text) + "}"

    def dock_items(self) -> List[Int]:
        var out = List[Int]()
        for i in range(len(self.list)):
            if self.list[i].dock:
                out.append(i)
        return out^

    def phrase_of(self, i: Int) -> String:
        """Action i's phrase with the app's name in it."""
        return self.list[i].phrase.replace("{app}", self.app)


def good_name(name: String) -> Bool:
    var b = name.as_bytes()
    if len(b) == 0 or len(b) > NAME_MAX or b[0] < 97 or b[0] > 122:
        return False
    for c in b:
        if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95):
            return False
    return True


# ---------------------------------------------------------------- the inbox (UI thread)

struct _Inbox(Movable):
    var calls: List[ActionCall]
    var reply_ids: List[Int]
    var replies: List[ActionResult]
    var next_id: Int

    def __init__(out self):
        self.calls = List[ActionCall]()
        self.reply_ids = List[Int]()
        self.replies = List[ActionResult]()
        self.next_id = 1


def _inbox() -> Pointer[_Inbox, MutUntrackedOrigin]:
    var addr = get_shared(SLOT_ACTION_INBOX)
    if addr == 0:
        var p = alloc(Layout[_Inbox].single()).unsafe_leak()  # (one per process, for its life)
        p.unsafe_write(_Inbox())
        addr = Int(p)
        put_shared(SLOT_ACTION_INBOX, addr)
    return Pointer[_Inbox, MutUntrackedOrigin](unsafe_from_address=addr)


def post_action(name: String, args: String, source: String) -> Int:
    """A call for the app to take at its next take_actions(); its id (the reply comes back under it). Not yet checked: the
    taker checks it against the app's registry."""
    var box = _inbox()
    var id = box[].next_id
    box[].next_id += 1
    box[].calls.append(ActionCall(id, name, args, source, 0))
    return id


def take_actions() -> List[ActionCall]:
    """Every call posted since the last take, oldest first."""
    var box = _inbox()
    var out = List[ActionCall]()
    for ref c in box[].calls:
        out.append(c.copy())
    box[].calls.clear()
    return out^


def keep_reply(id: Int, result: ActionResult):
    """The answer to inbox call `id`, kept for whoever posted it (the last 64)."""
    var box = _inbox()
    box[].reply_ids.append(id)
    box[].replies.append(result.copy())
    if len(box[].reply_ids) > 64:
        _ = box[].reply_ids.pop(0)
        _ = box[].replies.pop(0)


def action_reply(id: Int) -> Optional[ActionResult]:
    """The answer to inbox call `id`, once the app gave one."""
    var box = _inbox()
    for k in range(len(box[].reply_ids)):
        if box[].reply_ids[k] == id:
            return box[].replies[k].copy()
    return None
