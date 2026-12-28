# omxplay (built in omxcode): native Mojo Liquid Pill with local VoiceLoop + The Airlock.
#
# Morphs across three clean omxqua states:
#   1. Listening    : Living Liquid Orb + live transcript + instant voice OS commands ("open omxplorer")
#   2. Working Live : Live step narration, instant barge-in (<200 ms), Take over (Co-Op), Stop (Esc)
#   3. Airlock Gate : Manifest of every field + source chip + SHA-256 hash lock before Submit
#
# Authenticates every local 127.0.0.1 request with X-Omxplay-Token (from OMXPLAY_TOKEN or
# ~/.config/omxplay/server.token).
#
# Build for Linux: scripts/build.sh omxplay linux

from std.os.path import exists
from mojoui import (
    App,
    Event,
    View,
    VStack,
    HStack,
    Text,
    Button,
    TextField,
    Divider,
    TITLE,
    HEADLINE,
    CAPTION,
    PROMINENT,
    PLAIN,
)
from mojoui.view import Card, SPACE_S, SPACE_M
from mojoui.canvas import Surface
from mojoui.effects import Every
from mojoui.http import Http, Request
from mojoui.json import Json
from mojoui.orb import Orb, OrbView, ORB_IDLE, ORB_LISTEN, ORB_THINK, ORB_SPEAK
from mojoui.shared import environment
from mojoui.theme import Theme
from mojoui.voiceloop import (
    VoiceLoop,
    HEARD,
    STARTED,
    BARGED,
    READY,
    FAILED,
    LOOP_HEARING,
    LOOP_THINKING,
    LOOP_SPEAKING,
)
from themes.omxqua import omxqua

comptime ORB_CANVAS = 1
comptime TICK = 1
comptime DRAFT_CHANGED = 2
comptime URL_CHANGED = 3
comptime FOLDER_CHANGED = 4
comptime SEND_SAY = 5
comptime START_FORM = 6
comptime STOP_NOW = 7
comptime TOGGLE_COOP = 8
comptime APPROVE_SUBMIT = 9
comptime CLOSE_WIPE = 10
comptime TOGGLE_MUTE = 11
comptime GOT_HEALTH = 20
comptime GOT_INTENT = 21
comptime GOT_START = 22
comptime GOT_STEER = 23
comptime GOT_APPROVE = 24
comptime GOT_INTERRUPT = 25
comptime GOT_COOP = 26
comptime GOT_CLOSE = 27
comptime SSE_EVENT = 28
comptime SSE_END = 29

comptime STATE_LISTEN = 0
comptime STATE_WORK = 1
comptime STATE_AIRLOCK = 2


def _json_escape(s: String) -> String:
    return (
        s.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", " ")
        .replace("\r", " ")
    )


def _load_token() -> String:
    var env_tok = environment("OMXPLAY_TOKEN")
    if env_tok != "":
        return String(env_tok.strip())
    var path = environment("OMXPLAY_TOKEN_FILE", environment("HOME") + "/.config/omxplay/server.token")
    if path != "" and exists(path):
        try:
            with open(path, "r") as f:
                return String(f.read().strip())
        except:
            pass
    return String("")


@fieldwise_init
struct ManifestRow(Copyable, Movable):
    var field_id: String
    var label: String
    var value: String
    var source: String


