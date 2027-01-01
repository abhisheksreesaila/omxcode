# mojoui.mcp (goal 102 M1): an app's actions (mojoui.actions) as an MCP server. The Model Context Protocol (spec 2025-06-18;
# 2025-03-26 and 2024-11-05 clients are answered in theirs): JSON-RPC 2.0, one message per line. This module knows no
# window and, but for serve_stdio, no transport: handle() takes one line and gives back the reply line ("" for a
# notification).
#
#   struct Service(ActionPerformer):                       # one performer for every way in (the window calls it too)
#       def perform(mut self, call: ActionCall) -> ActionResult: …  # call.source: "Claude Code via MCP" (clientInfo.name)
#   serve_stdio(app.actions(), service)                    # `pnote --mcp`: stdin/stdout until EOF
#   serve_stdio(app.actions(), service, notes_resources)   # with resources (a ResourceProvider)
#
# What maps to what: each Action is a tool (name, title, description, inputSchema = Action.input_schema(); an action that
# returns JSON declares an outputSchema, an object, and its result comes back as structuredContent: an object as it is, a
# list as {"items": […]}, anything else as {"value": …}); annotations say readOnlyHint = not writes, destructiveHint for
# Action.destructive() (deleting or replacing what the person wrote), idempotentHint and openWorldHint false. Actions only the window can do (opens_app,
# needs_app: Action.headless() is False) are left out, and calling one is a tool error. A call the schema check refuses, or
# one the performer fails, is a tool error (isError: true, the reason in words), not a protocol error. Protocol errors: -32700 parse error (id null), -32600 invalid
# request (a batch too), -32601 method not found, -32602 invalid params (no tool name, an unknown tool), -32002 resource
# not found. Requests before initialize are answered anyway.

from mojoui.json import Json, json_string, J_OBJECT, J_ARRAY, J_STRING, J_NUMBER, J_NULL
from mojoui.actions import Actions, Action, ActionCall, ActionResult, R_JSON
from mojoui import libc
from mojoui.utf8 import whole_text

comptime MCP_LATEST = "2025-06-18"

comptime RPC_PARSE_ERROR = -32700
comptime RPC_INVALID_REQUEST = -32600
comptime RPC_METHOD_NOT_FOUND = -32601
comptime RPC_INVALID_PARAMS = -32602
comptime RPC_INTERNAL_ERROR = -32603
comptime MCP_RESOURCE_NOT_FOUND = -32002


def mcp_versions() -> List[String]:
    """The protocol versions this server speaks, newest first."""
    return [String("2025-06-18"), String("2025-03-26"), String("2024-11-05")]


def negotiate_version(asked: String) -> String:
    """The version to answer a client with: its own when we speak it, else our latest (the client then decides)."""
    for v in mcp_versions():
        if v == asked:
            return v
    return String(MCP_LATEST)


trait ActionPerformer:
    """Does a call the server has already checked against the action's schema (Actions.call)."""

    def perform(mut self, call: ActionCall) -> ActionResult:
        ...


struct ResourceText(Copyable, Movable):
    """One resource's contents, as text (resources/read)."""
    var uri: String
    var mime: String  # "text/markdown", "application/json", …
    var text: String

    def __init__(out self, uri: String, mime: String, text: String):
        self.uri = uri
        self.mime = mime
        self.text = text


def resource_entry(uri: String, name: String, mime: String, title: String = "", description: String = "") -> String:
    """One resources/list entry as JSON: {uri, name, title?, description?, mimeType}."""
    var s = '{"uri":' + json_string(uri) + ',"name":' + json_string(name)
    if title != "":
        s += ',"title":' + json_string(title)
    if description != "":
        s += ',"description":' + json_string(description)
    return s + ',"mimeType":' + json_string(mime) + "}"


trait ResourceProvider:
    """The resources an app offers agents (optional: NoResources offers none, and the server then doesn't declare them)."""

    def has_resources(self) -> Bool:
        ...

    def list_resources(mut self, cursor: String) -> Tuple[String, String]:
        """A page of resources from `cursor` ("" the first page): (a JSON array of resource_entry()s, the next page's cursor
        or "" when this is the last)."""
        ...

    def read_resource(mut self, uri: String, source: String) raises -> ResourceText:
        """The resource at `uri`, read for `source` (who asks: "Claude Code via MCP"); raises (in words) when there's none."""
        ...


struct NoResources(ResourceProvider, Movable):
    def __init__(out self):
        pass

    def has_resources(self) -> Bool:
        return False

    def list_resources(mut self, cursor: String) -> Tuple[String, String]:
        return (String("[]"), String(""))

    def read_resource(mut self, uri: String, source: String) raises -> ResourceText:
        raise Error("There are no resources.")


