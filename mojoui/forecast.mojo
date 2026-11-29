# mojoui.forecast: a place's weather for the next few days from Open-Meteo (goal 90): any app that shows the weather
# (a trip, a counter's tile, a garden) asks for it with mojoui.http and reads the answer here. Free, no key, HTTPS.
#
#   self.http.send(Request.get(GOT, forecast_url(38.72, -9.14, start_days, 3)).timeout(15_000))
#   var f = Forecast.parse(event.text)        (raises on an unreadable answer)
#   f.days[0].high, .low, .code, .rain        a day's high and low (°C), its WMO code, its most likely rain (%; -1 unknown)
#   f.hours(1)                                day 1's 24 hourly temperatures and rain chances (empty lists when not given)
#   f.rain_from(1, 13 * 60, 15 * 60)          the first hour on day 1 from 13:00 to 15:00 with rain ≥ 50 % (its %), or (-1, 0)
#   f.offset_min                              the place's clock ahead of UTC (timezone=auto's utc_offset_seconds)
#   sky(code), sky_icon(code)                 "Partly cloudy"; ("cloud-sun", "sun"): an icon and which colour it wears
#
# Days and hours missing from an answer (a stand-in serving only the daily part) are simply absent: callers say so.

from mojoui.json import Json
from mojoui.sun import civil_from_days


@fieldwise_init
struct ForecastDay(Copyable, Movable, ImplicitlyCopyable):
    var high: Float64
    var low: Float64
    var code: Int  # WMO weather code
    var rain: Int  # the day's most likely rain, % (-1: not given)


struct Forecast(Copyable, Movable):
    var days: List[ForecastDay]
    var temps: List[Float64]  # hourly, from the first day's midnight
    var rain: List[Int]  # hourly precipitation probability, %
    var offset_min: Int
    var has_offset: Bool  # the answer said the place's offset (utc_offset_seconds)

    def __init__(out self):
        self.days = List[ForecastDay]()
        self.temps = List[Float64]()
        self.rain = List[Int]()
        self.offset_min = 0
        self.has_offset = False

    @staticmethod
    def parse(text: String) raises -> Forecast:
        var f = Forecast()
        var j = Json.parse(text)
        var daily = j.get(0, "daily")
        var hourly = j.get(0, "hourly")
        var off = j.get(0, "utc_offset_seconds")
        if off >= 0:
            f.offset_min = j.number(off) // 60
            f.has_offset = True
        var highs = j.get(daily, "temperature_2m_max")
        for i in range(j.size(highs)):
            f.days.append(ForecastDay(j.real(j.at(highs, i)), j.real(j.at(j.get(daily, "temperature_2m_min"), i)),
                                      j.number(j.at(j.get(daily, "weather_code"), i)), j.number(j.at(j.get(daily, "precipitation_probability_max"), i), -1)))
        var temps = j.get(hourly, "temperature_2m")
        for i in range(j.size(temps)):
            f.temps.append(j.real(j.at(temps, i)))
            f.rain.append(j.number(j.at(j.get(hourly, "precipitation_probability"), i)))
        return f^

    def hours(self, day: Int) -> Tuple[List[Float64], List[Int]]:
        """Day `day`'s (1…) 24 hourly temperatures and rain chances; empty when the answer had no hours for it."""
        var t = List[Float64]()
        var r = List[Int]()
        if len(self.temps) >= day * 24 and len(self.rain) >= day * 24 and day >= 1:
            for h in range((day - 1) * 24, day * 24):
                t.append(self.temps[h])
                r.append(self.rain[h])
        return (t^, r^)

    def rain_from(self, day: Int, minute: Int, until: Int = 24 * 60) -> Tuple[Int, Int]:
        """The first hour on day `day` from `minute` to `until` (minutes; the end of the day when not given) with rain
        ≥ 50 %: (hour, %); (-1, 0) when there's none. A stop's heads-up asks about its own hours, not the evening's."""
        for h in range(max(minute, 0) // 60, min((max(until, 0) + 59) // 60, 24)):
            var k = (day - 1) * 24 + h
            if 0 <= k < len(self.rain) and self.rain[k] >= 50:
                return (h, self.rain[k])
        return (-1, 0)

    def wet_day(self) -> Int:
        """The first day (0-based) with rain likely (≥ 50 %, or a rain code); -1 when none."""
        for i in range(len(self.days)):
            if self.days[i].rain >= 50 or sky(self.days[i].code) == "Rain":
                return i
        return -1

    def coldest(self) -> Float64:
        var c = 99.0
        for d in self.days:
            c = min(c, d.low)
        return c


def iso_date(days: Int) -> String:
    """Days since 1970 as "YYYY-MM-DD"."""
    var c = civil_from_days(days)
    return String(c[0]) + "-" + ("0" if c[1] < 10 else "") + String(c[1]) + "-" + ("0" if c[2] < 10 else "") + String(c[2])


def forecast_url(lat: Float64, lon: Float64, first_day: Int, n_days: Int) -> String:
    """Open-Meteo's forecast for `n_days` from `first_day` (days since 1970): daily highs, lows, codes and rain chance,
    hourly temperature and rain chance, in the place's own time zone."""
    return ("https://api.open-meteo.com/v1/forecast?latitude=" + String(lat) + "&longitude=" + String(lon) + "&timezone=auto&start_date="
            + iso_date(first_day) + "&end_date=" + iso_date(first_day + n_days - 1)
            + "&daily=temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max&hourly=temperature_2m,precipitation_probability")


def sky(code: Int) -> String:
    """A WMO weather code in a few words."""
    if code == 0:
        return "Clear"
    if code <= 2:
        return "Partly cloudy"
    if code == 3:
        return "Overcast"
    if code <= 48:
        return "Fog"
    if code <= 67 or (80 <= code <= 82):
        return "Rain"
    if code <= 77 or code == 85 or code == 86:
        return "Snow"
    return "Storms"


def sky_icon(code: Int) -> Tuple[String, String]:
    """(an icon, the weather colour it wears: "sun", "cloud" or "rain") for a WMO code."""
    if code == 0:
        return ("sun", "sun")
    if code <= 2:
        return ("cloud-sun", "sun")
    if code <= 48 or (71 <= code <= 77):
        return ("cloud", "cloud")
    return ("cloud-rain", "rain")


def degrees(t: Float64) -> String:
    """A temperature rounded to a whole degree: "17°"."""
    return String(Int(t + (0.5 if t >= 0 else -0.5))) + "°"
