#!/bin/bash
# Offline distribution contracts: mocks never use a real identity or contact Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.sh
source tests/release-sparkle-fixture.sh
unset OPENHOOT_VERIFY_ONLY OPENHOOT_UPDATE_BASE_URL OPENHOOT_SPARKLE_PUBLIC_KEY OPENHOOT_RELEASE_CHANNEL
WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-release-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
STATE="$WORK/state"; KEYCHAIN="$STATE/release.keychain-db"
UUID_PATTERN='^[a-fA-F0-9]{8}-([a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$'
AUTH=(--keychain-profile fixture --keychain fixture)
assert_fails() { if ( "$@" ) > "$WORK/failure" 2>&1; then fail 'Expected rejection'; fi; }
json_new "$WORK/fixture.json"; json_set "$WORK/fixture.json" value 'spaces " and $literal'
[ "$(json_get "$WORK/fixture.json" value)" = 'spaces " and $literal' ] || fail 'JSON round trip'
# Actual command wrapper must suppress credential diagnostics and bound other diagnostics.
mkdir "$WORK/bin"
cat > "$WORK/bin/security" <<'MOCK'
#!/bin/bash
echo SECRET >&2
exit 7
MOCK
chmod +x "$WORK/bin/security"
PATH="$WORK/bin:$PATH"
assert_fails command_capture security import SECRET
! grep -q SECRET "$WORK/failure" || fail 'Credential diagnostic leaked'
# Function mocks exercise real notarization receipt transitions without Apple requests.
command_capture() {
  printf '%s\n' "$*" >> "$WORK/calls"
  case "$1:$2:$3" in
    xcrun:notarytool:submit) printf '{"id":"11111111-1111-1111-1111-111111111111"}' ;;
    xcrun:notarytool:log) [ "${NOTARY_LOG_FAILURE:-false}" != true ] || return 8 ;;
    xcrun:notarytool:wait) printf '{"status":"%s"}' "${NOTARY_STATUS:-Accepted}" ;;
  esac
}
printf fixture > "$WORK/archive.zip"
notarize "$WORK/archive.zip" "$WORK/accepted.json"
[ "$(json_get "$WORK/accepted.json" status)" = Accepted ] || fail 'Receipt not accepted'
assert_fails notarize "$WORK/archive.zip" "$WORK/accepted.json"
[ "$(grep -c 'notarytool submit' "$WORK/calls")" = 1 ] || fail 'Duplicate upload'
NOTARY_STATUS=Invalid
assert_fails notarize "$WORK/archive.zip" "$WORK/rejected.json"
[ "$(json_get "$WORK/rejected.json" status)" = Invalid ] || fail 'Rejection receipt lost'
NOTARY_LOG_FAILURE=true
assert_fails notarize "$WORK/archive.zip" "$WORK/rejected-without-log.json"
grep -q 'Notarization was not Accepted (Invalid)' "$WORK/failure"
grep -q 'log retrieval failed' "$WORK/failure"
[ "$(json_get "$WORK/rejected-without-log.json" status)" = Invalid ]
unset NOTARY_STATUS
assert_fails notarize "$WORK/archive.zip" "$WORK/accepted-without-log.json"
[ "$(json_get "$WORK/accepted-without-log.json" status)" = Accepted ]
unset NOTARY_LOG_FAILURE
# Wrong teams, timestamps and entitlements must fail closed.
command_capture() {
  case "$*" in
    *--entitlements*) printf '%s\n' "${ENTITLEMENTS:-}" ;;
    *--display*) printf 'TeamIdentifier=%s\nAuthority=Developer ID Application: Fixture\nTimestamp=%s\nflags=0x10000(runtime)\n' "${MOCK_TEAM:-F35A6WMBBN}" "${MOCK_TIMESTAMP:-today}" ;;
  esac
}
verify_signature fixture
MOCK_TEAM=wrong; assert_fails verify_signature fixture; unset MOCK_TEAM
MOCK_TIMESTAMP=none; assert_fails verify_signature fixture; unset MOCK_TIMESTAMP
verify_code fixture false
assert_fails verify_code fixture true
ENTITLEMENTS=$(cat packages/desktop/app/entitlements/app.plist)
verify_code fixture true
assert_fails verify_code fixture false
ENTITLEMENTS=${ENTITLEMENTS/<true\/>/<integer>1<\/integer>}
assert_fails verify_code fixture true
unset ENTITLEMENTS
# Setup rejects invalid inputs before touching keychains.
assert_fails setup
# Stapling retries a bounded number of times, then validates.
command_capture() {
  printf '%s\n' "$*" >> "$WORK/staples"
  if [ "$3" = staple ]; then
    local count
    count=$(grep -c 'stapler staple' "$WORK/staples")
    [ "$count" -ge 3 ]
  fi
}
sleep() { :; }
staple fixture
[ "$(grep -c 'stapler staple' "$WORK/staples")" = 3 ] || fail 'Staple retries'
grep -q 'stapler validate' "$WORK/staples" || fail 'Staple not validated'
# A dropped ticket request during validation retries too instead of failing an accepted release.
rm -f "$WORK/staples"
command_capture() {
  printf '%s\n' "$*" >> "$WORK/staples"
  [ "$3" != validate ] || [ "$(grep -c 'stapler validate' "$WORK/staples")" -ge 2 ]
}
staple fixture
[ "$(grep -c 'stapler validate' "$WORK/staples")" = 2 ] && [ "$(grep -c 'stapler staple' "$WORK/staples")" = 2 ] || fail 'Validation retry'
command_capture() { printf '%s\n' "$*" >> "$WORK/staples"; [ "$3" != validate ]; }
assert_fails staple fixture
grep -q 'Stapling failed' "$WORK/failure" || fail 'Validation failures must stay bounded'
echo 'PASS offline shell signing contracts'
# Complete setup/sign/cleanup flow with real filesystem products and mocked Apple commands.
OPENHOOT_APPLE_CERTIFICATE_P12_BASE64=$(printf fixture | base64)
OPENHOOT_APPLE_CERTIFICATE_PASSWORD='fixture secret'
OPENHOOT_APPLE_API_KEY_P8_BASE64=$(printf fixture | base64)
OPENHOOT_APPLE_API_KEY_ID=0123456789
OPENHOOT_APPLE_API_ISSUER=11111111-1111-1111-1111-111111111111
command_capture() {
  printf '%s\n' "$*" >> "$WORK/flow"
  local last arg previous='' identity=1111111111111111111111111111111111111111
  for arg in "$@"; do last=$arg; done
  case "$1:$2" in
    security:create-keychain) touch "$last" ;;
    security:list-keychains) [ "$#" != 4 ] || echo '    "/fixture/login keychain-db"' ;;
    security:find-identity) printf '1) %s "Developer ID Application: Fixture (F35A6WMBBN)"\n' "$identity" ;;
    security:delete-keychain) rm -f "$last" ;;
    ditto:-x)
      mkdir -p "$last/OpenHoot.app/Contents/MacOS" "$last/OpenHoot.app/Contents/Resources"
      if [ ! -d "$last/OpenHoot.app/Contents/Frameworks" ]; then sparkle_fixture "$last/OpenHoot.app"; fi
      plutil -create xml1 "$last/OpenHoot.app/Contents/Info.plist"
      plutil -insert OpenHootEnvironment -string preview "$last/OpenHoot.app/Contents/Info.plist"
      plutil -insert CFBundleIdentifier -string "${BUNDLE_ID_FIXTURE:-ai.adastralab.openhoot}" "$last/OpenHoot.app/Contents/Info.plist"
      printf '\317\372\355\376' > "$last/OpenHoot.app/Contents/MacOS/OpenHoot"
      for arg in Contents/MacOS/OpenHootCore Contents/MacOS/OpenHootPolish \
        Contents/MacOS/agent-desktop Contents/MacOS/agent-desktop-macos-helper ${EXTRA_EXECUTABLE:-}; do
        [ "$arg" != "${MISSING_EXECUTABLE:-}" ] || continue
        cp "$last/OpenHoot.app/Contents/MacOS/OpenHoot" "$last/OpenHoot.app/$arg"
      done
      if [ -n "${ENV_FILE_FIXTURE:-}" ]; then
        printf fixture > "$last/OpenHoot.app/Contents/Resources/$ENV_FILE_FIXTURE"
      fi ;;
    ditto:-c) printf archive > "$last" ;;
    ditto:*) cp -R "$2" "$3" ;;
    lipo:*) echo arm64 ;;
    strip:*) [ "${STRIP_FAILURE:-false}" = false ] || return 1 ;;
    codesign:--display)
      case "$*" in
        *--entitlements*) case "$last" in */OpenHoot.app) cat packages/desktop/app/entitlements/app.plist ;; esac ;;
        *) printf 'TeamIdentifier=F35A6WMBBN\nAuthority=Developer ID Application: Fixture\nTimestamp=today\nflags=0x10000(runtime)\n' ;;
      esac ;;
    xcrun:notarytool)
      case "$3" in
        submit) echo '{"id":"11111111-1111-1111-1111-111111111111"}' ;;
        wait) echo '{"status":"Accepted"}' ;;
      esac ;;
    hdiutil:create) printf image > "$last" ;;
    hdiutil:attach)
      for arg in "$@"; do
        if [ "$previous" = -mountpoint ]; then mkdir -p "$arg/OpenHoot.app"; fi
        previous=$arg
      done ;;
  esac
  return 0
}
setup
[ ! -e "$STATE/certificate.p12" ] && [ ! -e "$STATE/AuthKey.p8" ] || fail 'Credential files retained'
assert_fails setup
mkdir "$WORK/input"
printf input > "$WORK/input/openhoot-macos-arm64.zip"
printf '%s  openhoot-macos-arm64.zip\n' "$(hash "$WORK/input/openhoot-macos-arm64.zip")" > "$WORK/input/openhoot-macos-arm64.zip.sha256"
GITHUB_SHA=1111111111111111111111111111111111111111
write_build_record "$WORK/input/openhoot-macos-arm64.zip" "$GITHUB_SHA" false
FEED_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
FEED_HOST=https://updates.example.test/openhoot
OPENHOOT_UPDATE_BASE_URL="$FEED_HOST/" OPENHOOT_SPARKLE_PUBLIC_KEY="$FEED_KEY" OPENHOOT_RELEASE_CHANNEL=preview \
  sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets" "$WORK/receipts"
