# mojoui.mcp (goal 102 M1): the MCP server protocol over an action registry, one line in, one line out. Initialize and
# version negotiation, tools/list (schemas, annotations, outputSchema; window-only actions hidden), tools/call (ok, refused
# by the schema check, failed by the performer, unknown tool, window-only), JSON-RPC errors, notifications, ping, list
# results wrapped in an object, resources through a provider.
#   pixi run mojo build -j 6 -I . -I vendor tests/test_mcp.mojo -o build/test_mcp && build/test_mcp
from std.testing import assert_equal, assert_true, assert_false
from mojoui.actions import Actions, Action, ActionCall, ActionResult
from mojoui.mcp import (McpServer, ActionPerformer, ResourceProvider, ResourceText, NoResources, resource_entry,
    negotiate_version, structured, MCP_LATEST)
from mojoui.json import Json, J_OBJECT, J_ARRAY, J_NULL


def reg() raises -> Actions:
    var a = Actions("Notes")
    a.add(Action("add_note", "Add note", "Adds a page note.").text("title", "Title", "Its title").text("text", "Text", required=False).changes_data())
    a.add(Action("search_notes", "Search notes", "Finds notes.").text("query", "Words").integer("limit", "Limit", required=False).returns_json())
    a.add(Action("status", "Status", "How many notes.").returns_json())
    a.add(Action("delete_note", "Delete note", "Moves a note to the trash.").integer("id", "Id").destructive())
    a.add(Action("open_note", "Open note", "Opens a note.").integer("id", "Id").opens_app())
    a.add(Action("translate_text", "Translate", "Translates.").text("text", "Text").needs_app())
    a.add(Action("broken", "Broken", "Answers bad JSON.").returns_json())
    return a^


struct Fake(ActionPerformer, Movable):
    var calls: List[String]
    var sources: List[String]

    def __init__(out self):
        self.calls = List[String]()
        self.sources = List[String]()

    def perform(mut self, call: ActionCall) -> ActionResult:
        self.calls.append(call.name + " " + call.args)
        self.sources.append(call.source)
        if call.name == "add_note":
            return ActionResult.done("Added “" + call.text("title") + "”")
        if call.name == "search_notes":
            if call.text("query") == "nothing":
                return ActionResult.failed("No note has “nothing”.")
            return ActionResult.data("2 notes", '[{"id":1,"title":"Milk"},{"id":2,"title":"Oats"}]')
        if call.name == "status":
            return ActionResult.data("3 notes", '{\n  "notes": 3\n}')  # (pretty JSON: compacted on the wire, review)
        if call.name == "broken":
            return ActionResult.data("oops", "{nope")
        return ActionResult.done("ok")


struct Pages(ResourceProvider, Movable):
    def __init__(out self):
        pass

    def has_resources(self) -> Bool:
        return True

    def list_resources(mut self, cursor: String) -> Tuple[String, String]:
        if cursor == "":
            return ("[" + resource_entry("note:///2", "Oats", "text/markdown", "Oats") + "," + resource_entry("note:///1", "Milk", "text/markdown") + "]", String("p2"))
        if cursor == "p2":
            return ("[" + resource_entry("note:///0", "First", "text/markdown") + "]", String(""))
        return (String("[]"), String(""))

    def read_resource(mut self, uri: String, source: String) raises -> ResourceText:
        if uri == "note:///1":
            return ResourceText(uri, "text/markdown", "# Milk\noat, 2 l")
        raise Error("no note at " + uri)


def rpc(id: Int, method: String, params: String = "{}") -> String:
    return '{"jsonrpc":"2.0","id":' + String(id) + ',"method":"' + method + '","params":' + params + "}"


def reply(mut s: McpServer, mut p: Fake, line: String) raises -> Json:
    var r = s.handle(line, p)
    assert_true(r != "", "a request is answered: " + line)
    assert_false("\n" in r, "one line")
    var j = Json.parse(r)
    assert_equal(j.text(j.get(0, "jsonrpc")), "2.0")
    return j^


