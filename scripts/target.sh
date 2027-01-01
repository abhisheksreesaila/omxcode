# Sourced by what builds a program for this machine (build.sh's linux and web, mxbuild.sh, mojo_flare.sh, build-all): TARGET =
# which processor and graphics card the code is for. Left alone, Mojo builds for the machine it runs on: an AMD Ryzen's program
# held an instruction no Intel processor has and died there on the first date in a CSV, and its GPU code ran on RTX 30 cards
# only (D-12616). So on x86-64 Linux every program is built for
#   x86-64-v3  any processor with AVX2 (Intel since 2013, AMD since 2015);
#   sm_75      NVIDIA's T4 and RTX 20 and everything after, as text the driver compiles for the card it finds (what the engine
#              does: older cards are turned away by name and the CPU answers).
# MOJO_TARGET_CPU and MOJO_TARGET_ACCELERATOR override them (a program for one machine only: scripts/package.sh refuses it).
# Not for a cross build (--target-triple names its own). A Mac's own builds take only what is set.
TARGET=()
if [ "$(uname)" = Linux ] && [ "$(uname -m)" = x86_64 ]; then
  TARGET=(--target-cpu "${MOJO_TARGET_CPU:-x86-64-v3}" --target-accelerator "${MOJO_TARGET_ACCELERATOR:-sm_75}")
else
  [ -n "${MOJO_TARGET_CPU:-}" ] && TARGET+=(--target-cpu "$MOJO_TARGET_CPU")
  [ -n "${MOJO_TARGET_ACCELERATOR:-}" ] && TARGET+=(--target-accelerator "$MOJO_TARGET_ACCELERATOR")
fi
true  # (set -e: the last test above may be false)
