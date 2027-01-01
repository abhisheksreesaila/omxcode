# mojoui.appleintents: App Intents for omxcode apps (goal 83 M4): actions an app offers to Shortcuts, Spotlight and Siri
# ("Add note", "Search notes"), answered by the Mojo app's own update(). The intents themselves are a small Swift file
# the app owns (examples/<app>/Intents.swift: App Intents' titles and phrases are compile-time constants), listed in
# examples/<app>/swift after `intents`; scripts/swift_bridge.sh builds it into the bridge and writes the
# Metadata.appintents the system reads. Each intent's perform() asks the app through the bridge's inbox:
#
#   intents_listen()                         # at start: this app answers intents (until then they say "not ready")
#   in update() on App.jobs_message (Swift wakes the host when a request comes):
#       for r in intents_next(): intent_reply(r.id, answer_for(r.kind, r.text))    # within 10 s, else a timeout
#   intent_run("add", "Buy oat milk")        # performs the app's own intent in-process, as the system would (a check)
#   intents_in_bundle()                      # the intents this app's bundle declares (its Metadata.appintents)
# Linux and Macs without the bridge: intents_listen says why; the rest do nothing.

from std.os.path import isfile
from mojoui.swiftbridge import swift_why, swift_call, swift_has, SwiftStream
from mojoui.json import Json, J_OBJECT
from mojoui import libc
from mojoui.actions import Actions, Action, P_STRING, P_INTEGER, P_NUMBER, P_BOOLEAN
from mojoui.utf8 import capital


@fieldwise_init
struct IntentRequest(Copyable, Movable):
    var id: Int  # the answer goes back with it (intent_reply)
    var kind: String  # the word the app's intent asks with ("add", "search", …)
    var text: String  # the intent's parameter


def intents_why() -> String:
    var bridge = swift_why()
    if bridge != "":
        return "App Intents: " + bridge
    if not swift_has("omx_intents_listen"):
        return "this build's Swift bridge has no App Intents module (add `intents` and the app's Intents.swift to examples/<app>/swift)"
    return ""


def intents_listen() -> String:
    """This app answers its intents from now on; "" when done, else why not."""
    var why = intents_why()
    if why == "":
        _ = swift_call("omx_intents_listen", 1)
    return why


def intents_next() -> List[IntentRequest]:
    """Every intent request waiting for an answer, oldest first."""
    var out = List[IntentRequest]()
    if not swift_has("omx_intent_next"):
        return out^
    var cap = 1024
    var buf = List[UInt8](length=cap, fill=0)
    var id_cell = List[Int](length=1, fill=0)
    while True:
        var n = swift_call("omx_intent_next", Int(buf.unsafe_ptr()), cap, Int(id_cell.unsafe_ptr()))
        if n < 0:
            break
        if n > cap:
            cap = n + 256
            buf = List[UInt8](length=cap, fill=0)
            continue
        var bytes = List[UInt8](capacity=n)
        for i in range(n):
            bytes.append(buf[i])
        var body = String(unsafe_from_utf8=bytes)
        var nl = body.find("\n").or_else(-1)
        var kind = String(body[byte=0:nl]) if nl >= 0 else body
        var text = String(body[byte = nl + 1 :]) if nl >= 0 else String("")
        out.append(IntentRequest(id_cell[0], kind^, text^))
    _ = len(id_cell)
    return out^


def intent_reply(id: Int, answer: String) -> Bool:
    """The answer to request `id` (what Shortcuts or Siri shows); False when it already timed out."""
    var a = answer
    var r = swift_call("omx_intent_reply", id, Int(a.unsafe_ptr()), a.byte_length())
    _ = a.byte_length()
    return r == 0


def intent_run(kind: String, text: String) -> SwiftStream:
    """Performs the app's own intent of that kind in-process, as the system would; its answer comes as the FINAL event
    (once update() has answered the request it makes)."""
    var k = kind
    var t = text
    var h = swift_call("omx_intent_run", Int(k.unsafe_ptr()), k.byte_length(), Int(t.unsafe_ptr()), t.byte_length())
    _ = k.byte_length()
    _ = t.byte_length()
    return SwiftStream(h)


