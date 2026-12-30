# mojoui.companionsync and goal 92's framework pieces (docs/goals/92-check.py M2): `mojo run -I . tests/test_companion_sync.mojo`.
# The snapshots are travelos's own answers (scripts/gitaway_live.py fixture: its GET /api/companion in its test client): the
# imported Lisbon trip on its first day at 11:50 UTC, and the showcase's sample trip. A contract test: the phone reads the web's
# schema as the web writes it.

from mojoui.companionsync import (Snapshot, stable_id, iso_days, kind_word, companion_request, cookie_safe, save_snapshot, load_snapshot, merge,
                                  proximity, NEAR_NONE, NEAR_AIRPORT, NEAR_HOTEL, NEAR_STOP, NEAR_FAR)
from mojoui.journey import Journey, JourneyItem
from mojoui.location import Fix
from mojoui.sun import days_from_civil
from mojoui.devicefile import read_text
from mojoui.clock import now_ns
from mojoui.systemask import SystemAsks, ASK_OPEN_URL, ASK_COPY, ASK_NOTIFY, ASK_UNNOTIFY, directions, directions_to, maps_link
from mojoui.view import Canvas, Scroll, Text, CANVAS_TAPS
from mojoui.diff import same_shape

comptime KINDS: List[String] = ["see", "food", "flight", "stay", "ticket", "plan"]


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def main() raises:
    var ok = True
    var lis = Snapshot.parse(read_text("tests/fixtures/companion/lisbon.json"))
    ok = check("travelos's Lisbon snapshot reads", lis.ok and lis.version == 1, lis.error) and ok
    ok = check("an imported trip is not sample", not lis.sample) and ok
    ok = check("the trip: title, place, three days from Fri 4 Dec", lis.title == "Lisbon with the kids" and lis.place == "Lisbon" and len(lis.days) == 3
               and lis.start_day() == days_from_civil(2026, 12, 4) and lis.days[0].label == "Fri 4", lis.title) and ok
    ok = check("the place's clock and now (Lisbon is UTC in December; 11:50 on day 0)", lis.offset_min == 0 and lis.now == 11 * 60 + 50,
               String(lis.offset_min) + " " + String(lis.now)) and ok
    ok = check("no sun where the web has no station for the place (never made up)", not lis.has_sun(1) and lis.sun(1).rise_min == -1) and ok
    ok = check("the travel day: phase, headline, what's next", lis.phase == "travel" and lis.headline == "Travel day" and lis.next_title == "Check in · AlmaLusa Baixa/Chiado"
               and lis.next_at_s == 1796396400, lis.next_title) and ok
    var plan = lis.journey(materialize[KINDS]())
    ok = check("the road as a Journey: 7 items, days 1-based, the trip's first day kept", len(plan.items) == 7 and plan.days() == 3 and plan.start_day == days_from_civil(2026, 12, 4),
               String(len(plan.items))) and ok
    var castle = plan.index_of(stable_id("a1"))
    ok = check("a plan: Castelo de São Jorge, day 1 09:30 for 90 min, see, not locked", castle >= 0 and plan.items[castle].title == "Castelo de São Jorge" and plan.items[castle].day == 1
               and plan.items[castle].start == 570 and plan.items[castle].minutes == 90 and plan.items[castle].kind == 0 and not plan.items[castle].locked) and ok
    var out = plan.index_of(stable_id("b-out"))
    ok = check("a booking: the flight out, locked, a flight", out >= 0 and plan.items[out].locked and plan.items[out].kind == 2 and plan.items[out].day == 1 and plan.items[out].start == 365) and ok
    var home = plan.index_of(stable_id("b-back"))
    ok = check("the flight home at 20:40 runs to 23:59 (kept inside its day)", home >= 0 and plan.items[home].day == 3 and plan.items[home].end() <= 24 * 60) and ok
    var tarts = plan.index_of(stable_id("a3"))
    ok = check("food stays food; outdoors and culture are see", tarts >= 0 and plan.items[tarts].kind == 1 and plan.items[plan.index_of(stable_id("a2"))].kind == 0) and ok
    ok = check("each booking keeps its page on the web", lis.events[lis.event(stable_id("b-in"))].href == "/trip/booking?block=b-in"
               and lis.link(lis.events[lis.event(stable_id("b-in"))].href) == "https://gitaway.me/trip/booking?block=b-in") and ok
    ok = check("stable ids: the same key the same id, others differ, past the phone's own", stable_id("a1") == stable_id("a1") and stable_id("a1") != stable_id("a2")
               and stable_id("b-out") >= 1000) and ok
    ok = check("passes: two flights and the stay, the booking's own codes", len(lis.passes) == 3 and lis.passes[0].code == "K7Q2XM" and lis.passes[2].kind == "stay"
               and lis.passes[2].code == "HB-48213") and ok
    ref stay = lis.passes[2]
    ok = check("the stay's pass: its page, its place from the family's map, wallet Soon", stay.href == "https://gitaway.me/trip/booking?block=b-in" and stay.placed
               and stay.lat == 38.7079 and stay.wallet_soon and stay.apple_wallet == "" and stay.tel == "") and ok
    ok = check("who to call: 112 for a trip on Lisbon's clock, the hotel with no number yet, the family", len(lis.sos) == 3 and lis.sos[0].tel == "tel:112"
               and lis.sos[1].tel == "" and lis.sos[1].note == "No phone number yet" and lis.sos[2].tel == "tel:+14155550123") and ok
    ok = check("reminders: the bookings' times still to come, in time order", len(lis.reminders) == 4 and lis.reminders[0].id.startswith("stay-in-")
               and lis.reminders[0].at_s == 1796396400 and lis.reminders[1].at_s < lis.reminders[2].at_s and lis.reminders[3].id.startswith("airport-LIS")) and ok
    var at = lis.place_of(stable_id("a1"))
    ok = check("places: from the family's map cache, by the event's id", len(lis.places) == 4 and at[2] and at[0] == 38.7139 and at[1] == -9.1335) and ok
    ok = check("the hotel is placed; the airport isn't (LIS isn't in the web's table: no made-up place)", lis.hotel.placed and lis.hotel.code == "HB-48213" and not lis.airport.placed) and ok
    # proximity, on the phone
    ok = check("no fix: the manual controls", proximity(Fix.failed("no"), lis, plan, stable_id("a1")).near == NEAR_NONE) and ok
    var near_hotel = proximity(Fix.at(38.7081, -9.1391), lis, plan, stable_id("a2"))
    ok = check("at the hotel's door: the hotel's card", near_hotel.near == NEAR_HOTEL and near_hotel.distance_m < 100, String(near_hotel.distance_m)) and ok
    var near_stop = proximity(Fix.at(38.7125, -9.1310), lis, plan, stable_id("a2"))
    ok = check("in Alfama: the next stop, a walk", near_stop.near == NEAR_STOP and near_stop.on_foot and near_stop.distance_m < 200, String(near_stop.distance_m)) and ok
    var paris = proximity(Fix.at(48.8530, 2.3499), lis, plan, stable_id("a2"))
    ok = check("in Paris: far from the trip", paris.near == NEAR_FAR and paris.distance_m > 1_400_000, String(paris.distance_m)) and ok
    var la = Snapshot.parse(read_text("tests/fixtures/companion/sample-la.json"))
    ok = check("the showcase's sample trip reads and says sample", la.ok and la.sample and la.place == "Los Angeles") and ok
    ok = check("the sample: no made-up codes, no reminders after the trip, the web's sun", la.passes[0].code == "" and la.passes[1].code == "" and len(la.reminders) == 0
               and la.has_sun(1) and la.sun(1).rise_min == 418 and la.days[0].sample) and ok
    var lax = proximity(Fix.at(33.9420, -118.4080), la, la.journey(materialize[KINDS]()), -1)
    ok = check("at LAX (the web's airport table): the arrival card", la.airport.placed and lax.near == NEAR_AIRPORT, String(lax.near)) and ok
    # which trip: the web's id, and a plan kept on the phone only when it is this trip's
    ok = check("the web's trip id is kept (another trip, another id)", lis.trip_id == "92ba97b48e4e" and la.trip_id != "" and la.trip_id != lis.trip_id, lis.trip_id) and ok
    var other = plan.copy()
    other.trip = ""  # (a plan saved without a trip id, as older files were)
    for i in range(len(other.items)):
        other.items[i].id = 10 + i  # (the same first day, none of this trip's events)
    ok = check("a kept plan is this trip's: the same first day and its events (not another trip's, not an empty one)", lis.owns(plan) and not la.owns(plan)
               and not lis.owns(other) and not lis.owns(Journey())) and ok
    ok = check("the road carries the trip's id, kept in the saved plan", plan.trip == lis.trip_id and Journey.from_text(plan.to_text()).trip == lis.trip_id
               and Journey().to_text().find("trip|").or_else(-1) < 0) and ok
    var elsewhere = plan.copy()
    elsewhere.trip = "another-trip"
    ok = check("a plan saved for another trip id isn't this trip's, even with the same events", not lis.owns(elsewhere)) and ok
    ok = check("an empty `trip|` line reads as no id", Journey.from_text("journey 1\nstart|20791\ntrip|\nend|0\n").trip == "") and ok
    var empty = Snapshot.parse('{"trip_id": "t-empty", "journey": {"title": "Lisbon", "place": "Lisbon", "days": [{"label": "Fri 4", "date": "2026-12-04"}], "events": []}}')
    var mine = Journey([JourneyItem(5, 1, 600, 30, "Coffee break", "Added on your phone", 1, False, False, True)], empty.start_day())
    mine.trip = "t-empty"
    var unnamed = mine.copy()
    unnamed.trip = ""
    ok = check("a trip with nothing on the web yet keeps the stops added on the phone (by its id; an unnamed plan can't claim it)", empty.ok and empty.owns(mine)
               and not empty.owns(unnamed), empty.error) and ok
    var odd = Snapshot.parse('{"trip_id": "t|1", "journey": {"title": "Lisbon", "place": "Lisbon", "days": [{"label": "Fri 4", "date": "2026-12-04"}], "events": []}}')
    var odd_plan = mine.copy()
    odd_plan.trip = "t|1"
    ok = check("a trip id with a separator still matches its saved plan", odd.owns(Journey.from_text(odd_plan.to_text()))) and ok
    # what doesn't read
    ok = check("not JSON: refused with why", not Snapshot.parse("<html>").ok and Snapshot.parse("<html>").error.startswith("not JSON")) and ok
    ok = check("the web's refusal (401) is said", Snapshot.parse('{"error": "Sign in on gitaway.me first.", "signin": "https://gitaway.me/signin"}').error == "Sign in on gitaway.me first.") and ok
    ok = check("a trip with no days is refused", not Snapshot.parse('{"journey": {"days": [], "events": []}}').ok) and ok
    # the read and the offline copy
    var r = companion_request(7, "https://gitaway.me/", "session_=abc")
    var cookie = String("")
    for k in range(len(r.names)):
        if r.names[k] == "Cookie":
            cookie = r.values[k]
    ok = check("the read: GET /api/companion with the cookie", r.url == "https://gitaway.me/api/companion" and r.msg == 7 and r.method == "GET"
               and cookie == "session_=abc", r.url) and ok
    ok = check("the cookie goes over https, or plain http only to this machine or the emulator's name for it", cookie_safe("https://gitaway.me")
               and cookie_safe("http://127.0.0.1:5092") and cookie_safe("http://localhost") and cookie_safe("http://10.0.2.2:5001/") and cookie_safe("http://[::1]:80")
               and not cookie_safe("http://gitaway.me") and not cookie_safe("http://127.0.0.1.example.com") and not cookie_safe("http://localhost.example.com")
               and not cookie_safe("ftp://gitaway.me") and not cookie_safe("")) and ok
    ok = check("a look-alike address doesn't fool it: user info names another host, a port is digits", not cookie_safe("http://localhost:80@evil.example/")
               and not cookie_safe("http://127.0.0.1@evil.example") and not cookie_safe("http://localhost:x") and not cookie_safe("http://localhost:")
               and cookie_safe("http://localhost:5001?x=1") and cookie_safe("http://127.0.0.1:5092/api")) and ok
    var plain = companion_request(7, "http://gitaway.me", "session_=abc")
    var sent = False
    for k in range(len(plain.names)):
        sent = sent or plain.names[k] == "Cookie"
    ok = check("over plain http to another machine the read goes without the cookie", not sent and plain.url == "http://gitaway.me/api/companion", plain.url) and ok
    var folder = String("/tmp/mojoui-companion-test-") + String(Int(now_ns() % 1_000_000_007))  # (a folder that isn't there yet: save makes it)
    var raw = read_text("tests/fixtures/companion/lisbon.json")
    ok = check("the snapshot kept whole and read back", save_snapshot(folder, raw) and load_snapshot(folder) == raw) and ok
    # a resync
    var saved = plan.copy()
    saved.items[saved.index_of(stable_id("a1"))].start = 585
    saved.items[saved.index_of(stable_id("a2"))].visited = True
    var added = saved.quick_add(2, "Coffee break", "Added on your phone", 1, 30, 9 * 60)
    var fresh = lis.journey(materialize[KINDS]())
    var kept = merge(saved, fresh, True)
    ok = check("the same road on the web: the phone's plan kept (its nudge too)", kept.items[kept.index_of(stable_id("a1"))].start == 585 and kept.index_of(added) >= 0) and ok
    var moved = merge(saved, fresh, False)
    ok = check("the road changed on the web: the web's times, the phone's stop and stamp kept", moved.items[moved.index_of(stable_id("a1"))].start == 570
               and moved.index_of(added) >= 0 and moved.items[moved.index_of(stable_id("a2"))].visited) and ok
    # the asks
    var sys = SystemAsks()
    sys.open_url("https://gitaway.me/trip/booking?block=b-in", 31)
    sys.copy(32, "HB-48213")
    sys.schedule_notify("stay-in|x", "Check in at AlmaLusa", "From 3:00 PM", 3600, 33)
    sys.cancel_notify("stay-in")
    var asks = sys.take()
    ok = check("open_url, copy, notify, unnotify are asks", len(asks) == 4 and asks[0].kind == ASK_OPEN_URL and asks[1].kind == ASK_COPY and asks[2].kind == ASK_NOTIFY
               and asks[3].kind == ASK_UNNOTIFY) and ok
    ok = check("the lines hosts print", asks[0].line() == "open_url https://gitaway.me/trip/booking?block=b-in" and asks[1].line() == "copy HB-48213"
               and asks[2].line() == "notify stay-in/x in 3600s Check in at AlmaLusa · From 3:00 PM" and asks[3].line() == "unnotify stay-in", asks[2].line()) and ok
    ok = check("a notify's id and delay", asks[2].notify_id() == "stay-in/x" and asks[2].notify_delay() == 3600 and asks[2].msg == 33) and ok
    var go = directions(38.7139, -9.1335, "Castelo de São Jorge")
    ok = check("directions: a geo: link", go == "geo:38.713900,-9.133500?q=38.713900,-9.133500(Castelo%20de%20S%C3%A3o%20Jorge)", go) and ok
    ok = check("directions for Apple Maps and OpenStreetMap", maps_link(go, True) == "https://maps.apple.com/?daddr=38.713900,-9.133500&q=Castelo%20de%20S%C3%A3o%20Jorge"
               and maps_link(go, False) == "https://www.openstreetmap.org/?mlat=38.713900&mlon=-9.133500#map=17/38.713900/-9.133500", maps_link(go, True)) and ok
    ok = check("directions to an address", maps_link(directions_to("Praça do Município 21"), True) == "https://maps.apple.com/?daddr=Pra%C3%A7a%20do%20Munic%C3%ADpio%2021"
               and maps_link("tel:112", True) == "tel:112") and ok
    # the view settings goal 92 adds
    var c = Canvas(3, 1, on_gesture=9, taps=True)
    ok = check("Canvas(taps=True) says so to the hosts", c.nodes[0].spacing == CANVAS_TAPS) and ok
    var s1 = Scroll(Text("a"), height=0, keep="plan")
    var s2 = Scroll(Text("a"), height=0, keep="plan")
    var s3 = Scroll(Text("a"), height=0, keep="map")
    ok = check("Scroll(keep=…) names it; a new name is a new screen (rebuilt: it starts at the top)", s1.nodes[0].hint == "plan" and same_shape(s1, s2) and not same_shape(s1, s3)) and ok
    ok = check("kind words", kind_word("tix") == "ticket" and kind_word("culture") == "see" and kind_word("car") == "plan" and iso_days("2026-12-04") == days_from_civil(2026, 12, 4)
               and iso_days("soon") == -1) and ok
    if ok:
        print("COMPANION SYNC TESTS PASS")
