#!/bin/bash
# Exercise an actual built helper, including a packaged release helper on Intel.
set -euo pipefail
cd "$(dirname "$0")/../.."
BINARY=${1:?Usage: bash scripts/check.sh transport path/to/OpenHootCore}
BINARY=$(cd "$(dirname "$BINARY")" && pwd)/$(basename "$BINARY")
[ -x "$BINARY" ] || { echo 'Native helper is not executable' >&2; exit 1; }
# Build first: on the CI macOS 15 image a `swift run` that also builds is SIGKILLed on its first launch
# (exit 137), while the same freshly built product starts normally with --skip-build.
bash scripts/lib/swift.sh build --product OpenHootTransportSmoke
bash scripts/lib/swift.sh run --skip-build OpenHootTransportSmoke "$BINARY"
