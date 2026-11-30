# The Swift bridge: Apple's Swift-only frameworks in an omxcode app

Goal 83 (docs/goals/83.md). Mojo already calls C and the Objective-C runtime; Apple's newest frameworks are Swift-only.
The bridge is a small Swift layer, compiled on a Mac into `libomxswift.dylib`, whose plain C functions (`@_cdecl`) Mojo
calls through its normal C FFI. Written for borrowing Apple on-device AI (M2) and the new speech analyser (M3) into
Personal Note (examples/pnote, goal 82-c's AI client and dictation engine).

## What exists

| Module | What | Mac (M4, macOS 27.2) | Linux |
|---|---|---|---|
| `mojoui.swiftbridge` | loads the library, `swift_call`, `SwiftStream` (async Swift work as events) | ✅ M1 | says "macOS only" |
| `mojoui.applellm` | Apple's on-device language model (Foundation Models): streamed text, system prompt, cancel, guided JSON | 🔨 built; the M4's model reports "not ready" (see Known issues) | `start()` fails with the reason |
| `mojoui.applespeech2` | Apple's new speech analyser (SpeechAnalyzer): partial + final words from fed audio or Swift's own microphone | ✅ M3: WER 1/86, first words ~0.7 s | `begin` says why |
| `mojoui.appleintents` | App Intents: actions for Shortcuts / Spotlight / Siri, answered by the app's `update()` | ✅ M4 (in-process) | says why |
| `mojoui.appletranslate` | on-device translation of a string | ✅ goal 101 M7 (a pack is installed now: "Good morning" → "Buenos días") | says why |
| `mojoui.applespotlight` | goal 101: items in Core Spotlight, read back (CSSearchQuery), the open item as NSUserActivity (Handoff) | ✅ goal 101 M4 | says why |
| `mojoui.applevision` (+ `mojoui.picturetext`) | goal 101: the words in a picture (Vision), kept in an FTS5 cache and searched | ✅ goal 101 M5: 129 ms a picture (the first after a start: several s, the model loads) | says why; the cache still finds what's in it |

Demo: `examples/swiftdemo` (one card per module). Checks: `scripts/check 83 [M1 …]`.

## How it works (one paragraph)

`scripts/build.sh <app> mac`, on a Mac, compiles `bridge/swift/Bridge.swift` plus the modules `examples/<app>/swift`
lists into `<App>.app/Contents/Frameworks/libomxswift.dylib` (signed ad hoc like the app). `mojoui.swiftbridge` opens it
with `dlopen` the first time a module is used, so an app without Swift links nothing new and a missing library is a
sentence, not a crash. Every function takes and returns `Int`s only (numbers, addresses, lengths; a string goes as
address + byte length and Swift copies it before returning; never a struct by value). Text comes back by copying into a
buffer Mojo owns. Async work (generation, speech) runs in Swift `Task`s and queues events on a stream identified by a
handle (not an address); each event wakes the AppKit host the same way a finished background job does (the app
delegate's `jobsEnded:` on the main queue → `App.jobs_message()` → `update()`), where the app polls. Nothing blocks the
main thread.

**Who frees what.** Swift never hands Mojo memory to free; Mojo never hands Swift memory to keep. A stream lives until
`free()` (or the Mojo value holding it is dropped: `SwiftStream`'s destructor frees it), which cancels its Task and drops
what it still holds. `swift_live()` and `swift_pending_bytes()` count what is left; tests/test_swiftbridge proves 300
streams (finished, cancelled mid-way, freed early) leave 0 and 0.

## Borrowing it in any app (the checklist)

1. **Modules.** Create `examples/<app>/swift`, one line of module names (and the app's own Swift files, as paths):
   ```
   # the Swift bridge modules this app borrows (scripts/swift_bridge.sh; goal 83)
   llm speech
   ```
   Names: `llm` (Foundation Models), `speech` (SpeechAnalyzer), `translate`, `intents` (then the app's
   `examples/<app>/Intents.swift`). Frameworks newer than the app's macOS 14 floor are weak-linked.
2. **Build line.** Nothing new to type: `scripts/build.sh <app> mac` on the Mac (or `scripts/mac-ssh <app> <steps>`,
   `scripts/mac-package <app>`, which now send `bridge/swift` and `scripts/swift_bridge.sh` too) builds and bundles the
   library when `examples/<app>/swift` exists. On Linux the step prints "built on a Mac only: skipped". By hand:
   `scripts/swift_bridge.sh build/libomxswift.dylib llm speech`, then run with `OMX_SWIFT_LIB=build/libomxswift.dylib`.
3. **Info.plist keys.** Put the permission reasons in `examples/<app>/Info.extra.plist` (one `<key>…</key><value/>` per
   line; scripts/build.sh adds each key the template lacks):
   ```
   	<key>NSMicrophoneUsageDescription</key><string>The microphone is used only while you hold the mic button; no audio is kept.</string>
   	<key>NSSpeechRecognitionUsageDescription</key><string>Your words are recognised on this Mac (on-device); only the text is kept.</string>
   ```
   (goal 82-c puts these two keys in `apple/mac/Info.plist` itself; after that merge the template's wording wins and
   nothing is duplicated.)
4. **Imports.** `from mojoui.applellm import AppleLlmCall, apple_llm_why, APPLE_PROVIDER, APPLE_LABEL`;
   `from mojoui.applespeech2 import analyzer_begin, analyzer_feed, analyzer_end, analyzer_poll, analyzer_free, is_analyzer_engine, analyzer_locale`.
5. **Wake.** Return a message from `App.jobs_message()` and poll your calls there (Swift wakes the host per event), or
   keep polling from the timer you already have (pnote's 30 ms dictation tick works as is).
6. **Show the reason.** Every module has a `*_why()` that is `""` when it can run and otherwise a sentence that says
   what to turn on; show it in the settings row instead of offering a choice that can't work.

## Permission prompts (what the person sees, and when)

| Feature | Prompt | When | If refused |
|---|---|---|---|
| Apple on-device model | none (Apple Intelligence must be on: System Settings → Apple Intelligence & Siri) | — | `apple_llm_why()`: "Apple Intelligence is off: turn it on in …" |
| Speech analyser, fed audio (pnote's own microphone, a recording) | **none** (unlike SFSpeechRecognizer, which needs the Speech Recognition yes even for a recording) | — | — |
| Speech analyser, Swift's microphone (`analyzer_listen`) | Microphone (needs `NSMicrophoneUsageDescription`) | first listen | why: "the microphone isn't allowed (System Settings → Privacy & Security → Microphone)" |
| pnote's own microphone (goal 82-c's `Microphone`) | Microphone | first hold of the mic | 82-c's reason |
| A language's speech model not on the Mac | none; downloaded only when the app says yes (`MOJOUI_ANALYZER_DOWNLOAD=1` or `analyzer_begin_with(locale, download=True)`) | — | why from the first poll: "the speech model for … isn't on this Mac yet" |
| Translation | none; uses only downloaded packs | — | "the en → es language pack isn't downloaded (System Settings → General → Language & Region → Translation Languages)" |
| App Intents | none (Shortcuts lists the app's actions once the app has been opened) | — | — |

## Borrowed into Personal Note (goal 84, 2026-11-29)

Both diffs below are in (mojoui/aisettings.mojo, mojoui/dictation.mojo), plus what the app needed around them:
- **Settings → AI**: "Apple on-device" is the fifth choice on the Mac (hidden on Linux; shown with `apple_llm_why()` only when
  a settings file from a Mac says `"apple"`). No key row. Jam asks it with `jam_schema(map)` (mojoui.jam): JAM_SCHEMA with
  parent/node ids limited to the map's ids and n1…n12, which took the M4's model from a refused answer to 5/5 accepted turns.
- **Voice**: `mojoui.dictation.default_engine()`: `"analyzer"` when `analyzer_why()` is `""`, else `RECOGNISER`
  (SFSpeechRecognizer); an analyser that can't begin falls back to the recogniser at `start()`; `engine_used()` says which
  listens. Settings → Voice on the Mac has an Engine choice. pnote's own microphone still needs the Microphone permission;
  the analyser needs no Speech Recognition permission.
- **`OMX_SWIFT_LIB=off`** turns the bridge off in a process (to exercise the fallbacks on a Mac).
- Checks: `scripts/check 100` (docs/goals/100-check.py, docs/goals/100-report.md).

## Personal Note's files for M2 and M3

- `examples/pnote/swift`: one line, `llm speech` (the build then bundles `libomxswift.dylib` with Foundation Models and
  SpeechAnalyzer; `scripts/build.sh pnote mac` / `scripts/mac-package pnote` as today).
- `examples/pnote/Info.extra.plist`: not needed once goal 82-c's two keys are in `apple/mac/Info.plist`.
- `mojoui/aisettings.mojo` and `mojoui/dictation.mojo`: the two diffs below.

## M2 in Personal Note: "Apple on-device" as one more AI provider

Provider name **`"apple"`** (`APPLE_PROVIDER`), settings label **"Apple on-device"** (`APPLE_LABEL`). No key, no
network, no folder, no child process. `AppleLlmCall` has `BrainCall`'s face (`start(system, user)`, `poll() -> ASK_*`,
`answer`, `error`, `cancel()`, `seconds()`, the same `ASK_*` numbers: the M2 check compares them with goal 82-c's), so the
change to `mojoui/aisettings.mojo` is one branch per method. This diff applies cleanly to goal-82-c's file and was
compiled with this goal's modules (Linux run + macOS object, docs/goals/83/pnote-aisettings.diff):

```diff
--- a/mojoui/aisettings.mojo	2026-11-26 19:11:43.000000000 -0800
+++ b/mojoui/aisettings.mojo	2026-11-26 20:42:15.442518485 -0800
@@ -24,6 +24,7 @@
 from mojoui.process import Process, file_tail
 from mojoui.clock import now_ns
 from mojoui import libc
+from mojoui.applellm import AppleLlmCall, APPLE_PROVIDER, APPLE_LABEL
 
 comptime SETTINGS_FILE = "ai-settings.json"
 comptime KEYCHAIN_SERVICE = "Personal Note AI"
@@ -129,8 +130,8 @@
 
     def validate(mut self) raises:
         """The web's validate(): each field checked, the provider and model one of the known ones."""
-        if self.provider != "claude-code" and self.provider != "azure" and self.provider != "openai":
-            raise Error("Pick Claude Code, Azure OpenAI or an OpenAI-compatible service.")
+        if self.provider != "claude-code" and self.provider != "azure" and self.provider != "openai" and self.provider != APPLE_PROVIDER:
+            raise Error("Pick Claude Code, Azure OpenAI, an OpenAI-compatible service or Apple on-device.")
         if self.claude_model != "sonnet" and self.claude_model != "haiku" and self.claude_model != "opus":
             raise Error("The Claude model must be sonnet, haiku or opus.")
         self.endpoint = check_url(self.endpoint, "Azure endpoint")
@@ -142,8 +143,8 @@
             self.api_version = DEFAULT_API_VERSION
 
     def is_local(self) -> Bool:
-        """An OpenAI-compatible server on this computer (no key needed, nothing leaves)."""
-        return self.provider == "openai" and _loopback(_host_of(self.base_url))
+        """An OpenAI-compatible server on this computer, or Apple's on-device model (no key needed, nothing leaves)."""
+        return (self.provider == "openai" and _loopback(_host_of(self.base_url))) or self.provider == APPLE_PROVIDER
 
     def label(self) -> String:
         """The provider in a few words, for a settings row."""
@@ -151,6 +152,8 @@
             return "Claude Code"
         if self.provider == "azure":
             return "Azure OpenAI"
+        if self.provider == APPLE_PROVIDER:
+            return APPLE_LABEL
         return "Local model" if self.is_local() else "OpenAI-compatible"
 
     def json(self) -> String:
@@ -297,6 +300,7 @@
     var log: String
     var folder: String  # the call's own private folder (0700): its output, removed when read
     var _proc: List[Process]
+    var apple: AppleLlmCall  # provider "apple": Apple's on-device model through the Swift bridge (mojoui.applellm)
 
     def __init__(out self):
         self.state = ASK_FAILED
@@ -307,6 +311,7 @@
         self.log = ""
         self.folder = ""
         self._proc = List[Process]()
+        self.apple = AppleLlmCall()
 
     @staticmethod
     def start(s: AiSettings, system: String, user: String) -> BrainCall:
@@ -321,6 +326,12 @@
             except:
                 c.error = "The recorded reply couldn't be read."
             return c^
+        if s.provider == APPLE_PROVIDER:  # (on this Mac: no key, no folder, no child process)
+            c.kind = APPLE_PROVIDER
+            c.apple = AppleLlmCall.start(system, user)
+            c.state = c.apple.state
+            c.error = c.apple.error
+            return c^
         var base = getenv("TMPDIR", "/tmp") + "/mojoui-brain-" + String(libc.getpid()) + "-" + String(now_ns())
         try:
             makedirs(base, exist_ok=True)
@@ -388,6 +399,11 @@
     def poll(mut self) -> Int:
         if self.state != ASK_RUNNING:
             return self.state
+        if self.kind == APPLE_PROVIDER:
+            self.state = self.apple.poll()
+            self.answer = self.apple.answer
+            self.error = self.apple.error
+            return self.state
         if self._proc[0].running():
             if self.seconds() > Float64(TIMEOUT_S + 5):
                 _ = self._proc[0].stop(500)
@@ -438,6 +454,8 @@
             _ = external_rmdir(self.folder)
 
     def cancel(mut self):
+        if self.kind == APPLE_PROVIDER:
+            self.apple.cancel()
         if self.state == ASK_RUNNING and len(self._proc) > 0:
             self._proc[0].begin_stop()
         self.state = ASK_FAILED
```

Also, in pnote's own files (not part of this goal): the Settings → AI form offers a fourth choice "Apple on-device"
(value `"apple"`), shows `apple_llm_why()` under it when that isn't `""`, and hides the key field for it (`is_local()`
is true). `ai-settings.json` keeps `"provider": "apple"`; the web app's validate() will refuse that value until it knows
it (the Mojo app reads the web's file and vice versa).

**JSON answers (Jam).** `chat_body` asks other providers for `response_format: json_object`. The on-device model has no
"any JSON" mode, but it has guided generation: `AppleLlmCall.start(system, user, schema)` with a JSON Schema returns JSON
that fits it (object, string with enum, integer, number, boolean, array with min/maxItems, nested objects; properties in
written order). For Jam, pass a schema of its answer (`{"edits": [{"op", "parent_id", "node_id", "text", "emoji", "id",
"vote", "reason"}]}`, all but `op` optional) through an optional `schema` parameter on `BrainCall.start` that only the
apple branch reads. Not yet run against the model (see Known issues).

**Limits to say in the UI.** A ~4k-token context window (`"The request is too long for Apple's on-device model"`),
safety guardrails (`"… declined: its safety guardrails flagged the request"`), supported languages only; each is a
sentence in `error`, never a crash.

## M3 in Personal Note: the speech analyser as a dictation engine

Engine name **`"analyzer"`** (the Mac's language) or **`"analyzer:<locale>"`** (`"analyzer:en-GB"`). The five calls have
goal 82-c's `apple_*` signatures (checked by M3), so `Dictation` keeps one session number and picks the calls by engine.
This diff applies cleanly to goal-82-c's `mojoui/dictation.mojo`, compiles, and transcribed a clip through
`Dictation("file:…", "analyzer:en-US")` on the M4 word for word (docs/goals/83/probe_dict_82c.mojo):

```diff
--- a/mojoui/dictation.mojo	2026-11-26 19:11:43.000000000 -0800
+++ b/mojoui/dictation.mojo	2026-11-26 20:56:22.176957418 -0800
@@ -29,6 +29,7 @@
 from mojoui.audio import Microphone, RATE
 from mojoui.speech import SpeechEvent, PARTIAL, FINAL, SpeechModel, SpeechStream
 from mojoui.applespeech import apple_begin, apple_feed, apple_end, apple_poll, apple_free
+from mojoui.applespeech2 import analyzer_begin, analyzer_feed, analyzer_end, analyzer_poll, analyzer_free, is_analyzer_engine, analyzer_locale
 from mojoui.clock import now_ns
 from mojoui.hfcache import hf_hub_cache
 from mojoui import libc
@@ -192,6 +193,7 @@
     var _model: Int  # (an address: Linux SpeechModel / SpeechStream on the heap; 0 until first used)
     var _stream: Int
     var _apple: Int  # macOS: the AppleSpeech session (0 when none)
+    var _analyzer: Bool  # macOS: _apple is a SpeechAnalyzer session (engine "analyzer[:locale]", mojoui.applespeech2)
 
     def __init__(out self, source: String = "", engine: String = PARAKEET, models_dir: String = ""):
         self.source = source
@@ -206,6 +208,7 @@
         self._model = 0
         self._stream = 0
         self._apple = 0
+        self._analyzer = False
 
     def repo(self) -> String:
         return PARAKEET_REPO if self.engine == PARAKEET else self.engine
@@ -261,7 +264,12 @@
                 self.mic.stop()
                 return False
         elif CompilationTarget.is_macos():
-            var a = apple_begin(self.engine)
+            self._analyzer = is_analyzer_engine(self.engine)
+            var a: Tuple[Int, String]
+            if self._analyzer:
+                a = analyzer_begin(analyzer_locale(self.engine))
+            else:
+                a = apple_begin(self.engine)
             if a[0] == 0:
                 self.why = a[1]
                 self.mic.stop()
@@ -290,7 +298,10 @@
                     pass
         elif CompilationTarget.is_macos():
             if self._apple != 0:
-                apple_end(self._apple)
+                if self._analyzer:
+                    analyzer_end(self._apple)
+                else:
+                    apple_end(self._apple)
 
     def cancel(mut self):
         """Ends at once and drops the words still being heard (switching notes)."""
@@ -306,7 +317,10 @@
                 self._stream = 0
         elif CompilationTarget.is_macos():
             if self._apple != 0:
-                apple_free(self._apple)
+                if self._analyzer:
+                    analyzer_free(self._apple)
+                else:
+                    apple_free(self._apple)
                 self._apple = 0
 
     def _hand_over(mut self) -> Bool:
@@ -328,7 +342,10 @@
                 return False
             var got = self.mic.read(self.since)
             if len(got) > 0:
-                apple_feed(self._apple, got)
+                if self._analyzer:
+                    analyzer_feed(self._apple, got)
+                else:
+                    apple_feed(self._apple, got)
                 self.since += len(got)
             return True
         else:
@@ -371,10 +388,16 @@
             if self.state == _LISTENING:
                 _ = self._hand_over()
             if self._apple != 0:
-                var p = apple_poll(self._apple)
-                out = p[0].copy()
-                if p[1] != "":
-                    self.why = p[1]
+                if self._analyzer:
+                    var p = analyzer_poll(self._apple)
+                    out = p[0].copy()
+                    if p[1] != "":
+                        self.why = p[1]
+                else:
+                    var p = apple_poll(self._apple)
+                    out = p[0].copy()
+                    if p[1] != "":
+                        self.why = p[1]
         if self.state == _FINISHING:
             var done = now_ns() > self.finish_by
             for e in out:
```

Then pnote sets `Dictation(…, engine)` from a setting (`"en-US"` = SFSpeechRecognizer as today, `"analyzer"` = this).
Suggested default on macOS 26+: `"analyzer"` (no Speech Recognition prompt, better numbers below), falling back to the
SFSpeechRecognizer engine when `analyzer_why()` isn't `""` (an older macOS).

**Speed and accuracy (M4, four LibriSpeech clips, 86 words, played as a microphone would; docs/goals/83-check.py M3):**

| Engine | Word errors | First words after the voice | Final text after the end | Whole clips at once | Permission |
|---|---|---|---|---|---|
| SpeechAnalyzer (`analyzer`, fastResults, this goal) | 1 / 86 = 1.2 % | ~0.7 s | ~0.2 s | 38× real time | none for fed audio |
| SpeechAnalyzer without fastResults | 1 / 86 | ~3.6 s | ~0.2 s | 46× | none |
| SFSpeechRecognizer (goal 82-c's `apple_*`, on-device) | not measured: BLOCKED | | | | Speech Recognition yes (not given on the M4) |

The SFSpeechRecognizer row needs the owner's Speech Recognition permission (the same click goal 82-c's M5 waits for);
the checker reruns the comparison by itself once it is given.

## App Intents and translation (M4, M5)

- **Intents.** The bridge has the generic half (an inbox: an intent's `perform()` asks the app and waits up to 10 s);
  the app owns its intents in `examples/<app>/Intents.swift` (titles and phrases are compile-time constants that the
  system reads from `Contents/Resources/Metadata.appintents`, which scripts/swift_bridge.sh generates as Xcode does).
  Copy `examples/swiftdemo/Intents.swift`, rename, list it in `examples/<app>/swift` after `intents`, call
  `intents_listen()` at start and answer `intents_next()` in `update()` with `intent_reply(id, text)`.
- **Translation.** `Translation.start("en", "es", text)`; `poll()` like the others. Only packs already downloaded.

## Driven from one registry (goal 101, 2026-11-30)

An app declares its actions once in `mojoui.actions` (name, title, description, JSON-Schema parameters, text or JSON result,
writes, opens, Siri phrase, symbol, Dock flag) and answers them in `update()` on `App.jobs_message` with
`mojoui.actiondesk.take_calls` / `answer`. `scripts/gen_apple.sh <app>` writes `examples/<app>/Intents.swift` (one
AppIntent per action, each perform() sending the action's name and its arguments as one JSON object, AppShortcuts for the
phrases) and `examples/<app>/Info.extra.plist` (NSServices for `Actions.selection`, NSUserActivityTypes for
`Actions.activity`, INAlternativeAppNames for Siri) from it; `--check` fails when they drift. The AppKit host turns the Dock
menu (`applicationDockMenu:`), the Services menu (`omxService:userData:error:`) and a Spotlight result or Handoff
(`application:continueUserActivity:…` → `Actions.opener`) into calls of the same actions. Modules: `intents` + the app's
generated Intents.swift, `spotlight`, `vision`, `translate`. Personal Note: examples/pnote/pnactions.mojo; checks
`scripts/check 101`.

**What the system itself does with them (M4, macOS 27.2.1), checked without the owner:**
- *Listing is not blocked by the dlopen'ed library.* Shortcuts' own tool database (~/Library/Shortcuts/ToolKit/Tools-prod…sqlite,
  read-only) lists goal 83's `com.mojoui.swiftdemo.AddNoteIntent` and `.SearchNotesIntent` as `appIntent` tools with their
  titles: the system reads Metadata.appintents, never the library. Personal Note's goal-101 intents weren't in it yet at the
  end of the goal (the database was last written 11-29 15:34; it syncs on its own schedule).
- *Running them from Siri/Shortcuts needs a real signing identity.* A running app's App Intents runtime registers with `linkd`
  (`com.apple.linkd.autoShortcut`); for our ad-hoc signed bundle linkd answers "Failed to generate bundleIdentity: Unable to get
  teamId" and drops the connection (launched by SSH and by LaunchServices `open` alike). In-process performs of the intent
  structs work (goal 101 M3); the system → app hop is unproven until the app is signed with a team (Developer ID).
- *Services menu: registered.* `pbs -dump` lists "New Personal Note from Selection" from the goal-101 bundle (port PnoteMojo,
  data add_note_from_text) after one launch.
- *Spotlight: received.* `suggestd` logs "received searchableItems for com.mojoui.pnote"; CSSearchQuery reads them back.
- *Spotlight: reconciled (review, D-8957/D-8960).* Keep a `SpotBook` per document file (domain `notes-<scope>`, items
  `<scope>:<id>`): it wipes the domain when its file is missing, removes deleted and private items, and syncs at an idle moment
  after a real change. Never one domain for every file, never an id list in memory only (a locked note stayed searchable).

## Known issues (2026-11-26)

- **The M4's on-device model reports "not ready"** (`SystemLanguageModel.availability = .unavailable(.modelNotReady)`)
  from a test and from the app; the system log shows `assistantd … isOkayToHaveAsset: False`, i.e. macOS itself isn't
  fetching the model. The owner: System Settings → Apple Intelligence & Siri → check Apple Intelligence is on and has
  finished downloading (Mac language and Siri language set to a supported one, e.g. English (US)). Then
  `scripts/check 83 M2`.
- **No translation packs** on the M4: System Settings → General → Language & Region → Translation Languages → download
  Spanish, then `scripts/check 83 M5`.
- **A three-way crash in goal 82-c's test** (goal 84 bisected it further: D-8935; still open). goal 82-c's `tests/test_dictation.mojo` on the Mac, with the engine set to
  `analyzer:en-US`, crashes in tcmalloc (heap corruption) in its first session. Every pair works: `load_wav` + 82-c's Mac
  file microphone (no Swift), that microphone + the analyzer, `load_wav` + the analyzer (tests/test_applespeech2: 8
  sessions), and pnote's real path (`Dictation` + analyzer, no `load_wav`). Repro: docs/goals/83/probe_dict_82c.mojo
  with `LOADWAV=1` (crash) / `0` (word-for-word). Not found yet whose memory it is; look again after the 82-c merge, with
  an ASan build once Mojo's `--sanitize address` links on macOS.
- Shortcuts/Spotlight listing the intents of a bundle whose intent types live in a `dlopen`ed library is unproven (the
  app loads the bridge at start). Owner's look: open Swift demo once from Finder, then search Shortcuts for "Add note".

## Testing on the Mac

- `scripts/mac-swift-test <test.mojo> "<modules>" [VAR=value …] [-- files…]`: a Mojo test with the bridge built there
  (its own folder `~/omxcode-g83`, the Mac lock held). A test with no app calls `swift_pump(ms)` between polls: some
  frameworks (Translation) finish on the main queue, which only an app's run loop drains.
- `MAC_SSH_DIR=omxcode-g83 scripts/mac-ssh swiftdemo docs/goals/83/m1.steps`: the demo app with steps.
