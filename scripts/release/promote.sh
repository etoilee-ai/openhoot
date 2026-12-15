#!/bin/bash
# Choose the preview the daily stable promotes; read-only. The candidate is the newest preview whose
# release run succeeded at least OPENHOOT_STABLE_SOAK_HOURS (default 2) ago. It must be newer than the
# last successful stable and change the App, and no stable release may be running. Prints
# `tag=openhoot-build-<N>` for the Release workflow to dispatch on, or nothing with the reason on stderr.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source scripts/release/metadata.sh
[ "$#" = 0 ] || release_fail 'Usage: promote.sh'
[[ "${GH_REPO:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || release_fail 'GH_REPO is required'
SOAK=${OPENHOOT_STABLE_SOAK_HOURS:-2}
[[ "$SOAK" =~ ^[0-9]+$ ]] && [ "$SOAK" -le 168 ] || release_fail 'OPENHOOT_STABLE_SOAK_HOURS must be 0-168'
git fetch origin main 'refs/tags/openhoot-build-*:refs/tags/openhoot-build-*' >&2
CUTOFF=$(jq -n --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson hours "$SOAK" \
  '($now | fromdateiso8601) - $hours * 3600')
skip() { echo "No stable promotion: $*" >&2; exit 0; }
# status, conclusion and last update of a release run; an API error is never "not found".
run_state() {
  gh api "repos/$GH_REPO/actions/runs/$1" |
    jq -r '[.status, (.conclusion // "none"), (.updated_at | fromdateiso8601)] | @tsv'
}
# A dispatched promotion has no reservation until its first job runs; its run title says stable.
ACTIVE=$(gh api "repos/$GH_REPO/actions/workflows/release.yml/runs?per_page=50" |
  jq -r '[.workflow_runs[] | select(.status != "completed" and (.display_title | startswith("Release stable")))] | length')
[ "$ACTIVE" = 0 ] || skip 'a stable release is already queued or running'
STABLE='' NEWEST_STABLE=true CANDIDATE='' CANDIDATE_COMMIT=''
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  record=$(read_reservation "$ref") || exit 1
  channel=$(printf '%s\n' "$record" | jq -r .channel)
  if [ "$channel" = stable ]; then
    [ -z "$STABLE" ] || continue
    state=$(run_state "$(printf '%s\n' "$record" | jq -r .run_id)") || release_fail "Cannot read the release run of $ref"
    status=$(printf '%s\n' "$state" | cut -f 1)
    if [ "$NEWEST_STABLE" = true ] && [ "$status" != completed ]; then
      skip "stable release $ref is still $status"
    fi
    NEWEST_STABLE=false
    [ "$status:$(printf '%s\n' "$state" | cut -f 2)" != completed:success ] ||
      STABLE=$(printf '%s\n' "$record" | jq -r .commit)
  elif [ -z "$CANDIDATE" ]; then
    # Older previews may run release code that cannot be promoted.
    [ "$(printf '%s\n' "$record" | jq -r .schema)" -ge 2 ] || continue
    state=$(run_state "$(printf '%s\n' "$record" | jq -r .run_id)") || release_fail "Cannot read the release run of $ref"
    [ "$(printf '%s\n' "$state" | cut -f 1,2)" = "$(printf 'completed\tsuccess')" ] || continue
    [ "$(printf '%s\n' "$state" | cut -f 3)" -le "$CUTOFF" ] || continue
    CANDIDATE=$ref
    CANDIDATE_COMMIT=$(printf '%s\n' "$record" | jq -r .commit)
  fi
  [ -z "$STABLE" ] || [ -z "$CANDIDATE" ] || break
done < <(git tag --list 'openhoot-build-*' | sort -t - -k 3,3nr)
[ -n "$CANDIDATE" ] || skip "no preview release has succeeded at least $SOAK hours ago"
if [ -n "$STABLE" ]; then
  if git merge-base --is-ancestor "$CANDIDATE_COMMIT" "$STABLE"; then
    skip "$CANDIDATE is not newer than the last stable"
  fi
  # Translate the workflow's trailing exclusions to Git pathspecs.
  paths=()
  for path in "${RELEASE_APP_PATHS[@]}"; do
    case "$path" in
      !*) paths+=(":(glob,exclude)${path#!}") ;;
      *) paths+=(":(glob)$path") ;;
    esac
  done
  if git diff --quiet "$STABLE" "$CANDIDATE_COMMIT" -- "${paths[@]}"; then
    skip "$CANDIDATE has no App changes since the last stable"
  else
    [ "$?" -eq 1 ] || release_fail "Cannot compare $CANDIDATE with the last stable release"
  fi
fi
echo "Promoting $CANDIDATE ($CANDIDATE_COMMIT) to stable" >&2
printf 'tag=%s\n' "$CANDIDATE"
