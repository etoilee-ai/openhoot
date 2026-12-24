#!/bin/bash
# Local Apple silicon regression checks. Only synthetic rows are processed.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "$(uname -m)" != arm64 ]; then
  echo "The Metal review check requires an Apple silicon Mac." >&2
  exit 1
fi

cmake -Darch=arm64 -P scripts/lib/prepare-transcribe.cmake
lib=output/swift/transcribe/arm64
source_dir=output/transcribe-build/qwen-metal/transcribe.cpp-0.6.0/src
out=output/native-tests
mkdir -p "$out"
flags=(-std=c++17 -O2 -mmacosx-version-min=15.0 -I"$lib/include-0.6.0" -Ipackages/core/native/QwenASR)
clang++ "${flags[@]}" tests/native/qwen-review.cpp -framework CoreFoundation -o "$out/qwen-review"
"$out/qwen-review"
clang++ "${flags[@]}" -I"$source_dir" tests/native/qwen-review-metal.cpp \
  -L"$lib/lib" -ltranscribe -lggml -lggml-metal -lggml-cpu -lggml-base \
  -framework Accelerate -framework Foundation -framework Metal -framework MetalKit -o "$out/qwen-review-metal"
"$out/qwen-review-metal"
