#!/bin/bash
# Offline update-feed contracts: mocks never sign with a real key or contact the update host.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.sh
source tests/release-sparkle-fixture.sh
unset OPENHOOT_VERIFY_ONLY
WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-update-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
TEST=$WORK
assert_fails() { if ( "$@" ) > "$TEST/failure" 2>&1; then fail 'Expected rejection'; fi; }
BASE=https://updates.example.test/openhoot
PREVIEW_FEED="$BASE/macos/arm64/appcast-preview.xml"
STABLE_FEED="$BASE/macos/arm64/appcast.xml"
FIXTURE_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
FIXTURE_SIGNATURE=$(printf 'A%.0s' $(seq 1 86))==
SIGN_UPDATE="$TEST/sign_update"
printf '#!/bin/bash\n' > "$SIGN_UPDATE"; chmod +x "$SIGN_UPDATE"
printf archive-fixture > "$TEST/openhoot-macos-arm64.zip"
printf disk-image-fixture > "$TEST/openhoot-macos-arm64.dmg"
printf previous-archive > "$TEST/old.zip"
PREVIOUS_OBJECT="openhoot-macos-arm64-170-$(hash "$TEST/old.zip" | cut -c 1-12).zip"

# appcast: the signed App's own metadata, a verified signature and an immutable object name.
command_capture() {
  printf '%s\n' "$*" >> "$TEST/appcast-calls"
  case "$1" in
    ditto)
      local plist="${!#}/OpenHoot.app/Contents/Info.plist" version=${FIXTURE_BUILD:-171}
      local identifier=ai.adastralab.openhoot.preview feed=$PREVIEW_FEED
      if [ "${FIXTURE_ENVIRONMENT:-preview}" = production ]; then identifier=ai.adastralab.openhoot; feed=$STABLE_FEED; fi
      if [ "${!#}" = "$WORK/previous" ]; then
        version=${PREVIOUS_BUILD:-170}
        identifier=${PREVIOUS_IDENTIFIER:-$identifier}
      fi
      mkdir -p "$(dirname "$plist")"; plutil -create xml1 "$plist"
      plutil -insert CFBundleShortVersionString -string 0.1.0 "$plist"
      plutil -insert CFBundleVersion -string "$version" "$plist"
      plutil -insert LSMinimumSystemVersion -string 15.0 "$plist"
      plutil -insert CFBundleIdentifier -string "$identifier" "$plist"
      plutil -insert OpenHootEnvironment -string "${FIXTURE_ENVIRONMENT:-preview}" "$plist"
      if [ "${!#}" = "$WORK/previous" ]; then
        if [ "${PREVIOUS_OFFLINE:-false}" = false ]; then
          plutil -insert SUFeedURL -string "${LEGACY_FEED:-$feed}" "$plist"
          plutil -insert SUPublicEDKey -string "${PREVIOUS_KEY:-$FIXTURE_KEY}" "$plist"
        fi
      else
        sparkle_fixture "${!#}/OpenHoot.app"
        if [ "${FIXTURE_XPC:-false}" = true ]; then
          mkdir -p "${!#}/OpenHoot.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
        fi
        if [ "${FIXTURE_OFFLINE:-false}" = false ]; then
          plutil -insert SUFeedURL -string "${FIXTURE_FEED:-$feed}" "$plist"
          plutil -insert SUPublicEDKey -string "${FIXTURE_PUBLIC_KEY:-$FIXTURE_KEY}" "$plist"
          plutil -insert SUEnableAutomaticChecks -bool "${FIXTURE_CHECKS:-true}" "$plist"
          plutil -insert SUAutomaticallyUpdate -bool "${FIXTURE_DOWNLOAD:-true}" "$plist"
          plutil -insert SUScheduledCheckInterval -integer "${FIXTURE_INTERVAL:-86400}" "$plist"
          plutil -insert SUEnableSystemProfiling -bool "${FIXTURE_PROFILE:-false}" "$plist"
          plutil -insert SUSendProfileInfo -bool false "$plist"
        fi
      fi ;;
    "$SIGN_UPDATE")
      [ -s "$3" ] && [ "$(stat -f %Lp "$3")" = 600 ] || return 9
      echo "$FIXTURE_SIGNATURE" ;;
    swift) [ "${FIXTURE_MISMATCH:-false}" = false ] && [ "${!#}" != "$WORK/${BAD_SIGNATURE:-none}" ] ;;
    curl)
      case "${!#}" in
        "$PREVIEW_FEED"|"$STABLE_FEED")
          if [ -f "$TEST/live.xml" ]; then cp "$TEST/live.xml" "$WORK/previous.xml"; printf 200
          else printf 404; fi ;;
        "$BASE/macos/arm64/$PREVIOUS_OBJECT") cp "$TEST/old.zip" "$WORK/previous.zip" ;;
        *) fail 'Unexpected update download' ;;
      esac ;;
    "$BINARY_DELTA")
      case "$2" in
        create) printf '%s' "${PATCH_DATA:-patch}" > "${!#}" ;;
        apply) [ "${PATCH_FAILURE:-false}" = false ] ;;
      esac ;;
    codesign|diff) [ "$1" != "${FAIL_CHECK:-none}" ] ;;
    *) fail "Unexpected tool $1" ;;
  esac
}
fresh() { rm -rf "$TEST/update" "$WORK/update-app"; }
FIXTURE_PRIVATE_KEY=$(printf 'openhoot-update-test-%s' "$$" | base64)
export OPENHOOT_RELEASE_CHANNEL=preview OPENHOOT_UPDATE_BASE_URL="$BASE/" OPENHOOT_SPARKLE_PUBLIC_KEY="$FIXTURE_KEY" OPENHOOT_SPARKLE_PRIVATE_KEY="$FIXTURE_PRIVATE_KEY"
fresh
appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update" > "$TEST/appcast-log"
OBJECT="openhoot-macos-arm64-171-$(hash "$TEST/openhoot-macos-arm64.zip" | cut -c 1-12).zip"
cmp -s "$TEST/update/$OBJECT" "$TEST/openhoot-macos-arm64.zip" || fail 'Archive not staged under its object name'
cmp -s "$TEST/update/openhoot-macos-arm64.dmg" "$TEST/openhoot-macos-arm64.dmg" || fail 'DMG not staged beside the feed'
FEED="$TEST/update/appcast-preview.xml"
grep -qx '<title>OpenHoot</title>' "$FEED"
grep -qx '<title>OpenHoot 0.1.0 (171)</title>' "$FEED"
grep -qx '<sparkle:version>171</sparkle:version>' "$FEED"
grep -qx '<sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>' "$FEED"
grep -qx '<sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>' "$FEED"
grep -qF "<enclosure url=\"$BASE/macos/arm64/$OBJECT\" length=\"15\" type=\"application/octet-stream\" sparkle:edSignature=\"$FIXTURE_SIGNATURE\"/>" "$FEED" || fail 'Enclosure'
xmllint --noout "$FEED" || fail 'Appcast is not well-formed XML'
! grep -q 'sparkle:deltas' "$FEED" || fail 'First release cannot have a patch'
[ ! -e "$WORK/update-signing.key" ] || fail 'Private key file retained'
! grep -qF "$FIXTURE_PRIVATE_KEY" "$TEST/appcast-calls" "$TEST/appcast-log" || fail 'Private key appeared in arguments or logs'
assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'refusing to overwrite' "$TEST/failure" || fail 'Overwrote update output'
fresh; FIXTURE_ENVIRONMENT=production assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'different release channel' "$TEST/failure" || fail 'Wrong distribution channel accepted'
fresh; OPENHOOT_SPARKLE_PUBLIC_KEY='' assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'release public key' "$TEST/failure" || fail 'Missing key accepted'
fresh; FIXTURE_FEED="$STABLE_FEED" assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'does not match the update feed and key' "$TEST/failure"
fresh; FIXTURE_FEED="$BASE/macos/x64/appcast-preview.xml" assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'does not match the update feed and key' "$TEST/failure"
fresh; FIXTURE_PUBLIC_KEY=wrong assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'does not match the update feed and key' "$TEST/failure"
fresh; FIXTURE_XPC=true assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'Unexpected Sparkle XPC services' "$TEST/failure"
reject_invalid_policy() {
  fresh
  assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
  grep -q 'Unexpected update policy' "$TEST/failure" || fail 'Invalid update policy accepted'
}
FIXTURE_CHECKS=false reject_invalid_policy
FIXTURE_DOWNLOAD=false reject_invalid_policy
FIXTURE_INTERVAL=0 reject_invalid_policy
FIXTURE_PROFILE=true reject_invalid_policy
fresh; FIXTURE_OFFLINE=true assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
fresh; OPENHOOT_VERIFY_ONLY=true assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
fresh; OPENHOOT_VERIFY_ONLY=true FIXTURE_OFFLINE=true OPENHOOT_SPARKLE_FULL_ONLY=true appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update" >/dev/null
fresh; FIXTURE_MISMATCH=true assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'does not match the release public key' "$TEST/failure" || fail 'Mismatched key accepted'
fresh; OPENHOOT_SPARKLE_PRIVATE_KEY='' assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
fresh; OPENHOOT_UPDATE_BASE_URL=http://updates.example.test assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
fresh; assert_fails appcast "$TEST/openhoot-macos-universal.zip" "$TEST/update"
mv "$TEST/openhoot-macos-arm64.dmg" "$TEST/held.dmg"
fresh; assert_fails appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update"
grep -q 'signed DMG is missing' "$TEST/failure" || fail 'Feed staged without its DMG'
mv "$TEST/held.dmg" "$TEST/openhoot-macos-arm64.dmg"
echo 'PASS appcast signs, verifies and names the distribution archive, and stages its DMG'

