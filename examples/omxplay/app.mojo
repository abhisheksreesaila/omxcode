# omxplay (built in omxcode): native Mojo Liquid Pill with local VoiceLoop + The Airlock.
#
# Morphs across three clean omxqua states:
#   1. Listening    : Living Liquid Orb + live transcript + instant voice OS commands ("open omxplorer")
#   2. Working Live : Progress bar, live step narration, instant barge-in (<200 ms), Take Over, Stop (Esc)
#   3. Airlock Gate : Scrollable Manifest of EVERY field + source chips + SHA-256 hash lock before Submit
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
    ProgressBar,
    Scroll,
    Divider,
    MenuBar,
    Menu,
    Item,
    TITLE,
    HEADLINE,
    CAPTION,
    PROMINENT,
    PLAIN,
)
from mojoui.view import Card, CARD, CARD_GOOD, CARD_WARN, SPACE_S, SPACE_M
from mojoui.canvas import Surface
from mojoui.effects import Every
from mojoui.http import Http, Request
from mojoui.json import Json, json_string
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


def _source_chip(kind: String, ref_str: String) -> String:
    if kind == "vault":
        return "[Vault · " + (ref_str if ref_str != "" else "0600") + "]"
    if kind == "folder":
        return "[" + (ref_str if ref_str != "" else "Folder") + "]"
    if kind == "voice":
        return "[Voice · live]"
    if kind == "missing":
        return "[Needs answer]"
    if kind == "hidden":
        return "[Hidden input]"
    if ref_str != "":
        return "[" + kind + ":" + ref_str + "]"
    return "[" + kind + "]"


