#!/usr/bin/env bash
# Build a mojoui example for Linux, Mac and/or iPhone from ONE app file.
#   scripts/build.sh <example> linux|web|mac|ios|sim|android|all      e.g. scripts/build.sh hello all
# Input:  examples/<example>/app.mojo (defines Main)
# Output: build/<example>/linux/<example>            native GTK app (runs here)
#         build/<example>/mac/<Name>Mojo.app (+ .zip)  native AppKit app (Apple Silicon)
#         build/<example>/ios/<Name>Mojo.ipa           native UIKit app (install with apple/install_iphone.sh)
#         build/<example>/sim/<Name>Mojo.app (+ .zip)  the same app for Xcode's iOS Simulator on an Apple Silicon Mac (goal 84)
#         build/<example>/android/<Name>Mojo.apk       Android views via JNI (arm64 phones, x86_64 emulators)
#         build/<example>/web/mojoui_app.so            the app as a Python module, served by mojoui/hosts/web.py
# Env: BUNDLE_PREFIX (default com.mojoui) → bundle ID <prefix>.<example>
set -euo pipefail
cd "$(dirname "$0")/.."
# Machine guard (COMPUTE WINS): the PC hard-stopped ~9 times under parallel load (11-19 to 12-16), and since 11-26 every
# build was meant to run one at a time under ~/.cache/omx-build.lock on ≤ 6 cores. Agents typed that prefix by hand
# (~600 commands); now the script takes it itself. Skipped when a caller already holds the lock (a checker's
# `flock ~/.cache/omx-build.lock taskset …` wrapper, or OMX_BUILD_LOCKED=1), where flock/taskset are missing (the Mac),
# or with OMX_BUILD_GUARD=0 (the Dockerfiles: a builder owns its machine). OMX_BUILD_CORES picks cores (default: the first 6 allowed).
EX="${1:?usage: scripts/build.sh <example> linux|web|mac|ios|sim|android|all}"
WHAT="${2:-all}"
SRC="examples/$EX/app.mojo"
test -f "$SRC" || { echo "no $SRC" >&2; exit 2; }
# (no build that dies at link time on a full disk, COMPUTE WINS: this Linux PC only; the Mac and its CI tarballs lack it).
# (before the build lock: a full disk fails at once; after the lock wait the re-exec checks again)
if [ "$(uname)" = Linux ] && [ -x scripts/disk-free ]; then scripts/disk-free; fi
holds_build_lock() {  # is an ancestor a live `flock …omx-build.lock …` (which holds the lock while its child runs)?
  local pid=$PPID
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null && [ -r "/proc/$pid/status" ]; do
    if [ "$(cat "/proc/$pid/comm" 2>/dev/null)" = flock ] && grep -qa 'omx-build\.lock' "/proc/$pid/cmdline" 2>/dev/null; then return 0; fi
    pid=$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null)
  done
  return 1
}
guard_cores() {  # up to 6 of the CPUs this process may use (a container's cpuset needn't start at 0), comma-joined
  awk '/^Cpus_allowed_list:/ {n = split($2, r, ","); k = 0; out = ""
       for (i = 1; i <= n && k < 6; i++) { m = split(r[i], e, "-"); lo = e[1]; hi = (m > 1 ? e[2] : e[1])
         for (c = lo; c <= hi && k < 6; c++) { out = out (k ? "," : "") c; k++ } }
       print out}' /proc/self/status 2>/dev/null
}
if [ "${OMX_BUILD_GUARD:-1}" != 0 ] && [ -z "${OMX_BUILD_LOCKED:-}" ] && command -v flock >/dev/null && command -v taskset >/dev/null \
   && [ -r /proc/self/status ] && ! holds_build_lock; then
  cores="${OMX_BUILD_CORES:-$(guard_cores)}"
  if [ -n "$cores" ] && taskset -c "$cores" true 2>/dev/null; then
    : "${HOME:=/tmp}"; mkdir -p "$HOME/.cache"
    flock -n "$HOME/.cache/omx-build.lock" true || echo "   waiting for ~/.cache/omx-build.lock (another build runs)" >&2
    exec env OMX_BUILD_LOCKED=1 flock -w 3600 "$HOME/.cache/omx-build.lock" taskset -c "$cores" nice -n 10 bash "$PWD/scripts/build.sh" "$@"
  fi
  echo "   build guard: can't pin cores '$cores' here; building without the lock" >&2
fi
NAME="$(tr '[:lower:]' '[:upper:]' <<< "${EX:0:1}")${EX:1}Mojo"   # hello → HelloMojo
BUNDLE_ID="${BUNDLE_PREFIX:-com.mojoui}.$EX"
MOJO=(pixi run mojo build -I "examples/$EX" -I . -I vendor)
# A machine whose CPU Mojo can't name (Railway's builders: "target 'unknown' is not supported") builds with MOJO_TARGET_CPU set
# (Dockerfile.web: x86-64-v3). Host builds only: a cross build (--target-triple) leaves it unset.
[ -n "${MOJO_TARGET_CPU:-}" ] && MOJO+=(--target-cpu "$MOJO_TARGET_CPU")
# A machine with no GPU leaves Mojo no accelerator to compile kernels for (the same error): MOJO_TARGET_ACCELERATOR names one
# (Dockerfile.web: nvidia:sm_80; the hosted copy has no GPU, so its kernels never run, they only have to compile).
[ -n "${MOJO_TARGET_ACCELERATOR:-}" ] && MOJO+=(--target-accelerator "$MOJO_TARGET_ACCELERATOR")
# An example that uses the omxcore engine package (vendor/omxcore.mojoc, vendor/OMXCORE_COMMIT; its needs file says omxcore) links its Parquet codecs.
LINK=()
if grep -qx omxcore "examples/$EX/needs" 2>/dev/null && [ "$(uname)" != Darwin ]; then source scripts/mxlink.sh; fi  # (Linux's codecs)

