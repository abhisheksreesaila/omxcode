# trips: GitAway's Pocket Companion v1.1, iPhone first (goals 88–92). A companion to gitaway.me, never a rival: booking, paying
# and editing live there; the phone is for being on the trip, in your pocket, offline, on time. It reads the family's trip from
# gitaway.me's GET /api/companion (mojoui.companionsync; GITAWAY_URL and GITAWAY_COOKIE, or a server.txt beside its files: the
# address, then the cookie), keeps the answer on the phone (snapshot.json) and works from it in airplane mode. With no server
# set, or before the first sync, it shows a bundled Lisbon trip, labelled Sample everywhere it shows. Four tabs:
#   Today  where you are, judged on the phone (the airport, the hotel, the next stop: never sent anywhere), what's next with
#          hold to stamp, the passes offline (copy a code, directions, its page on gitaway.me, Wallet), who to call,
#          on-time reminders (local notifications, no push service)
#   Plan   the day as a journey (mojoui.journey): tap a stop, nudge it, quick add; a booking opens its page on gitaway.me;
#          a stop added here can be taken out again (and put back)
#   Map    the stops you tap, all of them or the chosen one's area, honest distances, directions
#   Pack   the checklist with the weather's heads-up
# It only composes mojoui components wearing themes/gitaway_v2. `TRIPS: …` lines (mojoui.applog) tell the checks
# (docs/goals/92-check.py) and a phone's console what happened. Env: GITAWAY_URL, GITAWAY_COOKIE, TRIPS_WEATHER_URL, TRIPS_DATA,
# MOJOUI_NOW (pins the clock), TRIPS_REMINDER_TEST_S (a check's extra reminder that many seconds out).

from mojoui import App, Event, View, VStack, HStack, Text, Button, Canvas, Scroll, Icon, Spacer
from mojoui.view import START, CENTER, NO_MSG, TAP
from mojoui.canvas import Surface
from mojoui.text import Font
from mojoui.theme import Theme, ThemePair
from mojoui.http import Http, Request
from mojoui.shared import environment
from mojoui.devicefile import read_text, data_dir, read_checks, write_checks, write_text_atomic, ticked, count_ticked
from mojoui.applog import log
from mojoui.clock import now_ns, wall_seconds
from mojoui.tabbar import TabBar
from mojoui.systemask import SystemAsks, SystemAsk, directions, directions_to, wallet_link, NOTIFY_MAX
from mojoui.location import Fix, metres, distance_text, short_distance, grouped
from mojoui.mapview import MapView, PIN_PLAIN, PIN_VISITED, PIN_SELECTED
from mojoui.journey import Journey, JourneyItem, JourneyStrip, TripClock, NUDGE_OK, NUDGE_LOCKED, NUDGE_CLASH, STRIP_HEIGHT
from mojoui.sun import sun_times, clock_text, duration_text, eu_offset_min, civil_from_days, weekday_name
from mojoui.forecast import Forecast, forecast_url, sky, sky_icon, degrees
from mojoui.hold import HoldStamp, STAMP_BEGAN, STAMP_DONE, STAMP_REFUSED, STAMP_CANCELLED
from mojoui.companionsync import (Snapshot, companion_request, cookie_safe, save_snapshot, load_snapshot, merge, proximity, stable_id, NEAR_NONE,
                                  NEAR_AIRPORT, NEAR_HOTEL, NEAR_STOP, NEAR_FAR)
from mojoui.pocket import (PocketCard, FocusCard, KindTag, PillRow, StatusPill, PassCard, KeyValue, Callout, CheckRow, ProgressSummary,
                           SectionLabel, PocketButton, CtaButton, ActionRow, IconButton)
from themes.gitaway_v2 import (gitaway_v2, gitaway_kind_solids, gitaway_map, gitaway_journey, gitaway_weather, KIND_SEE, KIND_FOOD, KIND_FLIGHT,
                               KIND_STAY, KIND_TICKET, KIND_PLAN, KIND_NAMES)
from mojoui.utf8 import head

comptime TAB_BASE = 100  # + 0…3
comptime ITEM_BASE = 200  # + 0…7: a packing item tapped
comptime DAY_BASE = 300  # + the day - 1: Plan's day pills
comptime MAPDAY_BASE = 340  # + 0…n: Map's All / Day 1…
comptime SELECT_BASE = 400  # + an item's index: its row tapped
comptime ADD_BASE = 40  # + 0…2: quick add
comptime COPY_BASE = 700  # + a pass's index: its code copied
comptime DIRECTIONS_BASE = 720
comptime OPEN_BASE = 740  # + a pass's index: its page on gitaway.me
comptime WALLET_BASE = 760
comptime CALL_BASE = 780  # + a contact's index: called
comptime CARD_BASE = 800  # + 0…2: Today's card (Up next, Arrival, Hotel)
comptime GOT_WEATHER = 10
comptime RETRY = 11
comptime LOCATE = 12
comptime LOCATED = 13
comptime GOT_SNAP = 14
comptime SYNC = 15
comptime OPENED = 16
comptime COPIED = 17
comptime SCHEDULED = 18
comptime STAMP_G = 20
comptime FRAME = 21
comptime STRIP_G = 22
comptime MAP_G = 23
comptime EARLIER = 30
comptime LATER = 31
comptime TOGGLE = 32
comptime OPEN_BOOKING = 33
comptime DELETE = 34
comptime UNDO = 35
comptime ZOOM = 36
comptime REMIND = 37
comptime OPEN_PLAN = 38
comptime GO_STOP = 39
comptime HOTEL_COPY = 50
comptime HOTEL_GO = 51
comptime RIDE = 52
comptime C_MAP = 0
comptime C_STRIP = 1
comptime C_STAMP = 2
comptime SRC_SAMPLE = 0  # the bundled trip
comptime SRC_LIVE = 1  # gitaway.me answered this launch
comptime SRC_CACHE = 2  # the copy kept on the phone (gitaway.me not reached yet, or not answering)
comptime TAB_NAMES: List[String] = ["Today", "Plan", "Map", "Pack"]
comptime CARDS: List[String] = ["Up next", "Arrival", "Hotel"]
comptime ITEMS: List[String] = ["Passport", "Plug adapter (type F)", "Walking shoes", "Rain jacket", "Sunscreen", "Phone charger", "Camera",
                                "Water bottle"]
comptime GROUPS: List[String] = ["Documents", "Clothes", "Gear"]
comptime GROUP_END: List[Int] = [2, 5, 8]  # items 0–1, 2–4, 5–7
comptime KIND_LABELS: List[String] = ["See", "Food", "Flight", "Stay", "Ticket", "Plan"]
comptime ADDS: List[String] = ["Coffee break", "Viewpoint", "Dinner"]
comptime ADD_KINDS: List[Int] = [KIND_FOOD, KIND_SEE, KIND_FOOD]
comptime ADD_MINUTES: List[Int] = [30, 45, 90]
comptime LAT = 38.7139  # (the sample's Lisbon: its sunrise and forecast are computed for here)
comptime LON = -9.1335

