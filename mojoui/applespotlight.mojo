# mojoui.applespotlight (goal 101): an app's items in macOS Spotlight (Core Spotlight) through the Swift bridge (bridge module
# `spotlight`), so a Spotlight search finds them and opening a result opens the item in the app: the AppKit host turns the
# result into a call of the app's opener action (mojoui.actions: Actions.opener with the item's id). Also the item open now as
# the app's current NSUserActivity (Handoff to the person's other Macs; its type in Info.plist NSUserActivityTypes).
#
#   spotlight_why()                                         "" when the index takes items here, else why not
#   var s = spotlight_index([SpotItem("12", "Groceries", "oat milk…", "Page")], "notes")   # a SwiftStream: FINAL "1 indexed"
#   spotlight_remove(["12"], "notes"); spotlight_remove([], "notes")     # the whole domain
#   spotlight_query("oat milk")                              # FINAL: this app's ids in the system index holding the words
#   activity_current("com.example.note", "Groceries", "12"); activity_now()   # Handoff's current item ("" type: none)
# Linux and Macs without the bridge: spotlight_why says why; the streams end at once with nothing.

from mojoui.swiftbridge import swift_why, swift_call, swift_has, swift_text_n, SwiftStream
from mojoui.json import json_string


@fieldwise_init
struct SpotItem(Copyable, Movable):
    var id: String  # stable: what the opener gets back
    var title: String
    var text: String  # the words Spotlight matches (the first 300 characters show under the title)
    var kind: String  # a word for the kind ("Page"), shown by Spotlight


def spotlight_why() -> String:
    var bridge = swift_why()
    if bridge != "":
        return "Spotlight: " + bridge
    if not swift_has("omx_spotlight_index"):
        return "this build's Swift bridge has no Spotlight module (add `spotlight` to examples/<app>/swift)"
    if swift_call("omx_spotlight_ok") != 1:
        return "Spotlight indexing isn't available on this Mac"
    return ""


def _call2(name: String, a: String, b: String) -> SwiftStream:
    var x = a
    var y = b
    var h = swift_call(name, Int(x.unsafe_ptr()), x.byte_length(), Int(y.unsafe_ptr()), y.byte_length())
    _ = x.byte_length()
    _ = y.byte_length()
    return SwiftStream(h)


def spotlight_index(items: List[SpotItem], domain: String) -> SwiftStream:
    """Puts (or replaces) these items in the system's index, in a domain of the app's (one call for many)."""
    var j = String("[")
    for i in range(len(items)):
        ref t = items[i]
        j += ("," if i > 0 else "") + '{"id":' + json_string(t.id) + ',"title":' + json_string(t.title) + ',"text":' + json_string(t.text) + ',"kind":' + json_string(t.kind) + "}"
    return _call2("omx_spotlight_index", j + "]", domain)


def spotlight_remove(ids: List[String], domain: String) -> SwiftStream:
    """Takes these items out of the index ([]: every item of the domain)."""
    var j = String("[")
    for i in range(len(ids)):
        j += ("," if i > 0 else "") + json_string(ids[i])
    return _call2("omx_spotlight_remove", j + "]", domain)


def spotlight_query(words: String) -> SwiftStream:
    """This app's items in the system index holding every word (FINAL: their ids, one per line)."""
    var w = words
    var h = swift_call("omx_spotlight_query", Int(w.unsafe_ptr()), w.byte_length())
    _ = w.byte_length()
    return SwiftStream(h)


def activity_current(kind: String, title: String, id: String):
    """The item open now as the app's current activity (Handoff; kind "": none)."""
    if not swift_has("omx_activity_current"):
        return
    var a = kind
    var b = title
    var c = id
    _ = swift_call("omx_activity_current", Int(a.unsafe_ptr()), a.byte_length(), Int(b.unsafe_ptr()), b.byte_length(), Int(c.unsafe_ptr()), c.byte_length())
    _ = a.byte_length()
    _ = b.byte_length()
    _ = c.byte_length()


def activity_now() -> String:
    """The current activity as "type<TAB>title<TAB>id" ("" none)."""
    if not swift_has("omx_activity_title"):
        return ""
    return swift_text_n("omx_activity_title", 0)
