# trips: a travel app on a phone (goal 88, the iPhone acid test). One sample trip, no backend: Lisbon, 3 days, 9 stops.
# Four tabs on a TabBar:
#   Days     each day's stops (time, place, note)
#   Map      the route and numbered stops on mojoui.mapview (offline: no tiles, no network)
#   Weather  the trip's three-day forecast, live from Open-Meteo over HTTPS (NSURLSession on Apple)
#   Packing  a checklist saved on the device (mojoui.devicefile), still ticked after the app is closed and opened again
# The same file on Linux (GTK), the web, the iOS Simulator and the iPhone. What happens is logged as `TRIPS: …` lines with
# mojoui.applog, which a physical iPhone's console shows (docs/goals/88-check.py reads them on every host).
# Env: TRIPS_WEATHER_URL (default Open-Meteo for Lisbon), TRIPS_DATA (default devicefile.data_dir("trips")).

from std.math import round
from mojoui import App, Event, View, VStack, HStack, Text, Button, Canvas, Scroll, TITLE, HEADLINE, CAPTION
from mojoui.view import START, PLAIN, SUBTLE
from mojoui.canvas import Surface
from mojoui.text import Font
from mojoui.theme import Theme
from mojoui.http import Http, Request
from mojoui.json import Json
from mojoui.shared import environment
from mojoui.devicefile import ensure_dir, write_text, read_text, data_dir
from mojoui.applog import log
from mojoui.mapview import MapView, MARK_PLACE
from mojoui.tabbar import TabBar
from themes.omxqua import omxqua

comptime TAB_BASE = 100  # + 0…3
comptime ITEM_BASE = 200  # + 0…7: a packing item tapped
comptime GOT_WEATHER = 10
comptime RETRY = 11
comptime C_MAP = 0
comptime TAB_NAMES: List[String] = ["Days", "Map", "Weather", "Packing"]
comptime ITEMS: List[String] = ["Passport", "Phone charger", "Walking shoes", "Sunscreen", "Rain jacket", "Plug adapter (type F)",
                                "Camera", "Water bottle"]
comptime WEATHER_URL = ("https://api.open-meteo.com/v1/forecast?latitude=38.72&longitude=-9.14"
                        "&daily=temperature_2m_max,temperature_2m_min,weather_code&timezone=auto&forecast_days=3")


@fieldwise_init
struct Stop(Copyable, Movable, ImplicitlyCopyable):
    var day: Int  # 1…3
    var time: String
    var name: String
    var note: String
    var lat: Float64
    var lon: Float64


def lisbon() -> List[Stop]:
    """The sample trip, in the order it's walked."""
    var s = List[Stop]()
    s.append(Stop(1, "09:30", "Castelo de São Jorge", "Walls and peacocks above Alfama", 38.7139, -9.1335))
    s.append(Stop(1, "12:30", "Miradouro de Santa Luzia", "Tiles, rooftops, lunch nearby", 38.7118, -9.1302))
    s.append(Stop(1, "15:00", "Sé de Lisboa", "The old cathedral, tram 28 rattles past", 38.7098, -9.1335))
    s.append(Stop(2, "10:00", "Jerónimos Monastery", "Book ahead: the cloister fills by noon", 38.6979, -9.2068))
    s.append(Stop(2, "12:00", "Pastéis de Belém", "Custard tarts, still warm", 38.6975, -9.2032))
    s.append(Stop(2, "14:30", "Torre de Belém", "A walk along the river", 38.6916, -9.2160))
    s.append(Stop(3, "10:00", "Praça do Comércio", "The big square on the water", 38.7075, -9.1364))
    s.append(Stop(3, "13:00", "Time Out Market", "Lunch: try the bifana", 38.7069, -9.1458))
    s.append(Stop(3, "18:30", "Miradouro de São Pedro de Alcântara", "Sunset over the castle", 38.7155, -9.1443))
    return s^


def day_title(day: Int) -> String:
    if day == 1:
        return "Day 1 · Alfama and the castle"
    if day == 2:
        return "Day 2 · Belém"
    return "Day 3 · Baixa and Bairro Alto"


def sky(code: Int) -> String:
    """Open-Meteo's WMO weather code in a few words."""
    if code == 0:
        return "Clear"
    if code <= 2:
        return "Partly cloudy"
    if code == 3:
        return "Overcast"
    if code <= 48:
        return "Fog"
    if code <= 67:
        return "Rain"
    if code <= 77:
        return "Snow"
    if code <= 82:
        return "Showers"
    return "Thunderstorms"


