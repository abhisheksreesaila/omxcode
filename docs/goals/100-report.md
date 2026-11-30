# Goal 84 report: the Swift bridge in Personal Note, private paste files, the keyring off the UI thread (2026-11-29)

Branch `goal-84` from origin/main b03d81c9 (goal 82), goal 83 (`goal-83-swift-bridge` 5c6e6bc8) merged in. Not pushed.
Decisions D-8920–D-8936; journal "goal 84"; results in docs/goals/100/ (result.txt, rerun-82.txt, rerun-83.txt).

## What was done

- **Merge (D-8920).** Goal 83 merged whole; conflicts only in decisions/journal (both kept) and scripts/check (`82|83|84`).
- **Apple on-device AI (M1).** Goal 83's aisettings diff applied; Settings → AI offers "Apple on-device" on the Mac only (Linux
  hides it; a Mac's settings file shows it with its reason, D-8922). Jam is guided by `mojoui.jam.jam_schema(map)`: the open
  schema let the model invent a node ("tram_28") and parse_jam refused the answer; with the map's ids as enums, 5/5 turns pass
  the unchanged rules (D-8923). The web's refusal words kept for unknown providers (goal 82's test pins them, D-8936).
- **The speech analyser (M2).** Goal 83's dictation diff applied; `default_engine()` makes the analyser the Mac's default when
  the bundle's bridge has it, the recogniser otherwise; an analyser that can't begin falls back to the recogniser (D-8924,
  D-8925). Settings → Voice on the Mac has an Engine choice. Permissions: the analyser fed by pnote's microphone needs only the
  Microphone permission; the recogniser needs Microphone and Speech Recognition (D-8926). `OMX_SWIFT_LIB=off` (D-8934).
