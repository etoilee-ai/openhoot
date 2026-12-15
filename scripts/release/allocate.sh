#!/bin/bash
# Reserve once per workflow run. Immutable tags survive preview cleanup.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source scripts/release/metadata.sh
CHANNEL=${1:?Usage: allocate.sh preview|stable}
case "$CHANNEL" in preview|stable) ;; *) release_fail 'Expected preview or stable' ;; esac
require_release_source
TRIGGER=$(release_trigger "$GITHUB_EVENT_NAME" "$GITHUB_REF" "$CHANNEL") || exit 1
TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)
YEAR=${TIMESTAMP:0:4}; MONTH=${TIMESTAMP:5:2}; MONTH=$((10#$MONTH))
PREFIX=$YEAR.$MONTH
RETIRED_PREFIX=voice-build-
read -r FLOOR FLOOR_VERSION < scripts/release/build-floor
[[ "$FLOOR" =~ ^[1-9][0-9]*$ ]] || release_fail 'Invalid build floor'
# The two tag names cannot compete for the same Git ref. Before the first OpenHoot
# reservation, confirm GitHub blocks the old writer, then fetch its final counters.
require_creation_block() {
  local pattern=$1 ids id
  [[ "${GH_REPO:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || release_fail 'GH_REPO is required'
  ids=$(gh api --paginate "repos/$GH_REPO/rulesets?per_page=100" |
    jq -r '.[] | select(.target == "tag" and .enforcement == "active") | .id')
  for id in $ids; do
    if gh api "repos/$GH_REPO/rulesets/$id" | jq -e --arg pattern "refs/tags/$pattern" '
      .target == "tag" and .enforcement == "active" and
      (.conditions.ref_name.include | index($pattern) != null) and
      (.conditions.ref_name.exclude | length == 0) and (.bypass_actors | length == 0) and
      any(.rules[]; .type == "creation")' >/dev/null; then
      return
    fi
  done
  release_fail "Block creation of $pattern tags before starting OpenHoot reservations"
}
retired_reservations() {
  git fetch --no-tags origin "refs/tags/$RETIRED_PREFIX*:refs/tags/$RETIRED_PREFIX*" >&2 || return 1
  git tag --list "$RETIRED_PREFIX*" --sort=-version:refname
}
initial_build_floor() {
  local refs last final
  refs=$(git ls-remote --refs origin 'refs/tags/openhoot-build-*')
  [ -z "$refs" ] || return 0
  refs=$(git ls-remote --refs origin "refs/tags/$RETIRED_PREFIX*")
  [ -n "$refs" ] || return 0
  require_creation_block "$RETIRED_PREFIX*"
  last=$(retired_reservations | sed -n '1p')
  final=$(read_reservation "$last" "$RETIRED_PREFIX")
  if [ "${last#"$RETIRED_PREFIX"}" -gt "$FLOOR" ]; then
    FLOOR=${last#"$RETIRED_PREFIX"}
    FLOOR_VERSION=$(printf '%s\n' "$final" | jq -r .version)
  fi
}
# A publish-only retry needs no new tag. The previous publisher rejects superseded stable runs
# and skips published releases, so only its last stable reservation can still change GitHub Latest.
require_stable_cutover() {
  local refs ref record tag
  refs=$(retired_reservations)
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    record=$(read_reservation "$ref" "$RETIRED_PREFIX")
    [ "$(jq -r .channel <<< "$record")" = stable ] || continue
    # GitHub allows reruns for 30 days from the original run, which began before reservation.
    if jq -e --arg now "$TIMESTAMP" '($now | fromdateiso8601) > ((.created_at | fromdateiso8601) + 30 * 86400)' \
      <<< "$record" >/dev/null; then
      return 0
    fi
    tag=$(jq -r .tag <<< "$record")
    gh api "repos/$GH_REPO/releases/tags/$tag" | jq -e --arg tag "$tag" \
      '.tag_name == $tag and .draft == false and .prerelease == false' >/dev/null ||
      release_fail "Cannot confirm stable release $tag was published. Resolve it or wait until its rerun window closes."
    return 0
  done <<< "$refs"
}
initial_build_floor
[[ "$FLOOR_VERSION" =~ ^([0-9]{4})\.([1-9]|1[0-2])\.([1-9][0-9]*)$ ]] ||
  release_fail 'Invalid build floor'
(( YEAR * 12 + MONTH >= BASH_REMATCH[1] * 12 + BASH_REMATCH[2] )) ||
  release_fail 'Release clock is older than the build floor'
SEQUENCE_FLOOR=0
[ "${FLOOR_VERSION%.*}" != "$PREFIX" ] || SEQUENCE_FLOOR=${FLOOR_VERSION##*.}
SOURCE=
[ "$TRIGGER" != promotion ] || SOURCE=${GITHUB_REF#refs/tags/}
# Both channels may reserve at once. Creating the remote tag is atomic and never forced: the run whose
# push loses refetches every reservation and takes the next number, or finds its own if the push landed.
# Up to five pushes; a sixth pass only refetches, so a fifth push that landed is still found.
for ATTEMPT in 1 2 3 4 5 6; do
  git fetch origin main 'refs/tags/openhoot-build-*:refs/tags/openhoot-build-*' >&2
  MAX_BUILD=$FLOOR
  MAX_SEQUENCE=$SEQUENCE_FLOOR
  # Reruns and publications are ordered within a channel; the channels publish independently.
  CHANNEL_BUILD=0
  MATCH=
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    record=$(read_reservation "$ref")
    build=$(printf '%s\n' "$record" | jq -r .build_number)
    version=$(printf '%s\n' "$record" | jq -r .version)
    channel=$(printf '%s\n' "$record" | jq -r .channel)
    version_year=${version%%.*}; rest=${version#*.}; version_month=${rest%%.*}
    [ "$version_year" -lt "$YEAR" ] ||
      { [ "$version_year" -eq "$YEAR" ] && [ "$version_month" -le "$MONTH" ]; } ||
      release_fail 'Release clock is older than an existing reservation'
    [ "$build" -le "$MAX_BUILD" ] || MAX_BUILD=$build
    [ "$channel" != "$CHANNEL" ] || [ "$build" -le "$CHANNEL_BUILD" ] || CHANNEL_BUILD=$build
    if [ "${version%.*}" = "$PREFIX" ]; then
      sequence=${version##*.}
      [ "$sequence" -le "$MAX_SEQUENCE" ] || MAX_SEQUENCE=$sequence
    fi
    if [ "$(printf '%s\n' "$record" | jq -r .run_id)" = "$GITHUB_RUN_ID" ]; then
      [ -z "$MATCH" ] || release_fail 'Multiple reservations for this run'
      MATCH=$record
    fi
  done < <(git tag --list 'openhoot-build-*')
  # Preserve continuity if an old main workflow published during the transition.
  while IFS= read -r ref; do
    if [[ "$ref" =~ ^preview-([1-9][0-9]*)-[a-f0-9]{12}$ ]]; then
      build=${BASH_REMATCH[1]}
      [ "$build" -le "$MAX_BUILD" ] || MAX_BUILD=$build
    fi
  done < <(git tag --list 'preview-*')
  if [ -n "$MATCH" ]; then
    [ "$(printf '%s\n' "$MATCH" | jq -r .commit)" = "$GITHUB_SHA" ] &&
      [ "$(printf '%s\n' "$MATCH" | jq -r .channel)" = "$CHANNEL" ] &&
      [ "$(printf '%s\n' "$MATCH" | jq -r '.trigger // "manual"')" = "$TRIGGER" ] ||
      release_fail 'Run reservation does not match source/channel'
    [ "$(printf '%s\n' "$MATCH" | jq -r .build_number)" = "$CHANNEL_BUILD" ] ||
      release_fail 'A newer release on this channel was reserved; start a new release instead of rerunning this run'
    reservation_outputs "$MATCH"
    exit 0
  fi
  if [ "$CHANNEL" = stable ] && [ "$CHANNEL_BUILD" = 0 ]; then
    require_stable_cutover
  fi
  [ "$ATTEMPT" != 6 ] || release_fail 'Build numbers were taken concurrently five times; start the release again'
  BUILD=$((MAX_BUILD + 1))
  VERSION=$PREFIX.$((MAX_SEQUENCE + 1))
  TAG=preview-$VERSION
  [ "$CHANNEL" != stable ] || TAG=v$VERSION
  RECORD=$(jq -n --arg version "$VERSION" --arg build "$BUILD" --arg channel "$CHANNEL" \
    --arg commit "$GITHUB_SHA" --arg run "$GITHUB_RUN_ID" --arg created "$TIMESTAMP" --arg tag "$TAG" \
    --arg trigger "$TRIGGER" --arg source "$SOURCE" \
    '{schema:2, version:$version, build_number:$build, channel:$channel, commit:$commit,
      run_id:$run, created_at:$created, tag:$tag, trigger:$trigger}
      + (if $trigger == "promotion" then {promoted_from:$source} else {} end)')
  printf '%s\n' "$RECORD" |
    git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
      tag -a "openhoot-build-$BUILD" "$GITHUB_SHA" -F -
  if git push origin "refs/tags/openhoot-build-$BUILD" >&2; then
    reservation_outputs "$RECORD"
    exit 0
  fi
  git tag -d "openhoot-build-$BUILD" >/dev/null
  # Only a tag that now exists remotely is a collision (another run's, or this run's if the push landed
  # despite the error); permissions, tag protection or network errors stop here with git's error above.
  git ls-remote --exit-code origin "refs/tags/openhoot-build-$BUILD" >/dev/null ||
    release_fail "Could not push reservation openhoot-build-$BUILD; see the git error above"
  echo "Build $BUILD exists remotely; refetching reservations" >&2
  sleep "$ATTEMPT"
done
