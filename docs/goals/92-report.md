# Goal 92 report: GitAway Pocket Companion v1.1, live from gitaway.me (2026-11-30)

Base 972bc68e (goal 91), worked on `main` in `../mojo-ui-omxcode` (no worktree); another session merged origin/main into
local main (18c9c75c) while this ran, and goal 92 sits on top of it. travelos: two commits on `master` (f828c621, and the
review's 049ccc33), not pushed, not deployed. Contract: `docs/goals/92.md`. Proof: `docs/goals/92-check.py` (run directly: goal
92 uses no GPU, D-9212). Decisions D-9501–D-9538.

**The ask (owner):** "Complement gitaway.me, never compete with it." Booking, checkout, the matrix and heavy editing stay on
gitaway.me; the phone is for being on the trip: in your pocket, offline, on time, aware of where you are. Bare minimum, but
real: the family's own trip read live from gitaway.me and kept for airplane mode, the phone's feel fixed where goals 90/91's
audits found it wrong, local reminders, opt-in foreground proximity.

| Milestone | Result | Evidence |
|---|---|---|
| M1 travelos `GET /api/companion` | PASS | 21 tests (`tests/test_companion_api.py`); travelos's whole suite 4,487 passed; the two page sweeps list it as JSON; committed f828c621 and 049ccc33, master ahead of origin (not pushed) |
| M2 the phone's feel, in `mojoui/` | PASS | test_companion_sync 52 (travelos's own answers as fixtures), test_journey 52, test_location 33, test_mapview 20; every host's source; components.md current; libc lint clean in the files goal 92 touched |
| M3 `examples/trips` v1.1 | PASS | 1,131 lines, composes only (no drawing calls), every piece it must use in code (not only a comment), no emoji, Heads up in orange |
| M4B builds | PASS | linux, web, ios, sim, android; iPhone binary 39 imports, 0 unresolved, the same 4 KGEN stand-ins; APK both ABIs; no fused-sincos error |
| M4G GTK and the web, 390×844 | PASS | the Sample pill; copy, directions (geo:), gitaway.me, tel:112, reminders asked (titled "Sample · …") and answered; a booking opens gitaway.me; add, take out, undo; the Plan page kept at 271 pt (GTK) and 280 pt (web) across a tap, a booking and an add, the Map tab from 0; airport, hotel, stop and far cards; a day-2 launch opens Plan on day 2; Pack's orange heads-up read from the pixels; light and dark tokens |
| M4L live from a local gitaway.me, then offline | PASS | travelos served by `scripts/gitaway_live.py` (its own app, offline, clock frozen at 2026-12-04 11:50 UTC), a family seeded through its routes; GTK and the web sync 200 (7 events, 3 passes, 3 contacts), keep snapshot.json, show no Sample pill, judge the hotel's door from the family's map cache; with the server stopped a relaunch shows the same words on Today from the kept copy; a resync failing after a live sync says "Offline cache · synced 2026-12-04 11:50 UTC · couldn't reach gitaway.me (HTTP 503)", never Sample; a sample answer from gitaway.me shows the Sample pill and schedules none of its 4 reminders |
| M4S iOS Simulator (owner's Mac, iPhone 18 Pro, iOS 27.2) | PASS | UIPasteboard took the code; provisional notifications granted, all five reminders in the system's pending list, the 10 s one delivered while the app was open; the map, the road and the stamp carry only a tap recogniser; the Plan page kept across rebuilds, Map from the top; malloc's bytes flat over 100 rebuilds (58 to 1,323 bytes a rebuild across three runs, 922 in the last); a real openURL opened Safari; light and dark tokens and the orange heads-up read back; appearance put back, nothing on the Desktop |
| M4A Android emulator (Android 16) | PASS | a real swipe that began on the road canvas scrolled the Plan page 486 px and acted on nothing; pin s8 tapped and selected; a held press stamped; ClipboardManager read back; 5 reminders scheduled (inexact: Android 16 grants no exact alarms by default), the 8 s one posted (in dumpsys notification); tel:112 opened the dialer; the Plan page kept at 371 px after a tap; light and dark strips; notifications refused for good: all 5 reminders answered "notifications are off for this app"; a real restart of the emulator put the 4 reminders still to come back (in dumpsys alarm), the one due during the restart posted late |
| M4R nothing older broke | PASS | goal 84 M1, 88 M1, 90 M1T M1M M1J M1H M1K, 91 M1 (rerun after the review's fixes) |
| M4P the owner's iPhone | BLOCKED | `scripts/iphone-trips` valid and guiding goal 92's flow; its judge right on 7 fixtures. Owner: plug in the iPhone, run `scripts/iphone-trips` |
| M5 report and review | PASS | this report, EXPERIMENTS.md, D-9501–D-9538; a fresh reviewer's round 2: PASS |

The iOS Simulator, light: ![Simulator light: Today, Plan, Map zoomed to the hotel's area, Pack](92/sim-strip-light.png)

The iOS Simulator, dark: ![Simulator dark: Today, Plan, Map, Pack](92/sim-strip-dark.png)

Android, light: ![Android light: Today (a stamp, Copied), Plan on day 2, Map, Pack](92/android-strip-light.png)

Android, dark: ![Android dark](92/android-strip-dark.png)

Live from a local gitaway.me (GTK): the family's own Lisbon trip, no Sample pill, "Synced · offline ready", at the hotel's
door; then the same trip from the kept copy with the server stopped:
![Live Today, live Plan (the sun computed from the hotel's place), Today offline from the kept copy](92/live-strip.png)

## What landed
**travelos (`gitaway/companion.py`, `gitaway/pages/companionapi.py`):** one read-only JSON answer the phone keeps whole.
`journey` is `journey.data(...)` exactly (one journey model); `today` adds the phase, what's next, check-in opening, heads-ups
only from a real MET Norway forecast, the ride link, the airport and hotel with coordinates only from travelos's airport table
or the family's own map cache (never a network call), and the place's UTC offset (the phone's clock offline); `passes` carry
the booking's own codes, its page on gitaway.me, the address, and wallet links only where the vendor's credentials are set
(else `wallet_soon`); `sos` is 911 or 112 by the trip's clock (none we can't vouch for), tonight's hotel, the rental counter
and the family's numbers; `reminders` are the bookings' own times still to come (check-in opening and the airport buffer as
travelos's labelled estimates, hotel check-in and check-out, tickets). The family's session cookie is the key; signed out is
401 JSON, no trip 404 JSON, never a redirect. Any catalog booking, the showcase's sample trip or a `SAMPLE-` code is
`sample: true`.

**The framework (components first):**
- `Canvas(taps=True)`: taps and presses only, a swipe scrolls the page. UIKit attaches only the tap recogniser (touchesBegan,
  Ended and Cancelled still bring PRESS, RELEASE and CANCEL), Android lets the ScrollView take the drag (MojoActivity no longer
  asks every canvas's parent not to intercept), the web says `touch-action: pan-y` and sends CANCEL on `pointercancel`, GTK and
  AppKit let the wheel scroll. Canvases that pan and pinch keep their recognisers.
- `Scroll(keep=name)`: the offset survives a rebuild under the same name (UIKit's contentOffset, Android's scrollY put back
  before the first draw, the web's `data-keep` around the root's swap; GTK's partial rebuild already kept it); a new name (a tab)
  starts at the top.
- UIKit lets a replaced screen go: every view the build makes is held by one array per screen, emptied a run-loop turn after
  the next screen replaces it (never in the middle of a control's own action). Before, `show()` released nothing: each rebuild
  kept a whole screen alive, its canvases' pictures included (a 358×300 pt map at 3× alone is about 1.2 MB a rebuild).
- New system asks on every host: `sys.open_url` (UIKit's openURL:options:completionHandler:, Android's ACTION_VIEW, GTK's
  GtkUriLauncher, a new tab, NSWorkspace; `directions()` gives a geo: link that iOS opens in Apple Maps and desktops in
  OpenStreetMap), `sys.copy` (UIPasteboard, ClipboardManager read back, GdkClipboard, navigator.clipboard, NSPasteboard),
  `sys.schedule_notify`/`cancel_notify` (UNUserNotificationCenter with a time-interval trigger and a banner while the app is
  open; AlarmManager, a channel and POST_NOTIFICATIONS on Android; desktop and web answer why they keep none). Each prints one
  `ASK:` line from `SystemAsk.line()` on every host.
- `mojoui/companionsync.mojo`: reads the snapshot (never raises), keeps it whole, turns the road into a `Journey` (which
  remembers its trip's id, `Journey.trip`), sends the family's cookie only over https (`cookie_safe`), merges a resync (the phone's plan kept while the road is unchanged; added stops and stamps carried over when it changed) and judges
  proximity on the phone (hotel within 500 m, the airport within 3 km, else the next stop or "far").
- JourneyStrip: the chosen stop's pill has its own lane under the hour numbers (it covered them), and the line for now stops
  3 pt short of any temperature, rain or sunrise/sunset label (it ran through "16°"); geometry functions the tests check over
  every stop and every quarter hour. A day whose sun the web doesn't know draws a plain day's sky.
- `location.distance_text`: a walk only within 30 minutes ("7.7 km away", never "121 min walk").
- `MapView.zoom_to` (a stop's area; pins outside it stay off the map and can't be tapped); eight Lucide icons.

**The app (`examples/trips`, one file, composes only):** reads `GET /api/companion` (GITAWAY_URL and GITAWAY_COOKIE, or
`server.txt`), keeps `snapshot.json`, and otherwise shows a bundled Lisbon trip written in gitaway.me's own schema with the
Sample pill on every screen. Today: status (Synced · offline ready / Offline cache / Sample trip), Locate me judged on the
phone with Up next / Arrival / Hotel pills, passes with Copy code, Directions, Open on gitaway.me and Wallet · Soon, Who to
call, on-time reminders (automatic for a synced trip, a tap for the sample) and Live flight alerts · Soon. Plan: the day is
always the chosen stop's (it opened on day 1 with a day-2 stop chosen); a booking shows "Open booking on gitaway.me" instead of
nudges that refused; a stop added on the phone can be taken out and put back. Map: Fit all / Zoom to area, honest distances,
Directions. Pack: the heads-up in orange.

## Found by running and looking (not by reading)
- **GTK crashed** (index out of bounds in `wait_partial`) when four reminder answers came in at once: GTK runs asks before
  `apply()` has applied the change that made them, and an answer given at once re-entered it. Answers known at once now go out
  on the next idle turn (D-9514); share's and locate's answers had the same latent fault.
- **The web answered only the first of four reminders**: asks sharing one answer message overwrote each other's slot (D-9515).
- **"Midnight sun: no sunset"** on the synced trip's Plan: travelos has no weather station for Lisbon, so no sun; the strip
  read "unknown" as midnight sun. Now nothing is claimed, and the phone computes the sun from the hotel's place (D-9517).
- **Missing icons** drew GTK's placeholder (D-9521); the Android checks' own lookups (tags as descriptions, buttons off screen,
  the launcher's boot race) were the checker's faults, fixed there.

## Review
**Round 1 (fresh `reviewer`, omxcode d14bba98 + travelos f828c621): NEEDS WORK.** One must-fix, five should-fix, seven nits.
What changed (D-9523–D-9534):
- **Must fix: made-up reminders became real notifications.** The catalog's sample trip gave six reminders ("Be at SFO by
  6:05 AM") that a phone would have scheduled with no Sample wording. Root cause fixed on the server (a sample snapshot answers
  no reminders, with a test); the phone schedules nothing on its own while `snap.sample` (an older kept copy could still carry
  them); the bundled sample's reminders stay a tap, each titled "Sample · …" (D-9523). M4L serves a sample answer with four
  reminders and checks that none is asked for.
- Wallet links signed for two weeks (the email's ttl), not a page's hour, since the phone keeps them offline (D-9524).
- A resync failing after a live sync said "Sample trip" over the family's own trip: it now says "Offline cache · synced … ·
  couldn't reach gitaway.me (…)", proved in M4L with a stand-in that answers travelos's Lisbon answer once, then 503 (D-9525).
- Android: a refused permission is now heard (the asks made while the dialog is up are answered when the person decides), and
  reminders survive a restart (`MojoActivity$Boot`); cancelling no longer clears notifications already delivered. M4A refuses
  the permission for good and restarts the emulator for real (D-9526, D-9527).
- Server paths now tested: ticket passes and their reminder, a cancelled stay, the places map, a sample trip's empty reminders
  (travelos: 21 tests in `tests/test_companion_api.py`).
- Nits fixed: the session cookie goes only over https or to this machine (`cookie_safe`, D-9528); at most the soonest 60
  reminders (iOS keeps 64), one UIKit completion block, the right block signature (D-9529); the web says "handed to the
  browser" (D-9533); M3's required pieces must be in code, not comments (D-9534). Also found while fixing: a plan kept on the
  phone is used only for its own trip (`Snapshot.owns`, `trip_id`, D-9530).
- Decided, not changed: the check's reminder seam stays (only root or the Simulator's container can write it, D-9531); a hotel
  booked with only a date keeps travelos's own 15:00 check-in, as gitaway.me shows it (one journey model, D-9532; a follow-up
  for travelos below).

**Round 2 (another fresh `reviewer`, omxcode d445dbe2 + travelos 049ccc33): PASS.** It checked each round-1 fix against the
code and the checks' logs (the stand-in server's sample answer and failed resync, the refused permission, the real restart) and
found no must-fix. Its three should-fix items and two of its nits were fixed anyway, then everything rerun:
- `cookie_safe` let `http://localhost:80@evil.example/` through (user info names another host): it now reads only the address's
  authority, refuses user info and wants a port in digits (D-9535).
- `owns()` dropped the stops added on the phone for a trip with nothing on the web yet: a plan now remembers its trip
  (`Journey.trip`, saved as a `trip|` line only when set), and owns() trusts it (D-9536).
- Android kept a reminder's fields apart with newlines a title could carry: now the unit separator; a reminder under two hours
  late is posted at boot on purpose (D-9537). A failed resync whose live answer couldn't be kept says "not kept on this phone"
  (D-9538).
- The 15:00 decision was judged acceptable for v1.1 as long as it stays a follow-up (it does, below).

**Round 3 (a fresh `reviewer` on f9e05746 alone, the fixes made after round 2's PASS): PASS.** Taken from its minor notes: a trip
id is compared as the plan file saved it (a `|` in an id would never have matched), with tests for that and an empty `trip|`
line; reminders kept by this goal's first build (never shipped) are dropped at a restart, said in D-9537.

## Honest limits
- **No phone in a hand.** The Simulator and the emulator ran everything; a real finger's swipe over a canvas was proved on
  Android with real `adb` swipes, and on iOS by the recognisers each canvas carries (UIKit's touches can't be synthesized
  without private API). M4P waits on the owner.
- **The phone's key is the session cookie** (an env var or `server.txt`): there is no sign-in flow on the phone yet; passkeys
  for the phone are the next step. The phone reads; it never writes to gitaway.me.
- **A synced Lisbon trip has no arrival card from proximity:** LIS isn't in travelos's airport table, so the snapshot carries no
  airport place (nothing is guessed); the Arrival pill still opens the card by hand. The sample carries Lisbon's airport.
- **Wallet is "Soon"** until gitaway.me has Apple/Google Wallet credentials; live flight alerts are "Soon" (no push service).
- **Reminders:** iOS asks the person with the system's dialog on a phone; the Simulator's checks ask for provisional delivery.
  Android 16 grants no exact alarms by default, so reminders are inexact (near the time, not to the second). Desktop and web
  keep none and say so. A synced trip's weather is gitaway.me's own (no hours for typical or sample days, as journey.py rules).
- **The web's kept scroll** can move further down after an add (the browser keeps the tapped, now lower, button in view); it
  never jumps back to the top.
- The leak check measures malloc's bytes over 100 rebuilds after a warm-up; it doesn't count views one by one.
- **A hotel booked with only a date** shows travelos's own 15:00 check-in (its import's rule) on the phone, in its reminder
  too, because gitaway.me's Today and calendar say the same. Marking such a time "usually from 3 PM" is a travelos change
  (tripimport), outside this goal's one endpoint.
- The cookie goes only over https (or to this machine and the emulator's 10.0.2.2 for checks); a plain-http address elsewhere
  syncs without it and says why.

## What this means for GitAway
The companion is now a real read of the family's trip, not a demo: one endpoint on gitaway.me, one JSON the phone keeps,
and a phone app that works with the network off, tells you where you are against your own hotel and next stop, copies the code
the desk will ask for, routes you there, calls the hotel or 112, and reminds you on time without a push service. Everything
that changes a booking opens gitaway.me. Next: a phone sign-in (passkeys) instead of a pasted cookie, Wallet credentials on
the server, LIS and other airports in travelos's table, and the owner's run on a physical iPhone.

Reviewer: PASS
