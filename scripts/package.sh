#!/usr/bin/env bash
# Packages a built example as an app someone else can run (the owner checks them by hand).
#   scripts/package.sh omxplorer linux   dist/omxplorer-linux-x86_64.tar.gz: the binary, its fonts, the Mojo runtime
#                                        libraries it loads (found by RUNPATH at $ORIGIN/lib), an icon and install.sh
#                                        (~/.local/lib/omxplorer plus a launcher entry; never a folder an app keeps a
#                                        person's data in: review 6). Needs GTK 4 and, for the GPU path, NVIDIA's driver.
#   scripts/package.sh omxplorer mac     dist/omxplorer-mac-arm64.zip: the AppKit app with its icon, ad-hoc signed again.
# Any gallery app packages the same way (goal 53: every gallery card links its downloads): scripts/package.sh sketch linux.
# Build first (scripts/build.sh <example> linux|mac); this only copies, patches and zips.
set -euo pipefail
cd "$(dirname "$0")/.."
EX="${1:?example}"; WHAT="${2:?linux or mac}"
APP="$EX"; case "$EX" in omxconsole) APP=console ;; esac  # (a product named apart from its example folder)
NAME="$(tr '[:lower:]' '[:upper:]' <<< "${APP:0:1}")${APP:1}Mojo"
ICON_SVG="docs/design/brand/logo-1-icon.svg"  # (D-254: Lens · bars; green, D-4733)
mkdir -p dist
# what the launcher entry and README say, per app: comment|categories|mime types|how to run it
case "$EX" in
  omxplorer) META="Tables, charts and 100 million rows, written once in Mojo|Office;Spreadsheet;|text/csv;x-scheme-handler/omxplorer;|./$EX            (or ./$EX path/to/file.csv)
A robot dataset on Hugging Face, without downloading it:   ./$EX hf://lerobot/droid_1.0.1
(or paste its link on the Start screen; a LeRobot folder or ROS 2 bags on this machine: ./$EX /path/to/folder)
@GPU@" ;;
  sketch) META="Pressure ink with pan and zoom, written once in Mojo|Graphics;||./$EX" ;;
  jot) META="Notes in a SQLite file, searched as you type, written once in Mojo|Office;Utility;||./$EX
Notes are kept in ~/.config/jot/jot.db." ;;
  keeper) META="Keeps a folder searchable with its window closed, written once in Mojo|Utility;||./$EX" ;;
  widgets) META="CodeMirror and ECharts inside a native Mojo app|Development;||./$EX" ;;
  lens) META="20 million points painted on the GPU, written once in Mojo|Science;Graphics;||./$EX
Drawn on an NVIDIA GPU when the driver is there, the CPU otherwise." ;;
  omxconsole) META="Run language models on your own GPU with MAX: find, download, serve, benchmark|Development;Science;||./$EX
The first time, press Install MAX: it fetches Modular's engine (about 1 GB) into ~/.mxc. Have MAX already? It is found on
your PATH, or start the app as MXC_MAX=/path/to/max ./$EX. Models and keys live in ~/.mxc (MXC_HOME to change it); the
endpoint is http://127.0.0.1:11435/v1 (MXC_PORT to change it).
./omxc, beside it, is the command line for agents (and you): ./omxc help lists its commands." ;;
  globe) META="A 3D globe with a day of air traffic, drawn per pixel on the GPU, written once in Mojo|Science;Education;||./$EX
Drawn on an NVIDIA GPU when the driver is there, the CPU otherwise." ;;
  saas) META="Sign in with Google, a tenant of your own, Stripe checkout: SaaS blocks in Mojo|Office;||./run-server.sh \& then ./$EX
The server (saas-server, Mojo on Flare) reads its keys from ~/.config/omxcode/saas.env (make it with scripts/saas_keys.sh
from the omxcode repo); the app finds it at \$SAAS_SERVER (default http://127.0.0.1:8000)." ;;
  pnote) META="Notes, whiteboards and mind maps, written once in Mojo|Office;Utility;||./$EX
