# mojoui.sun: sunrise and sunset on the device, offline (goal 90, D-9304). NOAA's solar equations (the "General Solar
# Position Calculations" of the NOAA Global Monitoring Division, as its sunrise/sunset spreadsheet uses them): good to
# about a minute between the polar circles; the official sunrise with refraction (the sun's centre 0.833° below the
# horizon). A day with no sunrise or no sunset says so (polar night, midnight sun) instead of inventing times.
#
#   var s = sun_times(38.72, -9.14, 2026, 12, 4, 0)      # Lisbon, UTC+0 in December
#   s.rise_min, s.set_min                                # 459, 1035: 07:39 and 17:15, minutes after local midnight
#   s.kind                                               # SUN_NORMAL, SUN_POLAR_NIGHT or SUN_MIDNIGHT_SUN
#   clock_text(s.rise_min)                               # "07:38"
#
# Only sin, cos and asin are called (acos and tan are written from them): the iPhone binary keeps the imports it had.

from std.math import sin, cos, asin, pi, floor
from mojoui.maths import cos_apart  # (a cos beside a sin of the same angle: kept apart for Android, D-9403)

comptime SUN_NORMAL = 0
comptime SUN_POLAR_NIGHT = 1  # the sun stays below the horizon all day
comptime SUN_MIDNIGHT_SUN = 2  # it stays above
comptime RAD = pi / 180.0


@fieldwise_init
struct SunTimes(Copyable, Movable, ImplicitlyCopyable):
    """Minutes after local midnight (rise_min, noon_min, set_min); `kind` SUN_NORMAL, SUN_POLAR_NIGHT or SUN_MIDNIGHT_SUN
    (then rise and set are both noon's: no daylight band to draw, or all of it)."""

    var rise_min: Int
    var noon_min: Int
    var set_min: Int
    var kind: Int

    def daylight_min(self) -> Int:
        if self.kind == SUN_POLAR_NIGHT:
            return 0
        if self.kind == SUN_MIDNIGHT_SUN:
            return 24 * 60
        return self.set_min - self.rise_min


def days_from_civil(y: Int, m: Int, d: Int) -> Int:
    """Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm)."""
    var yy = y - 1 if m <= 2 else y
    var era = (yy if yy >= 0 else yy - 399) // 400
    var yoe = yy - era * 400
    var mp = m - 3 if m > 2 else m + 9
    var doy = (153 * mp + 2) // 5 + d - 1
    var doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468


def civil_from_days(z0: Int) -> Tuple[Int, Int, Int]:
    """(year, month, day) for days since 1970-01-01 (the inverse of days_from_civil)."""
    var z = z0 + 719468
    var era = (z if z >= 0 else z - 146096) // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var d = doy - (153 * mp + 2) // 5 + 1
    var m = mp + 3 if mp < 10 else mp - 9
    return (y + 1 if m <= 2 else y, m, d)


def weekday(y: Int, m: Int, d: Int) -> Int:
    """0 Monday … 6 Sunday."""
    var z = days_from_civil(y, m, d)
    return ((z + 3) % 7 + 7) % 7


def _acos(x: Float64) -> Float64:
    return pi / 2 - asin(x)


def _wrap(deg: Float64) -> Float64:
    return deg - 360.0 * floor(deg / 360.0)


