# What an app provides, and the platform-independent loop every host runs.

from mojoui.view import View, CANVAS, BOARD, FIELD, WEBCOMP, NO_MSG, PAN, ZOOM, KEY, PRESS, RELEASE, IME_COMMIT, BOARD_LIVE, BOARD_ZOOM, BOARD_VIEW, BOARD_PICK
from mojoui.graphemes import next_grapheme
from mojoui.look import resolve_layout
from mojoui.diff import Diff, diff
from mojoui.canvas import Surface
from mojoui.scene import Scene
from mojoui.theme import Theme
from mojoui.http import Request
from mojoui.effects import Every, Timer, Wake, InFlight, start, Backend, POLL_US, POLL_FALLBACK_US
from mojoui.wake import fx_wake_active
from mojoui.webcomponent import Command, is_event_name, is_widget_tag
from mojoui.systemask import SystemAsk, ASK_LOCATE
from mojoui.location import Fix, test_fix
from mojoui.actions import Actions
from mojoui.json import Json, json_string
from mojoui.embed import is_web_url
from mojoui.clock import now_ns
from mojoui.hangmarks import begin, end, MARK_UPDATE, MARK_VIEW, MARK_DRAW
from std.os import getenv


struct Event(Copyable, Movable):
    """What happened: which message, plus any value it carries.

    Buttons: just `message`. TextField: `text` = the field's contents.
    Toggle: `number` = 1 or 0. Dropdown: `number` = index, `text` = option.
    Slider: `number` = 0–100.
    Canvas gestures: `number` = PAN, ZOOM, TAP, PRESS, RELEASE, DOUBLE or KEY (`text` = the key); `x`, `y` = pointer position in the canvas
    (points from its top-left); PAN: `dx`, `dy` = movement in points; ZOOM: `zoom` = scale factor; PRESS, PAN, RELEASE:
    `pressure` = the pen's pressure, 0–1 (0: the device has none: a mouse, a finger; mojoui.ink then takes one from speed).
    Canvas frames: `number` = microseconds since the previous frame.
    HTTP replies (mojoui.http): `message` = the request's msg, `id` = its id, `number` = the status (0: no reply),
    `text` = the body, `error` = why there's no reply ("" when there is one, a 500 too).
    HTTP streams (Request.stream(end)): each piece: `message` = the request's msg, `id`, `name` = the SSE event's type
    ("message") or "chunk", `text` = its data, `number` = 1, 2, …; then the end: `message` = end, `number` = the status,
    `text` = the body (a status that isn't 2xx), `error` = why it stopped early ("cancelled", "timed out…", "ended early…").
    Timers (App.every): `message` = the timer's msg, `number` = how many ticks so far (1, 2, …).
    Widgets (mojoui.webcomponent): an event: `message` = on_event, `id` = the widget's id, `name` = the event, `text` = its
    payload (JSON). A command's reply: `message` = its reply msg, `id` = its id, `name` = the command, `text` = the answer
    (JSON), `number` = 1 (0 when there's none), `error` = why there's none.
    """

    var message: Int
    var text: String
    var number: Int
    var x: Float64
    var y: Float64
    var dx: Float64
    var dy: Float64
    var zoom: Float64
    var id: Int
    var error: String
    var name: String
    var pressure: Float64

    def __init__(
        out self, message: Int, text: String, number: Int,
        x: Float64 = 0, y: Float64 = 0, dx: Float64 = 0, dy: Float64 = 0, zoom: Float64 = 1,
        id: Int = 0, error: String = "", name: String = "", pressure: Float64 = 0,
    ):
        self.message = message
        self.text = text
        self.number = number
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
        self.zoom = zoom
        self.id = id
        self.error = error
        self.name = name
        self.pressure = pressure


