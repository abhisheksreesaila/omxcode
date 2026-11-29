# mojoui.journey: a trip's days as something you plan with a thumb (goal 90 M1J). Generic: any day planner (a trip, a
# conference, a wedding) keeps a Journey of JourneyItems and draws a day with a JourneyStrip.
#
#   Journey: items in (day, start) order. Booked items (a flight, a hotel's check-in) are `locked`: they never move.
#     nudge(k, 15)          a planned item 15 minutes later (snapped to 15, kept in time order); NUDGE_LOCKED for a booking
#     quick_add(day, "Coffee break", "", kind, 30, after=now)  into the day's first open gap at or after `after`
#     stamp(k)              visited; day_items(day) its items' indices in time order; to_text() / from_text() a round trip
#   JourneyStrip: one day on a Canvas, top to bottom: the sky (night, dawn, day and dusk from sunrise and sunset, the sun's
#     arc, the hourly temperatures, a rain curtain over the hours the forecast says rain), then the road (hour ticks, each
#     item a pin in its kind's colour on a bar as long as it lasts, a lock on bookings, a tick on what's visited; the
#     selected one raised with its time and name). hit_test(x, y, w, h) → (item, minute snapped to 15) for a tap.
#
#   var strip = JourneyStrip(day_items, tones, sun_times(...))
#   strip.weather(temps24, rain24); strip.select(id); strip.now(minute)
#   draw():  strip.draw(surface, font, palette, inks)          gesture TAP:  var hit = strip.hit_test(e.x, e.y, w, h)
#
# Times are minutes after local midnight; a day is 00:00…23:45 (an item never crosses midnight).

from mojoui.canvas import Surface
from mojoui.draw import rect, line, circle, with_alpha, round_corners
from mojoui.text import Font, MEDIUM, REGULAR, LEFT, CENTRE, RIGHT
from mojoui.theme import Palette, mix, luminance
from mojoui.sun import SunTimes, SUN_NORMAL, SUN_POLAR_NIGHT, SUN_MIDNIGHT_SUN, clock_text, civil_from_days, date_label, weekday_name
from mojoui.clock import wall_seconds

comptime SNAP = 15  # minutes: a nudge and a quick add land on quarter hours
comptime LAST_START = 23 * 60 + 45
comptime NUDGE_OK = 0
comptime NUDGE_LOCKED = 1  # a booking: its time is the booking's
comptime NUDGE_EDGE = 2  # it would leave the day
comptime NUDGE_NONE = 3  # no such item
comptime NUDGE_CLASH = 4  # it would sit on a booking (a flight, a check-in): bookings keep their time


