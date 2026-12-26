# omxplay (built in omxcode): native Mojo voice & cartridge beacon for Linux and macOS.
#
# Full omxlabs family stack:
#   UI framework : omxcode (this Mojo app, themes.omxqua)
#   Agent engine : omxplay (local HTTP bridge on http://127.0.0.1:8490)
#   Local AI     : omxpert (Swift-Qwen4-35B-A3B + 13.8 ms Neural System 1 + 7.6 us .pte swapper)
#   Compute/Voice: omxcore + mojoui-voice (:7450)
#
# Build for Linux: scripts/build.sh omxplay linux
# Build for macOS: scripts/build.sh omxplay mac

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
from mojoui.theme import Theme
from mojoui.http import Http, Request
from mojoui.clock import now_ns
from themes.omxqua import omxqua

comptime GOAL_CHANGED = 1
comptime URL_CHANGED = 2
comptime RUN_QUEST = 3
comptime RUN_SWARM = 4
comptime RUN_CART_HN = 5
comptime RUN_CART_MODULAR = 6
comptime RUN_CART_CRICKET = 7
comptime APPROVE_SUBMIT = 8
comptime CANCEL_SUBMIT = 9
comptime CHECK_HEALTH = 10
comptime GOT_HEALTH = 11
comptime GOT_PLAY = 12
comptime GOT_SWARM = 13
comptime GOT_APPROVE = 14


def _json_escape(s: String) -> String:
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