# A live feed may itself contain a delta. Only the full signed ZIP can seed the next patch.
cat > "$TEST/live.xml" <<XML
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:version>170</sparkle:version>
<enclosure url="$BASE/macos/arm64/$PREVIOUS_OBJECT" sparkle:edSignature="$FIXTURE_SIGNATURE"/>
<sparkle:deltas><enclosure url="$BASE/macos/arm64/older.delta" sparkle:deltaFrom="169"/></sparkle:deltas>
</item></channel></rss>
XML
stage_update() { fresh; rm -rf "$WORK/previous"; appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update" >/dev/null; }
sed -i.bak 's/openhoot-macos-/other-macos-/' "$TEST/live.xml"
stage_update
grep -qF "$BASE/macos/arm64/$OBJECT" "$FEED"
! grep -q 'sparkle:delta' "$FEED" || fail 'Offered a patch across the app rename'
sed -i.bak2 's|macos/arm64|macos/x64|' "$TEST/live.xml"
assert_fails stage_update
grep -q 'Unexpected previous archive URL' "$TEST/failure"
mv "$TEST/live.xml.bak" "$TEST/live.xml"
stage_update
DELTA="openhoot-macos-arm64-170-171-$(hash "$WORK/update.delta" | cut -c 1-12).delta"
[ "$(xmllint --xpath 'string(/rss/channel/item/enclosure/@url)' "$FEED")" = "$BASE/macos/arm64/$OBJECT" ] || fail 'Lost full ZIP'
[ "$(xmllint --xpath 'string(//enclosure[1]/@url)' "$FEED")" = "$BASE/macos/arm64/$OBJECT" ] || fail 'Website must find ZIP first'
grep -qF "<enclosure url=\"$BASE/macos/arm64/$DELTA\" length=\"5\" type=\"application/octet-stream\" sparkle:deltaFrom=\"170\" sparkle:edSignature=\"$FIXTURE_SIGNATURE\"/>" "$FEED"
grep -qF -- "-p $WORK/update.delta" "$TEST/appcast-calls" || fail 'Unsigned delta'
[ ! -e "$WORK/update-signing.key" ] || fail 'Delta signing key retained'
mv "$TEST/update" "$TEST/with-delta"
PATCH_DATA=archive-fixture stage_update
! grep -q 'sparkle:deltas' "$FEED" || fail 'Offered a patch as large as the ZIP'
FIXTURE_BUILD=170 stage_update
! grep -q 'sparkle:deltas' "$FEED" || fail 'Offered a patch from the same build'
sed -i.bak 's|macos/arm64|macos/x64|g' "$TEST/live.xml"
assert_fails stage_update
grep -q 'Unexpected previous archive URL' "$TEST/failure"
mv "$TEST/live.xml.bak" "$TEST/live.xml"
rm -f "$TEST/appcast-calls"
OPENHOOT_SPARKLE_FULL_ONLY=false BAD_SIGNATURE=previous.zip assert_fails stage_update
grep -q 'Previous archive signature mismatch' "$TEST/failure"
! grep -qF "ditto -x -k $WORK/previous.zip" "$TEST/appcast-calls" || fail 'Unpacked an unverified previous build'
PREVIOUS_BUILD=169 assert_fails stage_update
PATCH_FAILURE=true assert_fails stage_update
FAIL_CHECK=codesign assert_fails stage_update
FAIL_CHECK='diff' assert_fails stage_update
BAD_SIGNATURE=update.delta assert_fails stage_update
grep -q 'does not match the release public key' "$TEST/failure"
LEGACY_FEED=https://other.example.test/macos/arm64/appcast-preview.xml assert_fails stage_update
grep -q 'Previous App does not match this feed' "$TEST/failure"
PREVIOUS_KEY=wrong assert_fails stage_update
grep -q 'Previous App does not match this feed' "$TEST/failure"
PREVIOUS_IDENTIFIER=ai.adastralab.openhoot PATCH_FAILURE=true stage_update
! grep -q 'sparkle:delta' "$FEED" || fail 'Offered a patch across bundle identities'
grep -qF "$BASE/macos/arm64/$OBJECT" "$FEED" || fail 'Missing full ZIP after an identity change'
PREVIOUS_OFFLINE=true stage_update
! grep -q 'sparkle:delta' "$FEED" || fail 'Offered a patch to an app without an updater'
grep -qF "$BASE/macos/arm64/$OBJECT" "$FEED" || fail 'Missing full ZIP after an offline release'
LEGACY_FEED="$PREVIEW_FEED" stage_update
echo 'PASS delta verifies its source, round trip, size and signature while retaining the full ZIP'

# A host transition applies once per architecture and only to the selected stable build.
FEED="$TEST/update/appcast.xml"
rm -f "$TEST/appcast-calls"
OPENHOOT_RELEASE_CHANNEL=stable FIXTURE_ENVIRONMENT=production OPENHOOT_STABLE_FULL_ONLY_FROM=170 BAD_SIGNATURE=previous.zip stage_update
! grep -qF "$PREVIOUS_OBJECT" "$TEST/appcast-calls" || fail 'Downloaded an archive tied to the retired feed'
! grep -q 'sparkle:delta' "$FEED" || fail 'Offered a patch across a host change'
grep -qF "$BASE/macos/arm64/$OBJECT" "$FEED"
grep -qF "sparkle:edSignature=\"$FIXTURE_SIGNATURE\"" "$FEED"
OPENHOOT_RELEASE_CHANNEL=stable FIXTURE_ENVIRONMENT=production OPENHOOT_STABLE_FULL_ONLY_FROM=170 FIXTURE_MISMATCH=true assert_fails stage_update
grep -q 'does not match the release public key' "$TEST/failure"
OPENHOOT_RELEASE_CHANNEL=stable FIXTURE_ENVIRONMENT=production OPENHOOT_STABLE_FULL_ONLY_FROM=169 stage_update
grep -qF 'sparkle:deltaFrom="170"' "$FEED"
FEED="$TEST/update/appcast-preview.xml"
OPENHOOT_STABLE_FULL_ONLY_FROM=170 stage_update
grep -qF 'sparkle:deltaFrom="170"' "$FEED"
echo 'PASS the stable feed transition keeps ZIP verification and leaves other builds eligible for patches'

# Key rotation can skip the old archive, but must still authenticate the new ZIP.
rm -f "$TEST/appcast-calls"
OPENHOOT_SPARKLE_FULL_ONLY=true BAD_SIGNATURE=previous.zip stage_update
! grep -q '^curl ' "$TEST/appcast-calls" || fail 'Full-only signing contacted the old feed'
! grep -q 'sparkle:delta' "$FEED" || fail 'Full-only release offered a patch'
grep -qF "sparkle:edSignature=\"$FIXTURE_SIGNATURE\"" "$FEED" || fail 'Full-only ZIP is missing its signature'
cmp "$TEST/update/$OBJECT" "$TEST/openhoot-macos-arm64.zip"
cmp "$TEST/update/openhoot-macos-arm64.dmg" "$TEST/openhoot-macos-arm64.dmg"
OPENHOOT_SPARKLE_FULL_ONLY=true FIXTURE_MISMATCH=true assert_fails stage_update
grep -q 'does not match the release public key' "$TEST/failure" || fail 'Full-only release accepted a mismatched key'
OPENHOOT_SPARKLE_FULL_ONLY=invalid assert_fails stage_update
grep -q 'OPENHOOT_SPARKLE_FULL_ONLY' "$TEST/failure"
rm -f "$TEST/live.xml"
echo 'PASS full-only key rotation skips the old archive and still verifies the new ZIP'

# publish_update: archive before feed, public read-back, and a live feed that never moves backwards.
fresh; appcast "$TEST/openhoot-macos-arm64.zip" "$TEST/update" >/dev/null
export OPENHOOT_R2_ACCESS_KEY_ID=AccessFixture1 OPENHOOT_R2_SECRET_ACCESS_KEY=SecretFixture2
export OPENHOOT_R2_ENDPOINT=https://account.r2.example.test OPENHOOT_R2_BUCKET=openhoot-updates
command_capture() {
  local arg previous='' output='' upload='' url
  for arg in "$@"; do
    case "$previous" in -o) output=$arg ;; --upload-file) upload=$arg ;; --config) cp "$arg" "$TEST/seen-config" ;; esac
    previous=$arg; url=$arg
  done
  printf '%s\n' "$*" >> "$TEST/publish-calls"
  if [ -n "$upload" ]; then
    mkdir -p "$(dirname "$TEST/bucket/${url#"$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/"}")"
    cp "$upload" "$TEST/bucket/${url#"$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/"}"
  elif [[ "$*" == *'%{http_code}'* ]]; then
    case "${LIVE:-404}" in
      404|500) printf missing > "$output"; printf '%s' "${LIVE:-404}" ;;
      *) printf '<sparkle:version>%s</sparkle:version>\n<enclosure url="%s/macos/arm64/%s"/>\n' \
           "$LIVE" "$BASE" "${LIVE_OBJECT:-$OBJECT}" > "$output"; printf 200 ;;
    esac
  else
    if [ "${CORRUPT_PUBLIC:-false}" = true ] || [[ "$url" == *"/${CORRUPT_OBJECT:-none}" ]]; then
      printf corrupted > "$output"; return
    fi
    cp "$TEST/bucket/${url#"$BASE/"}" "$output"
  fi
}
OPENHOOT_RELEASE_CHANNEL=stable assert_fails publish_update "$TEST/update"
grep -q 'Missing appcast.xml' "$TEST/failure" || fail 'Preview published to the stable feed'
publish_update "$TEST/update" > "$TEST/publish-log"
! grep -qF "$STABLE_FEED" "$TEST/publish-calls" || fail 'Contacted the legacy preview feed'
grep -n 'upload-file' "$TEST/publish-calls" | sed -E 's/.* ([^ ]+)$/\1/' > "$TEST/upload-order"
printf '%s\n' "$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/macos/arm64/$OBJECT" "$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/macos/arm64/openhoot-macos-arm64.dmg" \
  "$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/macos/arm64/appcast-preview.xml" | cmp -s - "$TEST/upload-order" || fail 'Feed must follow its archive and DMG'
