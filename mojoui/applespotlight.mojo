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
    if not swift_has("omx_spotlight_sync"):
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


# ---------------------------------------------------------------- (goal 101 review 2, D-8963) what the index holds, in memory
# Spotlight keeps an app's items until the app removes them. SpotIndex tracks, for one document file, what this session put
# in its domain (`notes-<scope>`, items `<scope>:<id>`; the scope is the file's, so files never collide). Nothing is kept on
# disk: the first sync of every launch wipes the domain and indexes everything again (notes deleted or locked while the app
# was closed, or by a second copy of it, go with the wipe); later syncs send only what changed. The heavy part (reading the
# notes, their pictures' words, indexing) is one call, spotlight_sync, run in a Swift Task off the UI thread.
#
#   var ix = SpotIndex(String(fnv(db_path)))
#   if ix.may_send(now): var p = ix.plan(live); if not p.empty(): ix.sent(p); stream = spotlight_sync(request built from p)
#   on its FINAL: ix.landed(p, indexed pairs); on an ERROR (whenever it came) then END: ix.refused(p, now)   (backoff 2 s … 5 min)
#   ix.picture(name): a picture's words came: notes holding it are indexed again at the next sync (even one already in flight)



@fieldwise_init
struct SpotLive(Copyable, Movable):
    var id: String  # the app's own id (unscoped)
    var revision: Int
    var private: Bool  # never in the index (a locked note)


struct SpotPlan(Copyable, Movable):
    var wipe: Bool  # the first sync of a launch: wipe the domain, index every non-private item
    var remove: List[String]  # app ids to take out
    var index: List[String]  # app ids to (re)index (all of them when wipe)
    var pictures: List[String]  # pictures whose words came: the items holding them are indexed again

    def __init__(out self):
        self.wipe = False
        self.remove = List[String]()
        self.index = List[String]()
        self.pictures = List[String]()

    def empty(self) -> Bool:
        return not self.wipe and len(self.remove) == 0 and len(self.index) == 0 and len(self.pictures) == 0


