# Goal 101 report: one action registry; Siri, Shortcuts, Spotlight and other free Mac features in Personal Note (2026-11-30)

Branch `goal-101` from origin/main 783bd9c9 (goal 100). Not pushed. Decisions D-8941–D-8955; checks `scripts/check 101`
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