def client_label(name: String) -> String:
    """A client's clientInfo.name as people read it: the known ones by their product's name, others with their dashes and
    underscores as spaces and each word capitalised ("claude-code" → "Claude Code", "my_agent" → "My Agent")."""
    var known = [("claude-code", "Claude Code"), ("claude-ai", "Claude Desktop"), ("cursor-vscode", "Cursor"), ("mcp-inspector", "MCP Inspector"),
                 ("inspector-client", "MCP Inspector"), ("codex-mcp-client", "Codex"), ("gemini-cli-mcp-client", "Gemini CLI"), ("Visual Studio Code", "VS Code")]
    for ref k in known:
        if name == k[0]:
            return String(k[1])
    if name.find(" ").or_else(-1) >= 0 or name.byte_length() == 0:
        return name
    var out = String("")
    var up = True
    for c in name.codepoint_slices():
        if c == "-" or c == "_":
            out += " "
            up = True
        elif up:
            out += String(c).upper()
            up = False
        else:
            out += String(c)
    return out


def rpc_result(id: String, result: String) -> String:
    """A JSON-RPC reply; `id` and `result` are JSON already."""
    return '{"jsonrpc":"2.0","id":' + id + ',"result":' + result + "}"


def rpc_error(id: String, code: Int, message: String, data: String = "") -> String:
    var e = '{"code":' + String(code) + ',"message":' + json_string(message)
    if data != "":
        e += ',"data":' + data
    return '{"jsonrpc":"2.0","id":' + id + ',"error":' + e + "}}"


def tool_annotations(a: Action) -> String:
    var destructive = a.writes and a.destroys  # (Action.destructive(): deleting or replacing what the person wrote)
    return ('{"title":' + json_string(a.title) + ',"readOnlyHint":' + ("false" if a.writes else "true")
            + ',"destructiveHint":' + ("true" if destructive else "false") + ',"idempotentHint":false,"openWorldHint":false}')


def structured(json: String) raises -> String:
    """An action's JSON as MCP's structuredContent, which must be an object: a list becomes {"items": […]}, anything
    else but an object {"value": …}. Raises when it isn't JSON."""
    var j = Json.parse(json)
    var compact = j.dump(0)  # (review: a performer's pretty-printed JSON would put newlines inside one stdio message)
    if j.kind(0) == J_OBJECT:
        return compact
    if j.kind(0) == J_ARRAY:
        return '{"items":' + compact + "}"
    return '{"value":' + compact + "}"


