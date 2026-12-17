#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
case "$(uname -m)" in arm64) ARCH=arm64 ;; x86_64) ARCH=x64 ;; *) exit 2 ;; esac
ARCHIVE=${1:-${OPENHOOT_PACKAGE_ARCHIVE:-$ROOT/output/openhoot-macos-$ARCH.zip}}
# Resolve before the harness switches to its isolated user environment.
ARCHIVE=$(cd "$(dirname "$ARCHIVE")" && pwd)/$(basename "$ARCHIVE")
cd "$ROOT"
unzip -p "$ARCHIVE" OpenHoot.app/Contents/Resources/licenses/OpenHoot-LICENSE.txt | cmp - LICENSE
unzip -p "$ARCHIVE" OpenHoot.app/Contents/Resources/licenses/agent-desktop-LICENSE.txt | cmp - packages/desktop/app/Resources/agent-desktop-LICENSE.txt
# Build first: on the CI macOS 15 image a `swift run` that also builds is SIGKILLed on its first launch
# (exit 137), while the same freshly built product starts normally with --skip-build.
bash scripts/lib/swift.sh build --product OpenHootPackageSmoke
bash scripts/lib/swift.sh run --skip-build OpenHootPackageSmoke "$ROOT" "$ARCHIVE"
