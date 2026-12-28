# mojoui.publish: "Publish to server…": an .omx investigation sent from the desktop to an omxplorer Server, which answers
# with a link anyone can open (robotics round 1, S1; scripts/omx-publish does the same from a terminal). Two steps, so
# nothing is shared before the person has seen what the server can't find: Check, then Publish.
#
#   var pub = PublishPanel(PUBLISH_MSG)              # PUBLISH_MESSAGES from there; one in the app's state
#   self.pub.begin(path, title)                      # the dialog opens for the file that was just saved
#   if self.pub.open: out.append(self.pub.view())    # among the overlays
#   if self.pub.event(e): …                          # update(): True: it was the panel's; pub.copied: a link to put on the clipboard
#   if self.pub.poll(): self.version += 1            # when a job's end wakes the app (App.jobs_message)
#
# The team key is typed masked, or comes from the system keyring (mojoui.secrets), one entry per server address, so a key is
# never sent to another server than the one it was typed for. It is kept there once a check has shown it to be right, never
# in a file, a message or the log. The keyring and the network are asked in a job, never on the UI thread. For a desktop app
# only: on a server this would send requests from the server's own network to wherever a visitor says.

from std.os.path import getsize
from omxcore import Job, JobBody, JobCtl, JOB_RUNNING
from mojoui.effects import AutoTransport
from mojoui.app import Event
from mojoui.http import Request, Url, POST, uri_component
from mojoui.json import Json
from mojoui.overlays import Dialog
from mojoui.secrets import SecretStore
from mojoui.shared import environment
from mojoui.uijobs import start_ui_job
from mojoui.view import View, Text, TextField, Button, HStack, VStack, Spacer, CAPTION, PROMINENT, CENTER, START, TONE_WARN, TONE_GOOD, TONE_STRONG

comptime PUBLISH_MESSAGES = 8
comptime _SERVER = 0
comptime _KEY = 1
comptime _CHECK = 2
comptime _PUBLISH = 3
comptime _COPY = 4
comptime _CLOSE = 5

comptime SERVICE = "omxplorer Server"  # the keyring's name for it
comptime MAX_BYTES = 256 * 1024 * 1024


def server_address(typed: String) raises -> String:
    """What was typed as the server's base address: http:// when it names no scheme, no path, no trailing slash."""
    var s = String(typed.strip())
    if s == "":
        raise Error("Type the server's address, such as http://10.0.0.5:8080")
    if s.find("://") < 0:
        s = "http://" + s
    while s.endswith("/"):
        var shorter = String(s.removesuffix("/"))
        s = shorter^
    var u = Url.parse(s)
    if u.target != "/" or s.find("@") >= 0:
        raise Error("Type only the server's address, such as http://10.0.0.5:8080")
    return s


@fieldwise_init
struct Published(Copyable, Movable):
    """What the server said to a check or a publish."""
    var error: String  # "": it worked
    var matched: List[String]  # files the investigation points at that are in the server's data folder
    var missing: List[String]
    var warning: String
    var link: String  # publish: the share link
    var note: String  # the key wasn't kept, and why

    def __init__(out self, error: String = ""):
        self.error = error
        self.matched = List[String]()
        self.missing = List[String]()
        self.warning = ""
        self.link = ""
        self.note = ""


def _names(j: Json, key: String) -> List[String]:
    var out = List[String]()
    var at = j.get(0, key)
    for k in range(j.size(at) if at >= 0 else 0):
        out.append(j.text(j.at(at, k)))
    return out^


def _ask(server: String, route: String, key: String, path: String) raises -> Json:
    """The file POSTed to one of the server's routes, and its JSON answer; raises in the person's words."""
    if Int(getsize(path)) > MAX_BYTES:
        raise Error("The file is over 256 MB, more than a server takes")
    var bytes: List[UInt8]
    with open(path, "r") as f:
        bytes = f.read_bytes()
    var body = String(unsafe_from_utf8=bytes)  # (bytes, not words: the transport sends them as they are)
    var r = AutoTransport.send(Request(0, POST, server + route, body).header("Authorization", "Bearer " + key)
                               .header("Content-Type", "application/octet-stream").timeout(120_000))
    if r.status == 0:
        raise Error("No answer from " + server + ": " + r.error)
    if r.status == 401:
        raise Error("The server didn't take that key")
    if r.status == 429:
        raise Error("The server is busy: try again in a minute")
    var j: Json
    try:
        j = Json.parse(r.text())
    except:
        raise Error(server + " doesn't answer like an omxplorer Server (status " + String(r.status) + ")")
    if r.status != 200:
        var why = j.text(j.get(0, "error"))
        raise Error("The server refused it: " + (why if why != "" else "status " + String(r.status)))
    return j^