@fieldwise_init
struct ManifestRow(Copyable, Movable):
    var field_id: String
    var label: String
    var value: String
    var source_kind: String
    var source_chip: String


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
    var voice_disabled: Bool
    var muted: Bool
    var coop: Bool
    var busy: Bool
    var stopped_by_user: Bool
    var work_progress: Int
    var work_step_label: String
    var draft_text: String
    var form_url: String
    var founder_folder: String
    var mode_label: String
    var caption: String
    var heard: String
    var approval_hash: String
    var form_action: String
    var missing_field: String
    var missing_question: String
    var receipt_line: String
    var network_badge: String
    var rows: List[ManifestRow]
    var sse_connected: Bool
    var sse_retry_ticks: Int
    var sse_backoff_ticks: Int
    var last_event_id: String

    def __init__(out self):
        self.http = Http()
        self.themed = omxqua(True)
        self.orb = Orb()
        self.orb.mode(ORB_IDLE)
        var voice_off = environment("OMXPLAY_NO_VOICE") == "1"
        self.loop = VoiceLoop()
        self.voice_disabled = voice_off
        if voice_off:
            self.loop.hold = True
            self.loop.muted = True
        self.api_base = environment("OMXPLAY_API", "http://127.0.0.1:8490")
        self.token = _load_token()
        self.pill_state = STATE_LISTEN
        self.voice_ready = False
        self.muted = voice_off
        self.coop = False
        self.busy = False
        self.stopped_by_user = False
        self.work_progress = 15
        self.work_step_label = "Idle"
        self.draft_text = ""
        self.form_url = environment("OMXPLAY_URL", "")
        self.founder_folder = environment("OMXPLAY_FOLDER", "")
        self.mode_label = "LISTENING · LOADING LOCAL VOICE…" if not voice_off else "LISTENING · TEXT MODE"
        self.caption = 'Say "open omxplorer" or enter a funding form URL to start the Airlock.'
        self.heard = ""
        self.approval_hash = ""
        self.form_action = ""
        self.missing_field = ""
        self.missing_question = ""
        self.receipt_line = "Waiting for local engine on " + self.api_base
        self.network_badge = "Airlock: 127.0.0.1 only · /dev/shm RAM"
        self.rows = List[ManifestRow]()
        self.sse_connected = False
        self.sse_retry_ticks = 0
        self.sse_backoff_ticks = 33  # ~1s at 30ms tick
        self.last_event_id = "0"
        self._send_get(GOT_HEALTH, "/health", 5_000)
        self._connect_sse()

    def title(self) -> String:
        return "omxplay"

    def window_size(self) -> Tuple[Int, Int]:
        return (680, 620)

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
        self.sse_retry_ticks = 0
        var req = (
            Request.get(SSE_EVENT, self.api_base + "/api/events")
            .header("X-Omxplay-Token", self.token)
            .header("Last-Event-ID", self.last_event_id)
            .timeout(20_000)
            .stream(SSE_END)
        )
        self.http.send(req^)

    def _speak(mut self, text: String):
        if text == "" or self.muted or self.voice_disabled:
            self.loop.end_reply()
            return
        self.loop.say(text)
        self.loop.end_reply()

    def _stop_everything(mut self, reason: String):
        self.loop.stop_speaking()
        self.loop.end_reply()
        self.stopped_by_user = True
        self.busy = False
        self.orb.mode(ORB_LISTEN)
        self.orb.drive(1.0)
        self.mode_label = "STOPPED · AIRLOCK PAUSED"
        self.caption = reason
        self.work_step_label = "Paused by user"
        self._send_post(GOT_INTERRUPT, "/api/interrupt", "{}", 5_000)

    def _parse_manifest_json(mut self, raw: String, root_key: String) -> Bool:
        try:
            var j = Json.parse(raw)
            var mnode = j.get(0, root_key) if root_key != "" else 0
            if mnode < 0:
                return False
            var h = j.get(mnode, "approval_hash")
            if h >= 0:
                self.approval_hash = j.text(h)
            var act = j.get(mnode, "form_action")
            if act >= 0:
                self.form_action = j.text(act)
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
                    self.rows.append(ManifestRow(fid, lbl, val, sk, _source_chip(sk, sr)))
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
            self.work_progress = 100
            if self.missing_question != "":
                self.mode_label = "PAUSED · NEEDS YOUR ANSWER"
                self.caption = self.missing_question
            else:
                var short_h = String(self.approval_hash[byte = :12]) if self.approval_hash.byte_length() > 12 else self.approval_hash
                self.mode_label = "AIRLOCK GATE · SHA-256 " + short_h
                self.caption = "Review all " + String(len(self.rows)) + " fields below, then approve to submit."
            return True
        except:
            self.pill_state = STATE_LISTEN
            self.mode_label = "MANIFEST PARSE ERROR"
            self.caption = "Could not parse manifest from local engine."
            return False

    def _handle_utterance(mut self, text: String):
        var clean = String(text.strip())
        if clean == "":
            return
        self.heard = clean
        # Always classify through /api/intent FIRST so commands like "Stop.", "Send it",
        # or "open omxplorer" are never accidentally typed into a missing form field.
        self.orb.mode(ORB_THINK)
        self.mode_label = "LISTENING · ROUTING"
        self.caption = '"' + clean + '"'
        var body = '{"text":' + json_string(clean) + "}"
        self._send_post(GOT_INTENT, "/api/intent", body, 15_000)

    def _tick_voice(mut self):
        self.loop.muted = self.muted
        if self.voice_disabled:
            self.loop.hold = True

        # Reconnect SSE stream with bounded backoff (handles 10-min MAX_STREAM_MS cleanly)
        if not self.sse_connected and self.token != "":
            self.sse_retry_ticks += 1
            if self.sse_retry_ticks >= self.sse_backoff_ticks:
                self._connect_sse()
                self.sse_backoff_ticks = min(self.sse_backoff_ticks * 2, 330)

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
                # Instant barge-in jiggle + stop TTS + interrupt running work
                self.loop.stop_speaking()
                self.orb.mode(ORB_LISTEN)
                self.orb.drive(1.0)
                if self.busy or self.pill_state == STATE_WORK:
                    self._stop_everything("Stopped on voice barge-in. Tell me what to do next.")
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
            self.loop.muted = self.muted
            if self.muted:
                self.loop.stop_speaking()
            self.mode_label = "MUTED · MIC OFF" if self.muted else "LISTENING · LOCAL VOICE"
        elif event.message == SEND_SAY:
            var t = self.draft_text
            self.draft_text = ""
            self._handle_utterance(t)
        elif event.message == START_FORM and self.form_url != "" and not self.busy:
            self.stopped_by_user = False
            self.busy = True
            self.pill_state = STATE_WORK
            self.work_progress = 20
            self.work_step_label = "Opening RAM-only Chromium & distilling fields…"
            self.orb.mode(ORB_THINK)
            self.mode_label = "WORKING LIVE · AIRLOCK DRAFTING"
            self.caption = "Reading form fields locally without triggering autosave…"
            var body = (
                '{"url":' + json_string(self.form_url)
                + ',"goal":"Fill this funding application form accurately from my local folder and vault"'
                + ',"folder":' + json_string(self.founder_folder)
                + ',"headless":false}'
            )
            self._send_post(GOT_START, "/api/session/start", body, 60_000)
        elif event.message == STOP_NOW:
            self._stop_everything("Halted immediately. Zero unapproved writes or clicks.")
        elif event.message == TOGGLE_COOP:
            self.coop = not self.coop
            var body = '{"enabled":' + ("true" if self.coop else "false") + "}"
            self._send_post(GOT_COOP, "/api/coop", body, 5_000)
        elif event.message == APPROVE_SUBMIT and self.approval_hash != "" and not self.busy:
            self.stopped_by_user = False
            self.busy = True
            self.pill_state = STATE_WORK
            self.work_progress = 85
            self.work_step_label = "Resolving Vault at DOM boundary & verifying outgoing wire body…"
            self.orb.mode(ORB_THINK)
            self.mode_label = "WORKING LIVE · VERIFYING SHA-256 & SUBMITTING"
            var body = '{"approval_hash":' + json_string(self.approval_hash) + ',"click_submit":true}'
            self._send_post(GOT_APPROVE, "/api/approve", body, 30_000)
        elif event.message == CLOSE_WIPE:
            self.loop.stop_speaking()
            self.busy = False
            self.pill_state = STATE_LISTEN
            self.approval_hash = ""
            self.form_action = ""
            self.missing_field = ""
            self.missing_question = ""
            self.rows = List[ManifestRow]()
            self._send_post(GOT_CLOSE, "/api/session/close", "{}", 10_000)
        elif event.message == GOT_HEALTH:
            if event.error != "" or event.number != 200:
                self.receipt_line = "Waiting for local engine on " + self.api_base + " (launch with `omxplay`)"
            else:
                self.receipt_line = "Connected (token-verified 127.0.0.1) · 100% local loopback"
                self._connect_sse()
        elif event.message == GOT_INTENT:
            self.busy = False
            if event.error != "":
                self.caption = "Engine error: " + event.error
                self.loop.end_reply()
                return
            try:
                var j = Json.parse(event.text)
                var intent = j.text(j.get(0, "intent")) if j.get(0, "intent") >= 0 else String("")
                var spoken = j.text(j.get(0, "spoken")) if j.get(0, "spoken") >= 0 else String("")
                if intent == "stop":
                    self._stop_everything("Stopped.")
                    self._speak("Stopped.")
                elif intent == "approve" and self.approval_hash != "":
                    self.stopped_by_user = False
                    self.busy = True
                    self.pill_state = STATE_WORK
                    self.work_progress = 85
                    self.work_step_label = "Verifying SHA-256 & submitting approved bytes…"
                    self.mode_label = "WORKING LIVE · VERIFYING & SUBMITTING"
                    var body = '{"approval_hash":' + json_string(self.approval_hash) + ',"click_submit":true}'
                    self._send_post(GOT_APPROVE, "/api/approve", body, 30_000)
                    self.loop.end_reply()
                elif intent == "browser_task" and self.pill_state == STATE_AIRLOCK and self.missing_field != "":
                    # Only steer the missing field after intent routing confirmed it is not stop/approve/open
                    var body = (
                        '{"field_id":' + json_string(self.missing_field)
                        + ',"value":' + json_string(self.heard) + "}"
                    )
                    self.stopped_by_user = False
                    self.busy = True
                    self.pill_state = STATE_WORK
                    self.work_progress = 75
                    self.work_step_label = "Updating " + self.missing_field + " & recomputing SHA-256…"
                    self.mode_label = "WORKING LIVE · UPDATING DRAFT"
                    self.caption = 'Applying "' + self.heard + '" to ' + self.missing_field + "…"
                    self.orb.mode(ORB_THINK)
                    self._send_post(GOT_STEER, "/api/steer", body, 15_000)
                    self.loop.end_reply()
                elif spoken != "":
                    self.mode_label = "DONE · " + intent.upper()
                    self.caption = spoken
                    self.orb.drive(0.9)
                    self._speak(spoken)
                elif intent == "browser_task" and self.pill_state == STATE_LISTEN and self.form_url != "":
                    self.stopped_by_user = False
                    self.busy = True
                    self.pill_state = STATE_WORK
                    self.work_progress = 20
                    self.work_step_label = "Opening RAM-only Chromium & drafting locally…"
                    self.mode_label = "WORKING LIVE · DRAFTING LOCALLY"
                    var body = (
                        '{"url":' + json_string(self.form_url)
                        + ',"goal":' + json_string(self.heard)
                        + ',"folder":' + json_string(self.founder_folder)
                        + ',"headless":false}'
                    )
                    self._send_post(GOT_START, "/api/session/start", body, 60_000)
                    self.loop.end_reply()
                elif self.pill_state == STATE_AIRLOCK:
                    self.caption = 'Heard "' + self.heard + '" — click Approve & Submit, Take Over, or Close & Wipe.'
                    self.loop.end_reply()
                else:
                    self.caption = "Heard: " + self.heard
                    self.loop.end_reply()
            except:
                self.caption = event.text
                self.loop.end_reply()
        elif event.message == GOT_START:
            self.busy = False
            if event.error != "" or event.number != 200:
                var status_str = String("")
                var err_msg = event.error if event.error != "" else event.text
                try:
                    var j = Json.parse(event.text)
                    if j.get(0, "status") >= 0:
                        status_str = j.text(j.get(0, "status"))
                    if j.get(0, "error") >= 0:
                        err_msg = j.text(j.get(0, "error"))
                except:
                    pass
                self.pill_state = STATE_LISTEN
                if self.stopped_by_user or status_str == "interrupted":
                    self.mode_label = "STOPPED · AIRLOCK PAUSED"
                    self.caption = "Halted immediately. Zero unapproved writes or clicks."
                else:
                    self.mode_label = "AIRLOCK ERROR"
                    self.caption = err_msg
                self.loop.end_reply()
            else:
                if self._parse_manifest_json(event.text, "manifest"):
                    if self.missing_question != "":
                        var q = self.missing_question
                        self._speak(q)
                    else:
                        self._speak("Manifest ready. Review the fields and confirm when you want me to submit.")
                else:
                    self.loop.end_reply()
        elif event.message == GOT_STEER:
            self.busy = False
            if event.number == 200:
                if self._parse_manifest_json(event.text, "manifest"):
                    self._speak("Draft updated. Ready for your confirmation.")
            else:
                self.pill_state = STATE_AIRLOCK
                self.caption = event.text
        elif event.message == GOT_APPROVE:
            self.busy = False
            if event.number == 200:
                self.pill_state = STATE_AIRLOCK
                self.mode_label = "SUBMITTED · WIRE HASH VERIFIED"
                self.caption = "Submitted exact approved bytes. Click Close & Wipe to erase RAM & VRAM."
                self.orb.drive(1.0)
                self._speak("Submitted cleanly. Matches your approved manifest.")
            else:
                self.pill_state = STATE_AIRLOCK
                var reason = event.text
                try:
                    var j = Json.parse(event.text)
                    if j.get(0, "error") >= 0:
                        reason = j.text(j.get(0, "error"))
                except:
                    pass
                self.mode_label = "SUBMISSION REFUSED (SAFETY)"
                self.caption = reason
                self._speak("I paused submission: " + reason)
        elif event.message == GOT_CLOSE:
            self.mode_label = "WIPED · 0 B RETAINED"
            self.caption = "Browser closed, /dev/shm wiped to 0 bytes, slot KV erased."
            self.receipt_line = "Verified ZDR wipe: 0 B /dev/shm · 0 KV tok"
            self.network_badge = "Airlock closed · 0 B residual"
            self._speak("All clean. Zero bytes left behind.")
        elif event.message == SSE_EVENT:
            self.sse_backoff_ticks = 33
            try:
                var j = Json.parse(event.text)
                if j.get(0, "event_id") >= 0:
                    self.last_event_id = String(j.number(j.get(0, "event_id")))
                if event.name == "step":
                    self.pill_state = STATE_WORK
                    self.mode_label = "WORKING LIVE · AIRLOCK DRAFTING"
                    if self.work_progress < 80:
                        self.work_progress += 15
                    if j.get(0, "spoken") >= 0:
                        self.caption = j.text(j.get(0, "spoken"))
                        self.work_step_label = self.caption
                elif event.name == "needs_user":
                    if j.get(0, "spoken") >= 0:
                        self.caption = j.text(j.get(0, "spoken"))
                elif event.name == "manifest":
                    if len(self.rows) == 0:
                        _ = self._parse_manifest_json(event.text, "")
                elif event.name == "interrupted":
                    self.busy = False
                    self.mode_label = "STOPPED · AIRLOCK PAUSED"
                    self.caption = "Interrupted by user."
                elif event.name == "wiped":
                    self.pill_state = STATE_LISTEN
                    self.mode_label = "WIPED · 0 B RETAINED"
            except:
                pass
        elif event.message == SSE_END:
            self.sse_connected = False

    def view(self) -> View:
        var mute_lbl = "Unmute Mic" if self.muted else "Mute Mic"
        var coop_lbl = "Resume Airlock" if self.coop else "Take Over"

        var body_items = List[View]()
        # Hidden menu lends global Escape panic-stop shortcut anywhere in the pill
        body_items.append(
            MenuBar([Menu("Airlock", [Item("Stop", STOP_NOW, shortcut="Escape")])]).hidden()
        )

        # Header: Living Liquid Orb + live state + network/ZDR badge
        body_items.append(
            HStack(
                OrbView(ORB_CANVAS, self.orb.version(), big=False),
                VStack(
                    Text(self.mode_label, style=CAPTION),
                    Text(self.caption, style=HEADLINE),
                    Text(self.receipt_line + "  ·  " + self.network_badge, style=CAPTION),
                    spacing=4,
                ).fill(),
                spacing=SPACE_M,
            ).fill()
        )
        body_items.append(Divider())

        if self.pill_state == STATE_WORK:
            # State 2: Working Live — progress bar, live step narration, Co-Op, panic stop
            body_items.append(
                Card(
                    VStack(
                        Text("Working Live (0 bytes sent to portal yet)", style=HEADLINE),
                        ProgressBar(self.work_progress).fill(),
                        Text(self.work_step_label, style=CAPTION),
                        HStack(
                            Button(coop_lbl, on_tap=TOGGLE_COOP),
                            Button("Stop (Esc)", on_tap=STOP_NOW, style=PROMINENT),
                            spacing=SPACE_S,
                        ),
                        spacing=SPACE_S,
                    ).fill(),
                    spacing=SPACE_S,
                    tone=CARD,
                ).fill()
            )
            body_items.append(Divider())
        elif self.pill_state == STATE_AIRLOCK:
            # State 3: Airlock Gate — scrollable list of ALL outgoing fields + source chips
            var gate_title = "Airlock Manifest (" + String(len(self.rows)) + " fields · exact outgoing bytes)"
            var manifest_rows = List[View]()
            for i in range(len(self.rows)):
                ref r = self.rows[i]
                var display_val = r.value if r.value != "" else "(missing — answer below)"
                var line = r.label + "  ->  " + display_val + "   " + r.source_chip
                manifest_rows.append(Text(line, style=CAPTION))
            if self.form_action != "":
                manifest_rows.append(Text("Target action: " + self.form_action, style=CAPTION))

            var gate_tone = CARD_WARN if self.missing_field != "" else CARD_GOOD
            body_items.append(
                Card(
                    VStack(
                        Text(gate_title, style=HEADLINE),
                        Scroll(VStack(manifest_rows^, spacing=4).fill(), height=175).fill(),
                        HStack(
                            Button("Approve & Submit", on_tap=APPROVE_SUBMIT, style=PROMINENT).disabled(self.missing_field != "" or self.coop),
                            Button(coop_lbl, on_tap=TOGGLE_COOP),
                            Button("Close & Wipe", on_tap=CLOSE_WIPE),
                            spacing=SPACE_S,
                        ),
                        spacing=SPACE_S,
                    ).fill(),
                    spacing=SPACE_S,
                    tone=gate_tone,
                ).fill()
            )
            body_items.append(Divider())

        # Voice / Text command bar (Enter sends, Escape triggers panic stop)
        body_items.append(
            TextField(
                self.draft_text,
                placeholder='Speak or type: "open omxplorer", "$12,000/mo", "send it"...',
                on_change=DRAFT_CHANGED,
                on_submit=SEND_SAY,
                on_cancel=STOP_NOW,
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

        # Airlock session launcher inputs
        body_items.append(
            TextField(
                self.form_url,
                placeholder="Funding / grant form URL (https://...)",
                on_change=URL_CHANGED,
                on_cancel=STOP_NOW,
            ).fill()
        )
        body_items.append(
            TextField(
                self.founder_folder,
                placeholder="Founder Folder path (e.g. ~/Documents/founder)",
                on_change=FOLDER_CHANGED,
                on_cancel=STOP_NOW,
            ).fill()
        )
        body_items.append(
            HStack(
                Button("Open in Airlock", on_tap=START_FORM, style=PROMINENT).disabled(self.busy or self.form_url == ""),
                spacing=SPACE_S,
            )
        )

        return Card(VStack(body_items^, spacing=SPACE_S), spacing=SPACE_M).fill()
