# omxplay (built in omxcode): Option B · Dynamic Airlock Island.
#
# Native Mojo floating Island with local VoiceLoop + The Airlock:
#   1. Resting Island : Living Liquid Orb <-> Omx Spirit mascot, zero exposed text boxes,
#                       instant voice OS commands ("open omxplorer"), hidden Form Popover.
#   2. Working Live   : Elevated progress card, live step narration, instant barge-in (<200 ms),
#                       Take Over, global Stop (Esc).
#   3. Airlock Gate   : Scrollable Manifest with colored StageRow icon tiles + SHA-256 emerald
#                       badge lock before Submit.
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
    MenuBar,
    Menu,
    Item,
    CAPTION,
    PROMINENT,
)
from mojoui.canvas import Surface
from mojoui.chip import badge_role, Pill, BADGE_OK, BADGE_WARN, BADGE_BAD, BADGE_PLAIN
from mojoui.effects import Every
from mojoui.http import Http, Request
from mojoui.json import Json, json_string
from mojoui.mascot import (
    Presence,
    PRESENCE_ORB,
    PRESENCE_MASCOT,
    MASCOT_HYPE,
    mascot_pack_dir,
)
from mojoui.orb import ORB_IDLE, ORB_LISTEN, ORB_THINK, ORB_SPEAK
from mojoui.shared import environment
from mojoui.stage import StageChat, StageTool, StagePill, StageNote
from mojoui.table import capitals
from mojoui.theme import Theme
from mojoui.view import Canvas, Icon, Spacer, CENTER, START, TAP, HOVER, ICON_ONLY, SPACE_S
from mojoui.voiceloop import (
    VoiceLoop,
    HEARD,
    STARTED,
    BARGED,
    READY,
    FAILED,
    LOOP_LOADING,
    LOOP_HEARING,
    LOOP_THINKING,
    LOOP_SPEAKING,
)
from themes.omxqua import omxqua_counter, counter_palette
from mojoui.utf8 import head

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
comptime TOGGLE_TYPING = 12
comptime TOGGLE_FORM_POP = 13
comptime CLOSE_FORM_POP = 14
comptime TOGGLE_PRESENCE = 15
comptime TOGGLE_THEME = 16
comptime PRESENCE_GESTURE = 17
comptime CLEAR_ALERT = 18
comptime TOGGLE_WAKE_ONLY = 19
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
comptime CLEAR_RESULT = 30
comptime REOPEN_RESULT_URL = 31

comptime STATE_LISTEN = 0
comptime STATE_WORK = 1
comptime STATE_AIRLOCK = 2

comptime ALERT_NONE = 0
comptime ALERT_STOP = 1
comptime ALERT_ERROR = 2
comptime ALERT_WARN = 3


def _build_theme(dark: Bool) -> Theme:
    # Always use the palette's own WCAG-tuned violet series[0] so accent_ink stays paired.
    var accent = counter_palette(dark).series[0]
    return omxqua_counter(dark, accent)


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


def _row_icon(kind: String) -> String:
    if kind == "vault":
        return "lock"
    if kind == "folder":
        return "file-text"
    if kind == "voice":
        return "mic"
    if kind == "missing":
        return "triangle-alert"
    if kind == "hidden":
        return "key-round"
    return "file"


def _row_hue(kind: String) -> Int:
    if kind == "vault":
        return 1
    if kind == "hidden":
        return 2
    if kind == "folder":
        return 3
    if kind == "voice":
        return 4
    if kind == "missing":
        return 5
    return 0


def _dot_role(tone: Int) -> String:
    if tone == BADGE_OK:
        return "dot-ok"
    if tone == BADGE_WARN:
        return "dot-warn"
    if tone == BADGE_BAD:
        return "dot-bad"
    return "dot"


def _extract_error_msg(raw: String, fallback: String) -> String:
    try:
        var j = Json.parse(raw)
        if j.get(0, "error") >= 0:
            var msg = j.text(j.get(0, "error"))
            if msg != "":
                return msg
    except:
        pass
    if fallback != "":
        return fallback
    return raw


def _extract_status(raw: String) -> String:
    try:
        var j = Json.parse(raw)
        if j.get(0, "status") >= 0:
            return j.text(j.get(0, "status"))
    except:
        pass
    return String("")


def _is_voxtype_recording(path: String) -> Bool:
    if path != "" and exists(path):
        try:
            with open(path, "r") as f:
                var s = String(f.read().strip())
                if s == "" or s == "idle":
                    return False
            # Guard against a stale state file left behind if the Voxtype daemon exited
            var slash = path.rfind("/").or_else(-1)
            if slash > 0:
                var pid_path = String(path[byte = :slash]) + "/pid"
                if exists(pid_path):
                    with open(pid_path, "r") as pf:
                        var pid_s = String(pf.read().strip())
                        if pid_s != "" and exists("/proc") and not exists("/proc/" + pid_s):
                            return False
            return True
        except:
            pass
    return False


def _normalize_speech_words(text: String) -> String:
    var low = text.lower()
    var buf = List[UInt8](capacity=low.byte_length())
    var prev_space = True
    for b in low.as_bytes():
        var c = Int(b)
        var is_punct = (c == 44 or c == 46 or c == 33 or c == 63 or c == 45 or c == 58 or c == 59 or c == 32 or c == 9 or c == 10 or c == 13)
        if is_punct:
            if not prev_space:
                buf.append(UInt8(32))
                prev_space = True
        else:
            buf.append(b)
            prev_space = False
    if len(buf) > 0 and buf[len(buf) - 1] == UInt8(32):
        _ = buf.pop()
    return String(unsafe_from_utf8=buf)


def _is_noise_only_filler(text: String) -> Bool:
    var s = _normalize_speech_words(text)
    return (
        s == ""
        or s == "um"
        or s == "uh"
        or s == "mm"
        or s == "hmm"
        or s == "mhm"
        or s == "ah"
        or s == "oh"
        or s == "eh"
    )