@fieldwise_init
struct TripClock(Copyable, Movable, ImplicitlyCopyable):
    """A trip's calendar (goal 90): its day 1 (days since 1970) and its clock's offset from UTC (minutes), so "now" and
    "which day" are the place's, not the phone's (wall_seconds: $MOJOUI_NOW pins it in checks)."""

    var start_day: Int
    var offset_min: Int

    def local_seconds(self) -> Int:
        return Int(wall_seconds()) + self.offset_min * 60

    def now_min(self) -> Int:
        """Minutes after the place's midnight."""
        return (self.local_seconds() % 86400) // 60

    def today(self, days: Int) -> Int:
        """Which of a `days`-day trip's days it is now: 1…days; 0 before it, days + 1 after."""
        return min(max(self.local_seconds() // 86400 - self.start_day + 1, 0), days + 1)

    def date(self, day: Int) -> Tuple[Int, Int, Int]:
        return civil_from_days(self.start_day + day - 1)

    def label(self, day: Int) -> String:
        """Day `day` as "Fri 4 Dec"."""
        return date_label(self.start_day + day - 1)

    def weekday(self, day: Int) -> String:
        return weekday_name(self.start_day + day - 1)


def snap15(minutes: Int) -> Int:
    """The nearest quarter hour (ties up)."""
    return ((minutes + SNAP // 2) // SNAP) * SNAP if minutes >= 0 else -(((-minutes) + SNAP // 2) // SNAP) * SNAP


def snap15_up(minutes: Int) -> Int:
    """The first quarter hour at or after `minutes`."""
    return ((minutes + SNAP - 1) // SNAP) * SNAP if minutes >= 0 else 0


@fieldwise_init
struct JourneyItem(Copyable, Movable, ImplicitlyCopyable):
    var id: Int  # stable (what's saved refers to it)
    var day: Int  # 1…n
    var start: Int  # minutes after midnight
    var minutes: Int  # how long
    var title: String
    var note: String
    var kind: Int  # the app's kind (an index into the tones a JourneyStrip draws with)
    var locked: Bool  # booked: it doesn't move
    var visited: Bool
    var added: Bool  # added on the phone (quick add)

    def end(self) -> Int:
        return self.start + self.minutes


def _before(a: JourneyItem, b: JourneyItem) -> Bool:
    if a.day != b.day:
        return a.day < b.day
    if a.start != b.start:
        return a.start < b.start
    return a.id < b.id


def _clean(text: String) -> String:
    """A field for the saved line: no separators, no line breaks."""
    return text.replace("|", "/").replace("\n", " ").replace("\r", " ")


struct Journey(Copyable, Movable):
    var items: List[JourneyItem]
    var start_day: Int  # the trip's day 1 as days since 1970 (-1: not said): saved with it, so day numbers keep their dates

    def __init__(out self):
        self.items = List[JourneyItem]()
        self.start_day = -1

    def __init__(out self, var items: List[JourneyItem], start_day: Int = -1):
        self.items = items^
        self.start_day = start_day
        self.sort()

    def sort(mut self):
        """(day, start, id) order: a stable insertion sort (a day holds a handful of items)."""
        for i in range(1, len(self.items)):
            var cur = self.items[i].copy()
            var j = i
            while j > 0 and _before(cur, self.items[j - 1]):
                self.items[j] = self.items[j - 1].copy()
                j -= 1
            self.items[j] = cur^

    def index_of(self, id: Int) -> Int:
        for k in range(len(self.items)):
            if self.items[k].id == id:
                return k
        return -1

    def days(self) -> Int:
        var n = 0
        for ref it in self.items:
            n = max(n, it.day)
        return n

    def day_items(self, day: Int) -> List[Int]:
        var out = List[Int]()
        for k in range(len(self.items)):
            if self.items[k].day == day:
                out.append(k)
        return out^

    def nudge(mut self, k: Int, delta: Int) -> Int:
        """Item k `delta` minutes later (earlier when negative), snapped to a quarter hour and re-sorted: NUDGE_OK, or why
        not (NUDGE_LOCKED: a booking; NUDGE_EDGE: it would start before 00:00 or after 23:45, or end past midnight)."""
        if k < 0 or k >= len(self.items):
            return NUDGE_NONE
        if self.items[k].locked:
            return NUDGE_LOCKED
        var start = snap15(self.items[k].start + delta)
        if start < 0 or start > LAST_START or start + self.items[k].minutes > 24 * 60:
            return NUDGE_EDGE
        for ref other in self.items:  # (planned stops may overlap each other, the person's call; never a booking)
            if other.locked and other.day == self.items[k].day and other.id != self.items[k].id and start < other.end() and other.start < start + self.items[k].minutes:
                return NUDGE_CLASH
        self.items[k].start = start
        self.sort()
        return NUDGE_OK

    def next_open(self, day: Int, minute: Int) -> Int:
        """What's next at `minute` on trip day `day`: the first planned (not booked) item not yet visited that hasn't ended
        by then, that day or a later one; -1 when everything is done."""
        for k in range(len(self.items)):
            ref it = self.items[k]
            if it.locked or it.visited or it.day < day or (it.day == day and it.end() < minute):
                continue
            return k
        return -1

    def stamp(mut self, k: Int, visited: Bool = True):
        if 0 <= k < len(self.items):
            self.items[k].visited = visited

    def free(self, day: Int, start: Int, minutes: Int) -> Bool:
        """No item of `day` overlaps [start, start + minutes)."""
        for ref it in self.items:
            if it.day == day and start < it.end() and it.start < start + minutes:
                return False
        return True

    def gap(self, day: Int, minutes: Int, after: Int, latest: Int = LAST_START) -> Int:
        """The first quarter-hour start at or after `after` where `minutes` fit on `day` without overlapping anything,
        starting no later than `latest` and ending by midnight; -1 when there's none."""
        var t = snap15_up(max(after, 0))
        while t <= min(latest, LAST_START) and t + minutes <= 24 * 60:
            if self.free(day, t, minutes):
                return t
            var bumped = t + SNAP  # (jump past whatever is in the way)
            for ref it in self.items:
                if it.day == day and t < it.end() and it.start < t + minutes:
                    bumped = max(bumped, snap15_up(it.end()))
            t = bumped
        return -1

    def next_id(self) -> Int:
        var n = 100  # (added items from 100 on: the sample's own ids stay small)
        for ref it in self.items:
            n = max(n, it.id + 1)
        return n

    def quick_add(mut self, day: Int, title: String, note: String, kind: Int, minutes: Int, after: Int, latest: Int = LAST_START) -> Int:
        """A new item in the day's first open gap at or after `after`; its id, or -1 when the day has no room."""
        var t = self.gap(day, minutes, after, latest)
        if t < 0:
            return -1
        var id = self.next_id()
        self.items.append(JourneyItem(id, day, t, minutes, title, note, kind, False, False, True))
        self.sort()
        return id

    def count(self, locked: Bool = False, visited: Bool = False, added: Bool = False) -> Int:
        """How many items are booked (locked=True), visited, or added on the phone; with no flag, the planned stops (not booked)."""
        var n = 0
        for ref it in self.items:
            if (locked and it.locked) or (visited and it.visited) or (added and it.added) or (not locked and not visited and not added and not it.locked):
                n += 1
        return n

    def moved_from(self, base: Journey) -> Int:
        """How many of `base`'s items start at another time here (retimed on the phone)."""
        var n = 0
        for ref it in self.items:
            var k = base.index_of(it.id)
            if k >= 0 and base.items[k].start != it.start:
                n += 1
        return n

    def to_text(self) -> String:
        """One line per item: `item|id|day|start|minutes|kind|locked|visited|added|title|note` under a `journey 1` line,
        the trip's first day as `start|<days since 1970>`, and an `end|<items>` line last (from_text refuses a file without
        it, or with another count: a half-written file never replaces a whole plan)."""
        var out = String("journey 1\n")
        if self.start_day >= 0:
            out += "start|" + String(self.start_day) + "\n"
        for ref it in self.items:
            out += ("item|" + String(it.id) + "|" + String(it.day) + "|" + String(it.start) + "|" + String(it.minutes) + "|" + String(it.kind)
                    + "|" + ("1" if it.locked else "0") + "|" + ("1" if it.visited else "0") + "|" + ("1" if it.added else "0")
                    + "|" + _clean(it.title) + "|" + _clean(it.note) + "\n")
        out += "end|" + String(len(self.items)) + "\n"
        return out^

    @staticmethod
    def from_text(text: String) -> Journey:
        """The items to_text() wrote, and its first day; an empty Journey for anything else, a file without its end line or
        one whose item count doesn't match it (cut short), or one with a line that doesn't read."""
        var j = Journey()
        if not text.startswith("journey 1"):
            return j^
        var ended = -1
        for raw in text.split("\n"):
            var parts = String(raw).split("|")
            if len(parts) == 2 and String(parts[0]) == "start":
                try:
                    j.start_day = Int(String(parts[1]))
                except:
                    return Journey()
                continue
            if len(parts) == 2 and String(parts[0]) == "end":
                try:
                    ended = Int(String(parts[1]))
                except:
                    return Journey()
                continue
            if len(parts) != 11 or String(parts[0]) != "item":
                continue
            try:
                var it = JourneyItem(Int(String(parts[1])), Int(String(parts[2])), Int(String(parts[3])), Int(String(parts[4])),
                                     String(parts[9]), String(parts[10]), Int(String(parts[5])), String(parts[6]) == "1",
                                     String(parts[7]) == "1", String(parts[8]) == "1")
                if it.day >= 1 and 0 <= it.start <= LAST_START and it.minutes > 0 and it.start + it.minutes <= 24 * 60:
                    j.items.append(it)
                else:
                    return Journey()
            except:
                return Journey()
        if ended != len(j.items):
            return Journey()
        j.sort()
        return j^


# ---- the strip: one day on a Canvas ----

@fieldwise_init
struct JourneyInks(Copyable, Movable):
    """The strip's colours (a theme's; from_palette() when it has none): the sky by night, at dawn or dusk and by day, the
    sun, the rain curtain, the road and its ticks, now."""

    var night: UInt32
    var dawn: UInt32
    var day: UInt32
    var sun: UInt32
    var rain: UInt32
    var road: UInt32
    var tick: UInt32
    var now: UInt32

    @staticmethod
    def from_palette(p: Palette) -> JourneyInks:
        return JourneyInks(mix(p.ink, p.accent, 0.3), mix(p.card, p.warn, 0.35), mix(p.card, p.accent, 0.10), p.warn,
                           mix(p.card, p.accent, 0.5), p.line_strong, p.ink3, p.bad)


comptime SKY_TOP = 0.0  # points, from the strip's top
comptime SKY_H = 74.0
comptime ROAD_Y = 116.0
comptime PIN_R = 10.0
comptime PIN_HIT = 22.0  # a pin's touch target: within this of where it's drawn (a 44 pt target)
comptime TWILIGHT = 40  # minutes either side of sunrise and sunset drawn as dawn and dusk


struct JourneyStrip(Copyable, Movable):
    var items: List[JourneyItem]  # one day's, in time order
    var tones: List[UInt32]  # a colour per kind
    var sun: SunTimes
    var temps: List[Float64]  # hourly (24) or none
    var rain: List[Int]  # hourly precipitation probability, % (24) or none
    var selected: Int  # an item's id (-1: none)
    var now_min: Int  # -1: not today

    def __init__(out self, var items: List[JourneyItem], var tones: List[UInt32], sun: SunTimes):
        self.items = items^
        self.tones = tones^
        self.sun = sun
        self.temps = List[Float64]()
        self.rain = List[Int]()
        self.selected = -1
        self.now_min = -1

    def weather(mut self, var temps: List[Float64], var rain: List[Int]):
        self.temps = temps^
        self.rain = rain^

    def select(mut self, id: Int):
        self.selected = id

    def now(mut self, minute: Int):
        self.now_min = minute

    def hours(self) -> Tuple[Int, Int]:
        """The hours the strip spans: from an hour before the first thing (sunrise or an item) to an hour after the last,
        at least 06:00–22:00's sixteen hours' worth of room, within the day."""
        var lo = 7 * 60
        var hi = 21 * 60
        if self.sun.kind == SUN_NORMAL:
            lo = min(lo, self.sun.rise_min)
            hi = max(hi, self.sun.set_min)
        for ref it in self.items:
            lo = min(lo, it.start)
            hi = max(hi, it.end())
        var h0 = max(lo // 60 - 1, 0)
        var h1 = min((hi + 59) // 60 + 1, 24)
        while h1 - h0 < 12:
            if h0 > 0:
                h0 -= 1
            if h1 - h0 < 12 and h1 < 24:
                h1 += 1
        return (h0, h1)

    def x_of(self, minute: Int, w: Float64) -> Float64:
        var hh = self.hours()
        var x0 = 14.0
        var x1 = w - 14.0
        return x0 + (x1 - x0) * Float64(minute - hh[0] * 60) / Float64((hh[1] - hh[0]) * 60)

    def minute_at(self, x: Float64, w: Float64) -> Int:
        var hh = self.hours()
        var x0 = 14.0
        var x1 = w - 14.0
        var m = Float64(hh[0] * 60) + (x - x0) / max(x1 - x0, 1.0) * Float64((hh[1] - hh[0]) * 60)
        return min(max(snap15(Int(m)), hh[0] * 60), min(hh[1] * 60, LAST_START))

    def pins(self, w: Float64) -> List[Tuple[Float64, Float64]]:
        """Where each item's pin is drawn (points): on the road at its start, lifted a row (or two) when it would
        cover the one before it, so every pin can be seen and tapped."""
        var out = List[Tuple[Float64, Float64]]()
        var last_x = List[Float64](length=3, fill=-1e9)
        for ref it in self.items:
            var x = self.x_of(it.start, w)
            var row = 0
            while row < 2 and x - last_x[row] < 2 * PIN_R + 4:
                row += 1
            last_x[row] = x
            out.append((x, ROAD_Y - Float64(row) * 26.0))
        return out^

    def hit_test(self, x: Float64, y: Float64, w: Float64, h: Float64) -> Tuple[Int, Int]:
        """A tap at (x, y) points: (the item whose pin it's on, the minute under it snapped to 15); (-1, minute) on the
        road away from any pin (a place to add something); (-1, -1) in the sky."""
        var best = -1
        var best_d = PIN_HIT * PIN_HIT
        var ps = self.pins(w)
        for k in range(len(ps)):
            var d = (ps[k][0] - x) ** 2 + (ps[k][1] - y) ** 2
            if d <= best_d:
                best_d = d
                best = k
        if best >= 0:
            return (best, self.items[best].start)
        if y < SKY_TOP + SKY_H:
            return (-1, -1)
        return (-1, self.minute_at(x, w))

    def sky_at(self, minute: Int, inks: JourneyInks) -> UInt32:
        if self.sun.kind == SUN_POLAR_NIGHT:
            return inks.night
        if self.sun.kind == SUN_MIDNIGHT_SUN:
            return inks.day
        var r = self.sun.rise_min
        var s = self.sun.set_min
        if minute <= r - TWILIGHT or minute >= s + TWILIGHT:
            return inks.night
        if minute < r:
            return mix(inks.night, inks.dawn, Float64(minute - (r - TWILIGHT)) / Float64(TWILIGHT))
        if minute < r + TWILIGHT:
            return mix(inks.dawn, inks.day, Float64(minute - r) / Float64(TWILIGHT))
        if minute <= s - TWILIGHT:
            return inks.day
        if minute < s:
            return mix(inks.day, inks.dawn, Float64(minute - (s - TWILIGHT)) / Float64(TWILIGHT))
        return mix(inks.dawn, inks.night, Float64(minute - s) / Float64(TWILIGHT))

    def tone(self, kind: Int) -> UInt32:
        return self.tones[kind] if 0 <= kind < len(self.tones) else (self.tones[0] if len(self.tones) > 0 else UInt32(0xFF888888))

    def draw(self, mut s: Surface, font: Font, pal: Palette, inks: JourneyInks):
        var k = s.scale
        var w = s.points_width()
        var hh = self.hours()
        s.fill(pal.card)
        # the sky: a column at a time, its colour the hour's light
        var sx0 = 0.0
        var sx1 = w
        var col = Int(sx0 * k)
        while col < Int(sx1 * k):
            var m = self.minute_at_raw(Float64(col) / k, w)
            rect(s, Float64(col), SKY_TOP * k, 1.0, SKY_H * k, self.sky_at(m, inks))
            col += 1
        round_corners(s, 14 * k, pal.card, 0, SKY_TOP * k, w * k, SKY_H * k)
        # the rain curtain over the hours that bring it
        var h = hh[0]
        var said_rain = False
        while h < hh[1]:
            if h < len(self.rain) and self.rain[h] >= 50:
                var a = self.x_of(h * 60, w)
                var b = self.x_of((h + 1) * 60, w)
                rect(s, a * k, (SKY_TOP + 2) * k, (b - a) * k, (SKY_H - 4) * k, with_alpha(inks.rain, 0.30))
                var yy = SKY_TOP + 10
                while yy < SKY_TOP + SKY_H - 10:
                    var xx = a + 3
                    while xx < b - 2:
                        line(s, xx * k, yy * k, (xx - 2.5) * k, (yy + 6) * k, 1.2 * k, with_alpha(inks.rain, 0.85))
                        xx += 7
                    yy += 13
                if not said_rain:
                    said_rain = True
                    font.draw(s, "Rain " + String(self.rain[h]) + "%", (a + 4) * k, (SKY_TOP + SKY_H - 8) * k, 11 * k, _on(inks.rain, pal), MEDIUM, LEFT)
            h += 1
        # the sun's arc between sunrise and sunset, the sun where it is now (or at noon on another day)
        if self.sun.kind == SUN_NORMAL:
            var ra = self.x_of(self.sun.rise_min, w)
            var sa = self.x_of(self.sun.set_min, w)
            var base = SKY_TOP + SKY_H - 10
            var top = SKY_TOP + 16
            var px = ra
            var py = base
            var steps = 40
            for i in range(1, steps + 1):
                var t = Float64(i) / Float64(steps)
                var qx = ra + (sa - ra) * t
                var qy = base - (base - top) * 4 * t * (1 - t)
                line(s, px * k, py * k, qx * k, qy * k, 1.5 * k, with_alpha(inks.sun, 0.55))
                px = qx
                py = qy
            var at = self.now_min if self.now_min >= self.sun.rise_min and self.now_min <= self.sun.set_min else self.sun.noon_min
            var t2 = Float64(at - self.sun.rise_min) / Float64(max(self.sun.set_min - self.sun.rise_min, 1))
            var sunx = ra + (sa - ra) * t2
            var suny = base - (base - top) * 4 * t2 * (1 - t2)
            circle(s, sunx * k, suny * k, 9 * k, with_alpha(inks.sun, 0.25))
            circle(s, sunx * k, suny * k, 5.5 * k, inks.sun)
            var rise_ink = _on(self.sky_at(self.sun.rise_min, inks), pal)
            font.draw(s, "Sunrise " + clock_text(self.sun.rise_min), max(ra - 2, 8) * k, (SKY_TOP + 15) * k, 10.5 * k, rise_ink, MEDIUM, LEFT if ra < w / 3 else CENTRE)
            font.draw(s, "Sunset " + clock_text(self.sun.set_min), min(sa + 2, w - 8) * k, (SKY_TOP + 15) * k, 10.5 * k, _on(self.sky_at(self.sun.set_min, inks), pal), MEDIUM, RIGHT if sa > 2 * w / 3 else CENTRE)
        elif self.sun.kind == SUN_POLAR_NIGHT:
            font.draw(s, "Polar night: no sunrise", 12 * k, (SKY_TOP + 18) * k, 11 * k, _on(inks.night, pal), MEDIUM, LEFT)
        else:
            font.draw(s, "Midnight sun: no sunset", 12 * k, (SKY_TOP + 18) * k, 11 * k, _on(inks.day, pal), MEDIUM, LEFT)
        # the hourly temperatures, every two or three hours
        if len(self.temps) >= 24:
            var every = 3 if (hh[1] - hh[0]) > 14 else 2
            var hr = ((hh[0] + every - 1) // every) * every
            while hr < hh[1]:
                var x = self.x_of(hr * 60, w)
                if x > 26 and x < w - 26:
                    var label = String(Int(self.temps[hr] + (0.5 if self.temps[hr] >= 0 else -0.5))) + "°"
                    font.draw(s, label, x * k, (SKY_TOP + 44) * k, 12 * k, _on(self.sky_at(hr * 60, inks), pal), MEDIUM, CENTRE)
                hr += every
        # the road: its line, the hour ticks under it
        var rx0 = self.x_of(hh[0] * 60, w)
        var rx1 = self.x_of(hh[1] * 60, w)
        line(s, rx0 * k, ROAD_Y * k, rx1 * k, ROAD_Y * k, 6 * k, inks.road)
        var hr2 = hh[0]
        while hr2 <= hh[1]:
            var x = self.x_of(hr2 * 60, w)
            line(s, x * k, (ROAD_Y + 6) * k, x * k, (ROAD_Y + (11.0 if hr2 % 2 == 0 else 8.0)) * k, 1 * k, inks.tick)
            if hr2 % 2 == 0 and hr2 < 24 and x > 10 and x < w - 10:
                font.draw(s, ("0" if hr2 < 10 else "") + String(hr2), x * k, (ROAD_Y + 25) * k, 10.5 * k, pal.ink3, REGULAR, CENTRE)
            hr2 += 1
        # each item: its length as a bar on the road, then its pin (lifted rows hang from a stem)
        var ps = self.pins(w)
        for i in range(len(self.items)):
            ref it = self.items[i]
            var a = self.x_of(it.start, w)
            var b = self.x_of(it.end(), w)
            rect(s, a * k, (ROAD_Y - 3) * k, max(b - a, 4.0) * k, 6 * k, with_alpha(self.tone(it.kind), 0.45), 3 * k)
        if self.now_min >= hh[0] * 60 and self.now_min <= hh[1] * 60:
            var nx = self.x_of(self.now_min, w)
            line(s, nx * k, (SKY_TOP + 4) * k, nx * k, (ROAD_Y + 12) * k, 1.5 * k, inks.now)
            circle(s, nx * k, (ROAD_Y + 12) * k, 3 * k, inks.now)
        var sel = -1
        for i in range(len(self.items)):
            if self.items[i].id == self.selected:
                sel = i
                continue
            self.pin(s, font, pal, self.items[i], ps[i][0], ps[i][1], False)
        if sel >= 0:
            self.pin(s, font, pal, self.items[sel], ps[sel][0], ps[sel][1], True)
            ref it = self.items[sel]
            var label = clock_text(it.start) + " · " + it.title
            var size = 11.5
            var tw = font.measure(label, size * k, MEDIUM) / k
            var bx = min(max(ps[sel][0] - tw / 2 - 9, 4.0), w - tw - 22)
            var by = ROAD_Y + 15  # (below the road, over the hour numbers: never over a lifted pin)
            rect(s, bx * k, by * k, (tw + 18) * k, 20 * k, pal.ink, 10 * k)
            font.draw(s, label, (bx + 9) * k, (by + 14) * k, size * k, pal.card, MEDIUM, LEFT)

    def minute_at_raw(self, x: Float64, w: Float64) -> Int:
        var hh = self.hours()
        var x0 = 14.0
        var x1 = w - 14.0
        return Int(Float64(hh[0] * 60) + (x - x0) / max(x1 - x0, 1.0) * Float64((hh[1] - hh[0]) * 60))

    def pin(self, mut s: Surface, font: Font, pal: Palette, it: JourneyItem, x: Float64, y: Float64, chosen: Bool):
        var k = s.scale
        var c = self.tone(it.kind)
        if y < ROAD_Y - 1:  # a lifted pin hangs from a stem to its place on the road
            line(s, x * k, (y + PIN_R) * k, x * k, (ROAD_Y - 3) * k, 1.5 * k, with_alpha(c, 0.7))
        var r = PIN_R + (3.0 if chosen else 0.0)
        if chosen:
            circle(s, x * k, y * k, (r + 7) * k, with_alpha(c, 0.22))
        if it.locked:  # a booking: a rounded square with a padlock
            rect(s, (x - r - 2) * k, (y - r - 2) * k, (2 * r + 4) * k, (2 * r + 4) * k, pal.card, 7 * k)
            rect(s, (x - r) * k, (y - r) * k, 2 * r * k, 2 * r * k, c, 5 * k)
            _padlock(s, x, y, k, pal.card)
            return
        circle(s, x * k, y * k, (r + 2) * k, pal.card)
        if it.visited:
            circle(s, x * k, y * k, r * k, c)
            line(s, (x - 4.5) * k, y * k, (x - 1.2) * k, (y + 3.5) * k, 2.2 * k, pal.card)
            line(s, (x - 1.2) * k, (y + 3.5) * k, (x + 5) * k, (y - 3.5) * k, 2.2 * k, pal.card)
        else:
            circle(s, x * k, y * k, r * k, c)
            circle(s, x * k, y * k, (r - 3.5) * k, pal.card)
            circle(s, x * k, y * k, 2.5 * k, c)


def _on(bg: UInt32, pal: Palette) -> UInt32:
    """Words that read on `bg`: white on a dark one, near-black (#1D1D1F) on a light one."""
    return UInt32(0xFFFFFFFF) if luminance(bg) < 0.5 else UInt32(0xFF1F1D1D)


def _padlock(mut s: Surface, x: Float64, y: Float64, k: Float64, ink: UInt32):
    rect(s, (x - 4.5) * k, (y - 1) * k, 9 * k, 7 * k, ink, 1.5 * k)
    line(s, (x - 3) * k, (y - 1) * k, (x - 3) * k, (y - 4) * k, 1.6 * k, ink)
    line(s, (x + 3) * k, (y - 1) * k, (x + 3) * k, (y - 4) * k, 1.6 * k, ink)
    line(s, (x - 3) * k, (y - 4.2) * k, (x + 3) * k, (y - 4.2) * k, 1.6 * k, ink)
