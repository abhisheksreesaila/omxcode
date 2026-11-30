#!/usr/bin/env bash
# The Swift bridge's library (goal 83, mojoui.swiftbridge): bridge/swift's core plus the modules an app asks for, compiled
# by Apple's swiftc into one dylib that the app opens at run time. On a Mac only (Xcode's swiftc); elsewhere it says so
# and exits 0 (a Linux build has no Swift: the Mojo modules answer "macOS only").
#   scripts/swift_bridge.sh <out.dylib> [module …]       modules: llm speech intents translate spotlight vision (bridge/swift/<File>.swift),
#                                                        or an app's own Swift file (a path ending in .swift, e.g. its intents)
#   scripts/swift_bridge.sh --modules-of <example>       prints the modules examples/<example>/swift lists
# Frameworks newer than the app's macOS 14 floor are weak-linked: the library loads on an older Mac and each module
# reports "needs macOS 26" at run time instead of the app failing to start.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" = "--modules-of" ]; then
  f="examples/${2:?example}/swift"
  [ -f "$f" ] && grep -v '^#' "$f" | tr -s ' \n' ' ' | sed 's/^ //; s/ $//'
  exit 0
fi
out=${1:?usage: scripts/swift_bridge.sh <out.dylib> [module …]}
shift
if [ "$(uname)" != Darwin ] || ! xcrun --find swiftc > /dev/null 2>&1; then
  echo "   swift bridge: built on a Mac only (Xcode's swiftc): skipped"
  exit 0
fi
srcs=(bridge/swift/Bridge.swift)
weak=()
for m in "$@"; do
  case "$m" in
    llm) srcs+=(bridge/swift/AppleLLM.swift); weak+=(-Xlinker -weak_framework -Xlinker FoundationModels) ;;
    speech) srcs+=(bridge/swift/AppleSpeech2.swift); weak+=(-Xlinker -weak_framework -Xlinker Speech -Xlinker -weak_framework -Xlinker AVFAudio) ;;
    intents) srcs+=(bridge/swift/AppleIntents.swift); weak+=(-Xlinker -weak_framework -Xlinker AppIntents) ;;
    translate) srcs+=(bridge/swift/AppleTranslate.swift); weak+=(-Xlinker -weak_framework -Xlinker Translation) ;;
    spotlight) srcs+=(bridge/swift/AppleSpotlight.swift) ;;  # (goal 101: Core Spotlight and NSUserActivity, macOS 10.13+)
    vision) srcs+=(bridge/swift/AppleVision.swift) ;;  # (goal 101: text in pictures, macOS 10.15+)
    *.swift) [ -f "$m" ] || { echo "swift bridge: no file $m" >&2; exit 2; }; srcs+=("$m") ;;
    core|'') ;;
    *) echo "swift bridge: unknown module '$m' (llm speech intents translate spotlight vision)" >&2; exit 2 ;;
  esac
done
mkdir -p "$(dirname "$out")"
intents=0 appswift=0
for m in "$@"; do [ "$m" = intents ] && intents=1; case "$m" in *.swift) appswift=1 ;; esac; done
if [ $intents = 1 ] && [ $appswift = 0 ]; then
  echo "swift bridge: 'intents' needs the app's own intents file after it (e.g. examples/<app>/Intents.swift, defining omxIntentsRegister; copy examples/swiftdemo/Intents.swift)" >&2
  exit 2
fi
tmp=$(mktemp -d)
consts=()
if [ $intents = 1 ]; then  # (App Intents' metadata: the compiler's constant values, as Xcode gathers them)
  echo '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]' > "$tmp/protocols.json"
  consts=(-emit-const-values-path "$tmp/OmxSwift.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$tmp/protocols.json")
fi
# -swift-version 5: the bridge's own locking guards shared state (Swift 6's strict checking would reject the C face's globals)
xcrun swiftc -O -wmo -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library -emit-library -module-name OmxSwift \
  -Xlinker -install_name -Xlinker @rpath/libomxswift.dylib ${weak[@]+"${weak[@]}"} ${consts[@]+"${consts[@]}"} "${srcs[@]}" -o "$out"
codesign --force --sign - "$out" 2> /dev/null
if [ $intents = 1 ]; then
  # Metadata.appintents beside the app's other resources (an app's Contents/Resources; next to the library otherwise):
  # Shortcuts, Spotlight and Siri read the intents from it
  case "$out" in */Contents/Frameworks/*) res="${out%/Contents/Frameworks/*}/Contents/Resources" ;; *) res=$(dirname "$out") ;; esac
  mkdir -p "$res"
  for f in "${srcs[@]}"; do echo "$PWD/$f"; done > "$tmp/sources.txt"
  echo "$tmp/OmxSwift.swiftconstvalues" > "$tmp/consts.txt"
  xcrun appintentsmetadataprocessor --output "$res" --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swiftc)")")")" \
    --module-name OmxSwift --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
    --platform-family macOS --deployment-target 14.0 --target-triple arm64-apple-macos14.0 \
    --source-file-list "$tmp/sources.txt" --swift-const-vals-list "$tmp/consts.txt" --force --quiet-warnings
  echo "   swift bridge: App Intents metadata in $res/Metadata.appintents"
fi
rm -rf "$tmp"
echo "   swift bridge: $(basename "$out") ($(echo core "$@"))"
