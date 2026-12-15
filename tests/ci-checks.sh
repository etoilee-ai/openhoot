#!/bin/bash
# Use a temporary Git history and a local GitHub CLI double.
source "$(dirname "$0")/release-fixture.sh"
scope() { GITHUB_EVENT_NAME=$1 bash "$ROOT/scripts/ci/check-scope.sh"; }
expect_scope() {
  local actual
  actual=$(scope "$1")
  [ "$actual" = "$(printf 'native=%s\nwebsite=%s' "$2" "$3")" ] || {
    git show --oneline --stat HEAD >&2
    printf 'Expected native=%s website=%s for %s, got %s\n' "$2" "$3" "$1" "$actual" >&2
    exit 1
  }
}
change() {
  local path
  for path in "$@"; do
    mkdir -p "$(dirname "$path")"
    printf 'change\n' >> "$path"
  done
  git add -A
  git commit -qm 'Change files for scope selection'
}

# An unavailable base must fail rather than producing a successful docs-only plan.
reject scope pull_request
change README.md docs/images/image.png .github/ISSUE_TEMPLATE/bug.yml \
  .github/pull_request_template.md packages/core/README.md packages/website/README.md \
  packages/desktop/README.md packages/connectors/README.md .agents/skills/verify-openhoot/SKILL.md
expect_scope pull_request false false
expect_scope push true true
expect_scope workflow_dispatch true true
change docs/guide.md 'packages/website/app/my page.tsx' tests/website/public.test.mjs
expect_scope pull_request false true
change packages/core/src/OpenHootDomain/Rule.swift packages/desktop/app/Resources/Info.plist
expect_scope pull_request true false
change scripts/verify/openhoot-verify.sh scripts/verify/openhoot-ax.swift
expect_scope pull_request true false
git mv packages/core/src/OpenHootDomain/Rule.swift packages/website/rule.ts
change
expect_scope pull_request true true
git rm -q packages/website/rule.ts
change
expect_scope pull_request false true
# The public website no longer builds previews from native rendering code.
change packages/desktop/src/OpenHootPageRendering/Rendering/HTMLDocument.swift \
  packages/desktop/src/OpenHootPresentation/ResultTabs.swift packages/desktop/src/OpenHootPresentation/ResultWindowLayout.swift
expect_scope pull_request true false
for path in packages/website/scripts/task.sh packages/desktop/scripts/generate.mjs \
  scripts/lib/build-info.mjs tests/telemetry-catalog.json pnpm-lock.yaml .github/workflows/checks.yml unknown; do
  change "$path"
  expect_scope pull_request true true
done

# Run names tie the GitHub event to the lookups below, including for fork PRs.
workflow="$ROOT/.github/workflows/checks.yml"
grep -Fq "format('PR #{0} into {1}', github.event.number, github.base_ref)" "$workflow"
grep -Fq "inputs.revision == github.sha && format('Verify {0}', github.sha)" "$workflow"
# An old retry must not share the current commit's group. A stale request gets its own run ID.
grep -Fq "inputs.revision == github.sha && format('{0}-{1}', github.ref, github.sha) || github.run_id" "$workflow"
grep -Fq "if: github.event_name == 'workflow_dispatch' && inputs.channel == '' && inputs.revision != github.sha" "$workflow"
grep -Fq 'Verify all fast Swift suites for ${{ github.event.pull_request.head.sha }}' "$workflow"
grep -Fq 'test "$(git rev-parse HEAD^2)" = "$PR_HEAD"' "$workflow"
grep -Fq "if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository" "$workflow"
grep -Fq "if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository" "$workflow"
[ "$(grep -c 'uses: actions/checkout@' "$workflow")" = "$(grep -c 'persist-credentials: false' "$workflow")" ]
if grep -Eq 'pull_request_target|secrets\.' "$workflow"; then exit 1; fi

