# Goal 83 report: a Swift bridge for mojoui (2026-11-26)

| Milestone | Result | Evidence (scripts/check 83, owner's M4, macOS 27.2.1, Swift 6.4.2) |
|---|---|---|
| M1 Bridge | PASS | hello from Swift; 5-part async stream over Swift wakes (no timer); 300 streams freed → 0 live, 0 bytes; Linux stubs + swiftdemo on GTK |
| M2 Foundation Models | BLOCKED | shape = goal 82-c's BrainCall (ASK_* equal), Linux stub PASS; the Mac's model is "not ready" (`assistantd … isOkayToHaveAsset: False`) |
| M3 SpeechAnalyzer | PASS | WER 1/86, partials on every clip, first words ~0.73 s, final ~0.2 s after end, 38× real time, no permission prompt; swiftdemo 0/24. SFSpeechRecognizer comparison BLOCKED (Speech Recognition permission) |
| M4 App Intents (stretch) | PASS | metadata declares AddNoteIntent + SearchNotesIntent; in-process perform → Mojo update() → reply. Shortcuts listing: owner's look |
| M5 Translation (stretch) | BLOCKED | no language pack downloaded on the Mac |
| M6 Borrow guide | PASS | docs/swift-bridge.md with both pnote diffs (git-apply-checked against goal-82-c), components matrix |

Reviewer: round 1 NEEDS WORK (mic race, lock, checks) → fixed (D-8814); round 2: all fixes sound, NEEDS WORK only
because M2 hasn't run on the Mac; becomes PASS when `scripts/check 83 M2` passes.

Owner clicks: (1) System Settings → Apple Intelligence & Siri: Apple Intelligence on and its model downloaded (Mac and
Siri language a supported one), then `scripts/check 83 M2`; (2) General → Language & Region → Translation Languages →
download Spanish, then `scripts/check 83 M5`; (3) optional: allow Speech Recognition for the SFSpeechRecognizer
comparison; (4) optional: open Swift demo from Finder, tap Listen (microphone prompt), and look for "Add note" in Shortcuts.

Open: D-8813 (a three-way crash in goal 82-c's own dictation test with the analyzer; pnote's real path runs clean).