OPENHOOT_RELEASE_CHANNEL=preview check_update_plist "$WORK/dmg/OpenHoot.app/Contents/Info.plist" "$FEED_HOST/macos/arm64/appcast.xml" "$FEED_KEY"
[ -z "${MOUNT:-}" ] || fail 'Image left mounted'
bin="$WORK/unpacked/OpenHoot.app/Contents/MacOS"
grep -E '^(strip |codesign --force)' "$WORK/flow" | sed -n 1p |
  grep -Fxq "strip -S -x $bin/OpenHoot $bin/OpenHootCore $bin/OpenHootPolish" || fail 'Strip only staged OpenHoot binaries before signing'
grep -q '^hdiutil create .* -volname OpenHoot .* -format ULMO ' "$WORK/flow" || fail 'Expected an OpenHoot LZMA installer'
test -f "$WORK/dmg/OpenHoot.app/Contents/MacOS/OpenHoot" || fail 'Missing OpenHoot.app in installer'
grep -n '^codesign --force' "$WORK/flow" | sed -E 's/.* ([^ ]+)$/\1/; s|.*/unpacked/||' > "$WORK/sign-order"
framework=OpenHoot.app/Contents/Frameworks/Sparkle.framework
printf '%s\n' "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" \
  OpenHoot.app/Contents/MacOS/agent-desktop-macos-helper OpenHoot.app/Contents/MacOS/agent-desktop \
  OpenHoot.app/Contents/MacOS/OpenHootPolish OpenHoot.app/Contents/MacOS/OpenHootCore OpenHoot.app \
  | cmp -s - <(sed -n 1,8p "$WORK/sign-order") || fail 'Nested code signing order'