struct McpServer(Movable):
    var actions: Actions
    var name: String  # serverInfo.name (the registry's app name)
    var version: String  # serverInfo.version
    var instructions: String  # initialize's instructions for the model ("" none)
    var protocol: String  # the version agreed at initialize (our latest until then)
    var client: String  # clientInfo.name from initialize ("" until then): who's asking, for the app's agent-edit rows
    var client_version: String
    var initialized: Bool  # the client said notifications/initialized

    def __init__(out self, var actions: Actions, version: String = "1.0.0", instructions: String = ""):
        self.name = actions.app if actions.app != "" else String("mojoui app")
        self.actions = actions^
        self.version = version
        self.instructions = instructions
        self.protocol = String(MCP_LATEST)
        self.client = ""
        self.client_version = ""
        self.initialized = False

    def source(self) -> String:
        """ActionCall.source for calls from this client: "Claude Code via MCP" ("MCP" before initialize names it)."""
        return client_label(self.client) + " via MCP" if self.client != "" else String("MCP")

    def modern(self) -> Bool:
        """The agreed version knows titles, outputSchema and structuredContent (2025-06-18 on)."""
        return self.protocol >= "2025-06-18"

    def tools_list(self) -> String:
        """tools/list's result: every action a windowless transport can do (Action.headless())."""
        var s = String('{"tools":[')
        var first = True
        for ref a in self.actions.list:
            if not a.headless():
                continue
            s += ("" if first else ",") + '{"name":' + json_string(a.name)
            first = False
            if self.modern():
                s += ',"title":' + json_string(a.title)
            s += ',"description":' + json_string(a.description) + ',"inputSchema":' + a.input_schema()
            if a.result == R_JSON and self.modern():
                s += ',"outputSchema":{"type":"object","additionalProperties":true}'
            s += ',"annotations":' + tool_annotations(a) + "}"
        return s + "]}"

    def tool_result(self, a: Action, r: ActionResult) -> String:
        """tools/call's result for a performed call."""
        var content = '[{"type":"text","text":' + json_string(r.text) + "}"
        var extra = String("")
        if r.ok and a.result == R_JSON:
            var sc: String
            var compact: String
            try:
                var given = r.json if r.json != "" else String("null")
                sc = structured(given)
                compact = Json.parse(given).dump(0)  # (one line, as structuredContent)
            except e:
                return tool_error(a.title + " answered with JSON that doesn't parse (" + String(e) + ").")
            content += ',{"type":"text","text":' + json_string(compact) + "}"  # (the
            # spec: a tool that returns structured content should also return it serialized, for clients that read text)
            if self.modern():
                extra = ',"structuredContent":' + sc
        return '{"content":' + content + "]" + extra + ',"isError":' + ("false" if r.ok else "true") + "}"

    def initialize_result(self, has_resources: Bool) -> String:
        var caps = String('{"tools":{"listChanged":false}')
        if has_resources:
            caps += ',"resources":{"subscribe":false,"listChanged":false}'
        caps += "}"
        var info = '{"name":' + json_string(self.name)
        if self.modern():
            info += ',"title":' + json_string(self.name)
        info += ',"version":' + json_string(self.version) + "}"
        var s = '{"protocolVersion":' + json_string(self.protocol) + ',"capabilities":' + caps + ',"serverInfo":' + info
        if self.instructions != "":
            s += ',"instructions":' + json_string(self.instructions)
        return s + "}"

    def handle[P: ActionPerformer](mut self, line: String, mut performer: P) -> String:
        """One message line in, its reply line out ("" for a notification or a response). No resources."""
        var none = NoResources()
        return self.handle_with(line, performer, none)

    def handle_with[P: ActionPerformer, R: ResourceProvider](mut self, line: String, mut performer: P, mut resources: R) -> String:
        """One message line in, its reply line out ("" for a notification or a response)."""
        var j: Json
        try:
            j = Json.parse(line)
        except e:
            return rpc_error("null", RPC_PARSE_ERROR, "Parse error: " + String(e))
        if j.kind(0) == J_ARRAY:
            return rpc_error("null", RPC_INVALID_REQUEST, "Invalid request: batches aren't supported")
        if j.kind(0) != J_OBJECT:
            return rpc_error("null", RPC_INVALID_REQUEST, "Invalid request: a message is a JSON object")
        var idn = j.get(0, "id")
        var has_id = idn >= 0
        var id = j.dump(idn) if has_id else String("null")
        if has_id and j.kind(idn) != J_STRING and j.kind(idn) != J_NUMBER and j.kind(idn) != J_NULL:
            return rpc_error("null", RPC_INVALID_REQUEST, "Invalid request: an id is a string or a number")
        var mn = j.get(0, "method")
        if mn < 0 and has_id and (j.get(0, "result") >= 0 or j.get(0, "error") >= 0):
            return ""  # (a response from the client: we send no requests, so nothing waits for it)
        if mn >= 0 and has_id and j.kind(idn) == J_NULL:  # (MCP 2025-06-18: a request's id MUST NOT be null)
            return rpc_error("null", RPC_INVALID_REQUEST, "Invalid request: an id is a string or a number, never null")
        if j.text(j.get(0, "jsonrpc")) != "2.0" or j.kind(mn) != J_STRING:
            if has_id or mn < 0:  # (no method and no id isn't a notification: JSON-RPC answers it with id null)
                return rpc_error(id, RPC_INVALID_REQUEST, "Invalid request: it needs \"jsonrpc\": \"2.0\" and a method")
            return ""
        var method = j.text(mn)
        var params = j.get(0, "params")
        if params >= 0 and j.kind(params) != J_OBJECT and j.kind(params) != J_NULL:
            return rpc_error(id, RPC_INVALID_PARAMS, "Invalid params: params is an object") if has_id else String("")
        if not has_id:  # a notification: never answered
            if method == "notifications/initialized":
                self.initialized = True
            return ""
        if method == "initialize":
            self.protocol = negotiate_version(j.text(j.get(params, "protocolVersion")))
            var ci = j.get(params, "clientInfo")
            self.client = j.text(j.get(ci, "name"))
            self.client_version = j.text(j.get(ci, "version"))
            return rpc_result(id, self.initialize_result(resources.has_resources()))
        if method == "ping":
            return rpc_result(id, "{}")
        if method == "tools/list":
            return rpc_result(id, self.tools_list())
        if method == "tools/call":
            var nn = j.get(params, "name")
            if j.kind(nn) != J_STRING:
                return rpc_error(id, RPC_INVALID_PARAMS, "Invalid params: tools/call needs the tool's name")
            var name = j.text(nn)
            var i = self.actions.find(name)
            if i < 0:
                return rpc_error(id, RPC_INVALID_PARAMS, "Unknown tool: " + name)
            ref a = self.actions.list[i]
            if not a.headless():
                return rpc_result(id, tool_error(a.title + " needs the app's window; it isn't offered over MCP."))
            var an = j.get(params, "arguments")
            var args = j.dump(an) if an >= 0 and j.kind(an) != J_NULL else String("{}")
            var call: ActionCall
            try:
                call = self.actions.call(name, args, self.source(), 0, 0)
            except e:
                return rpc_result(id, tool_error(String(e)))
            var r = performer.perform(call)
            return rpc_result(id, self.tool_result(a, r))
        if resources.has_resources():
            if method == "resources/list":
                var page = resources.list_resources(j.text(j.get(params, "cursor")))
                var s = '{"resources":' + page[0]
                if page[1] != "":
                    s += ',"nextCursor":' + json_string(page[1])
                return rpc_result(id, s + "}")
            if method == "resources/templates/list":
                return rpc_result(id, '{"resourceTemplates":[]}')
            if method == "resources/read":
                var un = j.get(params, "uri")
                if j.kind(un) != J_STRING:
                    return rpc_error(id, RPC_INVALID_PARAMS, "Invalid params: resources/read needs a uri")
                var uri = j.text(un)
                try:
                    var t = resources.read_resource(uri, self.source())
                    return rpc_result(id, '{"contents":[{"uri":' + json_string(t.uri) + ',"mimeType":' + json_string(t.mime)
                                      + ',"text":' + json_string(t.text) + "}]}")
                except e:
                    return rpc_error(id, MCP_RESOURCE_NOT_FOUND, "Resource not found: " + String(e), '{"uri":' + json_string(uri) + "}")
        return rpc_error(id, RPC_METHOD_NOT_FOUND, "Method not found: " + method)

    def serve_stdio[P: ActionPerformer, R: ResourceProvider](mut self, mut performer: P, mut resources: R):
        """Reads messages from stdin a line at a time (any length) and writes each reply line to stdout, until EOF.
        Stdout carries protocol messages only: the process's fd 1 is pointed at stderr for the server's life, so a stray
        print() from the app lands in stderr, and replies go to a private copy of the real stdout."""
        var reply_fd = libc.fcntl(1, 0, 3)  # F_DUPFD: the real stdout, kept for replies
        if reply_fd < 0:
            reply_fd = 1
        else:
            _ = libc.dup2(2, 1)
        var pending = List[UInt8]()
        var chunk = List[UInt8](length=65536, fill=0)
        var eof = False
        while not eof:
            var n = libc.read_fd(0, Int(chunk.unsafe_ptr()), len(chunk))
            if n <= 0:
                eof = True
            else:
                pending.extend(Span(chunk)[0:n])
            var start = 0
            for k in range(len(pending)):
                if pending[k] == 10:
                    self._line(pending, start, k, reply_fd, performer, resources)
                    start = k + 1
            if eof and start < len(pending):
                self._line(pending, start, len(pending), reply_fd, performer, resources)
                start = len(pending)
            if start > 0:
                var rest = List[UInt8](capacity=len(pending) - start)
                rest.extend(Span(pending)[start:len(pending)])
                pending = rest^

    def _line[P: ActionPerformer, R: ResourceProvider](mut self, buf: List[UInt8], start: Int, end: Int, reply_fd: Int, mut performer: P, mut resources: R):
        var e = end
        if e > start and buf[e - 1] == 13:  # (\r\n)
            e -= 1
        var piece = List[UInt8](capacity=e - start)
        piece.extend(Span(buf)[start:e])
        var line = whole_text(piece)
        if String(line.strip()) == "":
            return
        var reply = self.handle_with(line, performer, resources)
        if reply != "":
            write_all(reply_fd, reply + "\n")


def tool_error(why: String) -> String:
    """A tools/call result that failed: the reason as text, isError true."""
    return '{"content":[{"type":"text","text":' + json_string(why) + '}],"isError":true}'


def write_all(fd: Int, text: String):
    var b = text.as_bytes()
    var done = 0
    var tries = 0
    while done < len(b) and tries < 1000:
        var n = libc.write_fd(fd, Int(b.unsafe_ptr()) + done, len(b) - done)
        if n <= 0:
            tries += 1
            continue
        done += n
    _ = text.byte_length()


def serve_stdio[P: ActionPerformer](var actions: Actions, mut performer: P, version: String = "1.0.0", instructions: String = ""):
    """`app --mcp`: an MCP server over stdin/stdout for these actions, until stdin ends."""
    var server = McpServer(actions^, version, instructions)
    var none = NoResources()
    server.serve_stdio(performer, none)


def serve_stdio[P: ActionPerformer, R: ResourceProvider](var actions: Actions, mut performer: P, mut resources: R, version: String = "1.0.0", instructions: String = ""):
    """As above, with resources."""
    var server = McpServer(actions^, version, instructions)
    server.serve_stdio(performer, resources)
