#!/usr/bin/env bash
# The Swift bridge's library (goal 83, mojoui.swiftbridge): bridge/swift's core plus the modules an app asks for, compiled
# by Apple's swiftc into one dylib that the app opens at run time. On a Mac only (Xcode's swiftc); elsewhere it says so
# and exits 0 (a Linux build has no Swift: the Mojo modules answer "macOS only").
#   scripts/swift_bridge.sh <out.dylib> [module …]       modules: llm speech intents translate (bridge/swift/<File>.swift)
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
    core|'') ;;
    *) echo "swift bridge: unknown module '$m' (llm speech intents translate)" >&2; exit 2 ;;
  esac
done
mkdir -p "$(dirname "$out")"
# -swift-version 5: the bridge's own locking guards shared state (Swift 6's strict checking would reject the C face's globals)
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library -emit-library -module-name OmxSwift \
  -Xlinker -install_name -Xlinker @rpath/libomxswift.dylib ${weak[@]+"${weak[@]}"} "${srcs[@]}" -o "$out"
codesign --force --sign - "$out" 2> /dev/null
echo "   swift bridge: $(basename "$out") ($(echo core "$@"))"