def _is_actionable_mic_utterance(text: String) -> Bool:
    """Filter casual ambient room chatter while resting in STATE_LISTEN.
    Typed commands (SEND_SAY) and speech during STATE_WORK / STATE_AIRLOCK bypass this filter."""
    var s = _normalize_speech_words(text)
    if s == "":
        return False

    # Check direct listening/reply pings BEFORE stripping polite prefixes like "can you "
    if s.byte_length() <= 140 and (
        s.find("are you listening").or_else(-1) >= 0
        or s.find("are you there").or_else(-1) >= 0
        or s.find("can you hear me").or_else(-1) >= 0
        or s.find("do you hear me").or_else(-1) >= 0
        or s.find("are you going to reply").or_else(-1) >= 0
        or s.find("are you gonna reply").or_else(-1) >= 0
        or s.find("will you reply").or_else(-1) >= 0
    ):
        return True

    # Strip polite / wake lead-ins repeatedly so "Okay, open...", "Hey, omx, open...", "Would you open..." all match
    var stripped = True
    while stripped:
        stripped = False
        if s.startswith("hey "):
            var t = String(s[byte = 4:])
            s = t^
            stripped = True
        elif s.startswith("hi "):
            var t = String(s[byte = 3:])
            s = t^
            stripped = True
        elif s.startswith("okay "):
            var t = String(s[byte = 5:])
            s = t^
            stripped = True
        elif s.startswith("ok "):
            var t = String(s[byte = 3:])
            s = t^
            stripped = True
        elif s.startswith("can you "):
            var t = String(s[byte = 8:])
            s = t^
            stripped = True
        elif s.startswith("could you "):
            var t = String(s[byte = 10:])
            s = t^
            stripped = True
        elif s.startswith("would you "):
            var t = String(s[byte = 10:])
            s = t^
            stripped = True
        elif s.startswith("please "):
            var t = String(s[byte = 7:])
            s = t^
            stripped = True
        elif s.startswith("so "):
            var t = String(s[byte = 3:])
            s = t^
            stripped = True
        elif s.startswith("uh "):
            var t = String(s[byte = 3:])
            s = t^
            stripped = True
        elif s.startswith("um "):
            var t = String(s[byte = 3:])
            s = t^
            stripped = True
        elif s.startswith("well "):
            var t = String(s[byte = 5:])
            s = t^
            stripped = True
        elif s.startswith("if you're listening to me "):
            var t = String(s[byte = 26:])
            s = t^
            stripped = True
        elif s.startswith("if you are listening to me "):
            var t = String(s[byte = 27:])
            s = t^
            stripped = True
        elif s.startswith("if you're listening "):
            var t = String(s[byte = 20:])
            s = t^
            stripped = True
        elif s.startswith("if you are listening "):
            var t = String(s[byte = 21:])
            s = t^
            stripped = True

    if s.startswith("omx") or s.startswith("omex") or s.startswith("onks") or s.startswith("omks"):
        return True
    if (
        s.startswith("open ")
        or s.startswith("launch ")
        or s.startswith("start ")
        or s.startswith("switch ")
        or s.startswith("focus ")
        or s.startswith("search ")
        or s.startswith("google ")
        or s.startswith("look up ")
        or s.startswith("check ")
        or s.startswith("fill ")
        or s.startswith("draft ")
        or s.startswith("run ")
        or s.startswith("show me ")
        or s.startswith("find ")
        or s.startswith("go to ")
        or s.startswith("visit ")
        or s.startswith("navigate ")
        or s.startswith("pull up ")
        or s.startswith("bring up ")
        or s.startswith("fetch ")
        or s.startswith("what time")
        or s.startswith("what day")
        or s.startswith("how is the weather")
        or s.startswith("hows the weather")
        or s.startswith("tell me the weather")
        or s == "stop"
        or s.startswith("stop ")
        or s == "cancel"
        or s.startswith("cancel ")
        or s == "halt"
        or s.startswith("halt ")
        or s == "abort"
        or s.startswith("abort ")
        or s == "freeze"
        or s.startswith("freeze ")
        or s == "approve"
        or s.startswith("approve ")
        or s == "submit"
        or s.startswith("submit ")
        or s.startswith("send ")
        or s == "confirm"
        or s.startswith("confirm ")
        or s.startswith("close ")
        or s.startswith("wipe ")
        or s.startswith("take over")
        or s.startswith("resume")
    ):
        return True
    # Anchored capability ping (after stripping wake/conversational lead-ins)
    if s.startswith("what can you do"):
        return True
    # Natural live-lookup starters, excluding form/Airlock context words
    var has_lookup_starter = (
        s.startswith("can i get ")
        or s.startswith("could i get ")
        or s.startswith("get me ")
        or s.startswith("get the ")
        or s.startswith("get a ")
        or s.startswith("what is ")
        or s.startswith("what's ")
        or s.startswith("whats ")
        or s.startswith("who won ")
        or s.startswith("score of ")
    )
    var has_lookup_topic = (
        s.find("score").or_else(-1) >= 0
        or s.find("weather").or_else(-1) >= 0
        or s.find("forecast").or_else(-1) >= 0
        or s.find("stock").or_else(-1) >= 0
        or s.find("news").or_else(-1) >= 0
        or s.find("flight").or_else(-1) >= 0
        or s.find("match").or_else(-1) >= 0
        or s.find("game").or_else(-1) >= 0
        or s.find("match result").or_else(-1) >= 0
        or s.find("game result").or_else(-1) >= 0
        or s.find("won ").or_else(-1) >= 0
    )
    var has_form_word = (
        s.find("field").or_else(-1) >= 0
        or s.find("form").or_else(-1) >= 0
        or s.find("application").or_else(-1) >= 0
        or s.find("draft").or_else(-1) >= 0
        or s.find("manifest").or_else(-1) >= 0
    )
    if has_lookup_starter and has_lookup_topic and not has_form_word:
        return True
    return False


def _kind_tile(icon: String, hue: Int) -> View:
    var role = String("stage-kind") if hue < 1 or hue > 6 else "stage-kind-" + String(hue)
    return (
        HStack(Icon(icon, 12).tag("stage-glyph"), spacing=0)
        .align(CENTER)
        .justify(CENTER)
        .width(20)
        .height(20)
        .tag(role)
    )


def _manifest_row(r: ManifestRow) -> View:
    var icon = _row_icon(r.source_kind)
    var hue = _row_hue(r.source_kind)
    var src = _source_tag(r.source_kind, r.source_ref)
    if r.value == "":
        return (
            HStack(
                _kind_tile(icon, hue),
                Text(r.label).tag("stage-row-head"),
                Spacer(),
                Text("Needs voice answer", style=CAPTION),
                spacing=10,
            )
            .align(CENTER)
            .fill()
            .tag("stage-row")
        )
    var is_short = (
        r.value.find("\n").or_else(-1) < 0
        and r.label.byte_length() <= 22
        and (r.value.byte_length() + src.byte_length()) <= 34
    )
    if is_short:
        # Wrapping-safe CAPTION (never stage-row-note, which forces one_line=True ellipsis).
        return (
            HStack(
                _kind_tile(icon, hue),
                Text(r.label).tag("stage-row-head"),
                Spacer(),
                Text(r.value + "  ·  " + src, style=CAPTION),
                spacing=10,
            )
            .align(CENTER)
            .fill()
            .tag("stage-row")
        )
    return (
        VStack(
            HStack(
                _kind_tile(icon, hue),
                Text(r.label).tag("stage-row-head"),
                Spacer(),
                Pill(src),
                spacing=8,
            )
            .align(CENTER)
            .fill(),
            Text(r.value),
            spacing=6,
        )
        .align(START)
        .fill()
        .tag("stage-card")
    )


