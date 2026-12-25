#!/bin/bash
# Exercise the real launcher and packager with test Swift products and signing/process/open adapters.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p output
fixture=$(mktemp -d "$PWD/output/dev-launch-test.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/scripts/lib" "$fixture/packages/desktop/scripts" "$fixture/bin" "$fixture/assets/brand"
cp LICENSE "$fixture/LICENSE"
cp assets/brand/AppIcon-{Preview,Stable}.icns "$fixture/assets/brand/"
cp scripts/{dev,build}.sh "$fixture/scripts/"
cp scripts/lib/{package-provenance.sh,build-info.mjs,dev-session.mjs,dev-build.sh} "$fixture/scripts/lib/"
cp packages/desktop/scripts/build.sh "$fixture/packages/desktop/scripts/"
ln -s "$PWD/packages/desktop/app" "$fixture/packages/desktop/app"
products="$fixture/products"
mkdir -p "$products"
touch "$products/OpenHoot" "$products/OpenHootCore" "$products/OpenHootPolish"
chmod +x "$products/OpenHoot" "$products/OpenHootCore" "$products/OpenHootPolish"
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
  debug) test "$*" = "build -c debug" || exit 1; echo incremental >> "$OPENHOOT_DEV_TEST_STEPS" ;;
  OpenHoot) test "$2 $3" = "-c release" || exit 1; echo build >> "$OPENHOOT_DEV_TEST_STEPS" ;;
  --show-bin-path) echo "$PWD/products" ;;
esac
SH
cat > "$fixture/bin/codesign" <<'SH'
#!/bin/bash
if [ "$1" = --verify ] && [ -e "${!#}/invalid-signature" ]; then exit 1; fi
if [ "$1" = --force ]; then
  test -e "${!#}" || exit 1
  printf '%s=%s\n' "$(basename "${!#}")" "$3" >> "$OPENHOOT_DEV_TEST_IDENTITY"
fi
SH
cat > "$fixture/bin/open" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$OPENHOOT_DEV_TEST_ARGS"
printf '%s\n' open >> "$OPENHOOT_DEV_TEST_STEPS"
for arg do
  case "$arg" in OPENHOOT_DEV_CONSOLE=*) printf stopped > "${arg#*=}.exit" ;; esac
done
SH
chmod +x "$fixture/bin/open" "$fixture/bin/codesign"

# Give source checks a real revision and keep fixture logs out of the build inputs.
(
  cd "$fixture"
  git init -q
  printf '%s\n' '/output/' '/products/' '/bin/' '/verify-*' '/steps' '/identity' '/args' '/build.log' > .gitignore
  git add .gitignore LICENSE assets scripts packages
  git -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -qm 'Local launcher fixture' -m 'Agent: Codex'
)

