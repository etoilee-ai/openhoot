#!/bin/bash
# Keep the distribution tools out of the app and its Swift dependency graph.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p output/release-tools
archive=${1:-output/release-tools/Sparkle-2.10.1.zip}
if [ "$#" -eq 0 ]; then
  curl --fail --location --silent --show-error --retry 3 \
    https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip \
    -o "$archive"
fi
expected=4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a
[ "$(shasum -a 256 "$archive" | awk '{print $1}')" = "$expected" ] || { echo 'Release tool checksum mismatch' >&2; exit 1; }
unzip -qo "$archive" bin/sign_update bin/BinaryDelta -d output/release-tools
test -x output/release-tools/bin/sign_update && test -x output/release-tools/bin/BinaryDelta
