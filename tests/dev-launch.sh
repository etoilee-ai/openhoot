#!/bin/bash
# Exercise the real launcher and packager with test Swift products and signing/process/open adapters.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p output
fixture=$(mktemp -d "$PWD/output/dev-launch-test.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/scripts/lib" "$fixture/packages/desktop/scripts" "$fixture/bin"
cp LICENSE "$fixture/LICENSE"
cp scripts/{dev,build}.sh "$fixture/scripts/"
cp scripts/lib/{package-provenance.sh,build-info.mjs} "$fixture/scripts/lib/"
cp packages/desktop/scripts/build.sh "$fixture/packages/desktop/scripts/"
ln -s "$PWD/packages/desktop/app" "$fixture/packages/desktop/app"
products="$fixture/products"
mkdir -p "$products"
touch "$products/OpenHoot" "$products/OpenHootCore" "$products/OpenHootPolish"
chmod +x "$products/OpenHoot"
source tests/release-sparkle-fixture.sh
sparkle_fixture "$fixture"
mv "$fixture/Contents/Frameworks/Sparkle.framework" "$products/"
for part in Headers PrivateHeaders Modules XPCServices; do
  mkdir "$products/Sparkle.framework/Versions/B/$part"
  ln -s "Versions/Current/$part" "$products/Sparkle.framework/$part"
done
for module in OpenHootConfiguration OpenHootPageRendering OpenHootKit; do
  mkdir "$products/OpenHoot_$module.bundle"
done
touch "$products/OpenHoot_OpenHootKit.bundle/silero-vad-v6.2-F32.gguf"
arch=$(uname -m)
for engine in transcribe polish; do
  licenses="$fixture/output/swift/$engine/$arch/licenses"
  mkdir -p "$licenses"
  echo 'fixture license' > "$licenses/$engine-LICENSE"
done
cat > "$fixture/scripts/lib/desktop-processes.sh" <<'SH'
openhoot_stop_development_app() { printf '%s\n' stop >> "$OPENHOOT_DEV_TEST_STEPS"; }
SH
cat > "$fixture/scripts/lib/dev-signing.sh" <<'SH'
printf '%s\n' sign >> "$OPENHOOT_DEV_TEST_STEPS"
test "${OPENHOOT_DEV_TEST_SIGN_FAIL:-0}" = 0 || exit 1
echo LOCALHASH
SH
cat > "$fixture/scripts/lib/swift.sh" <<'SH'
case "${!#}" in
  OpenHoot) echo build >> "$OPENHOOT_DEV_TEST_STEPS" ;;
  --show-bin-path) echo "$PWD/products" ;;
