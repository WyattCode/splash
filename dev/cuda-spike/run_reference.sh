#!/usr/bin/env bash
# Build the reference tools against a built llama.cpp, export the reference logits, and measure how far
# llama.cpp is from itself on other paths. Everything goes outside the checkout: about 5 GB for the
# reference, and as much for each of three comparison runs, which are removed once graded.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
llama=${LLAMA_DIR:-/root/src/llama.cpp}
model=${MODEL:-/root/models/Qwen3.8-27B-UD-Q4_K_M.gguf}
work=${WORK:-/root/p0-reference}
mkdir -p "$work/bin"

g++ -std=c++20 -O2 -Wall -Wno-deprecated-declarations -I"$llama/include" -I"$llama/ggml/include" \
  "$here/reference_logits.cpp" -L"$llama/build/bin" -lllama -lggml -lggml-base \
  -Wl,-rpath,"$llama/build/bin" -o "$work/bin/reference-logits"
g++ -std=c++20 -O2 -Wall "$here/compare_logits.cpp" -o "$work/bin/compare-logits"

prompts=("$here"/prompts/*.u32)
run() { "$work/bin/reference-logits" "$model" "$@"; }

echo "== reference: greedy, one token a call, f16 KV"
run "$work/reference" "${prompts[@]}"
echo "== the same again"
run "$work/repeat" "${prompts[@]}"
echo "== the same ids, batched"
run "$work/batched" "${prompts[@]}" --forced "$work/reference"
echo "== the same ids, batched, Q8 KV"
run "$work/q8kv" "${prompts[@]}" --forced "$work/reference" --kv q8_0

for other in repeat batched q8kv; do
  echo "== reference against $other"
  # A miss (status 1) is a result to report; anything else stops the script.
  "$work/bin/compare-logits" "$work/reference" "$work/$other" | tee "$work/$other.txt" || [ $? -eq 1 ]
  rm "$work/$other"/*.f32
done
