# mojoui.location (goal 89): where the phone is, asked from update() like any other system ask (mojoui.systemask), and the
# few geo helpers a companion app needs to say it honestly: how far, how long a walk, which stop is nearest.
#
#   var sys = SystemAsks()                       in the app; App.asks() returns sys.take()
#   sys.locate(LOCATED)                          → once: Event(LOCATED, text="38.713900,-9.133500,12.0", number=1)
#                                                  or Event(LOCATED, text=why, number=0, error=why)
#   var fix = Fix.from_event(e)                  # fix.ok, fix.lat, fix.lon, fix.accuracy_m, fix.error
#   metres(lat1, lon1, lat2, lon2)               # on the ground (haversine, the mean earth radius)
#   walk_minutes(m)                              # a city walk: 4.8 km/h along streets that wind 25 % beyond the line
#   distance_text(m)                             # "350 m · 6 min walk", "1.8 km · 28 min walk", "7.7 km away", "1,850 km away"
#                                                  (a walk only within WALK_MAX_MIN minutes: no one walks 2 hours to a stop, goal 92)
#   nearest(lats, lons, lat, lon)                # the index of the nearest point (-1: none)
#
# Who answers (D-9203, D-9204):
# - MOJOUI_TEST_LOCATION="lat,lon[,accuracy_m]": the Runtime itself, on every host, before any host sees the ask (no
#   permission dialog, the same fix everywhere: checks and headless runs).
# - iPhone and the iOS Simulator: CLLocationManager (when-in-use authorization, one requestLocation; the Simulator's fix is
#   `xcrun simctl location <device> set lat,lon`).
# - Android: LocationManager (the permission asked at run time when not granted; GPS, then network, then last known; the
#   emulator's fix is `adb emu geo fix <lon> <lat>`).
# - The web: the browser's navigator.geolocation, answered back to the app.
# - GTK: no location service here (GeoClue is out of scope): it answers why.

from std.math import sin, cos, sqrt, asin, pi
from std.os import getenv

comptime EARTH_M = 6371008.8  # mean earth radius (IUGG), as mojoui.geo's
comptime WALK_M_PER_MIN = 80.0  # 4.8 km/h
comptime STREET_DETOUR = 1.25  # streets wind: a walk is about a quarter longer than the straight line
comptime WALK_MAX_MIN = 30  # (goal 92) beyond a half-hour walk, say how far it is, not "121 min walk"
comptime TEST_ENV = "MOJOUI_TEST_LOCATION"


@fieldwise_init
struct Fix(Copyable, Movable, ImplicitlyCopyable):
    """One answer to sys.locate: a position (degrees) and how sure it is (metres, the radius of 68 % confidence), or why
    there's none."""

    var ok: Bool
    var lat: Float64
    var lon: Float64
    var accuracy_m: Float64
    var error: String

    @staticmethod
    def at(lat: Float64, lon: Float64, accuracy_m: Float64 = 0) -> Fix:
        return Fix(True, lat, lon, accuracy_m, "")

    @staticmethod
    def failed(why: String) -> Fix:
        return Fix(False, 0, 0, 0, why)

    @staticmethod
    def parse(text: String) -> Fix:
        """"lat,lon[,accuracy_m]" (the event's text and MOJOUI_TEST_LOCATION's form): degrees in range, accuracy ≥ 0."""
        var parts = text.split(",")
        if len(parts) < 2 or len(parts) > 3:
            return Fix.failed("not lat,lon[,accuracy]: " + text)
        var nums = List[Float64]()
        for p in parts:
            var s = String(String(p).strip())
            if not _is_number(s):
                return Fix.failed("not a number: " + s)
            try:
                nums.append(atof(s))
            except:
                return Fix.failed("not a number: " + s)
        if nums[0] < -90 or nums[0] > 90 or nums[1] < -180 or nums[1] > 180:
            return Fix.failed("out of range: " + text)
        var acc = nums[2] if len(nums) == 3 else 0.0
        if acc < 0:
            return Fix.failed("a negative accuracy: " + text)
        return Fix.at(nums[0], nums[1], acc)

    @staticmethod
    def from_event(text: String, number: Int) -> Fix:
        """The fix an answer carries (number 1: text is the fix; else text is why not)."""
        if number != 1:
            return Fix.failed(text if text != "" else String("no location"))
        return Fix.parse(text)

    def text(self) -> String:
        """The wire form hosts answer with: "lat,lon,accuracy" (6 and 1 decimals: ~0.1 m)."""
        return decimals(self.lat, 6) + "," + decimals(self.lon, 6) + "," + decimals(self.accuracy_m, 1)


