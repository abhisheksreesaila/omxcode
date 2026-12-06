# omxplorer Guided Story

Shared domain terms for starter investigations and guided product tours in `omxplorer`.

## Language

**Starter**:
A packaged dataset folder (`story.json`, tables, and media) that `omxplorer` can open on launch for a self-contained investigation.
_Avoid_: Demo pack, template, fixture

**Guided Story**:
A numbered sequence of steps inside a Starter that progressively reveals linked cards, spotlights the active evidence, and ends on a Conclusion Card.
_Avoid_: Wizard, onboarding modal, tutorial

**Coachmark**:
The floating step card anchored beside the currently spotlighted board card, carrying plain-language narrative, step progress, and `Back` / `Next` / `Skip tour` actions.
_Avoid_: Tooltip, popup, sidebar

**Episode Slice**:
The table rows from a fleet-wide sensor log belonging to the currently selected robot run, time-linked two-way with that run's video playhead.
_Avoid_: Sub-table, filtered log, waveform track

**Conclusion Card**:
The final pinned board card summarizing the single-run root cause alongside the fleet-wide query result and next actions.
_Avoid_: Summary popup, end modal
