# mojoui.journey and mojoui.sun (goal 90 M1J): run by docs/goals/90-check.py, `mojo run -I . tests/test_journey.mojo`.
# Sunrise and sunset references (timeanddate.com, each ±4 min): Lisbon 2026-12-04 (UTC+0) 07:38 and 17:14 (fetched 2026-11-29); London
# 2026-06-21 (BST, UTC+60) 04:43 and 21:21; Tromsø (69.65 N) has polar night on 2026-12-04 and the midnight sun on
# 2026-06-21. Dates: 2026-12-04 is a Friday, 20,791 days after 1970-01-01.

from std.os import setenv
from mojoui.sun import sun_times, clock_text, days_from_civil, civil_from_days, weekday, SUN_NORMAL, SUN_POLAR_NIGHT, SUN_MIDNIGHT_SUN, eu_offset_min, last_sunday, SunTimes
from mojoui.journey import (Journey, JourneyItem, JourneyStrip, JourneyInks, TripClock, snap15, snap15_up, NUDGE_OK, NUDGE_LOCKED, NUDGE_EDGE,
                            NUDGE_NONE, NUDGE_CLASH, PIN_R, STRIP_HEIGHT, TEMP_Y)
from mojoui.theme import Palette
from mojoui.canvas import Surface
from mojoui.text import Font


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def day1() -> Journey:
    """A day like the Pocket Companion's first: a booked flight, three stops, a booked check-in."""
    var items = List[JourneyItem]()
    items.append(JourneyItem(1, 1, 7 * 60 + 40, 30, "TP 1325 lands", "", 2, True, False, False))
    items.append(JourneyItem(2, 1, 9 * 60 + 30, 90, "Castelo de São Jorge", "", 0, False, False, False))
    items.append(JourneyItem(3, 1, 12 * 60 + 30, 60, "Miradouro de Santa Luzia", "", 0, False, False, False))
    items.append(JourneyItem(4, 1, 15 * 60, 30, "Hotel check-in", "", 3, True, False, False))
    items.append(JourneyItem(5, 1, 16 * 60, 60, "Sé de Lisboa", "", 0, False, False, False))
    items.append(JourneyItem(6, 2, 10 * 60, 90, "Jerónimos", "", 4, False, False, False))
    return Journey(items^)