esac
SH
cat > "$fixture/bin/codesign" <<'SH'
#!/bin/bash
if [ "$1" = --force ]; then
  test -e "${!#}" || exit 1
  printf '%s=%s\n' "$(basename "${!#}")" "$3" >> "$OPENHOOT_DEV_TEST_IDENTITY"
fi
SH
cat > "$fixture/bin/open" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$OPENHOOT_DEV_TEST_ARGS"
printf '%s\n' open >> "$OPENHOOT_DEV_TEST_STEPS"
SH
chmod +x "$fixture/bin/open" "$fixture/bin/codesign"

run_entry() {
  local entry=$1
  shift
  : > "$fixture/steps"
  : > "$fixture/identity"
  env -i PATH="$fixture/bin:$PATH" OPENHOOT_DEV_TEST_ARGS="$fixture/args" \
    OPENHOOT_DEV_TEST_STEPS="$fixture/steps" OPENHOOT_DEV_TEST_IDENTITY="$fixture/identity" \
    "$@" /bin/bash "$fixture/$entry" > "$fixture/build.log" || { cat "$fixture/build.log" >&2; return 1; }
}
launch() {
  run_entry scripts/dev.sh "$@"
  test "$(head -n 1 "$fixture/args")" = '-n'
  test "$(tail -n 1 "$fixture/args")" = 'output/OpenHoot.app'
}
assert_identities() {
  printf '%s\n' "Autoupdate=$1" "Updater.app=$1" "Sparkle.framework=$1" \
    "OpenHootPolish=$1" "OpenHootCore=$1" "OpenHoot.app=$2" | cmp - "$fixture/identity"
}
assert_offline() {
  ! grep -Eq '^OPENHOOT_(TELEMETRY|DIAGNOSTICS_UPLOAD)=' "$fixture/args"
}
# Capture the verifier's process-local preferences before LaunchServices can open a window.
verify_preferences() {
  local completed=$1
  shift
  env -i PATH="$PATH" OPENHOOT_VERIFY_APP="$fixture/output/OpenHoot.app" OPENHOOT_VERIFY_ENV="SAMPLE=private-value" /bin/bash -c '
    source "$0" help >/dev/null
    BASE=$1
    shift
    defaults() { echo private-preference; }
    ax_tool() { echo /usr/bin/true; }
    open() {
      printf "%s\n" "$@" | grep -Fxq OPENHOOT_NO_MIC=1
      printf "%s\n" "$@" | grep -Fxq SAMPLE=private-value
      while [ "$1" != --args ]; do shift; done
      shift
      printf "%s\n" "$@"
      exit 0
    }
    launch "$@"
  ' scripts/verify/openhoot-verify.sh "$fixture/verify-$completed" "$@" > "$fixture/verify-args"
  if grep -rEq 'private-value|private-preference' "$fixture/verify-$completed/evidence"; then
    echo 'Verifier saved private settings' >&2
    exit 1
  fi
  printf '%s\n' -openhoot.interfaceLanguage en -openhoot.onboardingCompleted "$completed" \
    -openhoot.onboardingModelsRequested YES -openhoot.onboardingDownload '{}' |
    cmp - "$fixture/verify-args"
}
launch OPENHOOT_HOME='/tmp/openhoot dev home'
verify_preferences NO
verify_preferences YES --menu-only
echo 'PASS isolated first-launch and menu-only preferences'
resources="$fixture/output/OpenHoot.app/Contents/Resources"
plist="$fixture/output/OpenHoot.app/Contents/Info.plist"
test "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" = 'OpenHoot Dev'
test "$(plutil -extract CFBundleExecutable raw -o - "$plist")" = OpenHoot
cmp LICENSE "$resources/licenses/OpenHoot-LICENSE.txt"
framework="$fixture/output/OpenHoot.app/Contents/Frameworks/Sparkle.framework"
for binary in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
  test -x "$framework/$binary"
done
for part in Headers PrivateHeaders Modules XPCServices; do
  test ! -L "$framework/$part"
  test ! -e "$framework/Versions/B/$part"
done
test -f "$resources/OpenHootKit.bundle/silero-vad-v6.2-F32.gguf"
for engine in transcribe polish; do test -s "$resources/licenses/$engine-LICENSE"; done
assert_offline
grep -Fxq 'OPENHOOT_HOME=/tmp/openhoot dev home' "$fixture/args"
launch OPENHOOT_DIAGNOSTICS_UPLOAD=1 OPENHOOT_TELEMETRY=1
assert_offline
assert_identities - LOCALHASH
test "$(cat "$fixture/steps")" = "$(printf 'sign\nstop\nbuild\nopen')"
launch OPENHOOT_SIGN_IDENTITY=-
assert_identities - -
test "$(cat "$fixture/steps")" = "$(printf 'stop\nbuild\nopen')"
launch OPENHOOT_DEV_APP_SIGN_IDENTITY=EXISTING
assert_identities - EXISTING
test "$(cat "$fixture/steps")" = "$(printf 'stop\nbuild\nopen')"
launch OPENHOOT_SIGN_IDENTITY='Apple Development: Someone (ABCDE12345)' OPENHOOT_DEV_APP_SIGN_IDENTITY=EXISTING
assert_identities 'Apple Development: Someone (ABCDE12345)' 'Apple Development: Someone (ABCDE12345)'
test "$(cat "$fixture/steps")" = "$(printf 'stop\nbuild\nopen')"
if run_entry scripts/dev.sh OPENHOOT_DEV_TEST_SIGN_FAIL=1; then exit 1; fi
test "$(cat "$fixture/steps")" = sign

# Both standalone package entry points must sign the same bundle as the launcher.
for entry in scripts/build.sh packages/desktop/scripts/build.sh; do
  run_entry "$entry"
  assert_identities - LOCALHASH
  test "$(cat "$fixture/steps")" = "$(printf 'sign\nbuild')"
done
touch "$fixture/output/OpenHoot.app/last-good"
if run_entry scripts/build.sh OPENHOOT_DEV_TEST_SIGN_FAIL=1; then exit 1; fi
test -e "$fixture/output/OpenHoot.app/last-good"
test "$(cat "$fixture/steps")" = sign
for target in OPENHOOT_ENV=preview OPENHOOT_ENV=prod CI=true CI=1; do
  run_entry scripts/build.sh "$target" OPENHOOT_DEV_TEST_SIGN_FAIL=1
  assert_identities - -
  test "$(plutil -extract CFBundleName raw -o - "$plist")" = OpenHoot
  test "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" = OpenHoot
done
run_entry scripts/build.sh CI=true OPENHOOT_ENV=dev OPENHOOT_DEV_TEST_SIGN_FAIL=1
assert_identities - -
echo 'PASS dev launcher and package signing, offline environment and process order'
