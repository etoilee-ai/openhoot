#!/bin/bash
# Cache identity includes compiler/SDK/host, checkout path and the root dependency graph.
# The tests and package jobs build different configurations, so each keeps its own build cache.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROLE=${1:-}
case "$ROLE" in tests|package) ;; *) echo 'Usage: cache-key.sh tests|package' >&2; exit 2 ;; esac
SHA=${GITHUB_SHA:-$(git rev-parse HEAD)}
[[ "$SHA" =~ ^[a-f0-9]{40}$ ]] || { echo 'Expected a full source SHA' >&2; exit 1; }
OS=$(uname -s)
ARCH=$(uname -m)
[ "$OS" = Darwin ] || { echo 'Swift build cache is macOS-only' >&2; exit 1; }
TOOLCHAIN=$({ swift --version 2>&1; xcrun --find swift; xcrun --show-sdk-path; xcrun --show-sdk-version; xcrun --show-sdk-build-version; sw_vers -productVersion; pwd -P; } | shasum -a 256 | cut -d ' ' -f 1)
DEPENDENCIES=$({
  shasum -a 256 Package.swift scripts/lib/prepare-{transcribe,polish}.cmake packages/core/native/OpenHootPolish/main.cpp
  shasum -a 256 packages/core/native/QwenASR/{qwen-stream.patch,qwen-review.patch,qwen_stream.h,stream.inc,review.hpp,review_logits.hpp}
  if [ -f Package.resolved ]; then shasum -a 256 Package.resolved; fi
} | shasum -a 256 | cut -d ' ' -f 1)
# runtime_prefix matches every build cache for this toolchain and dependency graph; role_prefix only this job's.
PREFIX="swift-build-v3-$OS-$ARCH-$TOOLCHAIN-runtime-$DEPENDENCIES-"
printf 'runtime_prefix=%s\nrole_prefix=%s%s-\nruntime_key=%s%s-%s\n' "$PREFIX" "$PREFIX" "$ROLE" "$PREFIX" "$ROLE" "$SHA"
DOWNLOADS=$(printf '%s' "$DEPENDENCIES" | shasum -a 256 | cut -d ' ' -f 1)
printf 'downloads_key=swift-downloads-v2-%s-%s-%s-%s\n' "$OS" "$ARCH" "$TOOLCHAIN" "$DOWNLOADS"
