# Goal 106: the reviewer's verdict

Reviewer: Gemini 4 Neon (the other model family, through T3's delegate_task, read-only), per the owner's rule that the
builder's work is checked by the other family. Three rounds, 2026-12-07/08.

| Round | At | Verdict | Findings |
|---|---|---|---|
| 1 | 46363195 | NEEDS WORK | 5 must fix: unbounded A2UI recursion (an agent could crash the app), a busy thread file moved aside as damaged, a failed createSurface left a zombie surface, the GTK libadwaita < 1.7 fallback's use-after-free and a NULL toggle on ≥ 1.7, no flush on close. 8 should fix (rename vs first save, describe's echo, template expansion budget, saves before runs, Int64 overflow in numbers, A2UI version/theme/delta gaps, sample_value, the checker's 404 as offline). Fixed in 73cee283 except sample_value (rejected with evidence, D-10656; the reviewer agreed in round 2). D-10645..D-10657 |
| 2 | dfd3bb8e | NEEDS WORK | 2 must fix in the round-1 fixes: a shadowed `depth` kept the depth bound from working; formatNumber stripped exponent zeros and cast an agent's decimals unclamped. 2 should fix (regenerate and screen actions saving; partial-offline upstream check). Fixed in 7d141240, D-10658 |
| 3 | 7d141240 | PASS | no must fix; 2 should fix (an exact assertion for the clamped decimals; report a partial upstream comparison as partial), applied after the verdict |

The reviewer's round-3 summary: all four round-2 findings fixed; no shadowed variable left in the files goal 106 changed;
no other unguarded Float64 → Int cast of agent data added; every run-starting path in AgentChat now saves; the new depth
test would have failed before the fix (traced: 12 levels reached "end" in ~47 steps before, stops at depth 9 after).

Verdict: PASS

## Continuation (2026-12-08): the open items, C1–C8
Same reviewer (Gemini 4 Neon, read-only, through delegate_task), rounds C1–C5 on the continuation, C6 onwards on the wrap-up (AppKit partial rebuild, Android row wrap).

| Round | At | Verdict | Findings |
|---|---|---|---|
| C1 | 74f5faaa | NEEDS WORK | 5 must fix: stale evidence and a checker that let a stale BLOCKED or an old m3.json pass; fetched images never decoding on macOS (`.img` routed to the video reader); A2UI regex blow-ups (`(a?){999}` ~10^9 steps per keystroke) and `\$` misread; a PNG pixel bomb (65535² from 10 KB); gpu-free's override passing beside omx-nightly and failing open. 7 should fix (checker gaps, sized vertical dividers, AppKit segmented updates, libc file edges, image cache poisoning, the shim's 900 s shutdown, docs/agui.md's host claims). Fixed in 0f81738a, D-10686..D-10692 |
| C2 | 172e6f0a | NEEDS WORK | 1 must fix: C6 passing on a stale Mac race kept inside bench2.json; 2 should fix (the streaming check accepting an empty record; regex work ignoring class ranges); 4 nits. Fixed in ff0f937a with a Mac Divider found from a screenshot, D-10702..D-10704 |
| C3 | ff0f937a | PASS | no must or should fix; nits: three checker edges (applied: not hashed), a `max_width` Divider centring against a START column and the regex comments' wording (left: no current screen has one; logged for the AppKit partial-rebuild goal, D-10705) |
| C4 | 7de64e0b | NEEDS WORK | 2 must fix: MojoActivity.Stack let a plain-View fill (a Divider) take the whole AT_MOST cross size, so a one-line row stood the screen's height; C3 didn't require agentstart's reply line. Should fix: measure passes growing 3^depth, build.sh's NDK pick by path, unzip and .part names, curl timeouts, the stale SQLite matrix note. All fixed in dc9a8cef (D-10713..D-10715) |
| C5 | dc9a8cef | PASS | no must fix; should fix: the SQLite matrix icons (applied: not hashed), restore LayoutParams in a `finally` (left: an exception in onMeasure kills the activity anyway, and the change would re-stale every hash-stamped run); nits: a sized Divider in an Android row, the ANDROID_NDK_HOME fast path, two cold-cache builds racing (left, logged) |
| C6 | 14918849 | NEEDS WORK | the wrap-up (AppKit partial rebuild, Android row wrap, agentchat list). 5 must fix: AppKit keep_blank duplicates; ids reused in the same turn, so a late event on a replaced view reached the new node; Android fills in a fixed-height wrapping row measured at the whole height; a word-wrapped squeezed text missed; nested wrapping rows exponential. Should fix: end_tiled_drag's stale index, stale hug/weak-zero on kept stacks, focus on a rebuilt Field, a wrapped text losing `spacing`, ids never reused. Fixed in 05025d0f, d000f65a (D-10744..D-10758) |
| C7 | d000f65a | NEEDS WORK | every C6 item verified; 3 new Android must fix: a wrapped line with a Spacer and fills collapsed to 0, a line of fills only not stretched, the measure caches stale after a same-height setText or forceLayout. Should fix (AppKit): focus mapping through renumbering, lazy lists asked for rows before they're in a window, IME guards |
| C8 | 660f3d87 | PASS | every C7 item verified (the exact-height shortcut is cleared by any requestLayout below; text-patch layouts are coalesced per frame). No must fix. Should fix (left, D-10770): AppKit `place_now` should prefer a Field with the same message/hint when two new same-kind siblings appear; LazyList row callbacks should check the table is the node's current view. Nit (left): ime_commit's apply can renumber the node before its preedit clear |

The reviewer's round-C3 summary: every round-C2 item fixed (cited); regex_weight reads vendor/json's opcodes and range counts correctly; the Divider rule can't conflict with a sized, upright or row-nested Divider and yields to window and column sizes; remap_pins is right with and without a rebuild.

The reviewer's round-C5 summary: both round-C4 must-fixes verified (Stack measures a plain View at 0, C3 checks the reply); LinearLayout's forceUniform paths never trigger in either pass; weights along the main axis work with a fill across; pass 2 stays inside the AT_MOST cap and padding; same-orientation nesting is now linear; no layout relied on a horizontal rule inside an HStack.

The reviewer's round-C8 summary: Android's line heights, fill stretching, caches and nits verified; the measure shortcut is sound and requestLayout per patch is coalesced; AppKit focus mapping, LazyList callbacks, IME guards and end_tiled_drag verified.

Continuation verdict: PASS
