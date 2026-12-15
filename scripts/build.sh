#!/bin/bash
# Compatibility entry point; desktop owns native App packaging.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
exec bash "$ROOT/packages/desktop/scripts/build.sh" "$@"
