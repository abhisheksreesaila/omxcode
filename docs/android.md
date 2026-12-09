# Android

Status: **runs on the Android 16 emulator** (goal 7, 2026-10-15). The same `app.mojo` files become Android apps drawn with Android's own views. Not yet run on a physical phone: the APKs carry the arm64 library a phone needs, but no phone was connected.

| Hello | Gallery | Todo |
|---|---|---|
| ![Hello on Android](img/android-hello.png) | ![Gallery on Android](img/android-gallery.png) | ![Todo on Android](img/android-todo.png) |

![The Data Lens on Android (landscape, CPU path)](img/android-lens.png)

## What runs
- **hello, gallery, todo:** every goal-3 component (text, button, text field, switch, dropdown, slider, progress bar, image, divider, spacer, scroll). The gallery's and todo's test steps, done with real input (taps, typed keys, Return), end in exactly the same state as on GTK.
- **layout:** every layout setting (padding, fixed/min/max sizes, fill, grow, justify, align), measured from the real views' bounds with goal 5's rules. Tabs, segmented controls and radio buttons are `RadioGroup`s; long lists are `ListView`s that ask Mojo only for the rows on screen.
- **Data Lens:** the canvas is an `ImageView` showing a bitmap the app paints, with touch drags and pinches as PAN/ZOOM events and Android's frame clock (`Choreographer`) for animation. It uses the CPU path, so 2 million trips instead of 20 (about 15 ms a frame on the emulator). A real swipe pans it exactly as a drag does on GTK.
- **Not yet:** alerts, the date picker, icons and the nav bar are placeholders (goal-4 components come next), and the GPU path is compiled out.

## How it works
Android's views are Java objects, so the host talks to them through **JNI**, Java's C interface. Every native call gets a `JNIEnv`: a table of functions (`FindClass`, `NewObjectA`, `CallVoidMethodA`…). `mojoui/hosts/jni.mojo` calls them by their slot in that table, cast to each call's C signature. It's the same trick `objc.mojo` uses for `objc_msgSend` on Apple, with no binding generator and no C.

`mojoui/hosts/android.mojo` builds the views: `LinearLayout` for stacks (layout settings become `LayoutParams`, weights, gravity and padding), `TextView`, `Button`, `EditText`, `Switch`, `Spinner`, `SeekBar`, `ProgressBar`, `ImageView`, `RadioGroup`, `ListView`, `ScrollView`. Each view's id is its node index + 1, so a callback names its node.

**The one Java file** is `mojoui/hosts/android/MojoActivity.java` (78 lines), part of the framework and never of an app. Android only calls Java objects back: click listeners, text watchers, adapters, frame callbacks. So this Activity loads `libmojoui.so`, calls Mojo's `create()`, and forwards every callback to Mojo (`event`, `touch`, `frame`, `row`). It's an Activity rather than a ~40-line listener used with NativeActivity (D-66). NativeActivity claims the window for native drawing and can't easily find app classes from its thread.

While Mojo changes views itself, a Java field (`quiet`) silences their listeners. The flag lives in Java because callbacks arrive re-entrantly (D-69, the same lesson as GTK).

## Building and running
```bash
scripts/android_setup.sh                       # once: SDK, licences (yours to accept), a phone
scripts/build.sh todo android                  # → build/todo/android/TodoMojo.apk (signed with a local debug key)
adb install -r build/todo/android/TodoMojo.apk # on a phone with USB debugging, or the emulator
```

The build cross-compiles the app and mojoui for `aarch64-linux-android29` (phones) and `x86_64-linux-android29` (emulators). It links each with `ld.lld` against empty libraries that only name Android's `libc`, `libm`, `liblog` and `libdl` (the same trick as `apple/sdk/`). Then it compiles the Java file with `javac` and `d8`, packs the manifest with `aapt2`, aligns the APK with `zipalign` and signs it with `apksigner`. The libraries contain no Mojo runtime library: the few runtime functions are Mojo (`mojoui/hosts/mojo_rt.mojo`).

**Built with `-D MOJOUI_ANDROID`:** this compiles out the GPU path, and uses `clock_gettime`, because Mojo's `perf_counter_ns()` calls Apple's `clock_gettime_nsec_np` even on Android (`mojoui/clock.mojo`).

