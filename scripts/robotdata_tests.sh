#!/usr/bin/env bash
# The checks of robot datasets (mojoui.lerobotfleet, clipcut, episodelist, rangefetch, hfdataset, lerobothub, applink) that need neither the
# network nor a built app: hostile datasets, LeRobot v2.1, and a link opened from a Hub on this machine (tests/fake_hub.py).
#   scripts/robotdata_tests.sh [hostile] [hub]      (both; ffmpeg, openssl and curl from the system)
# Their programs are built when a source is newer: one at a time, under the machine's build lock.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/robotdata
mkdir -p "$out"
droid="${DROID_TABLES:-/mnt/data/datasets/droid_1.0.1}"  # the real tables `hub` compares with

built() {
  if [[ -x "$out/$1" && -z "$(find mojoui vendor "tests/$1.mojo" \( -name '*.mojo' -o -name '*.mojoc' \) -newer "$out/$1" -print -quit)" ]]; then return; fi
  flock "$HOME/.cache/omx-build.lock" taskset -c 0-3 nice -n 10 bash scripts/mxbuild.sh "tests/$1.mojo" -o "$out/$1"
}

for what in "${@:-hostile hub}"; do
  for name in $what; do
    case "$name" in
      hostile)
        built test_applink  # (a link a web page wrote)
        "$out/test_applink"
        built test_lerobotfleet
        built test_episodewatch
        pixi run python -I tests/test_lerobot_hostile.py "$out/test_lerobotfleet" "$out/test_episodewatch"
        pixi run python -I tests/test_lerobot_v2.py --binary "$out/test_lerobotfleet" ;;
      hub)
        if [[ ! -f "$droid/meta/info.json" ]]; then echo "hfdataset: NOT RUN: needs DROID 1.0.1's tables in $droid (DROID_TABLES)"; continue; fi
        built test_hfdataset
        built test_lerobotfleet
        pixi run python tests/test_hfdataset.py "$droid" "$out/test_hfdataset" "$out/test_lerobotfleet" ;;
      *) echo "hostile or hub, not $name"; exit 2 ;;
    esac
  done
done
