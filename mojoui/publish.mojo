# mojoui.publish: "Publish to server…": an .omx investigation sent from the desktop to an omxplorer Server, which answers
# with a link anyone can open (robotics round 1, S1; scripts/omx-publish does the same from a terminal). Two steps, so
# nothing is shared before the person has seen what the server can't find: Check (which sends only the names of the files the
# investigation points at), then Publish (which sends the investigation). Both are a person's to press: the dialog is tagged
# person-only-…, so an agent attached to the app has no tool for it and its link is refused (tag what opens it too).
#
#   var pub = PublishPanel(PUBLISH_MSG)              # PUBLISH_MESSAGES from there; one in the app's state
#   self.pub.begin(path, title)                      # the dialog opens for the file that was just saved
#   if self.pub.open: out.append(self.pub.view())    # among the overlays
#   if self.pub.event(e): …                          # update(): True: it was the panel's; pub.copied: a link to put on the clipboard
#   if self.pub.poll(): self.version += 1            # when a job's end wakes the app (App.jobs_message)
#
# The team key is typed masked, or comes from the system keyring (mojoui.secrets), one entry per server address, so a key is
# never sent to another server than the one it was typed for. It is kept there once a check has shown it to be right, never
# in a file, a message or the log. Over http:// it could be read on its way: never sent to a public address that way, and to
# one in the local network only once the person has said so. The keyring and the network are asked in a job, never on the UI thread. For a desktop app
# only: on a server this would send requests from the server's own network to wherever a visitor says.

from std.os.path import getsize
from std.tempfile import TemporaryDirectory
from std.sys.defines import is_defined
from omxcore import Job, JobBody, JobCtl, JOB_RUNNING
from mojoui.effects import AutoTransport
from mojoui.app import Event
from mojoui.http import Request, Url, POST, uri_component
from mojoui.hash import sha256, hex
from mojoui.http_socket import ipv4
from mojoui.json import Json, json_string
from mojoui.omxfile import inspect_omx_refs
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
comptime _PLAIN = 6  # "send the key anyway": to this address, over http

comptime SERVICE = "omxplorer Server"  # the keyring's name for it
comptime MAX_BYTES = 256 * 1024 * 1024


def server_address(typed: String) raises -> String:
    """What was typed as the server's base address: http:// when it names no scheme, no path, no trailing slash."""
    var s = String(typed.strip())
    if s == "":
        raise Error("Type the server's address, such as http://10.0.0.5:8080")
    if s.find("://").or_else(-1) < 0:
        var s_new = "http://" + s
        s = s_new^
    while s.endswith("/"):
        var shorter = String(s.removesuffix("/"))
        s = shorter^
    var u = Url.parse(s)
    if u.target != "/" or s.find("@").or_else(-1) >= 0:
        raise Error("Type only the server's address, such as http://10.0.0.5:8080")
    return s


comptime HAS_HTTPS = is_defined["MOJOUI_FLARE"]() or is_defined["MOJOUI_APPLE_HTTP"]() or is_defined["MOJOUI_ANDROID"]()
comptime _INSTEAD = "Use the server's https:// address" if HAS_HTTPS else "This build can't use https yet: run scripts/omx-publish with the server's https:// address"

comptime ENCRYPTED = 0  # https, or this machine itself
comptime LOCAL_PLAIN = 1  # http to an address of a private network
comptime PUBLIC_PLAIN = 2  # http across the internet


def key_travels(server: String) raises -> Int:
    """How what's sent to a server's address travels (a name is looked up: not on the UI thread)."""
    return _way(server)[0]


def _way(server: String) raises -> Tuple[Int, UInt32]:
    """key_travels, and the address it is true of: the one to connect to (a name can answer otherwise a moment later); 0
    for https, where the certificate says who answers."""
    var u = Url.parse(server)
    if u.scheme == "https":
        return (ENCRYPTED, UInt32(0))
    var address = ipv4(u.host)
    return (_kind(Int(address)), address)


def _kind(at: Int) -> Int:  # (the first number is the lowest byte)
    var a = at & 0xFF
    var b = (at >> 8) & 0xFF
    if a == 127:
        return ENCRYPTED
    if a == 10 or (a == 172 and 16 <= b < 32) or (a == 192 and b == 168) or (a == 169 and b == 254) or (a == 100 and 64 <= b < 128):
        return LOCAL_PLAIN
    return PUBLIC_PLAIN


def is_share_path(url: String) -> Bool:
    """/s/ and a share's token, nothing more: 43 characters of A–Z a–z 0–9 - _ (32 random bytes)."""
    if url.byte_length() != 46 or not url.startswith("/s/"):
        return False
    for b in url[byte=3:].as_bytes():
        var c = Int(b)
        if not (0x30 <= c <= 0x39 or 0x41 <= c <= 0x5A or 0x61 <= c <= 0x7A or c == 0x2D or c == 0x5F):
            return False
    return True


