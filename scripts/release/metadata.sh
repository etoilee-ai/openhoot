#!/bin/bash
# Shared validation for durable release reservations. Requires Git and jq.
release_fail() { echo "$*" >&2; exit 1; }

# Leave the original preview appcast untouched for builds that shared the stable bundle ID.
release_feed_name() {
  case "${1:-}" in
    preview) printf 'appcast-preview.xml' ;;
    stable) printf 'appcast.xml' ;;
    *) release_fail 'Missing release channel for the distribution feed' ;;
  esac
}

# A merge to main that changes these paths ships a different App, so it publishes a preview.
# Keep identical to `on.push.paths` in .github/workflows/release.yml (checked by tests/release-plan.sh).
# shellcheck disable=SC2034 # read by the scripts that source this file
RELEASE_APP_PATHS=(
  'assets/brand/**'
  'packages/core/**' 'packages/connectors/**' 'packages/desktop/**'
  '!packages/core/README.md' '!packages/connectors/README.md' '!packages/desktop/README.md'
  LICENSE Package.swift Package.resolved
  scripts/build.sh scripts/release.sh 'scripts/lib/**' 'scripts/release/**'
  .github/workflows/release.yml
)

# The three ways a release starts on main: a merge publishes a preview, a manual dispatch either
# channel, and a dispatch on a preview's reservation tag promotes that exact source to stable.
# Prints merge, manual or promotion. A channel, when given, must be one that trigger may publish.
release_trigger() {
  local event=$1 ref=$2 channel=${3:-} trigger
  case "$event:$ref" in
    push:refs/heads/main) trigger=merge ;;
    workflow_dispatch:refs/heads/main) trigger=manual ;;
    workflow_dispatch:refs/tags/openhoot-build-*) trigger=promotion ;;
    *) release_fail 'Releases start on main: a merge, a manual dispatch or a promoted preview reservation' ;;
  esac
  [ "$trigger" != promotion ] || [[ "${ref#refs/tags/}" =~ ^openhoot-build-[1-9][0-9]*$ ]] ||
    release_fail 'Invalid reservation ref'
  case "$trigger:$channel" in
    *: | merge:preview | manual:preview | manual:stable | promotion:stable) ;;
    merge:stable) release_fail 'A merge publishes preview only' ;;
    promotion:preview) release_fail 'A preview reservation can only be promoted to stable' ;;
    *) release_fail 'Expected preview or stable' ;;
  esac
  printf '%s\n' "$trigger"
}

require_release_source() {
  local trigger source
  trigger=$(release_trigger "${GITHUB_EVENT_NAME:-}" "${GITHUB_REF:-}") || exit 1
  [[ "${GITHUB_SHA:-}" =~ ^[a-f0-9]{40}$ ]] || release_fail 'Expected a full source SHA'
  [[ "${GITHUB_RUN_ID:-}" =~ ^[1-9][0-9]*$ ]] || release_fail 'Expected a workflow run ID'
  [ "$(git rev-parse HEAD)" = "$GITHUB_SHA" ] || release_fail 'Checkout does not match source SHA'
  git merge-base --is-ancestor "$GITHUB_SHA" origin/main ||
    release_fail 'Release source must belong to main'
  if [ "$trigger" = promotion ]; then
    # actions/checkout on a tag ref compares the tag with its commit, which never match for an annotated
    # tag, then refetches `+<commit>:<ref>` and leaves a lightweight tag that also blocks later unforced
    # reservation fetches. Take the reservation back from origin; it is still checked against this source.
    git fetch --no-tags origin "+$GITHUB_REF:$GITHUB_REF" >&2 ||
      release_fail "Could not fetch reservation ${GITHUB_REF#refs/tags/}"
    source=$(read_reservation "${GITHUB_REF#refs/tags/}") || exit 1
    [ "$(printf '%s\n' "$source" | jq -r .channel)" = preview ] &&
      [ "$(printf '%s\n' "$source" | jq -r .commit)" = "$GITHUB_SHA" ] ||
      release_fail 'Only a preview reservation of this source can be promoted'
  fi
}

# Schema 1 predates automatic releases and has no trigger; schema 2 records how the release started.
read_reservation() {
  local ref=$1 prefix=${2:-openhoot-build-} record
  [[ "$ref" == "$prefix"* && "${ref#"$prefix"}" =~ ^[1-9][0-9]*$ ]] || release_fail 'Invalid reservation ref'
  [ "$(git cat-file -t "$ref")" = tag ] || release_fail 'Reservation must be an annotated tag'
  record=$(git for-each-ref --format='%(contents)' "refs/tags/$ref")
  printf '%s\n' "$record" | jq -e --arg prefix "$prefix" '
    ((.schema == 1 and (has("trigger") | not) and (has("promoted_from") | not)) or
      (.schema == 2 and
        (.trigger == "merge" or .trigger == "manual" or .trigger == "promotion") and
        (.trigger != "merge" or .channel == "preview") and
        (if .trigger == "promotion"
          then .channel == "stable" and (.promoted_from | type == "string" and test("^" + $prefix + "[1-9][0-9]*$"))
          else (has("promoted_from") | not) end))) and
    (.version | type == "string" and test("^[0-9]{4}\\.[1-9][0-9]?\\.[1-9][0-9]*$")) and
    (.version | split(".")[1] | tonumber | . >= 1 and . <= 12) and
    (.build_number | type == "string" and test("^[1-9][0-9]*$")) and
    (.run_id | type == "string" and test("^[1-9][0-9]*$")) and
    (.commit | type == "string" and test("^[a-f0-9]{40}$")) and
    (.created_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
    (.channel == "preview" or .channel == "stable") and
    .tag == ((if .channel == "preview" then "preview-" else "v" end) + .version)
  ' >/dev/null || release_fail "Invalid reservation: $ref"
  [ "$prefix$(printf '%s\n' "$record" | jq -r .build_number)" = "$ref" ] &&
    [ "$(git rev-parse "$ref^{}")" = "$(printf '%s\n' "$record" | jq -r .commit)" ] ||
    release_fail "Reservation source/build mismatch: $ref"
  printf '%s\n' "$record"
}

reservation_outputs() {
  printf '%s\n' "$1" | jq -r '
    "version=\(.version)", "build_number=\(.build_number)", "tag=\(.tag)",
    "channel=\(.channel)", "created_at=\(.created_at)", "trigger=\(.trigger // "manual")"
  '
}
