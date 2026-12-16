#!/bin/bash
source "$(dirname "$0")/release-fixture.sh"
export GH_REPO=example/openhoot GH_FIXTURE="$WORK"
mkdir assets
printf '[]\n' > "$WORK/releases.json"
: > "$WORK/gh.log"
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
set -euo pipefail
case "$1:$2" in
  api:--paginate)
    [ "${FAIL_NETWORK:-false}" != true ] || exit 1
    cat "$GH_FIXTURE/releases.json" ;;
  release:create|release:edit)
    printf '%s\n' "$@" >> "$GH_FIXTURE/gh.log"
    previous=
    for arg in "$@"; do
      [ "$previous" != --notes-file ] || cp "$arg" "$GH_FIXTURE/notes.md"
      previous=$arg
    done ;;
  release:view) printf 'https://example.invalid/release\n' ;;
  workflow:run) printf '%s\n' "$@" > "$GH_FIXTURE/dispatch.log" ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$WORK/bin/gh"
asset() {
  printf 'Synthetic %s archive\n' "$1" > "assets/openhoot-macos-$1"
  (cd assets && shasum -a 256 "openhoot-macos-$1" > "openhoot-macos-$1.sha256")
}
publish() { bash scripts/release/publish.sh "$1" assets >"$WORK/publish.log" 2>"$WORK/errors"; }
allocate preview >/dev/null
asset arm64.zip
reject publish 216
[ ! -s "$WORK/gh.log" ]
asset arm64.dmg
printf 'Tampered archive\n' >> assets/openhoot-macos-arm64.zip
reject publish 216
asset arm64.zip
cp assets/openhoot-macos-arm64.dmg.sha256 assets/openhoot-macos-arm64.zip.sha256
reject publish 216
asset arm64.zip
reject env FAIL_NETWORK=true bash scripts/release/publish.sh 216 assets
printf '[{"tag_name":"preview-2026.11.1","draft":true}]\n' > "$WORK/releases.json"
reject publish 216
[ ! -s "$WORK/gh.log" ]
printf '[]\n' > "$WORK/releases.json"
publish 216
grep -qx -- '--prerelease' "$WORK/gh.log"
grep -qx -- '--latest=false' "$WORK/gh.log"
[ "$(jq -r .build_number assets/release.json)" = 216 ]
[ "$(git ls-remote origin refs/tags/preview-2026.11.1 | cut -f1)" = "$GITHUB_SHA" ]
cp "$WORK/gh.log" "$WORK/published.log"
printf '[{"tag_name":"preview-2026.11.1","draft":false}]\n' > "$WORK/releases.json"
publish 216
cmp "$WORK/gh.log" "$WORK/published.log"
# Stable requires both architectures, and supersedes old run reservations.
export GITHUB_RUN_ID=1002
allocate stable >/dev/null
reject publish 216
printf '[]\n' > "$WORK/releases.json"
reject publish 217
asset x64.zip
asset x64.dmg
: > "$WORK/gh.log"
# Stable notes start from the previous stable, never from a preview release.
printf '[{"tag_name":"preview-2026.11.1","draft":false,"prerelease":true,"published_at":"2026-11-14T08:00:00Z"}]\n' > "$WORK/releases.json"
publish 217
grep -q '^- Synthetic release source' "$WORK/notes.md"
grep -qx -- '--latest' "$WORK/gh.log"
if grep -qx -- '--prerelease' "$WORK/gh.log"; then
  echo 'Stable release marked prerelease' >&2
  exit 1
fi
grep -qx "$PWD/assets/openhoot-macos-x64.zip" "$WORK/gh.log"
# Homebrew downloads these exact filenames from GitHub's latest stable release.
for arch in arm64 x64; do
  grep -Fxq "$PWD/assets/openhoot-macos-$arch.dmg" "$WORK/gh.log"
done
grep -Fq '[OpenHoot 2026.11.2 (stable), build 217]' "$GITHUB_STEP_SUMMARY"
# A newer stable does not block the older preview run; a newer preview does.
printf '[]\n' > "$WORK/releases.json"
export GITHUB_RUN_ID=1001
: > "$WORK/gh.log"
publish 216
grep -qx -- '--prerelease' "$WORK/gh.log"
export GITHUB_RUN_ID=1003
allocate preview >/dev/null
export GITHUB_RUN_ID=1001
reject publish 216
grep -q 'newer release on this channel' "$WORK/errors"
bash scripts/release/dispatch.sh preview
grep -qx 'channel=preview' "$WORK/dispatch.log"
grep -qx main "$WORK/dispatch.log"
reject bash scripts/release/dispatch.sh stable 1.2.3
# A promoted stable publishes from a fresh checkout that rewrote its source reservation again.
export GITHUB_REF=refs/tags/openhoot-build-218 GITHUB_RUN_ID=1004
checkout_reservation
allocate stable >/dev/null
checkout_reservation
printf '[]\n' > "$WORK/releases.json"
: > "$WORK/gh.log"
publish 219
grep -qx -- '--latest' "$WORK/gh.log"
[ "$(jq -r '"\(.trigger) \(.promoted_from)"' assets/release.json)" = 'promotion openhoot-build-218' ]
echo 'Release publication: hashes, both architectures, immutable assets, drafts, per-channel order, notes, network errors, dispatch and promotion passed'
