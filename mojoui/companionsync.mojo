# mojoui.companionsync (goal 92): a trip companion kept in sync with the web app it complements. GitAway's `GET /api/companion`
# (travelos gitaway/companion.py) answers one snapshot of the family's open trip; the phone keeps the raw answer on disk
# (snapshot.json, written whole or not at all) and works from it offline. The web stays the place to book and edit; every
# booking here links back to its page there.
#
#   http.send(companion_request(GOT, "https://gitaway.me", cookie))     the read (the family's own session cookie, if given: https only)
#   var snap = Snapshot.parse(event.text)                                never raises: snap.ok, snap.error say why not
#   save_snapshot(folder, event.text) · load_snapshot(folder)            the offline copy (mojoui.devicefile.write_text_atomic)
#   var plan = snap.journey(kind_names)                                  the road as a mojoui.journey.Journey (days 1…n, locks)
#   snap.sun(day) · snap.hourly(day)                                     the server's sunrise/sunset and hourly temperatures
#   merge(saved_plan, plan, same_road)                                   a resync keeps what the phone added and stamped
#   var p = proximity(fix, snap, plan, next_id)                          where you are against the airport, the hotel, the next stop
#
# The snapshot's schema is the web's own: `journey` is gitaway/journey.py's data() exactly (days 0…n-1, minutes after each
# day's midnight in the place's time, booked events locked with their booking's page), plus `today`, `passes`, `sos`,
# `reminders`, `places` and `links`. Nothing here adds a fact: a pass's code, a phone number, a coordinate or a reminder is
# shown only when the snapshot carries it, and `sample` says when it is sample data (the app shows a "Sample" pill).

from mojoui.json import Json
from mojoui.journey import Journey, JourneyItem, LAST_START
from mojoui.sun import SunTimes, SUN_NORMAL, days_from_civil
from mojoui.http import Request
from mojoui.devicefile import read_text, write_text_atomic, ensure_dir
from mojoui.location import Fix, metres, walkable
from mojoui.theme import hex_rgba

comptime SNAPSHOT_FILE = "snapshot.json"
comptime API_PATH = "/api/companion"
comptime LOCAL_HOSTS: List[String] = ["127.0.0.1", "localhost", "[::1]", "10.0.2.2"]  # (plain http allowed: this machine, the emulator's name for it)
comptime NEAR_AIRPORT_M = 3000.0  # within this of the airport you land at: the arrival card
comptime NEAR_HOTEL_M = 500.0  # within this of the hotel: its check-in card
comptime NEAR_TRIP_M = 50_000.0  # beyond this from every place of the trip: "far" (not there yet)
comptime NEAR_NONE = 0  # no fix: the manual controls
comptime NEAR_AIRPORT = 1
comptime NEAR_HOTEL = 2
comptime NEAR_STOP = 3  # in the trip's area: the next stop's walk
comptime NEAR_FAR = 4  # nowhere near the trip yet


@fieldwise_init
struct SnapEvent(Copyable, Movable, ImplicitlyCopyable):
    var key: String  # the web's id ("b-out", "a1")
    var id: Int  # stable_id(key): the phone's JourneyItem id
    var day: Int  # 0…n-1
    var start: Int
    var end: Int
    var title: String
    var kind: String  # flight | stay | car | tix | food | fun | outdoors | culture | travel
    var locked: Bool
    var href: String  # a booked one's page on the web ("/trip/booking?block=b-in"), "" for a plan
    var by: String
    var tag: String


@fieldwise_init
struct SnapDay(Copyable, Movable, ImplicitlyCopyable):
    var label: String  # "Fri 4"
    var date: Int  # days since 1970 (-1: not said)
    var rise: Int  # minutes after midnight, -1 when the web has no sun for it
    var set: Int
    var hi: Int  # the web's own numbers (°F on gitaway.me), -999 when none
    var lo: Int
    var word: String  # "Rain", "Typical"
    var cond: String  # sun | cloud | rain | snow | wind | ""
    var typical: Bool  # typical weather, not a forecast
    var sample: Bool  # the sample trip's weather
    var label_wx: String  # "Forecast · MET Norway"