def _section_head(icon: String, text: String) -> View:
    return HStack(
        Icon(icon, 14),
        Text(capitals(text)).grow().tag("stage-label-text"),
        spacing=6,
    ).align(CENTER).tag("stage-label")


def _status_badge(text: String, tone: Int) -> View:
    var inner = List[View]()
    inner.append(VStack(spacing=0).width(6).height(6).tag(_dot_role(tone)))
    inner.append(Text(text))
    return HStack(HStack(inner^, spacing=5).align(CENTER).tag(badge_role(tone)), spacing=0)


def _source_tag(kind: String, ref_str: String) -> String:
    if kind == "vault":
        return "Vault · " + (ref_str if ref_str != "" else "0600")
    if kind == "folder":
        return ref_str if ref_str != "" else "Folder"
    if kind == "voice":
        return "Voice · live"
    if kind == "missing":
        return "Needs answer"
    if kind == "hidden":
        return "Hidden input"
    if ref_str != "":
        return kind + " · " + ref_str
    return kind


@fieldwise_init
struct ManifestRow(Copyable, Movable):
    var field_id: String
    var label: String
    var value: String
    var source_kind: String
    var source_ref: String


struct Main(App):
    comptime HTTP = True
    var http: Http
    var themed: Theme
    var dark: Bool
    var theme_pinned: Bool
    var presence: Presence
    var loop: VoiceLoop
    var api_base: String
    var token: String
    var pill_state: Int
    var voice_ready: Bool
    var voice_disabled: Bool
    var muted: Bool
    var wake_only: Bool
    var voxtype_active: Bool
    var voxtype_cooldown: Int
    var voxtype_state_path: String
    var tick_count: Int
    var told_first_ns: Int
    var typing: Bool
    var form_pop_open: Bool
    var connected: Bool
    var submitted_ok: Bool
    var submit_unconfirmed: Bool
    var submitting: Bool
    var alert_kind: Int
    var alert_title: String
    var alert_detail: String
    var result_title: String
    var result_body: String
    var result_url: String
    var result_query: String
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
    var rows: List[ManifestRow]
    var sse_connected: Bool
    var sse_retry_ticks: Int
    var sse_backoff_ticks: Int
    var last_event_id: String

    def __init__(out self):
        self.http = Http()
        var env_theme = environment("OMXPLAY_THEME")
        self.dark = env_theme != "light"
        self.theme_pinned = env_theme != ""
        self.themed = _build_theme(self.dark)
        self.presence = Presence()
        self.presence.mode(ORB_IDLE)
        var pack = mascot_pack_dir("OMXPLAY_MASCOT", "omx")
        if pack != "":
            try:
                self.presence.load_mascot(pack)
                if environment("OMXPLAY_PRESENCE") == "mascot":
                    _ = self.presence.show(PRESENCE_MASCOT)
            except:
                pass
        var voice_off = environment("OMXPLAY_NO_VOICE") == "1"
        self.loop = VoiceLoop()
        self.loop.barge = environment("OMXPLAY_BARGE_IN", "1") != "0"
        self.voice_disabled = voice_off
        if voice_off:
            self.loop.hold = True
            self.loop.muted = True
        self.api_base = environment("OMXPLAY_API", "http://127.0.0.1:8490")
        self.token = _load_token()
        self.pill_state = STATE_LISTEN
        self.voice_ready = False
        self.muted = voice_off
        self.wake_only = environment("OMXPLAY_WAKE_ONLY") == "1"
        self.voxtype_active = False
        self.voxtype_cooldown = 0
        self.voxtype_state_path = environment("XDG_RUNTIME_DIR", "/run/user/1000") + "/voxtype/state"
        self.tick_count = 0
        self.told_first_ns = 0
        self.typing = False
        self.form_pop_open = False
        self.connected = False
        self.submitted_ok = False
        self.submit_unconfirmed = False
        self.submitting = False
        self.alert_kind = ALERT_NONE
        self.alert_title = ""
        self.alert_detail = ""
        self.result_title = ""
        self.result_body = ""
        self.result_url = ""
        self.result_query = ""
        self.coop = False
        self.busy = False
        self.stopped_by_user = False
        self.work_progress = 15
        self.work_step_label = "Idle"
        self.draft_text = ""
        self.form_url = environment("OMXPLAY_URL", "")
        self.founder_folder = environment("OMXPLAY_FOLDER", "")
        self.mode_label = "LISTENING · LOADING LOCAL VOICE…" if not voice_off else "LISTENING · TEXT MODE"
        self.caption = 'Wake Only — say "Hey omx"…' if self.wake_only else "Live Talk — speak naturally…"
        self.heard = ""
        self.approval_hash = ""
        self.form_action = ""
        self.missing_field = ""
        self.missing_question = ""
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
        var alert_h = 116 if self.alert_kind != ALERT_NONE else 0
        if self.pill_state == STATE_AIRLOCK:
            return (560, 668 + alert_h)
        if self.pill_state == STATE_WORK:
            return (560, 316 + alert_h)
        if self.form_pop_open:
            return (560, 344 + alert_h)
        var res_h = 188 if self.result_body != "" else 0
        return (560, 156 + alert_h + res_h)

    def appearance(mut self, dark: Bool):
        if not self.theme_pinned:
            self.dark = dark
            self.themed = _build_theme(self.dark)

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
            self.presence.draw(surface, self.themed.palette)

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

    def _set_alert(mut self, kind: Int, title: String, detail: String):
        self.alert_kind = kind
        self.alert_title = title
        self.alert_detail = detail

    def _clear_alert(mut self):
        self.alert_kind = ALERT_NONE
        self.alert_title = ""
        self.alert_detail = ""

    def _clear_result(mut self):
        self.result_title = ""
        self.result_body = ""
        self.result_url = ""
        self.result_query = ""

    def _stop_everything(mut self, reason: String):
        self.loop.stop_speaking()
        self.loop.end_reply()
        self._clear_result()
        var had_session = self.pill_state != STATE_LISTEN or self.busy or self.approval_hash != ""
        self.busy = False
        self.submitting = False
        self.typing = False
        self.form_pop_open = False
        self.presence.mode(ORB_LISTEN)
        self.presence.drive(1.0)
        self.presence.poke()
        if had_session:
            self.stopped_by_user = True
            self.mode_label = "STOPPED · AIRLOCK PAUSED"
            self.caption = reason
            self.work_step_label = "Paused by user"
            self._set_alert(ALERT_STOP, "STOPPED · AIRLOCK PAUSED", reason)
        else:
            if self.alert_kind == ALERT_STOP:
                self._clear_alert()
            self.mode_label = "LISTENING · LOCAL VOICE"
            self.caption = "Stopped — ready when you are."
        # Always forward interrupt so an orphaned server-side draft after a timeout still halts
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
                    self.rows.append(ManifestRow(fid, lbl, val, sk, sr))
            var mq = j.get(mnode, "missing_questions")
            self.missing_field = ""
            self.missing_question = ""
            if mq >= 0 and j.size(mq) > 0:
                var first = j.at(mq, 0)
                if j.get(first, "field_id") >= 0:
                    self.missing_field = j.text(j.get(first, "field_id"))
                if j.get(first, "question") >= 0:
                    self.missing_question = j.text(j.get(first, "question"))
            self.form_pop_open = False
            self._clear_result()
            self.pill_state = STATE_AIRLOCK
            self.work_progress = 100
            if self.missing_question != "":
                self.mode_label = "PAUSED · NEEDS YOUR ANSWER"
                self.caption = self.missing_question
            else:
                var short_h = head(self.approval_hash, 12) if self.approval_hash.byte_length() > 12 else self.approval_hash
                self.mode_label = "AIRLOCK GATE · SHA-256 " + short_h
                self.caption = "Review " + String(len(self.rows)) + " fields, then approve to submit."
            return True
        except:
            self.pill_state = STATE_LISTEN
            self.mode_label = "MANIFEST PARSE ERROR"
            self.caption = "Could not parse manifest from local engine."
            self._set_alert(ALERT_ERROR, "MANIFEST PARSE ERROR", "Could not parse manifest from local engine.")
            return False

    def _handle_utterance(mut self, text: String):
        var clean = String(text.strip())
        if clean == "":
            return
        self.heard = clean
        # Always classify through /api/intent FIRST so commands like "Stop.", "Send it",
        # or "open omxplorer" are never accidentally typed into a missing form field.
        self.presence.mode(ORB_THINK)
        self.mode_label = "LISTENING · ROUTING"
        self.caption = '"' + clean + '"'
        var answering = self.pill_state == STATE_AIRLOCK and self.missing_field != ""
        var has_form = self.form_url != ""
        var body = (
            '{"text":' + json_string(clean)
            + ',"answering_field":' + ("true" if answering else "false")
            + ',"has_form_url":' + ("true" if has_form else "false")
            + "}"
        )
        self._send_post(GOT_INTENT, "/api/intent", body, 15_000)

    def _live_subtitle(self) -> String:
        if self.voxtype_active:
            return "Paused while Voxtype dictates…"
        var is_resting_prompt = (
            self.caption == ""
            or self.caption.startswith("Live Talk")
            or self.caption.startswith("Wake Only")
        )
        if (
            self.muted
            and not self.voice_disabled
            and self.pill_state == STATE_LISTEN
            and not self.busy
            and self.alert_kind == ALERT_NONE
            and is_resting_prompt
        ):
            return "Mic muted — tap mic to talk"
        if not self.voice_disabled:
            var st = self.loop.state()
            if st == LOOP_LOADING:
                return "Loading local voice on GPU…"
            if st == LOOP_HEARING:
                return "Listening…"
            if st == LOOP_SPEAKING and not self.loop.barge:
                return self.caption if self.caption != "" else "Speaking · press Esc to stop"
            if st == LOOP_THINKING and self.heard != "":
                return "“" + self.heard + "”"
        return self.caption

    def _tick_voice(mut self):
        self.tick_count += 1
        if self.tick_count % 4 == 0:
            var rec = _is_voxtype_recording(self.voxtype_state_path)
            if rec:
                self.voxtype_active = True
                self.voxtype_cooldown = 40  # ~1.2s tail guard after push-to-talk release
            else:
                self.voxtype_active = False
                if self.voxtype_cooldown > 0:
                    self.voxtype_cooldown -= 4
                    if self.voxtype_cooldown < 0:
                        self.voxtype_cooldown = 0

        # Reconnect SSE stream with bounded backoff (handles 10-min MAX_STREAM_MS cleanly)
        if not self.sse_connected and self.token != "":
            self.sse_retry_ticks += 1
            if self.sse_retry_ticks >= self.sse_backoff_ticks:
                self._connect_sse()
                self.sse_backoff_ticks = min(self.sse_backoff_ticks * 2, 330)

        if not self.voice_disabled:
            self.loop.muted = self.muted or self.voxtype_active
            for ref e in self.loop.tick():
                if e.kind == READY:
                    self.voice_ready = True
                    if self.pill_state == STATE_LISTEN:
                        self.mode_label = "LISTENING · LOCAL VOICE READY"
                    print("OMXPLAY READY: gpu=" + self.loop.gpu(), flush=True)
                elif e.kind == FAILED:
                    self.mode_label = "TEXT MODE (voice unavailable)"
                    self.caption = e.text
                elif e.kind == STARTED:
                    if not self.loop.speaker.playing():
                        self.presence.mode(ORB_LISTEN)
                        self.presence.drive(1.0)
                elif e.kind == BARGED:
                    # Instant barge-in jiggle + stop TTS + interrupt running work
                    self.loop.stop_speaking()
                    self.presence.mode(ORB_LISTEN)
                    self.presence.drive(1.0)
                    self.presence.poke()
                    if self.busy or self.pill_state == STATE_WORK:
                        self._stop_everything("Stopped on voice barge-in. Tell me what to do next.")
                elif e.kind == HEARD:
                    if self.voxtype_active or self.voxtype_cooldown > 0 or _is_voxtype_recording(self.voxtype_state_path):
                        self.voxtype_cooldown = 40
                        print("OMXPLAY IGNORED (voxtype): " + e.text, flush=True)
                        self.loop.end_reply()
                    elif self.pill_state == STATE_LISTEN and not self.busy:
                        if not e.merged and _is_noise_only_filler(e.text):
                            print("OMXPLAY IGNORED (filler): " + e.text, flush=True)
                            self.loop.end_reply()
                        else:
                            var norm = _normalize_speech_words(e.text)
                            if norm == "wake mode" or norm == "wake only" or norm == "go to sleep":
                                self.wake_only = True
                                self.caption = 'Wake Only — say "Hey omx"…'
                                self._speak("Switched to wake word mode. Say hey omx whenever you need me.")
                            elif (
                                norm == "live mode"
                                or norm == "live talk"
                                or norm == "wake up"
                                or norm == "hey omx wake up"
                                or norm == "hey omx live talk"
                            ):
                                self.wake_only = False
                                self.caption = "Live Talk — speak naturally…"
                                self._speak("Live talk is on. Go ahead.")
                            elif self.wake_only and not _is_actionable_mic_utterance(e.text):
                                print("OMXPLAY IGNORED (ambient): " + e.text, flush=True)
                                self.loop.end_reply()
                            else:
                                print("OMXPLAY HEARD: " + e.text, flush=True)
                                self._handle_utterance(e.text)
                    else:
                        print("OMXPLAY HEARD: " + e.text, flush=True)
                        self._handle_utterance(e.text)

            if self.loop.first_ns != self.told_first_ns and self.loop.first_ns > 0:
                self.told_first_ns = self.loop.first_ns
                print("OMXPLAY FIRST_AUDIO: ms=" + String(Int(self.loop.first_audio_ms() + 0.5)), flush=True)

            var st = self.loop.state()
            if st == LOOP_HEARING:
                self.presence.mode(ORB_LISTEN)
                self.presence.drive(self.loop.level() * 5.0)
            elif st == LOOP_SPEAKING:
                self.presence.mode(ORB_SPEAK)
                self.presence.drive(self.loop.level() * 4.0)
            elif st == LOOP_THINKING or self.busy:
                self.presence.mode(ORB_THINK)
            elif self.presence.mascot.current() != MASCOT_HYPE:
                self.presence.mode(ORB_IDLE)
        else:
            if self.busy:
                self.presence.mode(ORB_THINK)
            elif self.presence.mascot.current() != MASCOT_HYPE:
                self.presence.mode(ORB_IDLE)

    def update(mut self, event: Event):
        if event.message == TICK:
            self._tick_voice()
        elif event.message == DRAFT_CHANGED:
            self.draft_text = event.text
        elif event.message == URL_CHANGED:
            self.form_url = event.text
        elif event.message == FOLDER_CHANGED:
            self.founder_folder = event.text
        elif event.message == TOGGLE_TYPING:
            self.typing = not self.typing
        elif event.message == TOGGLE_FORM_POP:
            if self.pill_state == STATE_LISTEN:
                self.form_pop_open = not self.form_pop_open
        elif event.message == CLOSE_FORM_POP:
            self.form_pop_open = False
        elif event.message == CLEAR_ALERT:
            self._clear_alert()
        elif event.message == CLEAR_RESULT:
            self._clear_result()
        elif event.message == REOPEN_RESULT_URL:
            if self.result_url != "":
                self._handle_utterance("open " + self.result_url)
        elif event.message == TOGGLE_WAKE_ONLY:
            self.wake_only = not self.wake_only
            self.caption = 'Wake Only — say "Hey omx"…' if self.wake_only else "Live Talk — speak naturally…"
        elif event.message == TOGGLE_PRESENCE:
            if self.presence.has_mascot():
                _ = self.presence.toggle()
        elif event.message == TOGGLE_THEME:
            self.dark = not self.dark
            self.theme_pinned = True
            self.themed = _build_theme(self.dark)
        elif event.message == PRESENCE_GESTURE:
            if event.number == TAP:
                self.presence.poke()
                if self.presence.kind == PRESENCE_ORB:
                    self.presence.drive(0.95)
            elif event.number == HOVER:
                if event.x < 0 or event.y < 0:
                    self.presence.look(0.0, 0.0, 0.0)
                else:
                    self.presence.look((event.x - 26.0) / 26.0, (event.y - 26.0) / 26.0, 0.75)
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
            self.form_pop_open = False
            self._clear_result()
            self.stopped_by_user = False
            self.submitted_ok = False
            self.submit_unconfirmed = False
            self.submitting = False
            self._clear_alert()
            self.busy = True
            self.pill_state = STATE_WORK
            self.work_progress = 20
            self.work_step_label = "Opening RAM-only Chromium & distilling fields…"
            self.presence.mode(ORB_THINK)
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
        elif event.message == APPROVE_SUBMIT and self.approval_hash != "" and not self.busy and not self.submitted_ok and not self.submit_unconfirmed:
            self.stopped_by_user = False
            self.submitted_ok = False
            self.submit_unconfirmed = False
            self.submitting = True
            self._clear_alert()
            self.busy = True
            self.pill_state = STATE_WORK
            self.work_progress = 85
            self.work_step_label = "Resolving Vault at DOM boundary & verifying outgoing wire body…"
            self.presence.mode(ORB_THINK)
            self.mode_label = "WORKING LIVE · VERIFYING SHA-256 & SUBMITTING"
            var body = '{"approval_hash":' + json_string(self.approval_hash) + ',"click_submit":true}'
            self._send_post(GOT_APPROVE, "/api/approve", body, 30_000)
        elif event.message == CLOSE_WIPE:
            self.loop.stop_speaking()
            self._clear_result()
            self.busy = False
            self.submitting = False
            self.submitted_ok = False
            self.submit_unconfirmed = False
            self.form_pop_open = False
            self._clear_alert()
            self.pill_state = STATE_LISTEN
            self.approval_hash = ""
            self.form_action = ""
            self.missing_field = ""
            self.missing_question = ""
            self.rows = List[ManifestRow]()
            self._send_post(GOT_CLOSE, "/api/session/close", "{}", 10_000)
        elif event.message == GOT_HEALTH:
            if event.error != "" or event.number != 200:
                self.connected = False
            else:
                self.connected = True
                self._connect_sse()
        elif event.message == GOT_INTENT:
            self.busy = False
            if event.error != "":
                self.caption = "Engine error: " + event.error
                self._set_alert(ALERT_ERROR, "ENGINE ERROR", event.error)
                self.loop.end_reply()
                return
            if event.number != 200:
                var err_spoken = String("")
                try:
                    var ej = Json.parse(event.text)
                    if ej.get(0, "spoken") >= 0:
                        err_spoken = ej.text(ej.get(0, "spoken"))
                except:
                    pass
                var err_msg = err_spoken if err_spoken != "" else _extract_error_msg(event.text, "Command failed.")
                self.mode_label = "COMMAND FAILED"
                self.caption = err_msg
                self._speak(err_msg)
                return
            try:
                var j = Json.parse(event.text)
                var intent = j.text(j.get(0, "intent")) if j.get(0, "intent") >= 0 else String("")
                var spoken = j.text(j.get(0, "spoken")) if j.get(0, "spoken") >= 0 else String("")
                var is_draft_cmd = (
                    event.text.find('"draft_form":true').or_else(-1) >= 0
                    or event.text.find('"draft_form": true').or_else(-1) >= 0
                )
                if intent == "stop":
                    self._stop_everything("Stopped.")
                    self._speak("Stopped.")
                elif intent == "approve" and self.approval_hash != "" and not self.submitted_ok and not self.submit_unconfirmed:
                    self.stopped_by_user = False
                    self.submitted_ok = False
                    self.submit_unconfirmed = False
                    self.submitting = True
                    self._clear_alert()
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
                    self.submitted_ok = False
                    self.submit_unconfirmed = False
                    self.submitting = False
                    self._clear_alert()
                    self.busy = True
                    self.pill_state = STATE_WORK
                    self.work_progress = 75
                    self.work_step_label = "Updating " + self.missing_field + " & recomputing SHA-256…"
                    self.mode_label = "WORKING LIVE · UPDATING DRAFT"
                    self.caption = 'Applying "' + self.heard + '" to ' + self.missing_field + "…"
                    self.presence.mode(ORB_THINK)
                    self._send_post(GOT_STEER, "/api/steer", body, 15_000)
                    self.loop.end_reply()
                elif spoken != "":
                    self._clear_alert()
                    var is_non_review_public = (
                        self.pill_state == STATE_LISTEN
                        and (
                            intent == "open_url"
                            or intent == "web_search"
                            or intent == "open_app"
                            or intent == "focus_app"
                            or intent == "answer"
                            or intent == "public_lookup"
                            or intent == "local_time"
                            or intent == "assistant_ping"
                            or intent == "chat"
                        )
                    )
                    if is_non_review_public:
                        var link_url = String("")
                        if j.get(0, "source_url") >= 0:
                            link_url = j.text(j.get(0, "source_url"))
                        elif j.get(0, "target") >= 0:
                            var cand_u = j.text(j.get(0, "target"))
                            if cand_u.startswith("https://") or cand_u.startswith("http://"):
                                link_url = cand_u
                        if link_url == "" and j.get(0, "answer") >= 0:
                            var ans_node = j.get(0, "answer")
                            var items_node = j.get(ans_node, "items")
                            if items_node >= 0 and j.size(items_node) > 0:
                                var item0 = j.at(items_node, 0)
                                if j.get(item0, "url") >= 0:
                                    var item_u = j.text(j.get(item0, "url"))
                                    if item_u.startswith("https://"):
                                        link_url = item_u
                        var card_head = String("REPLY")
                        if intent == "open_url":
                            card_head = "OPENED IN BROWSER"
                        elif intent == "web_search":
                            card_head = "OPENED WEB SEARCH"
                        elif intent == "open_app" or intent == "focus_app":
                            card_head = "DESKTOP APP"
                        elif intent == "answer" or intent == "public_lookup":
                            card_head = "LIVE LOOKUP"
                        elif intent == "local_time":
                            card_head = "LOCAL CLOCK"
                        self.result_title = card_head
                        self.result_body = spoken
                        self.result_url = link_url
                        self.result_query = self.heard
                        print(
                            '[omxplay] "' + self.heard + '" -> ' + spoken + (" (" + link_url + ")" if link_url != "" else ""),
                            flush=True,
                        )
                    self.mode_label = "DONE · " + intent.upper()
                    self.caption = spoken
                    self.presence.drive(0.9)
                    self._speak(spoken)
                elif intent == "browser_task" and is_draft_cmd and self.pill_state == STATE_LISTEN and self.form_url != "":
                    self.stopped_by_user = False
                    self.submitted_ok = False
                    self.submit_unconfirmed = False
                    self.submitting = False
                    self._clear_alert()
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
                    self.caption = 'Heard "' + self.heard + '" — Approve & Submit, Take Over, or Close & Wipe.'
                    self.loop.end_reply()
                elif intent == "browser_task" and self.pill_state == STATE_LISTEN and self.form_url == "":
                    self.mode_label = "LISTENING · LOCAL VOICE"
                    self.caption = "Tap the form icon to open a URL in Airlock."
                    self._speak("Tap the form icon and paste a form URL so I can draft it in Airlock.")
                else:
                    self.caption = "Heard: " + self.heard
                    self.loop.end_reply()
            except:
                self.caption = event.text
                self.loop.end_reply()
        elif event.message == GOT_START:
            self.busy = False
            self.submitting = False
            if event.error != "" or event.number != 200:
                var status_str = String("")
                var err_msg = _extract_error_msg(event.text, event.error)
                try:
                    var j = Json.parse(event.text)
                    if j.get(0, "status") >= 0:
                        status_str = j.text(j.get(0, "status"))
                except:
                    pass
                self.pill_state = STATE_LISTEN
                if self.stopped_by_user or status_str == "interrupted":
                    self.mode_label = "STOPPED · AIRLOCK PAUSED"
                    self.caption = "Halted immediately. Zero unapproved writes or clicks."
                    self._set_alert(ALERT_STOP, "STOPPED · AIRLOCK PAUSED", "Halted immediately. Zero unapproved writes or clicks.")
                else:
                    self.mode_label = "AIRLOCK ERROR"
                    self.caption = err_msg
                    self._set_alert(ALERT_ERROR, "AIRLOCK ERROR", err_msg)
                self.loop.end_reply()
            else:
                if self._parse_manifest_json(event.text, "manifest"):
                    self._clear_alert()
                    if self.missing_question != "":
                        var q = self.missing_question
                        self._speak(q)
                    else:
                        self._speak("Manifest ready. Review the fields and confirm when you want me to submit.")
                else:
                    self.loop.end_reply()
        elif event.message == GOT_STEER:
            self.busy = False
            self.submitting = False
            if event.number == 200:
                self.submitted_ok = False
                self.submit_unconfirmed = False
                if self._parse_manifest_json(event.text, "manifest"):
                    self._clear_alert()
                    self._speak("Draft updated. Ready for your confirmation.")
            else:
                self.pill_state = STATE_AIRLOCK
                var steer_err = _extract_error_msg(event.text, event.error)
                self.mode_label = "STEER ERROR"
                self.caption = steer_err
                self._set_alert(ALERT_ERROR, "STEER ERROR", steer_err)
        elif event.message == GOT_APPROVE:
            self.busy = False
            self.submitting = False
            if event.number == 200:
                self.submitted_ok = True
                self.submit_unconfirmed = False
                self._clear_alert()
                self.pill_state = STATE_AIRLOCK
                self.mode_label = "SUBMITTED · WIRE HASH VERIFIED"
                self.caption = "Submitted exact approved bytes. Close & Wipe to erase RAM."
                self.presence.mode(MASCOT_HYPE)
                self.presence.poke()
                self.presence.drive(1.0)
                self._speak("Submitted cleanly. Matches your approved manifest.")
            else:
                self.pill_state = STATE_AIRLOCK
                var st = _extract_status(event.text)
                var reason = _extract_error_msg(event.text, event.error)
                if st == "submitted_unconfirmed":
                    self.submit_unconfirmed = True
                    self.mode_label = "SENT · UNCONFIRMED"
                    self.caption = reason
                    self._set_alert(ALERT_WARN, "SENT · UNCONFIRMED, CHECK PORTAL", reason)
                    self._speak("Submission went out, but the portal did not confirm. Please check the portal.")
                else:
                    self.mode_label = "SUBMISSION REFUSED (SAFETY)"
                    self.caption = reason
                    self._set_alert(ALERT_ERROR, "SUBMISSION REFUSED (SAFETY)", reason)
                    self._speak("I paused submission: " + reason)
        elif event.message == GOT_CLOSE:
            self.submitted_ok = False
            self.submit_unconfirmed = False
            self.submitting = False
            self.form_pop_open = False
            self._clear_alert()
            self.mode_label = "WIPED · 0 B RETAINED"
            self.caption = "Wiped to 0 B · RAM & VRAM erased."
            self._speak("All clean. Zero bytes left behind.")
        elif event.message == SSE_EVENT:
            self.sse_backoff_ticks = 33
            self.connected = True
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
                    var had_session = self.pill_state != STATE_LISTEN or self.busy or self.approval_hash != ""
                    self.busy = False
                    self.submitting = False
                    if had_session:
                        self.mode_label = "STOPPED · AIRLOCK PAUSED"
                        self.caption = "Interrupted by user."
                        self._set_alert(ALERT_STOP, "STOPPED · AIRLOCK PAUSED", "Interrupted by user.")
                    elif self.alert_kind != ALERT_STOP:
                        self.mode_label = "LISTENING · LOCAL VOICE"
                        self.caption = "Stopped — ready when you are."
                elif event.name == "wiped":
                    self._clear_result()
                    self.submitted_ok = False
                    self.submit_unconfirmed = False
                    self.submitting = False
                    self.form_pop_open = False
                    self._clear_alert()
                    self.pill_state = STATE_LISTEN
                    self.mode_label = "WIPED · 0 B RETAINED"
            except:
                pass
        elif event.message == SSE_END:
            self.sse_connected = False

    def view(self) -> View:
        var coop_lbl = "Resume Airlock" if self.coop else "Take Over"
        var body_items = List[View]()

        # Hidden menu lends global Escape panic-stop shortcut anywhere in the Island
        body_items.append(
            MenuBar([Menu("Airlock", [Item("Stop", STOP_NOW, shortcut="Escape")])]).hidden()
        )

        # 1. Slim top micro-strip: live trust badge + compact presence & theme icon pills
        var badge_text = String("127.0.0.1 · 0 B out")
        var badge_tone = BADGE_OK
        if not self.connected:
            badge_text = "Connecting 127.0.0.1…"
            badge_tone = BADGE_PLAIN
        elif self.alert_kind == ALERT_ERROR:
            badge_text = "Safety Refusal · Blocked" if self.alert_title.find("REFUSED").or_else(-1) >= 0 else "Airlock Error"
            badge_tone = BADGE_BAD
        elif self.alert_kind == ALERT_WARN:
            badge_text = "Sent · Unconfirmed"
            badge_tone = BADGE_WARN
        elif self.alert_kind == ALERT_STOP or self.missing_field != "" or self.coop:
            badge_text = "Airlock Paused"
            badge_tone = BADGE_WARN
        elif self.submitted_ok:
            badge_text = "Wire Verified · 0 leaks"
            badge_tone = BADGE_OK

        var top_items = List[View]()
        top_items.append(_status_badge(badge_text, badge_tone))
        top_items.append(Spacer())
        top_items.append(
            StagePill(
                "mic" if not self.wake_only else "bell",
                "Live Talk" if not self.wake_only else "Wake Only",
                TOGGLE_WAKE_ONLY,
                compact=False,
            )
        )
        if self.presence.has_mascot():
            var p_label = "Orb" if self.presence.kind == PRESENCE_MASCOT else "Spirit"
            top_items.append(StagePill("sparkles", p_label, TOGGLE_PRESENCE, compact=True))
        top_items.append(
            StagePill("sun" if self.dark else "moon", "Light" if self.dark else "Dark", TOGGLE_THEME, compact=True)
        )
        body_items.append(HStack(top_items^, spacing=SPACE_S).align(CENTER).fill())

        # 2. Main Floating Island Bar (64pt pill, ZERO exposed textboxes at rest)
        var orb_view = (
            Canvas(ORB_CANVAS, self.presence.version(), on_gesture=PRESENCE_GESTURE, hover=True)
            .see_through()
            .width(52)
            .height(52)
            .tag("orb-small")
            .tooltip("Tap to bounce · switch Orb/Spirit in top bar")
        )
        var tools = List[View]()
        tools.append(StageTool("Close keyboard" if self.typing else "Type command", TOGGLE_TYPING, "keyboard"))
        tools.append(
            HStack(
                StageTool("Open form in Airlock", TOGGLE_FORM_POP, "external-link"),
                spacing=0,
            ).tag("airlock-form-btn")
        )
        if self.busy or self.pill_state != STATE_LISTEN:
            tools.append(StageTool("Stop (Esc)", STOP_NOW, "square"))

        var chat = StageChat(
            orb_view^,
            self.draft_text,
            'Type command or answer…' if self.typing else 'Say "open omxplorer", "search …", or tap form icon…',
            on_change=DRAFT_CHANGED,
            on_submit=SEND_SAY,
            on_mic=TOGGLE_MUTE,
            subtitle=self._live_subtitle(),
            field=self.typing,
            tools=tools^,
            mic="Unmute Mic" if self.muted else "Mute Mic",
            mic_icon="mic-off" if self.muted else "mic",
        )
        body_items.append(
            HStack(chat^.grow(), spacing=0).align(CENTER).padding(6, 8).height(64).fill().tag("stage-bar")
        )

        # Always-visible wrapping status banner for stop, safety refusal, unconfirmed send, and error states
        if self.alert_kind != ALERT_NONE:
            var is_err = self.alert_kind == ALERT_ERROR
            var is_warn = self.alert_kind == ALERT_WARN
            var alert_icon = "triangle-alert" if (is_err or is_warn) else "square"
            var alert_pill = "Blocked" if is_err else ("Unconfirmed" if is_warn else "Paused")
            var alert_tone = BADGE_BAD if is_err else BADGE_WARN
            var alert_card = VStack(
                HStack(
                    _section_head(alert_icon, self.alert_title).grow(),
                    _status_badge(alert_pill, alert_tone),
                    Button("Dismiss", CLEAR_ALERT, ICON_ONLY, "x"),
                    spacing=SPACE_S,
                ).align(CENTER).fill(),
                Text(self.alert_detail),
                spacing=SPACE_S,
            ).align(START).fill().tag("stage-card")
            body_items.append(alert_card^)

        # 3. Visible Live Action / Lookup Result Card in Resting Island
        if self.pill_state == STATE_LISTEN and not self.form_pop_open and self.result_body != "":
            var res_icon = String("message-square")
            if self.result_title == "OPENED IN BROWSER" or self.result_title == "OPENED WEB SEARCH":
                res_icon = "external-link"
            elif self.result_title == "DESKTOP APP":
                res_icon = "zap"
            elif self.result_title == "LIVE LOOKUP":
                res_icon = "globe"
            var head_row = List[View]()
            head_row.append(_section_head(res_icon, self.result_title).grow())
            if self.result_url != "":
                head_row.append(Button("Open Page", on_tap=REOPEN_RESULT_URL))
            head_row.append(Button("Dismiss", CLEAR_RESULT, ICON_ONLY, "x"))
            var res_body = List[View]()
            if self.result_query != "":
                res_body.append(Text('You: “' + self.result_query + '”', style=CAPTION))
            res_body.append(Text(self.result_body))
            if self.result_url != "":
                res_body.append(Text(self.result_url, style=CAPTION))
            var res_items = List[View]()
            res_items.append(HStack(head_row^, spacing=SPACE_S).align(CENTER).fill())
            res_items.append(Scroll(VStack(res_body^, spacing=4).fill(), height=108).fill())
            body_items.append(VStack(res_items^, spacing=6).align(START).fill().tag("stage-card"))

        # 3b. Unfolded Form Setup Drawer (only mounted when form trigger is tapped)
        if self.form_pop_open and self.pill_state == STATE_LISTEN:
            var drawer = VStack(
                HStack(
                    _section_head("external-link", "Open Form in Airlock").grow(),
                    Button("Close", CLOSE_FORM_POP, ICON_ONLY, "x"),
                    spacing=SPACE_S,
                ).align(CENTER).fill(),
                Text("Zero bytes sent until you approve the SHA-256 manifest.", style=CAPTION),
                TextField(
                    self.form_url,
                    placeholder="Funding / grant form URL (https://…)",
                    on_change=URL_CHANGED,
                    on_submit=START_FORM,
                    on_cancel=CLOSE_FORM_POP,
                ).fill(),
                TextField(
                    self.founder_folder,
                    placeholder="Founder Folder path (optional)",
                    on_change=FOLDER_CHANGED,
                    on_submit=START_FORM,
                    on_cancel=CLOSE_FORM_POP,
                ).fill(),
                HStack(
                    Button("Open in Airlock", on_tap=START_FORM, style=PROMINENT).disabled(self.busy or self.form_url == ""),
                    Button("Cancel", on_tap=CLOSE_FORM_POP),
                    spacing=SPACE_S,
                ),
                spacing=SPACE_S,
            ).align(START).fill().tag("stage-card")
            body_items.append(drawer^)

        # 4. State 2 · Working Live OR State 3 · Airlock Gate (bloomed cleanly below the Island)
        if self.pill_state == STATE_WORK:
            var work_card = VStack(
                HStack(
                    _section_head("zap", "Working Live").grow(),
                    _status_badge("Verifying wire…" if self.submitting else "0 B sent", BADGE_WARN if self.submitting else BADGE_OK),
                    spacing=SPACE_S,
                ).align(CENTER).fill(),
                ProgressBar(self.work_progress).fill(),
                Text(self.work_step_label, style=CAPTION),
                HStack(
                    Button(coop_lbl, on_tap=TOGGLE_COOP),
                    Button("Stop (Esc)", on_tap=STOP_NOW, style=PROMINENT),
                    spacing=SPACE_S,
                ),
                spacing=SPACE_S,
            ).align(START).fill().tag("stage-card")
            body_items.append(work_card^)
        elif self.pill_state == STATE_AIRLOCK:
            var short_h = head(self.approval_hash, 10) if self.approval_hash.byte_length() > 10 else self.approval_hash
            var manifest_rows = List[View]()
            for i in range(len(self.rows)):
                ref r = self.rows[i]
                manifest_rows.append(_manifest_row(r))
            if self.form_action != "":
                manifest_rows.append(StageNote("Target action: " + self.form_action))

            var gate_items = List[View]()
            gate_items.append(
                HStack(
                    _section_head("lock", "Airlock Gate"),
                    Pill(String(len(self.rows)) + " fields"),
                    Spacer(),
                    _status_badge("SHA-256 " + short_h, BADGE_WARN if self.missing_field != "" else BADGE_OK),
                    spacing=SPACE_S,
                ).align(CENTER).fill()
            )
            if self.missing_question != "":
                gate_items.append(Text(self.missing_question, style=CAPTION))
            gate_items.append(
                Scroll(VStack(manifest_rows^, spacing=6).fill(), height=362).fill()
            )
            var approve_lbl = "Submitted" if self.submitted_ok else ("Sent · Check Portal" if self.submit_unconfirmed else "Approve & Submit")
            gate_items.append(
                HStack(
                    Button(approve_lbl, on_tap=APPROVE_SUBMIT, style=PROMINENT, icon="check").disabled(self.missing_field != "" or self.coop or self.submitted_ok or self.submit_unconfirmed),
                    Button(coop_lbl, on_tap=TOGGLE_COOP),
                    Button("Close & Wipe", on_tap=CLOSE_WIPE, icon="trash-2"),
                    spacing=SPACE_S,
                )
            )
            body_items.append(
                VStack(gate_items^, spacing=SPACE_S).align(START).padding(12, 14).fill().tag("stage-panel")
            )

        return VStack(body_items^, spacing=10).padding(12, 16).fill()