**Stacks are `MojoActivity.Stack`** (a LinearLayout). When a stack's own cross size is wrap-content (a VStack's width, an HStack's height), LinearLayout takes that size from its wrap children only, so a filling child counts for nothing. A Markdown block (filled paragraphs beside empty gaps) came out 0 px wide and its words never drew (goal 106 C3). `Stack` counts a filling child at its natural size and then stretches it, as the web and AppKit do. That takes two measure passes, and the second runs only when a stack has a filling child. A plain View that fills (a Divider) counts as 0, so it can't take all the room it's offered. A Divider in a row stands up, 1 dp wide, as on every other host (it used to get a horizontal rule's 280 dp).

**SQLite (goal 106 C3).** Android lets an app load only the NDK's public libraries, and SQLite isn't one of them. So when an NDK is installed, `scripts/build.sh` builds SQLite itself and packs it as `lib/<abi>/libsqlite3.so` for x86_64 and arm64-v8a. That is the name `mojoui/sqlite.mojo` already opens.
- Source: SQLite's official amalgamation, `https://sqlite.org/2026/sqlite-amalgamation-3550000.zip` (version 3.55.0, public domain). It is downloaded into `/mnt/data/cache/sqlite` (or `build/cache/sqlite`; `SQLITE_CACHE` overrides it) and never committed. Before use it is checked against the SHA3-256 that sqlite.org publishes on its download page: `d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214`. A mismatch deletes the file and stops the SQLite step.
- Build flags: `-O2`, `SQLITE_THREADSAFE=1`, the usual system defines (FTS3/4/5, RTREE, JSON, math functions, column metadata, STAT4, URI names), `-soname libsqlite3.so`, `-Bsymbolic`, 16 KB pages. Each build is cached by the version, NDK, ABI and flags.
- NDK: r30 (30.0.16248370), installed on the data drive with `sdkmanager --sdk_root=/mnt/data/android-sdk-extra "ndk;30.0.16248370"`. The build uses `ANDROID_NDK_HOME`, else the newest of `/mnt/data/android-sdk-extra/ndk/*` and `$ANDROID_HOME/ndk/*`. With no NDK it says so and builds the APK without SQLite, so threads stay in memory.

## How it's checked
`scripts/check` boots the emulator (AVD `mojoui`, Android 16, x86_64) headless and installs each APK. `scripts/android_drive.py` then drives it with **real input** from `adb shell input`: taps, typed text, Return, swipes, and taps on the slider until it reads the value. It reads the state back from the real views with `uiautomator dump`, using the same step language and state lines as the GTK test mode and the web driver. Labels, fields, switches, choices and buttons are read as Android shows them. Slider and progress values are read from the accessibility description the host gives them (the gallery's own "Volume 70" label confirms the value independently). It also checks the APK's signature and contents, and that the libraries ask Android only for libc/libm/liblog functions.

## Limits
- Not yet run on a physical phone.
- The Data Lens's sidebar is laid out for desktops; on a phone in portrait it leaves little room for the map. The checks run it in landscape at a lower screen density.
- One Java file (78 lines) remains, by design: Android only calls Java objects back.
- A row whose children don't fit wraps onto more lines, as the web's flex row does (`flex-wrap: wrap`; GTK's box never wraps: its window grows to fit instead). `MojoActivity.Stack` first adds up its children's own widths (max-content: a text on one line, a set width, a stack from its children, a growing child as 0), kept until something below asks for a layout; when they don't fit it wraps: a new line where a child doesn't fit, each child measured once, at most its own width and its line's room (a long text wraps inside it), sizes the app set kept, growing children (Spacer, `.grow()`) sharing each line's free room, a filling child as tall as its line's others (on a line of fills only, its own height), each line placed by the stack's gravity (the web centres wrapped lines; Android keeps its left start), lines taller than the row running off its bottom. As on the web, a long text beside an icon goes to its own line unless it `.grow()`s. A row that fits measures as before; a stack measured again with the same specs answers from its last measure, so nested wrapping rows cost one measure a level (probe: 11 + 1 per level, D-10744). Not done: right-to-left wrapping.
- A Paragraph's runs (bold, code, links) draw in the paragraph's own look; only its words are shown.
