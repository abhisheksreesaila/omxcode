#!/usr/bin/env bash
# Build bridge/llm_http_shim.cpp into build/llm/libmojoui_llm_http.so (goal 106 C4): mojoui.llm's engine ABI served by an
# OpenAI-compatible chat API (llama-server, vLLM, MAX serve) instead of libllama in the process. Use it with
#   MOJOUI_LLM_LIB=build/llm/libmojoui_llm_http.so   and   Llm("http://127.0.0.1:8181", n_ctx=16384)
# Needs libcurl and nlohmann/json (llama.cpp's vendored copy: $MOJOUI_LLAMA_SRC, default ~/Projects/omx-local/third_party/llama.cpp).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${MOJOUI_LLAMA_SRC:-$HOME/Projects/omx-local/third_party/llama.cpp}"
test -f "$SRC/vendor/nlohmann/json.hpp" || { echo "no nlohmann/json.hpp under $SRC/vendor (set MOJOUI_LLAMA_SRC)" >&2; exit 2; }
mkdir -p build/llm
g++ -std=c++17 -O2 -fPIC -shared -Wall -I"$SRC/vendor" bridge/llm_http_shim.cpp -o build/llm/libmojoui_llm_http.so -lcurl -lpthread
echo "built build/llm/libmojoui_llm_http.so"
