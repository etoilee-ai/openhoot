#!/bin/bash
source "$(dirname "$0")/release-fixture.sh"
# A fresh tag namespace must continue both counters even with no reservation tags.
export FIXTURE_TIME=2026-10-31T07:30:45Z
FLOOR_RUN=$(allocate preview)
[ "$(printf '%s\n' "$FLOOR_RUN" | field version)" = 2026.10.5 ]
[ "$(printf '%s\n' "$FLOOR_RUN" | field build_number)" = 216 ]
git push -q origin :refs/tags/openhoot-build-216
git tag -d openhoot-build-216 >/dev/null
export FIXTURE_TIME=2026-11-14T07:30:45Z
# Schema 1 reservations from before automatic releases stay readable.
jq -n --arg commit "$GITHUB_SHA" '{schema:1, version:"2026.10.4", build_number:"215", channel:"preview",
  commit:$commit, run_id:"900", created_at:"2026-10-30T08:00:00Z", tag:"preview-2026.10.4"}' |
  git tag -a openhoot-build-215 "$GITHUB_SHA" -F -
git push -q origin refs/tags/openhoot-build-215
FIRST=$(allocate preview)
[ "$(printf '%s\n' "$FIRST" | field version)" = 2026.11.1 ]
[ "$(printf '%s\n' "$FIRST" | field build_number)" = 216 ]
[ "$(printf '%s\n' "$FIRST" | field tag)" = preview-2026.11.1 ]
[ "$(printf '%s\n' "$FIRST" | field trigger)" = manual ]
[ "$(git for-each-ref --format='%(contents)' refs/tags/openhoot-build-216 | jq -r '"\(.schema) \(.trigger)"')" = '2 manual' ]
[ "$(allocate preview)" = "$FIRST" ]
reject allocate stable
# A clean runner recovers the same allocation from the remote.
git clone -q "$WORK/remote.git" "$WORK/second"
cd "$WORK/second" || exit 1
[ "$(allocate preview)" = "$FIRST" ]
git config tag.gpgsign false
git config user.name 'Release Test'
git config user.email release-test@example.invalid
export GITHUB_RUN_ID=1002
SECOND=$(allocate stable)
[ "$(printf '%s\n' "$SECOND" | field tag)" = v2026.11.2 ]
[ "$(printf '%s\n' "$SECOND" | field build_number)" = 217 ]
# Channels are ordered independently: a newer stable does not supersede a preview run.
export GITHUB_RUN_ID=1001
[ "$(allocate preview)" = "$FIRST" ]
# Removing a preview release tag does not remove its reservation.
git tag preview-2026.11.1
git push -q origin refs/tags/preview-2026.11.1
git push -q origin :refs/tags/preview-2026.11.1
git tag -d preview-2026.11.1 >/dev/null
export GITHUB_RUN_ID=1003
THIRD=$(allocate preview)
[ "$(printf '%s\n' "$THIRD" | field version)" = 2026.11.3 ]
[ "$(printf '%s\n' "$THIRD" | field build_number)" = 218 ]
# A newer preview supersedes the older preview run, but not the stable one.
export GITHUB_RUN_ID=1001
reject allocate preview
grep -q 'newer release on this channel' "$WORK/errors"
export GITHUB_RUN_ID=1002
[ "$(allocate stable)" = "$SECOND" ]
export FIXTURE_TIME=2026-12-01T00:00:00Z GITHUB_RUN_ID=1004
FOURTH=$(allocate stable)
[ "$(printf '%s\n' "$FOURTH" | field version)" = 2026.12.1 ]
[ "$(printf '%s\n' "$FOURTH" | field build_number)" = 219 ]
export GITHUB_RUN_ID=1005 FIXTURE_TIME=2026-11-30T23:59:59Z
reject allocate preview
export FIXTURE_TIME=2026-12-01T00:00:00Z
reject env GITHUB_EVENT_NAME=push bash scripts/release/allocate.sh stable
reject env GITHUB_EVENT_NAME=pull_request bash scripts/release/allocate.sh preview
reject env GITHUB_REF=refs/heads/feature bash scripts/release/allocate.sh preview
reject env GITHUB_SHA=0494623756ecff3f218298bab4918a96093a2371 bash scripts/release/allocate.sh preview
git tag openhoot-build-220
reject allocate preview
git tag -d openhoot-build-220 >/dev/null
jq -n --arg commit "$GITHUB_SHA" '{schema:2, version:"2026.12.9", build_number:"220", channel:"stable",
  commit:$commit, run_id:"999", created_at:"2026-12-01T00:00:00Z", tag:"v2026.12.9", trigger:"merge"}' |
  git tag -a openhoot-build-220 "$GITHUB_SHA" -F -