@fieldwise_init
struct SnapPass(Copyable, Movable):
    var kind: String  # flight | stay | car | ticket
    var status: String
    var title: String
    var lines: List[String]
    var code_label: String
    var code: String  # "" when the booking has none (never made up)
    var sample: Bool
    var href: String  # its page on the web (absolute)
    var address: String
    var lat: Float64
    var lon: Float64
    var placed: Bool  # lat/lon known
    var tel: String
    var apple_wallet: String
    var google_wallet: String
    var wallet_soon: Bool  # no wallet link yet: "Soon"
    var block: String  # the web's block id ("b-in")


@fieldwise_init
struct SnapContact(Copyable, Movable, ImplicitlyCopyable):
    var label: String
    var name: String
    var number: String
    var tel: String  # "tel:+13105550100", "" when there is no number
    var note: String


@fieldwise_init
struct SnapReminder(Copyable, Movable, ImplicitlyCopyable):
    var id: String
    var title: String
    var body: String
    var at_s: Int  # seconds since 1970, UTC
    var kind: String


@fieldwise_init
struct SnapNote(Copyable, Movable, ImplicitlyCopyable):
    var kind: String  # rain | snow
    var day: Int
    var text: String
    var source: String


@fieldwise_init
struct SnapPlace(Copyable, Movable, ImplicitlyCopyable):
    var id: Int  # the event's stable id
    var lat: Float64
    var lon: Float64


@fieldwise_init
struct SnapSpot(Copyable, Movable, ImplicitlyCopyable):
    """A place the trip names with where it is: the airport you land at, the hotel."""
    var name: String
    var detail: String  # the hotel's address, the airport's code
    var lat: Float64
    var lon: Float64
    var placed: Bool
    var code: String  # the hotel's confirmation (for its card)
    var phone: String
    var directions: String  # the web's maps link


def stable_id(key: String) -> Int:
    """A web event id as the phone's item id: FNV-1a over its bytes, folded into 1000…999,999,999 (a resync finds the same
    stop by it; ids the phone gives its own stops start past them)."""
    var h: UInt64 = 0xCBF29CE484222325
    for b in key.as_bytes():
        h = (h ^ UInt64(b)) * 0x100000001B3
    return 1000 + Int(h % 999_999_000)


def iso_days(text: String) -> Int:
    """"2026-12-04" → days since 1970; -1 for anything else."""
    var parts = text.split("-")
    if len(parts) != 3:
        return -1
    try:
        return days_from_civil(Int(String(parts[0])), Int(String(parts[1])), Int(String(parts[2])))
    except:
        return -1


def kind_word(web: String) -> String:
    """A web kind as the phone's: flight, stay, ticket, food, see or plan."""
    if web == "flight" or web == "stay" or web == "food":
        return web
    if web == "tix":
        return "ticket"
    if web == "fun" or web == "outdoors" or web == "culture":
        return "see"
    return "plan"  # car, travel, anything new