cmp -s "$TEST/bucket/macos/arm64/appcast-preview.xml" "$FEED" || fail 'Feed not uploaded'
cmp -s "$TEST/bucket/macos/arm64/openhoot-macos-arm64.dmg" "$TEST/openhoot-macos-arm64.dmg" || fail 'DMG not uploaded to its fixed address'
grep 'appcast-preview.xml$' "$TEST/publish-calls" | grep -q 'Cache-Control: no-cache' || fail 'Feed may be cached'
grep 'openhoot-macos-arm64.dmg$' "$TEST/publish-calls" | grep 'Content-Type: application/x-apple-diskimage' | grep -q 'Cache-Control: no-cache' ||
  fail 'The fixed DMG address may serve a stale copy'
grep -q 'Cache-Control: public, max-age=31536000, immutable' "$TEST/publish-calls" || fail 'Archive cache policy'
grep -q "x-amz-content-sha256: $(hash "$TEST/update/$OBJECT")" "$TEST/publish-calls" || fail 'Payload hash not signed'
grep -qx 'user = "AccessFixture1:SecretFixture2"' "$TEST/seen-config" || fail 'Credentials not passed by config file'
! grep -q 'SecretFixture2' "$TEST/publish-calls" "$TEST/publish-log" || fail 'Secret appeared in arguments or logs'
[ ! -e "$WORK/r2.curl" ] || fail 'Credential config retained'
for LIVE in 171 200; do
  rm -f "$TEST/publish-calls"
  publish_update "$TEST/update" > "$TEST/publish-log"
  grep -q "already serves build $LIVE" "$TEST/publish-log" && ! grep -q upload-file "$TEST/publish-calls" || fail "Feed moved back from $LIVE"
