# Goal 91 report: Android wears the theme (2026-11-29)

Base 9114b428 (goal 90), branch `goal-91-android-look`, worktree `../mojo-ui-g91`. Contract: `docs/goals/91.md`.
Proof: `scripts/check 91` (`docs/goals/91-check.py`). Decisions D-9401–D-9409.

**The ask (owner):** "go ahead and style it for android." Goal 90's trips app ran on the Android emulator but looked
unstyled. The app is unchanged; the Android host learned the theme.

| Milestone | Result | Evidence |
|---|---|---|
| M1 The Android host paints a theme | PASS | roles, type, fonts in the APK (7 faces), Lucide icons, light/dark; trips, hello, phonecheck built for Android with no fused-sincos error |
| M2 trips on the emulator, light | PASS | page (245,245,247) = #F5F5F7; the flight pass and the main action in #1D1D1F; no icon names as words; the title at the left; an icon on every tab; weather 200, a tab change, a stamp |
| M3 trips on the emulator, dark | PASS | page (22,22,24) = #161618; the pass #2D2D31, the action #F5F5F7; words lighter than the page |
| M4 Nothing older broke | PASS | goal 84 M4A (phonecheck on Android, and goal 7's hello/gallery/todo/layout against GTK: unskinned apps unchanged), goal 90 M3A (trips' Android flow: real location, haptics, packing restored after a force-stop), goal 88 M1 |
| M5 Report and review | PASS (with the review line below) | this report, EXPERIMENTS.md, D-9401–D-9409, components.md (new row: Android theme roles ✅) |

![Before (goal 90), Android light, Android dark, the iPhone Simulator](91/before-after.png)

Light: ![Android light](91/android-strip-light.png)

Dark: ![Android dark](91/android-strip-dark.png)

## What landed (framework only; examples/trips untouched)
- **`mojoui/hosts/android.mojo`**: reads the theme (palette, Look, paint_native) and, like UIKit (D-9306), paints a tagged
  view's role (fill, corners, ring/outline, one shadow as elevation in its colour, padding, least height, hairlines), styles
  labels (type scale, then the nearest role's font, size, weight, ink, tracking; GTK's leading alignment for `.align(START)`
  and widths), styles buttons (their role, else the theme's per style; a tab's TOOL with its icon above), shows ICON nodes
  and button icons as Lucide bitmaps, paints the page under the system bars and hides the action bar; light/dark from
  `uiMode` before the first screen and live (`onConfigurationChanged` → `android_appearance`).
- **`MojoActivity.java`**: small appliers (`chrome`, `face`, `styleText`, `paintBox`, `styleButton`, `bitmapOf`, `isDark`):
  Mojo decides every value, Java only calls Android's API (D-9401).
- **`scripts/build.sh`**: the framework's fonts go into the APK's assets (D-9402).
- **`mojoui/strokeicon.mojo`**: `icon_rgba` for native images; falls back to the full Lucide set (`svg_spec` over
  `icons_data.lucide_svg`) when Personal Note's subset lacks a name (D-9405).
- **`mojoui/maths.cos_apart`** in sun, draw, scene, strokeicon and geo (D-9403).
- **Icon-only buttons** carry their title as their accessible name; `scripts/android_drive`'s `tap:` finds a button by
  its words or, when it shows none, by that name (D-9408: goal 90's M3A couldn't find "Locate me" once its words went).

## A real bug found on the way: Android's sunrise was wrong since goal 90
The Android build printed `no libcall available for fsincos` (and still succeeded). LLVM fuses a sin and a cos of the same
value into one `sincos` call, which the Android target can't lower, and the pair comes out wrong. Goal 90's Android Plan
tab showed "Sunrise 05:52" with no sun arc; it now shows 07:34 / 17:16 with the arc, as GTK and the iPhone do. The error
moved with inlining (it first looked like the new icon code); writing cos as sin(x + π/2) was folded back and fused
anyway; the IR named `sun_times`. A cos kept out of line fixes it, and 91 M1 now fails any Android build that prints it.

## Review round 1 (NEEDS WORK) and what changed (D-9407, D-9408)
Hairlines were painted as full-size layers (both lines in the bottom's colour); an icon button's title patch would bring
its words back; ICON views lost their tag; svg_spec had no test; geo kept a same-angle sin/cos pair; M4 had not run (it
then failed on the checker's own setup: no headless display for goal 7's GTK runs, and one check's emulator still shutting
down when the next began). All fixed; M4 then found the icon button with no accessible name. M1–M4 re-run: PASS.

## Review round 2 (PASS)
A fresh reviewer verified each round-1 fix, the hairline layers (API 23 calls, minSdk 29), that `tap:`'s accessible-name
match can't hit an unintended button (only themed icon-only buttons show no words), and the tag/name trade (D-9408). Its
should-fixes: the round locate button's icon sat at its left edge (now centred, D-9409); the report read as reviewed before
it was; no pixel assert pins the hairlines (stated below).

## Honest limits
- Hairlines are proven only by a screenshot (the tab bar's 1 px top rule); no check asserts their colour.
- `scripts/check 91 M2 M3` in one run can fail M3 with "emulator didn't boot": M2 stops its emulator and the next cold
  boot sometimes takes over five minutes here. Each passes run on its own (the last runs: M2 then M3 separately, PASS).
- No physical Android phone: the emulator (Android 16, x86_64) only.
- Android's ripple stands in for omxqua's press spring; line heights and inset highlights aren't painted (as on UIKit).
- Shadows are Android elevation (one shadow, lit from above), not the CSS shadow's exact blur.
- Unskinned apps keep Android's look, with three changes every app now gets: ICON nodes are pictures, not words (in the
  plain palette's ink, which can be dark on a dark system); `.align(START/END)` and widths align text as GTK and UIKit
  do (a view's bounds don't move); and the app hears the system's light or dark (`App.appearance`) as on UIKit.
- A role's top and bottom corners are painted with one radius (the larger); the roles trips uses have equal corners.
- The fused-sincos fix is per call site (sun, draw, scene, strokeicon, geo). Same-angle pairs remain in beacon, charms,
  ink and objectlayer, which trips doesn't build; an app that pulls them into an Android build can bring the error back.
  91 M1 catches it only for the apps it builds, and only when it builds them (with G91_NOBUILD=1 it skips that check).
- Icons the full Lucide set doesn't have draw blank, with no log line (tests/test_strokeicon pins "an unknown name draws
  nothing").
- docs/components.md raises only the new "Android theme roles" row; older rows that are detected from host source
  (Lucide icon set, Text tones) still show Android ❌.

Reviewer: PASS (a fresh Claude reviewer, round 2, over 9114b428..0b54548d; round 1 NEEDS WORK, fixed in D-9407, D-9408; Neon wasn't available: Antigravity's quota was spent)
