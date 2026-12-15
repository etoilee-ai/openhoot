#!/bin/bash
# Use trusted main for a fork, or the approved PR branch for an in-repository change.
set -euo pipefail
stop() { echo "$*" >&2; exit 1; }

[ "$#" = 1 ] && [[ "$1" =~ ^[1-9][0-9]*$ ]] || stop 'Usage: bash scripts/ci/pre-merge.sh <pr-number>'
revision=$(git rev-parse HEAD)
# Lock before any remote lookup so overlapping clients cannot both reach dispatch.
# The OS releases the lock even if this process exits without running an EXIT trap.
exec 9>>"$(git rev-parse --git-common-dir)/openhoot-checks-$revision.lock"
if command -v flock >/dev/null; then
  flock -n 9
else
  lockf -s -t 0 9
fi || stop 'Could not acquire the final Checks lock. Check for another invocation.'

read_pr() {
  gh pr view "$1" --json state,isDraft,isCrossRepository,reviewDecision,baseRefName,baseRefOid,headRefName,headRefOid,changedFiles |
    jq -cS .
}

pr=$(read_pr "$1")
jq -e '.state == "OPEN" and (.isDraft | not) and .reviewDecision == "APPROVED"' <<< "$pr" >/dev/null ||
  stop 'Wait for an approved, non-draft PR before final verification.'
fork=$(jq -r .isCrossRepository <<< "$pr")
case "$fork" in
  true)
    # Anchor both the selector and the workflow to the current trusted main.
    trusted=$revision
    jq -e --arg sha "$trusted" '.baseRefName == "main" and .baseRefOid == $sha' <<< "$pr" >/dev/null &&
      git diff --quiet "$trusted" -- scripts/ci ||
      stop 'Run fork verification from a clean checkout of the current main.'
    revision=$(jq -er '.headRefOid | select(test("^[a-f0-9]{40}$"))' <<< "$pr")
    # Pin both the diff and the workflow decision to the approved commits. The
    # mutable PR file list can change while we inspect it, even if the head returns.
    count=$(jq -er '.changedFiles | select(. > 0)' <<< "$pr")
    scope=$(gh api "repos/{owner}/{repo}/compare/$trusted...$revision?per_page=1" |
      jq -ej --arg sha "$trusted" --argjson count "$count" '
        if .status != "ahead" or .merge_base_commit.sha != $sha
          then error("Update the fork from current main")
        elif (.files | length) != $count or (.files | unique_by(.filename) | length) != $count
          then error("Incomplete PR file list") else .files[] end |
        (if .status == "renamed" then .previous_filename, .filename else .filename end) |
        if type == "string" and length > 0 then . + "\u0000" else error("Missing PR filename") end' |
      bash "$(dirname "$0")/check-scope.sh" --fork) ||
      stop 'Cannot reuse the fork run. A maintainer must review the changes and run full verification on a trusted branch in this repository.'
    # Verify the workflow itself independently of the file list before trusting job labels.
    workflow=.github/workflows/checks.yml
    expected=$(git rev-parse --verify "$trusted:$workflow")
    gh api "repos/{owner}/{repo}/contents/$workflow?ref=$revision" |
      jq -e --arg expected "$expected" '.type == "file" and .sha == $expected' >/dev/null ||
      stop 'Cannot verify the fork Checks workflow against main. Use a reviewed branch in this repository.' ;;
  false)
    jq -e --arg sha "$revision" '.headRefOid == $sha' <<< "$pr" >/dev/null ||
      stop 'Check out the current PR head before final verification.' ;;
  *) stop 'Cannot identify the PR source repository.' ;;
esac
branch=$(jq -er .headRefName <<< "$pr")
base=$(jq -er .baseRefName <<< "$pr")

# The head SHA alone can match a different PR or a rejected dispatch for the prior head.
# Check the PR and base for automatic runs and the verified SHA for manual runs.
latest_run() {
  gh api 'repos/{owner}/{repo}/actions/workflows/checks.yml/runs' --paginate --method GET \
    -f "event=$1" -f "branch=$branch" -f "head_sha=$revision" -f per_page=100 |
    jq -sc --arg title "$2" --arg event "$1" '
      [.[].workflow_runs[] | select(.display_title == $title and
        ($event != "workflow_dispatch" or .conclusion != "cancelled"))] | .[0]'
}

automatic=$(latest_run pull_request "PR #$1 into $base")
jq -e --arg sha "$revision" '.event == "pull_request" and .path == ".github/workflows/checks.yml"
  and .head_sha == $sha and .conclusion == "success"' \
  <<< "$automatic" >/dev/null ||
  stop 'Wait for automatic PR Checks to pass on this commit.'
jobs=$(gh run view "$(jq -er .id <<< "$automatic")" --json jobs)
if [ "$fork" = true ]; then
  jq -e --arg sha "$revision" --arg scope "$scope" '
    def job($name): [.jobs[] | select(.name == $name)] | select(length == 1) | .[0];
    def passed($step): [.steps[] | select(.name == $step)] |
      length == 1 and .[0].conclusion == "success";
    (if $scope | contains("website=true") then job("Website").conclusion == "success" else true end) and
    (if $scope | contains("native=true") then
       (job("macOS tests (arm64)") | .conclusion == "success" and passed("Verify all fast Swift suites for " + $sha)) and
       (job("macOS package (arm64)") | .conclusion == "success" and
         passed("Build desktop package") and passed("Verify relocated native App without Node"))
     else job("macOS tests (arm64)").conclusion == "skipped" end)
  ' <<< "$jobs" >/dev/null ||
    stop 'The fork run did not pass all required checks for this revision.'
  current=$(read_pr "$1")
  [ "$current" = "$pr" ] || stop 'The PR or its approval changed during verification. Check again.'
  echo "Verified the automatic fork Checks for $revision."
  exit 0
fi

native=$(jq -r '.jobs[] | select(.name == "macOS tests (arm64)") | .conclusion' <<< "$jobs")
case "$native" in
  skipped) echo 'PR Checks passed without native changes. No Mac verification needed.'; exit 0 ;;
  success) ;;
  *) stop 'Could not confirm the native check selection.' ;;
esac

manual=$(latest_run workflow_dispatch "Verify $revision")
if [ "$manual" != null ]; then
  url=$(jq -er .html_url <<< "$manual")
  case "$(jq -r .conclusion <<< "$manual")" in
    success) echo "Final Checks already passed. $url"; exit 0 ;;
    failure) stop "Fix or re-run the failed checks. $url" ;;
    *) stop "Final Checks have not passed. Follow the existing run. $url" ;;
  esac
fi

gh workflow run checks.yml --ref "$branch" -f "revision=$revision"
echo "Requested final Checks for $revision. Wait for success before merging."