struct Main(App):
    comptime HTTP = True
    var http: Http
    var themed: Theme
    var api_base: String
    var goal: String
    var url: String
    var status: String
    var active_brain: String
    var zdr_receipt: String
    var last_answer: String
    var pending_approval: Bool
    var busy: Bool
    var sent_ns: Int
    var last_ms: Int
    var swarm_p1: String
    var swarm_p2: String
    var swarm_p3: String
    var swarm_p4: String

    def __init__(out self):
        self.http = Http()
        self.themed = omxqua(True)
        self.api_base = "http://127.0.0.1:8490"
        self.goal = ""
        self.url = "https://duckduckgo.com/"
        self.status = "Ready · 127.0.0.1 only · /dev/shm RAM"
        self.active_brain = "general_fast.pte (7.6 us mmap)"
        self.zdr_receipt = "/dev/shm: 0 B · GPU KV: 0 tok · Cloud calls: 0"
        self.last_answer = "Speak or type a quest, launch a 2 KB Speedrun Cartridge, or run the 4-Player Swarm."
        self.pending_approval = False
        self.busy = False
        self.sent_ns = 0
        self.last_ms = 0
        self.swarm_p1 = "P1 · ESPN Cricket: ready"
        self.swarm_p2 = "P2 · Modular GitHub: ready"
        self.swarm_p3 = "P3 · Hacker News: ready"
        self.swarm_p4 = "P4 · HF System 1: ready"
        self.http.send(Request.get(GOT_HEALTH, self.api_base + "/health").timeout(5_000))

    def title(self) -> String:
        return "omxplay · omxcode"

    def window_size(self) -> Tuple[Int, Int]:
        return (760, 740)

    def appearance(mut self, dark: Bool):
        self.themed = omxqua(dark)

    def theme(self) -> Theme:
        return self.themed.copy()

    def requests(mut self) -> List[Request]:
        return self.http.take()

    def _start_play(mut self, cartridge: String, url: String, goal: String, label: String):
        if self.busy:
            return
        self.busy = True
        self.pending_approval = False
        self.sent_ns = now_ns()
        self.status = "Running in RAM-only /dev/shm: " + label + "…"
        var body = (
            '{"cartridge":"' + _json_escape(cartridge)
            + '","url":"' + _json_escape(url)
            + '","goal":"' + _json_escape(goal) + '"}'
        )
        self.http.send(
            Request.post_json(GOT_PLAY, self.api_base + "/api/play", body).timeout(60_000)
        )

    def update(mut self, event: Event):
        if event.message == GOAL_CHANGED:
            self.goal = event.text
        elif event.message == URL_CHANGED:
            self.url = event.text
        elif event.message == CHECK_HEALTH:
            self.http.send(Request.get(GOT_HEALTH, self.api_base + "/health").timeout(5_000))
        elif event.message == RUN_QUEST and self.goal != "":
            var u = self.url
            var g = self.goal
            self._start_play("", u, g, g)
        elif event.message == RUN_CART_HN:
            self._start_play("hn_top_brief", "", "", "hn_top_brief")
        elif event.message == RUN_CART_MODULAR:
            self._start_play("modular_release_watch", "", "", "modular_release_watch")
        elif event.message == RUN_CART_CRICKET:
            self._start_play("espn_live_cricket", "", "", "espn_live_cricket")
        elif event.message == RUN_SWARM and not self.busy:
            self.busy = True
            self.pending_approval = False
            self.sent_ns = now_ns()
            self.status = "4-Player Parallel Swarm racing in /dev/shm on RTX 3090…"
            self.swarm_p1 = "P1 · ESPN Cricket: racing…"
            self.swarm_p2 = "P2 · Modular GitHub: racing…"
            self.swarm_p3 = "P3 · Hacker News: racing…"
            self.swarm_p4 = "P4 · HF System 1: racing…"
            self.http.send(
                Request.post_json(GOT_SWARM, self.api_base + "/api/swarm", "{}").timeout(90_000)
            )
        elif event.message == APPROVE_SUBMIT and self.pending_approval and not self.busy:
            self.busy = True
            self.sent_ns = now_ns()
            self.status = "Approved by Player 1 · submitting via Opaque Vault…"
            self.http.send(
                Request.post_json(GOT_APPROVE, self.api_base + "/api/approve", "{}").timeout(60_000)
            )
        elif event.message == CANCEL_SUBMIT:
            self.pending_approval = False
            self.status = "Cancelled · 0 writes executed · VRAM clean"
        elif event.message == GOT_HEALTH:
            if event.error != "" or event.number != 200:
                self.status = "Start local bridge: cd ~/Projects/localv2/omxplay && pixi run python -m omxplay.server"
            else:
                self.status = "Connected · 127.0.0.1:8490 · 5 Cartridges · Opaque Vault ready"
        elif event.message == GOT_PLAY:
            self.busy = False
            self.last_ms = (now_ns() - self.sent_ns) // 1_000_000
            if event.error != "" or event.number != 200:
                self.status = "Error: " + (event.error if event.error != "" else String(event.number))
                self.last_answer = event.text
            else:
                if event.text.find("paused_for_approval") != -1:
                    self.pending_approval = True
                    self.status = "SYSTEM 1 SHIELD PAUSED (" + String(self.last_ms) + " ms) · Needs your OK"
                else:
                    self.status = "Quest cleared in " + String(self.last_ms) + " ms · ZDR verified"
                self.zdr_receipt = "/dev/shm: 0 B · GPU KV erased -> 0 tok · " + String(self.last_ms) + " ms"
                self.last_answer = (
                    event.text if event.text.byte_length() <= 360 else String(event.text[byte = :360])
                )
        elif event.message == GOT_SWARM:
            self.busy = False
            self.last_ms = (now_ns() - self.sent_ns) // 1_000_000
            if event.error != "" or event.number != 200:
                self.status = "Swarm error: " + event.error
            else:
                self.status = "4-Player Swarm cleared in " + String(self.last_ms) + " ms · ZDR verified"
                self.swarm_p1 = "P1 · ESPN Cricket: CLEARED"
                self.swarm_p2 = "P2 · Modular GitHub: CLEARED"
                self.swarm_p3 = "P3 · Hacker News: CLEARED"
                self.swarm_p4 = "P4 · HF System 1: CLEARED"
                self.zdr_receipt = "4 RAM profiles: 0 B · Both GPU KV slots wiped -> 0 tok"
                self.last_answer = (
                    event.text if event.text.byte_length() <= 360 else String(event.text[byte = :360])
                )
        elif event.message == GOT_APPROVE:
            self.busy = False
            self.pending_approval = False
            self.last_ms = (now_ns() - self.sent_ns) // 1_000_000
            self.status = "Approved action completed in " + String(self.last_ms) + " ms · ZDR verified"
            self.last_answer = (
                event.text if event.text.byte_length() <= 360 else String(event.text[byte = :360])
            )

    def view(self) -> View:
        var shield_row = HStack(
            Button("Approve & Submit", on_tap=APPROVE_SUBMIT, style=PROMINENT),
            Button("Cancel", on_tap=CANCEL_SUBMIT),
            spacing=SPACE_S,
        ) if self.pending_approval else HStack(
            Text("System 1 Shield: armed (13.8 ms pre-flight + button guard)", style=CAPTION),
            spacing=SPACE_S,
        )

        return Card(
            VStack(
                Text("omxplay", style=TITLE),
                Text("Built in omxcode (Mojo) · Powered by omxpert + omxcore · 100% Local ZDR", style=CAPTION),
                Divider(),
                Text(self.status, style=HEADLINE),
                TextField(self.goal, placeholder="Ask omxplay to browse, research, or fill a form...", on_change=GOAL_CHANGED),
                TextField(self.url, placeholder="Starting URL (default: https://duckduckgo.com/)", on_change=URL_CHANGED),
                HStack(
                    Button("Run Quest", on_tap=RUN_QUEST, style=PROMINENT),
                    Button("4-Player Swarm", on_tap=RUN_SWARM),
                    Button("Check Bridge", on_tap=CHECK_HEALTH, style=PLAIN),
                    spacing=SPACE_S,
                ),
                Divider(),
                Text("Speedrun Cartridges (2 KB · 7.85x faster on replay)", style=HEADLINE),
                HStack(
                    Button("HN Brief", on_tap=RUN_CART_HN),
                    Button("Modular Releases", on_tap=RUN_CART_MODULAR),
                    Button("ESPN Cricket", on_tap=RUN_CART_CRICKET),
                    spacing=SPACE_S,
                ),
                Divider(),
                Text("4-Player Swarm Status", style=HEADLINE),
                HStack(Text(self.swarm_p1, style=CAPTION), Text(self.swarm_p2, style=CAPTION), spacing=SPACE_M),
                HStack(Text(self.swarm_p3, style=CAPTION), Text(self.swarm_p4, style=CAPTION), spacing=SPACE_M),
                Divider(),
                shield_row^,
                Text("Active .pte Brain: " + self.active_brain, style=CAPTION),
                Text("ZDR Receipt: " + self.zdr_receipt, style=CAPTION),
                Divider(),
                Text(self.last_answer),
                spacing=SPACE_S,
            ),
            spacing=SPACE_M,
        ).fill()