done
LIVE=171 LIVE_OBJECT=previous-macos-arm64-171-abcdef012345.zip assert_fails publish_update "$TEST/update"
grep -q 'already belongs to a different archive' "$TEST/failure" || fail 'Reused the live build number'
! grep -q upload-file "$TEST/publish-calls" || fail 'Overwrote a conflicting build'
LIVE=500 assert_fails publish_update "$TEST/update"
grep -q 'HTTP 500' "$TEST/failure" || fail 'Unreadable live feed ignored'
LIVE=170 CORRUPT_PUBLIC=true assert_fails publish_update "$TEST/update"
grep -q 'differs from the upload' "$TEST/failure" || fail 'Public copy not verified'
mv "$TEST/update/openhoot-macos-arm64.dmg" "$TEST/held.dmg"
LIVE=170 assert_fails publish_update "$TEST/update"
grep -q 'Installer DMG is missing' "$TEST/failure" || fail 'Feed published without its DMG'
mv "$TEST/held.dmg" "$TEST/update/openhoot-macos-arm64.dmg"
OPENHOOT_R2_SECRET_ACCESS_KEY='' assert_fails publish_update "$TEST/update"
grep -q 'OPENHOOT_R2_SECRET_ACCESS_KEY is required' "$TEST/failure"
OPENHOOT_R2_SECRET_ACCESS_KEY='quote"injection' assert_fails publish_update "$TEST/update"
OPENHOOT_UPDATE_BASE_URL=https://other.example.test assert_fails publish_update "$TEST/update"
grep -q 'does not belong to this update host' "$TEST/failure" || fail 'Foreign appcast published'
echo 'PASS publish uploads archive and DMG before feed, verifies public copies and never moves either back'