def error_code(j: Json) -> Int:
    return j.number(j.get(j.get(0, "error"), "code"), 0)


def result(j: Json) -> Int:
    return j.get(0, "result")


def tool(j: Json, tools: Int, name: String) -> Int:
    for k in range(j.size(tools)):
        if j.text(j.get(j.at(tools, k), "name")) == name:
            return j.at(tools, k)
    return -1


def main() raises:
    # -------- initialize: version negotiation, capabilities, serverInfo, clientInfo remembered
    assert_equal(negotiate_version("2025-06-18"), "2025-06-18")
    assert_equal(negotiate_version("2025-03-26"), "2025-03-26")
    assert_equal(negotiate_version("2024-11-05"), "2024-11-05")
    assert_equal(negotiate_version("2099-01-01"), MCP_LATEST)
    assert_equal(negotiate_version(""), MCP_LATEST)
    var s = McpServer(reg(), "1.2.3")
    var p = Fake()
    assert_equal(s.source(), "MCP")
    var j = reply(s, p, rpc(1, "initialize", '{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Claude Code","version":"2.0"}}'))
    var r = result(j)
    assert_equal(j.number(j.get(0, "id")), 1)
    assert_equal(j.text(j.get(r, "protocolVersion")), "2025-06-18")
    var caps = j.get(r, "capabilities")
    assert_equal(j.kind(j.get(caps, "tools")), J_OBJECT)
    assert_equal(j.get(caps, "resources"), -1, "no provider: no resources capability")
    assert_equal(j.text(j.get(j.get(r, "serverInfo"), "name")), "Notes")
    assert_equal(j.text(j.get(j.get(r, "serverInfo"), "version")), "1.2.3")
    assert_equal(s.client, "Claude Code")
    assert_equal(s.client_version, "2.0")
    assert_equal(s.source(), "Claude Code via MCP")
    var old = McpServer(reg())
    j = reply(old, p, rpc(7, "initialize", '{"protocolVersion":"2024-11-05","clientInfo":{"name":"old"}}'))
    assert_equal(j.text(j.get(result(j), "protocolVersion")), "2024-11-05")
    var newer = McpServer(reg())
    j = reply(newer, p, '{"jsonrpc":"2.0","id":"init-1","method":"initialize","params":{"protocolVersion":"2030-01-01"}}')
    assert_equal(j.text(j.get(0, "id")), "init-1", "a string id comes back as it was")
    assert_equal(j.text(j.get(result(j), "protocolVersion")), MCP_LATEST)

    # -------- notifications are never answered
    assert_equal(s.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}', p), "")
    assert_true(s.initialized)
    assert_equal(s.handle('{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}', p), "")
    assert_equal(s.handle('{"jsonrpc":"2.0","method":"no/such/notification"}', p), "")
    assert_equal(s.handle('{"jsonrpc":"2.0","id":5,"result":{}}', p), "", "a response from the client is not answered")

    # -------- ping
    j = reply(s, p, rpc(2, "ping"))
    assert_equal(j.kind(result(j)), J_OBJECT)
    assert_equal(j.size(result(j)), 0)
    j = reply(s, p, '{"jsonrpc":"2.0","id":9,"method":"ping"}')  # (no params at all)
    assert_equal(j.kind(result(j)), J_OBJECT)

    # -------- tools/list: schemas, annotations, outputSchema; window-only actions hidden
    j = reply(s, p, rpc(3, "tools/list"))
    var tools = j.get(result(j), "tools")
    assert_equal(j.kind(tools), J_ARRAY)
    assert_equal(j.size(tools), 5, "open_note (opens_app) and translate_text (needs_app) are left out")
    assert_equal(tool(j, tools, "open_note"), -1)
    assert_equal(tool(j, tools, "translate_text"), -1)
    var add = tool(j, tools, "add_note")
    assert_equal(j.text(j.get(add, "title")), "Add note")
    assert_equal(j.text(j.get(add, "description")), "Adds a page note.")
    assert_equal(j.dump(j.get(add, "inputSchema")), reg().list[0].input_schema())
    assert_equal(j.get(add, "outputSchema"), -1, "a text action declares no outputSchema")
    var ann = j.get(add, "annotations")
    assert_equal(j.text(j.get(ann, "title")), "Add note")
    assert_false(j.flag(j.get(ann, "readOnlyHint"), True))
    assert_false(j.flag(j.get(ann, "destructiveHint"), True))
    assert_false(j.flag(j.get(ann, "idempotentHint"), True))
    assert_false(j.flag(j.get(ann, "openWorldHint"), True))
    var search = tool(j, tools, "search_notes")
    assert_true(j.flag(j.get(j.get(search, "annotations"), "readOnlyHint")))
    var os = j.get(search, "outputSchema")
    assert_equal(j.text(j.get(os, "type")), "object", "outputSchema is an object schema")
    var props = j.get(j.get(search, "inputSchema"), "properties")
    assert_equal(j.text(j.get(j.get(props, "limit"), "type")), "integer")
    var dl = tool(j, tools, "delete_note")
    assert_true(j.flag(j.get(j.get(dl, "annotations"), "destructiveHint")), "delete_* is destructive")
    assert_false(j.flag(j.get(j.get(dl, "annotations"), "readOnlyHint"), True))
    # (an older client gets no title or outputSchema: 2024-11-05 has neither)
    j = reply(old, p, rpc(4, "tools/list"))
    var otools = j.get(result(j), "tools")
    assert_equal(j.get(tool(j, otools, "search_notes"), "outputSchema"), -1)
    assert_equal(j.get(tool(j, otools, "search_notes"), "title"), -1)

    # -------- tools/call: ok (text), the source names the client
    j = reply(s, p, rpc(10, "tools/call", '{"name":"add_note","arguments":{"title":"Milk","text":"oat"}}'))
    r = result(j)
    assert_false(j.flag(j.get(r, "isError"), True))
    var content = j.get(r, "content")
    assert_equal(j.size(content), 1)
    assert_equal(j.text(j.get(j.at(content, 0), "type")), "text")
    assert_equal(j.text(j.get(j.at(content, 0), "text")), "Added “Milk”")
    assert_equal(j.get(r, "structuredContent"), -1, "a text action has no structuredContent")
    assert_equal(p.calls[len(p.calls) - 1], 'add_note {"title":"Milk","text":"oat"}')
    assert_equal(p.sources[len(p.sources) - 1], "Claude Code via MCP")
    # ok (JSON object): structuredContent is the object, its text is there too
    j = reply(s, p, rpc(11, "tools/call", '{"name":"status"}'))  # (no arguments: {})
    r = result(j)
    assert_false(j.flag(j.get(r, "isError"), True))
    assert_equal(j.dump(j.get(r, "structuredContent")), '{"notes":3}')
    content = j.get(r, "content")
    assert_equal(j.text(j.get(j.at(content, 0), "text")), "3 notes")
    assert_equal(j.text(j.get(j.at(content, 1), "text")), '{"notes":3}')
    # a list result is wrapped in an object
    j = reply(s, p, rpc(12, "tools/call", '{"name":"search_notes","arguments":{"query":"m","limit":5}}'))
    r = result(j)
    var sc = j.get(r, "structuredContent")
    assert_equal(j.kind(sc), J_OBJECT)
    assert_equal(j.kind(j.get(sc, "items")), J_ARRAY)
    assert_equal(j.size(j.get(sc, "items")), 2)
    assert_equal(j.text(j.get(j.at(j.get(sc, "items"), 1), "title")), "Oats")
    assert_equal(structured("[1]"), '{"items":[1]}')
    assert_equal(structured("3"), '{"value":3}')
    assert_equal(structured('{"a":1}'), '{"a":1}')
    # refused by the schema check: a tool error with the reason, the performer never sees it
    var before = len(p.calls)
    j = reply(s, p, rpc(13, "tools/call", '{"name":"add_note","arguments":{"text":"no title"}}'))
    r = result(j)
    assert_true(j.flag(j.get(r, "isError")), "a refused call is a tool error, not a protocol error")
    assert_equal(j.get(0, "error"), -1)
    assert_true("needs title" in j.text(j.get(j.at(j.get(r, "content"), 0), "text")))
    j = reply(s, p, rpc(14, "tools/call", '{"name":"search_notes","arguments":{"query":"x","limit":"5"}}'))
    assert_true(j.flag(j.get(result(j), "isError")))
    assert_true("must be an integer" in j.text(j.get(j.at(j.get(result(j), "content"), 0), "text")))
    j = reply(s, p, rpc(15, "tools/call", '{"name":"add_note","arguments":[1]}'))
    assert_true(j.flag(j.get(result(j), "isError")))
    assert_equal(len(p.calls), before, "refused calls never reach the performer")
    # failed by the performer: a tool error, no structuredContent
    j = reply(s, p, rpc(16, "tools/call", '{"name":"search_notes","arguments":{"query":"nothing"}}'))
    r = result(j)
    assert_true(j.flag(j.get(r, "isError")))
    assert_equal(j.get(r, "structuredContent"), -1)
    assert_equal(j.text(j.get(j.at(j.get(r, "content"), 0), "text")), "No note has “nothing”.")
    # bad JSON from the performer: a tool error in words
    j = reply(s, p, rpc(17, "tools/call", '{"name":"broken"}'))
    assert_true(j.flag(j.get(result(j), "isError")))
    assert_true("doesn't parse" in j.text(j.get(j.at(j.get(result(j), "content"), 0), "text")))
    # window-only actions: a tool error, never performed
    before = len(p.calls)
    j = reply(s, p, rpc(18, "tools/call", '{"name":"open_note","arguments":{"id":1}}'))
    assert_true(j.flag(j.get(result(j), "isError")))
    assert_true("window" in j.text(j.get(j.at(j.get(result(j), "content"), 0), "text")))
    j = reply(s, p, rpc(19, "tools/call", '{"name":"translate_text","arguments":{"text":"hi"}}'))
    assert_true(j.flag(j.get(result(j), "isError")))
    assert_equal(len(p.calls), before)
    # unknown tool, no name: invalid params
    j = reply(s, p, rpc(20, "tools/call", '{"name":"nope","arguments":{}}'))
    assert_equal(error_code(j), -32602)
    assert_equal(j.number(j.get(0, "id")), 20)
    assert_equal(result(j), -1)
    j = reply(s, p, rpc(21, "tools/call", '{"arguments":{}}'))
    assert_equal(error_code(j), -32602)

    # -------- JSON-RPC errors
    j = reply(s, p, '{"jsonrpc":"2.0","id":1,"method":')
    assert_equal(error_code(j), -32700)
    assert_equal(j.kind(j.get(0, "id")), J_NULL)
    j = reply(s, p, "not json at all")
    assert_equal(error_code(j), -32700)
    j = reply(s, p, rpc(30, "frobnicate"))
    assert_equal(error_code(j), -32601)
    assert_equal(j.number(j.get(0, "id")), 30)
    j = reply(s, p, rpc(31, "prompts/list"))
    assert_equal(error_code(j), -32601, "no prompts")
    j = reply(s, p, rpc(32, "resources/list"))
    assert_equal(error_code(j), -32601, "no provider: no resources methods")
    j = reply(s, p, '[' + rpc(33, "ping") + "]")
    assert_equal(error_code(j), -32600, "batches are refused")
    j = reply(s, p, '{"id":34,"method":"ping"}')
    assert_equal(error_code(j), -32600, "no jsonrpc 2.0")
    j = reply(s, p, '{"jsonrpc":"2.0","id":35}')
    assert_equal(error_code(j), -32600, "no method")
    j = reply(s, p, '"ping"')
    assert_equal(error_code(j), -32600)
    j = reply(s, p, '{"jsonrpc":"2.0","id":36,"method":"tools/call","params":[1]}')
    assert_equal(error_code(j), -32602, "params must be an object")

    # -------- requests before initialize are answered (lenient)
    var fresh = McpServer(reg())
    j = reply(fresh, p, rpc(1, "tools/list"))
    assert_equal(j.size(j.get(result(j), "tools")), 5)
    j = reply(fresh, p, rpc(2, "tools/call", '{"name":"add_note","arguments":{"title":"x"}}'))
    assert_false(j.flag(j.get(result(j), "isError"), True))
    assert_equal(p.sources[len(p.sources) - 1], "MCP")

    # -------- resources through a provider: capability, paged list, read, not found
    var rs = McpServer(reg())
    var pages = Pages()
    var line = rs.handle_with(rpc(1, "initialize", '{"protocolVersion":"2025-06-18"}'), p, pages)
    j = Json.parse(line)
    assert_equal(j.kind(j.get(j.get(result(j), "capabilities"), "resources")), J_OBJECT)
    j = Json.parse(rs.handle_with(rpc(2, "resources/list"), p, pages))
    var res = j.get(result(j), "resources")
    assert_equal(j.size(res), 2)
    assert_equal(j.text(j.get(j.at(res, 0), "uri")), "note:///2")
    assert_equal(j.text(j.get(j.at(res, 0), "name")), "Oats")
    assert_equal(j.text(j.get(j.at(res, 0), "title")), "Oats")
    assert_equal(j.text(j.get(j.at(res, 0), "mimeType")), "text/markdown")
    assert_equal(j.get(j.at(res, 1), "title"), -1)
    assert_equal(j.text(j.get(result(j), "nextCursor")), "p2")
    j = Json.parse(rs.handle_with(rpc(3, "resources/list", '{"cursor":"p2"}'), p, pages))
    assert_equal(j.size(j.get(result(j), "resources")), 1)
    assert_equal(j.get(result(j), "nextCursor"), -1, "the last page has no nextCursor")
    j = Json.parse(rs.handle_with(rpc(4, "resources/read", '{"uri":"note:///1"}'), p, pages))
    var cont = j.get(result(j), "contents")
    assert_equal(j.size(cont), 1)
    assert_equal(j.text(j.get(j.at(cont, 0), "uri")), "note:///1")
    assert_equal(j.text(j.get(j.at(cont, 0), "mimeType")), "text/markdown")
    assert_equal(j.text(j.get(j.at(cont, 0), "text")), "# Milk\noat, 2 l")
    j = Json.parse(rs.handle_with(rpc(5, "resources/read", '{"uri":"note:///99"}'), p, pages))
    assert_equal(error_code(j), -32002)
    assert_equal(j.text(j.get(j.get(j.get(0, "error"), "data"), "uri")), "note:///99")
    j = Json.parse(rs.handle_with(rpc(6, "resources/read", "{}"), p, pages))
    assert_equal(error_code(j), -32602)
    j = Json.parse(rs.handle_with(rpc(7, "resources/templates/list"), p, pages))
    assert_equal(j.size(j.get(result(j), "resourceTemplates")), 0)
    # -------- (review) a request's id is never null; an object with neither id nor method is invalid, answered with id null
    var nl = McpServer(reg())
    var fp = Fake()
    var e1 = Json.parse(nl.handle('{"jsonrpc":"2.0","id":null,"method":"ping"}', fp))
    assert_equal(error_code(e1), -32600)
    var e2 = Json.parse(nl.handle("{}", fp))
    assert_equal(error_code(e2), -32600)
    assert_equal(e2.kind(e2.get(0, "id")), J_NULL)
    assert_equal(nl.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}', fp), "", "a notification is still unanswered")
    print("mcp: initialize, tools/list, tools/call, errors, notifications, ping, resources: ok")