- **Pasted pictures (review item 1, M3).** `mojoui.pastefile`: a private folder ($XDG_RUNTIME_DIR/mojoui-paste, else
  $TMPDIR/mojoui-paste-<uid>), 0700, verified by lstat (a symlink or someone else's folder refused), files 0600; GTK and
  AppKit write there; pnote calls `release_paste` after copying each picture into its media store; a person's own copied file
  is never touched (D-8927, D-8928).
- **Keyring off the UI thread (review item 2, M4).** `mojoui.secrets.SecretPresence`: the lookup on a detached thread, the
  answer kept, the host woken (UIWaker) when it lands; pnote's Settings → AI reads it on every rebuild and updates the key row in
  place when it lands (D-8929). Save / Remove key still wait (a person's action, D-8930).

## Check table (final tree, 2026-11-29)

| Check | Linux | Mac (M4, macOS 27.2.1) | Notes |
|---|---|---|---|
| 84 M1 Apple on-device AI | PASS | PASS | Linux: 4 providers, a Mac's file shows the 5th with its reason, Test refused in words. Mac: Test 2.04 s `{"ok": true}`; 5/5 guided Jam turns accepted, slowest 4.3 s; pnote's own Test "Answered in 1.4 s" |
| 84 M2 speech analyser | PASS | PASS | pnote on the Mac, nothing set: engine analyzer, page WER 0/45, first words 1147 ms after the press; Dictation WER 0/13; no bridge → recogniser fallback |
| 84 M3 paste files | PASS | PASS | GTK: $XDG_RUNTIME_DIR/mojoui-paste 0700, placed 96x64, deleted, nothing in /tmp; AppKit: /var/folders/…/T/mojoui-paste-501 0700, placed, deleted; unit test both |
| 84 M4 keyring | PASS | PASS (unit) | a keyring stuck 60 s: Settings → AI open + 3 rebuilds 6.8 s vs 7.0 s with one that answers, asked once, answer landed as Remove key; unit: frames ≤ 2.4 ms late over a 10 s stuck lookup; real Secret Service and a throwaway keychain |
| 82 INTEG | BLOCKED | BLOCKED | Linux drop: testscreen refused by scripts/gpu-free (see below); Mac: "the Mac's screen is locked" (mac81 clock) |
| 82 M5 voice | BLOCKED | BLOCKED | Linux engine/pnote need the GPU (gpu-free no); Mac: SFSpeechRecognizer permission, unchanged since goal 82 (the analyser path is 84 M2) |
| 82 M6 AI | secrets, jam PASS; ai PASS after D-8936 (its rerun output: the review's run of test_ai's rules part); pnote not run | secrets PASS | the recorded rerun (docs/goals/100/rerun-82.txt) says FAIL: `ai` (goal 83's sentence, fixed by D-8936) and pnote as a checker error, because gpu-free refused its window (GPU 0 held by another project), so the pnote part never ran |
| 83 M1 bridge | PASS | PASS | 5 parts over Swift wakes, 300 streams → 0 live |
| 83 M3 SpeechAnalyzer | PASS | PASS | WER 1/86, first words 698 ms; SFSpeech comparison BLOCKED (permission) |
| 79 PACKAGE | PASS | – | installer property, 43 mutants, the package in a scratch folder |
| components / llms | current | – | regenerated after the merge |

**Why so much is BLOCKED on Linux (D-8931, D-8932).** Another project's resident voice service
(`~/.local/share/mojoui-voice/voice_service.py`, up since 11-28 12:01) holds 4.6 GB on GPU 0 at 0 % use, so scripts/gpu-free
(4 GB rule) refuses every hidden-screen window and every GPU run all day. Goal 84's own checker falls back to a private Xvfb
display with CPU drawing only (no GPU touched); goal 82's checkers aren't changed, so their GUI/GPU parts say BLOCKED. They
need a rerun when the GPU is free: `scripts/check 82 INTEG M5 M6`.

## Apple on-device AI and analyser dictation on the Mac (numbers)

- BrainCall with provider `apple` (tests/test_applebrain): Test 0.86–2.35 s across runs; Jam turns 2.7–4.3 s, 5/5 accepted
  (e.g. "Pasteis de nata" under Food, a thumbs up on Food, a ghost "tram twenty eight" under Sights). Against the dylib inside
  the shipped zip: Test 1.84 s, 5/5, slowest 3.75 s.
- pnote's Settings → AI → Apple on-device → Test on the Mac: "Answered in 1.4 s", answer `{"ok": true}`.
- pnote dictating two LibriSpeech clips (45 words, played as its microphone) into a page, nothing configured: engine analyzer,
  WER 0/45, first words 1.15 s after the press, saved at the caret. Speech Recognition permission: not asked.

## D-8813 (goal 82-c's test_dictation crashing with the analyser)

Still crashes on the merged tree (built binary, 3/3): SIGSEGV in tcmalloc under the main thread's next allocation during the
first session. Bisected (D-8935, docs/goals/100/probe_d8813.mojo): needs `load_wav` in main *and* the analyser; clean with no
load, the same bytes read, one big allocation, or the same growth without a file; the file microphone alone after load_wav
(no Swift) is clean; pnote's real path and tests/test_dictation_engines are clean. GuardMalloc doesn't fire and a Mojo list's
buffer is in no malloc zone, so the damaged block is Mojo's own heap; every bridge write into Mojo memory is bounded. lldb is
refused over SSH and Mojo's ASan doesn't link on macOS, so it stops here. It doesn't touch pnote (no load_wav).

## Packages

| File | sha256 | Proof |
|---|---|---|
| dist/pnote-linux-x86_64.tar.gz (9.0 MB) | 829ef1a2c94f757ac1982e99acf30e44554ad98ca70259f326c728c688a28c4b | scripts/install_test.sh ok; goal 79 PACKAGE PASS |
| dist/pnote-mac-arm64.zip (8.4 MB) | b6e30460f1dfe8662f53971a4137e9ff667b1617ea6480e0453cca7f09fb42f7 | built on the M4 (scripts/mac-package, ~/omxcode-g84); holds Contents/Frameworks/libomxswift.dylib; codesign verifies; unzipped into a scratch HOME, run from /tmp: running after 15 s, Metal, its notes file made; its dylib answered test_applebrain (5/5) |

## Not done / open

- Goal 82's INTEG, M5 (Linux), M6 pnote part: BLOCKED by the GPU gate (above); INTEG's Mac half: the Mac's screen was locked.
- D-8813: open (above).
- M4's pnote check was not run red against the old code (the unit test's stuck case and the code path show the change).
- Save / Remove key still wait for the keyring (D-8930).
- On Xvfb pnote draws only when asked (no compositor): fine for checks, noted for anyone reusing the Xvfb path.

## What the owner must do

1. Nothing is required for this goal's work.
2. To close goal 82's blocked reruns: when the `mojoui-voice` service isn't holding GPU 0 (or once you raise gpu-free's limit for
   it), run `scripts/check 82 INTEG M5 M6`; INTEG's Mac half needs the Mac unlocked.
3. Optional, D-8813: at the Mac's keyboard, run `docs/goals/100/probe_d8813.mojo` (MODE=loadwav) under lldb for a symbolized
   stack (SSH sessions can't debug).
4. Optional: Speech Recognition for pnote is now only needed if you pick "Speech recogniser" in Settings → Voice.