rm -f "$TEST/publish-calls"
LIVE=170 publish_update "$TEST/with-delta" >/dev/null
grep 'upload-file' "$TEST/publish-calls" | sed -E 's|.*/||' > "$TEST/upload-order"
printf '%s\n' "$OBJECT" "$DELTA" openhoot-macos-arm64.dmg appcast-preview.xml | cmp -s - "$TEST/upload-order" || fail 'Delta upload order'
cmp "$TEST/bucket/macos/arm64/$DELTA" "$TEST/with-delta/$DELTA"
rm -f "$TEST/publish-calls"
LIVE=170 CORRUPT_OBJECT="$DELTA" assert_fails publish_update "$TEST/with-delta"
grep -q 'differs from the upload' "$TEST/failure"
! grep -q 'upload-file .*appcast-preview.xml' "$TEST/publish-calls" || fail 'Published a broken delta'
printf changed > "$TEST/with-delta/$DELTA"
assert_fails publish_update "$TEST/with-delta"
grep -q 'Delta does not match' "$TEST/failure"
rm "$TEST/with-delta/$DELTA"
assert_fails publish_update "$TEST/with-delta"
grep -q 'delta is missing' "$TEST/failure"
echo 'PASS publish verifies patches before advancing the live feed'

# update_host: preview releases read the dev host, stable the prod host, and neither borrows the other's.
DEV_BASE=https://updates-dev.example.test
PROD_BASE=https://updates.example.test
unset OPENHOOT_SPARKLE_PUBLIC_KEY
export GITHUB_EVENT_NAME=workflow_dispatch
hosts() {
  OPENHOOT_UPDATE_DEV_BASE_URL=${DEV:-} OPENHOOT_R2_DEV_BUCKET=${DEV_BUCKET:-openhoot-updates-dev} \
    OPENHOOT_UPDATE_PROD_BASE_URL=${PROD:-} OPENHOOT_R2_PROD_BUCKET=${PROD_BUCKET:-openhoot-updates-prod} update_host "$1"
}
[ "$(DEV=$DEV_BASE/ PROD=$PROD_BASE hosts preview)" = "$(printf 'OPENHOOT_UPDATE_BASE_URL=%s\nOPENHOOT_R2_BUCKET=openhoot-updates-dev' "$DEV_BASE")" ] || fail 'Preview must use the dev host'
[ "$(DEV=$DEV_BASE PROD=$PROD_BASE hosts stable)" = "$(printf 'OPENHOOT_UPDATE_BASE_URL=%s\nOPENHOOT_R2_BUCKET=openhoot-updates-prod' "$PROD_BASE")" ] || fail 'Stable must use the prod host'
[ -z "$(DEV=$DEV_BASE hosts stable 2>/dev/null)" ] || fail 'Stable fell back to the dev host'
[ -z "$(PROD=$PROD_BASE hosts preview 2>/dev/null)" ] || fail 'Preview fell back to the prod host'
GITHUB_EVENT_NAME=push PROD=$PROD_BASE assert_fails hosts preview
grep -q 'Merge previews require OPENHOOT_UPDATE_DEV_BASE_URL' "$TEST/failure"
DEV=$DEV_BASE OPENHOOT_SPARKLE_PUBLIC_KEY="$FIXTURE_KEY" hosts preview | grep -qx "OPENHOOT_SPARKLE_PUBLIC_KEY=$FIXTURE_KEY"
DEV=$DEV_BASE OPENHOOT_SPARKLE_PUBLIC_KEY=invalid assert_fails hosts preview
grep -q 'invalid release public key' "$TEST/failure"
DEV=http://updates-dev.example.test assert_fails hosts preview
DEV=$DEV_BASE DEV_BUCKET=Bad_Bucket assert_fails hosts preview
grep -q 'needs its R2 bucket name' "$TEST/failure" || fail 'Missing bucket accepted'
assert_fails hosts nightly
[ "$(OPENHOOT_UPDATE_PROD_BASE_URL=$PROD_BASE OPENHOOT_R2_PROD_BUCKET=openhoot-updates-prod bash scripts/release.sh update-host stable)" = "$(printf 'OPENHOOT_UPDATE_BASE_URL=%s\nOPENHOOT_R2_BUCKET=openhoot-updates-prod' "$PROD_BASE")" ] || fail 'release.sh update-host'
# The public key travels with a host only, so a channel without one still signs, just without a feed.
CHANNEL_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
[ -z "$(PROD=$PROD_BASE OPENHOOT_SPARKLE_PUBLIC_KEY=$CHANNEL_KEY hosts preview 2>/dev/null)" ] || fail 'Unconfigured channel exported the public key'
[ "$(PROD=$PROD_BASE OPENHOOT_SPARKLE_PUBLIC_KEY=$CHANNEL_KEY hosts stable | tail -n 1)" = "OPENHOOT_SPARKLE_PUBLIC_KEY=$CHANNEL_KEY" ] || fail 'Configured channel lost its public key'
echo 'PASS update hosts follow the release channel without cross-channel fallback'
