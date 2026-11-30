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
        var nl = body.find("\n")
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
