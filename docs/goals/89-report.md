# Goal 89 report: native phone sensors, Android parity and the omxqua Pocket Companion (2026-11-28)

Base 0faa03cc (goal 88), worked on `main` in `../mojo-ui-omxcode` (no worktree). Contract: `docs/goals/89.md`.
Proof: `docs/goals/89-check.py` (run directly while `scripts/gpu-free` refuses: D-9212). Decisions D-9201–D-9216.

**The question (owner):** can GitAway's Pocket Companion be native omxcode on iPhone *and* Android, with what a WebView
can't do cleanly (haptics, geolocation) and Android at parity (HTTPS)?
**Answer:** yes, on everything a machine can prove: the same `examples/trips` file locates itself through CoreLocation on
the iOS Simulator and LocationManager on the Android emulator, fetches live HTTPS weather on both, buzzes on both, and
runs on Linux and the web for fast testing. No phone has been in a hand yet.

| Milestone | Result | Evidence |
|---|---|---|
| M1 Android HTTPS and haptics | PASS | `mojoui/http_android.mojo` (HttpURLConnection through JNI from the worker); `tests/test_android_wire.mojo` 12/12; hello's APK; libc lint clean in the 17 mojoui files touched |
| M2 `mojoui.location` | PASS | `sys.locate` on GTK, web, UIKit, Android, the Mac (honest "not yet"); `tests/test_location.mojo` 27/25; components.md current |
| M3 trips as the Pocket Companion | PASS | 392 lines, draws nothing itself; built linux/web/ios/sim/android; iPhone binary 38 imports, 0 unresolved, KGEN 4; APK both ABIs with the new `answer` and `JNI_OnLoad` exports |
| M4G GTK and the web, 390×844 | PASS | located at the castle → stop 1 at 0 m; Paris → "Lisbon is 1,453 km away", no dot; the dot is 94 px in a 12×10 box of the map; the browser's own navigator.geolocation → stop 2; goal 88's facts (tabs, stops, weather numbers, packing restored) |
| M4A Android emulator (Android 16) | PASS | real `api.open-meteo.com` 200 with 3 days over HTTPS (HttpURLConnection); `adb emu geo fix` at the castle, the runtime permission dialog shown and its "While using the app" tapped, LocationManager → stop 1 at 0 m; the dot drawn; 3 `HAPTIC:` lines (`view=true`); packing restored after a force-stop; goal 7's Android M2–M5 (hello, gallery, todo, layout vs GTK) still pass |
| M4S iOS Simulator (owner's M4, iPhone 18 Pro) | PASS | CoreLocation (`simctl location`) → stop 1 at 0 m, the dot drawn; real `api.open-meteo.com` 200 with 3 days (16/10, 15/8, 13/10 °C); packing restored on relaunch; 13 `TRIPS:` lines in the unified log; nothing left on the Desktop |
| M4R Nothing older broke | PASS | goal 84 M1 (12 builds, audits) and goal 88 M1, M2, M3, M5T |
| M5 Report and review | PASS when the reviewer line below says so | this report, EXPERIMENTS.md, D-9201–D-9216 |

Pictures (`docs/goals/89/`): GTK and the web `{gtk,web}-{days,map,map-far,far,weather,packing}.png`; Android
`android-{days,map,weather,packing}.png`; the Simulator `sim-{days,map,weather,packing}.png`.

![iOS Simulator: Days after Locate me](89/sim-days.png)

## What landed (framework first; the app only composes)
- **Android HTTPS** (`mojoui/http_android.mojo`, D-9201, D-9202, D-9211). JNI_OnLoad keeps the VM and a global reference
  to MojoActivity in `MOJOUI_JNI`; a request's worker attaches, calls `MojoActivity.http(method, url, headers, body,
  timeoutMs)`, gets one byte[] back (status, why, headers, body), detaches. The OS's TLS and trust store; the whole
  exchange bounded by the request's timeout. http:// stays on sockets. The manifest asks for INTERNET.
- **Android haptics** (D-9209): `performHapticFeedback`, `VibrationEffect` when the view refuses, logged.
- **Location** (`mojoui/location.mojo`, `SystemAsks.locate`, D-9203–D-9208): `Fix`, `metres` (haversine), `walk_minutes`,
  `distance_text`, `nearest`. UIKit: CLLocationManager, loaded at run time, when-in-use authorization, one
  `requestLocation`, the coordinate read through KVC (no struct across the FFI); Info.plist's
  `NSLocationWhenInUseUsageDescription`. Android: LocationManager, the runtime permission dialog, GPS then network,
  last-known after 20 s, answered through the new generic `MojoActivity.answer`. The web: navigator.geolocation and
  `/answer`. `MOJOUI_TEST_LOCATION`: the Runtime answers, on every host.
- **Smaller:** `MapView.at(…, fit=True)`; applog → logcat on Android and XDG_DATA_HOME → the app's files folder (D-9210);
  `DRIVE_GEO` in the web driver; `_asin` in our iOS/macOS libSystem stubs (D-9213); AppKit's proc_pidinfo through
  mojoui.libc (D-9215).

## Honest limits
- **No phone in a hand.** The Simulator and the emulator ran the real OS APIs, but no haptic was felt and no real GPS
  answered; the Simulator has no taptic engine, the emulator no motor.
- **Android host debt** (seen in `android-days.png`, D-9214): ICON_ONLY buttons show their title ("Visited 1") instead of
  an icon; a two-line caption inside a row is clipped; text is centred where GTK and UIKit lead (UIKit got this in
  D-9110, Android hasn't). Functional, not yet at the iPhone's polish.
- Location is one fix per ask (no tracking); GTK and the Mac have no location (honest answers).
- Android's `stream()` hands SSE over at the end, as Apple's does; HttpURLConnection has no PATCH (it comes back as an
  error); a page reloaded mid-locate leaves the app on "Finding you…" until the next tap.
- A last-known fix counts only when under 10 minutes old; on Android the 20 s limit also covers an unanswered permission
  dialog (review round 2).
- Every Android app's manifest now lists location and vibrate permissions (the template is shared); a per-app list is
  later work.
- `scripts/check` refused (the resident dictation service holds 4.6 GB of GPU 0); the checker ran directly (D-9212).
- What the checks don't drive: a superseded locate on Android or UIKit, a GET with a body on Android, the JNI path from a
  thread Java already owns. Each is fixed by reading (review round 1, D-9216); only the paths M4A and M4S run are proven.

## What this means for GitAway
The Pocket Companion can be one omxcode file on iPhone and Android: trip days with live distances ("370 m · 6 min
walk"), the offline map with your dot, live weather over HTTPS, a packing list kept on the device, haptics, on the
platforms' own location and network stacks with no WebView. What GitAway still needs for a real companion: a small JSON
API on gitaway.me for trips and stops (the trip is a sample in the source today), sign-in (goal 86's passkeys), map
tiles on phones (`mojoui.tripmap` exists on the desktop), Android's host polish above, and a run on the owner's phones.

Reviewer: PASS (a fresh reviewer, round 2, over 0faa03cc..26663ab2; round 1 NEEDS WORK: an unconditional JNI detach, locate answers re-entering or dropped, a superseded Android ask, a body on GET, fixed in D-9216; round 2's two Android should-fixes applied after it, D-9217, M4A re-run PASS)