export GH_FIXTURE="$WORK" HEAD_SHA PRE_MERGE="$ROOT/scripts/ci/pre-merge.sh" FORK_HEAD=0123456789abcdef0123456789abcdef01234567
HEAD_SHA=$(git rev-parse HEAD)
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
set -euo pipefail
head=$HEAD_SHA
if [ "${FORK:-false}" = true ]; then head=$FORK_HEAD; fi
head=${PR_SHA:-$head}
case "$1 $2" in
  'pr view')
    [ "$3" = 42 ] || exit 90
    if [ "${OVERLAP:-}" = true ]; then
      if OVERLAP=false bash "$PRE_MERGE" 42 > "$GH_FIXTURE/overlap" 2>&1; then exit 96; fi
      grep -q 'Could not acquire the final Checks lock' "$GH_FIXTURE/overlap"
    fi
    base=${BASE_SHA:-$HEAD_SHA}
    review=${REVIEW:-APPROVED}
    if [ -f "$GH_FIXTURE/read-jobs" ]; then
      case "${CHANGED:-}" in head) head=$HEAD_SHA ;; base) base=$FORK_HEAD ;; approval) review=REVIEW_REQUIRED ;; esac
    fi
    jq -n --arg head "$head" --arg review "$review" --argjson fork "${FORK:-false}" \
      --arg base "$base" --argjson count "${COUNT:-1}" \
      '{state:"OPEN",isDraft:false,isCrossRepository:$fork,reviewDecision:$review,changedFiles:$count,
        baseRefName:"main",baseRefOid:$base,headRefName:"fix/openhoot",headRefOid:$head}' ;;
  'api repos/{owner}/{repo}/contents/'*)
    [ "$2" = "repos/{owner}/{repo}/contents/.github/workflows/checks.yml?ref=$FORK_HEAD" ] || exit 98
    workflow_sha=$(git rev-parse "$HEAD_SHA:.github/workflows/checks.yml")
    if [ -n "${WORKFLOW_BLOB:-}" ]; then workflow_sha=$WORKFLOW_BLOB; fi
    jq -n --arg sha "$workflow_sha" '{type:"file",sha:$sha}' ;;
  'api repos/{owner}/{repo}/compare/'*)
    [ "$2" = "repos/{owner}/{repo}/compare/$HEAD_SHA...$head?per_page=1" ] || exit 97
    jq -n --arg ancestor "${ANCESTOR:-$HEAD_SHA}" --arg more "${MORE:-}" \
      --arg file "${FILE:-packages/core/src/OpenHootDomain/Rule.swift}" --arg previous "${PREVIOUS_FILE:-}" \
      '{status:"ahead",merge_base_commit:{sha:$ancestor},files:[
         {filename:$file} + (if $previous == "" then {status:"modified"}
           elif $previous == "missing" then {status:"renamed"} else {status:"renamed",previous_filename:$previous} end),
         (if $more == "" then empty else {filename:$more,status:"added"} end)]}' ;;
  'api repos/{owner}/{repo}/actions/workflows/checks.yml/runs')
    [ "${*:3}" = "--paginate --method GET -f $7 -f branch=fix/openhoot -f head_sha=$head -f per_page=100" ] || exit 91
    # An unrelated first page must not hide the matching run on the next page.
    jq -n '{workflow_runs:[range(100) | {display_title:"Other run",conclusion:"success"}]}'
    case "$7" in
      event=pull_request)
        jq -n --arg result "${AUTO:-success}" --arg sha "${RUN_SHA:-$head}" \
          --arg path "${WORKFLOW_PATH:-.github/workflows/checks.yml}" '{workflow_runs:[
          {id:3,display_title:"PR #43 into main",conclusion:"success"},
          {id:2,display_title:"PR #42 into other",conclusion:"success"},
          {id:1,display_title:"PR #42 into main",conclusion:$result,event:"pull_request",head_sha:$sha,path:$path}]}' ;;
      event=workflow_dispatch)
        [ "${FORK:-false}" = false ] || exit 95
        cat "$GH_FIXTURE/manual" ;;
      *) exit 92 ;;
    esac ;;
  'run view')
    touch "$GH_FIXTURE/read-jobs"
    [ "$3" = 1 ] && jq -n --arg result "${NATIVE:-success}" --arg sha "${FULL_SHA:-$head}" \
      --arg full "${FULL:-success}" --arg package "${PACKAGE:-success}" --arg relocate "${RELOCATE:-success}" \
      --arg build "${BUILD:-success}" --arg website "${WEBSITE:-success}" --argjson copies "${COPIES:-1}" \
      '{jobs:[{name:"Website",conclusion:$website},{name:"macOS tests (arm64)",conclusion:$result,
          steps:[range($copies) | {name:("Verify all fast Swift suites for " + $sha),conclusion:$full}]},
        {name:"macOS package (arm64)",conclusion:$package,
          steps:[{name:"Build desktop package",conclusion:$build},
            {name:"Verify relocated native App without Node",conclusion:$relocate}]}]}' ;;
  'workflow run')
    if [ "${FORK:-false}" = true ]; then touch "$GH_FIXTURE/fork-dispatch"; exit 96; fi
    [ "$*" = "workflow run checks.yml --ref fix/openhoot -f revision=$HEAD_SHA" ] || exit 93
    echo dispatched >> "$GH_FIXTURE/dispatches" ;;
  *) exit 94 ;;
