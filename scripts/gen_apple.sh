#!/usr/bin/env bash
# An app's Apple files written from its action registry (goal 101, mojoui.actions → mojoui.appleintents): its App Intents
# (examples/<app>/Intents.swift) and Info.plist lines (examples/<app>/Info.extra.plist: the Services menu, Siri's name).
#   scripts/gen_apple.sh <app>            writes them (examples/<app>/gen_apple.mojo is the app's generator)
#   scripts/gen_apple.sh <app> --check    exit 1 when the committed files differ from what the registry says, 2 when the
#                                         generator doesn't build or run (scripts/build.sh mac and scripts/mac-package run this)
# GEN_APPLE_DIR: the app's folder (default examples/<app>; tests point it elsewhere). A Mojo build: under the build lock on
# cores 0-5 where this machine has flock and taskset (a Mac has neither); GEN_APPLE_NOLOCK=1 when the caller holds the lock.
# (D-8958) The generator is built fresh every time (its old binary removed first) and a failed build fails this script:
# a stale binary once made --check pass while the generator didn't compile.
set -uo pipefail
cd "$(dirname "$0")/.."
app=${1:?usage: scripts/gen_apple.sh <app> [--check]}
dir=${GEN_APPLE_DIR:-examples/$app}
out=build/gen-apple/$app
mkdir -p "$out"
rm -f "$out/gen" "$out/Intents.swift" "$out/Info.extra.plist"
pre=()
if [ "${GEN_APPLE_NOLOCK:-0}" != 1 ] && command -v flock > /dev/null; then pre+=(flock "$HOME/.cache/omx-build.lock"); fi
if command -v taskset > /dev/null; then pre+=(taskset -c 0-5); fi
log=$out/build.txt
${pre[@]+"${pre[@]}"} pixi run mojo build -I . -I vendor -I "$dir" "$dir/gen_apple.mojo" -o "$out/gen" > "$log" 2>&1
rc=$?
if [ $rc != 0 ] || [ ! -x "$out/gen" ]; then
  grep -E "error" -A3 "$log" | grep -v telemetry | head -20
  echo "gen_apple: $dir/gen_apple.mojo didn't build (exit $rc; $log)"
  exit 2
fi
if ! "$out/gen" "$out" > /dev/null || [ ! -f "$out/Intents.swift" ] || [ ! -f "$out/Info.extra.plist" ]; then
  echo "gen_apple: $dir/gen_apple.mojo built but didn't write both files"
  exit 2
fi
rc=0
for f in Intents.swift Info.extra.plist; do
  if [ "${2:-}" = --check ]; then
    cmp -s "$out/$f" "$dir/$f" || { echo "gen_apple: $dir/$f is stale or missing (run scripts/gen_apple.sh $app)"; rc=1; }
  else
    cp "$out/$f" "$dir/$f"
  fi
done
if [ $rc = 0 ]; then
  if [ "${2:-}" = --check ]; then echo "gen_apple: $dir/Intents.swift and Info.extra.plist match the registry"; else echo "gen_apple: $dir/Intents.swift and Info.extra.plist written"; fi
fi
exit $rc
