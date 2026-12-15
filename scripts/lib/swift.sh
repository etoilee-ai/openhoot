#!/bin/bash
# Keep SwiftPM products and intermediates in the repository output directory.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
COMMAND=${1:?Usage: swift.sh build|test|run|package [arguments]}
shift
SCRATCH="$ROOT/output/swift"
paths=(--package-path "$ROOT" --scratch-path "$SCRATCH")

# Run the helper with its matching build metadata and polish sidecar.
if [ "$COMMAND" = run ] && [ "${1:-}" = OpenHootCore ]; then
  shift
  bash "$ROOT/scripts/lib/swift.sh" build --product OpenHootCore
  BIN=$(swift build "${paths[@]}" --show-bin-path)
  exec "$BIN/OpenHootCore" "$@"
fi
case "$COMMAND" in
  build|test|run) ;;
  *) exec swift "$COMMAND" "${paths[@]}" "$@" ;;
esac

ARCH=$(uname -m)
PRODUCT=
TARGET=
PREVIOUS=
for ARG in "$@"; do
  case "$PREVIOUS" in
    --arch) ARCH=$ARG ;;
    --product) PRODUCT=$ARG ;;
    --target) TARGET=$ARG ;;
  esac
  case "$ARG" in
    --show-bin-path) exec swift "$COMMAND" "${paths[@]}" "$@" ;;
    --arch=*) ARCH=${ARG#*=} ;;
    --product=*) PRODUCT=${ARG#*=} ;;
    --target=*) TARGET=${ARG#*=} ;;
  esac
  PREVIOUS=$ARG
done

# SwiftPM caches link commands without tracking the static archives named by pkg-config.
cmake "-Darch=$ARCH" -P "$ROOT/scripts/lib/prepare-transcribe.cmake" >&2
TRANSCRIBE="$SCRATCH/transcribe/$ARCH"
export PKG_CONFIG_PATH="$TRANSCRIBE/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
LINK_DIR="$TRANSCRIBE/lib-$(cat "$TRANSCRIBE/installed")"
set -- "${paths[@]}" -Xlinker "-L$LINK_DIR" "$@"

# Building a test harness or library must not relabel an existing executable.
case "$COMMAND:$TARGET:$PRODUCT" in
  build::|build::OpenHoot|build::OpenHootCore) ;;
  *) exec swift "$COMMAND" "$@" ;;
esac

mkdir -p "$ROOT/output/build-info"
METADATA=$(mktemp "$ROOT/output/build-info/swift.XXXXXX")
trap 'rm -f "$METADATA"' EXIT
node "$ROOT/scripts/lib/build-info.mjs" native "$METADATA"
swift build "$@"
BIN=$(swift build "$@" --show-bin-path)
if [ -z "$PRODUCT" ] || [ "$PRODUCT" = OpenHootCore ]; then
  cmake "-Darch=$ARCH" -P "$ROOT/scripts/lib/prepare-polish.cmake" >&2
  cp "$SCRATCH/polish/$ARCH/OpenHootPolish" "$BIN/OpenHootPolish"
fi
for EXECUTABLE in OpenHoot OpenHootCore; do
  if [ -z "$PRODUCT" ] || [ "$PRODUCT" = "$EXECUTABLE" ]; then
    DESTINATION="$BIN/$EXECUTABLE.build-info.json"
    cp "$METADATA" "$DESTINATION.$$"
    mv -f "$DESTINATION.$$" "$DESTINATION"
  fi
done