run_entry() {
  local entry=$1
  shift
  local args=()
  if [ "${1:-}" = --preview ]; then args=(--preview); shift; fi
  : > "$fixture/steps"
  : > "$fixture/identity"
  env -i PATH="$fixture/bin:$PATH" OPENHOOT_DEV_TEST_ARGS="$fixture/args" \
    OPENHOOT_DEV_TEST_STEPS="$fixture/steps" OPENHOOT_DEV_TEST_IDENTITY="$fixture/identity" \
    "$@" /bin/bash "$fixture/$entry" ${args[@]+"${args[@]}"} > "$fixture/build.log" || { cat "$fixture/build.log" >&2; return 1; }
}
launch() {
  run_entry scripts/dev.sh "$@"
  test "$(head -n 1 "$fixture/args")" = '-n'
  grep -Fxq -- '-W' "$fixture/args"
  grep -q '^OPENHOOT_DEV_CONSOLE=/' "$fixture/args"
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
assert_identities - LOCALHASH
test "$(cat "$fixture/steps")" = "$(printf 'sign\nstop\nincremental\nopen')"
test ! -e "$fixture/output/openhoot-macos-${arch/x86_64/x64}.zip"
verify_preferences NO
verify_preferences YES --menu-only
echo 'PASS isolated first-launch and menu-only preferences'
resources="$fixture/output/OpenHoot.app/Contents/Resources"
plist="$fixture/output/OpenHoot.app/Contents/Info.plist"
test "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" = 'OpenHoot Dev'
test "$(plutil -extract CFBundleExecutable raw -o - "$plist")" = OpenHoot
cmp assets/brand/AppIcon-Preview.icns "$resources/AppIcon.icns"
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
cp "$resources/build-info.json" "$fixture/output/first.json"
launch OPENHOOT_DIAGNOSTICS_UPLOAD=1 OPENHOOT_TELEMETRY=1 OPENHOOT_NO_MIC=1
assert_offline
grep -Fxq 'OPENHOOT_NO_MIC=1' "$fixture/args"
test "$(cat "$fixture/steps")" = "$(printf 'sign\nstop\nopen')"
test ! -s "$fixture/identity"
cmp "$resources/build-info.json" "$fixture/output/first.json"
cmp "$resources/build-info.json" "$fixture/output/build-info/package.json"

expect_rebuild() {
  launch "$@"
  test "$(cat "$fixture/steps")" = "$(printf 'sign\nstop\nincremental\nopen')"
}
echo change >> "$fixture/LICENSE"
expect_rebuild
cmp "$fixture/LICENSE" "$resources/licenses/OpenHoot-LICENSE.txt"
mkdir "$fixture/packages/new"
touch "$fixture/packages/new/First.swift"
expect_rebuild
mv "$fixture/packages/new/"{First,Second}.swift
expect_rebuild
touch "$fixture/output/OpenHoot.app/invalid-signature"
expect_rebuild
chmod -x "$fixture/output/OpenHoot.app/Contents/MacOS/OpenHootCore"
expect_rebuild
expect_rebuild OPENHOOT_VERSION=2.3.4
expect_rebuild OPENHOOT_VERSION=2.3.4 OPENHOOT_BUILD_NUMBER=5
test "$(plutil -extract CFBundleVersion raw -o - "$plist")" = 5
launch OPENHOOT_SIGN_IDENTITY=-
assert_identities - -
test "$(cat "$fixture/steps")" = "$(printf 'stop\nincremental\nopen')"
launch OPENHOOT_DEV_APP_SIGN_IDENTITY=EXISTING
assert_identities - EXISTING
test "$(cat "$fixture/steps")" = "$(printf 'stop\nincremental\nopen')"
launch OPENHOOT_SIGN_IDENTITY='Apple Development: Someone (ABCDE12345)' OPENHOOT_DEV_APP_SIGN_IDENTITY=EXISTING
assert_identities 'Apple Development: Someone (ABCDE12345)' 'Apple Development: Someone (ABCDE12345)'
test "$(cat "$fixture/steps")" = "$(printf 'stop\nincremental\nopen')"
if run_entry scripts/dev.sh OPENHOOT_DEV_TEST_SIGN_FAIL=1; then exit 1; fi
test "$(cat "$fixture/steps")" = sign

launch CI=true
test "$(plutil -extract OpenHootEnvironment raw -o - "$plist")" = development
expect_rebuild

# Both standalone package entry points must sign the same bundle as the launcher.
for entry in scripts/build.sh packages/desktop/scripts/build.sh; do
  run_entry "$entry"
  assert_identities - LOCALHASH
  test "$(cat "$fixture/steps")" = "$(printf 'sign\nbuild')"
done
archive="$fixture/output/openhoot-macos-${arch/x86_64/x64}.zip"
test -s "$archive"
test -s "$archive.build.json"
test -s "$archive.sha256"
cp "$archive" "$fixture/output/previous.zip"
expect_rebuild
cmp "$archive" "$fixture/output/previous.zip"
touch "$fixture/output/OpenHoot.app/last-good"
if run_entry scripts/build.sh OPENHOOT_DEV_TEST_SIGN_FAIL=1; then exit 1; fi
test -e "$fixture/output/OpenHoot.app/last-good"
test "$(cat "$fixture/steps")" = sign
assert_preview() {
  test "$(plutil -extract CFBundleIdentifier raw -o - "$1")" = ai.adastralab.openhoot.preview
  test "$(plutil -extract CFBundleName raw -o - "$1")" = 'OpenHoot Preview'
  test "$(plutil -extract CFBundleDisplayName raw -o - "$1")" = 'OpenHoot Preview'
  test "$(plutil -extract OpenHootEnvironment raw -o - "$1")" = preview
  cmp assets/brand/AppIcon-Preview.icns "$(dirname "$1")/Resources/AppIcon.icns"
}
ln -s . "$fixture/output/preview"
if run_entry scripts/build.sh --preview 2> "$fixture/error"; then exit 1; fi
grep -q 'Preview needs a separate output' "$fixture/error"
unlink "$fixture/output/preview"
run_entry scripts/build.sh --preview
assert_identities - LOCALHASH
assert_preview "$fixture/output/preview/OpenHoot.app/Contents/Info.plist"
test -e "$fixture/output/OpenHoot.app/last-good"
cmp "$archive" "$fixture/output/previous.zip"
(cd "$fixture/output/preview" && shasum -a 256 -c "$(basename "$archive").sha256")
if run_entry scripts/build.sh --preview OPENHOOT_DEV_TEST_SIGN_FAIL=1; then exit 1; fi
test "$(cat "$fixture/steps")" = sign
run_entry scripts/build.sh OPENHOOT_ENV=prod OPENHOOT_DEV_TEST_SIGN_FAIL=1
assert_identities - -
test "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" = ai.adastralab.openhoot
test "$(plutil -extract CFBundleName raw -o - "$plist")" = OpenHoot
test "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" = OpenHoot
cmp assets/brand/AppIcon-Stable.icns "$resources/AppIcon.icns"
for target in CI=true CI=1; do
  run_entry scripts/build.sh "$target" OPENHOOT_DEV_TEST_SIGN_FAIL=1
  assert_identities - -
  assert_preview "$plist"
done
run_entry scripts/build.sh CI=true OPENHOOT_ENV=dev OPENHOOT_DEV_TEST_SIGN_FAIL=1
assert_identities - -
echo 'PASS incremental Dev builds, signed app reuse, archive isolation and launch order'
