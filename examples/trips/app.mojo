# trips: GitAway's Pocket Companion, iPhone first (goal 88: the iPhone acid test; goal 89: native sensors; goal 90: the
# flagship). One sample trip, no backend: Lisbon, three days (today and the next two), nine stops and three bookings.
# A phone in your pocket, not a web page: one glance, one thumb, haptics. Four tabs:
#   Today  where you are (mojoui.location), what's next with hold-to-stamp (mojoui.hold.HoldStamp), the booked flight and
#          hotel as passes kept on the phone, three days of weather (mojoui.forecast: Open-Meteo over HTTPS)
#   Plan   a day as a journey (mojoui.journey: daylight computed on the phone, the hourly forecast, stops on a road): tap a
#          stop, −15m / +15m (booked times refuse with a warning buzz), tap the road or quick add (coffee, viewpoint, dinner)
#   Map    a schematic walking map (mojoui.mapview: the Tagus, the route, numbered pins you tap, your dot) and the stop's card
#   Pack   the checklist with a weather-smart reminder
# It only composes: mojoui components wearing themes/gitaway_v2 (GitAway's V2 Stage, light and slate night). Retimes, added
# stops, stamps and packing are kept on the device (mojoui.devicefile). `TRIPS: …` lines (mojoui.applog) tell the checks
# (docs/goals/90-check.py) and a physical iPhone's console what happened. Env: TRIPS_WEATHER_URL (a stand-in), TRIPS_DATA,
# MOJOUI_NOW (pins the clock).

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
from mojoui.systemask import SystemAsks, SystemAsk
from mojoui.location import Fix, metres, distance_text, short_distance, grouped
from mojoui.mapview import MapView, PIN_PLAIN, PIN_VISITED, PIN_SELECTED
from mojoui.journey import Journey, JourneyItem, JourneyStrip, TripClock, NUDGE_OK, NUDGE_LOCKED, NUDGE_CLASH
from mojoui.sun import sun_times, clock_text, duration_text, eu_offset_min
from mojoui.forecast import Forecast, forecast_url, sky, sky_icon, degrees
from mojoui.hold import HoldStamp, STAMP_BEGAN, STAMP_DONE, STAMP_REFUSED, STAMP_CANCELLED
from mojoui.pocket import (PocketCard, FocusCard, KindTag, PillRow, StatusPill, PassCard, KeyValue, Callout, CheckRow, ProgressSummary,
                           SectionLabel, PocketButton, CtaButton, ActionRow, IconButton)
from themes.gitaway_v2 import (gitaway_v2, gitaway_kind_solids, gitaway_map, gitaway_journey, gitaway_weather, KIND_SEE, KIND_FOOD, KIND_FLIGHT,
                               KIND_STAY, KIND_TICKET, KIND_PLAN, KIND_NAMES)

comptime TAB_BASE = 100  # + 0…3
comptime ITEM_BASE = 200  # + 0…7: a packing item tapped
comptime DAY_BASE = 300  # + 0…2: Plan's day pills
comptime MAPDAY_BASE = 310  # + 0…3: Map's All / Day 1–3
comptime SELECT_BASE = 400  # + an item's id: its row tapped
comptime ADD_BASE = 40  # + 0…2: quick add
comptime GOT_WEATHER = 10
comptime RETRY = 11
comptime LOCATE = 12
comptime LOCATED = 13
comptime STAMP_G = 20
comptime FRAME = 21
comptime STRIP_G = 22
comptime MAP_G = 23
comptime EARLIER = 30
comptime LATER = 31
comptime TOGGLE = 32
comptime C_MAP = 0
comptime C_STRIP = 1
comptime C_STAMP = 2
comptime NEAR_M = 20_000.0  # nearer than this to a stop: walking distances and the dot; beyond, how far away Lisbon is
comptime TAB_NAMES: List[String] = ["Today", "Plan", "Map", "Pack"]
comptime ITEMS: List[String] = ["Passport", "Plug adapter (type F)", "Walking shoes", "Rain jacket", "Sunscreen", "Phone charger", "Camera",
                                "Water bottle"]
comptime GROUPS: List[String] = ["Documents", "Clothes", "Gear"]
comptime GROUP_END: List[Int] = [2, 5, 8]  # items 0–1, 2–4, 5–7
comptime KIND_LABELS: List[String] = ["See", "Food", "Flight", "Stay", "Ticket", "Plan"]
comptime ADDS: List[String] = ["Coffee break", "Viewpoint", "Dinner"]
comptime ADD_KINDS: List[Int] = [KIND_FOOD, KIND_SEE, KIND_FOOD]
comptime ADD_MINUTES: List[Int] = [30, 45, 90]
comptime LAT = 38.7139
comptime LON = -9.1335


