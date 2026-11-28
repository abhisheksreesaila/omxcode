# Goal 84 report: phone foundations, the first real iPhone and Android runtime (2026-11-27)

Base b03d81c9 (goal 82), branch `goal-84-phone-foundations`, worktree `../mojo-ui-apple-test`. Contract: `docs/goals/84.md`.
Proof: `scripts/check 84` (`docs/goals/84-check.py`). Decisions D-9001–D-9018.

| Milestone | Result | Evidence |
|---|---|---|
| M1 Land the fixes, build every target | PASS | `tests/test_hold.mojo` 8/8; decisions lint; libc lint: 0 findings in the 17 mojoui files touched; `mojo precompile mojoui`; `scripts/build.sh hello\|phonecheck linux\|web\|mac\|ios\|sim\|android` 12/12; iOS/sim imports 32, Mac 64, 0 unresolved against `apple/sdk/*.tbd`; runtime symbols all stood in; APK has both ABIs and the new JNI exports |
| M2 Paper cuts | PASS | `http_apple`: one session, a delegate registered once, no block or session per request (source); the reveal canvas 358 px on GTK and the web at 390 (was 112 px on the web); hello/layout/gallery web pages and hello/layout/gallery/todo geometry identical to the base's; GTK hello and layout up; UIKit `MOJOUI_TEST` driver |
| M2M Mac leak probe | PASS | owner's M4, malloc in use 8 s after each round, median of 5 rounds, beyond a control that allocates nothing of ours: 1,000 GETs 4 B, 200 timeouts (our cancel path) 24 B, 400 refusals 7 B, 3,200 concurrent 4 B per request (bar 40 B); the acid test's block ~190 B beyond its control |
| M3 phonecheck | PASS | 262 lines, no game words; TabBar, Hold (reveal, 0.6 s confirm, cancel), Http + `App.every`, devicefile PNG, haptic, share; six platforms |
| M4 GTK + web, 390×844 | PASS | same `MOJOUI_TEST` steps: reveal while held (blue pixels) and re-sealed, a ~100 ms tap refused, a 0.9 s hold confirmed once at ~0.6 s, HTTP 200, the clock ticking, a valid 120×80 PNG, tabs equal (97–98 px, 56 tall) |
| M4A Android emulator | PASS | Android 16: a 1.5 s adb long-press revealed (pixels) and re-sealed, a tap refused, a 1.3 s press confirmed once, the clock ticking (the new effects loop), the PNG written in the app's cache and read back valid, share answered "not on Android yet"; goal 7's Android M2–M5 (hello, gallery, todo, layout vs GTK) still pass |
| M4M owner's Mac | PASS | iOS Simulator (iPhone 18 Pro, iOS 27.2) driven by `SIMCTL_CHILD_MOJOUI_TEST` through UIKit's host: reveal/seal (pixels from the app's own screenshots), refused tap, confirm at ~605 ms, `https://example.com` 200 via NSURLSession, ticking clock, PNG, share sheet presented (UIKit's `PRESENTED:` and the picture) and answered "shown"; the Linux-made AppKit build: https 200, ticks, PNG, nothing left on the Desktop |
| M5 Docs and review | PASS | components.md current (iPhone ✅ for Text, Button, VStack, HStack, Scroll, Canvas, TabBar, press and hold, timers, HTTP, device files, NSURLSession; haptics 🔨), EXPERIMENTS.md, D-9001–D-9022, this report, goals 85–87 drafted |

Reviewer: PASS (a fresh `reviewer` subagent over b03d81c9..HEAD, round 3, after two NEEDS WORK rounds; its should-fixes and
two follow-up reviews of the changes after it, both PASS, are in D-9015 and D-9018–D-9022). Rounds 1 and 2 found the asks applied
under the change that made them, Android's Scroll span reaching non-stacks, a second finger ending a hold, a timeout probe that
never reached our cancel path, text-only web goldens and an unanchored reviewer check; each was fixed and re-proved.

Not fixed (stated): no physical iPhone; no TLS on Android; multi-finger rules not driven; drawing apps not run on the Simulator;
the web's asks unanswered; `http_apple.stream()` not piece by piece; two narrow share races (D-9022).

## What landed

**The acid test's 14 fixes** (splash `docs/omxcode-iphone-experiment.md`), applied as its patch (D-9001): UIKit's effects loop
(`schedule_effects`/`effectsDue:` in the common run-loop modes), PRESS/CANCEL/RELEASE touches, the retained `keyCommands`
(the iOS 27 launch crash), system asks (share sheet with an iPad anchor, haptics); `http_apple` (NSURLSession from Mojo);
Darwin `__error()` / bionic `__errno()`; `_darwin()` and `MOJOUI_ANDROID` where Mojo 1.2 calls iOS "not macOS" and Android
"not Linux"; `devicefile` (creat/write/mkdir through dlsym); Android PRESS/CANCEL/RELEASE; `mac_rt` and fuller `.tbd` stubs
(Linux-to-Mac linking for canvas apps again); `hold`, `tabbar`, `haptic()`; GTK `pressat:`/`liftat:`/`holdat:` and
`Text.align(START)`. `scripts/build.sh` gained the `sim` target and passes `-D MOJOUI_APPLE_HTTP` on Apple targets (D-9003).

