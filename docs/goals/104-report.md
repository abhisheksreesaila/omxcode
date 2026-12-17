# Goal 104 report — text and lines as crisp as the best

Contract: docs/goals/104.md · checker: `scripts/check 104` · branch goal-104-text-look (from f8a6d2ce), not pushed.

## Result: M0–M5 PASS
| | what | result |
|---|---|---|
| M0 | base numbers | corpus, Mac corpus and goal 79's scores at f8a6d2ce (base.json, base-mac.json, base79.json) |
| M1 | text vs headless Chromium, Linux | 270 cells, mean diff over ink **22.2 → 7.2** levels on the CPU path, the CPU executor and GL (GL pixel-equal to the CPU executor); every face and scale lower; ink within 0.9 % / 0.5 % |
| M2 | text vs Chrome on the M4 Mac | 180 cells, **32.0 → 11.0** (CPU, CPU executor, Metal); quarter-pixel glyph steps 0.249–0.251 px, Chrome's exactly |
| M3 | Scene.crisp | rects, borders and axis-aligned lines on whole device px at 1.25–2×, every width right, on the scene raster, SurfacePainter, the CPU executor, GL and Metal; datagrid's rules opt in |
| M4 | nothing else got worse | goal 79's checks pass on Linux and the Mac, no score below base79 by > 0.005, its text steps up (step 4 0.709 → 0.744); 10 renderer and text tests; goal 80's race worst **1.023×** (bar 1.03); the Mac's Metal tests |
| M5 | pictures + review | before/after crops from real windows (docs/goals/104/look/: Personal Note paper and night, the workbook grid, Linux and Mac); Gemini 4 Neon PASS (docs/goals/104/review.md) |

## What changed
- **Text contrast like Chromium (Skia's mask pre-blend):** coverage goes through one of 8 tables picked by the text colour's luminance before blending (contrast 0.2, gamma 1.2 on Linux; "0,0" on the Mac, fitted to Chrome). Every path: the GPU renderer (GL, Metal, CPU executor), fonttext's CPU path, the baked-font CPU path. `MOJOUI_TEXT_GAMMA=off` turns it off.
- **Hinting as Chromium:** a face with its own TrueType hints (an 'fpgm' table) is hinted by them; the rest are unhinted (was: light hinting everywhere).
- **Quarter-pixel glyphs on the Mac,** as Chrome there (Skia's CoreText raster); Linux stays on whole pixels, as Chromium there.
- **Scene.crisp(on):** opt-in snapping for static chrome (hairlines, borders, rules): no grey double lines at fractional scales, the same width wherever a line starts.

## Worth a second look
1. **D-10413, the race.** The first race read the frame build 1.29× slower. A `glyph_place` call in fill_layers' glyph loop cost ~20 % even when Linux never took that branch, and later builds swung ±5–15 % on unrelated scenes. The fix keeps Linux's loop the size the base had: the quarter rule is compiled only for the Mac, and crisp snapping sits in one out-of-line helper. Lesson: fill_layers is speed-sensitive to its size, so time any edit to it with the held-out race.
2. **D-10410:** test_cpu_reference now runs with the old text look switched on, so it still guards the base's bits, 38 of 38. The new look is held by the corpus instead.
3. **D-10404:** the Mac's gamma is "0,0" (fitted to Chrome 158), not Skia's documented default. Light text on dark is still the Mac's weakest pair (27.7).

## Run it
    scripts/check 104                                  # M0–M5 (GPU parts need scripts/gpu-free; Mac parts reach the M4 over SSH)
    pixi run python docs/goals/104/look.py crops       # the before/after crops in docs/goals/104/look/

Next: merging the branch into main is the owner's call (never pushed). Open: a direct test of the tile-subset crisp scan; light-on-dark text on the Mac.
