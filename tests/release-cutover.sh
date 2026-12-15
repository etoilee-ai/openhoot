#!/bin/bash
# Model the last reservation made before GitHub closes the previous tag namespace.
source "$(dirname "$0")/release-fixture.sh"
export GH_REPO=example/openhoot FIXTURE_TIME=2026-10-31T09:00:00Z
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
set -eu
case "$*" in
  'api --paginate repos/example/openhoot/rulesets?per_page=100')
    printf '[{"id":1,"target":"tag","enforcement":"active"}]\n' ;;
  'api repos/example/openhoot/rulesets/1')
    cat "$RULE"
    # A final writer can win between the initial remote listing and the freeze.
    if [ -n "${FINAL_TAG:-}" ]; then git -C "$WRITER" push -q origin "refs/tags/$FINAL_TAG"; fi ;;
  'api repos/example/openhoot/releases/tags/v2026.10.4')
    cat "$RELEASE" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$WORK/bin/gh"
export RULE="$WORK/rule.json" RELEASE="$WORK/release.json"
for build in 215 216; do
  jq -n --arg sha "$GITHUB_SHA" --arg build "$build" --arg version "2026.10.$((build - 211))" \
    '{schema:2, version:$version, build_number:$build, commit:$sha, run_id:$build, created_at:"2026-10-31T08:00:00Z"}
      + (if $build == "215" then
           {channel:"stable", tag:("v" + $version), trigger:"promotion", promoted_from:"voice-build-214"}
         else {channel:"preview", tag:("preview-" + $version), trigger:"merge"} end)' |
    git tag -a "voice-build-$build" "$GITHUB_SHA" -F -
done
git push -q origin refs/tags/voice-build-215
cat > "$WORK/active.json" <<'JSON'
{"target":"tag","enforcement":"active","conditions":{"ref_name":{"include":["refs/tags/voice-build-*"],"exclude":[]}},
 "rules":[{"type":"creation"}]}
JSON
for edit in '.enforcement = "evaluate"' '.rules = [{"type":"deletion"}]' \
  '.conditions.ref_name.exclude = ["refs/tags/voice-build-216"]' '.bypass_actors = [{"actor_type":"Integration"}]' \
  '.conditions.ref_name.include = ["refs/tags/unrelated-*"]'; do
  jq "$edit" "$WORK/active.json" > "$RULE"
  reject allocate preview
  grep -q 'Block creation' "$WORK/errors"
done
[ -z "$(git ls-remote --refs origin 'refs/tags/openhoot-build-*')" ]
cp "$WORK/active.json" "$RULE"
git clone -q "$WORK/remote.git" "$WORK/runner"
export FINAL_TAG=voice-build-216
export WRITER="$WORK/repo"
cd "$WORK/runner" || exit 1
FIRST=$(allocate preview)
unset FINAL_TAG
[ "$(printf '%s\n' "$FIRST" | field build_number)" = 217 ]
[ "$(printf '%s\n' "$FIRST" | field version)" = 2026.10.6 ]
[ -z "$(git ls-remote --refs origin refs/tags/openhoot-build-216)" ]
[ "$(allocate preview)" = "$FIRST" ]
# An old publish-only retry can still mark 215 latest, even with a newer preview and a creation block.
export GITHUB_RUN_ID=1002
for state in absent draft prerelease; do
  if [ "$state" != absent ]; then
    jq -n --arg state "$state" '{tag_name:"v2026.10.4",draft:($state=="draft"),prerelease:($state=="prerelease")}' > "$RELEASE"
  fi
  reject allocate stable
  grep -q 'v2026.10.4' "$WORK/errors"
  [ -z "$(git ls-remote --refs origin refs/tags/openhoot-build-218)" ]
done
# Only proceed after the full rerun window if the previous publisher never finished.
FIXTURE_TIME=2026-11-30T08:00:00Z reject allocate stable
grep -q 'v2026.10.4' "$WORK/errors"
git clone -q --bare "$WORK/remote.git" "$WORK/expired.git"
git clone -q "$WORK/expired.git" "$WORK/expired"
(cd "$WORK/expired" && FIXTURE_TIME=2026-11-30T08:00:01Z allocate stable >/dev/null)
printf '{"tag_name":"v2026.10.4","draft":false,"prerelease":false}\n' > "$RELEASE"
SECOND=$(allocate stable)
[ "$(printf '%s\n' "$SECOND" | field build_number)" = 218 ]
[ "$(printf '%s\n' "$SECOND" | field version)" = 2026.10.7 ]
# Once both channels have switched, reruns no longer depend on earlier release metadata.
unset GH_REPO
[ "$(allocate stable)" = "$SECOND" ]
reject env GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/tags/voice-build-216 bash scripts/release/allocate.sh stable
echo 'Release cutover: creation block, final counters, stable publication, retry expiry and promotion isolation passed'