def sample() -> List[JourneyItem]:
    """The sample trip, booked things locked (id, day, start, minutes, title, note, kind, locked, visited, added)."""
    var s = List[JourneyItem]()
    s.append(JourneyItem(1, 1, 7 * 60 + 40, 30, "TP 1325 lands at LIS", "From Paris Orly · Terminal 1", KIND_FLIGHT, True, False, False))
    s.append(JourneyItem(2, 1, 9 * 60 + 30, 90, "Castelo de São Jorge", "Walls and peacocks above Alfama", KIND_SEE, False, False, False))
    s.append(JourneyItem(3, 1, 12 * 60 + 30, 60, "Miradouro de Santa Luzia", "Tiles, rooftops, lunch nearby", KIND_SEE, False, False, False))
    s.append(JourneyItem(4, 1, 15 * 60, 30, "Check in · AlmaLusa", "Praça do Município 21 · 2 nights", KIND_STAY, True, False, False))
    s.append(JourneyItem(5, 1, 16 * 60, 60, "Sé de Lisboa", "The old cathedral, tram 28 rattles past", KIND_SEE, False, False, False))
    s.append(JourneyItem(6, 2, 10 * 60, 90, "Jerónimos Monastery", "Book ahead: the cloister fills by noon", KIND_TICKET, False, False, False))
    s.append(JourneyItem(7, 2, 12 * 60, 45, "Pastéis de Belém", "Custard tarts, still warm", KIND_FOOD, False, False, False))
    s.append(JourneyItem(8, 2, 14 * 60 + 30, 60, "Torre de Belém", "A walk along the river", KIND_SEE, False, False, False))
    s.append(JourneyItem(9, 3, 10 * 60, 60, "Praça do Comércio", "The big square on the water", KIND_SEE, False, False, False))
    s.append(JourneyItem(10, 3, 13 * 60, 60, "Time Out Market", "Lunch: try the bifana", KIND_FOOD, False, False, False))
    s.append(JourneyItem(11, 3, 16 * 60 + 30, 45, "Miradouro de São Pedro de Alcântara", "The castle at sunset", KIND_SEE, False, False, False))
    s.append(JourneyItem(12, 3, 20 * 60 + 40, 30, "TP 1338 leaves LIS", "To Paris Orly · be there by 19:10", KIND_FLIGHT, True, False, False))
    return s^


comptime PLACE_LAT: List[Float64] = [0, 0, 38.7139, 38.7118, 38.7079, 38.7098, 38.6979, 38.6975, 38.6916, 38.7075, 38.7069, 38.7155]
comptime PLACE_LON: List[Float64] = [0, 0, -9.1335, -9.1302, -9.1395, -9.1335, -9.2068, -9.2032, -9.2160, -9.1364, -9.1458, -9.1443]
comptime AREAS: List[String] = ["", "", "Alfama", "Alfama", "Baixa", "Alfama", "Belém", "Belém", "Belém", "Baixa", "Cais do Sodré", "Bairro Alto"]


def place(id: Int) -> Tuple[Float64, Float64, String]:
    """Where a sample item is and its neighbourhood ("" for a flight, or an item added on the phone)."""
    if id < 2 or id > 11:
        return (0.0, 0.0, "")
    return (materialize[PLACE_LAT]()[id], materialize[PLACE_LON]()[id], materialize[AREAS]()[id])


def tagus() -> Tuple[List[Float64], List[Float64]]:
    """The Tagus's north shore from Santa Apolónia to beyond Belém, closed over the river (a schematic: ~100 m)."""
    var lats: List[Float64] = [38.7135, 38.7100, 38.7066, 38.7050, 38.7040, 38.7008, 38.6975, 38.6950, 38.6928, 38.6909, 38.6890, 38.6500, 38.6500]
    var lons: List[Float64] = [-9.1080, -9.1230, -9.1364, -9.1420, -9.1480, -9.1650, -9.1850, -9.2000, -9.2100, -9.2165, -9.2400, -9.2400, -9.1080]
    return (lats^, lons^)