@fieldwise_init
struct Published(Copyable, Movable):
    """What the server said to a check or a publish."""
    var error: String  # "": it worked
    var matched: List[String]  # files the investigation points at that are in the server's data folder
    var folders: List[String]  # those of `matched` that are folders: the link gives all that's in them
    var missing: List[String]
    var warning: String
    var link: String  # publish: the share link
    var note: String  # the key wasn't kept, and why
    var ask: String  # what the person has to agree to first (nothing was sent)
    var hash: String  # check: the file's SHA-256; Publish sends that file or none
    var changed: Bool  # publish: it isn't that file any more

    def __init__(out self, error: String = ""):
        self.error = error
        self.matched = List[String]()
        self.folders = List[String]()
        self.missing = List[String]()
        self.warning = ""
        self.link = ""
        self.note = ""
        self.ask = ""
        self.hash = ""
        self.changed = False


def _names(j: Json, key: String) -> List[String]:
    var out = List[String]()
    var at = j.get(0, key)
    for k in range(j.size(at) if at >= 0 else 0):
        out.append(j.text(j.at(at, k)))
    return out^


def _file(path: String) raises -> String:
    if Int(getsize(path)) > MAX_BYTES:
        raise Error("The file is over 256 MB, more than a server takes")
    var bytes: List[UInt8]
    with open(path, "r") as f:
        bytes = f.read_bytes()
    return String(unsafe_from_utf8=bytes)  # (bytes, not words: the transport sends them as they are)


def _hash(bytes: String) -> String:
    return hex(sha256(bytes.as_bytes()))


def _refs(bytes: String) raises -> String:
    """The names of the files an investigation points at, for a check: nothing else of it is sent. Read from the bytes that
    were hashed (by way of a private copy: the Parquet reader takes a file), not from the file again."""
    var refs = String("")
    with TemporaryDirectory() as folder:  # (this user's only: mkdtemp)
        var path = folder + "/checked.omx"
        with open(path, "w") as f:
            f.write(bytes)
        refs = _names_of(path)
    return refs


def _names_of(path: String) raises -> String:
    var s = String("{\"refs\": [")
    var refs = inspect_omx_refs(path)
    for k in range(len(refs)):
        s += (", " if k > 0 else "") + json_string(refs[k])
    return s + "]}"


