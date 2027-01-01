#!/usr/bin/env bash
# mojo build for a program using mojoui, Flare and the engine (vendor/): scripts/mxbuild.sh's flags, with Flare's shims
# built first (scripts/flare_ffi.sh).
#   scripts/mojo_flare.sh build tests/test_serve.mojo -o build/test_serve
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/flare_ffi.sh >/dev/null
source scripts/mxlink.sh
source scripts/target.sh
cmd=$1; shift
# Flare dlopens its shims by bare name: the binary's RUNPATH finds them beside it ($ORIGIN, where a shipped app puts them)
# or in build/flare/lib, so it runs outside pixi too.
ORIGIN='$ORIGIN'; [ "$(uname)" = Darwin ] && ORIGIN='@executable_path'  # (the Mac's word for it)
FLARE_RPATH=(-Xlinker -rpath -Xlinker "$ORIGIN" -Xlinker -rpath -Xlinker "$PWD/build/flare/lib")
exec pixi run mojo "$cmd" --disable-warnings ${TARGET[@]+"${TARGET[@]}"} -D MOJOUI_FLARE -I . -I vendor "$@" ${LINK[@]+"${LINK[@]}"} "${FLARE_RPATH[@]}"  # (bash 3.2 on the Mac: an empty array is "unbound" under set -u)