def degrees(t: Float64) -> String:
    return String(Int(round(t)))


@fieldwise_init
struct Day(Copyable, Movable, ImplicitlyCopyable):
    var date: String
    var high: Float64
    var low: Float64
    var code: Int


struct Main(App):
    comptime HTTP = True
    var http: Http
    var tab: Int
    var stops: List[Stop]
    var packed: List[Bool]
    var days: List[Day]
    var weather_note: String
    var font: Font
    var map_version: Int
    var map_logged: Bool
    var dark: Bool
    var light_theme: Theme
    var dark_theme: Theme
    var folder: String

    def __init__(out self):
        self.http = Http()
        self.tab = 0
        self.stops = lisbon()
        self.packed = List[Bool](length=len(materialize[ITEMS]()), fill=False)
        self.days = List[Day]()
        self.weather_note = "Loading the forecast…"
        self.font = Font()
        self.map_version = 0
        self.map_logged = False
        self.dark = False
        self.light_theme = omxqua(False)
        self.dark_theme = omxqua(True)
        self.folder = environment("TRIPS_DATA", "")
        if self.folder == "":
            self.folder = data_dir("trips")
        self.restore()
        var n_days = self.stops[len(self.stops) - 1].day
        log("TRIPS: ready days=" + String(n_days) + " stops=" + String(len(self.stops)) + " packed=" + self.packed_text())
        self.fetch()

    def title(self) -> String:
        return "Lisbon trip"

    def window_size(self) -> Tuple[Int, Int]:
        return (390, 844)

    def theme(self) -> Theme:
        return self.dark_theme.copy() if self.dark else self.light_theme.copy()

    def appearance(mut self, dark: Bool):
        self.dark = dark
        self.map_version += 1

    def requests(mut self) -> List[Request]:
        return self.http.take()

    # ---- packing, kept in a small text file: one `name=0|1` line per item

    def path(self) -> String:
        return self.folder + "/packing.txt"

    def packed_text(self) -> String:
        var n = 0
        for p in self.packed:
            if p:
                n += 1
        return String(n) + "/" + String(len(self.packed))

    def restore(mut self):
        var text = read_text(self.path())
        if text == "":
            return
        var names = materialize[ITEMS]()
        for line in text.split("\n"):
            var l = String(line)
            for k in range(len(names)):
                if l == names[k] + "=1":
                    self.packed[k] = True
        log("TRIPS: restored " + self.packed_text() + " from " + self.path())

    def save(mut self) -> Bool:
        var names = materialize[ITEMS]()
        var text = String("")
        for k in range(len(names)):
            text += names[k] + ("=1\n" if self.packed[k] else "=0\n")
        return ensure_dir(self.folder) and write_text(self.path(), text)

    # ---- the forecast

    def fetch(mut self):
        var url = environment("TRIPS_WEATHER_URL", "")
        self.http.send(Request.get(GOT_WEATHER, url if url != "" else String(WEATHER_URL)).timeout(15_000))

    def got_weather(mut self, event: Event):
        if event.error != "" or event.number != 200:
            self.weather_note = "Couldn't get the forecast (" + (event.error if event.error != "" else "HTTP " + String(event.number)) + ")"
            log("TRIPS: weather failed " + String(event.number) + " " + event.error)
            return
        self.days = List[Day]()
        try:
            var j = Json.parse(event.text)
            var daily = j.get(0, "daily")
            var times = j.get(daily, "time")
            var highs = j.get(daily, "temperature_2m_max")
            var lows = j.get(daily, "temperature_2m_min")
            var codes = j.get(daily, "weather_code")
            for i in range(j.size(times)):
                self.days.append(Day(j.text(j.at(times, i)), j.real(j.at(highs, i)), j.real(j.at(lows, i)), j.number(j.at(codes, i))))
        except e:
            self.weather_note = "The forecast came back unreadable"
            log("TRIPS: weather failed 200 unreadable " + String(e))
            return
        self.weather_note = "Open-Meteo · updated just now"
        var line = "TRIPS: weather 200 days=" + String(len(self.days))
        for d in self.days:
            line += " " + degrees(d.high) + "/" + degrees(d.low)
        log(line)

    def update(mut self, event: Event):
        var m = event.message
        if m >= TAB_BASE and m < TAB_BASE + 4:
            self.tab = m - TAB_BASE
            log("TRIPS: tab " + materialize[TAB_NAMES]()[self.tab])
        elif m >= ITEM_BASE and m < ITEM_BASE + len(self.packed):
            var k = m - ITEM_BASE
            self.packed[k] = not self.packed[k]
            log("TRIPS: packed " + self.packed_text() + (" saved" if self.save() else " save failed") + " (" + materialize[ITEMS]()[k] + ")")
        elif m == GOT_WEATHER:
            self.got_weather(event)
        elif m == RETRY:
            self.weather_note = "Loading the forecast…"
            self.fetch()

    # ---- the map

    def draw(mut self, canvas: Int, mut surface: Surface):
        var lats = List[Float64]()
        var lons = List[Float64]()
        for s in self.stops:
            lats.append(s.lat)
            lons.append(s.lon)
        var map = MapView(lats^, lons^)
        map.planned()
        for i in range(len(self.stops)):
            map.mark(self.stops[i].lat, self.stops[i].lon, String(i + 1), MARK_PLACE)
        map.draw(surface, self.font, self.theme().palette)
        if not self.map_logged:
            self.map_logged = True
            log("TRIPS: map drawn stops=" + String(len(self.stops)) + " " + String(surface.width) + "x" + String(surface.height))

    # ---- the views

    def days_view(self) -> View:
        var items = List[View]()
        var day = 0
        for i in range(len(self.stops)):
            var s = self.stops[i]
            if s.day != day:
                day = s.day
                items.append(Text(day_title(day), style=HEADLINE).align(START).fill().padding(8, 0).tag("day-" + String(day)))
            items.append(HStack(Text(s.time, style=CAPTION).width(52),
                                VStack(Text(String(i + 1) + ". " + s.name).align(START).fill(), Text(s.note, style=CAPTION).align(START).fill(), spacing=2).fill().grow(),
                                spacing=10).fill().tag("stop-" + String(i + 1)))
        return VStack(items, spacing=12)

    def map_view(self) -> View:
        var items = List[View]()
        items.append(Text("The route, in the order you walk it", style=CAPTION).align(START).fill())
        items.append(Canvas(C_MAP, self.map_version).fill().height(300).label("Map of the trip's nine stops.").tag("map"))
        items.append(Text("Belém is the cluster to the west; Alfama, Baixa and Bairro Alto to the east.", style=CAPTION).align(START).fill())
        return VStack(items, spacing=12)

    def weather_view(self) -> View:
        var items = List[View]()
        for i in range(len(self.days)):
            var d = self.days[i]
            items.append(HStack(Text("Day " + String(i + 1)).width(60),
                                Text(sky(d.code)).align(START).grow(),
                                Text(degrees(d.high) + "° / " + degrees(d.low) + "°"), spacing=10).fill().tag("wx-" + String(i + 1)))
        items.append(Text(self.weather_note, style=CAPTION).align(START).fill().tag("weather-note"))
        items.append(Button("Refresh", on_tap=RETRY, icon="refresh-cw"))
        return VStack(items, spacing=14)

    def packing_view(self) -> View:
        var items = List[View]()
        items.append(Text(self.packed_text().replace("/", " of ") + " packed", style=HEADLINE).align(START).fill().tag("packed"))
        var names = materialize[ITEMS]()
        for k in range(len(names)):
            items.append(Button(names[k], on_tap=ITEM_BASE + k, style=PLAIN if self.packed[k] else SUBTLE,
                                icon="check" if self.packed[k] else "circle").align(START).fill().tag("item-" + String(k + 1)))
        items.append(Text("Saved on this phone.", style=CAPTION).align(START).fill())
        return VStack(items, spacing=8)

    def body(self) -> View:
        if self.tab == 0:
            return self.days_view()
        if self.tab == 1:
            return self.map_view()
        if self.tab == 2:
            return self.weather_view()
        return self.packing_view()

    def view(self) -> View:
        var tabs = TabBar(materialize[TAB_NAMES](), ["calendar", "route", "cloud-sun", "backpack"], self.tab, TAB_BASE)
        return VStack(Text("Lisbon, 3 days", style=TITLE).align(START).fill().padding(12, 16),
                      Scroll(self.body().padding(12, 16), height=0).grow(), tabs, spacing=0).fill().grow()
