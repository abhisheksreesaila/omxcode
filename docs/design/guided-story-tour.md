# Design Handoff: Guided Story Tour (Option B)

- **Engine:** Interactive HTML artboard (`design/guided-story-tour.html`)
- **Language:** `omxqua` (`dev` / compact dark ledger, Geist + Geist Mono, opaque tonal surfaces, no blur/glass)
- **Chosen Option:** **Option B — Top 4-Step Story Rail + Anchored Callout Coachmark**

## Tokens & Components
- **Top Story Rail (`StoryRail` in `mojoui/starterpanel.mojo`):** Slim horizontal bar directly below the app ribbon (`HStack` of 4 step buttons `1 · Import fleet → 2 · Join video & sheet → 3 · Drop at 12.73s → 4 · Fleet conclusion` + `Skip tour` subtle button + `CPU sample` caption pill when `MOJOUI_PUBLIC=1`). Completed steps wear checkmark prefix; active step wears prominent/lit token style.
- **Anchored Callout (`Coachmark` in `mojoui/starterpanel.mojo`):** Placed on the `Board` immediately below/beside the spotlighted card(s) with accent border (`TONE_LIFT` / `CARD_GOOD`), carrying step headline, 1–2 sentence plain-English explanation, optional `Show SQL` toggle revealing the query text, `← Back` (`SUBTLE`/`PLAIN`), and one `.fill` (`PROMINENT`) specific-verb CTA (`Next: Join video + telemetry →`, `Next: Jump to the drop (12.73s) →`, `Next: Check all 5,000 runs →`).
- **Board Spotlight (`SET_TONES`):** Active step's card(s) get `TONE_LIFT` (`2`); background context cards (compact `fleet` strip in Steps 2–4) get `TONE_DIM` (`1`).
- **Conclusion Card (`ConclusionCard` in `mojoui/starterpanel.mojo`):** Placed at top of the Board in Step 4 with 3 `KpiView`/stat cells (Drop moment `12.73 s · Row 192`, Computed grip-loss share `N of M (P%)`, Speed-limit hits `0 runs`), optional `Show SQL`, `Restart tour`, `Download GPU app`, and `Explore sheet freely →` (`PROMINENT`).

## Gestures
| Gesture | What it does | Visible alternative | Threshold |
|---|---|---|---|
| Tap step in `StoryRail` | Jumps directly to Step 1, 2, 3, or 4 | `← Back` / `Next →` buttons on Coachmark | Standard tap (`36px` desktop, `44px` phone) |
| Tap row in `episode_telemetry` | Seeks linked `F00118` video to that row's `t` (`REACT_SEEK`) | Drag video scrubber | Row tap (`DataGrid` cell press) |
| Scrub / play `F00118` video | Selects & scrolls nearest row in `episode_telemetry` (`select_at_time`) | Tap row in table | Frame change / scrub event |

## States & Responsive Behaviour
- **Loading (cold/warm boot):** Instant HTML title header (`omxplorer · Why did the robot drop it?`) shown immediately while session connects; transitions cleanly into Step 1.
- **SQL collapsed vs. open:** Hidden by default; `Show SQL` toggles monospace query block inline inside the Coachmark / Conclusion Card.
- **Desktop (`1440×900` & `1280×800`):** Inspector closed during tour; Step 1 shows full `fleet` + anchored Coachmark below; Steps 2–3 show compact `fleet` row strip on top, `F00118` video (left ~45%) + `episode_telemetry` 244-row table (right ~55%), and anchored Coachmark directly beneath them — all above the fold.
- **Phone (`< 720px` / `390×844`):** `StoryRail` wraps compactly; video stacks above `episode_telemetry` with `Coachmark` anchored beneath.