reject allocate preview
grep -q 'Invalid reservation: openhoot-build-220' "$WORK/errors"
git tag -d openhoot-build-220 >/dev/null
# Transitional legacy publications may exceed the checked-in migration floor.
git tag preview-999-0494623756ec
LAST=$(allocate preview)
[ "$(printf '%s\n' "$LAST" | field build_number)" = 1000 ]
[ "$(printf '%s\n' "$LAST" | field version)" = 2026.12.2 ]
# A merge to main reserves a preview recorded as such; its rerun must stay a merge.
export GITHUB_EVENT_NAME=push GITHUB_RUN_ID=1006
MERGE=$(allocate preview)
[ "$(printf '%s\n' "$MERGE" | field build_number)" = 1001 ]
[ "$(printf '%s\n' "$MERGE" | field trigger)" = merge ]
[ "$(allocate preview)" = "$MERGE" ]
reject env GITHUB_EVENT_NAME=workflow_dispatch bash scripts/release/allocate.sh preview
grep -q 'does not match source/channel' "$WORK/errors"
# A dispatch on that preview's reservation promotes exactly its source to stable.
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/tags/openhoot-build-1001 GITHUB_RUN_ID=1007
reject allocate preview
grep -q 'promoted to stable' "$WORK/errors"
# Each job's checkout rewrites the reservation; reserving, signing and a rerun take it back from origin.
checkout_reservation
PROMOTED=$(allocate stable)
[ "$(git cat-file -t openhoot-build-1001)" = tag ]
checkout_reservation
(source scripts/release/metadata.sh && require_release_source) 2>"$WORK/errors"
checkout_reservation
[ "$(allocate stable)" = "$PROMOTED" ]
[ "$(printf '%s\n' "$PROMOTED" | field build_number)" = 1002 ]
[ "$(printf '%s\n' "$PROMOTED" | field tag)" = v2026.12.4 ]
[ "$(printf '%s\n' "$PROMOTED" | field trigger)" = promotion ]
[ "$(git for-each-ref --format='%(contents)' refs/tags/openhoot-build-1002 | jq -r .promoted_from)" = openhoot-build-1001 ]
export GITHUB_RUN_ID=1008
reject env GITHUB_REF=refs/tags/openhoot-build-219 bash scripts/release/allocate.sh stable
grep -q 'Only a preview reservation' "$WORK/errors"
reject env GITHUB_REF=refs/tags/openhoot-build-9999 bash scripts/release/allocate.sh stable
grep -q 'Could not fetch reservation openhoot-build-9999' "$WORK/errors"
# Main moved on: the reservation tag no longer names the checked-out source.
printf 'next\n' > next.txt
git add next.txt
git commit -qm 'Next main commit'
git push -q origin main
reject env GITHUB_SHA="$(git rev-parse HEAD)" bash scripts/release/allocate.sh stable
grep -q 'Only a preview reservation of this source' "$WORK/errors"
# Preview and stable may reserve at once: a stable run pushes the same build number first, so the
# preview's push is rejected and it refetches and takes the next number instead of failing.
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA GITHUB_REF=refs/heads/main GITHUB_RUN_ID=1009
REAL_GIT=$(command -v git)
export REAL_GIT RACE_DONE="$WORK/raced" RACE_CLONE="$WORK/competitor"
git clone -q "$WORK/remote.git" "$RACE_CLONE"
git -C "$RACE_CLONE" config tag.gpgsign false
cat > "$WORK/bin/git" <<'SHIM'
#!/bin/bash
if [ "$1:$2" = push:origin ] && [[ "${3:-}" == refs/tags/openhoot-build-* ]] && [ ! -e "$RACE_DONE" ]; then
  touch "$RACE_DONE"
  (cd "$RACE_CLONE" && GITHUB_RUN_ID=1010 bash scripts/release/allocate.sh stable >"$RACE_DONE")
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$WORK/bin/git"
RACED=$(allocate preview)
rm "$WORK/bin/git"
grep -q 'Build 1003 exists remotely' "$WORK/errors"
[ "$(field build_number < "$RACE_DONE")" = 1003 ] && [ "$(field version < "$RACE_DONE")" = 2026.12.5 ]
[ "$(printf '%s\n' "$RACED" | field build_number)" = 1004 ]
[ "$(printf '%s\n' "$RACED" | field version)" = 2026.12.6 ]
[ "$(git ls-remote origin refs/tags/openhoot-build-1003 refs/tags/openhoot-build-1004 | wc -l | tr -d ' ')" = 2 ]
[ "$(allocate preview)" = "$RACED" ]
# A push that landed but reported an error recovers this run's own reservation.
export GITHUB_RUN_ID=1011
cat > "$WORK/bin/git" <<'SHIM'
#!/bin/bash
if [ "$1:$2" = push:origin ] && [[ "${3:-}" == refs/tags/openhoot-build-* ]]; then
  "$REAL_GIT" "$@"
  echo 'fatal: the remote end hung up unexpectedly' >&2
  exit 128
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$WORK/bin/git"
LANDED=$(allocate preview)
[ "$(printf '%s\n' "$LANDED" | field build_number)" = 1005 ]
grep -q 'Build 1005 exists remotely' "$WORK/errors"
# Any other push failure is reported as such at once instead of retried as a collision.
export GITHUB_RUN_ID=1012
cat > "$WORK/bin/git" <<'SHIM'
#!/bin/bash
if [ "$1:$2" = push:origin ] && [[ "${3:-}" == refs/tags/openhoot-build-* ]]; then
  echo 'remote: Permission to push tags denied' >&2
  exit 1
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$WORK/bin/git"
reject allocate preview
rm "$WORK/bin/git"
grep -q 'Could not push reservation openhoot-build-1006' "$WORK/errors"
if grep -q 'exists remotely' "$WORK/errors"; then echo 'Push failure retried as a collision' >&2; exit 1; fi
[ -z "$(git tag --list openhoot-build-1006)" ] && [ -z "$(git ls-remote origin refs/tags/openhoot-build-1006)" ]
# Five lost races: each push follows RACE_PLAN, where "compete" lets another run take the number first
# and "land" pushes but reports an error. After the fifth push one more refetch decides the outcome.
export RACE_COUNT="$WORK/race-count" RACE_RUN="$WORK/race-run"
printf '1100\n' > "$RACE_RUN"
cat > "$WORK/bin/git" <<'SHIM'
#!/bin/bash
if [ -z "${RACE_INNER:-}" ] && [ "$1:$2" = push:origin ] && [[ "${3:-}" == refs/tags/openhoot-build-* ]]; then
  count=$(($(cat "$RACE_COUNT" 2>/dev/null || echo 0) + 1)); printf '%s\n' "$count" > "$RACE_COUNT"
  plan=($RACE_PLAN)
  if [ "${plan[$((count - 1))]}" = compete ]; then
    run=$(($(cat "$RACE_RUN") + 1)); printf '%s\n' "$run" > "$RACE_RUN"
    (cd "$RACE_CLONE" && RACE_INNER=1 GITHUB_RUN_ID=$run bash scripts/release/allocate.sh stable >/dev/null)
    exec "$REAL_GIT" "$@"
  fi
  "$REAL_GIT" "$@"
  echo 'fatal: the remote end hung up unexpectedly' >&2
  exit 128
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$WORK/bin/git"
printf '#!/bin/bash\n' > "$WORK/bin/sleep"; chmod +x "$WORK/bin/sleep"
export GITHUB_RUN_ID=1013 RACE_PLAN='compete compete compete compete land'
FIFTH=$(allocate preview)
[ "$(printf '%s\n' "$FIFTH" | field build_number)" = 1010 ]
[ "$(grep -c 'exists remotely' "$WORK/errors")" = 5 ]
rm "$RACE_COUNT"
export GITHUB_RUN_ID=1014 RACE_PLAN='compete compete compete compete compete'
reject allocate preview
grep -q 'taken concurrently five times' "$WORK/errors"
diff <(git ls-remote origin "refs/tags/openhoot-build-*" | sed -n "s|.*refs/tags/\(openhoot-build-[0-9]*\)$|\1|p" | sort) <(git tag --list "openhoot-build-*" | sort) >&2
rm "$WORK/bin/git" "$WORK/bin/sleep"
echo 'Release allocation: durable retries, per-channel order, concurrent reservations, merge and promotion triggers, cleanup, rollover and trust boundaries passed'
