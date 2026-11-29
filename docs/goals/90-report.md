# Goal 90 report: the flagship iPhone-first GitAway Pocket Companion (2026-11-29)

Base f17f034c (goal 89), worked on `main` in `../mojo-ui-omxcode` (no worktree). Contract: `docs/goals/90.md`.
Proof: `docs/goals/90-check.py` (run directly while `scripts/gpu-free` refuses: dictation holds GPU 0, D-9212).
Decisions D-9301–D-9320.

**The owner's critique of goal 89:** "looks basic: it proved the point rather than actually building the real app";
"don't confuse mobile apps with web apps"; iPhone first, in GitAway's exact V2 Stage look; planning is the phone's #1 tool.
**What changed:** the same `examples/trips` is now a four-tab companion (Today, Plan, Map, Pack) that you use with a thumb:
hold to stamp a stop visited, nudge a stop a quarter hour, watch booked times refuse with a warning buzz, drop a coffee
into the day's gap, tap a numbered pin on a schematic Lisbon map. It wears GitAway's V2 Stage in light and slate night on
the iPhone Simulator, GTK and the web, and runs the same flow on Android (unstyled there, for now).

| Milestone | Result | Evidence |
|---|---|---|
| M1T GitAway's V2 Stage, honoured by UIKit | PASS | `tests/test_gitaway_theme.mojo` 18/14 (every token, WCAG ≥ 4.5 both modes); UIKit paints roles, follows light/dark; pixels read back in M3S |
| M1M A pocket map you tap | PASS | `tests/test_mapview.mojo` 17/12 (hit on every drawn pin, no overlap, bubble off its neighbours, the Tagus drawn) |
| M1J Journey planning | PASS | `tests/test_journey.mojo` 44/16 (Lisbon 07:39 / 17:15 vs timeanddate's 07:38 / 17:14; polar night; nudges, clashes, saved first day, cut files refused, TripClock, EU summer time), `tests/test_forecast.mojo` 11/10 |
| M1H Hold to stamp | PASS | `tests/test_hold.mojo` 24/8 (goal 84's 8 Hold cases + 16 HoldStamp) |
| M1K Pocket kit and matrix | PASS | `tests/test_pocket.mojo` 13/8; components.md current and listing every piece; libc lint clean in the touched mojoui files |
| M2 The Pocket Companion | PASS | `examples/trips/app.mojo` 691 lines, composes only (no drawing calls), four tabs, every component it must use |
| M3B Builds | PASS | linux, web, ios, sim, android; iPhone binary 40 imports, 0 unresolved, the same 4 KGEN stand-ins; APK with both ABIs |
| M3G GTK and the web, 390×844 | PASS | a 100 ms tap refused, the hold stamped at 503 / 502 ms (light, then success); castle 09:30→09:45; the check-in refused with a warning; Coffee at 12:00; pin 8 tapped at its reported place after a relaunch that restored everything; the next day's launch keeps the stamp (today=2, next = Pastéis); rain heads-up and Pack's reminder; Paris "1,453 km from Lisbon", no dot; Chromium's own navigator.geolocation; dark `#161618` / `#222225` |
| M3S iOS Simulator (owner's Mac, iPhone 18 Pro, iOS 27.2) | PASS | CoreLocation near Alfama; real `api.open-meteo.com` 200 (3 days, 72 hours); stamp, nudge, refused booking, coffee; pin 8 after a relaunch that restored it all; light and dark tokens read from the pictures; 11 shots; appearance put back; nothing on the Desktop |
| M3A Android emulator (Android 16) | PASS | real Open-Meteo over HTTPS; the four tabs; LocationManager's fix through the runtime permission dialog; HAPTIC lines; packing restored after a force-stop |
| M3R Nothing older broke | PASS | goal 84 M1 (hello and phonecheck rebuilt for six targets on the new UIKit host), 88 M1 M5T, 89 M1 M2; `scripts/iphone-trips` valid, its judge right on 8 fixtures |
| M4 Report and review | PASS | this report, EXPERIMENTS.md, D-9301–D-9320; reviewer PASS (round 2) |
| M5P The owner's iPhone | BLOCKED | owner: plug in the iPhone, run `scripts/iphone-trips` (it walks Today's hold, Plan's +15m, a pin, Pack, a relaunch) |

![The iOS Simulator, light: Today, Plan, Map (a pin tapped), Pack](90/sim-strip-light.png)

![The iOS Simulator, dark (the Simulator's system appearance, read at launch): Today, Plan, Map](90/sim-strip-dark.png)

## Why goal 89 looked plain, and the fix
The iPhone host painted **none** of a theme's roles. GTK and the web have written a theme's Look (cards, pills, type) as
CSS since goal 32 and the Mac paints it on layers, but UIKit read only the palette: every card was a bare stack on grey.
UIKit now paints a role's box and type (fill, continuous corners with pills clamped after layout, rings as borders, the
widest shadow, padding, least height; the type scale, then the nearest role's font, size, weight, ink and tracking), a
button wearing a role takes its fill, ring, ink, type and height, and the app hears the system's light or dark at launch
and when it changes (D-9306, D-9307). Every later visual bug below was found by looking at the Simulator's pictures, not
by a check: the checks passed while content overflowed cards by their padding, a row's title sat at 99 pt (UIKit's own
`UISV-text-width-disambiguation` caps each wrapping text in a stack at 1/N of it; a new `layout:` test step printed the
constraint) while a tag and a lock icon stretched, and the hold-to-stamp pill stayed full after a stamp.

## What landed (framework first; the app only composes, 691 lines, no drawing of its own)
- **`themes/gitaway_v2.mojo`** (D-9301): v2-tokens.css's Stage, light and slate night; the kinds' colours (see, food,
  flight, stay, ticket), the map's land/water/road, the planner's sky; the `pocket-*` roles (cards, the focal card's ink
  ring, the dark pass, pills, kind tags, callouts, rows). 18 tests: every token, WCAG ≥ 4.5 for words in both modes.
- **`mojoui/pocket.mojo`**: PocketCard, FocusCard, KindTag, PillRow, StatusPill, PassCard, KeyValue, Callout, CheckRow,
  ProgressSummary, SectionLabel, PocketButton, CtaButton, IconButton, ActionRow.
- **`mojoui/journey.mojo`** (D-9303, D-9304): Journey (nudge in quarter hours, bookings locked, quick add into the first
  open gap, stamps, counts, a saved text that round-trips) and JourneyStrip (sunrise to sunset as night, dawn and day,
  the sun's arc and where it is now, hourly temperatures, a rain curtain, the road with each stop on a bar as long as it
  lasts, locks on bookings, the chosen one raised; hit_test for a stop or a free quarter hour); TripClock (the trip's own
  dates and clock). 44 tests with sun.mojo's.
- **`mojoui/sun.mojo`**: sunrise and sunset on the phone (NOAA's equations; polar night and midnight sun said as such):
  Lisbon 2026-12-04 07:39 / 17:15 against timeanddate.com's 07:38 / 17:14; dates and durations in words.
- **`mojoui/forecast.mojo`**: Open-Meteo's daily and hourly forecast for the trip's own dates, rain windows, WMO codes.
- **`mojoui/mapview.mojo`** (D-9305): numbered pins in their kind's colour (visited: a tick; selected: haloed, its name in
  a bubble), pushed apart pairwise so none overlap (a leader back to the true place), a schematic ground with water
  polygons (the Tagus), the route on a road casing, a haloed live dot, `hit_test` (a 44 pt target where a pin is drawn).
  17 tests; goal 39/88/89's API unchanged.
- **`HoldStamp`** in `mojoui/hold.mojo` (D-9308): a press buzzes light, half a second stamps with the finger still down
  (success), a quick tap is refused, a cancel does nothing; the hold ends when it stamps (its lift may land on a rebuilt
  screen) and the next press starts afresh. Goal 84's eight Hold cases kept beside 16 new ones.
- **`mojoui/devicefile.mojo`**: checklists kept as `name=1|0` lines (`read_checks`, `write_checks`), writes that land
  whole or not at all (`write_text_atomic`). **`mojoui/location.mojo`**: `short_distance`. The canvas font: Latin-1.
- **UIKit** (`mojoui/hosts/uikit.mojo`): the theme's roles, light/dark from the window scene, a lone grower's holder and
  pull, hugging siblings, pills that never wrap, round icon buttons, `tapat:` and `layout:` test steps.

## Review round 1 (NEEDS WORK) and what changed
A fresh reviewer read f17f034c..3b102a9d and found real bugs the checks hadn't driven:
- **Stamps moved days after midnight** (must fix): the sample's days are "today and the next two", and the saved plan
  kept only day numbers, so tomorrow's launch showed today's stops as visited. The plan now keeps its first day
  (`start|…` in `journey 1`); M3G relaunches at 2026-12-05 11:50 and wants the stamp kept, `today=2`, next = Pastéis.
- **The rain heads-up looked at the whole evening** (must fix): a 09:30 stop said "rain from 21:00". Now a stop's own
  hours (`Forecast.rain_from(day, from, until)`), with `tests/test_forecast.mojo` and a rain run in M3G.
- **D-9302 overclaimed** (must fix): goal 89 had proved Android's LocationManager, its haptics and the browser's own
  geolocation, which goal 90's checks no longer drove. Re-proved, not reworded away: M3A taps Locate me through the
  runtime permission dialog (`adb emu geo fix`) and reads HAPTIC lines; M3G answers navigator.geolocation in Chromium.
- Should-fixes, all done: Lisbon's clock offline (the EU summer-time rule until Open-Meteo says its offset), the trip's
  today from Lisbon's date (`journey.TripClock`); 44 pt pills and row titles; a nudge never lands on a booking
  (`NUDGE_CLASH`); the hold stamps the stop it began on; plan files written whole (`write_text_atomic`) and refused when
  cut short (an `end|n` line); "12 km from you" instead of "12 km away from you"; pill corners re-clamped after words
  change; the generic planner maths moved into `mojoui.journey` (`TripClock`, `next_open`); the canvas font gained
  Latin-1's letters ("Belém", not "Belem", in the map's bubble). Not changed, with reasons (D-9318): the corner-style
  constant (-1 is UIKit's Fixed), pin numbers following the walking order, the strip's three rows.

## Review round 2 (PASS)
A second fresh reviewer read f17f034c..6fa9de6d: all five round-1 fixes correct and complete, nothing new to fix. Its
two minor should-fixes were taken (D-9319): a refused plan file is logged, not silently dropped; a saved item running
past midnight is refused. Re-run after them: M1J (45 tests), M2, M3B, M3G, M3S, M3A. M3A met a freshly booted
emulator's launcher covering the app (a boot race, twice in five runs); it now brings the app to the front before
tapping (D-9320) and passed.

## The app, screen by screen
- **Today:** the trip and day, where you are ("Near Alfama · 100 m to next stop", or "1,453 km from Lisbon"), the round
  Locate button; the focal **Up next** card (kind, time, walk from your fix, when, a rain heads-up from the hourly
  forecast, **Hold to stamp visited**); the booked flight and hotel as dark passes kept on the phone; three days of weather.
- **Plan:** day pills; the JourneyStrip; the chosen stop's card with **−15m / +15m / Stamp visited** (a booking answers
  "Booked: its time comes from the booking" and buzzes a warning); the day's list (tap a row to choose it); quick add
  (Coffee, Viewpoint, Dinner) into the next gap, or at a quarter hour tapped on the road.
- **Map:** All / Day 1–3, the schematic map, tap a pin: its card shows the walk from you and the same actions.
- **Pack:** "n of 8 packed" over a bar, a weather-smart reminder (rain on a day, cool evenings), grouped rows to tick.
Retimes, added stops, stamps and packing are saved on the device and come back on the next launch.

## Honest limits
- **No phone in a hand.** The Simulator ran UIKit, CoreLocation and real HTTPS; no haptic was felt (no taptic engine in
  the Simulator). M5P waits on the owner: plug in the iPhone and run `scripts/iphone-trips` (it now guides goal 90's flow).
- The clock is pinned so "Up next" is the same each run: GTK and the web at 2026-12-04 11:50 (the stand-in forecast's
  dates), the Simulator at today's 11:50 UTC (Open-Meteo answers only near today). Unpinned, the sample trip's days are
  today and the next two, kept once it starts (D-9303, D-9312). The trip is a sample in the
  source: GitAway still needs a small trips API, sign-in, and photos.
- Android runs the whole flow on the emulator (M3A), but looks unstyled: its host paints no theme roles, shows icon
  names as words and centres labels (goal 89's host debt, `docs/goals/90/android-today.png`); untouched tonight by the
  owner's call. The same role painting UIKit gained is the fix.
- The map is schematic and offline (no tiles, no street names).
- UIKit's role painting covers what these screens use; line heights, dashed outlines and inset highlights aren't painted.
- What the checks don't drive: switching light/dark while the app is open (the scene's trait registration: built,
  only the launch-time appearance is proved); a real finger's hold on a touchscreen (the Simulator's steps enter where
  touches do); Dynamic Type sizes; VoiceOver on the drawn canvases (they carry labels).

## What this means for GitAway
The Pocket Companion can be one omxcode file that looks like gitaway.me on an iPhone, in light and dark, with the
phone-native things a web view does badly: a hold that buzzes, a planner you nudge with a thumb, offline passes, a map you
tap, daylight computed on the device. What GitAway needs next for a real companion: a small JSON API on gitaway.me for
the user's trips (stops, bookings, packing), passkey sign-in (goal 86), map tiles on phones, and a run on the owner's phone.

Reviewer: PASS (a fresh reviewer, round 2, over f17f034c..6fa9de6d; round 1 NEEDS WORK: stamps moving days after midnight, the rain heads-up scanning the whole evening, D-9302 overclaiming, and eight should-fixes, all fixed in 6fa9de6d, D-9312–D-9318; round 2's two minor should-fixes taken after it, D-9319)