rm "$WORK/unpacked/$framework/Versions/B/Autoupdate"
assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-missing" "$WORK/receipts"
grep -q 'Missing Sparkle component' "$WORK/failure" || fail 'Missing Sparkle updater accepted'
rm -rf "$WORK/unpacked"
MISSING_EXECUTABLE=Contents/MacOS/agent-desktop-macos-helper assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-no-helper" "$WORK/receipts"
grep -q 'two agent-desktop' "$WORK/failure" || fail 'Missing agent-desktop helper accepted'
rm -rf "$WORK/unpacked"
STRIP_FAILURE=true assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-strip" "$WORK/receipts"
grep -q 'Could not strip' "$WORK/failure" || fail 'Strip failure must stop signing'
rm -rf "$WORK/assets-extra-executable" "$WORK/unpacked"
EXTRA_EXECUTABLE=Contents/MacOS/Extra assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-extra-executable" "$WORK/receipts"
grep -q 'Unexpected embedded executable' "$WORK/failure" || fail 'Unlisted executable accepted'
rm -f "$WORK/unpacked/OpenHoot.app/Contents/MacOS/Extra"
rm -rf "$WORK/unpacked"
BUNDLE_ID_FIXTURE=ai.adastralab.openhoot.dev assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-dev" "$WORK/receipts"
grep -q 'Only the ai.adastralab.openhoot identity' "$WORK/failure" || fail 'Development identity accepted for distribution'
for env_file in .env bundled.env config.env.example .env.production; do
  ENV_FILE_FIXTURE=$env_file assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets-$env_file" "$WORK/receipts"
  grep -q 'must not contain environment files or templates' "$WORK/failure" || fail 'Environment file accepted'
  rm -f "$WORK/unpacked/OpenHoot.app/Contents/Resources/$env_file"
