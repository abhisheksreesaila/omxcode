# Goal 83 report: a Swift bridge for mojoui (2026-11-26)

| Milestone | Result | Evidence (scripts/check 83, owner's M4, macOS 27.2.1, Swift 6.4.2) |
|---|---|---|
| M1 Bridge | PASS | hello from Swift; 5-part async stream over Swift wakes (no timer); 300 streams freed → 0 live, 0 bytes; Linux stubs + swiftdemo on GTK |
| M2 Foundation Models | PASS | shape = goal 82-c's BrainCall (ASK_* equal), Linux stub PASS; Mac (after the owner enabled Apple Intelligence): 2 streamed parts, first at 1.3 s; system prompt obeyed ('PINEAPPLE'); cancel 15 µs, live 0; guided JSON {city, population, landmarks}; swiftdemo streamed an answer |
| M3 SpeechAnalyzer | PASS | WER 1/86, partials on every clip, first words ~0.73 s, final ~0.2 s after end, 38× real time, no permission prompt; swiftdemo 0/24. SFSpeechRecognizer comparison BLOCKED (Speech Recognition permission) |
| M4 App Intents (stretch) | PASS | metadata declares AddNoteIntent + SearchNotesIntent; in-process perform → Mojo update() → reply. Shortcuts listing: owner's look |
| M5 Translation (stretch) | PASS | after the owner downloaded Spanish and Hindi (2026-11-30): en → es "¡Buenos días! Gracias por tu ayuda, amigo mío." in 676 ms, live 0; Linux stub "unavailable here". Extra probe: en → hi "सुप्रभात! आपकी मदद के लिए धन्यवाद, मेरे दोस्त।" (357 ms) and back to the exact English (95 ms) (D-8816) |
| M6 Borrow guide | PASS | docs/swift-bridge.md with both pnote diffs (git-apply-checked against goal-82-c), components matrix |

Reviewer: round 1 NEEDS WORK (mic race, lock, checks) → fixed (D-8814); round 2: all fixes sound, NEEDS WORK only
because M2 hadn't run on the Mac; round 3 after `scripts/check 83 M2` PASS (D-8815): **PASS** (M5 stretch then BLOCKED; PASS 2026-11-30, D-8816). Its follow-ups, not
blocking: swiftdemo's step reads only the final answer (sample it right after Ask to prove it grows in the window), and
two parts 48 ms apart is the spec's bare minimum.

Owner clicks: (1) done 2026-11-26 (Apple Intelligence on; M2 PASS); (2) done 2026-11-30 (Spanish and Hindi; M5 PASS); (3) optional: allow Speech Recognition for the SFSpeechRecognizer
comparison; (4) optional: open Swift demo from Finder, tap Listen (microphone prompt), and look for "Add note" in Shortcuts.

Open: D-8813 (a three-way crash in goal 82-c's own dictation test with the analyzer; pnote's real path runs clean).
