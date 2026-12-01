# Goal 101 report: one action registry; Siri, Shortcuts, Spotlight and other free Mac features in Personal Note (2026-11-30)

Branch `goal-101` from origin/main 783bd9c9 (goal 100). Pushed to origin/main 2026-11-30 (owner ruling D-12002). Decisions D-8941–D-8962; checks `scripts/check 101`
(docs/goals/101-check.py); results in docs/goals/101/.

## What was built

- **One registry, framework first (`mojoui/actions.mojo`, `mojoui/actiondesk.mojo`).** An app declares each action once: a
  stable name, title, one-line description, typed parameters (JSON-Schema subset: string with optional choices, integer,
  number, boolean; required or not), a text or JSON result, whether it changes data (plus: brings the app forward, a Siri
  phrase, a symbol, a Dock flag). Every call is checked against the schema before `update()` sees it (unknown action or
  parameter, missing, wrong type, not a choice: refused in words). Transport-free; `actiondesk` holds the transports (the
  hosts' inbox, App Intents; MCP next). `App.actions()` is the hook (default: none). tests/test_actions.
- **Apple files written from it (`scripts/gen_apple.sh <app>`, `mojoui.appleintents.intents_swift/services_plist`).**
  App Intents need compile-time constants, so the registry writes `examples/pnote/Intents.swift` (one AppIntent per action,
  AppShortcuts for the 5 phrases) and `Info.extra.plist` (NSServices, NSUserActivityTypes, INAlternativeAppNames
  "Personal Note"); `--check` fails when they drift (D-8945).
- **The AppKit host's own ways in** (generic, any app): `applicationDockMenu:` from `Action.in_dock`, the Services menu
  (`omxService:userData:error:` → `Actions.selection`), `application:continueUserActivity:` (a Spotlight result or Handoff →
  `Actions.opener`). Test steps that drive the real delegate methods: `act:`, `activity:`, `service:`, `dock:` (and `act:` on GTK).
- **Bridge modules:** `spotlight` (Core Spotlight index/remove/query, NSUserActivity), `vision` (VNRecognizeTextRequest);
  Mojo faces `mojoui.applespotlight`, `mojoui.applevision`, and `mojoui.picturetext` (an FTS5 cache of pictures' words +
  a one-at-a-time reader).
- **Personal Note (`examples/pnote/pnactions.mojo`):** add_note, add_note_from_text (Services), append_to_note, search_notes
  (JSON result; finds words in pictures too), open_note, new_note (Dock), translate_text. Writes are agent edits: the web
  CLI's agent_edits rows (agent = "Shortcuts", "Services", …), the open note re-read with goal 82's "… edited this note ·
  Undo · Show", or a toast "Shortcuts added “…” · Open" (D-8948). The notes go into Spotlight (titles, words, their
  pictures' words), opening a result opens the note; the open note is the current NSUserActivity; File → Translate Selection.

## Check table (final tree, 2026-11-30)

| Milestone | Linux | Mac (M4, macOS 27.2.1) | Numbers |
|---|---|---|---|
| M1 Registry | PASS | – | tests/test_actions (schema, 12 refusals in words, inbox, desk, last 64 answers kept); Intents.swift (7 intents, 5 phrases) and Info.extra.plist match the registry |
| M2 Actions in pnote | PASS | PASS | 10 calls through pnote's update(): add (one agent edit), add from text, search, a wrong type and an unknown action refused, open, a missing id refused, new, append to the open page; Linux: Show selected the lines, Undo took them back (agent_edits `undone`) |
| M3 App Intents | – (hidden: Apple's) | PASS | Metadata.appintents: 7 intents, 5 App Shortcuts; the 4 intents performed in-process answered from update(): "Added “Siri note g101” to Personal Note.", "Added to “Dictation”.", "1 note: Ferry times", "Opened “Ferry times”." |
| M4 Spotlight + Handoff | – | PASS | notes indexed (3+1+2 items over the run's syncs); CSSearchQuery read id 3 back for a word only in it; a Spotlight result (continueUserActivity) opened note 3; a Handoff activity opened note 2; the open note is the current NSUserActivity; scratch items removed |
| M5 Text in pictures | – | PASS | a dropped screenshot's words read by Vision in 188 ms (129 ms in another run; the first after a start loads the model, several s); search_notes “zebra” found the canvas: "In a picture: INVOICE ZEBRA 4711 Quarterly report" |
| M6 Services menu | – | PASS | Info.plist: "New Personal Note from Selection" (NSMessage omxService, port PnoteMojo); the service call made a page from the selection and opened it |
| M7 Translate | – | PASS | translate_text "Good morning" → "Buenos días"; File → Translate Selection translated the open page (a language pack is now on the Mac) |
| M8 Dock + Handoff | – | PASS | applicationDockMenu: offers "New note"; choosing it opened one; the current activity followed 6 note changes |
| GUARD typing rows | FAIL (noise, see below) | FAIL (noise, see below) | goal 82's rows, origin/main 783bd9c9 vs goal 101, alternated |
| 79 M1 (font widths) | PASS | PASS | Linux worst 0.00 device px, crisp 1.00; Mac worst 0.03 px |
| 79 KEYS | PASS | PASS | real keys in six apps on Linux; the Mac's key events in kit and pnote; prompt tick p95 0.9 ms (14.4 without the rule) |
| 82 M1 (focus mode) | BLOCKED | PASS | Linux needs the hidden GPU screen (gpu-free: another project's sd-server on GPU 0); the Mac half run directly: states, counts as the web's |
| ptr_lifetime | 0 new | – | 29 known, 853 files |

Linux GUI runs went to a private Xvfb display with CPU drawing because scripts/gpu-free refused all day (another project's
`sd-server` holds GPU 0: D-8951, as D-8937).

### The typing guard, honestly

Goal 82's rows and 3 % bar, unchanged (D-8953, D-8956). **Linux** (Xvfb, cairo, 7 alternated rounds, cores 6-11):
600 lat_p95 55.1 → 55.4, 600 not warmed 55.2 → 55.2, stress 689.2 → 697.3 (max 903 → 708), page 80.8 → 79.6, but
**stress not warmed 685.7 → 733.4 (+7.0 %)**; its fastest runs are equal (678.4 vs 677.2) and its slow tail differs
(782 vs 1249): the load of the other project's job. **Mac** (3 rounds, after D-8954 moved Spotlight to idle time): key to
frame begun 600 1.8 → 0.6, 600 not warmed 2.8 → 0.7, stress 2.3 → 0.7 ms (better), page equal; **stress gap_p95 2.9 → 3.2
and stress not warmed lat_p95 1.3 → 1.7 ms** worse; the base binary's own 600 row read 0.5 ms in the first guard and 1.8
ms in the second. By the rule both are FAIL; I don't believe either is a regression of this goal (its new work runs on
`App.jobs_message`, at the idle tick and in `open()`, never per key), but that is not proven. Before D-8954 the Mac read
600 key-to-frame-begun 0.5 → 1.3 ms with Spotlight indexing at every start; that indexing now waits for an idle moment.
Rerun when it can resolve 3 %: `scripts/check 101 GUARD` with GPU 0 free (Linux on the hidden screen), Mac rounds on a quiet Mac.

## What is proven and what isn't

- **Proven on the Mac without the owner:** every action through pnote's real `update()` on a real notes file; the generated
  App Intents' own `perform()` reaching it; **Shortcuts' own tool database (read-only) lists all 7 of pnote's generated intents**
  (`tech.omxlabs.g101test.pnote.AddNoteIntent` … `TranslateTextIntent`, with titles) for a copy of the goal-101 bundle under a
  unique bundle id, ad-hoc signed, intents in the dlopen'ed bridge (D-8955), so the guide's worry (a dlopen'ed library hides
  the intents from listing) is answered: it doesn't. Spotlight: macOS's `suggestd` logged "received searchableItems for
  com.mojoui.pnote", CSSearchQuery reads them back. Services: `pbs -dump` lists the item from the goal-101 bundle.
- **Not proven:** (1) Siri or Shortcuts *running* an intent: the app's App Intents runtime tries to register with `linkd` and is
  refused, "Failed to generate bundleIdentity: Unable to get teamId" (launched by SSH and by `open` alike), so a system-started
  perform probably needs the app signed with an Apple team (Developer ID). (2) The listing under `com.mojoui.pnote` itself:
  13 bundles with that id are registered on the M4 (other goals' builds) and Shortcuts never picked the new one. (3) A person
  clicking a Spotlight result, choosing the Services item in another app, the Dock menu by hand, Handoff to a second device:
  each is driven through the same delegate method by a test step, not by the system. (4) Siri's spoken phrases (the AppShortcuts
  are in the metadata; their registry is linkd's, which refuses the process as above).
- The scratch notes were taken out of the Mac's Spotlight at the end (domain removed).

## The registry's API in five lines

```
var a = Actions("Personal Note"); a.add(Action("add_note", "Add note", "Adds a page note.").text("title", "Title").text("text", "Text", required=False).changes_data().say("Add a note in {app}"))
a.selection = "add_note_from_text"; a.selection_param = "text"; a.opener = "open_note"; a.opener_param = "id"; a.activity = "com.mojoui.pnote.note"
def actions(self) -> Actions: return pnote_actions()                       # App.actions(): hosts and transports read it
for c in take_calls(self.actions()): answer(c, self.perform(c))            # in update() on App.jobs_message (mojoui.actiondesk)
c.text("title"), c.integer("id"); ActionResult.done(text) / .data(text, json) / .failed(why); a.manifest() → MCP tools next
```

## Packages

| File | sha256 | Proof |
|---|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.1 MB) | 02ce960a350a964e3bd685d144f394066d6a35773174b59ec5dd3db0e6e6231a (after the review fixes) | scripts/install_test.sh ok |
| dist/pnote-mac-arm64.zip (8.5 MB) | 05acd37e60f89b0e5cdfe530dbd562f87c483ad794dca426fac7af07c1039ffb (after the review fixes; gen_apple --check passed locally and in the Mac's own build) | built on the M4 (scripts/mac-package, ~/omxcode-g101); codesign verifies; holds Contents/Frameworks/libomxswift.dylib, Metadata.appintents (7 intents), Info.plist NSServices (port PnoteMojo = the executable), NSUserActivityTypes, INAlternativeAppNames "Personal Note" |

## What the owner does on the Mac to see each feature

Unzip dist/pnote-mac-arm64.zip, put pnote.app in /Applications, open it once (README: Privacy & Security → Open Anyway).
1. **Shortcuts:** open Shortcuts, new shortcut, search "Personal Note" or "Add note": the 7 actions. Running one from Shortcuts
   or Siri ("Add a note in Personal Note") may fail until the app is signed with your Apple team (see "Not proven" 1); if it
   does, that is the next step, not a bug in the intents.
2. **Spotlight:** after pnote has been open and idle a few seconds, press ⌘Space and type a word from a note: the note shows under
   pnote; Enter opens it in pnote.
3. **Text in pictures:** drop a screenshot on a canvas, wait a second, search a word that is only in the picture (⌘K or Spotlight).
4. **Services:** select text in any app (TextEdit, Safari) → app menu → Services → "New Personal Note from Selection". If it isn't
   there: System Settings → Keyboard → Keyboard Shortcuts → Services → Text, tick it (macOS sometimes lists a new app's service only
   after a log-out).
5. **Translate:** select words on a page, File → Translate Selection (Spanish; `translate_to` in pnote's settings for another
   language pack you downloaded).
6. **Dock:** right-click pnote's Dock icon → New note.
7. **Handoff:** with a second Mac on the same Apple ID, the open note offers itself in that Mac's Dock (unproven: needs two Macs).
8. Optional cleanup: delete ~/omxcode-g101/bidtest (the unique-id test copy that Shortcuts lists as "PnoteG101").

## Skipped, and why

- **Widgets, a Share extension, Quick Look previews:** each needs an app extension target (a second bundle inside the app), out
  of scope; later.
- **Writing Tools:** possible for pnote's GPU-drawn editor through `NSWritingToolsCoordinator` (AppKit, macOS 15.2+; the M4's
  SDK headers), but its delegate has 9 required methods (contexts as attributed strings, replace, select, Bézier paths per range
  for selection and underlines, preview images for its animations): not "almost free"; later (D-8950).
- **Append to canvases and mind maps:** refused in words; the web's canvas append lays out a text node by its page geometry,
  not ported (D-8949).
- **MCP server and CLI:** the next goal; the registry has `manifest()` and the inbox for them (a lock goes in then, D-8944).
- **Running Siri/Shortcuts end to end:** needs a team-signed app (above).

## Review round 1 (NEEDS WORK, four findings; fixed 2026-11-30, D-8957–D-8962)

| Finding | Fix | Test (result) |
|---|---|---|
| 1. Spotlight kept deleted and locked notes (ids only in memory, syncs only at start/after agent writes) | `mojoui.applespotlight.SpotBook`: what the index holds of a notes file, on disk per file; no book → the file's domain wiped and indexed again; deleted notes and every locked note removed (locked ones at each session's first sync and whenever they change); a sync at the idle moment after any real write to the notes file (file watch, refresh), a made delete, an agent's write (D-8957, D-8962) | tests/test_spotbook (Linux PASS); M4 reconcile on the M4 PASS: R1 another program locked one note and deleted one while pnote ran → both gone from the system index, the kept one still found; R2 restart with the book, one more locked and one deleted while closed → gone; R3 book lost, the kept note deleted while closed → domain wiped, none found |
| 2. gen_apple.sh hid a failed build; an old binary passed --check; nothing gated Mac builds | old binary removed first, the build's own exit code, exit 2 on a failed build; flock/taskset only where present; scripts/build.sh mac and scripts/mac-package refuse on a failed check (D-8958) | tests/test_gen_apple.py PASS: a broken generator with a planted old binary that writes the committed files → exit 2 (the old script passed it), a stale file → 1, matching → 0, build.sh pnote mac refuses before building; the gate ran in the Mac's own build (build.txt's first line) |
| 3. Data race on omxIntentRunners | registered once under the inbox's lock; omx_intent_run looks its runner up first and the Task captures the closure (D-8959) | tests/test_intent_race on the M4 PASS: 400 runs with intents_listen between them, 363 answers + 37 unknown-kind errors, 0 wrong, 0 streams left |
| 4. Picture rescan on the UI thread; one "notes" domain for every notes file | domain `notes-<fnv(db_path)>`, items `<fnv>:<id>` (Handoff too), open_note's new `item` parameter refuses another file's item; ≤ 64 notes a sync; a note's pictures from its own content (`media_names`), one query only when a picture's words land (D-8960) | M4 main PASS: synced into notes-7479546568419263966, read back as 7479546568419263966:3, another file's item refused; test_spotbook covers scope and media_names |

Reruns on the final tree: M1, M2 Linux PASS; M2–M8 Mac PASS (docs/goals/101/result-review.txt). The typing guard is the main
session's (7 Mac rounds).

**Did any check clear the shared domain on the owner's Mac?** Yes: before the fix, goal 101's own checks ran pnote with
`PNOTE_SPOTLIGHT=clear` four times (three suite "clear" runs and a final cleanup), each removing domain `notes` of
`com.mojoui.pnote`. They could not have removed real entries: only goal-101 builds ever write to Core Spotlight, every
goal-101 run used a scratch notes file (the Shortcuts test copy had Spotlight off and its own bundle id), no pnote is installed
outside the ~/omxcode-* test folders, and pnote's default notes file (~/Library/Application Support/pnote) doesn't exist there.
Personal Note's web/desktop app has its own bundle id, untouched. Since D-8960 a clear removes only its own notes file's domain.

**Still not proven** (unchanged): Siri or Shortcuts running an intent (linkd refuses an ad-hoc signed app: "Unable to get
teamId"); the Shortcuts listing under `com.mojoui.pnote` itself (13 older bundles share the id on the M4; the unique-id copy is
listed); a person's own clicks on a Spotlight result, the Services item, the Dock menu; Handoff to a second Mac; Siri's
spoken phrases; the typing guard at 3 % (noise on both hosts so far).

## Review round 2 (Neon on b369a70b: NEEDS WORK, six Spotlight findings; fixed 2026-11-30, D-8963–D-8969)

All six findings were checked against the code and are real; none rejected. The reviewer's two notes (no `spot_touch` on our
own saves with PNOTE_WATCH=0, none on undo of a delete) were real too.

**The subtraction (D-8963).** Round 1's SpotBook file is gone. Each launch's first sync, at an idle moment, wipes this notes
file's own domain and indexes every unlocked note again; the session tracks what it sent in memory (`SpotIndex`). Findings 1
(corrupt or empty book, two processes) and 5's root, and the book half of 2, have nothing left to act on; notes deleted or
locked while pnote was closed, or by a second copy, go with the wipe. The heavy part moved off the UI thread altogether
(D-8964): one Swift Task opens the notes file read-only, reads each note's words and its pictures' words (a new keyed table
`picture_text`), and indexes; pnote's UI thread only builds the request, from the idle step.

| Finding | Fix | Test (result) |
|---|---|---|
| 1. Corrupt/empty book; two processes | no book: each launch wipes and re-indexes (D-8963) | test_spotbook (now SpotIndex): a new launch wipes, only unlocked notes indexed (PASS); M4 reconcile R2/R3: each restart wipes (PASS) |
| 2. EV_ERROR lost across wakes; retry every 30 ms | the ERROR is kept until the stream's END on any wake; a refusal counts nothing, re-asks its removals, re-queues its pictures, backs off 2 s → 5 min (D-8966) | test_spotbook: refusal, backoff 2 s, 4 s … capped at 5 min, removals asked again (PASS) |
| 3. Sync and picture work on the UI thread mid-typing | the sync's reading, picture lookup and indexing in a Swift Task; the UI side only from the idle step (no input for 300 ms); the Vision-landed `instr` scan moved into Swift's query; `picture_text` keyed by name (D-8964, D-8967) | GUARD.startup on the Mac: typing while Vision reads pictures and after the first sync (numbers below) |
| 4. Locks missed (refresh's change check; mid-sync) | refresh counts a `secure` change even when the revision is held back for unsaved words; Swift reads `secure = 0` when it runs; a note locked after it was read is removed at the next sync (D-8968) | M2.lock (Linux): another program locked the open page mid-typing: "PNOTE SECURE", the locked row untouched, the words held (PASS); M4 reconcile R1 (Mac): the same while indexed: gone from the system index (PASS) |
| 5. A picture landing during a sync lost | its name waits on SpotIndex until a sync that didn't start before it (D-8967) | test_spotbook: a picture during a sync is in the next plan (PASS) |
| 6. Scope "0" with Spotlight off | the scope is set from db_path when WebShell starts (D-8965) | M8: the current activity is `<fnv>:<id>` (PASS) |

Also: scripts/mac-ssh writes each run's report into its own folder (~/omxcode-g101/reports/…) through MOJOUI_REPORT_DIR, and
sets its variables first (the "last: unbound variable" death; the Desktop's 1,703 old report folders were left alone, D-8969).
Two checker-hook bugs found on the way (the read-back asked before the first sync; a picture-count overlap the first startup
check didn't reach) are fixed in the check and pnote's test print, never by changing a bar.

### Results after review 2 (docs/goals/101/result-review2.txt)

| Check | Linux | Mac (M4) |
|---|---|---|
| M1 (registry, generated files, SpotIndex, gen_apple) | PASS | – |
| M2 actions | PASS | PASS |
| M2.lock (locked mid-typing, unsaved) | PASS | (in M4 reconcile R1) |
| M3 intents + race | – | PASS (400 runs, 0 wrong, 0 left) |
| M4 Spotlight + reconcile | – | PASS (R1 lock mid-typing and delete while running → gone; R2 restart → wiped, gone; R3 → none) |
| M5–M8 | – | PASS (Vision 159 ms a picture, "Buenos días", Dock, Handoff `<fnv>:<id>`) |

M2–M3 and M5–M8 on the Mac ran on 24911b9f; the two later commits changed only the check's read-back hook and a test print
(first key time), and M4 ran on the final pnote.

### The typing guard after review 2 (goal 82's rows and keys, 3 % on the median, alternated)

- **GUARD.startup (Mac, new): PASS.** race-stress notes + 150 pictures; in all 7 on-runs typing began (8.8–15.7 s) while
  Vision was still reading (pictures landed up to 11.8–18.7 s), after the first sync (≈3.0→3.1 s, 7 notes): off → on
  lat_p95 1.2 → 1.1, lat_code_p95 0.6 → 0.6, gap_p95 2.5 → 1.1, gap_max 8.7 → 1.8 ms. No key worse.
- **GUARD.mac (7 rounds): FAIL by one step.** Every row better or equal on most keys (e.g. stress gap_max 8.8 → 1.8, 600
  lat_code_p95 0.9 → 0.5), but page 20,000 chars lat_code_p95/max 0.9 → 1.0 ms (+11 %: one 0.1 ms step; the after-runs all read
  1.0, the before-runs 0.9–1.1). The smaller gaps likely come from the 30 ms idle tick kept armed while a sync is due (D-8970).
- **GUARD.linux (Xvfb fallback, GPU 0 held by another project; 7 rounds): FAIL.** 600, 600 not warmed and page within 3 %;
  stress +8.6 % and stress not warmed +4.2 % (lat_p95 697.6 → 757.9, 724.6 → 755.0); the fastest runs equal or better (678 vs
  684). A supplementary 15-round run of the two stress rows right after, on a quieter machine: stress 678.4 → 676.6, stress not
  warmed 679.7 → 677.0, no row worse (docs/goals/101/typing-linux-stress15.txt). The verdict stays the 7-round FAIL; no
  goal-101 code runs per key on Linux (Spotlight and Vision are off there).

### Packages (after review 2)

| File | sha256 |
|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.1 MB) | 2438d1053110fb3be2b46d1ec637ff1b3cc78d3c60702ffb54661e309507795d (install_test ok) |
| dist/pnote-mac-arm64.zip (8.5 MB) | 0cd8097245700a93ff10da95ca8066c585847e2ccfe91a99d4f56ceacda3877a (gen_apple --check passed locally and on the Mac; signature ok; libomxswift.dylib and 7 intents inside) |

## Review round 3 (Neon on ed70931c: NEEDS WORK, seven findings; fixed 2026-11-30, D-8971–D-8979)

All seven were checked against the code and are real; none rejected. Finding 6 (two processes) was fixed by a choice, below.

| Finding | Fix | Test (result) |
|---|---|---|
| 1. A lock on picture-text.db could freeze the UI thread | picture-text.db in WAL, its connection waits ≤ 200 ms; the Swift sync reads every row and every picture word first (each lookup reset at once, both files closed) and only then awaits Spotlight; put() reports failure and the picture is read once more later (D-8971) | test_spotlight_locks on the M4: 10 syncs of 1,500 notes that reference read pictures, 4,820 put() beside them, slowest 11.5 ms, 0 dropped (PASS) |
| 2. SQLite errors reported as success | a read ending in anything but DONE (or a lookup in anything but ROW/DONE) is an ERROR → refusal and backoff; the statement closed before any await; pnote turns WAL on for an existing notes file, as the web does (D-8972) | test_spotlight_locks: a query failing at row 700 → ERROR "integer overflow" (PASS) |
| 3. 30 ms WARM_TICK through typing, backoff and syncs | no tick for it any more; a MAC_TICK whose interval is the time left (start delay, backoff, 300 ms quiet), none while a sync is out or nothing is due; it moves with every key so it doesn't fire while typing (D-8973) | the Mac guard was rerun on it (below) |
| 4. spot_touch missed autosaves, merges, renames | in landed() on SAVED and in merged_note() (D-8976) | M2 PASS on both hosts; M4 PASS |
| 5. Cancellation; stuck busy flag; wrong symbol | cancellation checked before each stage; close() cancels and frees the sync; a sync that didn't start is a refusal at once; spotlight_why asks for omx_spotlight_sync (D-8974) | test_spotbook (refusal ends busy) PASS; M4 PASS |
| 6. Two pnote processes on one notes file | one Spotlight writer per notes file: an exclusive flock on <config>/pnote/spotlight/<scope>.lock; another copy turns its Spotlight off and says why. Not single-instance: two windows (or the web app) on one notes file is supported by pnote's file watching; only Spotlight needs one writer (D-8975) | test_spotbook: a second taker refused, free again after the first lets go (PASS) |
| 7. Test gaps | guard_startup on the stress notes + 4,000 pages (150 showing the pictures), failing unless every on-run types during the first sync and Vision; SpotIndex.landed() ends the backoff, the tautological assert replaced (D-8977, D-8978) | below; test_spotbook PASS |

Found on the way: a picture-words sync per landed picture (an empty sync every ~85 ms while 150 unreferenced pictures were read)
is now one sync once the reader drains (D-8978); one failed copy of a run's stdout ended a 70-run guard, so mac-ssh tries three
times (D-8979). The 4,007-note first sync, still out when every startup run ended, was confirmed to land: all 4,007 at 19.1 s
(16 s of Swift work), then the 150 picture-showing notes again once Vision finished.

**Reruns:** Linux M1, M2, M2.lock PASS; Mac M2, M4 (main + reconcile), M5 (main + locks) PASS (docs/goals/101/result-review3.txt).

**GUARD.startup (Mac, 7 rounds, strict): PASS.** In all 7 on-runs typing began at ~8.3 s while the first sync (sent at ~3.0 s)
was still out and Vision was still reading (until ~11.3 s). Off → on: lat_p95 1.7 → 1.6, lat_code_p95 0.8 → 0.8,
gap_p95 6.2 → 4.8, gap_max 12.9 → 5.1 ms. No key worse.

**GUARD.mac (7 rounds, the final code, no 30 ms tick): FAIL by the rule.** 600: lat_p95 1.4 → 1.0, lat_code_p95 0.7 → 0.9
(+29 %; runs 0.6–2.2 before, 0.6–1.5 after), gap_p95 2.4 → 0.9, gap_max 7.4 → 1.7. 600 not warmed: lat_code_p95 1.1 → 0.6,
gap_p95 2.4 → 1.0. stress: lat_p95 1.3 → 1.1, gap_p95 2.6 → 1.0. stress not warmed: 1.2 → 1.1, gap_p95 2.5 → 1.0. page
20,000 chars: lat_p95 1.8 → 1.9 (+5.6 %), lat_code_p95 0.9 → 1.0 (+11 %: 1.0 in all 7 goal-101 runs, 0.9 in 5 of 7 base runs,
the same step as rounds 1 and 2), gap_p95 3.9 → 3.2, gap_max 12.3 → 4.0. The smaller gaps stayed without the tick, so
D-8970's guess was wrong (D-8980); the page row's 0.1 ms may be real (untested guess: the bigger Swift bridge's frameworks
loaded in the process). For the owner to rule on.

### Packages (after review 3)

| File | sha256 |
|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.1 MB) | 7a6ced6db18607211560be3f9efef73497e440b5a4d5fd27e28fcf3ac2071437 (install_test ok) |
| dist/pnote-mac-arm64.zip (8.5 MB) | 8a1342ce7450a20e0b5ba121fcb6279a2ce38237907c4cb9cb2a0b405c0f48f0 (gen_apple --check locally and on the Mac; signature ok; libomxswift.dylib and 7 intents) |

## Review round 4 (Neon on ecab1109: NEEDS WORK; simplified, then fixed, 2026-11-30, D-8981–D-8991)

**Simplified first.**
1. *One way to schedule Spotlight work (D-8981).* mojoui gets App.wakes → `Wake(at_ns, msg)`: a deadline on mojoui.clock, matched
   by msg alone, moved instead of re-created, never polled before it's due, never delivered twice for one deadline; hosts are
   unchanged (Runtime.wake_in includes it). pnote's Mac work is one Wake. tests/test_wakes: a second of keys every 40 ms → 0
   zero-ms wakes, no delivery; one after the pause; none twice.
2. *Notes for new pictures found in Swift (D-8982).* The sync gets the set of new picture names and keeps a note when one of its
   own pictures is in it: no SQL from names, no expression limit, no instr scans.
3. *Bounded pages (D-8983).* Keyset pages of 100: open, read, close both files, flush to Spotlight, next page.

| Finding | Verdict and fix | Test (result) |
|---|---|---|
| 1. Wake churn from the changing-interval timer | real; App.wakes deadlines (D-8981) | test_wakes: 0 zero-ms wakes in a second of keys (PASS) |
| 2. Unbounded memory | real; keyset pages of 100 (D-8983) | test_spotlight_locks on the M4: 6,000 notes of 40 KB (~240 MB of words) in 15.0 s, peak memory 122 → 122 MB (PASS) |
| 3. Picture sync breaks at ~1,000 pictures; words wait for the whole scan | real; the Swift set (D-8982); a sync every 50 pictures, or 10 s, or at the end (D-8984) | test_spotlight_locks: 1,500 new pictures → the 1,500 notes holding them in one pass (PASS); test_spotbook: batching, a refusal keeps 1,500 (PASS) |
| 4. Picture-db open/prepare errors as success; no cancel check there | real; ERROR, cancellation checked per row | test_spotlight_locks: an unopenable pictures file → ERROR (PASS) |
| 5. spot_touch missing on several writes | real; one funnel per connection: our connection's sqlite3_total_changes (any write, any code path) + the writer thread's landings (D-8985) | M2 on both hosts, M4 (PASS) |
| 6. mac-ssh retry exits 0, waits on build failures, no timeouts | real; BatchMode and ConnectTimeout on every scp, the fetch tried only when the app ran, exit 1 when it fails (D-8990) | M1.mac_ssh: an unreachable Mac fails in 11 s (PASS) |

**Found in my own end-to-end reread, fixed:**
- (D-8987) An id the sync was asked to index but found locked or deleted stayed in Spotlight with its older version until a later
  refresh: Swift now takes those out and pnote forgets them.
- (D-8988) With no settings folder, PictureText falls back to ":memory:", which Swift can't open: every sync with pictures would
  have failed for ever; pnote now sends no pictures file then.
- (D-8986) SpotIndex's waiting pictures were searched and popped one by one (quadratic: ≈2.25M string compares on the UI thread
  for 1,500); now a set and the plan's head of the list.
- (D-8989) The first picture scan asked SQLite "read already?" once per file on the UI thread (≈1,500 queries at once); now one query.
- The first sync sent every note id though it says "all"; it no longer does.
- Swift's picture-name scan allocated an array per byte and copied each content blob twice (a 12 MB canvas): now it scans the
  column's bytes in place.

**Reruns (docs/goals/101/result-review4.txt):** Linux M1 (with wakes and mac_ssh), M2, M2.lock PASS; Mac M2, M4 (main +
reconcile), M5 (main + locks) PASS.

**GUARD.startup (Mac, 7 rounds, strict): PASS by the median.** Every on-run typed during the first sync (now ~6 s for 4,007
notes with pages, landing at 9.1–19.4 s; first key 8.3–17.2 s) and during Vision: off → on lat_p95 3.2 → 3.2, lat_code_p95
1.6 → 1.6, gap_p95 7.5 → 4.9, gap_max 13.5 → 9.7 ms. The Mac changed state during it: runs 0–1 at 1440×900, 144 Hz, scale 1;
from run 2 at 1440×827, 120 Hz, scale 2, locked (both sides' latencies doubled); on-run 6 had one 6,359 ms frame gap with key
latency 3.2 ms (frames not presented, keys handled), coinciding with that change.

**GUARD.mac (7 rounds): BLOCKED after 19 of 70 runs (D-8991).** Someone is using the M4 (UserIsActive from its trackpad, a test
window closed after its first step, the display unlocked). No test windows were put in front of them after that; rerun with
`G101_TYPING_ROUNDS=7 scripts/check 101 GUARD.mac` when the Mac is free.

### Packages (after review 4)

| File | sha256 |
|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.1 MB) | e2edd5e109b97e3c19d37cb371949d4f681308567e54b32b5068687e7d161f31 (install_test ok) |
| dist/pnote-mac-arm64.zip (8.5 MB) | 758262df936cedb3b2edf0d1412d61c59078d31ed5e18aaa8ab13cf6377a800a (gen_apple --check locally and on the Mac; signature ok; libomxswift.dylib and 7 intents) |

## Review round 5 (Neon on 7caba4d5: NEEDS WORK, five findings; fixed 2026-11-30, D-8992–D-8997)

All five were checked against the code and are real; none rejected.

| Finding | Fix | Test (result) |
|---|---|---|
| 1. A wake re-armed at the same at_ns was dropped (High) | a delivered deadline is spent only while the app keeps listing that msg at that time; unlisted or moved, it's forgotten (D-8992) | test_wakes: deliver → unlist → re-list the same time → fires; moved earlier → fires earlier (PASS). M4.untouched on the M4: no input after launch, 6 syncs; a picture's words and an outside lock reached Spotlight (PASS) |
| 2. undo_delete didn't sync Spotlight (Medium) | a sync is marked due when the list changes in memory: delete, undo, a failed delete put back (D-8993) | M4.undo on the M4: the note's own buttons through a new generic `tapbox:` step (AppKit and GTK), present at 3.0 s → deleted, gone at 14.4 s → Undo, back at 18.4 s (PASS) |
| 3. poll() delivered stale wakes (Medium) | a due wake is rechecked as still armed at the same time after the updates before it in the poll (D-8994) | test_wakes: an Every whose tick withdraws a Wake due in the same poll → not delivered (PASS) |
| 4. want_many() didn't fail closed (Low-medium) | no PictureText file → nothing queued, the reason printed (D-8995) | code path; covered by the reader's existing checks |
| 5. Rounding; two clock readings in GTK; waiting pictures without their 10 s (Low) | rounded up; Runtime.wake_and_timer_in from one reading, GTK uses it; mac_wake_at gives waiting pictures their deadline while the reader works (D-8996) | test_wakes: 500 ns left → 1 µs; one reading gives the timer's priority (PASS) |

The framework timer path was reread end to end: a delivered deadline is remembered only while the app lists that msg at that
time; a due one is checked again before delivery; a deadline that moves later never makes a host poll at 0 ms (AppKit
reschedules only when the need is earlier, so a later deadline costs one empty poll when the old one expires, not one per key);
a wake that changes nothing on screen doesn't count as a change (D-8051's rule for timer ticks).

**Reruns (docs/goals/101/result-review5.txt):** Linux M1 (wakes, mac_ssh, spotbook, gen_apple), M2, M2.lock PASS; Mac
M2, M4 (main, reconcile, untouched, undo), M5 (main, locks) PASS. Mac checks ran only after the Mac had been idle over 10 minutes.
(M4's undo part first read the held delete's own line as a delete made for good: a checker bug, fixed and rerun, D-8997.)

**GUARD.mac (7 rounds, the Mac idle over 10 minutes before each round, all 7 done): FAIL by the rule, on two one-step keys.**
600: lat_p95 1.1 → 1.0, lat_code_p95 0.5 → 0.6 (+20 %: before 0.5 in 4 of 7 runs, after 0.5 in 3 of 7), gap_p95 2.4 → 0.9,
gap_max 8.4 → 1.8. 600 not warmed: lat_code 0.6 → 0.5, gap_p95 2.4 → 0.9. stress: lat_p95 1.6 → 1.0, gap_p95 3.0 → 1.0.
stress not warmed: 1.2 → 1.1, gap_p95 2.5 → 1.0. page 20,000 chars: lat_p95 1.9 → 1.9, lat_code_p95 0.9 → 1.0 (+11 %: 1.0–1.1 in
all 7 goal-101 runs, 0.9 in 5 of 7 base runs: the same step as rounds 1–4), gap_p95 3.8 → 3.3, gap_max 12.2 → 4.0. Everything
else equal or better. The page row's 0.1 ms is consistent across five guard runs; the owner rules on it.

**Owner's ruling (2026-11-30, D-12002):** the page row's +0.1 ms is accepted. GUARD stays FAIL by its 3 % rule; goal 101
ships on that ruling. Pushed to origin/main from 4e28a365 after review 10.

### Packages (after review 5)

| File | sha256 |
|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.1 MB) | a335beacd1aeb46a0e0fdb3f2b71a36713db3e98705bedf4b176f91ada2bd0f2 (install_test ok) |
| dist/pnote-mac-arm64.zip (8.5 MB) | cdf0c5f0b60428f7fb666ce83ddf223d4e09e97f2228b1c61272785da0294594 (gen_apple --check locally and on the Mac; signature ok; libomxswift.dylib and 7 intents) |
