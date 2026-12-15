#!/bin/bash
# Daily stable promotion picks a soaked, successful preview; GitHub run state is a local fixture.
source "$(dirname "$0")/release-fixture.sh"
export GH_REPO=example/openhoot GH_FIXTURE="$WORK"
mkdir "$WORK/runs"
printf '{"workflow_runs":[]}\n' > "$WORK/active.json"
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
set -euo pipefail
[ "$1" = api ] || exit 99
case "$2" in
  repos/example/openhoot/actions/runs/*) cat "$GH_FIXTURE/runs/${2##*/}.json" ;;
  'repos/example/openhoot/actions/workflows/release.yml/runs?per_page=50') cat "$GH_FIXTURE/active.json" ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$WORK/bin/gh"
run() {
  jq -n --arg status "$2" --arg conclusion "$3" --arg updated "$4" \
    '{status:$status, conclusion:(if $conclusion == "" then null else $conclusion end), updated_at:$updated}' \
    > "$WORK/runs/$1.json"
}
# reserve <run> <channel> [<promoted reservation>] reserves at the checked-out commit.
reserve() {
  local ref=refs/heads/main
  [ -z "${3:-}" ] || ref=refs/tags/$3
  GITHUB_RUN_ID=$1 GITHUB_REF=$ref GITHUB_SHA=$(git rev-parse HEAD) allocate "$2" | field build_number
}
change() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$1" > "$1"
  git add "$1"
  git commit -qm "Change $1"
  git push -q origin main
}
promote() { bash scripts/release/promote.sh 2>"$WORK/errors"; }
expect() {
  local output
  output=$(promote)
  [ "$output" = "$1" ] || { echo "Expected '$1', got '$output'" >&2; cat "$WORK/errors" >&2; exit 1; }
}
skipped() { expect ''; grep -q "$1" "$WORK/errors" || { cat "$WORK/errors" >&2; exit 1; }; }
A=$(git rev-parse HEAD)
expect ''
grep -q 'no preview release has succeeded' "$WORK/errors"
P1=openhoot-build-$(reserve 2001 preview)
run 2001 completed success 2026-11-14T03:00:00Z
expect "tag=$P1"
# A preview counts once its run succeeded long enough ago; a queued stable defers promotion.
printf '{"workflow_runs":[{"status":"queued","display_title":"Release stable · %s"}]}\n' "$P1" > "$WORK/active.json"
skipped 'already queued or running'
printf '{"workflow_runs":[{"status":"completed","display_title":"Release stable · main"},{"status":"in_progress","display_title":"Release preview · merge"}]}\n' > "$WORK/active.json"
expect "tag=$P1"
change packages/desktop/app.txt
B=$(git rev-parse HEAD)
P2=openhoot-build-$(reserve 2002 preview)
run 2002 completed success 2026-11-14T06:30:00Z
expect "tag=$P1"
OPENHOOT_STABLE_SOAK_HOURS=0 expect "tag=$P2"
# The promoted stable is the baseline once it succeeds; while it runs nothing else is promoted.
git checkout -q "$A"
S1=openhoot-build-$(reserve 2003 stable "$P1")
git checkout -q main
run 2003 in_progress '' 2026-11-14T07:00:00Z
skipped "stable release $S1 is still in_progress"
run 2003 completed success 2026-11-14T07:20:00Z
skipped "$P1 is not newer than the last stable"
export FIXTURE_TIME=2026-11-14T09:00:00Z
expect "tag=$P2"
# Failed previews are never candidates.
change docs/notes.md
for package in core connectors desktop; do change "packages/$package/README.md"; done
C=$(git rev-parse HEAD)
P3=openhoot-build-$(reserve 2004 preview)
run 2004 completed failure 2026-11-14T05:00:00Z
expect "tag=$P2"
git checkout -q "$B"
S2=openhoot-build-$(reserve 2005 stable "$P2")
git checkout -q main
run 2005 completed success 2026-11-14T08:00:00Z
skipped "$P2 is not newer than the last stable"
run 2004 completed success 2026-11-14T05:00:00Z
skipped "$P3 has no App changes since the last stable"
# A failed stable is not a baseline, so its source is promoted again once a preview of it soaks.
change packages/core/service.txt
P4=openhoot-build-$(reserve 2006 preview)
run 2006 completed success 2026-11-14T06:00:00Z
S3=openhoot-build-$(reserve 2007 stable)
run 2007 completed failure 2026-11-14T06:10:00Z
expect "tag=$P4"
# Reservations from before automatic releases are never promoted.
jq -n --arg commit "$(git rev-parse HEAD)" '{schema:1, version:"2026.11.99", build_number:"500", channel:"preview",
  commit:$commit, run_id:"2100", created_at:"2026-11-14T05:00:00Z", tag:"preview-2026.11.99"}' |
  git tag -a openhoot-build-500 HEAD -F -
git push -q origin refs/tags/openhoot-build-500
run 2100 completed success 2026-11-14T05:00:00Z
expect "tag=$P4"
# Unknown run state and invalid settings stop instead of guessing.
rm "$WORK/runs/2006.json"
if promote >/dev/null; then echo 'Promotion without run state' >&2; exit 1; fi
grep -q "Cannot read the release run of $P4" "$WORK/errors"
run 2006 completed success 2026-11-14T06:00:00Z
for SOAK in -1 169 2h; do
  if OPENHOOT_STABLE_SOAK_HOURS=$SOAK promote >/dev/null; then echo "Accepted soak $SOAK" >&2; exit 1; fi
done
if GH_REPO='' promote >/dev/null; then echo 'Promotion without repository' >&2; exit 1; fi
[ "$C" != "$B" ] && [ "$S3" != "$S2" ]
echo 'Release promotion: soak, run state, newer source, App changes, failed stable and active-run guards passed'