mojo_build() {  # mojo_build <args...>: fails if Mojo fails, hides the telemetry warning
  local log; log=$(mktemp)
  if ! "${MOJO[@]}" "$@" >"$log" 2>&1; then grep -v telemetry "$log" >&2; rm -f "$log"; return 1; fi
  grep -v telemetry "$log" || true; rm -f "$log"
}

stamp() { sha256sum "$SRC" | cut -d' ' -f1 > "$1/app.sha256"; }  # which app file this build used

sign() {  # ad-hoc signature: codesign on a Mac, rcodesign on Linux
  if command -v codesign >/dev/null; then codesign --force --sign - "$1"; else rcodesign sign "$1" >/dev/null 2>&1; fi
}

plist() {  # plist <template> <out>
  sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/HelloMojo/$NAME/g" "$1" > "$2"
}

mascots_into() {  # mascots_into <dir>: ship mascot packs beside an app that uses mojoui.mascot, as fonts/ are (D-8427)
  if [ -d "examples/$EX/mascots" ] || grep -rq 'mojoui\.mascot' "examples/$EX/" 2>/dev/null; then
    mkdir -p "$1/mascots"
    if [ -d examples/stage/mascots ]; then cp -R examples/stage/mascots/* "$1/mascots/"; fi
    if [ -d "examples/$EX/mascots" ] && [ "$EX" != stage ]; then cp -R "examples/$EX/mascots"/* "$1/mascots/"; fi
  fi
}

companions() {  # companions <dir>: examples/$EX/companions' programs built beside the app (mojoui.companion starts them, goal 55)
  [ -f "examples/$EX/companions" ] || return 0
  grep -v '^#' "examples/$EX/companions" | while read -r name src kind; do
    [ -n "$name" ] || continue
    echo "   companion: $name ($src)"
    if [ "$kind" = flare ]; then scripts/mojo_flare.sh build "$src" -o "$1/$name" || return 1
    else mojo_build "$src" -o "$1/$name" || return 1; fi
  done
}

build_linux() {
  local out="build/$EX/linux"; mkdir -p "$out"; rm -f "$out/$EX"
  echo "== Linux ($EX): GTK4 + libadwaita"
  local debug=(); [ "${MOJOUI_DEBUG:-}" = 1 ] && debug=(-D MOJOUI_DEBUG) && echo "   (debug build: WebKit's inspector for widget views, source maps)"
  # An app whose needs file says flare talks https (mojoui.http through Flare: TLS 1.2/1.3 via OpenSSL, redirects, compression):
  # Flare's shims are built first (scripts/flare_ffi.sh) and found beside the binary or in build/flare/lib (goal 72 M6, D-7262).
  local flare=()
  if grep -qx flare "examples/$EX/needs" 2>/dev/null; then
    bash scripts/flare_ffi.sh >/dev/null
    flare=(-D MOJOUI_FLARE -Xlinker -rpath -Xlinker '$ORIGIN' -Xlinker -rpath -Xlinker "$PWD/build/flare/lib")
    echo "   (https through Flare)"
  fi
  mojo_build hosts/linux_main.mojo "${debug[@]}" -o "$out/$EX" \
    -Xlinker -lgtk-4 -Xlinker -ladwaita-1 -Xlinker -lgobject-2.0 -Xlinker -lglib-2.0 -Xlinker -lgio-2.0 -Xlinker -lfontconfig -Xlinker -lpango-1.0 "${LINK[@]}" "${flare[@]}"
  mkdir -p "$out/fonts"; cp mojoui/hosts/static/fonts/*.ttf "$out/fonts/"  # the app's own fonts, beside the binary (D-155)
  [ -d fonts ] && cp -R fonts/* "$out/fonts/"  # (mojoui.fonttext's faces with their OFL licences, as the Mac's: a copy outside the checkout drew no words without them, review 6)
  mascots_into "$out"
  companions "$out" || return 1
  # Its JavaScript (docs/js.md, goal 34 M3): each WebComponent runs in a WebKitGTK view loading the web's own bundles,
  # built into $out/webview by the same esbuild step. Where WebKitGTK 6.0 isn't installed, scripts/webkitgtk.sh fetches
  # the pinned package and $out/$EX becomes a launcher that lays it over /usr/lib (bubblewrap, no root: D-608)
  rm -f "$out/$EX.bin"
  pixi run python scripts/web_assets.py --webview "$out/webview" "$EX"
  if [ -f "$out/webview/assets/manifest.json" ]; then
    # (a system WebKitGTK 6.0: webkitgtk.sh prints nothing, no launcher; it can't be fetched (offline, not x86_64): a
    # warning, no launcher, and the app's WebComponents show their `instead` views, D-619)
    local wk=""
    if ! wk="$(scripts/webkitgtk.sh)"; then
      echo "   warning: no WebKitGTK 6.0 (install webkitgtk-6.0, or run scripts/webkitgtk.sh online): WebComponents show their stand-ins" >&2
      wk=""
    fi
    if [ -n "$wk" ]; then
      mv "$out/$EX" "$out/$EX.bin"
      scripts/webkit_launcher.sh "$out" "$EX" "$wk"
    fi
  fi
  # An app whose needs file says speech (mojoui.speech: torch in the app's process, goal 43) runs on the `speech` pixi
  # environment's CPython: $out/$EX becomes a launcher that points Mojo's Python interop at it (D-1412).
  # Machine-local, not relocatable: the launcher hard-codes this checkout's absolute .pixi/envs/speech paths, and the
  # build runs `pixi install -e speech` (torch + CUDA wheels, several GB) first. Moving the checkout or copying the
  # build elsewhere needs a rebuild there.
  # `voice` (goal 72: Kokoro, Parakeet and Silero in the app's process: CPython 3.12) does the same on the `voice` environment.
  local pyenv=""
  for candidate in speech voice; do grep -qx "$candidate" "examples/$EX/needs" 2>/dev/null && pyenv="$candidate"; done
  if [ -n "$pyenv" ]; then
    pixi install -e "$pyenv" >/dev/null
    local env; env="$(pwd)/.pixi/envs/$pyenv"
    local lib; lib="$(ls "$env"/lib/libpython3*.so.1.0 | head -1)"
    mv "$out/$EX" "$out/$EX.bin"
    local flare_dir=""  # (Flare looks for its shims in $CONDA_PREFIX/lib, which is this environment now: tell it where they are)
    if grep -qx flare "examples/$EX/needs" 2>/dev/null; then flare_dir=" FLARE_LIB_DIR=\"$(pwd)/build/flare/lib\""; fi
    printf '#!/bin/sh\n# the app on the %s environment'"'"'s Python (scripts/build.sh, D-1412)\nexport MOJO_PYTHON_LIBRARY="%s" CONDA_PREFIX="%s" PATH="%s/bin:$PATH"%s\nexec "$(dirname "$0")/%s.bin" "$@"\n' \
      "$pyenv" "$lib" "$env" "$env" "$flare_dir" "$EX" > "$out/$EX"
    chmod +x "$out/$EX"
  fi
  stamp "$out"; echo "   $out/$EX"
}

build_web() {
  local out="build/$EX/web"; mkdir -p "$out"; rm -f "$out/mojoui_app.so"
  echo "== Web ($EX): Mojo Python module for FastHTML"
  local apple=()  # (macOS: mojoui's media code calls the Objective-C runtime by name; the library must link it, goal 106 C6)
  if [ "$(uname)" = Darwin ]; then apple=(-Xlinker -lobjc -Xlinker -framework -Xlinker Foundation); fi
  mojo_build hosts/web_main.mojo --emit shared-lib ${LINK[@]+"${LINK[@]}"} ${apple[@]+"${apple[@]}"} -o "$out/mojoui_app.so"
  # Its JavaScript and CSS (docs/js.md), for every app: examples/$EX/web/widgets/* bundled by esbuild into $out/assets
  # by content hash (a web/package.json is installed first with npm ci from its lockfile, into build/$EX/npm), then
  # the lint: every asset App.web_assets() lists was bundled, and nothing else is there
  pixi run python scripts/web_assets.py "$EX"
  stamp "$out"; echo "   $out/mojoui_app.so  (serve: pixi run python mojoui/hosts/web.py $out)"
}

# SQLite for Android (goal 106 C3). mojoui.sqlite dlopens "libsqlite3.so"; Android lets an app load only the NDK's public
# libraries (no SQLite among them) and its own lib/<abi>/, so the APK carries one, built from SQLite's official amalgamation
# (public domain, https://sqlite.org/download.html) with the NDK's clang. Pinned: version, file and the SHA3-256 sqlite.org
# publishes for it; downloaded once into a cache (not committed), checked, then compiled per ABI and cached by version, NDK
# and flags. The NDK: $ANDROID_NDK_HOME, else the newest under /mnt/data/android-sdk-extra/ndk/ or $sdk/ndk/ (installed with
# sdkmanager --sdk_root=/mnt/data/android-sdk-extra "ndk;30.0.16248370"). No NDK: said, and the APK is built without it
# (the app's threads then live only while it runs).
SQLITE_VERSION=3.55.0
SQLITE_ZIP=sqlite-amalgamation-3550000.zip
SQLITE_URL=https://sqlite.org/2026/$SQLITE_ZIP
SQLITE_SHA3=d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214
# (the defines of a typical system build, Debian's and Arch's: threads, FTS3/4/5, R*Tree, JSON, maths, column metadata…)
SQLITE_FLAGS=(-O2 -fPIC -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS3 -DSQLITE_ENABLE_FTS3_PARENTHESIS -DSQLITE_ENABLE_FTS4
  -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_JSON1 -DSQLITE_ENABLE_MATH_FUNCTIONS
  -DSQLITE_ENABLE_COLUMN_METADATA -DSQLITE_ENABLE_DBSTAT_VTAB -DSQLITE_ENABLE_UNLOCK_NOTIFY -DSQLITE_ENABLE_STAT4
  -DSQLITE_SECURE_DELETE -DSQLITE_USE_URI=1 -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -DHAVE_USLEEP=1 -DHAVE_FDATASYNC=1)
# -Bsymbolic: every app process already holds Android's own libsqlite.so (the framework's), with the same sqlite3_* names;
# without it this library's calls to its own exported functions bound to that other SQLite, and opens failed with
# SQLITE_MISUSE ("bad parameter or other API misuse") inside the app while the same library worked in a plain process
SQLITE_LINK=(-shared -Wl,-soname,libsqlite3.so -Wl,-Bsymbolic -Wl,-z,max-page-size=16384 -Wl,--gc-sections)

android_ndk() {  # the NDK's folder, or nothing
  if [[ -n "${ANDROID_NDK_HOME:-}" && -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin" ]]; then echo "$ANDROID_NDK_HOME"; return; fi
  local d best="" bestv=""  # (the newest version among complete NDKs: sorted by version, not by path)
  for d in /mnt/data/android-sdk-extra/ndk/* "${ANDROID_HOME:-$HOME/Android/Sdk}"/ndk/*; do
    [[ -d "$d/toolchains/llvm/prebuilt/linux-x86_64/bin" ]] || continue
    if [[ -z "$bestv" || "$(printf '%s\n%s\n' "$bestv" "$(basename "$d")" | sort -V | tail -n1)" != "$bestv" ]]; then best=$d; bestv=$(basename "$d"); fi
  done
  echo "$best"
}

android_sqlite() {  # android_sqlite <ndk> <cpu: x86_64|aarch64> <out .so>: SQLite for that ABI, from the cache when built before
  local ndk=$1 cpu=$2 dst=$3
  local cache="${SQLITE_CACHE:-}"
  [[ -n "$cache" ]] || { if [[ -w /mnt/data ]]; then cache=/mnt/data/cache/sqlite; else cache=build/cache/sqlite; fi; }
  mkdir -p "$cache"
  if [[ ! -f "$cache/$SQLITE_ZIP" ]]; then
    echo "   SQLite $SQLITE_VERSION: downloading $SQLITE_URL"
    curl -fsSL --connect-timeout 20 --max-time 600 -o "$cache/$SQLITE_ZIP.part.$$" "$SQLITE_URL" && mv "$cache/$SQLITE_ZIP.part.$$" "$cache/$SQLITE_ZIP"
  fi
  local got; got=$(openssl dgst -sha3-256 -r "$cache/$SQLITE_ZIP" | cut -d' ' -f1)
  if [[ "$got" != "$SQLITE_SHA3" ]]; then
    echo "SQLite: $cache/$SQLITE_ZIP has SHA3-256 $got, not the published $SQLITE_SHA3: refused" >&2
    rm -f "$cache/$SQLITE_ZIP"; return 1
  fi
  local tc="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
  local key; key=$(echo "$SQLITE_VERSION $(basename "$ndk") $cpu ${SQLITE_FLAGS[*]} ${SQLITE_LINK[*]}" | sha256sum | cut -c1-12)
  local so="$cache/libsqlite3-$cpu-$key.so"
  if [[ ! -f "$so" ]]; then
    local src="$cache/sqlite-amalgamation-$SQLITE_VERSION"
    if [[ ! -f "$src/sqlite3.c" || ! -f "$src/sqlite3.h" ]]; then  # (unpacked beside, then moved: an interrupted unzip leaves no half folder)
      rm -rf "$src" "$src.part.$$"; mkdir -p "$src.part.$$"
      unzip -q -j "$cache/$SQLITE_ZIP" '*/sqlite3.c' '*/sqlite3.h' -d "$src.part.$$" && mv "$src.part.$$" "$src"
    fi
    echo "   SQLite $SQLITE_VERSION for $cpu-linux-android29 ($(basename "$ndk"))"
    "$tc/clang" --target="$cpu-linux-android29" "${SQLITE_FLAGS[@]}" "${SQLITE_LINK[@]}" -o "$so.part.$$" "$src/sqlite3.c" -ldl -lm
    "$tc/llvm-strip" --strip-unneeded "$so.part.$$" && mv "$so.part.$$" "$so"
  fi
  cp "$so" "$dst"
}