struct PublishJob(JobBody):
    comptime Out = Published
    var server: String
    var typed: String
    var path: String
    var title: String
    var publish: Bool

    def __init__(out self, server: String, typed: String, path: String, title: String, publish: Bool):
        self.server = server
        self.typed = typed
        self.path = path
        self.title = title
        self.publish = publish

    def run(mut self, ctl: JobCtl) raises -> Published:
        var out = Published()
        try:
            var store = SecretStore(SERVICE)
            var key = String(self.typed.strip())
            if key == "":
                key = store.load(self.server)
            if key == "":
                return Published("Type the team key for " + self.server)
            for b in key.as_bytes():  # (it goes into a header: one word, nothing that could end the line)
                if b <= 0x20 or b >= 0x7F:
                    return Published("That doesn't look like a team key: it has a space or an odd character in it")
            if self.publish:
                var j = _ask(self.server, "/api/publish?title=" + uri_component(self.title), key, self.path)
                var url = j.text(j.get(0, "url"))
                if not url.startswith("/s/"):
                    return Published("The server published it but sent no link")
                out.link = self.server + url
            else:
                var j = _ask(self.server, "/api/publish/check", key, self.path)
                out.matched = _names(j, "matched_refs")
                out.matched.extend(_names(j, "matched_dirs"))
                out.missing = _names(j, "missing_refs")
                out.warning = j.text(j.get(0, "warning"))
                if self.typed != "":  # (right: kept for next time)
                    try:
                        store.save(self.server, key)
                    except e:
                        out.note = "The key wasn't kept: " + String(e)
        except e:
            return Published(String(e))
        return out^