def sun_times(lat: Float64, lon: Float64, y: Int, m: Int, d: Int, utc_offset_min: Int) -> SunTimes:
    """Sunrise, solar noon and sunset (minutes after local midnight) at lat/lon (degrees, east positive) on y-m-d, for a
    clock `utc_offset_min` minutes ahead of UTC (Lisbon in winter 0, Paris 60, New York -300)."""
    var jd = Float64(days_from_civil(y, m, d)) + 2440587.5 + 0.5 - Float64(utc_offset_min) / 1440.0  # (local noon)
    var t = (jd - 2451545.0) / 36525.0
    var l0 = _wrap(280.46646 + t * (36000.76983 + t * 0.0003032))
    var anom = 357.52911 + t * (35999.05029 - 0.0001537 * t)
    var ecc = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
    var centre = (sin(anom * RAD) * (1.914602 - t * (0.004817 + 0.000014 * t)) + sin(2 * anom * RAD) * (0.019993 - 0.000101 * t)
                  + sin(3 * anom * RAD) * 0.000289)
    var true_long = l0 + centre
    var omega = 125.04 - 1934.136 * t
    var app_long = true_long - 0.00569 - 0.00478 * sin(omega * RAD)
    var obliq0 = 23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0
    var obliq = obliq0 + 0.00256 * cos_apart(omega * RAD)
    var decl = asin(sin(obliq * RAD) * sin(app_long * RAD))
    var half = obliq * RAD / 2
    var vy = (sin(half) / cos_apart(half)) ** 2
    var eq_time = 4.0 / RAD * (vy * sin(2 * l0 * RAD) - 2 * ecc * sin(anom * RAD) + 4 * ecc * vy * sin(anom * RAD) * cos_apart(2 * l0 * RAD)
                               - 0.5 * vy * vy * sin(4 * l0 * RAD) - 1.25 * ecc * ecc * sin(2 * anom * RAD))
    var noon = 720.0 - 4.0 * lon - eq_time + Float64(utc_offset_min)
    var phi = lat * RAD
    var x = cos(90.833 * RAD) / (cos_apart(phi) * cos_apart(decl)) - (sin(phi) / cos_apart(phi)) * (sin(decl) / cos_apart(decl))
    var n = Int(noon + 0.5)
    if x > 1.0:
        return SunTimes(n, n, n, SUN_POLAR_NIGHT)
    if x < -1.0:
        return SunTimes(n, n, n, SUN_MIDNIGHT_SUN)
    var ha = _acos(x) / RAD
    return SunTimes(Int(noon - 4.0 * ha + 0.5), n, Int(noon + 4.0 * ha + 0.5), SUN_NORMAL)


def clock_text(minutes: Int) -> String:
    """Minutes after midnight as "HH:MM" (wrapped into one day)."""
    var mm = ((minutes % 1440) + 1440) % 1440
    var h = mm // 60
    var m = mm % 60
    return ("0" if h < 10 else "") + String(h) + ":" + ("0" if m < 10 else "") + String(m)


def weekday_name(days: Int) -> String:
    """Days since 1970 as the weekday's short name ("Fri")."""
    var names: List[String] = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    var c = civil_from_days(days)
    return names[weekday(c[0], c[1], c[2])]


def date_label(days: Int) -> String:
    """Days since 1970 as a short date: "Fri 4 Dec"."""
    var months: List[String] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    var c = civil_from_days(days)
    return weekday_name(days) + " " + String(c[2]) + " " + months[c[1] - 1]


def duration_text(minutes: Int) -> String:
    """A stretch of time in words: "40 min", "4 h 10 min", "2 h"."""
    if minutes < 60:
        return String(max(minutes, 0)) + " min"
    return String(minutes // 60) + " h" + (" " + String(minutes % 60) + " min" if minutes % 60 != 0 else "")


def last_sunday(y: Int, m: Int) -> Int:
    """The last Sunday of month m in year y, as days since 1970."""
    var last = days_from_civil(y + 1, 1, 1) - 1 if m == 12 else days_from_civil(y, m + 1, 1) - 1
    var c = civil_from_days(last)
    return last - (weekday(c[0], c[1], c[2]) + 1) % 7


def eu_offset_min(utc_seconds: Int, standard_min: Int) -> Int:
    """A European clock's offset from UTC at that moment: `standard_min` (Lisbon and London 0, Paris 60), plus 60 in
    summer time, from the last Sunday of March to the last Sunday of October, both at 01:00 UTC (EU Directive 2000/84)."""
    var y = civil_from_days(utc_seconds // 86400)[0]
    var start = last_sunday(y, 3) * 86400 + 3600
    var end = last_sunday(y, 10) * 86400 + 3600
    return standard_min + (60 if start <= utc_seconds < end else 0)
