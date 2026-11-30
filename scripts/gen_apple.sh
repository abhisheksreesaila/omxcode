#!/usr/bin/env bash
# An app's Apple files written from its action registry (goal 101, mojoui.actions → mojoui.appleintents): its App Intents
# (examples/<app>/Intents.swift) and Info.plist lines (examples/<app>/Info.extra.plist: the Services menu, Siri's name).
#   scripts/gen_apple.sh <app>            writes them (examples/<app>/gen_apple.mojo is the app's generator)
#   scripts/gen_apple.sh <app> --check    exit 1 when the committed files differ from what the registry says
# A Mojo build: under the build lock on cores 0-5, as every build on this machine.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?usage: scripts/gen_apple.sh <app> [--check]}
out=build/gen-apple/$app
mkdir -p "$out"
flock "$HOME/.cache/omx-build.lock" taskset -c 0-5 pixi run mojo build -j 6 -I . -I vendor -I "examples/$app" "examples/$app/gen_apple.mojo" -o "$out/gen" 2>&1 | grep -E "error|note:" | grep -v telemetry || true
[ -x "$out/gen" ] || { echo "gen_apple: examples/$app/gen_apple.mojo didn't build"; exit 2; }
"$out/gen" "$out" > /dev/null
rc=0
for f in Intents.swift Info.extra.plist; do
  if [ "${2:-}" = --check ]; then
    cmp -s "$out/$f" "examples/$app/$f" || { echo "gen_apple: examples/$app/$f is stale (run scripts/gen_apple.sh $app)"; rc=1; }
  else
    cp "$out/$f" "examples/$app/$f"
  fi
done
[ $rc = 0 ] && echo "gen_apple: examples/$app/Intents.swift and Info.extra.plist ${2:+match the registry}${2:-written}"
exit $rc