struct Main(App):
    comptime HTTP = True
    var http: Http
    var sys: SystemAsks
    var fix: Fix
    var locating: Bool
    var tab: Int
    var plan: Journey
    var packed: List[Bool]
    var wx: Forecast
    var weather_note: String
    var font: Font
    var themes: ThemePair
    var dark: Bool
    var folder: String
    var day: Int  # Plan's day, 1…3
    var map_day: Int  # 0 all, 1…3
    var selected: Int  # an item's id (-1: none)
    var add_at: Int  # a minute tapped on the road (-1: none)
    var stamp: HoldStamp
    var stamped: Int  # the last stamped item's id
    var holding_id: Int  # the stop the hold began on (it's the one stamped, whatever is next by then)
    var vers: List[Int]  # each canvas's version
    var sizes: List[Float64]  # each canvas's last drawn width and height (points)
    var logged: List[Int]  # the version whose pins were last logged, per canvas
    var note: String
    var clock: TripClock  # day 1 (kept in plan.txt: day numbers keep their dates) and Lisbon's offset (the EU rule offline, Open-Meteo's online)

    def __init__(out self):
        self.http = Http()
        self.sys = SystemAsks()
        self.fix = Fix.failed("")
        self.locating = False
        self.tab = 0
        self.plan = Journey(sample())  # (its start day: set below, once the trip's today is known)
        self.packed = List[Bool](length=len(materialize[ITEMS]()), fill=False)
        self.wx = Forecast()
        self.weather_note = "Loading the forecast…"
        self.font = Font()
        self.themes = ThemePair(gitaway_v2(False), gitaway_v2(True))
        self.dark = False
        self.folder = environment("TRIPS_DATA", "")
        if self.folder == "":
            self.folder = data_dir("trips")
        self.day = 1
        self.map_day = 0
        self.selected = -1
        self.add_at = -1
        self.stamp = HoldStamp(500)
        self.stamped = -1
        self.holding_id = -1
        self.vers = [0, 0, 0]
        self.sizes = [358.0, 400.0, 358.0, 152.0, 358.0, 56.0]
        self.logged = [-1, -1, -1]
        self.note = ""
        self.clock = TripClock(0, eu_offset_min(Int(wall_seconds()), 0))
        self.clock.start_day = self.clock.local_seconds() // 86400  # (Lisbon's today: a new sample trip starts on it)
        self.plan.start_day = self.clock.start_day
        self.restore()
        var next = self.up_next()
        self.selected = self.plan.items[next].id if next >= 0 else -1  # (Plan and Map open on what's next)
        log("TRIPS: ready days=3 stops=" + String(self.plan.count()) + " bookings=" + String(self.plan.count(locked=True)) + self.plan_text()
            + " packed=" + self.packed_text() + " today=" + String(self.today()) + " next=" + String(self.selected))
        self.fetch()

    def title(self) -> String:
        return "Lisbon trip"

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

    # ---- the clock: the trip's days are today and the next two (in the trip's own time zone)

    def now_min(self) -> Int:
        return self.clock.now_min()

    def today(self) -> Int:
        return self.clock.today(3)

    # ---- the plan, saved on the device: plan.txt (Journey.to_text) and packing.txt (`name=0|1` lines)

    def plan_text(self) -> String:
        return (" visited=" + String(self.plan.count(visited=True)) + " moved=" + String(self.plan.moved_from(Journey(sample())))
                + " added=" + String(self.plan.count(added=True)))

    def packed_text(self) -> String:
        return ticked(self.packed)

    def restore(mut self):
        var text = read_text(self.folder + "/packing.txt")
        self.packed = read_checks(self.folder + "/packing.txt", materialize[ITEMS]())
        var raw = read_text(self.folder + "/plan.txt")
        var saved = Journey.from_text(raw)
        if raw != "" and len(saved.items) == 0:  # (never silent: an older format or a file cut short starts from the sample)
            log("TRIPS: plan.txt unreadable (an older format or cut short): the sample's plan instead")
        if len(saved.items) > 0 and saved.start_day >= 0 and saved.start_day + 3 > self.clock.start_day:  # (the trip isn't over)
            self.clock.start_day = saved.start_day
            self.plan = saved^
            log("TRIPS: restored plan items=" + String(len(self.plan.items)) + self.plan_text() + " from " + self.folder + "/plan.txt")
        elif len(saved.items) > 0:
            log("TRIPS: the saved trip ended; the sample starts again today")
        if text != "":
            log("TRIPS: restored " + self.packed_text() + " from " + self.folder + "/packing.txt")

    def save(mut self) -> Bool:
        var packed = write_checks(self.folder + "/packing.txt", materialize[ITEMS](), self.packed)  # (makes the folder too)
        var planned = write_text_atomic(self.folder + "/plan.txt", self.plan.to_text())  # (both, each whole or not at all)
        return packed and planned

    # ---- the forecast: the trip's three days, daily and hourly (Open-Meteo over HTTPS)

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
        if self.wx.has_offset:
            self.clock.offset_min = self.wx.offset_min
        self.vers[C_STRIP] += 1
        var line = "TRIPS: weather 200 days=" + String(len(self.wx.days))
        for d in self.wx.days:
            line += " " + String(Int(d.high + 0.5)) + "/" + String(Int(d.low + 0.5))
        log(line + " hourly=" + String(len(self.wx.temps)))

    # ---- where you are (mojoui.location)

    def near(self) -> Bool:
        return self.fix.ok and self.closest()[0] <= NEAR_M

    def closest(self) -> Tuple[Float64, String]:
        """How far the nearest stop is from your fix, and its neighbourhood."""
        var best = 1e300
        var name = String("")
        for id in range(2, 12):
            var p = place(id)
            if metres(self.fix.lat, self.fix.lon, p[0], p[1]) < best:
                best = metres(self.fix.lat, self.fix.lon, p[0], p[1])
                name = p[2]
        return (best, name)

    def where_of(self, id: Int) -> Tuple[Float64, Float64, Bool]:
        """An item's place; an added one is where the item before it that day is."""
        var p = place(id)
        if p[2] != "":
            return (p[0], p[1], True)
        var k = self.plan.index_of(id)
        while k > 0:
            k -= 1
            var q = place(self.plan.items[k].id)
            if q[2] != "" and self.plan.items[k].day == self.plan.items[self.plan.index_of(id)].day:
                return (q[0] + 0.0004, q[1] + 0.0004, True)
        return (0.0, 0.0, False)

    def walk(self, id: Int) -> String:
        var p = self.where_of(id)
        if not p[2]:
            return ""
        var m = metres(self.fix.lat, self.fix.lon, p[0], p[1])
        return distance_text(m) if m < 10_000 else short_distance(m)

    def located(mut self, event: Event):
        self.locating = False
        self.fix = Fix.from_event(event.text, event.number)
        self.vers[C_MAP] += 1
        if not self.fix.ok:
            self.sys.haptic("warning")
            log("TRIPS: locate failed " + self.fix.error)
            return
        self.sys.haptic("success")
        log("TRIPS: located " + self.fix.text() + " m=" + String(Int(self.closest()[0] + 0.5)) + (" near " + self.closest()[1] if self.near() else " far"))

    def where_text(self) -> String:
        if self.locating:
            return "Finding you…"
        if not self.fix.ok:
            return "Locate me for walking times" if self.fix.error == "" else "Couldn't find you"
        if not self.near():
            return grouped(Int(self.closest()[0] / 1000 + 0.5)) + " km from Lisbon"
        var k = self.up_next()
        var p = self.where_of(self.plan.items[k].id) if k >= 0 else (0.0, 0.0, False)
        return "Near " + self.closest()[1] + (" · " + short_distance(metres(self.fix.lat, self.fix.lon, p[0], p[1])) + " to next stop" if k >= 0 and p[2] else String(""))

    # ---- what's next, and stamping it

    def up_next(self) -> Int:
        return self.plan.next_open(self.today(), self.now_min())

    def do_stamp(mut self, ms: Int):
        var k = self.plan.index_of(self.holding_id)  # (the stop the hold began on)
        if k < 0 or self.plan.items[k].visited:
            return
        var id = self.plan.items[k].id
        self.plan.stamp(k)
        self.stamped = id
        self.note = ""
        self.sys.haptic("success")
        log("TRIPS: stamped id=" + String(id) + " visited ms=" + String(ms) + (" saved" if self.save() else " save failed") + " (" + self.plan.items[k].title + ")")

    # ---- planning

    def nudge(mut self, delta: Int):
        var k = self.plan.index_of(self.selected)
        if k < 0:
            return
        var was = self.plan.items[k].start
        var code = self.plan.nudge(k, delta)
        if code == NUDGE_OK:
            self.sys.haptic("light")
            self.note = ""
            log("TRIPS: nudged id=" + String(self.selected) + " " + clock_text(was) + "→" + clock_text(self.plan.items[self.plan.index_of(self.selected)].start)
                + (" saved" if self.save() else " save failed"))
        else:
            self.sys.haptic("warning")
            self.note = "Booked times are locked" if code == NUDGE_LOCKED else ("That would sit on a booking" if code == NUDGE_CLASH else "That would leave the day")
            log("TRIPS: " + ("locked refused id=" if code == NUDGE_LOCKED else ("clash refused id=" if code == NUDGE_CLASH else "edge refused id=")) + String(self.selected))
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def quick_add(mut self, j: Int):
        var day = self.day if self.tab == 1 else max(min(self.today(), 3), 1)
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
        self.sys.haptic("light")
        self.note = ""
        var it = self.plan.items[self.plan.index_of(id)]
        log("TRIPS: added id=" + String(id) + " day=" + String(day) + " at " + clock_text(it.start) + (" saved" if self.save() else " save failed") + " (" + it.title + ")")
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def select(mut self, id: Int, why: String):
        self.selected = id
        self.note = ""
        self.sys.haptic("light")
        var k = self.plan.index_of(id)
        if k >= 0 and self.tab == 1:
            self.day = self.plan.items[k].day
        log("TRIPS: selected id=" + String(id) + " " + why)
        self.vers[C_STRIP] += 1
        self.vers[C_MAP] += 1

    def update(mut self, event: Event):
        var m = event.message
        if m >= TAB_BASE and m < TAB_BASE + 4:
            self.tab = m - TAB_BASE
            self.note = ""
            log("TRIPS: tab " + materialize[TAB_NAMES]()[self.tab])
        elif m >= ITEM_BASE and m < ITEM_BASE + len(self.packed):
            var k = m - ITEM_BASE
            self.packed[k] = not self.packed[k]
            self.sys.haptic("light")
            log("TRIPS: packed " + self.packed_text() + (" saved" if self.save() else " save failed") + " (" + materialize[ITEMS]()[k] + ")")
        elif m >= DAY_BASE and m < DAY_BASE + 3:
            self.day = m - DAY_BASE + 1
            self.add_at = -1
            self.sys.haptic("light")
            self.vers[C_STRIP] += 1
            log("TRIPS: day " + String(self.day))
        elif m >= MAPDAY_BASE and m < MAPDAY_BASE + 4:
            self.map_day = m - MAPDAY_BASE
            self.sys.haptic("light")
            self.vers[C_MAP] += 1
            log("TRIPS: map day " + String(self.map_day))
        elif m >= SELECT_BASE and m < SELECT_BASE + 300:
            self.select(m - SELECT_BASE, "(list)")
        elif m >= ADD_BASE and m < ADD_BASE + 3:
            self.quick_add(m - ADD_BASE)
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
                log("TRIPS: " + ("stamped id=" if self.plan.items[k].visited else "unstamped id=") + String(self.selected) + " visited ms=0" + (" saved" if self.save() else " save failed"))
                self.vers[C_MAP] += 1
                self.vers[C_STRIP] += 1
        elif m == LOCATE:
            self.locating = True
            self.sys.haptic("medium")
            self.sys.locate(LOCATED, "To show how far you are from your stops")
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
        var river = tagus()
        map.water(river[0], river[1])
        var tones = gitaway_kind_solids(self.dark)
        for i in range(len(ids)):
            ref it = self.plan.items[self.plan.index_of(ids[i])]
            map.pin(lats[i], lons[i], String(self.number_of(ids[i])), it.title, tones[it.kind],
                    PIN_SELECTED if it.id == self.selected else (PIN_VISITED if it.visited else PIN_PLAIN))
        if self.near():
            map.at(self.fix.lat, self.fix.lon, fit=True)
        return map^

    def strip(self, day: Int) -> JourneyStrip:
        var items = List[JourneyItem]()
        for k in self.plan.day_items(day):
            items.append(self.plan.items[k])
        var c = self.clock.date(day)
        var s = JourneyStrip(items^, gitaway_kind_solids(self.dark), sun_times(LAT, LON, c[0], c[1], c[2], self.clock.offset_min))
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
                where += " " + String(ids[i]) + ":" + String(Int(ps[i][0] / w * 1000)) + "," + String(Int(ps[i][1] / h * 1000))
            if self.near():
                log("TRIPS: map dot " + self.fix.text())
        elif canvas == C_STRIP:
            var s = self.strip(self.day)
            s.draw(surface, self.font, pal, gitaway_journey(self.dark))
            var ps = s.pins(w)
            for i in range(len(ps)):
                where += " " + String(s.items[i].id) + ":" + String(Int(ps[i][0] / w * 1000)) + "," + String(Int(ps[i][1] / h * 1000))
        else:
            var k = self.up_next()
            self.stamp.draw(surface, self.font, pal, "Hold to stamp visited", "Visited", k < 0, now_ns())
            return
        if self.logged[canvas] != self.vers[canvas]:
            self.logged[canvas] = self.vers[canvas]
            log("TRIPS: " + ("map" if canvas == C_MAP else "journey") + " pins" + where + " size " + String(Int(w)) + "x" + String(Int(h)))

    # ---- the screens

    def header(self, title: String, lede: String) -> View:
        return VStack(Text(title).align(START).fill().tag("pocket-title"), Text(lede).align(START).fill().tag("pocket-lede"), spacing=2).align(START).fill()

    def kind_tag(self, kind: Int) -> View:
        return KindTag(materialize[KIND_LABELS]()[kind], materialize[KIND_NAMES]()[kind])

    def today_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Lisbon", self.clock.label(1) + " – " + self.clock.label(3) + " · Day " + String(max(min(self.today(), 3), 1)) + " of 3"))
        items.append(HStack(StatusPill("map-pin", self.where_text()), Spacer(), IconButton("Locate me", LOCATE, "map-pin"), spacing=8).align(CENTER).fill())
        if self.stamped >= 0 and self.plan.index_of(self.stamped) >= 0:
            items.append(Callout("check", "Stamped: " + self.plan.items[self.plan.index_of(self.stamped)].title, "good"))
        var k = self.up_next()
        var card = List[View]()
        if k < 0:
            card.append(Text("All stamped. Enjoy Lisbon.").align(START).fill().tag("pocket-headline"))
        else:
            ref it = self.plan.items[k]
            var when = ("Today" if it.day == self.today() else self.clock.weekday(it.day)) + " " + clock_text(it.start)
            card.append(HStack(KindTag("Up next", "next"), self.kind_tag(it.kind), Spacer(), Text(when).tag("pocket-time"), spacing=6).align(CENTER).fill())
            card.append(Text(it.title).align(START).fill().tag("pocket-headline"))
            card.append(Text(it.note).align(START).fill().tag("pocket-sub"))
            if self.near():
                card.append(KeyValue("Walk", self.walk(it.id)))
            card.append(KeyValue("When", clock_text(it.start) + " – " + clock_text(it.end()) + (" · in " + duration_text(it.start - self.now_min()) if it.day == self.today() and it.start > self.now_min() else "")))
            var r = self.wx.rain_from(it.day, it.start - 60, it.end())
            if r[0] >= 0:
                card.append(Callout("umbrella", "Rain likely from " + clock_text(r[0] * 60) + " (" + String(r[1]) + "%): take the jacket", "rain"))
            card.append(Canvas(C_STAMP, self.vers[C_STAMP], on_gesture=STAMP_G, on_frame=FRAME if self.stamp.holding() else NO_MSG)
                        .fill().height(56).label("Hold to stamp " + it.title + " visited").tag("hold-stamp"))
        if self.note != "" and self.tab == 0:
            card.append(Text(self.note).align(START).fill().tag("pocket-sub"))
        items.append(FocusCard(card^))
        items.append(SectionLabel("Passes · offline"))
        items.append(PassCard("plane", "Flight", "Booked", "TP 1325 · Paris → Lisbon", [self.clock.label(1) + " · lands 07:40 · Terminal 1", "Seat 14C · 1 bag"], "Booking", "K7Q2XM"))
        items.append(PassCard("home", "Stay", "Booked", "AlmaLusa Baixa/Chiado", ["Check-in " + self.clock.weekday(1) + " 15:00 · 2 nights", "Praça do Município 21"], "Confirmation", "HB-48213"))
        items.append(SectionLabel("Three days of weather"))
        var wx = List[View]()
        for i in range(len(self.wx.days)):
            var d = self.wx.days[i]
            var ic = sky_icon(d.code)
            wx.append(HStack(Text(self.clock.weekday(i + 1)).width(44).tag("pocket-time"), HStack(Icon(ic[0], 20), spacing=0).tag("pocket-wx-" + ic[1]),
                             Text(sky(d.code) + (" · " + String(d.rain) + "% rain" if d.rain >= 30 else "")).align(START).grow().tag("pocket-sub"),
                             Text(degrees(d.high) + " / " + degrees(d.low)).tag("pocket-time"), spacing=10).align(CENTER).fill())
        wx.append(Text(self.weather_note).align(START).fill().tag("pocket-time-quiet"))
        items.append(PocketCard(wx^, spacing=10))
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
        var sub = it.note
        if self.near() and self.where_of(it.id)[2]:
            sub = self.walk(it.id) + " from you"
        card.append(Text(sub).align(START).fill().tag("pocket-sub"))
        if it.locked:
            card.append(Callout("lock", "Booked: its time comes from the booking", "info"))
        card.append(HStack(PocketButton("−15m", EARLIER).width(72), PocketButton("+15m", LATER).width(72),
                           CtaButton("Visited ✓" if it.visited else "Stamp visited", TOGGLE).grow(), spacing=8).align(CENTER).fill())
        if self.note != "":
            card.append(Text(self.note).align(START).fill().tag("pocket-sub"))
        return FocusCard(card^)

    def plan_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Plan", "Lisbon · 3 days · tap, nudge, add"))
        var pills = List[String]()
        for d in range(1, 4):
            pills.append("Day " + String(d) + " · " + self.clock.weekday(d))
        items.append(PillRow(pills, self.day - 1, DAY_BASE))
        var head = self.clock.label(self.day)
        if self.day <= len(self.wx.days):
            head += " · " + sky(self.wx.days[self.day - 1].code) + " " + degrees(self.wx.days[self.day - 1].high)
        items.append(PocketCard([Text(head).align(START).fill().tag("pocket-time"),
                                 Canvas(C_STRIP, self.vers[C_STRIP], on_gesture=STRIP_G).fill().height(152).label("The day's stops on a road, with daylight and weather.").tag("journey")], spacing=10))
        items.append(self.chosen_card(False))
        var rows = List[View]()
        for k in self.plan.day_items(self.day):
            ref it = self.plan.items[k]
            var mark = Icon("lock", 16) if it.locked else (Icon("check", 16) if it.visited else Spacer().width(16))
            rows.append(HStack(Text(clock_text(it.start)).width(48).tag("pocket-time"), self.kind_tag(it.kind),
                               Button(it.title, on_tap=SELECT_BASE + it.id).align(START).grow().tag("pocket-link"), mark, spacing=8)
                        .align(CENTER).fill().tag("pocket-row-on" if it.id == self.selected else "pocket-row"))
        items.append(PocketCard(rows^, spacing=2))
        items.append(SectionLabel("Quick add" + (" at " + clock_text(self.add_at) if self.add_at >= 0 else " in the next gap")))
        items.append(ActionRow([PocketButton("+ Coffee", ADD_BASE), PocketButton("+ Viewpoint", ADD_BASE + 1), PocketButton("+ Dinner", ADD_BASE + 2)]))
        return VStack(items^, spacing=14)

    def map_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Map", "A walking map, offline · tap a stop"))
        items.append(HStack(PillRow(["All", "Day 1", "Day 2", "Day 3"], self.map_day, MAPDAY_BASE), Spacer(), IconButton("Locate me", LOCATE, "map-pin"),
                            spacing=8).align(CENTER).fill())
        items.append(Canvas(C_MAP, self.vers[C_MAP], on_gesture=MAP_G).fill().height(300 if self.map_day == 0 else 380).label("A map of the stops; tap a numbered pin.").tag("map"))
        if self.fix.ok and not self.near():
            items.append(Callout("map-pin", self.where_text() + ": you're not on this map", "info"))
        items.append(self.chosen_card(True))
        return VStack(items^, spacing=14)

    def pack_view(self) -> View:
        var items = List[View]()
        items.append(self.header("Pack", "Saved on this phone"))
        var top = List[View]()
        top.append(ProgressSummary(count_ticked(self.packed), len(self.packed), "packed"))
        var wet = self.wx.wet_day()
        var cold = self.wx.coldest()
        if wet >= 0:
            top.append(Callout("umbrella", "Rain on " + self.clock.weekday(wet + 1) + ": pack the rain jacket", "rain"))
        if cold <= 10:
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
        return VStack(Scroll(body^.padding(12, 16), height=0).grow(), tabs, spacing=0).fill().grow()

