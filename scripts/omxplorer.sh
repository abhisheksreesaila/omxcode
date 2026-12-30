#!/usr/bin/env bash
# omxplorer: build it (only what changed), then open it.
#   scripts/omxplorer.sh                 the native Linux window (Start screen)
#   scripts/omxplorer.sh path/to/file    open a .csv or .omx straight away; a folder of ROS 2 bags, an .mcap or a .db3 as a fleet
#   scripts/omxplorer.sh hf://lerobot/droid_1.0.1    a LeRobot dataset on the Hugging Face Hub (or its https:// address): only what its table needs is fetched
#   scripts/omxplorer.sh web             serve it at http://127.0.0.1:5001
set -euo pipefail
cd "$(dirname "$0")/.."
what="${1:-linux}"
if [[ "$what" == "web" ]]; then
  scripts/build.sh omxplorer web
  echo "→ http://127.0.0.1:5001"
  exec pixi run python mojoui/hosts/web.py build/omxplorer/web
fi
scripts/build.sh omxplorer linux
if [[ "$what" != "linux" ]]; then
  case "$what" in
    hf://*|https://*) export OMX_OPEN="$what" ;;
    *) export OMX_OPEN="$(realpath "$what")" ;;
  esac
fi
exec pixi run build/omxplorer/linux/omxplorer