Your notes are in ~/.local/share/pnote/notes.db (on a Mac: ~/Library/Application Support/pnote); PNOTE_DB=/path/to/notes.db
./$EX opens another file. The file is made on the first start." ;;
  todo) META="A to-do list in the platform's own controls, written once in Mojo|Utility;||./$EX" ;;
  *) META="Written once in Mojo|Utility;||./$EX" ;;
esac
# programs of the system an app starts, and what for (the installer names the ones that aren't there)
case "$EX" in omxplorer) TOOLS="curl ffmpeg"; USES="curl (7.75 or newer: datasets from Hugging Face), ffmpeg (with ffprobe: videos) and Python 3 with pymupdf (PDFs)" ;; *) TOOLS=""; USES="" ;; esac
# where an app keeps what a person makes, under HOME, besides ~/.local/share/<app> and ~/.config/<app> (the installer keeps off all of them)
case "$EX" in omxconsole) DATA=".mxc" ;; saas) DATA=".local/share/saas-data .config/omxcode" ;; omxplorer) DATA="Documents/omxplorer" ;; *) DATA="" ;; esac
# an app's name as people read it (its command and files keep $EX), and the id macOS knows it by (permissions and updates hang on it: never change one that went out)
case "$EX" in omxplorer) TITLE="omxplore"; MAC_ID="tech.omxlabs.omxplorer" ;; omxconsole) TITLE="omxconsole"; MAC_ID="tech.omxlabs.omxconsole" ;; *) TITLE="$EX"; MAC_ID="" ;; esac
notice() {  # notice <template> <app bundle's name on a Mac>: this app's own: its name, and only the libraries it carries
  sed -e "s/OmxplorerMojo\.app/$2/g" -e "s/omxplorer/$TITLE/g" "$1"
}
IFS='|' read -r COMMENT CATS MIME RUN <<< "$(head -1 <<< "$META")"
NOTE="$(tail -n +2 <<< "$META")"
case "$WHAT" in  # (omxplorer's questions in SQL: what the card is for; D-12641)
  mac) gpu="Queries over tables of a million rows and more can use the Mac's GPU; smaller and edited tables use the CPU. A query's line says where it ran." ;;
  *) gpu="Queries over tables of a million rows and more can use an NVIDIA GPU (a T4, an RTX 20 or newer) when its driver is there;
smaller and edited tables use the CPU. A query's line says where it ran." ;;
esac
NOTE="${NOTE/@GPU@/$gpu}"
case "$EX" in omxplorer|omxconsole) TRIED="run on Ubuntu 24.04; Fedora 40 should do, not yet tried" ;; *) TRIED="Ubuntu 24.04 or Fedora 40 should do; not yet tried on either" ;; esac

icon_png() {  # icon_png <size> <out.png>
  rsvg-convert -w "$1" -h "$1" "$ICON_SVG" -o "$2"
}

modular_licence() {  # modular_licence <folder>: Modular's terms in it are the ones the installed MAX ships, letter for letter (each release has its own; D-12611)
  local site; site=$(compgen -G ".pixi/envs/default/lib/python3*/site-packages" | head -n1 || true)
  cmp "$1/MODULAR-MAX-LICENSE.txt" "$site/max/_artifact/MAX_LICENSE.txt" >&2 || { echo "the licence in $1 isn't the installed MAX's: read the new terms, then copy them to apple/licenses" >&2; exit 1; }
  cmp "$1/MODULAR-THIRD-PARTY-NOTICES.txt" "$(compgen -G "$site/max-*.dist-info/Third-Party-Notices" | head -n1 || true)" >&2 || { echo "the third-party notices in $1 aren't the installed MAX's: copy them to apple/licenses" >&2; exit 1; }
}
inside() { grep -qaE "$1" "${@:2}"; }  # inside <pattern> <programs>: compiled into one of them (their symbols say)

