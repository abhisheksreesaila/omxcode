# mojoui.forecast (goal 90; review round 1): run by docs/goals/90-check.py M1J, `mojo run -I . tests/test_forecast.mojo`. The
# answer is the checks' stand-in, shaped as Open-Meteo's (daily and hourly, utc_offset_seconds).

from mojoui.forecast import Forecast, forecast_url, iso_date, sky, sky_icon, degrees


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def answer(rain_day: Int, rain_from: Int, rain_to: Int, offset: Bool) -> String:
    var t = String("")
    var r = String("")
    for d in range(3):
        for h in range(24):
            t += ("," if t != "" else "") + String(9 + h % 9)
            r += ("," if r != "" else "") + ("80" if d == rain_day and rain_from <= h < rain_to else "10")
    return ('{"latitude":38.72,' + ('"utc_offset_seconds":3600,' if offset else "") + '"daily":{"time":["2026-12-04","2026-12-05","2026-12-06"],'
            + '"temperature_2m_max":[17.4,15.9,18.2],"temperature_2m_min":[9.1,8.6,10.3],"weather_code":[1,61,3],"precipitation_probability_max":[10,80,20]},'
            + '"hourly":{"temperature_2m":[' + t + '],"precipitation_probability":[' + r + ']}}')


def main() raises:
    var ok = True
    var f = Forecast.parse(answer(0, 13, 16, True))
    ok = check("three days, their highs, lows, codes and rain chances", len(f.days) == 3 and f.days[1].high == 15.9 and f.days[2].low == 10.3
               and f.days[1].code == 61 and f.days[1].rain == 80) and ok
    ok = check("72 hours, and the place's offset", len(f.temps) == 72 and len(f.rain) == 72 and f.has_offset and f.offset_min == 60) and ok
    var h = f.hours(2)
    ok = check("a day's 24 hours", len(h[0]) == 24 and h[0][0] == 9.0 and len(h[1]) == 24) and ok
    ok = check("rain from 13:00 found for a stop 12:30–13:30 (looked at from 11:30)", f.rain_from(1, 11 * 60 + 30, 13 * 60 + 30)[0] == 13
               and f.rain_from(1, 11 * 60 + 30, 13 * 60 + 30)[1] == 80) and ok
    ok = check("rain later in the day isn't a morning stop's heads-up (09:30–11:00)", f.rain_from(1, 8 * 60 + 30, 11 * 60)[0] == -1) and ok
    ok = check("with no window, the rest of the day", f.rain_from(1, 0)[0] == 13 and f.rain_from(1, 16 * 60)[0] == -1) and ok
    ok = check("the first wet day and the coldest night", f.wet_day() == 1 and f.coldest() == 8.6) and ok
    var g = Forecast.parse('{"daily":{"temperature_2m_max":[20],"temperature_2m_min":[12],"weather_code":[0]}}')
    ok = check("a daily-only answer: days, no hours, no offset, rain unknown", len(g.days) == 1 and len(g.hours(1)[0]) == 0 and not g.has_offset
               and g.days[0].rain == -1 and g.rain_from(1, 0)[0] == -1) and ok
    var raised = False
    try:
        _ = Forecast.parse("not json")
    except:
        raised = True
    ok = check("an unreadable answer raises", raised) and ok
    ok = check("dates and the URL", iso_date(20791) == "2026-12-04" and "start_date=2026-12-04&end_date=2026-12-06" in forecast_url(38.72, -9.14, 20791, 3)
               and "hourly=temperature_2m,precipitation_probability" in forecast_url(38.72, -9.14, 20791, 3)) and ok
    ok = check("codes in words and icons", sky(0) == "Clear" and sky(61) == "Rain" and sky(81) == "Rain" and sky(73) == "Snow" and sky_icon(61)[1] == "rain"
               and sky_icon(1)[0] == "cloud-sun" and degrees(17.4) == "17°" and degrees(-0.6) == "-1°") and ok
    print("FORECAST TESTS PASS" if ok else "FORECAST TESTS FAIL")
    if not ok:
        raise Error("forecast tests failed")