def intents_in_bundle() -> List[String]:
    """The intents this app's bundle declares to the system (Contents/Resources/Metadata.appintents), by type name."""
    var out = List[String]()
    var path = libc.exe_dir() + "/../Resources/Metadata.appintents/extract.actionsdata"
    if not isfile(path):
        return out^
    try:
        var j = Json.parse(String(open(path, "r").read()))
        var actions = j.get(0, "actions")
        if actions >= 0 and j.kind(actions) == J_OBJECT:
            for i in range(j.size(actions)):
                out.append(j.key(actions, i))
    except:
        pass
    return out^


# ---------------------------------------------------------------- (goal 101) App Intents and Info.plist from an app's registry
# App Intents' titles, parameters and phrases are compile-time constants (the system reads them from Metadata.appintents,
# which the Swift compiler's constant values make), so an app's intents are Swift source. These write that source, and the
# Info.plist lines for the Services menu, from mojoui.actions' registry: the app declares an action once, in Mojo.
# examples/<app>/gen_apple.mojo calls them and a check fails when the committed files differ (scripts/gen_apple.sh).



def swift_literal(s: String) -> String:
    """`s` as a Swift string literal."""
    var out = String('"')
    for c in s.codepoint_slices():
        if c == '"':
            out += '\\"'
        elif c == "\\":
            out += "\\\\"
        elif c == "\n":
            out += "\\n"
        elif c == "\t":
            out += "\\t"
        elif c == "\r":
            out += "\\r"
        else:
            out += c
    return out + '"'


def intent_type(name: String) -> String:
    """An action's intent type: add_note → AddNoteIntent."""
    var out = String("")
    for part in name.split("_"):
        var p = String(part)
        if p != "":
            out += capital(p)
    return out + "Intent"


def _swift_type(kind: Int) -> String:
    if kind == P_INTEGER:
        return "Int"
    if kind == P_NUMBER:
        return "Double"
    if kind == P_BOOLEAN:
        return "Bool"
    return "String"


def _from_json(kind: Int, key: String, required: Bool) -> String:
    """Swift reading parameter `key` of this kind out of `a` ([String: Any], JSONSerialization's)."""
    var k = swift_literal(key)
    var v: String
    if kind == P_INTEGER:
        v = "(a[" + k + "] as? NSNumber)?.intValue"
    elif kind == P_NUMBER:
        v = "(a[" + k + "] as? NSNumber)?.doubleValue"
    elif kind == P_BOOLEAN:
        v = "(a[" + k + "] as? NSNumber)?.boolValue"
    else:
        v = "a[" + k + "] as? String"
    if not required:
        return v
    var zero = String('""') if kind == P_STRING else (String("false") if kind == P_BOOLEAN else String("0"))
    return "(" + v + ") ?? " + zero