struct PublishPanel(Movable):
    var base: Int
    var open: Bool
    var path: String
    var title: String
    var server: String
    var key: String  # as typed; forgotten when the panel closes or the link is there
    var checked: String  # the address the answer below is for ("": not checked)
    var answer: Published
    var copied: String  # a link for the app to put on the clipboard (it takes it and empties this)
    var publishing: Bool
    var asked: String  # the address the running job talks to
    var edited: Bool  # the address or the key changed while it ran: its check says nothing about what is typed now
    var job: Optional[Job[Published]]

    def __init__(out self, base: Int):
        self.base = base
        self.open = False
        self.path = ""
        self.title = ""
        self.server = environment("OMX_PUBLISH_SERVER")
        self.key = ""
        self.checked = ""
        self.answer = Published()
        self.copied = ""
        self.publishing = False
        self.asked = ""
        self.edited = False
        self.job = None

    def begin(mut self, path: String, title: String):
        self.open = True
        self.path = path
        self.title = title
        self.checked = ""
        self.answer = Published()

    def busy(self) -> Bool:
        return Bool(self.job)

    def event(mut self, e: Event) -> Bool:
        """The panel's own messages (base … base + PUBLISH_MESSAGES - 1); False: not one of them."""
        var m = e.message - self.base
        if m < 0 or m >= PUBLISH_MESSAGES:
            return False
        if m == _SERVER or m == _KEY:
            if m == _SERVER:
                self.server = e.text
            else:
                self.key = e.text
            self.edited = True
            if not self.busy():  # (another address or key: checked again before it can publish)
                self.checked = ""
                self.answer = Published()
        elif (m == _CHECK or m == _PUBLISH) and self.open and not self.busy() and (m == _CHECK or self.checked != ""):
            try:
                var to = server_address(self.server) if m == _CHECK else self.checked
                self.publishing = m == _PUBLISH
                if m == _CHECK:
                    self.answer = Published()
                    self.checked = ""
                self.server = to
                self.asked = to
                self.edited = False
                self.job = start_ui_job(PublishJob(to, self.key, self.path, self.title, self.publishing))
            except err:
                self.answer = Published(String(err))
        elif m == _COPY and self.answer.link != "":
            self.copied = self.answer.link
        elif m == _CLOSE:
            self.open = False
            self.key = ""
        return True

    def poll(mut self) -> Bool:
        """True when an answer landed. A panel closed meanwhile still takes a publish's link (it opens again to show it: the
        link exists, and only this names it)."""
        if not self.job or self.job.value().poll() == JOB_RUNNING:
            return False
        var job = self.job.take()
        var got: Published
        try:
            got = job.result()
        except e:
            got = Published(String(e))
        if got.link != "":
            self.open = True
            self.key = ""
            self.copied = got.link
        var ok = got.error == "" and got.link == ""
        if not self.publishing and self.edited:  # (an answer about what was typed before)
            got = Published()
            ok = False
        elif self.publishing and got.error != "":  # (the check's answer stays, to try again)
            var was = self.answer.copy()
            was.error = got.error.copy()
            got = was^
            ok = True
        self.checked = self.asked.copy() if ok else String("")
        self.answer = got^
        return True

    def view(self) -> View:
        ref a = self.answer
        var parts = List[View]()
        var close = self.base + _CLOSE
        if a.link != "":
            parts.append(Text("Anyone with this link can explore it. It's on your clipboard.", CAPTION))
            parts.append(Text(a.link).tone(TONE_STRONG).max_width(480).tag("publish-link"))
            parts.append(HStack(Spacer(), Button("Copy link", self.base + _COPY, icon="copy"), Button("Done", close, PROMINENT), spacing=10).fill().align(CENTER))
            return Dialog("Published", VStack(parts^, spacing=12).align(START).fill(), on_close=close, width=540)
        parts.append(Text("Your omxplorer Server keeps a copy of " + self.title + " as it is now and gives you a link to share.", CAPTION).max_width(480))
        parts.append(HStack(Text("Server", CAPTION).width(80), TextField(self.server, "http://10.0.0.5:8080", on_change=self.base + _SERVER, on_submit=self.base + _CHECK)
                            .grow().tag("publish-server").label("Server"), spacing=10).align(CENTER).fill())
        parts.append(HStack(Text("Team key", CAPTION).width(80), TextField(self.key, "Empty: the one kept for this server", on_change=self.base + _KEY, on_submit=self.base + _CHECK)
                            .secret().grow().tag("publish-key").label("Team key"), spacing=10).align(CENTER).fill())
        if self.busy():
            parts.append(Text("Publishing…" if self.publishing else "Asking the server…", CAPTION).tag("publish-said"))
        elif self.checked != "":
            parts.append(Text("The server has every file it points at" + (" (" + String(len(a.matched)) + ")" if len(a.matched) > 0 else "") + "." if len(a.missing) == 0
                              else "In the server's data folder: " + String(len(a.matched)) + " of " + String(len(a.matched) + len(a.missing)) + " files it points at.", CAPTION)
                         .tone(TONE_GOOD if len(a.missing) == 0 else TONE_WARN).tag("publish-said"))
            for k in range(min(len(a.missing), 6)):
                parts.append(Text("Missing: " + a.missing[k], CAPTION).tone(TONE_WARN).max_width(480))
            if len(a.missing) > 6:
                parts.append(Text("and " + String(len(a.missing) - 6) + " more", CAPTION).tone(TONE_WARN))
            if a.warning != "":
                parts.append(Text(a.warning, CAPTION).max_width(480))
            if a.note != "":
                parts.append(Text(a.note, CAPTION).tone(TONE_WARN).max_width(480))
        if a.error != "" and not self.busy():
            parts.append(Text(a.error, CAPTION).tone(TONE_WARN).max_width(480).tag("publish-error"))
        var ready = self.checked != "" and not self.busy()
        parts.append(HStack(Spacer(), Button("Cancel", close),
                            Button("Publish anyway" if len(a.missing) > 0 else "Publish", self.base + _PUBLISH, PROMINENT, icon="upload").tag("publish-go") if ready
                            else Button("Check", self.base + _CHECK, PROMINENT).disabled(self.busy()).tag("publish-check"), spacing=10).fill().align(CENTER))
        return Dialog("Publish to server", VStack(parts^, spacing=12).align(START).fill(), on_close=close, width=540)
