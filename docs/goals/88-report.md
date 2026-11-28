# Goal 88 report: a real travel app on a real iPhone (2026-11-28)

Base 8b8f0653 (goal 84), branch `goal-88-iphone-trips`, worktree `../mojo-ui-g88`. Contract: `docs/goals/88.md`.
Proof: `scripts/check 88` (`docs/goals/88-check.py`). Decisions D-9101–D-9113.

**The question (owner):** can omxcode make a travel app that runs on a real iPhone, independent of GitAway's web code?
**Answer so far:** yes on everything a machine can prove alone (Linux, the web, the iOS Simulator through UIKit's real
host with real HTTPS). The physical phone is one owner step away (M5); nothing found so far says it will fail.

| Milestone | Result | Evidence |
|---|---|---|
| M1 Framework pieces | PASS | `devicefile.read_text`/`read_bytes`/`data_dir`, `mojoui.applog` (NSLog on Apple), `MapView.planned()`; `tests/test_devicefile.mojo` 6/6 (write, read back, missing, empty, 64 KB, data_dir); components.md current |
| M2 The app builds everywhere | PASS | `examples/trips/app.mojo` 304 lines, draws nothing itself; linux, web, ios, sim built; iPhone binary: 36 system imports, 0 unresolved, the same 4 KGEN stand-ins as goal 84 |
| M3 GTK and the web, 390×844 | PASS | four equal tabs (97–98 px, 56 tall), 3 days and 9 stops, the map 358 px wide with its route in the accent, the weather's numbers exactly the served ones, packing restored on a second launch |
| M4 iOS Simulator (owner's M4, iPhone 18 Pro, iOS 27.2) | PASS | real `api.open-meteo.com` 200 with 3 days (17/12, 19/12, 16/10 °C), map 370 pt, packing restored after relaunch from the container's Library/Application Support, 10 applog lines read back from the unified log, 4 UIKit screenshots |
| M5 The owner's physical iPhone | BLOCKED | owner: plug the iPhone into this Linux PC by USB, unlock it, run `scripts/iphone-trips` (Apple ID sign-in once, then tap through the four tabs) |
| M5T M5's parser on fixtures (added after review) | PASS | a good phone log passes, six bad ones fail, the wizard strips the phone's name |
| M6 Report and review | PASS | this report, EXPERIMENTS.md, D-9101–D-9113, reviewer below |

![The app on the iOS Simulator: Days, Map, Weather, Packing](88/sim-strip.png)

## What it took (all in the framework; the app only composes)
- **A log a phone shows** (`mojoui.applog`): on a physical iPhone `print` goes nowhere. NSLog, called with the line as its
  format (no varargs), reaches the console Linux reads over USB.
- **Reading files** (`devicefile.read_text`) and **a place to keep them** (`data_dir`: Library/Application Support on Apple,
  kept and backed up; tmp/ isn't).
- **A planned route** on `MapView` (drawn in the accent, not as "flown so far").
- **UIKit parity with GTK** (D-9110): leading-aligned text and list rows, legible captions, the `circle` icon. The first
  Simulator pictures showed every row centred and grey; the checks passed anyway, so the pictures caught it.

## Honest limits
- **Not yet on a physical iPhone** (M5). Taps on a physical phone can't be scripted from Linux; the owner taps, the
  phone's console proves each step (D-9106).
- **One forecast timeout in six fresh Simulator installs** (D-9111): "timed out after 15000 ms", while the relaunch a
  moment later answered in ~160 ms. Not explained yet; the app shows the failure and has Refresh.
- The map is offline (no tiles, D-9101) and the trip is a sample in the source (D-9104): no backend, by design.
- omxqua on UIKit is the skinned native look (Inter, palette colours on UIKit controls), not a pixel copy of GTK's.
- Numbers on the map overlap where stops are close (Alfama's 1–3).

## What this means for GitAway's phone app
GitAway stays a FastHTML web app. If M5 passes, a GitAway phone app in omxcode is realistic as a thin client: the
screens here (trip days, map, weather, a saved checklist) are GitAway's trip calendar and itinerary in miniature, and
the same file runs on Linux, the web and the iPhone. What it would still need: a small JSON API on gitaway.me (trips,
stops, photos), sign-in on the phone (goal 86's passkeys, needs a paid Apple developer account), map tiles
(`mojoui.tripmap` exists; on iPhone it needs a tile fetch through NSURLSession and testing), photos (goal 85's camera),
and push for invites (goal 87). Android needs TLS first (goal 84's limit).

Reviewer: PASS (a fresh reviewer, round 2, over 8b8f0653..ec4d203f; round 1 NEEDS WORK: the phone log kept the device name and a failed crash read counted as 0, fixed in D-9112, D-9113)