build_android() {  # a signed APK: the app + mojoui as libmojoui.so (arm64 phones, x86_64 emulators) + one Java file
  local out="build/$EX/android"; mkdir -p "$out"; rm -rf "$out"/lib "$out"/*.o "$out"/*.apk "$out"/classes "$out"/dex
  local sdk="${ANDROID_HOME:-$HOME/Android/Sdk}"
  local bt; bt="$(ls -d "$sdk"/build-tools/* 2>/dev/null | sort -V | tail -n1)"
  local jar; jar="$(ls -d "$sdk"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -n1)"
  [[ -n "$bt" && -n "$jar" ]] || { echo "no Android SDK at $sdk (run scripts/android_setup.sh)" >&2; return 1; }
  echo "== Android ($EX): Android views via JNI, $(basename "$(dirname "$jar")")"
  local ndk; ndk=$(android_ndk)
  [[ -n "$ndk" ]] || echo "   (no Android NDK: the APK carries no SQLite, so mojoui.sqlite and an agent's kept threads are off on Android; see android_ndk)"
  for abi in arm64-v8a:aarch64 x86_64:x86_64; do
    local dir="${abi%%:*}" cpu="${abi##*:}"
    mkdir -p "$out/lib/$dir" "$out/stubs-$dir"
    # (-D MXFRAME_SERIAL, as apple_objects: no Mojo async runtime is linked here, only mojo_rt's stand-ins, so the omxcore
    # engine's kernels and jobs run in a loop; without it KGEN_CompilerRT_AsyncRT_* stayed undefined and Android refused
    # to load the library: goal 106 C3)
    mojo_build hosts/android_main.mojo -D MOJOUI_ANDROID -D MXFRAME_SERIAL --target-triple "$cpu-linux-android29" --emit object -o "$out/app-$dir.o"
    mojo_build mojoui/hosts/mojo_rt.mojo --target-triple "$cpu-linux-android29" --emit object -o "$out/rt-$dir.o"
    mojo_build mojoui/hosts/no_gpu_rt.mojo --target-triple "$cpu-linux-android29" --emit object -o "$out/nogpu-$dir.o"
    # Empty stand-ins carrying only the system libraries' names (like apple/sdk/*.tbd).
    echo "" | llvm-mc -triple="$cpu-linux-android" -filetype=obj -o "$out/stubs-$dir/empty.o"
    for lib in libc liblog libm libdl; do
      pixi run ld.lld -shared -soname "$lib.so" -o "$out/stubs-$dir/$lib.so" "$out/stubs-$dir/empty.o"
    done
    pixi run ld.lld -shared -soname libmojoui.so -z noexecstack --gc-sections -o "$out/lib/$dir/libmojoui.so" \
      "$out/app-$dir.o" "$out/rt-$dir.o" "$out/nogpu-$dir.o" "$out"/stubs-"$dir"/*.so
    [[ -z "$ndk" ]] || android_sqlite "$ndk" "$cpu" "$out/lib/$dir/libsqlite3.so"
  done
  # The framework's one Java file → dex
  mkdir -p "$out/classes" "$out/dex"
  javac -nowarn --release 11 -cp "$jar" -d "$out/classes" mojoui/hosts/android/MojoActivity.java
  "$bt/d8" --release --min-api 29 --lib "$jar" --output "$out/dex" $(find "$out/classes" -name '*.class')
  # Manifest → base APK, then the dex and the libraries, aligned and signed
  local pkg="dev.mojoui.$EX"
  sed -e "s/__PACKAGE__/$pkg/" -e "s/__LABEL__/$NAME/" mojoui/hosts/android/AndroidManifest.xml > "$out/AndroidManifest.xml"
  # the framework's fonts (Inter, JetBrains Mono, Geist with their OFL licences) as assets: a theme's type on Android (goal 91)
  rm -rf "$out/assets"; mkdir -p "$out/assets/fonts"; cp mojoui/hosts/static/fonts/* "$out/assets/fonts/"
  "$bt/aapt2" link --manifest "$out/AndroidManifest.xml" -I "$jar" --min-sdk-version 29 --target-sdk-version 36 \
    --version-code 1 --version-name 0.1 -A "$out/assets" -o "$out/base.apk"
  (cd "$out/dex" && zip -q ../base.apk classes.dex)
  (cd "$out" && zip -q -r base.apk lib)
  "$bt/zipalign" -f -p 4 "$out/base.apk" "$out/aligned.apk"
  local ks="build/android-debug.keystore"  # a local debug key (never committed: build/ is ignored)
  [[ -f "$ks" ]] || keytool -genkeypair -keystore "$ks" -storepass android -keypass android -alias debug \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=mojo-ui debug" >/dev/null 2>&1
  "$bt/apksigner" sign --ks "$ks" --ks-pass pass:android --out "$out/$NAME.apk" "$out/aligned.apk"
  rm -f "$out/base.apk" "$out/aligned.apk"
  stamp "$out"; echo "   $out/$NAME.apk ($pkg)"
}

apple_objects() {  # apple_objects <dir> <triple> <host-main> [Mojo flags, e.g. -D MOJOUI_DEBUG]
  rm -f "$1"/*.o
  # -D MXFRAME_SERIAL: these objects link no Mojo async runtime (only mojo_rt's stand-ins), so the engine's kernels run
  # in a loop; since omxcore F-210 (goal 70, D-7003) every core is its default on macOS, which needs AsyncRT_*
  mojo_build "$3" -D MXFRAME_SERIAL ${4+"${@:4}"} --target-triple "$2" --emit object -o "$1/app.o"  # (${4+…}: macOS's bash 3.2 under set -u)
  mojo_build mojoui/hosts/mojo_rt.mojo --target-triple "$2" --emit object -o "$1/mojo_rt.o"
}

bundle_runtime() {  # bundle_runtime <app> [exe]: Modular's runtime libraries the native build links (and theirs), byte for byte
  # (Modular's own signatures; the executable's rpath finds them all), into the app with Modular's licence and our
  # notice (apple/licenses), so it runs without the pixi env (D-309). [exe]: another program in the app (a companion)
  local exe="${2:-$1/Contents/MacOS/$NAME}" fw="$1/Contents/Frameworks" dirs f dep d new=1
  dirs=$(otool -l "$exe" | awk '$1=="cmd" && $2=="LC_RPATH" {getline; getline; print $2}' | sort -u)
  local rpaths="$dirs"; dirs="$dirs $PWD/.pixi/envs/default/lib"  # (Flare's shims' OpenSSL, zlib, brotli: the env's lib)
  mkdir -p "$fw" "$1/Contents/Resources/Licenses"
  while [ $new = 1 ]; do new=0  # (until no library needs one we haven't copied)
    for f in "$exe" "$fw"/*.dylib "$fw"/*.so; do [ -e "$f" ] || continue
      for dep in $(otool -L "$f" | awk 'NR>1 && $1 ~ /^@rpath\// {sub("@rpath/", "", $1); print $1}'); do
        [ -e "$fw/$dep" ] && continue
        for d in $dirs; do [ -e "$d/$dep" ] && { cp "$d/$dep" "$fw/$dep"; chmod u+w "$fw/$dep"; new=1; break; }; done
        [ -e "$fw/$dep" ] || { echo "bundle_runtime: $dep not found in $dirs" >&2; return 1; }
      done
    done
  done
  for d in $rpaths; do install_name_tool -delete_rpath "$d" "$exe" 2>/dev/null || true; done
  install_name_tool -add_rpath @executable_path/../Frameworks "$exe"
  cp apple/licenses/*.txt "$1/Contents/Resources/Licenses/"
  echo "   bundled: $(ls "$fw")"
}

companions_mac() {  # companions_mac <app>: on a Mac, examples/$EX/companions built into Contents/MacOS with their runtime, and
  # Flare's shims (and theirs) in Contents/Frameworks finding each other by @loader_path (goal 55). Not on Linux: the
  # shims are native libraries
  [ -f "examples/$EX/companions" ] || return 0
  if [ "$(uname)" != Darwin ]; then echo "   companions: built on a Mac only (Flare's shims are native libraries): skipped"; return 0; fi
  local fw="$1/Contents/Frameworks" name src kind so d
  mkdir -p "$fw"
  while read -r name src kind; do
    case "$name" in ''|'#'*) continue ;; esac
    echo "   companion: $name ($src)"
    if [ "$kind" = flare ]; then
      scripts/mojo_flare.sh build "$src" -o "$1/Contents/MacOS/$name"
      for so in build/flare/lib/libflare_*.so; do
        cp -f "$so" "$fw/"; chmod u+w "$fw/$(basename "$so")"
        for d in $(otool -l "$fw/$(basename "$so")" | awk '$1=="cmd" && $2=="LC_RPATH" {getline; getline; print $2}'); do install_name_tool -delete_rpath "$d" "$fw/$(basename "$so")"; done
        install_name_tool -add_rpath @loader_path "$fw/$(basename "$so")"
      done
    else
      mojo_build "$src" -o "$1/Contents/MacOS/$name"
    fi
    bundle_runtime "$1" "$1/Contents/MacOS/$name"
  done < "examples/$EX/companions"
  # (install_name_tool broke their signatures: an arm64 Mac runs nothing unsigned)
  for so in "$fw"/*.so "$fw"/*.dylib "$1/Contents/MacOS"/*; do [ -f "$so" ] && codesign --force --sign - "$so" 2>/dev/null || true; done
}

swift_bridge_mac() {  # swift_bridge_mac <app>: examples/$EX/swift's modules in the Swift bridge's library, in Contents/Frameworks
  # (goal 83, mojoui.swiftbridge opens it at run time); on a Mac only (Xcode's swiftc): elsewhere the app says "no Swift bridge"
  [ -f "examples/$EX/swift" ] || return 0
  bash scripts/swift_bridge.sh "$1/Contents/Frameworks/libomxswift.dylib" $(bash scripts/swift_bridge.sh --modules-of "$EX")
}

plist_extra() {  # plist_extra <Info.plist>: examples/$EX/Info.extra.plist's lines (one <key>…</key><value/> per line) before
  # the last </dict>, each key only when the template lacks it (a permission's reason, an app's own setting; goal 83)
  local extra="examples/$EX/Info.extra.plist" line k
  [ -f "$extra" ] || return 0
  : > "$1.add"
  while IFS= read -r line; do
    case "$line" in *"<key>"*) ;; *) continue ;; esac
    k=$(printf '%s' "$line" | sed 's/^[^<]*<key>\([^<]*\)<\/key>.*/\1/')  # (the line's first key: a dict value has keys of its own)
    line=${line//HelloMojo/$NAME}  # (as plist() does: the bundle's own name, e.g. the Services menu's NSPortName, goal 101)
    grep -q "<key>$k</key>" "$1" || printf '%s\n' "$line" >> "$1.add"
  done < "$extra"
  awk -v add="$1.add" '/<\/dict>/ {last=NR} {lines[NR]=$0} END {for (i=1;i<=NR;i++) {if (i==last) {while ((getline l < add) > 0) print l} print lines[i]}}' "$1" > "$1.new"
  mv "$1.new" "$1"; rm -f "$1.add"
}