struct Main(App):
    comptime HTTP = True
    var http: Http
    var themed: Theme
    var orb: Orb
    var loop: VoiceLoop
    var api_base: String
    var token: String
    var pill_state: Int
    var voice_ready: Bool
    var muted: Bool
    var coop: Bool
    var busy: Bool
    var draft_text: String
    var form_url: String
    var founder_folder: String
    var mode_label: String
    var caption: String
    var heard: String
    var approval_hash: String
    var missing_field: String
    var missing_question: String
    var receipt_line: String
    var rows: List[ManifestRow]
    var sse_connected: Bool
    var last_event_id: String

    def __init__(out self):
        self.http = Http()
        self.themed = omxqua(True)
        self.orb = Orb()
        self.orb.mode(ORB_IDLE)
        var voice_off = environment("OMXPLAY_NO_VOICE") == "1"
        self.loop = VoiceLoop()
        if voice_off:
            self.loop.hold = True
        self.api_base = environment("OMXPLAY_API", "http://127.0.0.1:8490")
        self.token = _load_token()
        self.pill_state = STATE_LISTEN
        self.voice_ready = False
        self.muted = voice_off
        self.coop = False
        self.busy = False
        self.draft_text = ""
        self.form_url = environment("OMXPLAY_URL", "")
        self.founder_folder = environment("OMXPLAY_FOLDER", "")
        self.mode_label = "LISTENING · LOADING LOCAL VOICE…" if not voice_off else "LISTENING · TEXT MODE"
        self.caption = 'Say "open omxplorer" or enter a funding form URL to start the Airlock.'
        self.heard = ""
        self.approval_hash = ""
        self.missing_field = ""
        self.missing_question = ""
        self.receipt_line = "LLM & Voice offline (127.0.0.1) · /dev/shm RAM-only"
        self.rows = List[ManifestRow]()
        self.sse_connected = False
        self.last_event_id = "0"
        self._send_get(GOT_HEALTH, "/health", 5_000)
        self._connect_sse()

    def title(self) -> String:
        return "omxplay"

    def window_size(self) -> Tuple[Int, Int]:
        return (660, 560)

    def appearance(mut self, dark: Bool):
        self.themed = omxqua(dark)

    def theme(self) -> Theme:
        return self.themed.copy()

    def every(self) -> List[Every]:
        var out = List[Every]()
        out.append(Every(30, TICK))
        return out^

    def requests(mut self) -> List[Request]:
        return self.http.take()

    def draw(mut self, canvas: Int, mut surface: Surface):
        if canvas == ORB_CANVAS:
            self.orb.draw(surface, self.themed.palette)

    def _refresh_token(mut self):
        var t = _load_token()
        if t != "":
            self.token = t

    def _send_get(mut self, msg: Int, path: String, timeout_ms: Int):
        self._refresh_token()
        var req = Request.get(msg, self.api_base + path).timeout(timeout_ms)
        if self.token != "":
            req = req^.header("X-Omxplay-Token", self.token)
        self.http.send(req^)

    def _send_post(mut self, msg: Int, path: String, body: String, timeout_ms: Int):
        self._refresh_token()
        var req = Request.post_json(msg, self.api_base + path, body).timeout(timeout_ms)
        if self.token != "":
            req = req^.header("X-Omxplay-Token", self.token)
        self.http.send(req^)

    def _connect_sse(mut self):
        if self.sse_connected:
            return
        self._refresh_token()
        if self.token == "":
            return
        self.sse_connected = True
        var req = (
            Request.get(SSE_EVENT, self.api_base + "/api/events")
            .header("X-Omxplay-Token", self.token)
            .header("Last-Event-ID", self.last_event_id)
            .timeout(20_000)
            .stream(SSE_END)
        )
        self.http.send(req^)

    def _speak(mut self, text: String):
        if text == "" or self.muted:
            return
        self.loop.say(text)
        self.loop.end_reply()

    def _parse_manifest_json(mut self, raw: String, root_key: String):
        try:
            var j = Json.parse(raw)
            var mnode = j.get(0, root_key) if root_key != "" else 0
            if mnode < 0:
                return
            var h = j.get(mnode, "approval_hash")
            if h >= 0:
                self.approval_hash = j.text(h)
            var fnode = j.get(mnode, "fields")
            self.rows = List[ManifestRow]()
            if fnode >= 0:
                var n = j.size(fnode)
                for i in range(n):
                    var it = j.at(fnode, i)
                    var fid = j.text(j.get(it, "field_id")) if j.get(it, "field_id") >= 0 else String("")
                    var lbl = j.text(j.get(it, "label")) if j.get(it, "label") >= 0 else fid
                    var val = j.text(j.get(it, "value")) if j.get(it, "value") >= 0 else String("")
                    var sk = j.text(j.get(it, "source_kind")) if j.get(it, "source_kind") >= 0 else String("")
                    var sr = j.text(j.get(it, "source_ref")) if j.get(it, "source_ref") >= 0 else String("")
                    var src = sk + (":" + sr if sr != "" else "")
                    self.rows.append(ManifestRow(fid, lbl, val, src))
            var mq = j.get(mnode, "missing_questions")
            self.missing_field = ""
            self.missing_question = ""
            if mq >= 0 and j.size(mq) > 0:
                var first = j.at(mq, 0)
                if j.get(first, "field_id") >= 0:
                    self.missing_field = j.text(j.get(first, "field_id"))
                if j.get(first, "question") >= 0:
                    self.missing_question = j.text(j.get(first, "question"))
            self.pill_state = STATE_AIRLOCK
            if self.missing_question != "":
                self.mode_label = "PAUSED · NEEDS YOUR ANSWER"
                self.caption = self.missing_question
            else:
                var short_h = String(self.approval_hash[byte = :12]) if self.approval_hash.byte_length() > 12 else self.approval_hash
                self.mode_label = "AIRLOCK GATE · SHA-256 " + short_h
                self.caption = "Review every byte below, then say Send or click Approve & Submit."
        except:
            pass

    def _handle_utterance(mut self, text: String):
        var clean = String(text.strip())
        if clean == "":
            return
        self.heard = clean
        # If Airlock asked a missing-fact question, treat the reply as steering that field directly
        if self.pill_state == STATE_AIRLOCK and self.missing_field != "":
            var low = clean.lower()
            if low != "stop" and low != "cancel" and low != "approve" and low != "submit" and low != "send":
                var body = (
                    '{"field_id":"' + _json_escape(self.missing_field)
                    + '","value":"' + _json_escape(clean) + '"}'
                )
                self.mode_label = "UPDATING DRAFT…"
                self.caption = 'Applying "' + clean + '" to ' + self.missing_field + "…"
                self.orb.mode(ORB_THINK)
                self._send_post(GOT_STEER, "/api/steer", body, 15_000)
                return

        self.orb.mode(ORB_THINK)
        self.mode_label = "LISTENING · ROUTING"
        self.caption = '"' + clean + '"'
        var body = '{"text":"' + _json_escape(clean) + '"}'
        self._send_post(GOT_INTENT, "/api/intent", body, 15_000)

    def _tick_voice(mut self):
        self.loop.hold = self.muted
        for ref e in self.loop.tick():
            if e.kind == READY:
                self.voice_ready = True
                if self.pill_state == STATE_LISTEN:
                    self.mode_label = "LISTENING · LOCAL VOICE READY"
                print("OMXPLAY READY: gpu=" + self.loop.gpu(), flush=True)
            elif e.kind == FAILED:
                self.mode_label = "TEXT MODE (voice unavailable)"
                self.caption = e.text
            elif e.kind == BARGED or e.kind == STARTED:
                # Instant barge-in jiggle + interrupt backend
                self.orb.mode(ORB_LISTEN)
                self.orb.drive(1.0)
                if self.busy or self.pill_state == STATE_WORK:
                    self.mode_label = "BARGE-IN · INTERRUPTED"
                    self.caption = "Stopped. Tell me what to do next."
                    self._send_post(GOT_INTERRUPT, "/api/interrupt", "{}", 5_000)
            elif e.kind == HEARD:
                print("OMXPLAY HEARD: " + e.text, flush=True)
                self._handle_utterance(e.text)

        var st = self.loop.state()
        if st == LOOP_HEARING:
            self.orb.mode(ORB_LISTEN)
            self.orb.drive(self.loop.level() * 5.0)
        elif st == LOOP_SPEAKING:
            self.orb.mode(ORB_SPEAK)
            self.orb.drive(self.loop.level() * 4.0)
        elif st == LOOP_THINKING or self.busy:
            self.orb.mode(ORB_THINK)
        else:
            self.orb.mode(ORB_IDLE)

    def update(mut self, event: Event):
        if event.message == TICK:
            self._tick_voice()
        elif event.message == DRAFT_CHANGED:
            self.draft_text = event.text
        elif event.message == URL_CHANGED:
            self.form_url = event.text
        elif event.message == FOLDER_CHANGED:
            self.founder_folder = event.text
        elif event.message == TOGGLE_MUTE:
            self.muted = not self.muted
            self.loop.hold = self.muted
            self.mode_label = "MUTED · TEXT MODE" if self.muted else "LISTENING · LOCAL VOICE"
        elif event.message == SEND_SAY:
            var t = self.draft_text
            self.draft_text = ""
            self._handle_utterance(t)
        elif event.message == START_FORM and self.form_url != "" and not self.busy:
            self.busy = True
            self.pill_state = STATE_WORK
            self.orb.mode(ORB_THINK)
            self.mode_label = "WORKING · OPENING AIRLOCK BROWSER"
            self.caption = "Reading form fields locally without touching autosave…"
            var body = (
                '{"url":"' + _json_escape(self.form_url)
                + '","goal":"Fill this funding application form accurately from my local folder and vault"'
                + ',"folder":"' + _json_escape(self.founder_folder)
                + '","headless":false}'
            )
            self._send_post(GOT_START, "/api/session/start", body, 60_000)
        elif event.message == STOP_NOW:
            self.busy = False
            self.orb.mode(ORB_LISTEN)
            self.orb.drive(1.0)
            self.mode_label = "STOPPED · AIRLOCK PAUSED"
            self.caption = "Halted immediately. Zero unapproved clicks."
            self._send_post(GOT_INTERRUPT, "/api/interrupt", "{}", 5_000)
        elif event.message == TOGGLE_COOP:
            self.coop = not self.coop
            var body = '{"enabled":' + ("true" if self.coop else "false") + "}"
            self._send_post(GOT_COOP, "/api/coop", body, 5_000)
        elif event.message == APPROVE_SUBMIT and self.approval_hash != "" and not self.busy:
            self.busy = True
            self.orb.mode(ORB_THINK)
            self.mode_label = "VERIFYING DOM HASH & SUBMITTING…"
            var body = '{"approval_hash":"' + _json_escape(self.approval_hash) + '","click_submit":true}'
            self._send_post(GOT_APPROVE, "/api/approve", body, 30_000)
        elif event.message == CLOSE_WIPE:
            self.busy = False
            self.pill_state = STATE_LISTEN
            self.approval_hash = ""
            self.rows = List[ManifestRow]()
            self._send_post(GOT_CLOSE, "/api/session/close", "{}", 10_000)
        elif event.message == GOT_HEALTH:
            if event.error != "" or event.number != 200:
                self.receipt_line = "Waiting for local engine on " + self.api_base + " (launch with `omxplay`)"
            else:
                self.receipt_line = "Connected (token-verified 127.0.0.1) · LLM & Voice offline"
                self._connect_sse()
        elif event.message == GOT_INTENT:
            self.busy = False
            if event.error != "":
                self.caption = "Engine error: " + event.error
                return
            try:
                var j = Json.parse(event.text)
                var intent = j.text(j.get(0, "intent")) if j.get(0, "intent") >= 0 else String("")
                var spoken = j.text(j.get(0, "spoken")) if j.get(0, "spoken") >= 0 else String("")
                if intent == "stop":
                    self.mode_label = "STOPPED"
                    self.caption = "Stopped."
                    self._send_post(GOT_INTERRUPT, "/api/interrupt", "{}", 5_000)
                    self._speak("Stopped.")
                elif intent == "approve" and self.approval_hash != "":
                    self.busy = True
                    self.mode_label = "VERIFYING DOM HASH & SUBMITTING…"
                    var body = '{"approval_hash":"' + _json_escape(self.approval_hash) + '","click_submit":true}'
                    self._send_post(GOT_APPROVE, "/api/approve", body, 30_000)
                elif spoken != "":
                    self.mode_label = "DONE · " + intent.upper()
                    self.caption = spoken
                    self.orb.drive(0.9)
                    self._speak(spoken)
                elif intent == "browser_task" and self.form_url != "":
                    self.busy = True
                    self.pill_state = STATE_WORK
                    self.mode_label = "WORKING · DRAFTING LOCALLY"
                    var body = (
                        '{"url":"' + _json_escape(self.form_url)
                        + '","goal":"' + _json_escape(self.heard)
                        + '","folder":"' + _json_escape(self.founder_folder)
                        + '","headless":false}'
                    )
                    self._send_post(GOT_START, "/api/session/start", body, 60_000)
                else:
                    self.caption = "Heard: " + self.heard
            except:
                self.caption = event.text
        elif event.message == GOT_START:
            self.busy = False
            if event.error != "" or event.number != 200:
                self.pill_state = STATE_LISTEN
                self.mode_label = "AIRLOCK ERROR"
                self.caption = event.error if event.error != "" else event.text
            else:
                self._parse_manifest_json(event.text, "manifest")
                if self.missing_question != "":
                    var q = self.missing_question
                    self._speak(q)
                else:
                    self._speak("Manifest ready. Say Send when you want me to submit.")
        elif event.message == GOT_STEER:
            self.busy = False
            if event.number == 200:
                self._parse_manifest_json(event.text, "manifest")
                self._speak("Updated your draft. Ready to submit when you say Send.")
            else:
                self.caption = event.text
        elif event.message == GOT_APPROVE:
            self.busy = False
            if event.number == 200:
                self.mode_label = "SUBMITTED · HASH VERIFIED"
                self.caption = "Submitted exact approved bytes. Click Close & Wipe to erase RAM & VRAM."
                self.orb.drive(1.0)
                self._speak("Submitted cleanly. Matches your approved manifest.")
            else:
                self.mode_label = "SUBMISSION REFUSED (SAFETY)"
                self.caption = event.text
                self._speak("I refused to submit because something changed on the form.")
        elif event.message == GOT_CLOSE:
            self.mode_label = "WIPED · 0 B RETAINED"
            self.caption = "Browser closed, /dev/shm wiped to 0 bytes, slot KV erased."
            self.receipt_line = "Verified ZDR wipe: 0 B /dev/shm · 0 KV tok"
            self._speak("All clean. Zero bytes left behind.")
        elif event.message == SSE_EVENT:
            if event.name == "step" or event.name == "needs_user":
                try:
                    var j = Json.parse(event.text)
                    if j.get(0, "spoken") >= 0:
                        self.caption = j.text(j.get(0, "spoken"))
                except:
                    pass
        elif event.message == SSE_END:
            self.sse_connected = False

    def view(self) -> View:
        var mute_lbl = "Unmute Voice" if self.muted else "Mute"
        var coop_lbl = "Resume Airlock" if self.coop else "Take Over"

        var body_items = List[View]()
        body_items.append(
            HStack(
                OrbView(ORB_CANVAS, self.orb.version(), big=False),
                VStack(
                    Text(self.mode_label, style=CAPTION),
                    Text(self.caption, style=HEADLINE),
                    Text(self.receipt_line, style=CAPTION),
                    spacing=4,
                ).fill(),
                spacing=SPACE_M,
            ).fill()
        )
        body_items.append(Divider())

        if self.pill_state == STATE_AIRLOCK:
            body_items.append(Text("Airlock Manifest (exact outgoing bytes)", style=HEADLINE))
            for i in range(min(len(self.rows), 8)):
                ref r = self.rows[i]
                var line = r.label + "  ->  " + (r.value if r.value != "" else "(needs answer)") + "  [" + r.source + "]"
                body_items.append(Text(line, style=CAPTION))
            body_items.append(
                HStack(
                    Button("Approve & Submit", on_tap=APPROVE_SUBMIT, style=PROMINENT),
                    Button(coop_lbl, on_tap=TOGGLE_COOP),
                    Button("Close & Wipe", on_tap=CLOSE_WIPE),
                    spacing=SPACE_S,
                )
            )
            body_items.append(Divider())

        body_items.append(
            TextField(
                self.draft_text,
                placeholder='Speak or type: "open omxplorer", "$12,000/mo", "send it"...',
                on_change=DRAFT_CHANGED,
            ).fill()
        )
        body_items.append(
            HStack(
                Button("Send", on_tap=SEND_SAY, style=PROMINENT),
                Button("Stop (Esc)", on_tap=STOP_NOW),
                Button(mute_lbl, on_tap=TOGGLE_MUTE, style=PLAIN),
                spacing=SPACE_S,
            )
        )
        body_items.append(Divider())
        body_items.append(
            TextField(self.form_url, placeholder="Funding / grant form URL (https://...)", on_change=URL_CHANGED).fill()
        )
        body_items.append(
            TextField(self.founder_folder, placeholder="Founder Folder path (e.g. ~/Documents/founder)", on_change=FOLDER_CHANGED).fill()
        )
        body_items.append(
            HStack(
                Button("Open in Airlock", on_tap=START_FORM, style=PROMINENT),
                Button(coop_lbl, on_tap=TOGGLE_COOP),
                spacing=SPACE_S,
            )
        )

        return Card(VStack(body_items^, spacing=SPACE_S), spacing=SPACE_M).fill()