def main() raises:
    var ok = True
    var s = sun_times(38.7223, -9.1393, 2026, 12, 4, 0)
    ok = check("Lisbon 2026-12-04 sunrise 07:38 ±4", s.kind == SUN_NORMAL and abs(s.rise_min - (7 * 60 + 38)) <= 4, clock_text(s.rise_min)) and ok
    ok = check("Lisbon 2026-12-04 sunset 17:14 ±4", abs(s.set_min - (17 * 60 + 14)) <= 4, clock_text(s.set_min)) and ok
    var l = sun_times(51.5074, -0.1278, 2026, 6, 21, 60)
    ok = check("London midsummer 04:43 / 21:21 ±4", abs(l.rise_min - (4 * 60 + 43)) <= 4 and abs(l.set_min - (21 * 60 + 21)) <= 4,
               clock_text(l.rise_min) + " " + clock_text(l.set_min)) and ok
    ok = check("Tromsø in December: polar night", sun_times(69.6492, 18.9553, 2026, 12, 4, 60).kind == SUN_POLAR_NIGHT) and ok
    var t = sun_times(69.6492, 18.9553, 2026, 6, 21, 120)
    ok = check("Tromsø at midsummer: midnight sun, all day light", t.kind == SUN_MIDNIGHT_SUN and t.daylight_min() == 1440) and ok
    ok = check("dates: 2026-12-04 is day 20791 and a Friday", days_from_civil(2026, 12, 4) == 20791 and weekday(2026, 12, 4) == 4
               and weekday(1970, 1, 1) == 3) and ok
    var c = civil_from_days(20791 + 31)
    ok = check("dates: the inverse (2027-01-04)", c[0] == 2027 and c[1] == 1 and c[2] == 4, String(c[0]) + "-" + String(c[1]) + "-" + String(c[2])) and ok
    ok = check("clock text", clock_text(458) == "07:38" and clock_text(0) == "00:00" and clock_text(1439) == "23:59" and clock_text(1500) == "01:00") and ok

    ok = check("snap to quarter hours", snap15(7) == 0 and snap15(8) == 15 and snap15(752) == 750 and snap15_up(751) == 765 and snap15_up(750) == 750) and ok
    var j = day1()
    ok = check("kept in time order", j.items[0].id == 1 and j.items[4].id == 5 and j.items[5].day == 2) and ok
    var k = j.index_of(3)
    ok = check("nudge +15: 12:30 → 12:45", j.nudge(k, 15) == NUDGE_OK and j.items[j.index_of(3)].start == 12 * 60 + 45) and ok
    ok = check("nudge −15 back to 12:30", j.nudge(j.index_of(3), -15) == NUDGE_OK and j.items[j.index_of(3)].start == 12 * 60 + 30) and ok
    ok = check("a booking refuses to move", j.nudge(j.index_of(4), 15) == NUDGE_LOCKED and j.items[j.index_of(4)].start == 15 * 60) and ok
    var castle = j.index_of(2)
    for _ in range(14):  # 09:30 + 14 × 15 = 13:00: past Santa Luzia (12:30): re-sorted after it
        _ = j.nudge(j.index_of(2), 15)
    ok = check("a nudge past a neighbour re-sorts the day", j.items[j.index_of(2)].start == 13 * 60 and j.index_of(2) > j.index_of(3), String(castle)) and ok
    var early = Journey([JourneyItem(9, 1, 0, 30, "midnight", "", 0, False, False, False)])
    ok = check("never before 00:00", early.nudge(0, -15) == NUDGE_EDGE and early.items[0].start == 0) and ok
    var late = Journey([JourneyItem(9, 1, 23 * 60 + 15, 30, "late", "", 0, False, False, False)])
    ok = check("never ends past midnight", late.nudge(0, 30) == NUDGE_EDGE) and ok
    ok = check("no such item", j.nudge(99, 15) == NUDGE_NONE) and ok
    var j2 = day1()
    ok = check("the first open gap after 12:05 for 30 min is 13:30", j2.gap(1, 30, 12 * 60 + 5) == 13 * 60 + 30, clock_text(j2.gap(1, 30, 12 * 60 + 5))) and ok
    ok = check("an open half hour before a stop counts (12:00 fits before 12:30)", j2.gap(1, 30, 12 * 60) == 12 * 60) and ok
    ok = check("a gap skips past what's in the way (2 h after 09:00 → 17:00)", j2.gap(1, 120, 9 * 60) == 17 * 60, clock_text(j2.gap(1, 120, 9 * 60))) and ok
    var id = j2.quick_add(1, "Coffee break", "", 5, 30, 12 * 60 + 5)
    var at = j2.index_of(id)
    ok = check("quick add lands in the gap, marked added", id >= 100 and at >= 0 and j2.items[at].start == 13 * 60 + 30 and j2.items[at].added
               and not j2.items[at].locked, String(id)) and ok
    ok = check("quick add never overlaps", j2.free(1, 13 * 60 + 30, 30) == False and len(j2.day_items(1)) == 6) and ok
    ok = check("no room before a latest start: refused", j2.quick_add(1, "Dinner", "", 1, 90, 23 * 60, 22 * 60) == -1) and ok
    j2.stamp(j2.index_of(2))
    var text = j2.to_text()
    var back = Journey.from_text(text)
    var same = len(back.items) == len(j2.items)
    if same:
        for i in range(len(back.items)):
            ref a = back.items[i]
            ref b = j2.items[i]
            same = same and a.id == b.id and a.day == b.day and a.start == b.start and a.minutes == b.minutes and a.title == b.title
            same = same and a.kind == b.kind and a.locked == b.locked and a.visited == b.visited and a.added == b.added
    ok = check("to_text / from_text round trip (retimes, the stamp, the added stop)", same and back.items[back.index_of(2)].visited) and ok
    ok = check("from_text refuses what isn't a journey", len(Journey.from_text("hello\nitem|x").items) == 0
               and len(Journey.from_text("journey 1\nitem|1|1|bad|30|0|0|0|0|t|n\n").items) == 0) and ok
    ok = check("a title with | is kept readable", Journey.from_text(Journey([JourneyItem(1, 1, 60, 30, "a|b", "", 0, False, False, False)]).to_text()).items[0].title == "a/b") and ok

    # (review round 1) the trip's first day kept with it; a file cut short refused; what's next; bookings keep their room
    var dated = day1()
    dated.start_day = 20791
    var back2 = Journey.from_text(dated.to_text())
    ok = check("the trip's first day round-trips with its plan", back2.start_day == 20791 and len(back2.items) == 6) and ok
    var cut = dated.to_text()
    ok = check("a file without its end line is refused whole", len(Journey.from_text(String(cut[byte = 0 : cut.find("end|").or_else(-1)])).items) == 0) and ok
    ok = check("a file whose count doesn't match is refused", len(Journey.from_text(cut.replace("end|6", "end|7")).items) == 0) and ok
    ok = check("an item running past midnight is refused (review round 2)", len(Journey.from_text("journey 1\nitem|1|1|1410|60|0|0|0|0|late|\nend|1\n").items) == 0
               and len(Journey.from_text("journey 1\nitem|1|1|1380|60|0|0|0|0|ends at midnight|\nend|1\n").items) == 1) and ok
    var nx = day1()
    ok = check("what's next at 11:50 on day 1 is Santa Luzia (the castle has ended, bookings skipped)", nx.next_open(1, 11 * 60 + 50) == nx.index_of(3)) and ok
    nx.stamp(nx.index_of(3))
    nx.stamp(nx.index_of(5))
    ok = check("with day 1 done, what's next is day 2's first", nx.next_open(1, 11 * 60 + 50) == nx.index_of(6)) and ok
    ok = check("on day 2 the day before is skipped", nx.next_open(2, 9 * 60) == nx.index_of(6) and nx.next_open(3, 0) == -1) and ok
    var cl = day1()
    var se = cl.index_of(5)
    _ = cl.nudge(se, -15)
    _ = cl.nudge(cl.index_of(5), -15)
    ok = check("a nudge onto a booking is refused (Sé 15:30 can't move to 15:15 over the check-in)", cl.nudge(cl.index_of(5), -15) == NUDGE_CLASH
               and cl.items[cl.index_of(5)].start == 15 * 60 + 30, clock_text(cl.items[cl.index_of(5)].start)) and ok
    _ = setenv("MOJOUI_NOW", "1796385000", True)  # (2026-12-04 11:50 UTC)
    var tc = TripClock(20791, 0)
    ok = check("the trip clock: day 1 at 11:50, Fri 4 Dec", tc.today(3) == 1 and tc.now_min() == 11 * 60 + 50 and tc.label(1) == "Fri 4 Dec" and tc.weekday(3) == "Sun") and ok
    ok = check("the next day it's day 2; after the trip, day 4; before it, 0", TripClock(20790, 0).today(3) == 2 and TripClock(20788, 0).today(3) == 4
               and TripClock(20792, 0).today(3) == 0) and ok
    ok = check("a clock 60 min ahead (Paris) reads 12:50", TripClock(20791, 60).now_min() == 12 * 60 + 50) and ok
    ok = check("EU summer time 2026: from 29 Mar 01:00 UTC to 25 Oct 01:00 UTC", last_sunday(2026, 3) == days_from_civil(2026, 3, 29)
               and last_sunday(2026, 10) == days_from_civil(2026, 10, 25) and eu_offset_min(days_from_civil(2026, 3, 29) * 86400 + 3599, 0) == 0
               and eu_offset_min(days_from_civil(2026, 3, 29) * 86400 + 3600, 0) == 60 and eu_offset_min(days_from_civil(2026, 10, 25) * 86400 + 3599, 0) == 60
               and eu_offset_min(days_from_civil(2026, 10, 25) * 86400 + 3600, 0) == 0 and eu_offset_min(1796385000, 0) == 0 and eu_offset_min(1796385000, 60) == 60) and ok
    var face = Font()
    ok = check("the canvas font draws Latin-1's letters (Belém, São, Praça), not their bare letters", face.regular.find(0xE9) >= 0 and face.medium.find(0xE3) >= 0
               and face.medium.find(0xE7) >= 0 and face.measure("Belém", 26) > face.measure("Belm", 26)) and ok
    # the strip: pins where taps find them, the minute under a tap on the road
    var day = List[JourneyItem]()
    for i in j.day_items(1):
        day.append(j.items[i])
    var strip = JourneyStrip(day^, [0xFF6E760F, 0xFF621FD4, 0xFFE37100, 0xFF4A8317, 0xFF0055F2, 0xFF4C4848], s)
    var w = 358.0
    var h = 152.0
    var ps = strip.pins(w)
    var hits = 0
    for i in range(len(ps)):
        if strip.hit_test(ps[i][0], ps[i][1], w, h)[0] == i:
            hits += 1
    ok = check("a tap on each pin finds it", hits == len(ps), String(hits) + "/" + String(len(ps))) and ok
    var apart = True
    for i in range(len(ps)):
        for q in range(i + 1, len(ps)):
            if ((ps[i][0] - ps[q][0]) ** 2 + (ps[i][1] - ps[q][1]) ** 2) ** 0.5 < 2 * PIN_R:
                apart = False
    ok = check("no two pins cover each other", apart) and ok
    var road = strip.hit_test(strip.x_of(13 * 60 + 44, w), 116.0, w, h)
    ok = check("a tap on the empty road between pins: no item, the minute snapped (13:45)", road[0] == -1 and road[1] == 13 * 60 + 45, clock_text(road[1])) and ok
    ok = check("a tap in the sky is nothing", strip.hit_test(w / 2, 20.0, w, h)[0] == -1 and strip.hit_test(w / 2, 20.0, w, h)[1] == -1) and ok
    var hh = strip.hours()
    ok = check("the strip spans sunrise to sunset and every item", hh[0] * 60 <= s.rise_min and hh[0] * 60 <= 7 * 60 + 40 and hh[1] * 60 >= s.set_min, String(hh[0]) + "–" + String(hh[1])) and ok
    # drawing: the sky is lighter by day than by night, and the selected pin shows
    var px = List[UInt32](length=358 * 152, fill=0)
    var surf = Surface(Int(px.unsafe_ptr()), 358, 152, 1.0)
    var t24 = List[Float64]()
    var r24 = List[Int]()
    for hr in range(24):
        t24.append(10.0 + Float64(hr % 12))
        r24.append(80 if 14 <= hr < 17 else 0)
    strip.weather(t24^, r24^)
    strip.select(3)
    var inks = JourneyInks(0xFF523A2B, 0xFF9BC8F7, 0xFFF8EADC, 0xFF00B4F5, 0xFFFF840A, 0xFFEDE8E8, 0xFF645F5F, 0xFF0055F2)
    strip.draw(surf, Font(), Palette.plain(), inks)
    var noon = px[30 * 358 + Int(strip.x_of(12 * 60 + 15, w))]
    var night = px[30 * 358 + Int(strip.x_of(hh[0] * 60 + 5, w))]
    ok = check("the sky by day is the day's colour, by night the night's", (noon & 0xFF) > 200 and (night & 0xFF) < 120,
               String(Int(noon)) + " " + String(Int(night))) and ok
    _ = px
    # goal 92: nothing drawn over anything. Goal 90's pictures showed the chosen stop's pill over the hour numbers and the line
    # for now through "16°": the pill has a lane of its own under the numbers, the line stops short of every label it would cross
    var clear_ticks = True
    var why = String("")
    for k in range(len(strip.items)):
        strip.select(strip.items[k].id)
        var b = strip.label_box(face, w)
        if b[2] - b[0] < 40 or b[3] > STRIP_HEIGHT or b[0] < 0 or b[2] > w:
            clear_ticks = False
            why = "pill outside the strip for " + strip.items[k].title
        for hb in strip.hour_boxes(face, w):
            if b[0] < hb[2] and hb[0] < b[2] and b[1] < hb[3] and hb[1] < b[3]:
                clear_ticks = False
                why = strip.items[k].title + " covers an hour number"
    ok = check("the chosen stop's pill never covers an hour number, each stop chosen in turn, and fits the strip", clear_ticks, why) and ok
    var clear_now = True
    var crossings = 0
    var m = hh[0] * 60
    while m <= hh[1] * 60:
        strip.now(m)
        var nx = strip.x_of(m, w)
        var segs = strip.now_segments(face, w)
        if len(segs) == 0:
            clear_now = False
        for seg in segs:
            for lb in strip.sky_label_boxes(face, w):
                if nx >= lb[0] - 1 and nx <= lb[2] + 1:
                    crossings += 1 if seg[0] < lb[3] + 1 and seg[1] > lb[1] - 1 else 0
        m += 15
    ok = check("the line for now never crosses a temperature, the rain's chance, sunrise or sunset (every quarter hour of the day)", clear_now and crossings == 0,
               String(crossings) + " crossings") and ok
    strip.now(13 * 60 + 40)
    var open_sky = strip.now_segments(face, w)
    ok = check("where nothing is in the way it runs the whole height, sky to road", len(open_sky) >= 1 and open_sky[0][0] == 4.0 and open_sky[len(open_sky) - 1][1] == 128.0,
               String(len(open_sky))) and ok
    var tall = List[UInt32](length=358 * Int(STRIP_HEIGHT), fill=0)
    var surf2 = Surface(Int(tall.unsafe_ptr()), 358, Int(STRIP_HEIGHT), 1.0)
    strip.select(3)
    strip.now(12 * 60)  # (a temperature is written at 12:00: the line meets its label exactly)
    strip.draw(surf2, Font(), Palette.plain(), inks)
    var nx12 = Int(strip.x_of(12 * 60, w))
    var hit = 0
    for yy in range(Int(TEMP_Y) - 10, Int(TEMP_Y) + 2):
        for dx in range(-1, 2):
            if tall[yy * 358 + nx12 + dx] == inks.now:
                hit += 1
    ok = check("drawn: not one pixel of now's colour inside the 12:00 temperature", hit == 0, String(hit) + " pixels") and ok
    var lane = 0
    var b3 = strip.label_box(face, w)
    for xx in range(Int(b3[0]) + 12, Int(b3[2]) - 12):
        if tall[Int(b3[1] + 10) * 358 + xx] == Palette.plain().ink:
            lane += 1
    ok = check("drawn: the pill sits in its lane under the numbers", lane > 10, String(lane)) and ok
    _ = tall
    # a day whose sun nobody knows (goal 92: a web snapshot without it) is a plain day's sky, never "midnight sun"
    var unknown = JourneyStrip(List[JourneyItem](), [0xFF6E760F], SunTimes(-1, -1, -1, -1))
    ok = check("an unknown sun: a plain day's sky at any hour, no daylight band claimed", unknown.sky_at(3 * 60, inks) == inks.day and unknown.sky_at(13 * 60, inks) == inks.day) and ok
    var px3 = List[UInt32](length=358 * Int(STRIP_HEIGHT), fill=0)
    var surf3 = Surface(Int(px3.unsafe_ptr()), 358, Int(STRIP_HEIGHT), 1.0)
    unknown.draw(surf3, Font(), Palette.plain(), inks)
    ok = check("an unknown sun draws (no crash) with the day's colour across the sky", (px3[30 * 358 + 179] & 0xFFFFFF) == (inks.day & 0xFFFFFF), String(Int(px3[30 * 358 + 179]))) and ok
    _ = px3
    print("JOURNEY TESTS PASS" if ok else "JOURNEY TESTS FAIL")
    if not ok:
        raise Error("journey tests failed")