struct SpotIndex(Movable):
    var scope: String
    var domain: String
    var held: Dict[String, Int]  # app id → the revision Spotlight has (this session)
    var started: Bool  # the launch's wipe-and-index landed
    var busy: Bool  # a sync is in flight
    var pictures: List[String]  # picture names waiting for the next sync
    var pictures_since_ns: Int  # when the oldest of them came (0: none waiting)
    var picture_set: Dict[String, Int]  # (review 4, D-8986) the same names, for membership without a scan
    var backoff_ns: Int  # the wait after the next refusal
    var retry_at_ns: Int  # no sync before this (a refusal's backoff)
    var refusals: Int

    def __init__(out self, scope: String, base_domain: String = "notes"):
        self.scope = scope
        self.domain = base_domain + "-" + scope
        self.held = Dict[String, Int]()
        self.started = False
        self.busy = False
        self.pictures = List[String]()
        self.pictures_since_ns = 0
        self.picture_set = Dict[String, Int]()
        self.backoff_ns = 2_000_000_000
        self.retry_at_ns = 0
        self.refusals = 0

    def item(self, id: String) -> String:
        return self.scope + ":" + id

    def app_id(self, item: String) -> String:
        """The app id of an item id of this scope ("" for another scope's)."""
        var p = self.scope + ":"
        return String(item[byte = p.byte_length() :]) if item.startswith(p) else String("")

    def may_send(self, now: Int) -> Bool:
        return not self.busy and now >= self.retry_at_ns

    def plan(self, live: List[SpotLive]) -> SpotPlan:
        var p = SpotPlan()
        p.wipe = not self.started
        var alive = Dict[String, Int]()
        for ref n in live:
            alive[n.id] = 1
            if n.private:
                if not p.wipe and n.id in self.held:
                    p.remove.append(n.id)
                continue
            if p.wipe or self.held.get(n.id, -1) != n.revision:
                p.index.append(n.id)
        if not p.wipe:
            for e in self.held.items():
                if e.key not in alive:
                    p.remove.append(e.key)
            p.pictures = self.pictures.copy()
        return p^

    def sent(mut self, p: SpotPlan, now: Int = 0):
        self.busy = True
        # (taken by this sync: the plan copied the whole waiting list in order, so it is the list's head; D-8986: no search)
        var rest = List[String]()
        for k in range(len(p.pictures), len(self.pictures)):
            rest.append(self.pictures[k])
        for name in p.pictures:
            if name in self.picture_set:
                try:
                    _ = self.picture_set.pop(name)
                except:
                    pass
        self.pictures = rest^
        if len(self.pictures) > 0:
            self.pictures_since_ns = now

    def landed(mut self, p: SpotPlan, ids: List[String], revisions: List[Int], gone: List[String] = List[String]()):
        """The system took plan `p`; `ids`/`revisions`: what it indexed, as read when it ran; `gone`: ids it was asked to index but
        found locked or deleted, and took out (review 4, D-8987)."""
        self.busy = False
        if p.wipe:
            self.held.clear()
            self.started = True
        for id in p.remove:
            if id in self.held:
                try:
                    _ = self.held.pop(id)
                except:
                    pass
        for k in range(len(ids)):
            self.held[ids[k]] = revisions[k]
        for id in gone:
            if id in self.held:
                try:
                    _ = self.held.pop(id)
                except:
                    pass
        self.backoff_ns = 2_000_000_000
        self.retry_at_ns = 0  # (review 3: a landing ends any backoff)
        self.refusals = 0

    def refused(mut self, p: SpotPlan, now: Int):
        """The system refused (an ERROR at any point of the call): nothing of `p` counts; tried again after a backoff that
        doubles up to 5 minutes; its pictures wait again."""
        self.busy = False
        self.refusals += 1
        self.retry_at_ns = now + self.backoff_ns
        self.backoff_ns = min(self.backoff_ns * 2, 300_000_000_000)
        for name in p.pictures:
            self.picture(name, now)
        for id in p.remove:  # (a removal that may not have happened: asked again at the next plan)
            if id not in self.held:
                self.held[id] = -1

    def picture(mut self, name: String, now: Int = 0):
        if name not in self.picture_set:
            if len(self.pictures) == 0:
                self.pictures_since_ns = now
            self.pictures.append(name)
            self.picture_set[name] = 1

    def pictures_due(self, now: Int, reading: Bool) -> Bool:
        """(review 4, D-8984) Waiting pictures deserve a sync of their own: 50 of them, or the oldest 10 s old, or the reader done.
        While a long scan goes on, words reach Spotlight every 50 pictures or 10 s, not only at its end."""
        if len(self.pictures) == 0:
            return False
        return len(self.pictures) >= 50 or now - self.pictures_since_ns >= 10_000_000_000 or not reading


def spotlight_sync(request_json: String) -> SwiftStream:
    """One sync (bridge module `spotlight`): the request's wipe, removals and query, in a Swift Task (FINAL: {"indexed":
    [[id, revision], …], "removed": n, "wiped": bool})."""
    var r = request_json
    var h = swift_call("omx_spotlight_sync", Int(r.unsafe_ptr()), r.byte_length())
    _ = r.byte_length()
    return SwiftStream(h)


def take_owner_lock(path: String) -> Int:
    """(goal 101 review 3, D-8975) The one process allowed to write a document file's Spotlight domain: an exclusive flock on a
    lock file of the app's (made 0600 when missing), held until the process ends however it ends. The descriptor (keep it
    open), or -1 when another process holds it."""
    var fd = libc.open_append(path)
    if fd < 0:
        return -1
    if libc.flock(fd, 2 + 4) != 0:
        _ = libc.close(fd)
        return -1
    return fd
