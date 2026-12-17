# mojoui.mcp's interop demo (goal 102 M1): a stdio MCP server over a small registry, for the MCP Inspector and real clients.
#   pixi run mojo build -j 6 -I . -I vendor tests/mcp_demo.mojo -o build/mcp_demo
#   npx -y @modelcontextprotocol/inspector --cli build/mcp_demo --method tools/list
from mojoui.actions import Actions, Action, ActionCall, ActionResult
from mojoui.mcp import serve_stdio, ActionPerformer, ResourceProvider, ResourceText, resource_entry
from mojoui.json import json_string


def demo_actions() raises -> Actions:
    var a = Actions("mojoui-demo")
    a.add(Action("echo", "Echo", "Says the text back.").text("text", "Text", "What to say back"))
    a.add(Action("add", "Add", "Adds two whole numbers.").integer("a", "A", "The first number").integer("b", "B", "The second number").returns_json())
    a.add(Action("list_things", "List things", "Lists the things kept so far.").returns_json())
    a.add(Action("keep_thing", "Keep thing", "Keeps one more thing (for this run).").text("name", "Name", "The thing's name").changes_data())
    a.add(Action("open_window", "Open window", "Opens the app's window.").opens_app())
    return a^


struct Demo(ActionPerformer, ResourceProvider, Movable):
    var things: List[String]

    def __init__(out self):
        self.things = [String("apple"), String("pear")]

    def perform(mut self, call: ActionCall) -> ActionResult:
        if call.name == "echo":
            return ActionResult.done(call.text("text"))
        if call.name == "add":
            var s = call.integer("a") + call.integer("b")
            return ActionResult.data(String(call.integer("a")) + " + " + String(call.integer("b")) + " = " + String(s), '{"sum":' + String(s) + "}")
        if call.name == "list_things":
            var j = String("[")
            for i in range(len(self.things)):
                j += ("," if i > 0 else "") + '{"name":' + json_string(self.things[i]) + "}"
            return ActionResult.data(String(len(self.things)) + " things", j + "]")
        if call.name == "keep_thing":
            self.things.append(call.text("name"))
            return ActionResult.done("Kept “" + call.text("name") + "” (asked by " + call.source + ")")
        return ActionResult.failed("Not here: " + call.name)

    def has_resources(self) -> Bool:
        return True

    def list_resources(mut self, cursor: String) -> Tuple[String, String]:
        var s = String("[")
        for i in range(len(self.things)):
            s += ("," if i > 0 else "") + resource_entry("thing:///" + String(i), self.things[i], "text/plain")
        return (s + "]", String(""))

    def read_resource(mut self, uri: String, source: String) raises -> ResourceText:
        if uri.startswith("thing:///"):
            var i = Int(String(uri[byte=9:]))
            if 0 <= i < len(self.things):
                return ResourceText(uri, "text/plain", "A thing called " + self.things[i] + ".")
        raise Error("no thing at " + uri)


def main() raises:
    var demo = Demo()
    var res = Demo()  # (the resources list the things this run started with)
    serve_stdio(demo_actions(), demo, res, "0.1.0", "A demo of mojoui actions as MCP tools.")