# The bundled sample, in gitaway.me's own snapshot shape (one code path for both): GitAway's Lisbon trip, its days today and the
# next two. The flight, the hotel, the codes and the reminders' bookings are made up (the snapshot says sample; every screen shows
# the Sample pill); the places, the airport, 112 and the daylight are real. @D0@… are the days' dates, @R0@… the reminders' times.
comptime SAMPLE_JSON = """{"version": 1, "sample": true, "origin": "https://gitaway.me", "updated": "", "journey": {"title": "Lisbon trip", "dates": "", "place": "Lisbon", "pc": "", "days": [{"label": "", "date": "@D0@", "sun": null, "wx": null}, {"label": "", "date": "@D1@", "sun": null, "wx": null}, {"label": "", "date": "@D2@", "sun": null, "wx": null}],
"events": [{"id": "s1", "day": 0, "start": 460, "end": 490, "title": "TP 1325 lands at LIS", "kind": "flight", "locked": true, "href": "/", "by": "", "tag": "From Paris Orly · Terminal 1"},
{"id": "s2", "day": 0, "start": 570, "end": 660, "title": "Castelo de São Jorge", "kind": "culture", "locked": false, "href": "", "by": "", "tag": "Walls and peacocks above Alfama"},
{"id": "s3", "day": 0, "start": 750, "end": 810, "title": "Miradouro de Santa Luzia", "kind": "outdoors", "locked": false, "href": "", "by": "", "tag": "Tiles, rooftops, lunch nearby"},
{"id": "s4", "day": 0, "start": 900, "end": 930, "title": "Check in · AlmaLusa", "kind": "stay", "locked": true, "href": "/", "by": "", "tag": "Praça do Município 21 · 2 nights"},
{"id": "s5", "day": 0, "start": 960, "end": 1020, "title": "Sé de Lisboa", "kind": "culture", "locked": false, "href": "", "by": "", "tag": "The old cathedral, tram 28 rattles past"},
{"id": "s6", "day": 1, "start": 600, "end": 690, "title": "Jerónimos Monastery", "kind": "tix", "locked": false, "href": "", "by": "", "tag": "Book ahead: the cloister fills by noon"},
{"id": "s7", "day": 1, "start": 720, "end": 765, "title": "Pastéis de Belém", "kind": "food", "locked": false, "href": "", "by": "", "tag": "Custard tarts, still warm"},
{"id": "s8", "day": 1, "start": 870, "end": 930, "title": "Torre de Belém", "kind": "culture", "locked": false, "href": "", "by": "", "tag": "A walk along the river"},
{"id": "s9", "day": 2, "start": 600, "end": 660, "title": "Praça do Comércio", "kind": "culture", "locked": false, "href": "", "by": "", "tag": "The big square on the water"},
{"id": "s10", "day": 2, "start": 780, "end": 840, "title": "Time Out Market", "kind": "food", "locked": false, "href": "", "by": "", "tag": "Lunch: try the bifana"},
{"id": "s11", "day": 2, "start": 990, "end": 1035, "title": "Miradouro de São Pedro de Alcântara", "kind": "outdoors", "locked": false, "href": "", "by": "", "tag": "The castle at sunset"},
{"id": "s12", "day": 2, "start": 1240, "end": 1270, "title": "TP 1338 leaves LIS", "kind": "flight", "locked": true, "href": "/", "by": "", "tag": "To Paris Orly"}], "stay": {"name": "AlmaLusa Baixa/Chiado"}, "range": [360, 1320], "points": [], "now": null, "edit": false, "notes": []},
"today": {"utc_offset_min": 0, "airport": {"code": "LIS", "name": "Lisbon airport", "lat": 38.7742, "lon": -9.1342}, "hotel": {"name": "AlmaLusa Baixa/Chiado", "address": "Praça do Município 21, Lisboa", "lat": 38.7079, "lon": -9.1395, "phone": "", "code": "HB-48213", "directions": ""}, "ride": null, "heads_up": []},
"passes": [{"kind": "flight", "status": "Sample", "title": "TP 1325 · Paris → Lisbon", "lines": ["@L0@ · lands 07:40 · Terminal 1", "Seat 14C · 1 bag"], "code_label": "Booking", "code": "K7Q2XM", "sample": true, "href": "https://gitaway.me", "address": "LIS", "lat": 38.7742, "lon": -9.1342, "tel": "", "apple_wallet_url": "", "google_wallet_url": "", "wallet_soon": false, "block": "b-out"},{"kind": "stay", "status": "Sample", "title": "AlmaLusa Baixa/Chiado", "lines": ["Check-in @W0@ 15:00 · 2 nights", "Praça do Município 21"], "code_label": "Confirmation", "code": "HB-48213", "sample": true, "href": "https://gitaway.me", "address": "Praça do Município 21, Lisboa", "lat": 38.7079, "lon": -9.1395, "tel": "", "apple_wallet_url": "", "google_wallet_url": "", "wallet_soon": true, "block": "b-in"}],
"sos": [{"label": "Emergency", "name": "", "number": "112", "tel": "tel:112", "note": "Police, fire and ambulance, anywhere in Europe"}, {"label": "Tonight's hotel", "name": "AlmaLusa Baixa/Chiado", "number": "", "tel": "", "note": "The sample has no phone number"}],
"reminders": [{"id": "sample-stay-in", "title": "Check in at AlmaLusa Baixa/Chiado", "body": "From 15:00 · Praça do Município 21", "at_epoch_s": @R0@, "kind": "stay"},
 {"id": "sample-checkin-tp1338", "title": "Check-in opens for TP 1338", "body": "LIS → ORY, leaves @W2@ 20:40. Online check-in usually opens 24 hours before.", "at_epoch_s": @R1@, "kind": "flight"},
 {"id": "sample-stay-out", "title": "Check out of AlmaLusa Baixa/Chiado", "body": "By 11:00", "at_epoch_s": @R2@, "kind": "stay"},
 {"id": "sample-airport-tp1338", "title": "Be at LIS by 17:40", "body": "TP 1338 leaves at 20:40. Our estimate: 3 h at the airport before an international flight.", "at_epoch_s": @R3@, "kind": "flight"}],
"places": {"s2": {"lat": 38.7139, "lon": -9.1335}, "s3": {"lat": 38.7118, "lon": -9.1302}, "s4": {"lat": 38.7079, "lon": -9.1395}, "s5": {"lat": 38.7098, "lon": -9.1335}, "s6": {"lat": 38.6979, "lon": -9.2068}, "s7": {"lat": 38.6975, "lon": -9.2032}, "s8": {"lat": 38.6916, "lon": -9.2160}, "s9": {"lat": 38.7075, "lon": -9.1364}, "s10": {"lat": 38.7069, "lon": -9.1458}, "s11": {"lat": 38.7155, "lon": -9.1443}}, "links": {"plan": "https://gitaway.me", "sos": "https://gitaway.me"}}"""


def source_name(source: Int) -> String:
    return "live" if source == SRC_LIVE else ("cache" if source == SRC_CACHE else "sample")


def near_name(near: Int) -> String:
    return "airport" if near == NEAR_AIRPORT else ("hotel" if near == NEAR_HOTEL else ("stop" if near == NEAR_STOP else ("far" if near == NEAR_FAR else "none")))


def kind_title(kind: String) -> String:
    return "Flight" if kind == "flight" else ("Stay" if kind == "stay" else ("Car" if kind == "car" else ("Ticket" if kind == "ticket" else "Booking")))


def iso(day: Int) -> String:
    var c = civil_from_days(day)
    return String(c[0]) + "-" + ("0" if c[1] < 10 else "") + String(c[1]) + "-" + ("0" if c[2] < 10 else "") + String(c[2])


def sample_snapshot(start_day: Int, offset_min: Int) -> Snapshot:
    """The bundled sample, its days `start_day` and the next two (the reminders at those days' times in Lisbon)."""
    var t = materialize[SAMPLE_JSON]()
    for d in range(3):
        t = t.replace("@D" + String(d) + "@", iso(start_day + d)).replace("@W" + String(d) + "@", weekday_name(start_day + d))
    t = t.replace("@L0@", TripClock(start_day, 0).label(1))
    var at: List[Int] = [15 * 60, 1 * 1440 + 20 * 60 + 40, 2 * 1440 + 10 * 60 + 30, 2 * 1440 + 17 * 60 + 10]  # (minutes from day 0: the times in the bodies)
    for k in range(4):
        t = t.replace("@R" + String(k) + "@", String((start_day * 1440 + at[k] - offset_min) * 60))
    return Snapshot.parse(t)


def tagus() -> Tuple[List[Float64], List[Float64]]:
    """The Tagus's north shore from Santa Apolónia to beyond Belém, closed over the river (a schematic: ~100 m)."""
    var lats: List[Float64] = [38.7135, 38.7100, 38.7066, 38.7050, 38.7040, 38.7008, 38.6975, 38.6950, 38.6928, 38.6909, 38.6890, 38.6500, 38.6500]
    var lons: List[Float64] = [-9.1080, -9.1230, -9.1364, -9.1420, -9.1480, -9.1650, -9.1850, -9.2000, -9.2100, -9.2165, -9.2400, -9.2400, -9.1080]
    return (lats^, lons^)


def road_of(s: Snapshot) -> String:
    """What a snapshot's road is (its events as the web gave them): a resync with the same road keeps the phone's own plan."""
    var out = String("")
    for ref e in s.events:
        out += e.key + "|" + String(e.day) + "|" + String(e.start) + "|" + String(e.end) + "|" + e.title + "|" + ("1" if e.locked else "0") + "\n"
    return out^