def intents_swift(actions: Actions, source: String) raises -> String:
    """The Swift file of an app's App Intents: one AppIntent per action, each perform() asking the app's update() through the
    bridge's inbox with its arguments as one JSON object (mojoui.actiondesk checks them); an AppShortcut (Siri, Spotlight)
    per action with a phrase; omxIntentsRegister for in-process runs (intent_run). `source`: the command that writes it."""
    var s = String("// GENERATED from ") + actions.app + "'s action registry by mojoui.appleintents.intents_swift (goal 101): don't edit.\n"
    s += "// Regenerate: " + source + "\n"
    s += "// Each perform() sends the action's name and its arguments as JSON to the app's update() (omxIntentAsk, bridge/swift/AppleIntents.swift).\n"
    s += "import AppIntents\nimport Foundation\n"
    var shortcuts = String("")
    var runners = String("")
    var n_short = 0
    for ref a in actions.list:
        var t = intent_type(a.name)
        s += "\nstruct " + t + ": AppIntent {\n"
        s += "    static var title: LocalizedStringResource = " + swift_literal(a.title) + "\n"
        s += "    static var description = IntentDescription(" + swift_literal(a.description) + ")\n"
        s += "    static var openAppWhenRun: Bool = " + ("true" if a.opens else "false") + "\n"
        for ref p in a.params:
            var desc = p.description
            if len(p.choices) > 0:
                desc += (" " if desc != "" else "") + "(" + ", ".join(p.choices) + ")"
            s += "    @Parameter(title: " + swift_literal(p.title) + (", description: " + swift_literal(desc) if desc != "" else String("")) + ") var p_" + p.name + ": " + _swift_type(p.kind) + ("" if p.required else "?") + "\n"
        s += "\n    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {\n"
        s += "        var args: [String: Any] = [:]\n"
        for ref p in a.params:
            if p.required:
                s += "        args[" + swift_literal(p.name) + "] = p_" + p.name + "\n"
            else:
                s += "        if let v = p_" + p.name + " { args[" + swift_literal(p.name) + "] = v }\n"
        s += "        let answer = await omxIntentAsk(" + swift_literal(a.name) + ", omxActionArgs(args))\n"
        s += "        omxIntentKeep(" + swift_literal(a.name) + ", answer)\n"
        s += "        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))\n    }\n}\n"
        runners += "    omxIntentRunners[" + swift_literal(a.name) + "] = { json in\n        let a = omxArgsFrom(json)\n        let i = " + t + "()\n"
        for ref p in a.params:
            runners += "        i.p_" + p.name + " = " + _from_json(p.kind, p.name, p.required) + "\n"
        runners += "        _ = a.count\n        _ = try? await i.perform()\n        return omxIntentLast(" + swift_literal(a.name) + ")\n    }\n"
        if a.phrase != "":
            if a.phrase.find("{app}").or_else(-1) < 0:
                raise Error(a.name + ": a Siri phrase must name the app ({app})")
            n_short += 1
            var ph = swift_literal(a.phrase).replace("{app}", "\\(.applicationName)")
            shortcuts += "        AppShortcut(intent: " + t + "(), phrases: [" + ph + "], shortTitle: " + swift_literal(a.title) + ", systemImageName: " + swift_literal(a.icon if a.icon != "" else String("app")) + ")\n"
    if n_short > 10:
        raise Error("App Shortcuts: at most 10 actions with a phrase (" + String(n_short) + ")")
    if n_short > 0:
        s += "\nstruct OmxAppShortcuts: AppShortcutsProvider {\n    static var appShortcuts: [AppShortcut] {\n" + shortcuts + "    }\n}\n"
    s += "\n/// How omx_intent_run performs each intent in-process, as the system would (a check's path without Shortcuts).\nfunc omxIntentsRegister() {\n" + runners + "}\n"
    return s^


def services_plist(actions: Actions) -> String:
    """Info.extra.plist lines (scripts/build.sh plist_extra, one key per line): the Services menu item that sends selected text
    to the selection action (NSUserData names it; the AppKit host's omxService:userData:error: posts it), and Siri's
    other name for the app (the app's title: the bundle is named after its folder). "HelloMojo" becomes the bundle's name."""
    var out = String("")
    if actions.selection != "" and actions.selection_title != "":
        out += ("\t<key>NSServices</key><array><dict><key>NSMenuItem</key><dict><key>default</key><string>" + _xml(actions.selection_title)
                + "</string></dict><key>NSMessage</key><string>omxService</string><key>NSPortName</key><string>HelloMojo</string>"
                + "<key>NSSendTypes</key><array><string>public.utf8-plain-text</string><string>NSStringPboardType</string></array>"
                + "<key>NSUserData</key><string>" + _xml(actions.selection) + "</string><key>NSRequiredContext</key><dict/></dict></array>\n")
    if actions.activity != "":
        out += "\t<key>NSUserActivityTypes</key><array><string>" + _xml(actions.activity) + "</string></array>\n"
    if actions.app != "":
        out += "\t<key>INAlternativeAppNames</key><array><dict><key>INAlternativeAppName</key><string>" + _xml(actions.app) + "</string></dict></array>\n"
    return out^


def _xml(s: String) -> String:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
