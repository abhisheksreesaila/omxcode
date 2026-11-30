# mojoui.location's helpers (goal 89 M2): run by docs/goals/89-check.py, `mojo run -I . tests/test_location.mojo`.
# Reference distances (published or map-measured, each within ±0.5 %, the sphere-vs-ellipsoid gap): Lisbon's castle to
# Torre de Belém ≈ 7.55 km; the castle to Notre-Dame, Paris ≈ 1,453 km; London to JFK ≈ 5,540 km; a degree of latitude
# on the mean sphere 111,195 m; half the earth's circumference 20,015 km.

from std.os import setenv
from mojoui.location import Fix, metres, walk_minutes, distance_text, nearest, decimals, grouped, test_fix, short_distance, walkable
from mojoui.systemask import SystemAsks, ASK_LOCATE


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def near(got: Float64, want: Float64, rel: Float64) -> Bool:
    return abs(got - want) <= abs(want) * rel


def main() raises:
    var ok = True
    var d = metres(38.7139, -9.1335, 38.6916, -9.2160)
    ok = check("castle to Belém tower ≈ 7.55 km", near(d, 7553, 0.005), String(Int(d)) + " m") and ok
    d = metres(38.7139, -9.1335, 48.8530, 2.3499)
    ok = check("Lisbon to Paris ≈ 1,453 km", near(d, 1_453_000, 0.005), String(Int(d / 1000)) + " km") and ok
    d = metres(51.5074, -0.1278, 40.6413, -73.7781)
    ok = check("London to JFK ≈ 5,540 km", near(d, 5_540_000, 0.005), String(Int(d / 1000)) + " km") and ok
    d = metres(10, 20, 11, 20)
    ok = check("a degree of latitude ≈ 111.2 km", near(d, 111_195, 0.001), String(Int(d)) + " m") and ok
    ok = check("the same point is 0 m", metres(38.7, -9.1, 38.7, -9.1) == 0) and ok
    ok = check("antipodes ≈ half the earth", near(metres(0, 0, 0, 180), 20_015_087, 0.001)) and ok

    ok = check("walk: 400 m ≈ 6 min", walk_minutes(400) == 6, String(walk_minutes(400))) and ok
    ok = check("walk: at least 1 min", walk_minutes(3) == 1) and ok
    ok = check("walk: 2.4 km ≈ 38 min", walk_minutes(2400) == 38, String(walk_minutes(2400))) and ok

    ok = check("text: 42 m", distance_text(42) == "42 m · 1 min walk", distance_text(42)) and ok
    ok = check("text: 354 m → 350 m", distance_text(354) == "350 m · 6 min walk", distance_text(354)) and ok
    ok = check("text: 1.5 km is a walk", distance_text(1500) == "1.5 km · 23 min walk", distance_text(1500)) and ok
    # (goal 92, D-9507: a walk is said only within WALK_MAX_MIN = 30 minutes; goal 89 said "2.4 km · 38 min walk" here)
    ok = check("text: a half-hour walk is still a walk (1,920 m)", distance_text(1920) == "1.9 km · 30 min walk", distance_text(1920)) and ok
    ok = check("text: 2.4 km is 38 min: too far to say a walk", distance_text(2400) == "2.4 km away", distance_text(2400)) and ok
    ok = check("text: 7.7 km away, never \"121 min walk\"", distance_text(7700) == "7.7 km away", distance_text(7700)) and ok
    ok = check("text: 15 km away (whole km)", distance_text(15_400) == "15 km away", distance_text(15_400)) and ok
    ok = check("walkable: 1,920 m yes, 2,000 m no", walkable(1920) and not walkable(2000)) and ok
    ok = check("text: far away, no walk", distance_text(1_453_400) == "1,453 km away", distance_text(1_453_400)) and ok
    ok = check("grouped", grouped(1234567) == "1,234,567" and grouped(12) == "12" and grouped(-1850) == "-1,850") and ok
    ok = check("decimals", decimals(-9.1335, 6) == "-9.133500" and decimals(0.05, 1) == "0.1" and decimals(-0.0001, 2) == "0.00") and ok

    var f = Fix.parse("38.7139,-9.1335,12")
    ok = check("parse lat,lon,acc", f.ok and f.lat == 38.7139 and f.lon == -9.1335 and f.accuracy_m == 12, f.text()) and ok
    ok = check("the wire form", f.text() == "38.713900,-9.133500,12.0", f.text()) and ok
    var g = Fix.parse(" 48.853 , 2.3499 ")
    ok = check("parse lat,lon (spaces, no accuracy)", g.ok and g.accuracy_m == 0 and g.lon == 2.3499, g.text()) and ok
    ok = check("refuses out of range", not Fix.parse("91,0").ok and not Fix.parse("0,181").ok) and ok
    ok = check("refuses words and odd forms", not Fix.parse("castle").ok and not Fix.parse("1,2,3,4").ok
               and not Fix.parse("1e3,2").ok and not Fix.parse("1.2.3,4").ok and not Fix.parse("1,").ok, Fix.parse("castle").error) and ok
    ok = check("refuses a negative accuracy", not Fix.parse("1,2,-5").ok) and ok
    var e = Fix.from_event("location permission denied", 0)
    ok = check("an answer without a fix keeps why", not e.ok and e.error == "location permission denied", e.error) and ok
    ok = check("an answer with a fix", Fix.from_event("38.7,-9.1,5.0", 1).ok) and ok

    var lats: List[Float64] = [38.7139, 38.7118, 38.6979]
    var lons: List[Float64] = [-9.1335, -9.1302, -9.2068]
    ok = check("nearest stop", nearest(lats, lons, 38.6977, -9.2060) == 2 and nearest(lats, lons, 38.7137, -9.1334) == 0) and ok
    ok = check("nearest of none", nearest(List[Float64](), List[Float64](), 0, 0) == -1) and ok

    _ = setenv("MOJOUI_TEST_LOCATION", "38.7139,-9.1335,12", True)
    ok = check("the test env is read", test_fix() == "38.7139,-9.1335,12", test_fix()) and ok
    var sys = SystemAsks()
    sys.locate(7)
    var asks = sys.take()
    ok = check("sys.locate is a locate ask", len(asks) == 1 and asks[0].kind == ASK_LOCATE and asks[0].msg == 7 and asks[0].kind_name() == "locate") and ok
    # (goal 90) a distance on its own, for "Near Alfama · 140 m to next stop"
    ok = check("short distance: 42 m, 140 m, 1.4 km, 15 km, 1,453 km", short_distance(42) == "42 m" and short_distance(138) == "140 m"
               and short_distance(1420) == "1.4 km" and short_distance(15_200) == "15 km" and short_distance(1_453_400) == "1,453 km",
               short_distance(138) + " " + short_distance(15_200)) and ok
    print("LOCATION TESTS PASS" if ok else "LOCATION TESTS FAIL")
    if not ok:
        raise Error("location tests failed")