struct Main(App):
    comptime HTTP = True
    var http: Http
    var sys: SystemAsks
    var fix: Fix
    var locating: Bool
    var tab: Int
    var snap: Snapshot  # the trip: the bundled sample, or gitaway.me's (live or the copy kept)
    var source: Int
    var sync_note: String
    var server: String
    var cookie: String
    var plan: Journey
    var packed: List[Bool]
    var wx: Forecast  # the sample's live forecast (Open-Meteo; a synced trip shows gitaway.me's own weather)
    var weather_note: String
    var font: Font
    var themes: ThemePair
    var dark: Bool
    var folder: String
    var day: Int  # Plan's day, 1…n: always the chosen stop's (select)
    var map_day: Int  # 0 all, 1…n
    var map_zoom: Bool  # the chosen stop's area, not all of the stops
    var card: Int  # Today's card: 0 Up next, 1 Arrival, 2 Hotel
    var selected: Int  # an item's id (-1: none)
    var add_at: Int  # a minute tapped on the road (-1: none)
    var stamp: HoldStamp
    var stamped: Int
    var holding_id: Int
    var vers: List[Int]
    var sizes: List[Float64]
    var logged: List[Int]
    var note: String
    var clock: TripClock
    var copied: String  # the code last copied (its button says Copied)
    var undo: List[JourneyItem]  # the stop last taken out (Undo puts it back)
    var reminders_asked: Int
    var reminders_ok: Int
    var reminder_note: String
    var kept: Bool  # (the snapshot shown is the one in snapshot.json)

    def __init__(out self):
        self.http = Http()
        self.sys = SystemAsks()
        self.fix = Fix.failed("")
        self.locating = False
        self.tab = 0
        self.snap = Snapshot()
        self.source = SRC_SAMPLE
        self.sync_note = ""
        self.packed = List[Bool](length=len(materialize[ITEMS]()), fill=False)
        self.wx = Forecast()
        self.weather_note = "Loading the forecast…"
        self.font = Font()
        self.themes = ThemePair(gitaway_v2(False), gitaway_v2(True))
        self.dark = False
        self.folder = environment("TRIPS_DATA", "")
        if self.folder == "":
            self.folder = data_dir("trips")
        var conf = read_text(self.folder + "/server.txt").split("\n")  # (a phone without environment variables: the address, then the cookie)
        self.server = environment("GITAWAY_URL", String(String(conf[0]).strip()) if len(conf) > 0 else String(""))
        self.cookie = environment("GITAWAY_COOKIE", String(String(conf[1]).strip()) if len(conf) > 1 else String(""))
        self.day = 1
        self.map_day = 0
        self.map_zoom = False
        self.card = 0
        self.selected = -1
        self.add_at = -1
        self.stamp = HoldStamp(500)
        self.stamped = -1
        self.holding_id = -1
        self.vers = [0, 0, 0]
        self.sizes = [358.0, 300.0, 358.0, Float64(STRIP_HEIGHT), 358.0, 56.0]
        self.logged = [-1, -1, -1]
        self.note = ""
        self.copied = ""
        self.undo = List[JourneyItem]()
        self.reminders_asked = 0
        self.reminders_ok = 0
        self.reminder_note = ""
        self.kept = False
        self.clock = TripClock(0, eu_offset_min(Int(wall_seconds()), 0))
        self.plan = Journey()
        self.packed = read_checks(self.folder + "/packing.txt", materialize[ITEMS]())
        var saved = Journey.from_text(read_text(self.folder + "/plan.txt"))
        var cached = Snapshot.parse(load_snapshot(self.folder)) if self.server != "" else Snapshot.failed("no server")
        if cached.ok:  # (gitaway.me's trip, kept on the phone: shown at once, then a fresh one asked for)
            self.kept = True
            self.use(cached^, SRC_CACHE, "Offline cache · synced " + self.snap_age(load_snapshot(self.folder)))
            if self.snap.owns(saved):  # (the plan kept on the phone is this trip's, not the sample's or another trip's)
                self.plan = saved^
            else:
                self.plan = self.snap.journey(materialize[KIND_NAMES]())
        else:
            var today = self.clock.local_seconds() // 86400
            var start = saved.start_day if saved.index_of(stable_id("s2")) >= 0 and saved.start_day >= 0 and saved.start_day + 3 > today else today
            self.use(sample_snapshot(start, self.clock.offset_min), SRC_SAMPLE, "Sample trip" if self.server == "" else "Sample trip · syncing with gitaway.me")
            if len(saved.items) > 0 and saved.start_day != start:
                log("TRIPS: the saved trip ended; the sample starts again today")
            if saved.start_day == start and saved.index_of(stable_id("s2")) >= 0:
                self.plan = saved^
            else:
                self.plan = self.snap.journey(materialize[KIND_NAMES]())
        self.plan.start_day = self.snap.start_day()
        self.plan.trip = self.snap.trip_id  # ("" for the sample)
        var next = self.up_next()
        self.selected = self.plan.items[next].id if next >= 0 else -1  # (Plan and Map open on what's next, and Plan on its day)
        self.sync_day()
        log("TRIPS: ready days=" + String(self.days()) + " stops=" + String(self.plan.count()) + " bookings=" + String(self.plan.count(locked=True)) + self.plan_text()
            + " packed=" + ticked(self.packed) + " today=" + String(self.today()) + " next=" + self.key_of(self.selected) + " day=" + String(self.day)
            + " source=" + source_name(self.source) + " sample=" + ("1" if self.snap.sample else "0"))
        if self.source == SRC_CACHE:
            self.schedule_reminders()
        if self.server != "":
            self.http.send(companion_request(GOT_SNAP, self.server, self.cookie))
            log("TRIPS: syncing " + self.server + "/api/companion" + ((" with a cookie" if cookie_safe(self.server) else " (cookie held back: not https)") if self.cookie != "" else ""))
        if self.source == SRC_SAMPLE:
            self.fetch()

    def use(mut self, var snap: Snapshot, source: Int, note: String):
        self.snap = snap^
        self.source = source
        self.sync_note = note
        self.clock = TripClock(self.snap.start_day(), self.snap.offset_min if source != SRC_SAMPLE else eu_offset_min(Int(wall_seconds()), 0))

    def snap_age(self, text: String) -> String:
        var s = Snapshot.parse(text)
        return head(s.updated, 16).replace("T", " ") + " UTC" if s.updated.byte_length() >= 16 else String("earlier")

    def title(self) -> String:
        return self.snap.place + " trip" if self.snap.place != "" else String("Trip")

    def window_size(self) -> Tuple[Int, Int]:
        return (390, 844)

    def theme(self) -> Theme:
        return self.themes.of(self.dark)

    def appearance(mut self, dark: Bool):
        self.dark = dark
        for k in range(3):
            self.vers[k] += 1

    def requests(mut self) -> List[Request]:
        return self.http.take()

    def asks(mut self) -> List[SystemAsk]:
        return self.sys.take()

    # ---- the clock and the plan

    def days(self) -> Int:
        return len(self.snap.days)

    def now_min(self) -> Int:
        return self.clock.now_min()

    def today(self) -> Int:
        return self.clock.today(self.days())

    def key_of(self, id: Int) -> String:
        """The web's id of an item ("s3", "a1"), "phone-<id>" for one added here, "-" for none: what the log names."""
        var k = self.snap.event(id)
        return self.snap.events[k].key if k >= 0 else ("phone-" + String(id) if id >= 0 else String("-"))

    def plan_text(self) -> String:
        return (" visited=" + String(self.plan.count(visited=True)) + " moved=" + String(self.plan.moved_from(self.snap.journey(materialize[KIND_NAMES]())))
                + " added=" + String(self.plan.count(added=True)))

    def save(mut self) -> Bool:
        var packed = write_checks(self.folder + "/packing.txt", materialize[ITEMS](), self.packed)  # (makes the folder too)
        var planned = write_text_atomic(self.folder + "/plan.txt", self.plan.to_text())
        return packed and planned

    def sync_day(mut self):
        """Plan's day is the chosen stop's (goal 92: it opened on day 1 while the chosen stop was day 2's)."""
        var k = self.plan.index_of(self.selected)
        if k >= 0:
            self.day = self.plan.items[k].day
        self.day = min(max(self.day, 1), max(self.days(), 1))

    def up_next(self) -> Int:
        return self.plan.next_open(self.today(), self.now_min())

    # ---- gitaway.me: the snapshot, kept on the phone

    def got_snapshot(mut self, event: Event):
        if event.error != "" or event.number != 200:
            var why = event.error if event.error != "" else ("sign in on gitaway.me first" if event.number == 401 else "HTTP " + String(event.number))
            if event.number == 401 and self.cookie != "" and not cookie_safe(self.server):
                why = "the sign-in cookie goes only over https"
            if self.source == SRC_LIVE:  # (synced earlier this launch: what shows now is the copy kept on the phone, not the sample)
                self.source = SRC_CACHE
            var shown = String("Sample trip · ")
            if self.source == SRC_CACHE:
                shown = ("Offline cache · synced " + self.snap_age(load_snapshot(self.folder)) + " · ") if self.kept else String("Synced earlier, not kept on this phone · ")
            self.sync_note = shown + "couldn't reach gitaway.me (" + why + ")"
            log("TRIPS: sync failed " + String(event.number) + " " + why + " source=" + source_name(self.source) + " sample=" + ("1" if self.snap.sample else "0"))
            return
        var fresh = Snapshot.parse(event.text)
        if not fresh.ok:
            self.sync_note = "gitaway.me's answer didn't read (" + fresh.error + ")"
            log("TRIPS: sync failed 200 unreadable " + fresh.error)
            return
        var same = self.source != SRC_SAMPLE and road_of(self.snap) == road_of(fresh)
        var was_sample = self.source == SRC_SAMPLE or self.snap.trip_id != fresh.trip_id  # (another trip on the web: nothing carries over)
        var saved_ok = save_snapshot(self.folder, event.text)
        self.kept = saved_ok
        var road = fresh.journey(materialize[KIND_NAMES]())
        self.use(fresh^, SRC_LIVE, "Synced · offline ready" if saved_ok else "Synced (not kept: the phone refused the file)")
        if was_sample:
            self.plan = road^
        else:
            self.plan = merge(self.plan, road, same)
        self.plan.start_day = self.snap.start_day()
        self.plan.trip = self.snap.trip_id
        if self.plan.index_of(self.selected) < 0:
            var next = self.up_next()
            self.selected = self.plan.items[next].id if next >= 0 else -1
        self.sync_day()
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1
        log("TRIPS: synced 200 days=" + String(self.days()) + " events=" + String(len(self.snap.events)) + " passes=" + String(len(self.snap.passes))
            + " sos=" + String(len(self.snap.sos)) + " reminders=" + String(len(self.snap.reminders)) + " sample=" + ("1" if self.snap.sample else "0")
            + (" kept" if saved_ok else " not kept") + (" same road" if same else " new road") + (" saved" if self.save() else " save failed"))
        self.schedule_reminders()

    def schedule_reminders(mut self, asked: Bool = False):
        """Local notifications at the bookings' own times (the snapshot's reminders still to come, the soonest NOTIFY_MAX): a
        phone keeps them when the app is closed; desktop hosts and the web say why they don't. Sample data never schedules on
        its own (a notification carries no Sample pill): only when the person turns them on (`asked`), each titled "Sample · …"."""
        var now = Int(wall_seconds())
        self.sys.cancel_notify("")  # (a resync replaces them: a booking gone takes its reminder with it)
        self.reminders_asked = 0
        self.reminders_ok = 0
        if self.snap.sample and not asked:
            self.reminder_note = "Sample trip: reminders only when you turn them on" if self.source == SRC_SAMPLE else "No reminders for sample bookings"
            log("TRIPS: reminders asked=0 of " + String(len(self.snap.reminders)) + " (sample: not automatic)")
            return
        var soon = List[Int]()  # (the reminders still to come, soonest first)
        for i in range(len(self.snap.reminders)):
            if self.snap.reminders[i].at_s > now:
                var k = len(soon)
                while k > 0 and self.snap.reminders[soon[k - 1]].at_s > self.snap.reminders[i].at_s:
                    k -= 1
                soon.insert(k, i)
        for j in range(min(len(soon), NOTIFY_MAX)):
            ref r = self.snap.reminders[soon[j]]
            self.sys.schedule_notify(r.id, ("Sample · " if self.snap.sample else "") + r.title, r.body, r.at_s - now, SCHEDULED)
            self.reminders_asked += 1
        var test_s = 0  # (a check's reminder: TRIPS_REMINDER_TEST_S, or reminder-test.txt beside the app's files on a phone without environment)
        try:
            var said = environment("TRIPS_REMINDER_TEST_S", String(read_text(self.folder + "/reminder-test.txt").strip()))
            test_s = Int(said) if said != "" else 0
        except:
            test_s = 0
        if test_s > 0:
            self.sys.schedule_notify("check-reminder", "On time: a check's reminder", "Scheduled " + String(test_s) + " s ago by the Pocket Companion", test_s, SCHEDULED)
            self.reminders_asked += 1
        self.reminder_note = "No reminders still to come" if self.reminders_asked == 0 else "Scheduling " + String(self.reminders_asked) + " reminders…"
        log("TRIPS: reminders asked=" + String(self.reminders_asked) + " of " + String(len(self.snap.reminders)))

    # ---- the sample's forecast (Open-Meteo over HTTPS; a synced trip's weather is gitaway.me's)

    def fetch(mut self):
        var url = environment("TRIPS_WEATHER_URL", "")
        self.http.send(Request.get(GOT_WEATHER, url if url != "" else forecast_url(38.72, -9.14, self.clock.start_day, 3)).timeout(15_000))

    def got_weather(mut self, event: Event):
        if event.error != "" or event.number != 200:
            self.weather_note = "No forecast right now (" + (event.error if event.error != "" else "HTTP " + String(event.number)) + ")"
            log("TRIPS: weather failed " + String(event.number) + " " + event.error)
            return
        try:
            self.wx = Forecast.parse(event.text)
        except e:
            self.weather_note = "The forecast came back unreadable"
            log("TRIPS: weather failed 200 unreadable " + String(e))
            return
        self.weather_note = "Open-Meteo · live"
        if self.wx.has_offset and self.source == SRC_SAMPLE:
            self.clock.offset_min = self.wx.offset_min
        self.vers[C_STRIP] += 1
        var line = "TRIPS: weather 200 days=" + String(len(self.wx.days))
        for d in self.wx.days:
            line += " " + String(Int(d.high + 0.5)) + "/" + String(Int(d.low + 0.5))
        log(line + " hourly=" + String(len(self.wx.temps)))

    # ---- where you are: judged on the phone, against the airport, the hotel and the next stop

    def where_of(self, id: Int) -> Tuple[Float64, Float64, Bool]:
        """An item's place; one added here is beside the item before it that day."""
        var p = self.snap.place_of(id)
        if p[2]:
            return p
        var k = self.plan.index_of(id)
        var j = k
        while j > 0:
            j -= 1
            var q = self.snap.place_of(self.plan.items[j].id)
            if q[2] and self.plan.items[j].day == self.plan.items[k].day:
                return (q[0] + 0.0004, q[1] + 0.0004, True)
        return (0.0, 0.0, False)

    def walk(self, id: Int) -> String:
        var p = self.where_of(id)
        return distance_text(metres(self.fix.lat, self.fix.lon, p[0], p[1])) if p[2] and self.fix.ok else String("")

    def nearness(self) -> Int:
        var k = self.up_next()
        return proximity(self.fix, self.snap, self.plan, self.plan.items[k].id if k >= 0 else -1).near

    def located(mut self, event: Event):
        self.locating = False
        self.fix = Fix.from_event(event.text, event.number)
        self.vers[C_MAP] += 1
        if not self.fix.ok:
            self.sys.haptic("warning")
            log("TRIPS: locate failed " + self.fix.error)
            return
        self.sys.haptic("success")
        var k = self.up_next()
        var n = proximity(self.fix, self.snap, self.plan, self.plan.items[k].id if k >= 0 else -1)
        self.card = 1 if n.near == NEAR_AIRPORT else (2 if n.near == NEAR_HOTEL else 0)
        log("TRIPS: located " + self.fix.text() + " near=" + near_name(n.near) + " m=" + String(Int(n.distance_m + 0.5)) + " card=" + materialize[CARDS]()[self.card])

    def where_text(self) -> String:
        if self.locating:
            return "Finding you…"
        if not self.fix.ok:
            return "Locate me: on this phone only" if self.fix.error == "" else "Couldn't find you"
        var k = self.up_next()
        var n = proximity(self.fix, self.snap, self.plan, self.plan.items[k].id if k >= 0 else -1)
        if n.near == NEAR_FAR:
            return grouped(Int(n.distance_m / 1000 + 0.5)) + " km from " + self.snap.place
        if n.near == NEAR_AIRPORT:
            return "At " + self.snap.airport.detail + " · " + short_distance(n.distance_m)
        if n.near == NEAR_HOTEL:
            return "At your hotel · " + short_distance(n.distance_m)
        return "Near the next stop · " + short_distance(n.distance_m) if k >= 0 else "In " + self.snap.place

    # ---- stamping, planning

    def do_stamp(mut self, ms: Int):
        var k = self.plan.index_of(self.holding_id)
        if k < 0 or self.plan.items[k].visited:
            return
        var id = self.plan.items[k].id
        self.plan.stamp(k)
        self.stamped = id
        self.note = ""
        self.sys.haptic("success")
        log("TRIPS: stamped " + self.key_of(id) + " visited ms=" + String(ms) + (" saved" if self.save() else " save failed") + " (" + self.plan.items[k].title + ")")

    def nudge(mut self, delta: Int):
        var k = self.plan.index_of(self.selected)
        if k < 0:
            return
        var was = self.plan.items[k].start
        var code = self.plan.nudge(k, delta)
        if code == NUDGE_OK:
            self.sys.haptic("light")
            self.note = ""
            log("TRIPS: nudged " + self.key_of(self.selected) + " " + clock_text(was) + "→" + clock_text(self.plan.items[self.plan.index_of(self.selected)].start)
                + (" saved" if self.save() else " save failed"))
        else:
            self.sys.haptic("warning")
            self.note = "Booked times are locked" if code == NUDGE_LOCKED else ("That would sit on a booking" if code == NUDGE_CLASH else "That would leave the day")
            log("TRIPS: " + ("locked" if code == NUDGE_LOCKED else ("clash" if code == NUDGE_CLASH else "edge")) + " refused " + self.key_of(self.selected))
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def quick_add(mut self, j: Int):
        var day = self.day if self.tab == 1 else max(min(self.today(), self.days()), 1)
        var after = self.add_at if self.add_at >= 0 else (self.now_min() if day == self.today() else 9 * 60)
        if j == 2:
            after = max(after, 19 * 60)
        var id = self.plan.quick_add(day, materialize[ADDS]()[j], "Added on your phone", materialize[ADD_KINDS]()[j], materialize[ADD_MINUTES]()[j], after)
        self.add_at = -1
        if id < 0:
            self.sys.haptic("warning")
            self.note = "No room left on " + self.clock.weekday(day)
            log("TRIPS: add refused day=" + String(day))
            return
        self.selected = id
        self.sync_day()
        self.sys.haptic("light")
        self.note = ""
        var it = self.plan.items[self.plan.index_of(id)]
        log("TRIPS: added " + self.key_of(id) + " day=" + String(day) + " at " + clock_text(it.start) + (" saved" if self.save() else " save failed") + " (" + it.title + ")")
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def remove(mut self):
        """Takes out a stop added on this phone (one from gitaway.me is edited there); Undo puts it back."""
        var k = self.plan.index_of(self.selected)
        if k < 0 or not self.plan.items[k].added:
            return
        self.undo = List[JourneyItem]()
        self.undo.append(self.plan.items[k])
        _ = self.plan.items.pop(k)
        self.sys.haptic("medium")
        log("TRIPS: deleted " + self.key_of(self.selected) + (" saved" if self.save() else " save failed") + " (" + self.undo[0].title + ")")
        var next = self.up_next()
        self.selected = self.plan.items[next].id if next >= 0 else -1
        self.sync_day()
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def put_back(mut self):
        if len(self.undo) == 0:
            return
        self.plan.items.append(self.undo[0])
        self.plan.sort()
        self.selected = self.undo[0].id
        self.undo = List[JourneyItem]()
        self.sync_day()
        self.sys.haptic("light")
        log("TRIPS: undone " + self.key_of(self.selected) + (" saved" if self.save() else " save failed"))
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def select(mut self, id: Int, why: String):
        self.selected = id
        self.note = ""
        self.undo = List[JourneyItem]()
        self.sys.haptic("light")
        self.sync_day()
        log("TRIPS: selected " + self.key_of(id) + " " + why + " day=" + String(self.day))
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def open(mut self, url: String, what: String):
        if url == "":
            return
        self.sys.haptic("light")
        self.sys.open_url(url, OPENED)
        log("TRIPS: open " + what + " " + url)

    def booking_link(self) -> String:
        var e = self.snap.event(self.selected)
        return self.snap.link(self.snap.events[e].href) if e >= 0 and self.snap.events[e].href != "" else self.snap.link(self.snap.link_plan)

    def copy(mut self, code: String, what: String):
        self.copied = code
        self.sys.copy(COPIED, code)
        self.sys.haptic("light")
        log("TRIPS: copied " + what + " " + code)

    def update(mut self, event: Event):
        var m = event.message
        if m >= TAB_BASE and m < TAB_BASE + 4:
            self.tab = m - TAB_BASE
            self.note = ""
            self.sync_day()
            log("TRIPS: tab " + materialize[TAB_NAMES]()[self.tab])
        elif m >= ITEM_BASE and m < ITEM_BASE + len(self.packed):
            var k = m - ITEM_BASE
            self.packed[k] = not self.packed[k]
            self.sys.haptic("light")
            log("TRIPS: packed " + ticked(self.packed) + (" saved" if self.save() else " save failed") + " (" + materialize[ITEMS]()[k] + ")")
        elif m >= DAY_BASE and m < DAY_BASE + 30:
            self.day = m - DAY_BASE + 1
            self.add_at = -1
            var first = self.plan.day_items(self.day)
            if len(first) > 0 and self.plan.index_of(self.selected) >= 0 and self.plan.items[self.plan.index_of(self.selected)].day != self.day:
                self.selected = self.plan.items[first[0]].id  # (the chosen stop follows the day: they never disagree)
            self.sys.haptic("light")
            self.vers[C_STRIP] += 1
            log("TRIPS: day " + String(self.day) + " selected " + self.key_of(self.selected))
        elif m >= MAPDAY_BASE and m < MAPDAY_BASE + 30:
            self.map_day = m - MAPDAY_BASE
            self.sys.haptic("light")
            self.vers[C_MAP] += 1
            log("TRIPS: map day " + String(self.map_day))
        elif m >= SELECT_BASE and m < SELECT_BASE + 300:
            if m - SELECT_BASE < len(self.plan.items):
                self.select(self.plan.items[m - SELECT_BASE].id, "(list)")
        elif m >= ADD_BASE and m < ADD_BASE + 3:
            self.quick_add(m - ADD_BASE)
        elif m >= COPY_BASE and m < COPY_BASE + 20 and m - COPY_BASE < len(self.snap.passes):
            var code = self.snap.passes[m - COPY_BASE].code  # (copies: copy() changes self)
            var kind = self.snap.passes[m - COPY_BASE].kind
            self.copy(code, kind)
        elif m >= DIRECTIONS_BASE and m < DIRECTIONS_BASE + 20 and m - DIRECTIONS_BASE < len(self.snap.passes):
            var go = directions(self.snap.passes[m - DIRECTIONS_BASE].lat, self.snap.passes[m - DIRECTIONS_BASE].lon, self.snap.passes[m - DIRECTIONS_BASE].title) if self.snap.passes[m - DIRECTIONS_BASE].placed else directions_to(self.snap.passes[m - DIRECTIONS_BASE].address)
            self.open(go, "directions")
        elif m >= OPEN_BASE and m < OPEN_BASE + 20 and m - OPEN_BASE < len(self.snap.passes):
            self.open(self.snap.link(self.snap.passes[m - OPEN_BASE].href), "booking")
        elif m >= WALLET_BASE and m < WALLET_BASE + 20 and m - WALLET_BASE < len(self.snap.passes):
            self.open(wallet_link(self.snap.passes[m - WALLET_BASE].apple_wallet, self.snap.passes[m - WALLET_BASE].google_wallet), "wallet")
        elif m >= CALL_BASE and m < CALL_BASE + 20 and m - CALL_BASE < len(self.snap.sos):
            self.sys.haptic("medium")
            self.sys.open_url(self.snap.sos[m - CALL_BASE].tel, OPENED)
            log("TRIPS: call " + self.snap.sos[m - CALL_BASE].label + " " + self.snap.sos[m - CALL_BASE].tel)
        elif m >= CARD_BASE and m < CARD_BASE + 3:
            self.card = m - CARD_BASE
            self.sys.haptic("light")
            log("TRIPS: card " + materialize[CARDS]()[self.card])
        elif m == STAMP_G:
            var r = self.stamp.gesture(event.number, now_ns())
            self.vers[C_STAMP] += 1
            if r == STAMP_BEGAN:
                var k = self.up_next()
                self.holding_id = self.plan.items[k].id if k >= 0 else -1
                self.sys.haptic("light")
                log("TRIPS: stamp held")
            elif r == STAMP_DONE:
                self.do_stamp(self.stamp.hold.held_ms)
            elif r == STAMP_REFUSED:
                self.note = "Hold for half a second to stamp it"
                log("TRIPS: stamp refused ms=" + String(self.stamp.hold.held_ms))
            elif r == STAMP_CANCELLED:
                log("TRIPS: stamp cancelled")
        elif m == FRAME:
            self.vers[C_STAMP] += 1
            if self.stamp.frame(now_ns()) == STAMP_DONE:
                self.do_stamp(self.stamp.hold.held_ms)
        elif m == STRIP_G and event.number == TAP:
            var hit = self.strip(self.day).hit_test(event.x, event.y, self.sizes[2], self.sizes[3])
            if hit[0] >= 0:
                self.select(self.plan.items[self.plan.day_items(self.day)[hit[0]]].id, "(journey)")
            elif hit[1] >= 0:
                self.add_at = hit[1]
                self.sys.haptic("light")
                log("TRIPS: slot " + clock_text(hit[1]))
        elif m == MAP_G and event.number == TAP:
            var k = self.map_model().hit_test(event.x, event.y, self.sizes[0], self.sizes[1])
            if k >= 0:
                self.select(self.map_ids()[k], "(map)")
        elif m == EARLIER or m == LATER:
            self.nudge(-15 if m == EARLIER else 15)
        elif m == TOGGLE:
            var k = self.plan.index_of(self.selected)
            if k >= 0:
                self.plan.stamp(k, not self.plan.items[k].visited)
                self.sys.haptic("success" if self.plan.items[k].visited else "light")
                log("TRIPS: " + ("stamped " if self.plan.items[k].visited else "unstamped ") + self.key_of(self.selected) + " visited ms=0" + (" saved" if self.save() else " save failed"))
                self.vers[C_MAP] += 1
                self.vers[C_STRIP] += 1
        elif m == OPEN_BOOKING:
            self.open(self.booking_link(), "booking")
        elif m == DELETE:
            self.remove()
        elif m == UNDO:
            self.put_back()
        elif m == ZOOM:
            self.map_zoom = not self.map_zoom
            self.sys.haptic("light")
            self.vers[C_MAP] += 1
            log("TRIPS: map " + ("zoom to area" if self.map_zoom else "fit all"))
        elif m == GO_STOP:
            var p = self.where_of(self.selected)
            var k = self.plan.index_of(self.selected)
            if p[2] and k >= 0:
                self.open(directions(p[0], p[1], self.plan.items[k].title), "directions")
        elif m == HOTEL_COPY:
            var code = self.snap.hotel.code
            self.copy(code, "hotel")
        elif m == HOTEL_GO:
            self.open(directions(self.snap.hotel.lat, self.snap.hotel.lon, self.snap.hotel.name) if self.snap.hotel.placed else directions_to(self.snap.hotel.detail), "directions")
        elif m == RIDE:
            var ride = self.snap.ride_url
            self.open(ride, "ride")
        elif m == OPEN_PLAN:
            self.open(self.snap.link(self.snap.link_plan), "plan")
        elif m == REMIND:
            self.schedule_reminders(True)
        elif m == SYNC:
            self.sync_note = "Syncing with gitaway.me…"
            self.http.send(companion_request(GOT_SNAP, self.server, self.cookie))
            log("TRIPS: syncing " + self.server + "/api/companion")
        elif m == GOT_SNAP:
            self.got_snapshot(event)
        elif m == SCHEDULED:
            self.reminders_ok += 1 if event.text == "scheduled" else 0
            self.reminder_note = ("On-time reminders scheduled (" + String(self.reminders_ok) + ")") if self.reminders_ok > 0 else event.text
            log("TRIPS: reminder " + event.text)
        elif m == COPIED or m == OPENED:
            log("TRIPS: " + ("copy " if m == COPIED else "open ") + event.text)
        elif m == LOCATE:
            self.locating = True
            self.sys.haptic("medium")
            self.sys.locate(LOCATED, "To tell you when you're at the airport, the hotel or your next stop")
            log("TRIPS: locating")
        elif m == LOCATED:
            self.located(event)
        elif m == GOT_WEATHER:
            self.got_weather(event)
        elif m == RETRY:
            self.weather_note = "Loading the forecast…"
            self.fetch()

    # ---- the canvases: the map, the day's journey, the stamp

    def map_ids(self) -> List[Int]:
        var out = List[Int]()
        for ref it in self.plan.items:
            if (self.map_day == 0 or it.day == self.map_day) and self.where_of(it.id)[2] and it.kind != KIND_FLIGHT:
                out.append(it.id)
        return out^

    def number_of(self, id: Int) -> Int:
        var n = 0
        for ref it in self.plan.items:
            if it.kind != KIND_FLIGHT:
                n += 1
            if it.id == id:
                return n
        return 0

    def map_model(self) -> MapView:
        var ids = self.map_ids()
        var lats = List[Float64]()
        var lons = List[Float64]()
        for id in ids:
            lats.append(self.where_of(id)[0])
            lons.append(self.where_of(id)[1])
        var map = MapView(lats.copy(), lons.copy())
        map.planned()
        map.inks(gitaway_map(self.dark), self.theme().palette.ink, gitaway_weather(self.dark).rain)
        if self.snap.place == "Lisbon":
            var river = tagus()
            map.water(river[0], river[1])
        var tones = gitaway_kind_solids(self.dark)
        for i in range(len(ids)):
            ref it = self.plan.items[self.plan.index_of(ids[i])]
            map.pin(lats[i], lons[i], String(self.number_of(ids[i])), it.title, tones[it.kind],
                    PIN_SELECTED if it.id == self.selected else (PIN_VISITED if it.visited else PIN_PLAIN))
        if self.fix.ok and self.nearness() != NEAR_FAR:
            map.at(self.fix.lat, self.fix.lon, fit=True)
        var at = self.where_of(self.selected)
        if self.map_zoom and at[2]:
            map.zoom_to(at[0], at[1], 700)
        return map^

    def strip(self, day: Int) -> JourneyStrip:
        var items = List[JourneyItem]()
        for k in self.plan.day_items(day):
            items.append(self.plan.items[k])
        var c = self.clock.date(day)
        var sun = self.snap.sun(day)  # (the web's own; else computed here for a place the trip names: the sample's Lisbon, the hotel)
        if self.source == SRC_SAMPLE:
            sun = sun_times(LAT, LON, c[0], c[1], c[2], self.clock.offset_min)
        elif not self.snap.has_sun(day) and self.snap.hotel.placed:
            sun = sun_times(self.snap.hotel.lat, self.snap.hotel.lon, c[0], c[1], c[2], self.clock.offset_min)
        var s = JourneyStrip(items^, gitaway_kind_solids(self.dark), sun)
        if self.source == SRC_SAMPLE:
            var hours = self.wx.hours(day)
            s.weather(hours[0].copy(), hours[1].copy())
        s.select(self.selected)
        if day == self.today():
            s.now(self.now_min())
        return s^

    def draw(mut self, canvas: Int, mut surface: Surface):
        self.sizes[2 * canvas] = surface.points_width()
        self.sizes[2 * canvas + 1] = surface.points_height()
        var pal = self.theme().palette.copy()
        var w = surface.points_width()
        var h = surface.points_height()
        var where = String("")
        if canvas == C_MAP:
            var map = self.map_model()
            map.draw(surface, self.font, pal)
            var ps = map.pins(w, h)
            var ids = self.map_ids()
            for i in range(len(ps)):
                where += " " + self.key_of(ids[i]) + ":" + String(Int(ps[i][0] / w * 1000)) + "," + String(Int(ps[i][1] / h * 1000))
        elif canvas == C_STRIP:
            var s = self.strip(self.day)
            s.draw(surface, self.font, pal, gitaway_journey(self.dark))
            var ps = s.pins(w)
            for i in range(len(ps)):
                where += " " + self.key_of(s.items[i].id) + ":" + String(Int(ps[i][0] / w * 1000)) + "," + String(Int(ps[i][1] / h * 1000))
        else:
            self.stamp.draw(surface, self.font, pal, "Hold to stamp visited", "Visited", self.up_next() < 0, now_ns())
            return
        if self.logged[canvas] != self.vers[canvas]:
            self.logged[canvas] = self.vers[canvas]
            log("TRIPS: " + ("map" if canvas == C_MAP else "journey") + " pins" + where + " size " + String(Int(w)) + "x" + String(Int(h)))

    # ---- the screens

    def header(self, title: String, lede: String) -> View:
        return VStack(Text(title).align(START).fill().tag("pocket-title"), Text(lede).align(START).fill().tag("pocket-lede"), spacing=2).align(START).fill()

    def kind_tag(self, kind: Int) -> View:
        return KindTag(materialize[KIND_LABELS]()[kind], materialize[KIND_NAMES]()[kind])

    def status_row(self) -> View:
        """The Sample pill whenever the trip is sample data, and where the trip came from."""
        var items = List[View]()
        if self.snap.sample:
            items.append(KindTag("Sample", "plan"))
        items.append(StatusPill("check" if self.source == SRC_LIVE else ("cloud-off" if self.source == SRC_CACHE else "info"), self.sync_note))
        items.append(Spacer())
        if self.server != "":
            items.append(IconButton("Sync with gitaway.me", SYNC, "refresh-cw"))
        return HStack(items^, spacing=8).align(CENTER).fill()

    def up_next_card(self) -> View:
        var k = self.up_next()
        var card = List[View]()
        if k < 0:
            card.append(Text("All stamped. Enjoy " + self.snap.place + ".").align(START).fill().tag("pocket-headline"))
            return FocusCard(card^)
        ref it = self.plan.items[k]
        var when = ("Today" if it.day == self.today() else self.clock.weekday(it.day)) + " " + clock_text(it.start)
        card.append(HStack(KindTag("Up next", "next"), self.kind_tag(it.kind), Spacer(), Text(when).tag("pocket-time"), spacing=6).align(CENTER).fill())
        card.append(Text(it.title).align(START).fill().tag("pocket-headline"))
        card.append(Text(it.note).align(START).fill().tag("pocket-sub"))
        if self.fix.ok and self.nearness() != NEAR_FAR and self.where_of(it.id)[2]:
            card.append(KeyValue("From you", self.walk(it.id)))
        card.append(KeyValue("When", clock_text(it.start) + " – " + clock_text(it.end()) + (" · in " + duration_text(it.start - self.now_min()) if it.day == self.today() and it.start > self.now_min() else "")))
        var r = self.wx.rain_from(it.day, it.start - 60, it.end())
        if r[0] >= 0 and self.source == SRC_SAMPLE:  # (Heads up is orange: the signal colour, D-9512)
            card.append(Callout("umbrella", "Heads up: rain likely from " + clock_text(r[0] * 60) + " (" + String(r[1]) + "%): take the jacket", "warn"))
        card.append(Canvas(C_STAMP, self.vers[C_STAMP], on_gesture=STAMP_G, on_frame=FRAME if self.stamp.holding() else NO_MSG, taps=True)
                    .fill().height(56).label("Hold to stamp " + it.title + " visited").tag("hold-stamp"))
        if self.note != "" and self.tab == 0:
            card.append(Text(self.note).align(START).fill().tag("pocket-sub"))
        return FocusCard(card^)

    def arrival_card(self) -> View:
        """Landed: the way to the hotel (its address, directions, a ride), nothing claimed that the trip doesn't hold."""
        var card = List[View]()
        card.append(HStack(KindTag("Arrival", "next"), Spacer(), Text(self.snap.airport.detail if self.snap.airport.placed else "").tag("pocket-time"), spacing=6).align(CENTER).fill())
        card.append(Text("Welcome to " + self.snap.place).align(START).fill().tag("pocket-headline"))
        if self.snap.hotel.name != "":
            card.append(KeyValue("Hotel", self.snap.hotel.name))
            card.append(KeyValue("Address", self.snap.hotel.detail))
            if self.snap.ride_credit != "":
                card.append(KeyValue("Ride", self.snap.ride_credit))
            var acts = List[View]()
            acts.append(CtaButton("Directions", HOTEL_GO, "navigation"))
            if self.snap.ride_url != "":
                acts.append(PocketButton("Get a ride", RIDE, "car"))
            card.append(ActionRow(acts^))
        else:
            card.append(Text("No hotel on this trip yet: add it on gitaway.me").align(START).fill().tag("pocket-sub"))
        return FocusCard(card^)

    def hotel_card(self) -> View:
        var card = List[View]()
        card.append(HStack(KindTag("Hotel", "stay"), Spacer(), spacing=6).align(CENTER).fill())
        card.append(Text(self.snap.hotel.name if self.snap.hotel.name != "" else "No hotel on this trip yet").align(START).fill().tag("pocket-headline"))
        if self.snap.hotel.name != "":
            card.append(KeyValue("Address", self.snap.hotel.detail))
            if self.snap.hotel.code != "":
                card.append(KeyValue("Code", self.snap.hotel.code))
                card.append(Text("At the desk: give your name and this code. Check-in is at the hotel's own time.").align(START).fill().tag("pocket-sub"))
            var acts = List[View]()
            if self.snap.hotel.code != "":
                acts.append(CtaButton("Copied" if self.copied == self.snap.hotel.code else "Copy code", HOTEL_COPY, "check" if self.copied == self.snap.hotel.code else "copy"))
            acts.append(PocketButton("Directions", HOTEL_GO, "navigation"))
            card.append(ActionRow(acts^))
        return FocusCard(card^)

    def pass_view(self, i: Int) -> View:
        ref p = self.snap.passes[i]
        var lines = p.lines.copy()
        var status = "Sample" if p.sample or self.snap.sample else p.status
        var items = List[View]()
        items.append(PassCard("plane" if p.kind == "flight" else ("home" if p.kind == "stay" else ("car" if p.kind == "car" else "ticket")),
                              kind_title(p.kind), status, p.title, lines^, p.code_label, p.code if p.code != "" else "No code on the booking"))
        var acts = List[View]()
        if p.code != "":
            acts.append(PocketButton("Copied" if self.copied == p.code else "Copy code", COPY_BASE + i, "check" if self.copied == p.code else "copy"))
        if p.placed or p.address != "":
            acts.append(PocketButton("Directions", DIRECTIONS_BASE + i, "navigation"))
        items.append(ActionRow(acts^))
        var more = List[View]()
        more.append(PocketButton("Open on gitaway.me", OPEN_BASE + i, "external-link"))
        if wallet_link(p.apple_wallet, p.google_wallet) != "":
            more.append(PocketButton("Add to Wallet", WALLET_BASE + i, "wallet"))
        elif p.wallet_soon:
            more.append(StatusPill("wallet", "Wallet · Soon"))
        items.append(HStack(more^, spacing=8).align(CENTER).fill())
        return VStack(items^, spacing=8).align(START).fill()

    def sos_view(self) -> View:
        var rows = List[View]()
        for i in range(len(self.snap.sos)):
            ref c = self.snap.sos[i]
            var who = VStack(Text(c.label + (" · " + c.name if c.name != "" else "")).align(START).fill().tag("pocket-row-title"),
                             Text(c.note).align(START).fill().tag("pocket-sub"), spacing=2).align(START).grow()
            if c.tel != "":
                rows.append(HStack(who^, PocketButton(c.number, CALL_BASE + i, "phone"), spacing=8).align(CENTER).fill())
            else:
                rows.append(HStack(who^, spacing=8).align(CENTER).fill())
        return PocketCard(rows^, spacing=12)

    def today_view(self) -> View:
        var items = List[View]()
        var day = max(min(self.today(), self.days()), 1)
        items.append(self.header(self.snap.place, self.clock.label(1) + " – " + self.clock.label(self.days()) + " · Day " + String(day) + " of " + String(self.days())))
        items.append(self.status_row())
        items.append(HStack(StatusPill("map-pin", self.where_text()), Spacer(), IconButton("Locate me", LOCATE, "map-pin"), spacing=8).align(CENTER).fill())
        if self.stamped >= 0 and self.plan.index_of(self.stamped) >= 0:
            items.append(Callout("check", "Stamped: " + self.plan.items[self.plan.index_of(self.stamped)].title, "good"))
        for ref h in self.snap.heads_up:
            items.append(Callout("umbrella" if h.kind == "rain" else "snowflake", "Heads up: " + h.text, "warn"))
        items.append(PillRow(materialize[CARDS](), self.card, CARD_BASE))
        items.append(self.up_next_card() if self.card == 0 else (self.arrival_card() if self.card == 1 else self.hotel_card()))
        items.append(SectionLabel("Passes · offline"))
        for i in range(len(self.snap.passes)):
            items.append(self.pass_view(i))
        items.append(SectionLabel("Who to call"))
        items.append(self.sos_view())
        items.append(SectionLabel("On time"))
        var rem = List[View]()
        rem.append(Text(self.reminder_note if self.reminder_note != "" else String(len(self.snap.reminders)) + " reminders from the bookings").align(START).fill().tag("pocket-sub"))
        if self.source == SRC_SAMPLE and self.reminders_asked == 0:
            rem.append(PocketButton("Turn on reminders (sample)", REMIND, "bell"))
        rem.append(HStack(StatusPill("bell", "Live flight alerts · Soon"), spacing=0))
        items.append(PocketCard(rem^, spacing=10))
        items.append(SectionLabel("Weather"))
        var wx = List[View]()
        if self.source == SRC_SAMPLE:
            for i in range(len(self.wx.days)):
                var d = self.wx.days[i]
                var ic = sky_icon(d.code)
                wx.append(HStack(Text(self.clock.weekday(i + 1)).width(44).tag("pocket-time"), HStack(Icon(ic[0], 20), spacing=0).tag("pocket-wx-" + ic[1]),
                                 Text(sky(d.code) + (" · " + String(d.rain) + "% rain" if d.rain >= 30 else "")).align(START).grow().tag("pocket-sub"),
                                 Text(degrees(d.high) + " / " + degrees(d.low)).tag("pocket-time"), spacing=10).align(CENTER).fill())
            wx.append(Text(self.weather_note).align(START).fill().tag("pocket-time-quiet"))
        else:
            for ref d in self.snap.days:
                if d.word != "":
                    wx.append(HStack(Text(d.label).width(56).tag("pocket-time"), Text(d.word + " · " + d.label_wx).align(START).grow().tag("pocket-sub"),
                                     Text((String(d.hi) + "° / " + String(d.lo) + "°") if d.hi != -999 else "").tag("pocket-time"), spacing=10).align(CENTER).fill())
            if len(wx) == 0:
                wx.append(Text("No forecast from gitaway.me for these days yet").align(START).fill().tag("pocket-sub"))
            for n in self.snap.notes:
                wx.append(Text(n).align(START).fill().tag("pocket-time-quiet"))
        items.append(PocketCard(wx^, spacing=10))
        items.append(PocketButton("Open the trip on gitaway.me", OPEN_PLAN, "external-link"))
        return VStack(items^, spacing=14)

    def chosen_card(self, from_map: Bool) -> View:
        var k = self.plan.index_of(self.selected)
        if k < 0:
            return PocketCard([Text("Tap a numbered stop on the map" if from_map else "Tap a stop on the road to plan it").align(START).fill().tag("pocket-sub")])
        ref it = self.plan.items[k]
        var card = List[View]()
        var top = List[View]()
        top.append(self.kind_tag(it.kind))
        top.append(Text(("Day " + String(it.day) + " · " if from_map else String("")) + clock_text(it.start) + " – " + clock_text(it.end())).tag("pocket-time"))
        top.append(Spacer())
        if it.locked:
            top.append(Text("Booked").tag("pocket-lock"))
        elif it.visited:
            top.append(Text("Visited").tag("pocket-lock"))
        card.append(HStack(top^, spacing=8).align(CENTER).fill())
        card.append(Text((String(self.number_of(it.id)) + ". " if from_map and it.kind != KIND_FLIGHT else String("")) + it.title).align(START).fill().tag("pocket-headline"))
        var p = self.where_of(it.id)
        card.append(Text(self.walk(it.id) + " from you" if self.fix.ok and p[2] else it.note).align(START).fill().tag("pocket-sub"))
        if it.locked:  # (a booking is changed where it was booked: its page on gitaway.me, never fake nudges here)
            card.append(Callout("lock", "Booked: its time comes from the booking", "info"))
            card.append(CtaButton("Open booking on gitaway.me", OPEN_BOOKING, "external-link"))
        else:
            card.append(HStack(PocketButton("−15m", EARLIER).width(72), PocketButton("+15m", LATER).width(72),
                               CtaButton("Visited ✓" if it.visited else "Stamp visited", TOGGLE).grow(), spacing=8).align(CENTER).fill())
        var acts = List[View]()
        if from_map and p[2]:
            acts.append(PocketButton("Directions", GO_STOP, "navigation"))
        if it.added:
            acts.append(PocketButton("Take it out", DELETE, "trash-2"))
        if len(acts) > 0:
            card.append(ActionRow(acts^))
        if len(self.undo) > 0:
            card.append(HStack(Text(self.undo[0].title + " taken out").align(START).grow().tag("pocket-sub"), PocketButton("Undo", UNDO, "undo-2"), spacing=8).align(CENTER).fill())
        if self.note != "":
            card.append(Text(self.note).align(START).fill().tag("pocket-sub"))
        return FocusCard(card^)

    def plan_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Plan", self.snap.place + " · " + String(self.days()) + " days · tap, nudge, add"))
        if self.snap.sample:
            items.append(HStack(KindTag("Sample", "plan"), Spacer(), spacing=0).align(CENTER).fill())
        var pills = List[String]()
        for d in range(1, self.days() + 1):
            pills.append("Day " + String(d) + " · " + self.clock.weekday(d))
        items.append(PillRow(pills, self.day - 1, DAY_BASE))
        var head = self.clock.label(self.day)
        if self.source == SRC_SAMPLE and self.day <= len(self.wx.days):
            head += " · " + sky(self.wx.days[self.day - 1].code) + " " + degrees(self.wx.days[self.day - 1].high)
        elif self.source != SRC_SAMPLE and self.snap.days[self.day - 1].word != "":
            head += " · " + self.snap.days[self.day - 1].word
        items.append(PocketCard([Text(head).align(START).fill().tag("pocket-time"),
                                 Canvas(C_STRIP, self.vers[C_STRIP], on_gesture=STRIP_G, taps=True).fill().height(Int(STRIP_HEIGHT))
                                 .label("The day's stops on a road, with daylight and weather.").tag("journey")], spacing=10))
        items.append(self.chosen_card(False))
        var rows = List[View]()
        for k in self.plan.day_items(self.day):
            ref it = self.plan.items[k]
            var mark = Icon("lock", 16) if it.locked else (Icon("check", 16) if it.visited else Spacer().width(16))
            rows.append(HStack(Text(clock_text(it.start)).width(48).tag("pocket-time"), self.kind_tag(it.kind),
                               Button(it.title, on_tap=SELECT_BASE + k).align(START).grow().tag("pocket-link"), mark, spacing=8)
                        .align(CENTER).fill().tag("pocket-row-on" if it.id == self.selected else "pocket-row"))
        items.append(PocketCard(rows^, spacing=2))
        items.append(SectionLabel("Quick add" + (" at " + clock_text(self.add_at) if self.add_at >= 0 else " in the next gap")))
        items.append(ActionRow([PocketButton("+ Coffee", ADD_BASE), PocketButton("+ Viewpoint", ADD_BASE + 1), PocketButton("+ Dinner", ADD_BASE + 2)]))
        return VStack(items^, spacing=14)

    def map_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Map", "The stops, offline · tap one"))
        var days = List[String]()
        days.append("All")
        for d in range(1, self.days() + 1):
            days.append("Day " + String(d))
        items.append(HStack(PillRow(days, self.map_day, MAPDAY_BASE), Spacer(), IconButton("Locate me", LOCATE, "map-pin"), spacing=8).align(CENTER).fill())
        items.append(HStack(PocketButton("Zoom to area" if not self.map_zoom else "Fit all", ZOOM, "zoom" if not self.map_zoom else "maximize"), Spacer(), spacing=8).align(CENTER).fill())
        if len(self.map_ids()) == 0:
            items.append(PocketCard([Text("No stops with a place yet: gitaway.me's map finds them").align(START).fill().tag("pocket-sub")]))
        else:
            items.append(Canvas(C_MAP, self.vers[C_MAP], on_gesture=MAP_G, taps=True).fill().height(300 if self.map_day == 0 else 380).label("A map of the stops; tap a numbered pin.").tag("map"))
        if self.fix.ok and self.nearness() == NEAR_FAR:
            items.append(Callout("map-pin", self.where_text() + ": you're not on this map", "info"))
        items.append(self.chosen_card(True))
        return VStack(items^, spacing=14)

    def pack_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Pack", "Saved on this phone"))
        var top = List[View]()
        top.append(ProgressSummary(count_ticked(self.packed), len(self.packed), "packed"))
        var wet = self.wx.wet_day() if self.source == SRC_SAMPLE else -1
        if self.source != SRC_SAMPLE:
            for ref h in self.snap.heads_up:
                wet = h.day if wet < 0 else wet
        if wet >= 0:  # (Heads up: orange, never the rain's blue: D-9512)
            top.append(Callout("umbrella", "Heads up: rain on " + self.clock.weekday(wet + 1) + ": pack the rain jacket", "warn"))
        var cold = self.wx.coldest()
        if self.source == SRC_SAMPLE and cold <= 10:
            top.append(Callout("info", "Cool evenings (" + degrees(cold) + "): pack a warm layer", "info"))
        items.append(PocketCard(top^, spacing=12))
        var names = materialize[ITEMS]()
        var start = 0
        for g in range(3):
            items.append(SectionLabel(materialize[GROUPS]()[g]))
            var rows = List[View]()
            for k in range(start, materialize[GROUP_END]()[g]):
                rows.append(CheckRow(names[k], self.packed[k], ITEM_BASE + k))
            start = materialize[GROUP_END]()[g]
            items.append(PocketCard(rows^, spacing=0))
        return VStack(items^, spacing=12)

    def view(self) -> View:
        var body: View
        if self.tab == 0:
            body = self.today_view()
        elif self.tab == 1:
            body = self.plan_view()
        elif self.tab == 2:
            body = self.map_view()
        else:
            body = self.pack_view()
        var tabs = TabBar(materialize[TAB_NAMES](), ["home", "calendar-days", "map-pin", "backpack"], self.tab, TAB_BASE)
        return VStack(Scroll(body^.padding(12, 16), height=0, keep=materialize[TAB_NAMES]()[self.tab]).grow(), tabs, spacing=0).fill().grow()