**Paper cuts fixed** (M2):
- `http_apple` keeps no memory of its own per request: one session per process, a delegate class registered once, each
  task's reply as an associated object (D-9005). Measured on the M4 by `tests/http_apple_probe.mojo` (D-9017: malloc in use
  8 s after each round, five rounds a case (three for the old block), beyond a control that allocates nothing of ours): see M2M. Its floor is ~40 B a
  request, so it rules out the acid test's ~155 B block, not an object of a few dozen bytes.
- A `Scroll`'s stack content spans the scroll on the web, Android and UIKit, as on GTK (D-502, D-9006, D-9009). phonecheck's
  canvas measured 112 px of 390 on the web with the base's `web.py`, 111 dp on Android and 288 of 402 pt on the iPhone
  during development (the before-runs aren't committed); now 358 px, 379 dp and 370 pt, read by `scripts/check 84` M2, M4A
  and M4M on every run. hello, layout and gallery's web pages are identical to the base's (`docs/goals/84/web-base-*`, M2).
- UIKit's `MOJOUI_TEST` driver (D-9008): GTK's step words, `VIEW:` dumps of what UIKit shows, `shot:` through
  `drawViewHierarchyInRect:` (compared by eye with `simctl io screenshot` during development: Liquid Glass buttons and
  canvases show, which `renderInContext:` left out).

**Found here, fixed** (beyond the acid test's list):
- Android never polled the runtime either: no HTTP reply or timer reached an Android app (D-9007). MojoActivity's Handler now
  runs the effects; phonecheck's clock ticks on the emulator.
- The web and Android hosts dropped every system ask (D-9007, D-9011): the web prints them and turns a share into a
  download; Android logs them and answers a share "not on Android yet".
- `mac_rt` and `no_gpu_rt` exported the same symbol, so `mojo precompile mojoui` failed (D-9002).
- A `tags:` step on three hosts (D-9010); `drive.py` hold steps (D-9012).

## Symbol audit (KGEN)
The iPhone and Simulator objects still name only the four Modular runtime functions `mojo_rt.mojo` stands in for
(`KGEN_CompilerRT_AlignedAlloc`, `AlignedFree`, `GetStackTrace`, `fprintf`): goal 84 added none. The Linux-made Mac object
names 15 (Metal 2D's device context, argv, cores, Tracy), all defined by `mac_rt` + `no_gpu_rt` + `mojo_rt`. phonecheck's
iPhone binary imports 32 system symbols, the Mac's 64; every one is listed by our `.tbd` stubs (0 unresolved; the stubs are
our own, so the Simulator and Mac runs are the real-SDK evidence).

## Screenshots (`docs/goals/84/`)
- GTK and the web, 390×844: `{gtk,web}-{held,sealed,confirm,net,files}.png`
- iOS Simulator (iPhone 18 Pro, iOS 27.2), the app's own UIKit pictures: `sim-{held,sealed,confirm,net,files,share}.png`
- Android emulator (Android 16): `android-{start,held,files}.png`

## Limits (honest)
- Nothing ran on a physical iPhone; the Simulator ran UIKit's real host, but a step enters at the host's touch handlers, not
  through a finger (synthesizing a `UITouch` needs private API). The Simulator has no taptic engine: the haptic generators
  are called, nothing can be felt.
- Android has no TLS: phonecheck's `https://` GET is refused there (the refusal reaching `update()` proves the reply path).
- `http_apple.stream()` still delivers SSE at the end, not piece by piece, and on Apple a stream's timeout bounds the whole
  exchange (30 s by default), not its longest silence: a long SSE reply is cut there and its partial body dropped
  (docs/http.md, Limits). Long streams on iPhone need a long timeout until `didReceiveData:` delivers pieces.
- The libc lint fails at the base in files this goal leaves alone (D-9014); goal 84 adds no finding.
- The multi-finger rules (UIKit's first/last finger, Android's late finger-up and ACTION_CANCEL, UIKit's touchesCancelled)
  aren't driven by any step: simctl and `adb shell input` have no second finger. The owner's phone test.
- UIKit's touch change reaches every canvas app on iPhone (a plain tap is now PRESS, RELEASE, TAP; scroll views no longer
  delay touches); only phonecheck ran on the Simulator. `hold.mojo` reads every order; drawing apps weren't run there.
- The web host takes system asks but answers none (pick, save, print, share's "shown"): D-9011, documented in web.mojo.
- M4M installs on whichever Simulator is booted (the owner's iPhone 18 Pro) and uninstalls only its own app.
- AppKit wasn't driven with holds (its run proves HTTPS, timers and file writes through the Linux-made build).

## Next
Goals 85–87 drafted: `docs/goals/85-draft.md` (mojoui.camera: AVCaptureSession, CameraX), `86-draft.md` (mojoui.passkey:
ASAuthorizationController, Credential Manager), `87-draft.md` (mojoui.push + StoreKit 2).