def _ask(server: String, route: String, key: String, body: String, type: String, address: UInt32) raises -> Json:
    """body POSTed to one of the server's routes, and its JSON answer; raises in the person's words."""
    var r = AutoTransport.send(Request(0, POST, server + route, body).header("Authorization", "Bearer " + key)
                               .header("Content-Type", type).at(address).timeout(120_000))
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
    var plain: Bool  # the person agreed to http for this address
    var checked: String  # publish: the SHA-256 of the file as it was checked

    def __init__(out self, server: String, typed: String, path: String, title: String, publish: Bool, plain: Bool, checked: String):
        self.server = server
        self.typed = typed
        self.path = path
        self.title = title
        self.publish = publish
        self.plain = plain
        self.checked = checked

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
            var way = _way(self.server)
            var how = way[0]
            if how == PUBLIC_PLAIN:
                return Published("The team key isn't sent to " + self.server + ": it would cross the internet unencrypted. " + _INSTEAD)
            if how == LOCAL_PLAIN and not self.plain:
                out.ask = "The team key travels unencrypted to " + self.server + ": anyone on this network could read it."
                return out^
            var file = _file(self.path)
            var hash = _hash(file)
            if self.publish:
                if hash != self.checked:  # (what the person saw checked is what goes, or nothing)
                    out = Published("The investigation changed after it was checked: nothing was published. Check it again")
                    out.changed = True
                    return out^
                var j = _ask(self.server, "/api/publish?title=" + uri_component(self.title), key, file, "application/octet-stream", way[1])
                var url = j.text(j.get(0, "url"))
                if not is_share_path(url):
                    return Published("The server published it but sent no link")
                out.link = self.server + url
            else:
                var refs = _refs(file)
                var j = _ask(self.server, "/api/publish/check", key, refs, "application/json", way[1])
                out.hash = hash
                out.matched = _names(j, "matched_refs")
                out.folders = _names(j, "matched_dirs")  # (they are in matched_refs too)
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
    var opened: Int  # how many times the dialog opened: an answer to an earlier one says nothing about this file
    var asked_for: Int  # which of them the running job is from
    var asked_title: String
    var asked: String  # the address the running job talks to
    var plain: String  # the address the person agreed to send the key to over http ("": none)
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
        self.opened = 0
        self.asked_for = 0
        self.asked_title = ""
        self.asked = ""
        self.plain = ""
        self.edited = False
        self.job = None

    def begin(mut self, path: String, title: String):
        self.open = True
        self.opened += 1
        self.path = path
        self.title = title
        self.checked = ""
        self.plain = ""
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
        elif (m == _CHECK or m == _PUBLISH or m == _PLAIN) and self.open and not self.busy() and (
                m == _CHECK or (m == _PUBLISH and self.checked != "") or (m == _PLAIN and self.answer.ask != "")):
            try:
                var to = self.checked if m == _PUBLISH else server_address(self.server)
                if m == _PLAIN:
                    self.plain = to
                self.publishing = m == _PUBLISH
                if m != _PUBLISH:
                    self.answer = Published()
                    self.checked = ""
                self.server = to
                self.asked = to
                self.asked_for = self.opened
                self.asked_title = self.title
                self.edited = False
                self.job = start_ui_job(PublishJob(to, self.key, self.path, self.title, self.publishing, self.plain == to, self.answer.hash))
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
        if self.asked_for != self.opened and got.link == "":  # (about the file the dialog was open for before)
            return True
        if got.link != "":
            self.open = True
            self.key = ""
            self.copied = got.link
        var ok = got.error == "" and got.link == "" and got.ask == ""
        if not self.publishing and self.edited:  # (an answer about what was typed before)
            got = Published()
            ok = False
        elif self.publishing and got.error != "" and not got.changed:  # (the check's answer stays, to try again)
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
            parts.append(Text("Anyone with this link can explore " + self.asked_title + ". It's on your clipboard.", CAPTION))
            parts.append(Text(a.link).tone(TONE_STRONG).max_width(480).tag("publish-link"))
            parts.append(HStack(Spacer(), Button("Copy link", self.base + _COPY, icon="copy"), Button("Done", close, PROMINENT), spacing=10).fill().align(CENTER))
            return Dialog("Published", VStack(parts^, spacing=12).align(START).fill(), on_close=close, width=540).tag("person-only-publish-dialog")
        parts.append(Text("Your omxplorer Server keeps a copy of " + self.title + " as it is now and gives you a link to share.", CAPTION).max_width(480))
        parts.append(HStack(Text("Server", CAPTION).width(80), TextField(self.server, "http://10.0.0.5:8080", on_change=self.base + _SERVER, on_submit=self.base + _CHECK)
                            .grow().tag("publish-server").label("Server"), spacing=10).align(CENTER).fill())
        parts.append(HStack(Text("Team key", CAPTION).width(80), TextField(self.key, "Empty: the one kept for this server", on_change=self.base + _KEY, on_submit=self.base + _CHECK)
                            .secret().grow().tag("publish-key").label("Team key"), spacing=10).align(CENTER).fill())
        if self.busy():
            parts.append(Text("Publishing…" if self.publishing else "Asking the server…", CAPTION).tag("publish-said"))
        elif a.ask != "":
            parts.append(Text(a.ask, CAPTION).tone(TONE_WARN).max_width(480).tag("publish-ask"))
        elif self.checked != "":
            parts.append(Text("The server has every file it points at" + (" (" + String(len(a.matched)) + ")" if len(a.matched) > 0 else "") + "." if len(a.missing) == 0
                              else "In the server's data folder: " + String(len(a.matched)) + " of " + String(len(a.matched) + len(a.missing)) + " files it points at.", CAPTION)
                         .tone(TONE_GOOD if len(a.missing) == 0 else TONE_WARN).tag("publish-said"))
            for k in range(min(len(a.missing), 6)):
                parts.append(Text("Missing: " + a.missing[k], CAPTION).tone(TONE_WARN).max_width(480))
            if len(a.missing) > 6:
                parts.append(Text("and " + String(len(a.missing) - 6) + " more", CAPTION).tone(TONE_WARN))
            if len(a.folders) > 0:
                parts.append(Text("Anyone with the link can read everything in " + ("this folder: " if len(a.folders) == 1 else "these folders: ") + ", ".join(a.folders), CAPTION)
                             .tone(TONE_WARN).max_width(480).tag("publish-folders"))
            if a.warning != "":
                parts.append(Text(a.warning, CAPTION).max_width(480))
            if a.note != "":
                parts.append(Text(a.note, CAPTION).tone(TONE_WARN).max_width(480))
        if a.error != "" and not self.busy():
            parts.append(Text(a.error, CAPTION).tone(TONE_WARN).max_width(480).tag("publish-error"))
        var ready = self.checked != "" and not self.busy()
        parts.append(HStack(Spacer(), Button("Cancel", close),
                            Button("Publish anyway" if len(a.missing) > 0 else "Publish", self.base + _PUBLISH, PROMINENT, icon="upload").tag("publish-go") if ready
                            else Button("Send the key anyway", self.base + _PLAIN).tag("publish-plain") if a.ask != "" and not self.busy()
                            else Button("Check", self.base + _CHECK, PROMINENT).disabled(self.busy()).tag("publish-check"), spacing=10).fill().align(CENTER))
        return Dialog("Publish to server", VStack(parts^, spacing=12).align(START).fill(), on_close=close, width=540).tag("person-only-publish-dialog")
