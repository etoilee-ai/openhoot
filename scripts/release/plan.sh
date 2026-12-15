#!/bin/bash
# Plan validation only; publishing is owned by the Release workflow.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
source "$ROOT/scripts/release/metadata.sh"
SHA=${GITHUB_SHA:-}
NUMBER=${GITHUB_RUN_NUMBER:-}
EVENT=${GITHUB_EVENT_NAME:-}
CHANNEL=${OPENHOOT_RELEASE_CHANNEL:-}
VERSION=$(sed -n '/<key>CFBundleShortVersionString<\/key>/{n;s/.*<string>\([^<]*\)<\/string>.*/\1/p;}' "$ROOT/packages/desktop/app/Resources/Info.plist")
[[ "$SHA" =~ ^[a-f0-9]{40}$ ]] || { echo 'Expected a full commit SHA' >&2; exit 1; }
[[ "$NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo 'Expected a positive build number' >&2; exit 1; }
case "$EVENT" in push|pull_request|workflow_dispatch) ;; *) echo 'Unsupported workflow event' >&2; exit 1 ;; esac
TAG=
PRERELEASE=true
if [ -n "$CHANNEL" ]; then
  release_trigger "$EVENT" "${GITHUB_REF:-}" "$CHANNEL" >/dev/null
  VERSION=${OPENHOOT_RELEASE_VERSION:-}
  NUMBER=${OPENHOOT_RELEASE_BUILD:-}
  [[ "$VERSION" =~ ^[0-9]{4}\.([1-9]|1[0-2])\.[1-9][0-9]*$ ]] &&
    [[ "$NUMBER" =~ ^[1-9][0-9]*$ ]] ||
    { echo 'Invalid reserved release version/build' >&2; exit 1; }
  case "$CHANNEL" in
    preview) TAG=preview-$VERSION ;;
    stable) TAG=v$VERSION; PRERELEASE=false ;;
    *) echo 'Unknown release channel' >&2; exit 1 ;;
  esac
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid app version' >&2; exit 1; }
# Full suites run once, on the arm64 package runner, so tests and packaging share one toolchain.
TEST_RUNNER=macos-15
ARCHITECTURES=arm64
INCLUDE='{"arch":"arm64","runner":"'"$TEST_RUNNER"'","full_tests":true}'
# Only stable Release needs an Intel package. Manual Checks and previews stay on arm64.
if [ "$CHANNEL" = stable ]; then
  ARCHITECTURES='arm64 x64'
  INCLUDE="$INCLUDE,"'{"arch":"x64","runner":"macos-15-intel","full_tests":false}'
fi
printf 'tag=%s\nversion=%s\nprerelease=%s\nbuild_number=%s\narchitectures=%s\nmatrix={"include":[%s]}\ntest_runner=%s\n' \
  "$TAG" "$VERSION" "$PRERELEASE" "$NUMBER" "$ARCHITECTURES" "$INCLUDE" "$TEST_RUNNER"
