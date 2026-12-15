#!/bin/bash
# Publish only assets verified by this run; never replace an existing release.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source scripts/release/metadata.sh
[ "$#" = 2 ] || release_fail 'Usage: publish.sh <build-number> <asset-directory>'
BUILD=$1
[[ "$BUILD" =~ ^[1-9][0-9]*$ ]] || release_fail 'Invalid build number'
ASSETS=$(cd "$2" && pwd)
require_release_source
git fetch origin main 'refs/tags/openhoot-build-*:refs/tags/openhoot-build-*' >&2
RECORD=$(read_reservation "openhoot-build-$BUILD")
[ "$(printf '%s\n' "$RECORD" | jq -r .commit)" = "$GITHUB_SHA" ] &&
  [ "$(printf '%s\n' "$RECORD" | jq -r .run_id)" = "$GITHUB_RUN_ID" ] ||
  release_fail 'Release reservation does not belong to this source/run'
TAG=$(printf '%s\n' "$RECORD" | jq -r .tag)
CHANNEL=$(printf '%s\n' "$RECORD" | jq -r .channel)
# Channels publish independently: a newer preview never blocks a stable promoted from older source.
while IFS= read -r ref; do
  [ -n "$ref" ] && [ "${ref#openhoot-build-}" -gt "$BUILD" ] || continue
  newer=$(read_reservation "$ref") || exit 1
  [ "$(printf '%s\n' "$newer" | jq -r .channel)" != "$CHANNEL" ] ||
    release_fail 'A newer release on this channel was reserved; refusing to publish an older build'
done < <(git tag --list 'openhoot-build-*')
VERSION=$(printf '%s\n' "$RECORD" | jq -r .version)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-publish.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# Listing must succeed. An authentication/network error is never "release absent".
gh api --paginate "repos/$GH_REPO/releases?per_page=100" | jq -s add > "$WORK/releases.json"
EXISTING=$(jq --arg tag "$TAG" '[.[] | select(.tag_name == $tag)]' "$WORK/releases.json")
REMOTE_TAG=$(git ls-remote origin "refs/tags/$TAG")
if [ -n "$REMOTE_TAG" ]; then
  git fetch origin "refs/tags/$TAG:refs/tags/$TAG" >&2
  [ "$(git rev-parse "$TAG^{}")" = "$GITHUB_SHA" ] ||
    release_fail 'Existing release tag points to another commit'
fi
if [ "$(printf '%s\n' "$EXISTING" | jq length)" != 0 ]; then
  [ "$(printf '%s\n' "$EXISTING" | jq -r '.[0].draft')" = false ] ||
    release_fail 'An unpublished draft exists; inspect its assets before retrying'
  [ -n "$REMOTE_TAG" ] || release_fail 'Published release is missing its source tag'
  echo "Release $TAG is already published; preserving its assets."
  exit 0
fi
ARCHITECTURES=(arm64)
[ "$CHANNEL" != stable ] || ARCHITECTURES+=(x64)
FILES=()
for arch in "${ARCHITECTURES[@]}"; do
  for kind in zip dmg; do
    name=openhoot-macos-$arch.$kind
    [ -f "$ASSETS/$name" ] && [ -f "$ASSETS/$name.sha256" ] ||
      release_fail "Missing planned asset: $name"
    digest=$(shasum -a 256 "$ASSETS/$name" | cut -d ' ' -f 1)
    [ "$(cat "$ASSETS/$name.sha256")" = "$digest  $name" ] ||
      release_fail "Asset checksum/name mismatch: $name"
    FILES+=("$ASSETS/$name" "$ASSETS/$name.sha256")
  done
done
printf '%s\n' "$RECORD" > "$ASSETS/release.json"
FILES+=("$ASSETS/release.json")
if [ -z "$REMOTE_TAG" ]; then
  git push origin "$GITHUB_SHA:refs/tags/$TAG" >&2
fi
# Notes list changes since this channel's previous release; a promoted stable may be older than a preview.
PRERELEASE=false; [ "$CHANNEL" != preview ] || PRERELEASE=true
PREVIOUS=$(jq -r --argjson prerelease "$PRERELEASE" '[.[] | select(.draft == false and (.prerelease // false) == $prerelease)]
  | sort_by(.published_at) | last | .tag_name // empty' "$WORK/releases.json")
{
  printf 'OpenHoot %s · %s · build %s\n\n' "$VERSION" "$CHANNEL" "$BUILD"
  printf 'Commit: %s\n\n' "$GITHUB_SHA"
  printf 'Reserved at (UTC): %s\n\n' "$(printf '%s\n' "$RECORD" | jq -r .created_at)"
  printf '## Changes\n\n'
  if [ -n "$PREVIOUS" ]; then
    git fetch origin "refs/tags/$PREVIOUS:refs/tags/$PREVIOUS" >&2
    git log --first-parent --format='- %s (%h)' "$PREVIOUS..$GITHUB_SHA"
  else
    git log -1 --format='- %s (%h)' "$GITHUB_SHA"
  fi
  printf '\n'
  cat docs/guides/release-install.md
} > "$WORK/notes.md"
ARGS=(--verify-tag --draft --target "$GITHUB_SHA" --title "OpenHoot $VERSION ($CHANNEL)" --notes-file "$WORK/notes.md")
if [ "$CHANNEL" = preview ]; then ARGS+=(--prerelease --latest=false); else ARGS+=(--latest); fi
gh release create "$TAG" "${FILES[@]}" "${ARGS[@]}"
gh release edit "$TAG" --draft=false
URL=$(gh release view "$TAG" --json url --jq .url)
printf 'Published %s\n' "$URL"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '[OpenHoot %s (%s), build %s](%s)\n' "$VERSION" "$CHANNEL" "$BUILD" "$URL" >> "$GITHUB_STEP_SUMMARY"
fi