struct Snapshot(Movable):
    var ok: Bool
    var error: String
    var version: Int
    var sample: Bool
    var origin: String  # the web's address, for links back
    var updated: String  # when the web made it (UTC, ISO)
    var trip_id: String  # the web's id of the trip ("" for the bundled sample): another id is another trip
    var title: String
    var dates: String
    var place: String
    var pc: UInt32  # the place's own colour (0: none)
    var days: List[SnapDay]
    var events: List[SnapEvent]
    var stay_name: String
    var now: Int  # minutes from day 0's midnight when the web made it (-1: not during the trip)
    var edit: Bool
    var notes: List[String]  # what the weather must say (MET's credit)
    var phase: String  # before | travel | during | after
    var countdown: String
    var headline: String
    var offset_min: Int  # the place's clock ahead of UTC
    var next_title: String
    var next_at_s: Int
    var airport: SnapSpot
    var hotel: SnapSpot
    var ride_url: String
    var ride_credit: String  # a ride credit the booking holds ("$40 ride credit ready"), "" when none (never claimed otherwise)
    var heads_up: List[SnapNote]
    var passes: List[SnapPass]
    var sos: List[SnapContact]
    var reminders: List[SnapReminder]
    var places: List[SnapPlace]
    var link_plan: String
    var link_sos: String

    def __init__(out self):
        self.ok = False
        self.error = "nothing read yet"
        self.version = 0
        self.sample = True
        self.origin = ""
        self.updated = ""
        self.trip_id = ""
        self.title = ""
        self.dates = ""
        self.place = ""
        self.pc = 0
        self.days = List[SnapDay]()
        self.events = List[SnapEvent]()
        self.stay_name = ""
        self.now = -1
        self.edit = False
        self.notes = List[String]()
        self.phase = ""
        self.countdown = ""
        self.headline = ""
        self.offset_min = 0
        self.next_title = ""
        self.next_at_s = 0
        self.airport = SnapSpot("", "", 0, 0, False, "", "", "")
        self.hotel = SnapSpot("", "", 0, 0, False, "", "", "")
        self.ride_url = ""
        self.ride_credit = ""
        self.heads_up = List[SnapNote]()
        self.passes = List[SnapPass]()
        self.sos = List[SnapContact]()
        self.reminders = List[SnapReminder]()
        self.places = List[SnapPlace]()
        self.link_plan = ""
        self.link_sos = ""

    @staticmethod
    def failed(why: String) -> Snapshot:
        var s = Snapshot()
        s.error = why
        return s^

    @staticmethod
    def parse(text: String) -> Snapshot:
        """The web's answer read; never raises (an unreadable or foreign answer: ok False and why)."""
        var j: Json
        try:
            j = Json.parse(text)
        except e:
            return Snapshot.failed("not JSON: " + String(e))
        var road = j.get(0, "journey")
        if road < 0:
            var why = j.text(j.get(0, "error"))
            return Snapshot.failed(why if why != "" else "no journey in the answer")
        var s = Snapshot()
        s.version = j.number(j.get(0, "version"))
        s.sample = j.flag(j.get(0, "sample"), True)
        s.origin = j.text(j.get(0, "origin"))
        s.updated = j.text(j.get(0, "updated"))
        s.trip_id = j.text(j.get(0, "trip_id"))
        s.title = j.text(j.get(road, "title"))
        s.dates = j.text(j.get(road, "dates"))
        s.place = j.text(j.get(road, "place"))
        s.pc = hex_rgba(j.text(j.get(road, "pc")), 0)
        s.now = j.number(j.get(road, "now"), -1)
        s.edit = j.flag(j.get(road, "edit"))
        var days = j.get(road, "days")
        for i in range(j.size(days)):
            var d = j.at(days, i)
            var sun = j.get(d, "sun")
            var wx = j.get(d, "wx")
            s.days.append(SnapDay(j.text(j.get(d, "label")), iso_days(j.text(j.get(d, "date"))),
                                  j.number(j.at(sun, 0), -1) if j.size(sun) == 2 else -1, j.number(j.at(sun, 1), -1) if j.size(sun) == 2 else -1,
                                  j.number(j.get(wx, "hi"), -999), j.number(j.get(wx, "lo"), -999), j.text(j.get(wx, "word")), j.text(j.get(wx, "cond")),
                                  j.flag(j.get(wx, "typical")), j.flag(j.get(wx, "sample")), j.text(j.get(wx, "label"))))
        var evs = j.get(road, "events")
        for i in range(j.size(evs)):
            var e = j.at(evs, i)
            var key = j.text(j.get(e, "id"))
            s.events.append(SnapEvent(key, stable_id(key), j.number(j.get(e, "day")), j.number(j.get(e, "start")), j.number(j.get(e, "end")),
                                      j.text(j.get(e, "title")), j.text(j.get(e, "kind")), j.flag(j.get(e, "locked")), j.text(j.get(e, "href")),
                                      j.text(j.get(e, "by")), j.text(j.get(e, "tag"))))
        s.stay_name = j.text(j.get(j.get(road, "stay"), "name"))
        var notes = j.get(road, "notes")
        for i in range(j.size(notes)):
            var t = j.text(j.at(j.at(notes, i), 0))
            if t != "" and not t.startswith("Typical "):
                s.notes.append(t)
        var day = j.get(0, "today")
        s.phase = j.text(j.get(day, "phase"))
        s.countdown = j.text(j.get(day, "countdown"))
        s.headline = j.text(j.get(day, "headline"))
        s.offset_min = j.number(j.get(day, "utc_offset_min"))
        var nxt = j.get(day, "next")
        s.next_title = j.text(j.get(nxt, "title"))
        s.next_at_s = j.number(j.get(nxt, "at_epoch_s"))
        var ap = j.get(day, "airport")
        if j.kind(j.get(ap, "lat")) >= 0 and j.real(j.get(ap, "lat"), 999) != 999:
            s.airport = SnapSpot(j.text(j.get(ap, "name")), j.text(j.get(ap, "code")), j.real(j.get(ap, "lat")), j.real(j.get(ap, "lon")), True, "", "", "")
        var ho = j.get(day, "hotel")
        if ho >= 0 and j.text(j.get(ho, "name")) != "":
            var placed = j.real(j.get(ho, "lat"), 999) != 999
            s.hotel = SnapSpot(j.text(j.get(ho, "name")), j.text(j.get(ho, "address")), j.real(j.get(ho, "lat")), j.real(j.get(ho, "lon")), placed,
                               j.text(j.get(ho, "code")), j.text(j.get(ho, "phone")), j.text(j.get(ho, "directions")))
        s.ride_url = j.text(j.get(j.get(day, "ride"), "url"))
        s.ride_credit = j.text(j.get(j.get(day, "ride"), "credit"))
        var hu = j.get(day, "heads_up")
        for i in range(j.size(hu)):
            var h = j.at(hu, i)
            s.heads_up.append(SnapNote(j.text(j.get(h, "kind")), j.number(j.get(h, "day")), j.text(j.get(h, "text")), j.text(j.get(h, "source"))))
        var ps = j.get(0, "passes")
        for i in range(j.size(ps)):
            var p = j.at(ps, i)
            var lines = List[String]()
            for k in range(j.size(j.get(p, "lines"))):
                lines.append(j.text(j.at(j.get(p, "lines"), k)))
            var placed = j.real(j.get(p, "lat"), 999) != 999
            s.passes.append(SnapPass(j.text(j.get(p, "kind")), j.text(j.get(p, "status")), j.text(j.get(p, "title")), lines^, j.text(j.get(p, "code_label")),
                                     j.text(j.get(p, "code")), j.flag(j.get(p, "sample")), j.text(j.get(p, "href")), j.text(j.get(p, "address")),
                                     j.real(j.get(p, "lat")), j.real(j.get(p, "lon")), placed, j.text(j.get(p, "tel")), j.text(j.get(p, "apple_wallet_url")),
                                     j.text(j.get(p, "google_wallet_url")), j.flag(j.get(p, "wallet_soon")), j.text(j.get(p, "block"))))
        var sos = j.get(0, "sos")
        for i in range(j.size(sos)):
            var c = j.at(sos, i)
            s.sos.append(SnapContact(j.text(j.get(c, "label")), j.text(j.get(c, "name")), j.text(j.get(c, "number")), j.text(j.get(c, "tel")), j.text(j.get(c, "note"))))
        var rs = j.get(0, "reminders")
        for i in range(j.size(rs)):
            var r = j.at(rs, i)
            s.reminders.append(SnapReminder(j.text(j.get(r, "id")), j.text(j.get(r, "title")), j.text(j.get(r, "body")), j.number(j.get(r, "at_epoch_s")), j.text(j.get(r, "kind"))))
        var pl = j.get(0, "places")
        for i in range(j.size(pl)):
            var at = j.at(pl, i)
            s.places.append(SnapPlace(stable_id(j.key(pl, i)), j.real(j.get(at, "lat")), j.real(j.get(at, "lon"))))
        var links = j.get(0, "links")
        s.link_plan = j.text(j.get(links, "plan"))
        s.link_sos = j.text(j.get(links, "sos"))
        if len(s.days) == 0:
            return Snapshot.failed("a trip with no days")
        s.ok = True
        s.error = ""
        return s^

    def start_day(self) -> Int:
        """The trip's first day (days since 1970)."""
        return self.days[0].date if len(self.days) > 0 else -1

    def journey(self, kind_names: List[String]) -> Journey:
        """The road as a Journey: days 1…n, each event an item (booked ones locked; ids stable_id of the web's), kinds by name
        into `kind_names` (the app's tones: "see", "food", "flight", "stay", "ticket", "plan"; the last when a name is missing)."""
        var items = List[JourneyItem]()
        for ref e in self.events:
            var start = min(max(e.start, 0), LAST_START)
            var minutes = min(max(e.end - e.start, 15), 24 * 60 - start)
            var note = e.tag if e.tag != "" else ("Booked · its page is on the web" if e.locked else ("Added by " + e.by if e.by != "" else String("")))
            var kind = len(kind_names) - 1
            var want = kind_word(e.kind)
            for k in range(len(kind_names)):
                if kind_names[k] == want:
                    kind = k
            items.append(JourneyItem(e.id, e.day + 1, start, minutes, e.title, note, kind, e.locked, False, False))
        var j = Journey(items^, self.start_day())
        j.trip = self.trip_id  # (saved with the plan: owns() knows the trip it belongs to)
        return j^

    def owns(self, plan: Journey) -> Bool:
        """A plan kept on the phone is this trip's: the same first day, and the trip id it was saved with (so a trip with nothing
        on the web yet keeps the stops added on the phone); a plan saved without one (an older file) needs at least one of the
        trip's events. A sample plan, or another trip's that starts the same day, is not."""
        if plan.start_day != self.start_day() or len(plan.items) == 0:
            return False
        if plan.trip != "":
            return plan.trip == self.trip_id.replace("|", "/").replace("\n", " ").replace("\r", " ")  # (as Journey.to_text saved it)
        for ref e in self.events:
            if plan.index_of(e.id) >= 0:
                return True
        return False

    def event(self, id: Int) -> Int:
        """The index of the event with this item id (-1: one the phone added)."""
        for k in range(len(self.events)):
            if self.events[k].id == id:
                return k
        return -1

    def link(self, path: String) -> String:
        """A web path as a link back ("/trip/booking?block=b-in" → "https://gitaway.me/trip/booking?block=b-in")."""
        if path.startswith("http"):
            return path
        return self.origin + path if path != "" else self.origin

    def place_of(self, id: Int) -> Tuple[Float64, Float64, Bool]:
        for ref p in self.places:
            if p.id == id:
                return (p.lat, p.lon, True)
        return (0.0, 0.0, False)

    def sun(self, day: Int) -> SunTimes:
        """Day `day` (1…n)'s sunrise and sunset as the web computed them; rise = set = -1 (kind normal, no band) when it had none."""
        if day < 1 or day > len(self.days) or self.days[day - 1].rise < 0:
            return SunTimes(-1, -1, -1, -1)
        ref d = self.days[day - 1]
        return SunTimes(d.rise, (d.rise + d.set) // 2, d.set, SUN_NORMAL)

    def has_sun(self, day: Int) -> Bool:
        return day >= 1 and day <= len(self.days) and self.days[day - 1].rise >= 0


def cookie_safe(base_url: String) -> Bool:
    """Whether the family's session cookie may go to `base_url`: over https, or plain http only to this machine (127.0.0.1,
    localhost, [::1]) or the Android emulator's name for it (10.0.2.2), where a local gitaway.me runs for checks. Never in the
    clear across a network: the cookie is the family's sign-in."""
    if base_url.startswith("https://"):
        return True
    if not base_url.startswith("http://"):
        return False
    var rest = String(base_url[byte=7:])
    var end = rest.byte_length()
    for k in range(rest.byte_length()):
        var c = Int(rest.as_bytes()[k])
        if c == ord("/") or c == ord("?") or c == ord("#"):
            end = k
            break
    var authority = String(rest[byte=0:end])  # (host[:port]; "user@host" names another host: refused)
    if authority.find("@").or_else(-1) >= 0:
        return False
    var hosts = materialize[LOCAL_HOSTS]()
    for ref h in hosts:
        if authority == h:
            return True
        if authority.startswith(h + ":") and authority.byte_length() > h.byte_length() + 1:
            var digits = True
            for k in range(h.byte_length() + 1, authority.byte_length()):
                var d = Int(authority.as_bytes()[k])
                digits = digits and d >= ord("0") and d <= ord("9")
            return digits
    return False


def companion_request(msg: Int, base_url: String, cookie: String = "") -> Request:
    """The read: GET <base>/api/companion, JSON, the family's session cookie when given and the address is safe for it
    (cookie_safe: otherwise the read goes without it and the web answers 401), 15 s at most."""
    var base = String(base_url[byte=0 : base_url.byte_length() - 1]) if base_url.endswith("/") else base_url
    var r = Request.get(msg, base + API_PATH).header("Accept", "application/json").timeout(15_000)
    if cookie != "" and cookie_safe(base):
        r = r^.header("Cookie", cookie)
    return r^


def save_snapshot(folder: String, text: String) -> Bool:
    """The web's answer kept whole (or not at all) in `folder`/snapshot.json (the folder made when it isn't there)."""
    _ = ensure_dir(folder)
    return write_text_atomic(folder + "/" + SNAPSHOT_FILE, text)


def load_snapshot(folder: String) -> String:
    return read_text(folder + "/" + SNAPSHOT_FILE)


def merge(saved: Journey, fresh: Journey, same_road: Bool) -> Journey:
    """After a resync: the saved plan as it was when the web's road hasn't changed (the phone's nudges kept); otherwise the
    web's road, with what the phone added and what it stamped visited carried over (by id)."""
    if same_road and len(saved.items) > 0:
        var keep = saved.copy()
        keep.start_day = fresh.start_day
        return keep^
    var out = fresh.copy()
    for ref it in saved.items:
        if it.added and out.index_of(it.id) < 0 and it.day <= out.days():
            out.items.append(it)
        elif it.visited and out.index_of(it.id) >= 0:
            out.items[out.index_of(it.id)].visited = True
    out.sort()
    return out^


@fieldwise_init
struct Nearness(Copyable, Movable, ImplicitlyCopyable):
    var near: Int  # NEAR_NONE, NEAR_AIRPORT, NEAR_HOTEL, NEAR_STOP, NEAR_FAR
    var distance_m: Float64  # to what it's near (the airport, the hotel, the next stop; the nearest place when far)
    var on_foot: Bool  # NEAR_STOP: within a comfortable walk


def proximity(fix: Fix, snap: Snapshot, plan: Journey, next_id: Int) -> Nearness:
    """Where you are against the trip, on the phone (nothing leaves it): the hotel first (within NEAR_HOTEL_M), then the
    airport you land at (NEAR_AIRPORT_M), then the next stop (if it has a place), else far from everything the trip names."""
    if not fix.ok:
        return Nearness(NEAR_NONE, 0, False)
    if snap.hotel.placed:
        var m = metres(fix.lat, fix.lon, snap.hotel.lat, snap.hotel.lon)
        if m <= NEAR_HOTEL_M:
            return Nearness(NEAR_HOTEL, m, True)
    if snap.airport.placed:
        var m = metres(fix.lat, fix.lon, snap.airport.lat, snap.airport.lon)
        if m <= NEAR_AIRPORT_M:
            return Nearness(NEAR_AIRPORT, m, False)
    var nearest = 1e300
    for ref p in snap.places:
        nearest = min(nearest, metres(fix.lat, fix.lon, p.lat, p.lon))
    if snap.hotel.placed:
        nearest = min(nearest, metres(fix.lat, fix.lon, snap.hotel.lat, snap.hotel.lon))
    var k = plan.index_of(next_id)
    var at = snap.place_of(next_id)
    if k >= 0 and at[2]:
        var m = metres(fix.lat, fix.lon, at[0], at[1])
        if nearest <= NEAR_TRIP_M:
            return Nearness(NEAR_STOP, m, walkable(m))
    if nearest <= NEAR_TRIP_M:
        return Nearness(NEAR_STOP, nearest, walkable(nearest))
    return Nearness(NEAR_FAR, nearest if nearest < 1e299 else 0.0, False)
