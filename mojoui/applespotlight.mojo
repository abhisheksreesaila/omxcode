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
from std.collections import Dict
from mojoui.files import private_write
from mojoui import libc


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


# ---------------------------------------------------------------- (goal 101 review, D-8957) what the index holds, reconciled
# Spotlight keeps an app's items until the app removes them, across restarts and whatever happened while it was closed. A
# SpotBook is what this app put in one domain (item id → the revision it indexed), kept in a small file of the app's own,
# so each sync sends only what changed and removes what is gone. With no file (the first start, a lost settings folder) the
# domain is wiped first and everything indexed again. Private items (a locked note) are removed at the first sync of every
# session whether the book knew them or not, and again whenever they change. Item ids carry a scope ("<scope>:<id>": one
# per document file), so two files never collide and one never removes the other's.
#
#   var book = SpotBook(config_dir("app") + "/spotlight/" + scope + ".txt", scope)
#   var plan = book.plan(live, 64)          # live: [SpotLive(id, revision, private)], at most 64 to index this time
#   if plan.wipe: spotlight_remove([], book.domain) …; spotlight_remove(plan.remove …); spotlight_index(items for plan.index …)
#   book.landed(plan) once the system took it (book.lost() when it refused: the next sync wipes and starts over)



@fieldwise_init
struct SpotLive(Copyable, Movable):
    var id: String  # the app's own id (unscoped)
    var revision: Int
    var private: Bool  # never in the index (a locked note)


struct SpotPlan(Copyable, Movable):
    var wipe: Bool  # remove the whole domain first (the book was lost)
    var remove: List[String]  # app ids to take out
    var index: List[String]  # app ids to (re)index, at most the limit
    var revisions: List[Int]  # their revisions
    var more: Bool  # more wait to be indexed after these

    def __init__(out self):
        self.wipe = False
        self.remove = List[String]()
        self.index = List[String]()
        self.revisions = List[Int]()
        self.more = False

    def empty(self) -> Bool:
        return not self.wipe and len(self.remove) == 0 and len(self.index) == 0


struct SpotBook(Movable):
    var path: String  # "": kept in memory only
    var scope: String
    var domain: String  # the app's domain for this document file
    var held: Dict[String, Int]  # app id → revision in the index
    var known: Bool  # the book was read from its file (False: the index may hold anything: wipe)
    var privates_done: Dict[String, Int]  # private ids removed this session, at their revision

    def __init__(out self, path: String, scope: String, base_domain: String = "notes"):
        self.path = path
        self.scope = scope
        self.domain = base_domain + "-" + scope
        self.held = Dict[String, Int]()
        self.known = False
        self.privates_done = Dict[String, Int]()
        if path == "":
            return
        try:
            var text = String("")
            with open(path, "r") as f:
                text = f.read()
            self.known = True
            for line in text.split("\n"):
                var l = String(line)
                var tab = l.find("\t")
                if tab > 0:
                    try:
                        self.held[String(l[byte=0:tab])] = Int(String(l[byte = tab + 1 :]))
                    except:
                        pass
        except:
            self.known = False

    def item(self, id: String) -> String:
        """The id the system index holds for app id `id`."""
        return self.scope + ":" + id

    def app_id(self, item: String) -> String:
        """The app id of an item id of this scope ("" for another scope's)."""
        var p = self.scope + ":"
        return String(item[byte = p.byte_length() :]) if item.startswith(p) else String("")

    def plan(self, live: List[SpotLive], limit: Int) -> SpotPlan:
        var p = SpotPlan()
        p.wipe = not self.known
        var alive = Dict[String, Int]()
        for ref n in live:
            alive[n.id] = 1
            if n.private:
                if n.id in self.held or self.privates_done.get(n.id, -1) != n.revision:
                    p.remove.append(n.id)
                continue
            if not p.wipe and self.held.get(n.id, -1) == n.revision:
                continue
            if len(p.index) < limit:
                p.index.append(n.id)
                p.revisions.append(n.revision)
            else:
                p.more = True
        if not p.wipe:
            for e in self.held.items():
                if e.key not in alive:
                    p.remove.append(e.key)
        return p^

    def landed(mut self, p: SpotPlan, live: List[SpotLive]):
        """The system took plan `p`: the book says so, on disk too."""
        if p.wipe:
            self.held.clear()
            self.known = True
        for id in p.remove:
            if id in self.held:
                try:
                    _ = self.held.pop(id)
                except:
                    pass
        for ref n in live:
            if n.private and n.id in p.remove:
                self.privates_done[n.id] = n.revision
        for k in range(len(p.index)):
            self.held[p.index[k]] = p.revisions[k]
        self.save()

    def forget(mut self, id: String):
        """App id `id` changed in a way its revision doesn't show (a picture's words came): indexed again next time."""
        if id in self.held:
            try:
                _ = self.held.pop(id)
            except:
                pass

    def lost(mut self):
        """The system refused a call: nothing the book says can be trusted; the next plan wipes."""
        self.held.clear()
        self.known = False
        self.save_gone()

    def save(self):
        if self.path == "":
            return
        var text = String("")
        for e in self.held.items():
            text += e.key + "\t" + String(e.value) + "\n"
        _ = private_write(self.path, text)  # (written whole, readable by the person only)

    def save_gone(self):
        if self.path != "":
            _ = libc.unlink(self.path)