esac
STUB
chmod +x "$WORK/bin/gh"
verify() { rm -f "$GH_FIXTURE/read-jobs"; bash "$PRE_MERGE" 42; }
# The most recent run started on this commit, but requested a different revision.
manual_history() {
  jq -n --arg title "Verify $HEAD_SHA" --arg result "$1" '
    {workflow_runs: ([{display_title:"Rejected verification request",conclusion:"failure",html_url:"rejected"},
      {display_title:$title,conclusion:"cancelled",html_url:"cancelled"}] +
      (if $result == "none" then [] else [{display_title:$title,conclusion:$result,html_url:"test-run"}] end))}' > "$WORK/manual"
}
manual_history none
reject bash "$ROOT/scripts/ci/pre-merge.sh"
REVIEW=REVIEW_REQUIRED reject verify
PR_SHA=stale reject verify
AUTO=failure reject verify
FORK=true NATIVE=skipped FILE=README.md verify
FORK=true NATIVE=skipped FILE=packages/website/app/page.tsx verify
FORK=true NATIVE=skipped FILE=packages/website/app/page.tsx WEBSITE=skipped reject verify
FORK=true NATIVE=skipped PR_SHA=stale reject verify
FORK=true NATIVE=skipped FILE=README.md PREVIOUS_FILE=packages/core/src/Rule.swift reject verify
# A maintainer checks a fork from a trusted checkout. Only the PR head and the successful
# full-suite and package steps from its automatic run can satisfy final verification.
FORK=true COUNT=2 MORE=tests/OpenHootCoreTests/RuleTests.swift verify
FORK=true RUN_SHA=$HEAD_SHA reject verify
FORK=true FULL_SHA=$HEAD_SHA reject verify
FORK=true BASE_SHA=$FORK_HEAD reject verify
FORK=true ANCESTOR=$FORK_HEAD reject verify
FORK=true WORKFLOW_PATH=.github/workflows/other.yml reject verify
# Even an otherwise eligible diff with successful job labels cannot substitute a different workflow.
FORK=true WORKFLOW_BLOB=$FORK_HEAD reject verify
[ ! -e "$GH_FIXTURE/read-jobs" ]
grep -q 'Checks workflow' "$WORK/errors"
for field in head base approval; do FORK=true CHANGED=$field reject verify; done
for path in .github/workflows/checks.yml scripts/check.sh packages/desktop/scripts/build.sh \
  Package.swift Package.resolved tests/local-only-tests.txt tests/OpenHootPackageSmoke/main.swift \
  packages/desktop/package.json packages/website/next.config.ts pnpm-lock.yaml .npmrc unknown; do
  FORK=true FILE=$path reject verify
  grep -q 'trusted branch in this repository' "$WORK/errors"
done
FORK=true COUNT=2 MORE=scripts/ci/check-scope.sh reject verify
FORK=true NATIVE=skipped FILE=README.md PREVIOUS_FILE=.github/workflows/checks.yml reject verify
FORK=true COUNT=2 reject verify
FORK=true COUNT=2 MORE=packages/core/src/OpenHootDomain/Rule.swift reject verify
FORK=true PREVIOUS_FILE=scripts/check.sh reject verify
FORK=true NATIVE=skipped FILE=README.md PREVIOUS_FILE=missing reject verify
FORK=true COPIES=2 reject verify
FORK=true COPIES=0 reject verify
FORK=true FULL=skipped reject verify
FORK=true BUILD=skipped reject verify
FORK=true PACKAGE=failure reject verify
FORK=true RELOCATE=skipped reject verify
FORK=true NATIVE=cancelled reject verify
[ ! -f "$WORK/fork-dispatch" ]
NATIVE=skipped verify
[ ! -f "$WORK/dispatches" ]
# A leftover file is harmless. A live lock blocks a second invocation even during the first lookup.
touch "$(git rev-parse --git-common-dir)/openhoot-checks-$HEAD_SHA.lock"
OVERLAP=true verify
manual_history ''
reject verify
grep -q 'Follow the existing run. test-run' "$WORK/errors"
manual_history failure
reject verify
grep -q 'failed checks. test-run' "$WORK/errors"
manual_history success
verify
[ "$(cat "$WORK/dispatches")" = dispatched ]
echo 'PR check selection and final verification passed'