build_mac() {
  local out="build/$EX/mac"; mkdir -p "$out"
  if [ -f "examples/$EX/gen_apple.mojo" ]; then  # (goal 101, D-8958: its App Intents and Info.plist lines must match its action registry)
    GEN_APPLE_NOLOCK=1 bash scripts/gen_apple.sh "$EX" --check || { echo "== Mac ($EX): examples/$EX's Apple files don't match its actions: run scripts/gen_apple.sh $EX"; exit 1; }
  fi
  local app="$out/$NAME.app"
  # MOJOUI_DEBUG=1: a debug build, as on Linux (D-679): each widget's WKWebView inspectable from Safari's Develop menu,
  # bundles with source maps; release builds (the default) have neither
  local debug="${MOJOUI_DEBUG:-}"; [ "$debug" = 1 ] && echo "   (debug build: WebKit's inspector for widget views, source maps)"
  # Background jobs get threads of their own, as on Linux (D-792): the engine's Apple build otherwise runs a job inside
  # its start call, on the main thread, and a long one freezes the window. MOJOUI_SERIAL_JOBS=1 builds the old way, to compare
  # (serial: a define nothing reads, so the engine's switch is simply absent; one flag either way keeps bash 3.2's set -u happy)
  local jobs=MXFRAME_JOB_THREADS; [ "${MOJOUI_SERIAL_JOBS:-}" = 1 ] && jobs=MOJOUI_SERIAL_JOBS && echo "   (jobs on the main thread)"
  if [ "$(uname)" = Darwin ] && [ -n "${MAC_GPU:-}" ]; then
    # On a Mac, with its GPU (omxcode#3): a native build, Metal kernels compiled by Apple's toolchain, Mojo's runtime
    # libraries bundled in the app (bundle_runtime, D-309); MOJOUI_MAC_GPU lets pixel functions draw on the GPU straight
    # into an IOSurface the host shows (D-5311). MAC_GPU: an accelerator
    # (metal:1 on GitHub's virtual GPU) or "native" (MAX names this Mac's own GPU)
    echo "== Mac ($EX): AppKit, arm64, native, GPU ($MAC_GPU)"
    rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
    local frameworks=(-Xlinker -framework -Xlinker AppKit -Xlinker -lobjc)
    # mojoui.http through NSURLSession (mojoui/http_apple.mojo: the OS's TLS), unless the app asks for Flare (D-9003)
    grep -qx flare "examples/$EX/needs" 2>/dev/null || frameworks+=(-D MOJOUI_APPLE_HTTP)
    # (D-7979) the input-method shim: NSTextInputClient's struct-taking methods in Objective-C (bridge/mac_ime.m)
    if xcrun --find clang > /dev/null 2>&1; then
      xcrun clang -c -O2 -fno-objc-arc -mmacosx-version-min=14.0 bridge/mac_ime.m -o "$out/mac_ime.o"
      frameworks+=(-Xlinker "$out/mac_ime.o" -Xlinker -framework -Xlinker Cocoa -Xlinker -export_dynamic)
    fi
    if [ "$MAC_GPU" = native ]; then  # (two calls: an empty array is "unbound" under set -u in macOS's bash 3.2)
      if [ "$debug" = 1 ]; then mojo_build hosts/mac_gpu_main.mojo -D MOJOUI_MAC_GPU -D MOJOUI_DEBUG -D "$jobs" -o "$app/Contents/MacOS/$NAME" "${frameworks[@]}"
      else mojo_build hosts/mac_gpu_main.mojo -D MOJOUI_MAC_GPU -D "$jobs" -o "$app/Contents/MacOS/$NAME" "${frameworks[@]}"; fi
    elif [ "$debug" = 1 ]; then
      mojo_build hosts/mac_gpu_main.mojo -D MOJOUI_MAC_GPU -D MOJOUI_DEBUG -D "$jobs" --target-accelerator "$MAC_GPU" -o "$app/Contents/MacOS/$NAME" "${frameworks[@]}"
    else
      mojo_build hosts/mac_gpu_main.mojo -D MOJOUI_MAC_GPU -D "$jobs" --target-accelerator "$MAC_GPU" -o "$app/Contents/MacOS/$NAME" "${frameworks[@]}"
    fi
    bundle_runtime "$app"
    companions_mac "$app"
  else
    echo "== Mac ($EX): AppKit, arm64 macOS 14+ (https through NSURLSession)"
    if [ "$debug" = 1 ]; then apple_objects "$out" arm64-apple-macosx14.0 hosts/mac_main.mojo -D MOJOUI_APPLE_HTTP -D MOJOUI_DEBUG -D "$jobs"
    else apple_objects "$out" arm64-apple-macosx14.0 hosts/mac_main.mojo -D MOJOUI_APPLE_HTTP -D "$jobs"; fi
    # (no Modular runtime in this .app: the stand-ins for what the AppKit host's Metal 2D, hang watch and argv still name
    # since goal 75 (mac_rt), and the GPU fields' release functions (no_gpu_rt, as on Android); D-9002)
    mojo_build mojoui/hosts/mac_rt.mojo --target-triple arm64-apple-macosx14.0 --emit object -o "$out/mac_rt.o"
    mojo_build mojoui/hosts/no_gpu_rt.mojo --target-triple arm64-apple-macosx14.0 --emit object -o "$out/no_gpu_rt.o"
    rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
    pixi run ld64.lld -arch arm64 -e _mojo_entry -dead_strip -no_adhoc_codesign \
      -platform_version macos 14.0 26.0 -o "$app/Contents/MacOS/$NAME" "$out"/*.o apple/sdk/macos/*.tbd
    companions_mac "$app"
  fi
  swift_bridge_mac "$app"
  plist apple/mac/Info.plist "$app/Contents/Info.plist"
  plist_extra "$app/Contents/Info.plist"
  mkdir -p "$app/Contents/Resources/fonts"; cp mojoui/hosts/static/fonts/*.ttf "$app/Contents/Resources/fonts/"
  [ -d fonts ] && cp -R fonts/* "$app/Contents/Resources/fonts/"  # (mojoui.fonttext's faces, OFL, with their licences: goal 79)
  mascots_into "$app/Contents/Resources"
  # Its JavaScript (docs/js.md, goal 34b M2): each WebComponent runs in a WKWebView loading the web's own bundles, built
  # into Resources/webview by the same esbuild step (nothing for an app without web/widgets/)
  pixi run python scripts/web_assets.py --webview "$app/Contents/Resources/webview" "$EX"
  printf 'APPL????' > "$app/Contents/PkgInfo"
  sign "$app"
  rm -f "$out/$NAME-mac.zip"; (cd "$out" && zip -qry "$NAME-mac.zip" "$NAME.app")
  if [ -d "$app/Contents/Frameworks" ]; then (cd apple/licenses && zip -qj "../../$out/$NAME-mac.zip" NOTICE.txt); fi  # (beside the app)
  stamp "$out"; echo "   $app (+ $out/$NAME-mac.zip)"
}

build_ios() {
  local out="build/$EX/ios"; mkdir -p "$out"
  echo "== iPhone ($EX): UIKit, arm64 iOS 17+ (https through NSURLSession)"
  apple_objects "$out" arm64-apple-ios17.0 hosts/ios_main.mojo -D MOJOUI_APPLE_HTTP
  local app="$out/Payload/$NAME.app"; rm -rf "$out/Payload" "$out/$NAME.ipa"; mkdir -p "$app"
  pixi run ld64.lld -arch arm64 -e _mojo_entry -dead_strip -no_adhoc_codesign \
    -platform_version ios 17.0 26.0 -o "$app/$NAME" "$out"/*.o apple/sdk/ios/*.tbd
  plist apple/ios/Info.plist "$app/Info.plist"
  mkdir -p "$app/fonts"; cp mojoui/hosts/static/fonts/*.ttf "$app/fonts/"  # the app's own fonts (D-155), registered at start
  mascots_into "$app"
  printf 'APPL????' > "$app/PkgInfo"
  sign "$app"
  (cd "$out" && zip -qry "$NAME.ipa" Payload)
  stamp "$out"; echo "   $out/$NAME.ipa"
}

build_sim() {  # the iPhone build for Xcode's iOS Simulator (Apple Silicon Macs): the same code with the simulator's platform tag (goal 84)
  local out="build/$EX/sim"; mkdir -p "$out/sdk"
  echo "== iOS Simulator ($EX): UIKit, arm64-apple-ios17.0-simulator (https through NSURLSession)"
  apple_objects "$out" arm64-apple-ios17.0-simulator hosts/ios_main.mojo -D MOJOUI_APPLE_HTTP
  # (the same stubs, for the simulator's target: a .tbd names the platform it may link for)
  for f in apple/sdk/ios/*.tbd; do sed 's/\[ arm64-ios \]/[ arm64-ios-simulator ]/g' "$f" > "$out/sdk/$(basename "$f")"; done
  local app="$out/$NAME.app"; rm -rf "$app" "$out/$NAME-sim.zip"; mkdir -p "$app"
  pixi run ld64.lld -arch arm64 -e _mojo_entry -dead_strip -no_adhoc_codesign \
    -platform_version ios-simulator 17.0 26.0 -o "$app/$NAME" "$out"/*.o "$out"/sdk/*.tbd
  plist apple/ios/Info.plist "$out/Info.plist.in"  # (then the simulator's platform names; no sed -i: macOS's differs)
  sed -e 's#<string>iPhoneOS</string>#<string>iPhoneSimulator</string>#' -e 's#<string>iphoneos</string>#<string>iphonesimulator</string>#' "$out/Info.plist.in" > "$app/Info.plist"
  rm -f "$out/Info.plist.in"
  mkdir -p "$app/fonts"; cp mojoui/hosts/static/fonts/*.ttf "$app/fonts/"
  mascots_into "$app"
  printf 'APPL????' > "$app/PkgInfo"
  sign "$app"
  (cd "$out" && zip -qry "$NAME-sim.zip" "$NAME.app")
  stamp "$out"; echo "   $app (+ $out/$NAME-sim.zip; install: xcrun simctl install booted $NAME.app)"
}

case "$WHAT" in
  linux) build_linux ;;
  web) build_web ;;
  mac) build_mac ;;
  ios) build_ios ;;
  sim) build_sim ;;
  android) build_android ;;
  all)  # every platform, or only those listed in examples/<example>/platforms
    for p in $(cat "examples/$EX/platforms" 2>/dev/null || echo linux web mac ios); do "build_$p"; done ;;
  *) echo "usage: scripts/build.sh <example> linux|web|mac|ios|sim|android|all" >&2; exit 2 ;;
esac