done
[ "$(json_get "$WORK/receipts/openhoot-macos-arm64-provenance.json" commit)" = "$GITHUB_SHA" ] || fail 'Provenance lost'
(cd "$WORK/assets" && shasum -a 256 -c ./*.sha256)
assert_fails sign "$WORK/input/openhoot-macos-arm64.zip" "$WORK/assets" "$WORK/receipts"
cleanup_credentials
[ ! -e "$STATE" ] || fail 'Signing state retained'
echo 'PASS complete offline signing flow and overwrite protection'
FEED_PLIST="$WORK/feed-Info.plist"
plutil -create xml1 "$FEED_PLIST"
check_offline_plist "$FEED_PLIST"
for key in SUFeedURL SUPublicEDKey SUScheduledCheckInterval SUEnableAutomaticChecks SUAutomaticallyUpdate SUEnableSystemProfiling SUSendProfileInfo; do
  plutil -insert "$key" -string fixture "$FEED_PLIST"
  assert_fails check_offline_plist "$FEED_PLIST"
  grep -q 'Unexpected update settings' "$WORK/failure" || fail 'Prebuilt update settings accepted'
  plutil -remove "$key" "$FEED_PLIST"
done
configure_updates "$FEED_PLIST" arm64
check_offline_plist "$FEED_PLIST"
export OPENHOOT_SPARKLE_PUBLIC_KEY="$FEED_KEY" OPENHOOT_UPDATE_BASE_URL="$FEED_HOST" OPENHOOT_RELEASE_CHANNEL=stable
OPENHOOT_VERIFY_ONLY=true configure_updates "$FEED_PLIST" x64
check_offline_plist "$FEED_PLIST"
plutil -insert OpenHootEnvironment -string production "$FEED_PLIST"
OPENHOOT_RELEASE_CHANNEL=preview assert_fails configure_updates "$FEED_PLIST" x64
OPENHOOT_UPDATE_BASE_URL=http://updates.example.test assert_fails configure_updates "$FEED_PLIST" x64
OPENHOOT_SPARKLE_PUBLIC_KEY='' assert_fails configure_updates "$FEED_PLIST" x64
OPENHOOT_SPARKLE_PUBLIC_KEY=invalid assert_fails configure_updates "$FEED_PLIST" x64
check_offline_plist "$FEED_PLIST"
configure_updates "$FEED_PLIST" x64
check_update_plist "$FEED_PLIST" "$FEED_HOST/macos/x64/appcast.xml" "$FEED_KEY"
assert_fails configure_updates "$FEED_PLIST" x64
unset OPENHOOT_SPARKLE_PUBLIC_KEY OPENHOOT_UPDATE_BASE_URL OPENHOOT_RELEASE_CHANNEL
echo 'PASS only configured releases enable updates for their channel and architecture'
# No-argument entry chooses repository output paths and always cleans its credentials.
mkdir -p "$WORK/default/output"
case "$(uname -m)" in arm64) DEFAULT_ARCH=arm64 ;; x86_64) DEFAULT_ARCH=x64 ;; esac
printf fixture > "$WORK/default/output/openhoot-macos-$DEFAULT_ARCH.zip"
DEFAULT_LOG="$WORK/default-flow"
(
  ROOT="$WORK/default"
  setup() { echo setup >> "$DEFAULT_LOG"; }
  sign() { printf '%s\n' "$@" >> "$DEFAULT_LOG"; }
  bash() { printf '%s\n' "$@" >> "$DEFAULT_LOG"; }
  cleanup_credentials() { echo cleanup >> "$DEFAULT_LOG"; }
  main
)
grep -qx "$WORK/default/output/signed-assets" "$DEFAULT_LOG"
grep -qx "$WORK/default/output/signing-receipts" "$DEFAULT_LOG"
grep -qx cleanup "$DEFAULT_LOG"
echo 'PASS default release paths, package validation and credential cleanup'
# Failure traps retain the original failure and unmount/clean credentials.
FAILURE_LOG="$WORK/failure-cleanup"
status=0
(
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-release-failure.XXXXXX")
  MOUNT=/fixture/mounted
  CLEANUP_ON_EXIT=true
  command_capture() { printf '%s\n' "$*" >> "$FAILURE_LOG"; }
  cleanup_credentials() { echo cleanup >> "$FAILURE_LOG"; }
  trap finish EXIT
  exit 9
) || status=$?
[ "$status" = 9 ] || fail 'Failure status was lost'
grep -qx 'hdiutil detach /fixture/mounted' "$FAILURE_LOG"
grep -qx cleanup "$FAILURE_LOG"
echo 'PASS failure cleanup and original exit status'

# Signing provenance follows the built archive, even when checkout HEAD has moved.
PROVENANCE_ARCHIVE="$WORK/provenance.zip"
printf fixture > "$PROVENANCE_ARCHIVE"
SOURCE_COMMIT=2222222222222222222222222222222222222222
assert_fails read_build_commit "$PROVENANCE_ARCHIVE"
write_build_record "$PROVENANCE_ARCHIVE" "$SOURCE_COMMIT" false
assert_fails read_build_commit "$PROVENANCE_ARCHIVE" # explicit GITHUB_SHA differs
unset GITHUB_SHA
[ "$(read_build_commit "$PROVENANCE_ARCHIVE")" = "$SOURCE_COMMIT" ]
printf changed >> "$PROVENANCE_ARCHIVE"
assert_fails read_build_commit "$PROVENANCE_ARCHIVE"
write_build_record "$PROVENANCE_ARCHIVE" "$SOURCE_COMMIT" true
assert_fails read_build_commit "$PROVENANCE_ARCHIVE"
echo 'PASS archive provenance: missing, stale, dirty, explicit mismatch and moved checkout'
# A source edit after the initial snapshot must fail instead of contradicting the signed plist.
(
  mkdir "$WORK/source-state"
  cd "$WORK/source-state"
  git init -q
  git config user.name 'OpenHoot fixture'
  git config user.email 'fixture@example.invalid'
  printf initial > source.txt
  git add source.txt
  git commit -qm initial
  commit=$(git rev-parse HEAD)
  state=$(build_source_state)
  require_build_source_state "$commit" "$state"
  capture_build_source_state
  [ "$BUILD_DIRTY" = false ] || fail 'Clean capture reported dirty'
  printf changed >> source.txt
  assert_fails require_build_source_state "$commit" "$state"
  dirty_state=$(build_source_state)
  require_build_source_state "$commit" "$dirty_state"
  printf another >> source.txt
  assert_fails require_build_source_state "$commit" "$dirty_state"
  git add source.txt
  git commit -qm changed
  assert_fails require_build_source_state "$commit" "$state"
  commit=$(git rev-parse HEAD)
  printf new > 'untracked source.txt'
  state=$(build_source_state)
  require_build_source_state "$commit" "$state"
  printf edited >> 'untracked source.txt'
  assert_fails require_build_source_state "$commit" "$state"
  mkdir brand-a brand-b
  ln -s brand-a Brand
  state=$(build_source_state)
  require_build_source_state "$commit" "$state"
  ln -sfn brand-b Brand
  assert_fails require_build_source_state "$commit" "$state"
  capture_build_source_state
  [ "$BUILD_DIRTY" = true ] || fail 'Dirty capture reported clean'
  # Simulate an editor save between the initial fingerprint and dirty observation.
  printf 0 > "$WORK/status-observations"
  git() {
    if [ "$1" = status ]; then
      count=$(cat "$WORK/status-observations")
      count=$((count + 1))
      printf '%s' "$count" > "$WORK/status-observations"
      [ "$count" != 2 ] || printf raced >> source.txt
    fi
    command git "$@"
  }
  assert_fails capture_build_source_state
  unset -f git
)
echo 'PASS build source guard: clean, dirty, untracked edits, initial capture race and changed HEAD'
# A failed keychain operation must not retain files or turn cleanup into success.
mkdir -p "$STATE"
printf private-fixture > "$STATE/release.keychain-db"
printf private-fixture > "$STATE/AuthKey.p8"
printf fixture > "$STATE/state.json"
command_capture() { return 7; }
status=0
cleanup_credentials || status=$?
[ "$status" != 0 ] && [ ! -e "$STATE" ] || fail 'Failed keychain deletion retained credentials'
echo 'PASS failed keychain deletion still removes credential files'
