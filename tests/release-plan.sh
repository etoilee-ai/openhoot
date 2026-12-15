#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export GITHUB_SHA=0494623756ecff3f218298bab4918a96093a2371 GITHUB_RUN_NUMBER=12
export OPENHOOT_RELEASE_CHANNEL='' OPENHOOT_RELEASE_VERSION='' OPENHOOT_RELEASE_BUILD=''
plan() { bash scripts/release.sh plan; }
field() { sed -n "s/^$1=//p"; }
ARM='{"include":[{"arch":"arm64","runner":"macos-15","full_tests":true}]}'
BOTH='{"include":[{"arch":"arm64","runner":"macos-15","full_tests":true},{"arch":"x64","runner":"macos-15-intel","full_tests":false}]}'
for EVENT in push pull_request workflow_dispatch; do
  for REF in refs/heads/main refs/pull/4/merge refs/tags/v1.2.3 refs/heads/feature; do
    RESULT=$(GITHUB_EVENT_NAME=$EVENT GITHUB_REF=$REF plan)
    [ "$(printf '%s\n' "$RESULT" | field tag)" = '' ]
    [ "$(printf '%s\n' "$RESULT" | field architectures)" = arm64 ]
    [ "$(printf '%s\n' "$RESULT" | field matrix)" = "$ARM" ]
    [ "$(printf '%s\n' "$RESULT" | field test_runner)" = macos-15 ]
  done
done
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main
export OPENHOOT_RELEASE_VERSION=2026.11.3 OPENHOOT_RELEASE_BUILD=218
for CHANNEL in preview stable; do
  RESULT=$(OPENHOOT_RELEASE_CHANNEL=$CHANNEL plan)
  [ "$(printf '%s\n' "$RESULT" | field version)" = 2026.11.3 ]
  [ "$(printf '%s\n' "$RESULT" | field build_number)" = 218 ]
  if [ "$CHANNEL" = preview ]; then
    EXPECTED=$ARM; ARCHITECTURES=arm64; TAG=preview-2026.11.3
  else
    EXPECTED=$BOTH; ARCHITECTURES='arm64 x64'; TAG=v2026.11.3
  fi
  [ "$(printf '%s\n' "$RESULT" | field architectures)" = "$ARCHITECTURES" ]
  [ "$(printf '%s\n' "$RESULT" | field matrix)" = "$EXPECTED" ]
  [ "$(printf '%s\n' "$RESULT" | field tag)" = "$TAG" ]
done
# A merge to main releases preview; a preview reservation tag promotes to stable only.
[ "$(GITHUB_EVENT_NAME=push OPENHOOT_RELEASE_CHANNEL=preview plan | field matrix)" = "$ARM" ]
[ "$(GITHUB_REF=refs/tags/openhoot-build-218 OPENHOOT_RELEASE_CHANNEL=stable plan | field matrix)" = "$BOTH" ]
for CASE in push:refs/heads/main:stable workflow_dispatch:refs/tags/openhoot-build-218:preview \
  workflow_dispatch:refs/tags/openhoot-build-0:stable workflow_dispatch:refs/tags/openhoot-build-218x:stable \
  workflow_dispatch:refs/tags/v2026.11.3:stable push:refs/tags/openhoot-build-218:stable \
  workflow_dispatch:refs/heads/feature:preview push:refs/heads/feature:preview \
  pull_request:refs/heads/main:preview pull_request_target:refs/heads/main:preview; do
  EVENT=${CASE%%:*}; REST=${CASE#*:}; CHANNEL=${REST##*:}; REF=${REST%:*}
  if GITHUB_EVENT_NAME=$EVENT GITHUB_REF=$REF OPENHOOT_RELEASE_CHANNEL=$CHANNEL plan >/dev/null 2>&1; then
    echo "Unexpected release trigger: $CASE" >&2; exit 1
  fi
done
export OPENHOOT_RELEASE_CHANNEL=preview
for VERSION in 2026.13.1 2026.0.1 2026.01.1 2026.11.0 1.2.3 2026.11.3-preview; do
  if OPENHOOT_RELEASE_VERSION=$VERSION plan >/dev/null 2>&1; then exit 1; fi
done
if OPENHOOT_RELEASE_BUILD=0 plan >/dev/null 2>&1; then exit 1; fi
if OPENHOOT_RELEASE_CHANNEL=unknown plan >/dev/null 2>&1; then exit 1; fi
if GITHUB_SHA=short plan >/dev/null 2>&1; then exit 1; fi
if GITHUB_RUN_NUMBER=0 plan >/dev/null 2>&1; then exit 1; fi
# The merge trigger's path filter and the promotion's App diff name the same paths.
source scripts/release/metadata.sh
WORKFLOW_PATHS=$(sed -n '/^    paths:$/,/^[^ ]/{s/^      - '"'"'\(.*\)'"'"'$/\1/p;}' .github/workflows/release.yml)
[ -n "$WORKFLOW_PATHS" ] && [ "$WORKFLOW_PATHS" = "$(printf '%s\n' "${RELEASE_APP_PATHS[@]}")" ] ||
  { echo 'release.yml push paths differ from RELEASE_APP_PATHS' >&2; exit 1; }
grep -Fxq 'LICENSE' <<< "$WORKFLOW_PATHS" || { echo 'Bundled LICENSE missing from release paths' >&2; exit 1; }
for package in core connectors desktop; do
  grep -Fxq "packages/$package/**" <<< "$WORKFLOW_PATHS"
  grep -Fxq "!packages/$package/README.md" <<< "$WORKFLOW_PATHS"
done
# Each release credential must use the same name in the protected environment and the script.
for key in APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER \
  SPARKLE_PRIVATE_KEY R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY LARK_WEBHOOK_URL LARK_WEBHOOK_SECRET; do
  grep -Fq "OPENHOOT_$key: \${{ secrets.OPENHOOT_$key }}" .github/workflows/release.yml ||
    { echo "Missing release secret mapping for OPENHOOT_$key" >&2; exit 1; }
done
# A signing check must leave version allocation, signed artifacts and publication alone.
workflow=.github/workflows/release.yml
grep -Fq 'if [ "$VERIFY_ONLY" = true ]; then' "$workflow"
grep -Fq "if: github.event_name != 'push' && !inputs.verify_only" "$workflow"
grep -Fq '!cancelled() && !inputs.verify_only && needs.sign.result' "$workflow"
grep -Fq 'if: ${{ !inputs.verify_only }}' "$workflow"
grep -Fq 'if: ${{ !inputs.verify_only && steps.appcast.outputs.update_feed' "$workflow"
# Without the leading equals sign, codesign reads the requirement as a file path.
grep -Fq 'codesign --verify --strict -R "=anchor apple generic and certificate leaf[subject.OU]' "$workflow"
# Retries use the workflow at the original commit, including the lock for GitHub publication.
RELEASE_LOCK=$(sed -n '/^concurrency:$/,/^jobs:$/s/^  group: //p' .github/workflows/release.yml)
[ "$RELEASE_LOCK" = "voice-release-\${{ inputs.channel || 'preview' }}" ] ||
  { echo 'Release lock differs from earlier publishers' >&2; exit 1; }
FEED_LOCK=$(sed -n '/^  update-feed:$/,/^  [^ ]/s/^      group: //p' .github/workflows/release.yml)
[ "$FEED_LOCK" = 'voice-update-feed-${{ needs.metadata.outputs.channel }}-${{ matrix.arch }}' ] ||
  { echo 'Update feed lock differs from earlier publishers' >&2; exit 1; }
echo 'Release plan: validation-only triggers, merge/manual/promotion boundaries, App paths and channel matrices passed'