credits() {  # credits <licences folder> <notice> <where the licences are, as the notice says it> <programs>: code and drawings other people made that are IN the programs (not libraries beside them), with their licences (D-12638)
  local dir=$1 to=$2 at=$3; shift 3
  mkdir -p "$dir"
  cp mojoui/hosts/static/icons/LICENSE "$dir/LUCIDE-LICENSE.txt"; cp vendor/LICENSES/skia-BSD-3-Clause.txt "$dir/SKIA-LICENSE.txt"; cp vendor/LICENSES/gpui-Apache-2.0.txt "$dir/GPUI-LICENSE.txt"
  cat >> "$to" <<PARTS

Compiled into the program itself, with the licence texts in $at:
  Lucide's icons (lucide.dev), ISC licence, some of them from Feather, MIT: LUCIDE-LICENSE.txt
  Skia's mask gamma tables, ported to Mojo (Copyright (c) 2011 Google Inc.), BSD 3-Clause: SKIA-LICENSE.txt
  the rounded-box shadow of GPUI (Copyright 2022-2025 Zed Industries, Inc.), Apache License 2.0: GPUI-LICENSE.txt.
    Changed: exact along the straight middle, exact-weight slices at the corners, columns above the diagonal.
PARTS
  if inside 'omxcore::' "$@" || grep -qx omxcore "examples/$APP/needs" 2>/dev/null; then
    echo "  omxcore (github.com/abhisheksreesaila/omxcore), the query engine, under the same MIT licence as $EX: LICENSE.txt" >> "$to"
  fi
  if inside 'flare::|(^|[^:_[:alnum:]])json::' "$@" || grep -qx flare "examples/$APP/needs" 2>/dev/null; then
    cp vendor/LICENSES/flare.txt "$dir/FLARE-LICENSE.txt"; cp vendor/LICENSES/json.txt "$dir/JSON-LICENSE.txt"; cp vendor/LICENSES/json-NOTICE.txt "$dir/JSON-NOTICE.txt"
    cat >> "$to" <<PARTS
  Flare, the HTTP server and client (Copyright (c) 2025 Ehsan M. Kermani), MIT: FLARE-LICENSE.txt
  json, its parser (Copyright (c) 2025 Ehsan M. Kermani), MIT: JSON-LICENSE.txt, with its own notice in JSON-NOTICE.txt
PARTS
  fi
}
beside() {  # beside <libraries' folder> <notice> <licences folder> <folder with webview/, "" none>: the libraries and scripts of others that lie beside the program; refused when one of them isn't named (D-12625)
  pixi run python -B scripts/notices.py libraries "$1" "$2" "$3"
  local web="examples/$APP/web" from
  if [[ -n "$4" && -d "$4/webview" ]]; then
    for from in "build/$APP/npm/node_modules" build/_shared/npm/node_modules; do
      if [[ "$from" == build/_shared/* && ! -f "$web/shared.json" ]] || [[ "$from" == "build/$APP/"* && ! -f "$web/package.json" ]]; then continue; fi
      pixi run python -B scripts/notices.py scripts "$from" "$2" "$3"
    done
  fi
}
if [[ "$WHAT" == "linux" ]]; then
  out="dist/$EX-linux-x86_64"; rm -f "$out.tar.gz" "$out-NOT-FOR-RELEASE.tar.gz"  # (the one before goes first, whatever stops this script: a package that wasn't made leaves none that looks like its own)
  bin="build/$APP/linux/$APP"; [[ -x "$bin" ]] || { echo "build it first: scripts/build.sh $APP linux"; exit 1; }
  [[ -x "$bin.bin" ]] && bin="$bin.bin"  # (widgets: $EX is the launcher script, $EX.bin the app)
  rm -rf "$out"; mkdir -p "$out/lib"  # (made by this script, nobody runs the app there)
  # the build folder as it runs (binary, fonts, a web view's assets), less the build's own notes; widgets.webkitgtk names
  # a folder on this machine only
  # (by name: what else lies in a build folder, an older build kept to compare, isn't the app's)
  names=("$APP" "$APP.bin" fonts webview)
  if [[ -f "examples/$APP/companions" ]]; then while read -r c _; do [[ -n "$c" ]] && names+=("$c"); done < <(grep -v '^#' "examples/$APP/companions"); fi
  for n in "${names[@]}"; do [[ -e "build/$APP/linux/$n" ]] && cp -r "build/$APP/linux/$n" "$out/"; done
  if [[ "$APP" != "$EX" ]]; then
    suffix=""; if [[ "$bin" == *.bin ]]; then suffix=".bin"; fi
    mv "$out/$(basename "$bin")" "$out/$EX$suffix"; bin="${bin%/*}/$EX$suffix"
  fi
  exes=(); for f in "$out"/*; do [[ -f "$f" && -x "$f" ]] && head -c4 "$f" | grep -q ELF && exes+=("$f"); done  # (the app and its companions)
  # every library they need from outside the system (Mojo's runtime, the Parquet codecs): ldd resolves them
  for e in "${exes[@]}"; do ldd "$e" | awk '/=> \// {print $3}' | grep -v -E '^/(usr/)?lib' | while read -r so; do cp -L "$so" "$out/lib/"; done || true; done
  # Flare's shims, dlopened by name through the binary's RUNPATH (TLS, zlib, brotli, fs), and what they need
  if grep -q "build/flare/lib" <(for e in "${exes[@]}"; do readelf -d "$e"; done); then
    for so in build/flare/lib/*.so; do
      cp -L "$so" "$out/lib/"
      ldd "$so" | awk '/=> \// {print $3}' | grep -v -E '^/(usr/)?lib' | while read -r dep; do cp -L "$dep" "$out/lib/"; done || true  # (none outside the system: grep finds nothing)
      patchelf --set-rpath '$ORIGIN' "$out/lib/$(basename "$so")"  # (ours: they find their neighbours in lib/)
    done
  fi
  for e in "${exes[@]}"; do patchelf --set-rpath '$ORIGIN/lib' "$e"; done  # (the libraries stay byte for byte: each already finds its neighbours at $ORIGIN)
  if [[ "$EX" == saas ]]; then  # (the demo's server travels with its client: saas-server, Flare's shims and what they load)
    cp build/saas/server "$out/saas-server"; cp build/flare/lib/libflare_*.so "$out/lib/"
    for f in build/saas/server build/flare/lib/libflare_*.so; do
      { ldd "$f" | awk '/=> \// {print $3}' | grep -v -E '^/(usr/)?lib' || true; } | while read -r so; do cp -L "$so" "$out/lib/"; done
    done
    patchelf --set-rpath '$ORIGIN/lib' "$out/saas-server"
    for so in "$out"/lib/libflare_*.so; do patchelf --set-rpath '$ORIGIN' "$so"; done
    cat > "$out/run-server.sh" <<'RUN'
#!/usr/bin/env bash
# The saas server on http://127.0.0.1:${SAAS_PORT:-8000}, its data in ~/.local/share/saas-data, keys from ~/.config/omxcode/saas.env.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
keys="$HOME/.config/omxcode/saas.env"
if [ -f "$keys" ]; then  # (sourced as shell: only if it's ours and nobody else can read or write it)
  mode=$(stat -c %a "$keys" 2>/dev/null || stat -f %Lp "$keys")
  [ -O "$keys" ] && [ "$mode" = 600 ] || { echo "refusing $keys: make it yours with mode 600 (chmod 600)" >&2; exit 1; }
  set -a; . "$keys"; set +a
fi
umask 077
mkdir -p "$HOME/.local/share/saas-data"; chmod 700 "$HOME/.local/share/saas-data"
secret="$HOME/.local/share/saas-data/secret"
[ -s "$secret" ] || (umask 077 && head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$secret")
export SAAS_SECRET="$(cat "$secret")" SAAS_DATA="$HOME/.local/share/saas-data" SAAS_PORT="${SAAS_PORT:-8000}"
export SAAS_BASE="${SAAS_BASE:-http://127.0.0.1:$SAAS_PORT}"
exec "$here/saas-server"
RUN
    chmod +x "$out/run-server.sh"
  fi
  mkdir -p "$out/licenses"; cp apple/licenses/MODULAR-*.txt linux/licenses/*-*.txt mojoui/hosts/static/fonts/LICENSE-*.txt "$out/licenses/"; notice linux/licenses/NOTICE.txt - > "$out/NOTICE.txt"
  if ! compgen -G "$out/lib/libzstd.so*" > /dev/null; then  # (the Parquet codecs: only where they are)
    sed -i '/^It also carries two compression libraries/,/^libsnappy/d' "$out/NOTICE.txt"; rm -f "$out"/licenses/SNAPPY-COPYING.txt "$out"/licenses/ZSTD-LICENSE.txt
  fi
  for so in $(grep -oE '^  lib[A-Za-z]+\.so' "$out/NOTICE.txt"); do [[ -e "$out/lib/$so" ]] || sed -i "/^  $so /d" "$out/NOTICE.txt"; done
  n=$(grep -cE '^  lib[A-Za-z]+\.so ' "$out/NOTICE.txt" || true); words=(no one two three four five six seven); sed -i "s/carries seven runtime libraries/carries ${words[$n]} runtime libraries/" "$out/NOTICE.txt"
  # every library of Modular's that is in the package is named in the notice with the version it came from (Mojo 1.3 added three)
  for so in "$out"/lib/lib{KGEN,AsyncRT,MSupport,MDriver,LLVMSupport,NVPTX}*.so; do
    [[ -e "$so" ]] || continue
    line=$(grep -E "^  $(basename "$so") " "$out/NOTICE.txt") || { echo "NOTICE.txt doesn't name $(basename "$so")" >&2; exit 1; }
    pkg=$(sed -E 's/.* from ([a-z-]+) .*/\1/;s/-/_/g' <<< "$line"); ver=${line##* }
    compgen -G ".pixi/envs/default/lib/python3*/site-packages/$pkg-$ver.dist-info" > /dev/null || { echo "NOTICE.txt says $(basename "$so") is from $pkg $ver; this environment has another version" >&2; exit 1; }
  done
  if compgen -G "$out/fonts/*/OFL.txt" > /dev/null; then sed -i 's|^licenses/LICENSE-Inter.txt, LICENSE-Geist.txt, LICENSE-JetBrainsMono.txt\.$|licenses/LICENSE-Inter.txt, LICENSE-Geist.txt, LICENSE-JetBrainsMono.txt; so are the ones in its folders: OFL-*.txt.|' "$out/NOTICE.txt"; fi
  modular_licence "$out/licenses"
  for d in "$out"/fonts/*/; do [[ -f "$d/OFL.txt" ]] && cp "$d/OFL.txt" "$out/licenses/OFL-$(basename "$d").txt"; done
  cp LICENSE "$out/LICENSE.txt"
  beside "$out/lib" "$out/NOTICE.txt" "$out/licenses" "$out"
  progs=("${exes[@]}"); if [[ "$EX" == saas ]]; then progs+=("$out/saas-server"); fi
  credits "$out/licenses" "$out/NOTICE.txt" "licenses/" "${progs[@]}"
  python3 scripts/portable.py "$out"  # (refused when it would only run on processors or graphics cards like this machine's)
  icon_png 256 "$out/$EX.png"
  # install.sh: the program in a folder that holds the program and nothing else, a manifest of what it put there, and
  # nothing ever removed that isn't in a manifest it wrote (review 6, P1: the one before removed ~/.local/share/<app>, where
  # pnote keeps a person's notes). scripts/install_test.sh proves it in a scratch HOME.
  sed -e "s|@EX@|$EX|g" -e "s|@TITLE@|$TITLE|g" -e "s|@COMMENT@|$COMMENT|g" -e "s|@CATS@|$CATS|g" -e "s|@MIME@|$MIME|g" -e "s|@DATA@|$DATA|g" -e "s|@TOOLS@|$TOOLS|g" linux/install.sh.in > "$out/install.sh"
  chmod +x "$out/install.sh"
  links=""; case "$MIME" in *x-scheme-handler/*) links="Links:         once installed, an \"Open in $TITLE\" link on a web page starts it: $EX://open?hf=owner/name (only that form)"$'\n' ;; esac
  cat > "$out/README.txt" <<EOF
$TITLE for Linux (x86_64)
Run it here:   $RUN
               (from any folder but ~/.local/share/$EX and ~/.config/$EX: those are for what you make with it)
${NOTE:+$NOTE
}${USES:+From your system, not in this package: $USES.
}Install it:    ./install.sh     (the program in ~/.local/lib/$EX, a launcher entry, ~/.local/bin/$EX)
${links}Update it:     the newer package's ./install.sh
Remove it:     $EX-uninstall    (the program only: what you made with it stays where it is)
Processor:     any x86-64 one with AVX2 (Intel's since about 2013, AMD's since about 2015); it does not run on an older one.
Built for a recent Linux with GTK 4 and libadwaita$(readelf -d "$bin" 2>/dev/null | grep -q webkit || [[ "$EX" == widgets ]] && echo ", plus WebKitGTK 6.0") ($TRIED).
Licences: LICENSE.txt (MIT, $EX's own code); NOTICE.txt (what others made: libraries, icons, code) with its texts in licenses/.
EOF
  work_list="$(mktemp)"
  # what is in it, its sha256 and its mode: what install.sh installs, and nothing else (review 8). No name a person's things are kept under
  if (cd "$out" && find . \( -name '*.db' -o -name '*.db-*' -o -name '*-wal' -o -name '*-shm' -o -name '*.sqlite*' -o -name unsaved -o -name snaps -o -type l \)) | grep .; then echo "not to be packaged"; exit 1; fi
  (cd "$out" && find . -type f ! -path ./install.sh ! -path ./files.sha256 | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do m=644; [[ ! -x "$f" ]] || m=755; echo "$(sha256sum < "$f" | cut -d' ' -f1)  $m $f"; done) > "$work_list"; mv "$work_list" "$out/files.sha256"; chmod 644 "$out/files.sha256"
  # once as an Intel processor runs it; a package that wasn't run so isn't made, unless INTEL_RUN=skip says it's no release
  tar="$out.tar.gz"
  if [[ "${INTEL_RUN:-}" == skip ]]; then
    tar="$out-NOT-FOR-RELEASE.tar.gz"
    printf '\n!!! NOT FOR RELEASE: %s was never run as on an Intel processor (INTEL_RUN=skip) !!!\n\n' "$out" >&2
  else
    CUDA_VISIBLE_DEVICES="" pixi run python -B scripts/intel_run.py "$out" "$EX"
  fi
  tar --owner=0 --group=0 --numeric-owner -C dist -czf "$tar" "$(basename "$out")"
  echo "$tar ($(du -h "$tar" | cut -f1))"
elif [[ "$WHAT" == "mac" ]]; then
  zip_out="dist/$EX-mac-arm64.zip"; rm -f "$zip_out"  # (the old zip first, as above)
  app="build/$APP/mac/$NAME.app"; [[ -d "$app" ]] || { echo "build it first: scripts/build.sh $APP mac"; exit 1; }
  if [[ -f "examples/$APP/companions" ]]; then while read -r c _; do  # (a Mac app cross-built on Linux has none of them: it opens and nothing answers)
    [[ -z "$c" || -x "$app/Contents/MacOS/$c" ]] || { echo "$app has no $c: build it on a Mac (scripts/mac-package $EX)"; exit 1; }; done < <(grep -v '^#' "examples/$APP/companions"); fi
  stage="dist/mac-$EX"; rm -rf "$stage"; mkdir -p "$stage"
  cp -R "$app" "$stage/$EX.app"
  res="$stage/$EX.app/Contents/Resources"; mkdir -p "$res"
  if command -v rsvg-convert >/dev/null; then
    icon_png 1024 "$stage/icon.png"
    pixi run python -c "from PIL import Image; Image.open('$stage/icon.png').save('$res/$EX.icns', sizes=[(16,16),(32,32),(64,64),(128,128),(256,256),(512,512),(1024,1024)])"
  else
    cp apple/mac/app.icns "$res/$EX.icns"  # (a Mac runner has no SVG renderer: the same icon, rendered on Linux)
  fi
  plist="$stage/$EX.app/Contents/Info.plist"
  sed -i.orig -e "s#<key>CFBundleName</key><string>[^<]*</string>#<key>CFBundleName</key><string>$TITLE</string>#" \
         -e "s#<key>CFBundleDisplayName</key><string>[^<]*</string>#<key>CFBundleDisplayName</key><string>$TITLE</string>#" \
         -e "s#<key>CFBundlePackageType</key>#<key>CFBundleIconFile</key><string>$EX</string><key>CFBundlePackageType</key>#" "$plist" && rm -f "$plist.orig"  # (-i.orig: BSD sed on a Mac too)
  [[ -z "$MAC_ID" ]] || { sed -i.orig -e "s#<key>CFBundleIdentifier</key><string>[^<]*</string>#<key>CFBundleIdentifier</key><string>$MAC_ID</string>#" "$plist" && rm -f "$plist.orig"; }
  for f in "$stage/$EX.app/Contents/Resources/Licenses/NOTICE.txt" "$stage/$EX.app/Contents/Resources/NOTICE.txt"; do [[ ! -f "$f" ]] || { notice apple/licenses/NOTICE.txt "$EX.app"; printf '\nThe fonts in %s.app/Contents/Resources/fonts are under the SIL Open Font License 1.1: LICENSE-*.txt and */OFL.txt beside them.\n' "$EX"; } > "$f"; done
  for f in "$stage/$EX.app/Contents/Resources/Licenses/NOTICE.txt" "$stage/$EX.app/Contents/Resources/NOTICE.txt"; do [[ ! -f "$f" ]] || beside "$stage/$EX.app/Contents/Frameworks" "$f" "$(dirname "$f")" ""; done
  for f in "$stage/$EX.app/Contents/Resources/Licenses/NOTICE.txt" "$stage/$EX.app/Contents/Resources/NOTICE.txt"; do [[ ! -f "$f" ]] || credits "$(dirname "$f")" "$f" "this folder" "$stage/$EX.app/Contents/MacOS"/*; done
  cp mojoui/hosts/static/fonts/LICENSE-*.txt "$stage/$EX.app/Contents/Resources/fonts/" 2>/dev/null || true
  rm -rf "$stage/$EX.app/Contents/_CodeSignature"
  if command -v codesign >/dev/null; then codesign --force --sign - "$stage/$EX.app"; else rcodesign sign "$stage/$EX.app" >/dev/null; fi
  cat > "$stage/README.txt" <<EOF
$TITLE for Mac (Apple silicon, macOS $(sed -n 's#.*<key>LSMinimumSystemVersion</key><string>\([0-9]*\).*#\1#p' "$plist") or newer)
Unzip it, drag $EX.app into Applications, open it.
The first start: this app is signed for this Mac only (ad-hoc), not notarized by Apple, so macOS refuses a double click on a
downloaded copy ("Apple could not verify…"). Open System Settings > Privacy & Security, scroll down to "$EX was blocked" and
press Open Anyway; it asks once. (Or, in Terminal: xattr -d com.apple.quarantine /Applications/$EX.app)
${NOTE:+$NOTE
}Licences: LICENSE.txt (MIT, $EX's own code); NOTICE.txt (the bundled libraries); licenses/ (Modular's, and the fonts' SIL OFL 1.1).
EOF
  cp LICENSE "$stage/LICENSE.txt"
  notice apple/licenses/NOTICE.txt "$EX.app" > "$stage/NOTICE.txt"
  printf '\nThe fonts in %s.app/Contents/Resources/fonts are under the SIL Open Font License 1.1: licenses/LICENSE-*.txt and OFL-*.txt.\n' "$EX" >> "$stage/NOTICE.txt"
  progs=("$stage/$EX.app/Contents/MacOS"/*)
  beside "$stage/$EX.app/Contents/Frameworks" "$stage/NOTICE.txt" "$stage/licenses" ""
  credits "$stage/licenses" "$stage/NOTICE.txt" "licenses/" "${progs[@]}"
  mkdir -p "$stage/licenses"; cp apple/licenses/MODULAR-*.txt mojoui/hosts/static/fonts/LICENSE-*.txt "$stage/licenses/"
  modular_licence "$stage/licenses"
  if [[ -d "$stage/$EX.app/Contents/Resources/Licenses" ]]; then modular_licence "$stage/$EX.app/Contents/Resources/Licenses"; fi  # (scripts/build.sh put them there; an older build has older terms)
  for d in "$stage/$EX.app/Contents/Resources/fonts"/*/; do [[ -f "$d/OFL.txt" ]] && cp "$d/OFL.txt" "$stage/licenses/OFL-$(basename "$d").txt"; done
  (cd "$stage" && zip -qry "../$(basename "$zip_out")" "$EX.app" README.txt LICENSE.txt NOTICE.txt licenses)
  echo "$zip_out ($(du -h "$zip_out" | cut -f1))"
  echo "for other people's Macs: scripts/mac-sign $stage/$EX.app, on the Mac"
else
  echo "linux or mac"; exit 1
fi