trait App(Movable, Deinitable):
    comptime HTTP: Bool = False
    """True: the app sends HTTP requests (requests()), so its build links the transport (mojoui.effects.Backend: libc
    sockets and threads). Apps that don't keep their binaries free of both (the Apple stubs list no socket calls)."""
    comptime GPU_CANVAS: Bool = False
    """True: a canvas draws on the GPU (mojoui.gpu). A desktop host may then show its pictures straight from the GPU
    (mojoui.present): it probes CUDA↔GL before the app is made and, when that works, asks GTK for its GL renderer and
    points the app's GPU work at the display's GPU (D-737, D-738). Other apps keep the host's defaults (D-752).
    Every app with a GPU canvas declares it (examples/gpu, lens, particles; D-5310): its pictures then never leave the
    GPU where the host can take them, and fall back to the copy where it can't. Apps without one leave it False, so
    they start no CUDA and keep GTK's own renderer. Plain pixel functions draw into a canvas with Gpu.draw."""
    comptime GPU_2D: Bool = False
    """True: a canvas may ask for the GPU 2D renderer (Canvas(…).gpu()) on any screen, not only the first. GTK picks its
    renderer once, when the window opens, and the GPU 2D renderer needs its GL renderer (its Vulkan one copies GL
    textures through the CPU on NVIDIA, D-737), so the GTK host asks for it at start for an app that declares this or
    whose first screen has a .gpu() canvas (D-7562). An app that shows a .gpu() canvas later without declaring it gets
    GSK nodes there, and the host says once why and what to declare. Other apps keep GTK's own renderer (D-752)."""

    def __init__(out self):
        """The starting state. Hosts create the app themselves."""
        ...

    @staticmethod
    def init_shared():
        """Builds what every session of a process shares (large read-only data, GPU buffers), once,
        before the first session; see mojoui.shared. Sessions find it with get_shared()."""
        pass

    def title(self) -> String:
        """The window title."""
        ...

    def update(mut self, event: Event):
        """Changes the state in response to an event (a tap, typing, a toggle…)."""
        ...

    def view(self) -> View:
        """Describes the whole screen for the current state."""
        ...

    def row(self, list_id: Int, index: Int) -> String:
        """The text of one row of a LazyList (hosts ask only for rows on screen)."""
        return ""

    def describe(self, canvas: Int, first: Int, count: Int) -> String:
        """Canvas `canvas`'s content as text, for an agent (D-163): `count` rows from shown row `first`
        (count 0: what's on screen), tab-separated; "" when the canvas has no text to offer."""
        return ""

    def bench_step(mut self, canvas: Int, name: String) -> Tuple[Float64, Float64]:
        """A benchmark's hook (the GTK framebench: dragone, drag40, undoredo, open; goal 79): the app prepares the step on
        Canvas `canvas` and says where it starts, in points; (-1, -1) when there's no such step. The default: none."""
        return (-1.0, -1.0)

    def spot(self, canvas: Int, name: String) -> Tuple[Float64, Float64]:
        """Where on Canvas `canvas` the part called `name` is drawn (a grid's column header), in points from the canvas's
        top-left; (-1, -1) when there's none. Test drivers and agents reach drawn parts with it (a drag that starts on a
        header: goal 41 M8's linkdrag step)."""
        return (-1.0, -1.0)

    def draw(mut self, canvas: Int, mut surface: Surface):
        """Paints Canvas `canvas` into `surface` (its real pixel size). May update state
        shown elsewhere on screen (e.g. how long drawing took); hosts refresh it afterwards."""
        surface.fill(0)

    def draw_scene(mut self, canvas: Int, mut scene: Scene) -> Bool:
        """Canvas `canvas` as a display list (goal 26): hosts with a GPU path draw it (GTK: render nodes) instead of
        pixels. Returns False (the default) when the canvas only paints pixels (draw())."""
        return False

    def caret(self, canvas: Int) -> Tuple[Float64, Float64, Float64, Float64]:
        """Where the text caret is on Canvas `canvas` (x, y, w, h in points; x < 0: none): the host places the input
        method's candidate window there (goal 79). The default: none."""
        return (-1.0, 0.0, 0.0, 0.0)

    def takes_text(self, canvas: Int) -> Bool:
        """True: words are being written on Canvas `canvas` now: what is typed goes through the system's input method and comes
        as text (IME_COMMIT, IME_PREEDIT). False (the default): every key pressed is a KEY, its character its name: a shortcut,
        a cell's first letter (review 6, M2: an input method on every canvas took the letters from every app but one)."""
        return False

    def takes_paste(self, canvas: Int) -> Bool:
        """True: Ctrl+V / Cmd+V on Canvas `canvas` also brings the system clipboard's text (PASTE, after its KEY). The default:
        the KEY alone."""
        return False

    def takes_paste_files(self, canvas: Int) -> Bool:
        """(goal 82) True: a paste on Canvas `canvas` whose clipboard holds a picture or copied files brings them instead (PASTE_FILE,
        a path each; a picture written to a PNG first). The default: no (the text, as before)."""
        return False

    def hears_key_ups(self) -> Bool:
        """True: a modifier let go comes as a KEY of its own ("KeyUp:Control_L"; mojoui.doubletap), and on a Mac pressed
        ("Meta_L"), as GTK sends it. The default: no."""
        return False

    def window_size(self) -> Tuple[Int, Int]:
        """The window's starting size in points, on desktops."""
        return (480, 560)

    def resize(mut self, width: Int, height: Int):
        """The window's content area is now width × height points: hosts say so when it opens and whenever it
        changes (a person resizing it, a tiling desktop, a phone turning). Apps that lay out to the window keep
        it; size changes reach the screen as patches, not rebuilds. The default ignores it."""
        pass

    def records(self) -> Bool:
        """True asks the host to record a report from launch (the Mac host: pictures and a view dump of every change,
        in ~/Desktop/omxcode-report-<app>/). Every app can still start one from the Debug menu. The default: no."""
        return False

    def appearance(mut self, dark: Bool):
        """The system is in dark (or light) mode: hosts say so when the window opens and whenever the person switches.
        An app with no theme of its own draws its canvases to match (Theme.native(dark)). The default ignores it."""
        pass

    def logo(self) -> String:
        """The app's mark as SVG ("": none): hosts install it as the icon "app-logo" (Icon("app-logo", 18))."""
        return ""

    def may_close(mut self) -> Bool:
        """The person asked to close the window (or to quit): False keeps it open, for something that would be lost
        (edits that can't be written anywhere); say why on the screen, and answer True when they ask again. Never asked
        when the system ends the app. The default is True."""
        return True

    def closing(mut self):
        """The app is about to close: the person closed its window (or chose Quit), the system is quitting it, a web page's
        session ended, or a test's `quit` step closed the window as a window manager does. Finish what must not be lost
        (a pending save) before returning: it runs on the UI thread, once, and the process may end right after. The
        default does nothing."""
        pass

    def draws_after_closing(self) -> Bool:
        """True: after closing() returned (everything saved), the host may draw the app once or twice more to keep its
        canvases' views for the next open (D-8016). The default says no."""
        return False

    def background(self) -> Bool:
        """True keeps the app running when its window is closed (goal 45): the window hides instead of closing, the app
        keeps its state, timers, jobs and folder watchers, an item in the system tray (mojoui.tray) opens the window
        again, and mojoui.notify can still tell the person things. closing() then runs only when the process really
        ends. The default: False (closing the window ends the app)."""
        return False

    @staticmethod
    def command_line(args: List[String]) -> Int:
        """The app run as a command, before any window or toolkit starts (goal 102): `args` are the process's words, its
        own name first. An exit code (0 or more) ends the process with it: `pnote --mcp` serves MCP over stdio,
        `pnote do <tool> …` performs one action (mojoui.mcp, mojoui.actioncli). -1 (the default): not a command, open
        the window."""
        return -1

    @staticmethod
    def one_instance() -> String:
        """A name for an app that runs as one instance (letters and digits; "keeper"): launching it again hands over
        to the running one, which opens its window, and the new process exits before it builds anything (no App, no
        index opened, no watcher). A background app usually wants this. "" (the default): every launch is its own.
        GTK: a GApplication id on the session bus; elsewhere not yet (each launch is its own)."""
        return ""

    def window_shown(mut self, shown: Bool):
        """Background mode only: the window was closed (False; the app keeps running) or opened again from the tray
        (True). What it changes shows at the next update(). The default ignores it."""
        pass

    def hosted(mut self, documents: String, public: Bool):
        """The web host, once a tab's session starts (goal 62): `documents` is this visitor's own folder for what the app
        would put in the person's documents (saves, exports, packs; "" to keep the app's own place), and `public` says
        the app runs on the public internet (show file names, never server paths; hand files over with take_download).
        The default ignores it."""
        pass

    def open_document(mut self, path: String):
        """Open a document or data file in this session (e.g. a server's shared `.omx` or a data-folder file), called by
        the web host after hosted() and before the first view(). The default ignores it."""
        pass

    def set_allowed_paths(mut self, paths_json: String):
        """Restrict which external file paths this session may open (a JSON array of canonical paths, trailing `/` for an
        allowed folder, or `""` for no per-session allowlist). Used by share links so a visitor session can reach only
        the files referenced by that share. The default ignores it."""
        pass

    def take_download(mut self) -> String:
        """A file (or folder) the app just made for the person to keep, handed over once ("" for none): the web host sends
        it to the browser as a download (a folder as one zip) and removes it from the server. Desktop hosts don't ask:
        the file is already in the person's documents. The default: none."""
        return ""

    def jobs_message(self) -> Int:
        """A message update() gets on the UI thread as soon as a background job started with mojoui.uijobs.start_ui_job
        ends (0: none; the app polls its jobs on its own, e.g. at display frames). Every host watches the jobs' wake
        pipe on its main loop, so the result reaches the screen at the next frame the display allows, not a frame
        later. The event says only "a job ended": update() polls its jobs as it would on a frame. The default: 0."""
        return 0

    def actions(self) -> Actions:
        """(goal 101) The app's actions (mojoui.actions), declared once: what Siri, Shortcuts and Spotlight, the Mac's Services
        menu, its Dock menu and a Spotlight result (and next an MCP server and a command line) may ask it to do. Their calls
        reach update() on App.jobs_message: take them with mojoui.actiondesk.take_calls and answer each. Hosts ask for it when
        a call comes (build it cheaply). The default: none."""
        return Actions()

    def input_lines(self) -> Int:
        """A message for the lines another program writes to this one's standard input (0: stdin isn't read). Desktop
        hosts (GTK) watch stdin on their main loop: each whole line reaches update() as Event(message, text=line),
        between the toolkit's own events, with no polling delay; the end of the input comes once as number = -1. For a
        driver (a benchmark harness, a test) that steps the app from outside. The default: 0."""
        return 0

    def requests(mut self) -> List[Request]:
        """The HTTP requests asked for since the runtime last looked (it looks after every update() and once at the
        start): keep a mojoui.http.Http outbox and return its take(). Each reply comes back to update() as an Event."""
        return List[Request]()

    def every(self) -> List[Every]:
        """The timers the app wants now: Every(ms, msg) sends a `msg` event every `ms` milliseconds (number = the tick's
        count), from the first poll after it appears until the app stops listing it. Asked after every update()."""
        return List[Every]()

    def wakes(self) -> List[Wake]:
        """(goal 101 review 4) Deadlines the app wants now: Wake(at_ns, msg) sends `msg` once when mojoui.clock.now_ns() reaches
        at_ns. Matched by msg: a moved deadline moves the wake (no poll until it's due), the same one listed again is ignored,
        one delivered isn't delivered again. Asked after every update(). The default: none."""
        return List[Wake]()

    def commands(mut self) -> List[Command]:
        """The widget commands asked for since the runtime last looked (after every update()): keep a
        mojoui.webcomponent.Widgets outbox and return its take(). Each answer comes back to update() as an Event."""
        return List[Command]()

    def asks(mut self) -> List[SystemAsk]:
        """(goal 82) The system dialogs and actions asked for since the runtime last looked (after every update()): keep a
        mojoui.systemask.SystemAsks outbox and return its take(). Hosts open the platform's own (file picker, save dialog,
        print dialog for a PDF, share sheet, full screen) and answer with an Event. The default: none."""
        return List[SystemAsk]()

    def opens(mut self) -> List[String]:
        """Pages to open in the system browser, asked for since the runtime last looked (after every update()): keep a
        mojoui.browser.Browser outbox and return its take(). http:// and https:// only; hosts open them (goal 57)."""
        return List[String]()

    def transition(mut self) -> Int:
        """A view transition asked for with the last update() (mojoui.transition.Morph: keep one and return its take()): the
        host takes a picture of the screen before the change shows, then blends it away over this many ms while the new
        screen settles (GTK, the web, AppKit, UIKit). 0 (the default): the change shows as it comes. Asked after every update()."""
        return 0

    @staticmethod
    def web_assets() -> List[String]:
        """The script and style bundles the app's web page loads ("editor.js", "editor.css"): built from the app's
        web/widgets/ by scripts/web_assets.py, served by their content hash; the build fails on one not listed here."""
        return List[String]()

    def theme(self) -> Theme:
        """How the app looks (mojoui.theme.Theme: CSS classes, a palette, a GTK and a web style sheet), built by a theme
        module outside the framework (this repo's themes/, or yours); hosts restyle whenever its key changes (a skin
        picked, a mode's tint). The default is no theme: each platform's own look. Called often: return a kept value."""
        return Theme.native()