def _is_number(s: String) -> Bool:
    """A plain decimal: an optional sign, digits with at most one point (atof accepts more than a fix should)."""
    var digits = 0
    var points = 0
    var i = 0
    for b in s.as_bytes():
        var c = Int(b)
        if (c == 45 or c == 43) and i == 0:
            pass
        elif c == 46:
            points += 1
        elif c >= 48 and c <= 57:
            digits += 1
        else:
            return False
        i += 1
    return digits > 0 and points <= 1


def test_fix() -> String:
    """MOJOUI_TEST_LOCATION as an answer's text, or "" when unset (the Runtime answers sys.locate with it)."""
    return getenv(TEST_ENV, "")


def decimals(x: Float64, places: Int) -> String:
    """x with exactly `places` decimals, no grouping ("-9.133500")."""
    var scale = 10**places
    var n = Int(abs(x) * Float64(scale) + 0.5)
    var sign = String("-") if x < 0 and n != 0 else String("")
    if places == 0:
        return sign + String(n)
    var frac = String(n % scale)
    while frac.byte_length() < places:
        var frac_new = "0" + frac
        frac = frac_new^
    return sign + String(n // scale) + "." + frac


def grouped(n: Int) -> String:
    """1850 → "1,850"."""
    var s = String(abs(n))
    var out = String("")
    var k = s.byte_length()
    for i in range(k):
        if i > 0 and (k - i) % 3 == 0:
            out += ","
        out += String(s[byte = i : i + 1])
    return ("-" if n < 0 else "") + out


def _rad(d: Float64) -> Float64:
    return d * pi / 180.0


def metres(lat1: Float64, lon1: Float64, lat2: Float64, lon2: Float64) -> Float64:
    """The distance on the ground between two points (haversine on a sphere of the mean earth radius: within ~0.5 % of
    the ellipsoid's anywhere)."""
    var dlat = _rad(lat2 - lat1)
    var dlon = _rad(lon2 - lon1)
    var a = sin(dlat / 2) ** 2 + cos(_rad(lat1)) * cos(_rad(lat2)) * sin(dlon / 2) ** 2
    return 2 * EARTH_M * asin(min(sqrt(a), 1.0))


def walk_minutes(m: Float64) -> Int:
    """Minutes on foot for a straight-line distance in a city (4.8 km/h, streets 25 % longer than the line); at least 1."""
    return max(Int(m * STREET_DETOUR / WALK_M_PER_MIN + 0.5), 1)


def walkable(m: Float64) -> Bool:
    """Within a comfortable walk (WALK_MAX_MIN minutes by walk_minutes: about 1.9 km in a straight line)."""
    return walk_minutes(m) <= WALK_MAX_MIN


def distance_text(m: Float64) -> String:
    """How far, as a person says it: metres and a walk nearby, km and a walk while it's a comfortable walk (half an hour),
    beyond that only how far ("7.7 km away": goal 92, it said "121 min walk"; take a ride or the metro)."""
    if not walkable(m):
        return (decimals(m / 1000, 1) if m < 10_000 else grouped(Int(m / 1000 + 0.5))) + " km away"
    if m < 1000:
        var r = Int(m / 10 + 0.5) * 10 if m >= 100 else Int(m + 0.5)
        return String(r) + " m · " + String(walk_minutes(m)) + " min walk"
    return decimals(m / 1000, 1) + " km · " + String(walk_minutes(m)) + " min walk"


def short_distance(m: Float64) -> String:
    """How far, without the walk (goal 90): "40 m", "140 m" (tens), "1.4 km", "15 km", "1,453 km"."""
    if m < 1000:
        return String(Int(m / 10 + 0.5) * 10 if m >= 100 else Int(m + 0.5)) + " m"
    if m < 10_000:
        return decimals(m / 1000, 1) + " km"
    return grouped(Int(m / 1000 + 0.5)) + " km"


def nearest(lats: List[Float64], lons: List[Float64], lat: Float64, lon: Float64) -> Int:
    """The index of the point nearest (lat, lon) on the ground; -1 for no points."""
    var best = -1
    var best_m = 1e300
    for i in range(min(len(lats), len(lons))):
        var d = metres(lat, lon, lats[i], lons[i])
        if d < best_m:
            best_m = d
            best = i
    return best
