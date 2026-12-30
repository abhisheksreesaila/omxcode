# mojoui.actioncli (goal 102): an app's actions (mojoui.actions) as a command line, for people and scripts, the same calls
# MCP makes (mojoui.mcp) with the same performer. Only the actions a windowless transport can do (Action.headless).
#
#   <app> tools                          every tool: name, what it does, its parameters
#   <app> do <tool> key=value …          one call; a value is read as its parameter's type (integer, number, true/false)
#   <app> do <tool> --json '{"k": 1}'    the arguments as one JSON object
#   … --out json                         the result's JSON instead of its words ({"text": …} for a text-only tool)
#
# Exit codes: 0 done, 1 the app refused or failed (the reason on stderr), 2 a call that doesn't fit the tool (unknown tool or
# parameter, missing, wrong type: the reason on stderr), 64 usage.

from mojoui.actions import Actions, Action, ActionResult, P_STRING, P_INTEGER, P_NUMBER, P_BOOLEAN, R_JSON
from mojoui.mcp import ActionPerformer, write_all
from mojoui.json import json_string

comptime EXIT_REFUSED = 1
comptime EXIT_BAD_CALL = 2
comptime EXIT_USAGE = 64


def err_line(line: String):
    """A line on stderr (stdout carries only results, so scripts can read them)."""
    write_all(2, line + "\n")


def tools_text(actions: Actions) -> String:
    """`tools`: one block per headless action."""
    var out = String("")
    for ref a in actions.list:
        if not a.headless():
            continue
        out += a.name + ("  (changes your data)" if a.writes else "") + "\n    " + a.description + "\n"
        for ref p in a.params:
            var kind = "text" if p.kind == P_STRING else ("whole number" if p.kind == P_INTEGER else ("number" if p.kind == P_NUMBER else "true or false"))
            out += "    " + p.name + "=<" + kind + ">" + ("" if p.required else " (optional)") + ("  one of: " + ", ".join(p.choices) if len(p.choices) > 0 else "") + ("  " + p.description if p.description != "" else "") + "\n"
    return out


def args_json(a: Action, words: List[String]) raises -> String:
    """key=value words as the call's JSON object, each value as its parameter's type."""
    var out = String("")
    for w in words:
        var eq = w.find("=").or_else(-1)
        if eq <= 0:
            raise Error("“" + w + "” isn't key=value")
        var key = String(w[byte=0:eq])
        var value = String(w[byte = eq + 1 :])
        var k = a.param(key)
        if k < 0:
            raise Error(a.title + " has no parameter “" + key + "”")
        var kind = a.params[k].kind
        var lit: String
        if kind == P_STRING:
            lit = json_string(value)
        elif kind == P_BOOLEAN:
            if value != "true" and value != "false":
                raise Error(key + " is true or false, not “" + value + "”")
            lit = value
        elif kind == P_INTEGER:
            try:
                lit = String(Int(value))
            except:
                raise Error(key + " is a whole number, not “" + value + "”")
        else:
            try:
                lit = String(Float64(value))
            except:
                raise Error(key + " is a number, not “" + value + "”")
        out += ("," if out != "" else "") + json_string(key) + ":" + lit
    return "{" + out + "}"


def run_command[P: ActionPerformer](actions: Actions, args: List[String], mut performer: P, source: String = "Command line") -> Int:
    """`args` from the word after the program's name: tools | do <tool> …. Prints the result; returns the exit code."""
    if len(args) == 0 or (args[0] != "tools" and args[0] != "do"):
        err_line("usage: tools | do <tool> [key=value … | --json '{…}'] [--out json]")
        return EXIT_USAGE
    if args[0] == "tools":
        if len(args) > 1:
            err_line("tools takes no other words")
            return EXIT_USAGE
        print(tools_text(actions), end="", flush=True)
        return 0
    if len(args) < 2:
        err_line("usage: do <tool> [key=value … | --json '{…}'] [--out json]  (`tools` lists them)")
        return EXIT_USAGE
    var name = args[1]
    var k = actions.find(name)
    if k < 0 or not actions.list[k].headless():
        err_line("There's no tool “" + name + "” here (`tools` lists them).")
        return EXIT_BAD_CALL
    var words = List[String]()
    var json = String("")
    var given = False  # (--json was given, even empty: an empty object isn't assumed)
    var out_json = False
    var i = 2
    while i < len(args):
        if args[i] == "--json" and i + 1 < len(args):
            json = args[i + 1]
            given = True
            i += 2
        elif args[i] == "--out":
            if i + 1 >= len(args) or (args[i + 1] != "json" and args[i + 1] != "text"):
                err_line("--out is json or text")
                return EXIT_USAGE
            out_json = args[i + 1] == "json"
            i += 2
        elif args[i] == "--json" or args[i].startswith("--"):
            err_line("“" + args[i] + "” isn't understood (--json '{…}', --out json|text)")
            return EXIT_USAGE
        else:
            words.append(args[i])
            i += 1
    try:
        if not given:
            json = args_json(actions.list[k], words)
        elif String(json.strip()) == "":
            raise Error("--json needs a JSON object ('{}' for none)")
        elif len(words) > 0:
            raise Error("give the arguments as key=value or as --json, not both")
        var call = actions.call(name, json, source)
        var r = performer.perform(call)
        if not r.ok:
            err_line(r.text)
            return EXIT_REFUSED
        if out_json:
            print(r.json if r.json != "" else '{"text":' + json_string(r.text) + "}", flush=True)  # (a text-only action: its words as JSON)
        else:
            print(r.text, flush=True)
        return 0
    except e:
        err_line(String(e))
        return EXIT_BAD_CALL