def budget_from_env() -> Int:
    """$MOJOUI_BUDGET_MS as a number (0 when unset or not a number): hosts hand it to Runtime.watch()."""
    var v = getenv("MOJOUI_BUDGET_MS")
    if v == "":
        return 0
    try:
        return Int(atol(v))
    except:
        return 0


def ms(ns: Int) -> String:
    """Nanoseconds as milliseconds with two decimals (for TRACE lines)."""
    var hundredths = Int(ns) // 10_000
    var frac = hundredths % 100
    return String(hundredths // 100) + "." + ("0" if frac < 10 else "") + String(frac)



@fieldwise_init
struct PanPoint(Copyable, Movable, ImplicitlyCopyable):
    """A point a drag passed: where, how far from the one before, the pen's pressure (0: none)."""
    var x: Float64
    var y: Float64
    var dx: Float64
    var dy: Float64
    var pressure: Float64


struct Runtime[A: App](Movable):
    """Holds the app and the screen last shown. Hosts call dispatch() on every event."""

    var app: Self.A
    var shown: View
    var before: View  # the screen before `shown` (a host that updates its widgets a turn later still knows what they show)
    var trace: Bool  # MOJOUI_TRACE=1: hosts print each change's time and kind (TRACE: lines); the runtime keeps no clock (Android and iOS link no timing symbols here)
    var inflight: List[InFlight]  # HTTP requests out on their workers
    var undeliverable: List[Event]  # replies made without sending (an app with HTTP = False), handed over at the next poll
    var timers: List[Timer]
    var wake_list: List[Wake]  # (App.wakes) the deadlines armed now
    var woke: List[Wake]  # the last deadline delivered, per msg (not delivered twice)
    var commands_out: List[Command]  # widget commands for the host to take (take_commands)
    var opens_out: List[String]  # pages for the host to open in the browser (take_opens)
    var asks_out: List[SystemAsk]  # (goal 82) system dialogs for the host to open (take_asks)
    var awaiting: List[Command]  # sent, waiting for their answer (reply)
    var command_seq: Int
    var budget_ns: Int  # the slow-frame watchdog (watch()): 0 off; else any update, view or canvas draw over it prints SLOW:
    var armed_at: Int  # (now_ns) the watchdog stays quiet before this: start-up's first second builds caches and fonts
    var closed: Bool  # App.closing was told
    var marks: Int  # the hang monitor's marks (mojoui.hangmarks; 0: no monitor)
    var changes: Int  # the app's state changed this many times (every update but a timer's that changed no part of the screen, resize, appearance): a host that drew a
    var pan_msg: Int  # a drag's points not delivered yet (queue_pan), and whose message they are
    var pan_points: List[PanPoint]
    # frame ahead of time shows it only if this hasn't moved since (D-7560)
    var morph_ms: Int  # a view transition the app asked for (App.transition), until the host takes it (take_transition)
    var session_id: Int  # optional web session id for per-session wake routing (0: desktop / broadcast)
    var _role_index: Dict[String, Int]  # cached Look surface role → index map reused by resolve_layout
    var _role_surfaces: Int
    var _role_hash: UInt64

    def __init__(out self, var app: Self.A, session_id: Int = 0):
        self._role_index = Dict[String, Int]()
        self._role_surfaces = -1
        self._role_hash = 0
        self.shown = app.view()
        resolve_layout(self.shown, app.theme().look, self._role_index, self._role_surfaces, self._role_hash)
        self.before = View([])
        self.app = app^
        self.trace = False  # (hosts that can read the environment turn it on: GTK reads MOJOUI_TRACE; iOS has no getenv)
        self.inflight = List[InFlight]()
        self.undeliverable = List[Event]()
        self.timers = List[Timer]()
        self.wake_list = List[Wake]()
        self.woke = List[Wake]()
        self.commands_out = List[Command]()
        self.opens_out = List[String]()
        self.asks_out = List[SystemAsk]()
        self.awaiting = List[Command]()
        self.command_seq = 0
        self.budget_ns = 0
        self.armed_at = 0
        self.closed = False
        self.marks = 0
        self.changes = 0
        self.pan_msg = 0
        self.pan_points = List[PanPoint]()
        self.morph_ms = 0
        self.session_id = session_id
        self.take_effects()  # (what the starting state asks for)

    def watch(mut self, budget_ms: Int):
        """The slow-frame watchdog (docs/ui-threads.md, rule 1): from one second after this call, any update(), view()
        or canvas draw that takes longer than `budget_ms` prints `SLOW: <update|view|draw> <name> <ms> ms` (update: the
        event's message, `msg=N`; view: the message that caused it, or `refresh`; draw: the canvas's tag, `canvas=N`).
        Hosts call it with $MOJOUI_BUDGET_MS where they can read the environment; 0 turns it off."""
        self.budget_ns = max(budget_ms, 0) * 1_000_000
        self.armed_at = now_ns() + 1_000_000_000

    def _t0(self) -> Int:
        """The clock when the watchdog is on (0 when off: no clock read at all)."""
        return now_ns() if self.budget_ns > 0 else 0

    def _slow(self, what: String, name: String, t0: Int):
        """Prints a SLOW: line when the work that started at t0 (from _t0) took longer than the budget."""
        if self.budget_ns <= 0 or t0 < self.armed_at:
            return
        var took = now_ns() - t0
        if took > self.budget_ns:
            print("SLOW: " + what + " " + name + " " + ms(took) + " ms", flush=True)

    def _update(mut self, event: Event):
        """update(), timed by the watchdog, after a drag's points that came before it."""
        self._drain_pans()
        var t0 = self._t0()
        self.changes += 1
        begin(self.marks, MARK_UPDATE, event.message)
        self.app.update(event)
        end(self.marks)
        self._slow("update", "msg=" + String(event.message) + ("" if event.name == "" else "/" + event.name), t0)

    def take_effects(mut self):
        """The requests the last update asked for go out; the timers follow what the app lists now."""
        var reqs = self.app.requests()
        for i in range(len(reqs)):
            if reqs[i].cancels:  # (Http.cancel: the runtime ends it at its next poll)
                for k in range(len(self.inflight)):
                    if self.inflight[k].id == reqs[i].id and not self.inflight[k].cancelled:
                        self.inflight[k].cancel()
                continue
            comptime if Self.A.HTTP:
                self.inflight.append(start[Backend](reqs[i].copy(), self.session_id))
            else:
                self.undeliverable.append(Event(reqs[i].msg, "", 0, id=reqs[i].id, error="this app doesn't send HTTP (set comptime HTTP = True in it)"))
        var morph = self.app.transition()
        if morph > 0:
            self.morph_ms = max(self.morph_ms, morph)
        var wanted = self.app.every()
        var next = List[Timer]()
        for w in wanted:
            var kept = False
            for t in self.timers:
                if t.msg == w.msg and t.ms == w.ms:
                    next.append(t.copy())
                    kept = True
                    break
            if not kept:
                next.append(Timer(w.ms, w.msg))
        self.timers = next^
        # (deadlines: matched by msg alone; nothing to start, so nothing is polled until due. A delivered deadline is spent only
        # while the app goes on listing that msg at that same time: unlisted, or listed at another time, it is free again, so
        # the same time listed later fires (goal 101 review 5, D-8992))
        var listed = self.app.wakes()
        var spent = List[Wake]()
        for d in self.woke:
            for w in listed:
                if w.msg == d.msg and w.at_ns == d.at_ns:
                    spent.append(d.copy())
                    break
        self.woke = spent^
        var armed = List[Wake]()
        for w in listed:
            var done = False
            for d in self.woke:
                if d.msg == w.msg and d.at_ns == w.at_ns:
                    done = True
            if not done:
                armed.append(w.copy())
        self.wake_list = armed^
        self._collect_asks()
        for url in self.app.opens():
            if is_web_url(url):
                self.opens_out.append(url)
            else:
                print("mojoui: refused to open " + String(url.split(":")[0]) + ": (not an http or https URL)")
        var cmds = self.app.commands()
        for i in range(len(cmds)):
            var c = cmds[i].copy()
            self.command_seq += 1
            c.seq = self.command_seq
            var problem = String("")
            if not is_widget_tag(c.tag):
                problem = "the command's widget tag isn't a custom element's name"
            elif not is_event_name(c.name):
                problem = "the command's name isn't a word"
            else:
                try:
                    _ = Json.parse(c.args)
                except:
                    problem = "the command's args aren't JSON"
            if problem == "":
                self.commands_out.append(c^)
            elif c.reply != NO_MSG:
                self.undeliverable.append(Event(c.reply, "", 0, id=c.id, error=problem, name=c.name))

    def _collect_asks(mut self):
        """The app's system asks into the host's outbox, but a locate while MOJOUI_TEST_LOCATION is set: the Runtime answers
        that one itself at the next poll, on every host alike, with no permission dialog (goal 89, D-9204)."""
        for a in self.app.asks():
            if a.kind == ASK_LOCATE and a.msg != 0:
                var given = test_fix()
                if given != "":
                    var f = Fix.parse(given)
                    print("ASK: locate (MOJOUI_TEST_LOCATION) " + (f.text() if f.ok else f.error), flush=True)
                    self.undeliverable.append(Event(a.msg, f.text() if f.ok else f.error, 1 if f.ok else 0, error="" if f.ok else f.error))
                    continue
            self.asks_out.append(a.copy())

    def take_transition(mut self) -> Int:
        """The view transition the app asked for since the host last took it (ms; 0: none), once: the host snapshots the
        screen before it shows the change that came with it."""
        var ms = self.morph_ms
        self.morph_ms = 0
        return ms

    def take_opens(mut self) -> List[String]:
        """The pages the app asked to open since the host last took them (each once): the host opens them."""
        var out = self.opens_out^
        self.opens_out = List[String]()
        return out^

    def take_asks(mut self) -> List[SystemAsk]:
        """(goal 82) The system dialogs the app asked for since the host last took them (each once)."""
        var out = self.asks_out^
        self.asks_out = List[SystemAsk]()
        return out^

    def take_commands(mut self) -> List[Command]:
        """The widget commands asked for since the host last took them (each once, numbered by seq); the ones that
        want an answer wait for reply()."""
        var out = self.commands_out^
        self.commands_out = List[Command]()
        for c in out:
            if c.reply != NO_MSG:
                self.awaiting.append(c.copy())
        while len(self.awaiting) > 256:  # (a page that never answers: the oldest are forgotten)
            _ = self.awaiting.pop(0)
        return out^

    def set_widget(mut self, tag: String, id: Int, field: String, value: String) -> Bool:
        """An agent's set (goal 34b): asks widget (tag, id) on the screen to set its field `field` to `value` (JSON), as
        the built-in command "mojoui.set" {field, value}. The page's runtime runs only a field the widget declares, with
        a value of its declared JSON type, and the widget reports the change as its own event. False (nothing sent): no
        such widget on the screen, a field name that isn't a word, or a value that isn't JSON."""
        if not is_widget_tag(tag) or not is_event_name(field):
            return False
        try:
            _ = Json.parse(value)
        except:
            return False
        var shown = False
        for n in self.shown.nodes:
            if n.kind == WEBCOMP and n.hint == tag and n.value == id:
                shown = True
        if not shown:
            return False
        self.command_seq += 1
        var c = Command(tag, id, "mojoui.set", '{"field":' + json_string(field) + ',"value":' + value + "}")
        c.seq = self.command_seq
        self.commands_out.append(c^)
        return True

    def knows_reply(self, seq: Int) -> Bool:
        for c in self.awaiting:
            if c.seq == seq:
                return True
        return False

    def reply(mut self, seq: Int, text: String, error: String) -> Diff:
        """The answer to command `seq` (or why there's none): update() hears it once, as the command's reply message.
        An answer that isn't JSON arrives as an error; an unknown or answered seq changes nothing."""
        for k in range(len(self.awaiting)):
            if self.awaiting[k].seq == seq:
                var c = self.awaiting.pop(k)
                var why = error
                if why == "":
                    try:
                        _ = Json.parse(text)
                    except:
                        why = "the widget's reply isn't JSON"
                return self.dispatch(Event(c.reply, text if why == "" else String(""), 1 if why == "" else 0, id=c.id, error=why, name=c.name))
        return Diff(False, [])

    def accepts_widget_event(self, node: Int, name: String, payload: String) -> Bool:
        """Whether node `node` is a widget that listens, `name` a word and `payload` JSON."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != WEBCOMP or self.shown.nodes[node].msg == NO_MSG:
            return False
        if not is_event_name(name):
            return False
        try:
            _ = Json.parse(payload)
        except:
            return False
        return True

    def widget_event(mut self, node: Int, name: String, payload: String) -> Diff:
        """Widget node `node` emitted `name` with `payload` (JSON): its on_event message, with its id and the event's
        name. Anything accepts_widget_event refuses changes nothing."""
        if not self.accepts_widget_event(node, name, payload):
            return Diff(False, [])
        var msg = self.shown.nodes[node].msg
        var id = self.shown.nodes[node].value
        return self.dispatch(Event(msg, payload, 0, id=id, name=name))

    def closing(mut self):
        """The app is closing (App.closing): told once, whichever way it closes."""
        if self.closed:
            return
        self.closed = True
        self.app.closing()

    def busy(self) -> Bool:
        """Requests are out or timers run: the host should keep polling (wake_in)."""
        return len(self.inflight) > 0 or len(self.undeliverable) > 0 or len(self.timers) > 0 or len(self.wake_list) > 0

    def has_fx_ready(self) -> Bool:
        """True when an HTTP response, stream piece, cancellation, or undeliverable reply is ready for poll() now."""
        if len(self.undeliverable) > 0:
            return True
        for i in range(len(self.inflight)):
            if self.inflight[i].has_ready():
                return True
        return False

    def wake_in(self, now_us: Int) -> Int:
        """Microseconds until the host should poll() again; -1: nothing to wait for (until the next event)."""
        var best = -1
        if self.has_fx_ready():
            return 0
        if len(self.inflight) > 0:
            best = POLL_FALLBACK_US if fx_wake_active() else POLL_US
        for t in self.timers:
            if t.start_us < 0:
                return 0
            var w = max(t.due_us() - now_us, 0)
            best = w if best < 0 else min(best, w)
        var wk = self.wake_wait_us()
        if wk >= 0:
            best = wk if best < 0 else min(best, wk)
        return best

    def wake_wait_us(self, now: Int = -1) -> Int:
        """Microseconds until the next App.wakes deadline (-1: none), on mojoui.clock's own clock (`now`: a reading already
        taken), rounded up: a deadline 1–999 ns away is 1 µs, never an early poll (review 5)."""
        var best = -1
        if len(self.wake_list) == 0:
            return best
        var t = now if now >= 0 else now_ns()
        for w in self.wake_list:
            var us = (max(w.at_ns - t, 0) + 999) // 1000
            best = us if best < 0 else min(best, us)
        return best

    def wake_and_timer_in(self, now_us: Int) -> Tuple[Int, Int]:
        """(wake_in, timer_wake_in) from one reading of the clock, so a host can tell whether the next wake is a timer's
        (GTK's priority) without the two disagreeing by the microseconds between two readings (review 5)."""
        var t = now_ns()
        var wk = self.wake_wait_us(t)
        var best = -1
        var timer = -1
        if self.has_fx_ready():
            best = 0
        elif len(self.inflight) > 0:
            best = POLL_FALLBACK_US if fx_wake_active() else POLL_US
        for tm in self.timers:
            var w = 0 if tm.start_us < 0 else max(tm.due_us() - now_us, 0)
            timer = w if timer < 0 else min(timer, w)
        if wk >= 0:
            timer = wk if timer < 0 else min(timer, wk)
        if timer >= 0 and best != 0:
            best = timer if best < 0 else min(best, timer)
        return (best, timer)

    def timer_wake_in(self, now_us: Int) -> Int:
        """Like wake_in, for the timers alone (-1: none): hosts give a timer's poll a higher priority than the
        few-ms polls for replies, which must yield to drawing."""
        var best = -1
        for t in self.timers:
            var w = 0 if t.start_us < 0 else max(t.due_us() - now_us, 0)
            best = w if best < 0 else min(best, w)
        var wk = self.wake_wait_us()
        if wk >= 0:
            best = wk if best < 0 else min(best, wk)
        return best

    def poll(mut self, now_us: Int) -> Diff:
        """Hands finished requests and due timer ticks to update(), then returns what changed on screen. `now_us`: the
        host's monotonic clock in microseconds (the same clock every call)."""
        var changed = False
        for ref t in self.timers:
            if t.start_us < 0:
                t.start_us = now_us
        while len(self.undeliverable) > 0:
            var e = self.undeliverable.pop(0)
            self._update(e)
            self.take_effects()
            changed = True
        var i = 0
        while i < len(self.inflight):  # (update() may add requests; they join the end of the list)
            if self.inflight[i].cancelled:  # its end now, nothing of it after (the worker stops and frees on its own)
                var f = self.inflight.pop(i)
                var end = f.stream_end if f.stream_end >= 0 else f.msg
                self._update(Event(end, "", 0, id=f.id, error="cancelled"))
                self.take_effects()
                changed = True
                continue
            var done = self.inflight[i].ready()  # (read before the pieces: every piece pushed before it is there)
            if self.inflight[i].stream_end >= 0:
                var pieces = self.inflight[i].take_pieces()
                var seq = self.inflight[i].pieces - len(pieces)
                for ref p in pieces:
                    if self.inflight[i].cancelled:
                        break
                    seq += 1
                    self._update(Event(self.inflight[i].msg, p.data, seq, id=self.inflight[i].id, name=p.name))
                    self.take_effects()
                    changed = True
                if self.inflight[i].cancelled:
                    continue
            if not done:
                i += 1
                continue
            var f = self.inflight.pop(i)
            var r = f.response()
            self._update(Event(f.stream_end if f.stream_end >= 0 else f.msg, r.text(), r.status, id=f.id, error=r.error))
            self.take_effects()
            changed = True
        var due = List[Tuple[Int, Int]]()  # (msg, count): ticks to deliver, decided before any update changes the list
        for ref t in self.timers:
            if t.start_us >= 0 and now_us >= t.due_us():
                t.count = (now_us - t.start_us) // (t.ms * 1000)  # (a host that slept past several ticks: one event, the count jumps)
                due.append((t.msg, t.count))
        var now_w = now_ns()
        var due_w = List[Wake]()
        for w in self.wake_list:
            if now_w >= w.at_ns:
                due_w.append(w.copy())
        var before = self.changes
        var only_timers = not changed
        for d in due:
            self._update(Event(d[0], "", d[1]))
            self.take_effects()
            changed = True
        for w in due_w:  # (each deadline once: remembered so the app listing it again doesn't deliver it again)
            var still = False  # (review 5, D-8994: an update earlier in this poll may have moved or withdrawn it)
            for x in self.wake_list:
                if x.msg == w.msg and x.at_ns == w.at_ns:
                    still = True
            if not still:
                continue
            var kept = List[Wake]()
            for d in self.woke:
                if d.msg != w.msg:
                    kept.append(d.copy())
            kept.append(w.copy())
            self.woke = kept^
            var rest = List[Wake]()
            for x in self.wake_list:
                if x.msg != w.msg or x.at_ns != w.at_ns:
                    rest.append(x.copy())
            self.wake_list = rest^
            self._update(Event(w.msg, "", 1))
            self.take_effects()
            changed = True
        if not changed:
            return Diff(False, [])
        var diff_ = self.refresh()
        if only_timers and not diff_.rebuild and len(diff_.patches) == 0:
            self.changes = before  # (a tick that changed nothing on the screen: a frame drawn ahead is still the one to show, D-8051)
        return diff_^

    def view(self) -> View:
        """The app's screen with its spacing tokens in the theme's points (what every host shows)."""
        var v = self.app.view()
        resolve_layout(v, self.app.theme().look)
        return v^

    def dispatch(mut self, event: Event) -> Diff:
        self._update(event)
        self.take_effects()
        return self._refresh("msg=" + String(event.message))

    def dispatch(mut self, message: Int) -> Diff:
        """A plain message with no value (a button tap)."""
        return self.dispatch(Event(message, "", 0))

    def refresh(mut self) -> Diff:
        """The screen again after state changed outside update() (e.g. in draw(), a bench step): the system dialogs and pages
        it asked for meanwhile go out too (D-8915: a share asked from a bench step waited for the next update, and with no
        timer left in pnote, never came)."""
        self._collect_asks()
        for url in self.app.opens():
            if is_web_url(url):
                self.opens_out.append(url)
        return self._refresh("refresh")

    def _refresh(mut self, cause: String) -> Diff:
        """view() and its diff against the screen shown, timed by the watchdog (named by its cause)."""
        var t0 = self._t0()
        begin(self.marks, MARK_VIEW)
        var next = self.app.view()
        resolve_layout(next, self.app.theme().look, self._role_index, self._role_surfaces, self._role_hash)
        var d = diff(self.shown, next)
        end(self.marks)
        swap(self.shown, next)
        self.before = next^
        self._slow("view", cause, t0)
        return d^

    def resize(mut self, width: Int, height: Int) -> Diff:
        """The window's content area changed size: the app hears it, then the screen catches up."""
        self.changes += 1
        self.app.resize(width, height)
        return self.refresh()

    def appearance(mut self, dark: Bool) -> Diff:
        """The system's light or dark mode: the app hears it, then the screen catches up."""
        self.changes += 1
        self.app.appearance(dark)
        return self.refresh()

    def draw_scene(mut self, node: Int, mut scene: Scene) -> Tuple[Bool, Diff]:
        """Canvas node `node` as a display list, if the app records one; then what else changed on screen."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != CANVAS:
            return (False, Diff(False, []))
        var t0 = self._t0()
        begin(self.marks, MARK_DRAW, self.shown.nodes[node].style)
        var drew = self.app.draw_scene(self.shown.nodes[node].style, scene)
        end(self.marks)
        self._slow("draw", "canvas=" + String(self.shown.nodes[node].style), t0)
        if not drew:
            return (False, Diff(False, []))
        return (True, self.refresh())

    def draw(mut self, node: Int, mut surface: Surface) -> Diff:
        """Paints canvas node `node`, then returns what else changed on screen."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != CANVAS:
            return Diff(False, [])
        var t0 = self._t0()
        begin(self.marks, MARK_DRAW, self.shown.nodes[node].style)
        self.app.draw(self.shown.nodes[node].style, surface)
        end(self.marks)
        self._slow("draw", "canvas=" + String(self.shown.nodes[node].style), t0)
        return self.refresh()

    def gesture(mut self, node: Int, kind: Int, x: Float64, y: Float64, dx: Float64, dy: Float64, zoom: Float64, pressure: Float64 = 0) -> Diff:
        """A gesture on canvas node `node` (PAN, ZOOM or TAP; PRESS, PAN and RELEASE carry the pen's pressure, 0: none);
        on a Board node, a child moved (PAN: x = the child's index, dx/dy = how far) or resized (ZOOM: the same fields)."""
        if node < 0 or node >= len(self.shown.nodes):
            return Diff(False, [])
        ref n = self.shown.nodes[node]
        if n.kind == BOARD:
            if kind == PRESS or kind == RELEASE:  # a child held still (Board(on_hold=…)), and let go
                if n.hint == "":
                    return Diff(False, [])
                try:
                    return self.dispatch(Event(Int(n.hint), "hold" if kind == PRESS else "release", Int(x), x, y, dx, dy, zoom))
                except:
                    return Diff(False, [])
            if kind == BOARD_ZOOM or kind == BOARD_VIEW or kind == BOARD_PICK:  # (a free Board, mojoui.freeboard: Ctrl+wheel; the page
                if n.msg == 0:                                                    # scrolled; a card pressed: it takes the focus)
                    return Diff(False, [])
                var what = "zoom" if kind == BOARD_ZOOM else ("view" if kind == BOARD_VIEW else "focus")
                return self.dispatch(Event(n.msg, what, Int(x) if kind == BOARD_PICK else 0, x, y, dx, dy, zoom))
            if kind == BOARD_LIVE:  # (a free Board's drag, every motion frame: y = the handle, 8 = the title band: a move)
                var live = n.msg if Int(y) % 100 == 8 else n.msg2  # (y: the handle + NO_SNAP + FIRST_FRAME, mojoui.freeboard)
                if live == 0:
                    return Diff(False, [])
                return self.dispatch(Event(live, "live", Int(x), x, y, dx, dy, zoom))
            var msg = n.msg if kind == PAN else (n.msg2 if kind == ZOOM else 0)
            if msg == 0:
                return Diff(False, [])
            return self.dispatch(Event(msg, "", Int(x), x, y, dx, dy, zoom))
        if n.kind != CANVAS or n.msg == 0:
            return Diff(False, [])
        return self.dispatch(Event(n.msg, "", kind, x, y, dx, dy, zoom, pressure=pressure))

    def commit(mut self, node: Int, text: String) -> Diff:
        """The input method's committed text on canvas `node`: IME_COMMIT, or, where no words are being written (App.takes_text),
        the key its one character is."""
        if node >= 0 and node < len(self.shown.nodes) and text != "" and next_grapheme(text, 0) == text.byte_length() and not self.app.takes_text(self.shown.nodes[node].style):
            return self.key(node, text, 0)
        return self.text_event(node, IME_COMMIT, text)

    def queue_pan(mut self, node: Int, p: PanPoint):
        """A drag's point on canvas `node` (a mouse sends up to 1,000 a second): kept for take_pans. Whatever else happens first
        (a key, a timer, a menu, a rebuild) finds it delivered: every event's update() comes after the points before it."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != CANVAS or self.shown.nodes[node].msg == 0:
            return
        if self.pan_msg != self.shown.nodes[node].msg:
            self._drain_pans()
        self.pan_msg = self.shown.nodes[node].msg
        self.pan_points.append(p)

    def _drain_pans(mut self):
        """The points kept, each its own PAN to the app, in order (the screen is the caller's to work out)."""
        if len(self.pan_points) == 0:
            return
        var points = List[PanPoint]()
        swap(points, self.pan_points)
        for p in points:
            self._update(Event(self.pan_msg, "", PAN, p.x, p.y, p.dx, p.dy, 1, pressure=p.pressure))

    def take_pans(mut self) -> Diff:
        """Every point a drag passed since the last frame reaches the app; the screen once, after them."""
        if len(self.pan_points) == 0:
            return Diff(False, [])
        self._drain_pans()
        self.take_effects()
        return self._refresh("pans")

    def key(mut self, node: Int, name: String, modifiers: Int) -> Diff:
        """A key pressed while canvas node `node` had focus: its gesture message with number = KEY,
        text = the key's name (or the character typed), dx = modifiers (SHIFT, CTRL, ALT)."""
        if node < 0 or node >= len(self.shown.nodes):
            return Diff(False, [])
        ref n = self.shown.nodes[node]
        if n.kind != CANVAS or n.msg == 0:
            return Diff(False, [])
        return self.dispatch(Event(n.msg, name, KEY, 0, 0, Float64(modifiers), 0, 1))

    def text_event(mut self, node: Int, kind: Int, text: String, x: Float64 = 0, y: Float64 = 0, dx: Float64 = 0, dy: Float64 = 0,
                   zoom: Float64 = 0) -> Diff:
        """Text reaching canvas node `node` from outside the keys: an input method's commit or preedit, a paste
        (IME_COMMIT, IME_PREEDIT, PASTE: its gesture message with that number and event.text)."""
        if node < 0 or node >= len(self.shown.nodes):
            return Diff(False, [])
        ref n = self.shown.nodes[node]
        if n.kind != CANVAS or n.msg == 0:
            return Diff(False, [])
        return self.dispatch(Event(n.msg, text, kind, x, y, dx, dy, zoom))

    def cancel(mut self, node: Int, text: String) -> Diff:
        """Escape in field node `node`: its on_cancel message (event.text = the field's text)."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != FIELD or self.shown.nodes[node].size == 0:
            return Diff(False, [])
        return self.dispatch(Event(self.shown.nodes[node].size, text, 0))

    def frame(mut self, node: Int, microseconds: Int) -> Diff:
        """One display frame for canvas node `node` (only if it asked for frames)."""
        if node < 0 or node >= len(self.shown.nodes) or self.shown.nodes[node].kind != CANVAS or self.shown.nodes[node].msg2 == 0:
            return Diff(False, [])
        return self.dispatch(Event(self.shown.nodes[node].msg2, "", microseconds))
