#!/bin/bash
# Builds the self-contained Swift App. Only the packager needs a distribution archive.
set -euo pipefail
cd "$(dirname "$0")/../../.."
source scripts/lib/package-provenance.sh
MODE=${1:-native}
DEST=output
case "$MODE" in
  native|--stop-running-app) ;;
  --dev) export OPENHOOT_ENV=dev ;;
  --preview)
    export OPENHOOT_ENV=preview
    DEST=output/preview
    ;;
  *) echo "Usage: $0 [native|--stop-running-app|--dev|--preview]" >&2; exit 2 ;;
esac
capture_build_source_state
node scripts/lib/build-info.mjs native output/build-info/package.json
BUILD_ENVIRONMENT=$(node -e 'const b = require("./output/build-info/package.json"); process.stdout.write({dev:"development",preview:"preview",prod:"production"}[b.buildEnvironment]);')
IDENTITY=${OPENHOOT_SIGN_IDENTITY:--}
APP_IDENTITY=$IDENTITY
case "$BUILD_ENVIRONMENT" in
  development)
    BUNDLE_ID=ai.adastralab.openhoot.dev
    APP_NAME='OpenHoot Dev'
    APP_IDENTITY=${OPENHOOT_SIGN_IDENTITY:-${OPENHOOT_DEV_APP_SIGN_IDENTITY:-}}
    ;;
  preview)
    BUNDLE_ID=ai.adastralab.openhoot.preview
    APP_NAME='OpenHoot Preview'
    APP_IDENTITY=${OPENHOOT_SIGN_IDENTITY:-}
    ;;
  production) BUNDLE_ID=ai.adastralab.openhoot; APP_NAME=OpenHoot ;;
  *) echo "Unknown build environment: $BUILD_ENVIRONMENT" >&2; exit 1 ;;
esac
# The local certificate is persistent. The bundle ID in the designated
# requirement keeps Preview's privacy grants separate from Dev's.
if [ -z "$APP_IDENTITY" ]; then
  case "${CI:-}" in
    true|1) APP_IDENTITY=- ;;
    *) APP_IDENTITY=$(/bin/bash scripts/lib/dev-signing.sh) ;;
  esac
fi
case "$(uname -m)" in arm64) ARCH=arm64; SWIFT_ARCH=arm64 ;; x86_64) ARCH=x64; SWIFT_ARCH=x86_64 ;; *) exit 2 ;; esac
APP="$DEST/OpenHoot.app"
PLIST=$APP/Contents/Info.plist
if [ "$MODE" = --preview ] && { [ -L "$DEST" ] || [ -L "$APP" ]; }; then
  echo 'Preview needs a separate output directory and app' >&2
  exit 1
fi
# The launcher may replace a running App only after resolving its signing identity.
if [ "$MODE" != native ]; then
  source scripts/lib/desktop-processes.sh
  openhoot_stop_development_app "$PWD/$APP"
fi
if [ "$MODE" = --dev ]; then
  # Bind reuse to this signed bundle. A standalone package replaces the plist and
  # cannot inherit a previous dev build's key. Include names as well as contents
  # for untracked files inside a new directory (Git status can collapse the directory).
  DEV_KEY=$({
    printf '%s\0' "$BUILD_COMMIT" "$BUILD_SOURCE_STATE" "$ARCH" "$IDENTITY" "$APP_IDENTITY" \
      "${OPENHOOT_VERSION:-}" "${OPENHOOT_BUILD_NUMBER:-}"
    git ls-files --others --exclude-standard -z
    swift --version 2>&1
    xcrun --find swift
    xcrun --show-sdk-path
    xcrun --show-sdk-build-version
  } | shasum -a 256 | cut -d ' ' -f 1)
  if [ ! -L "$APP" ] && [ -x "$APP/Contents/MacOS/OpenHoot" ] &&
    [ -x "$APP/Contents/MacOS/OpenHootCore" ] && [ -x "$APP/Contents/MacOS/OpenHootPolish" ] &&
    [ "$(plutil -extract OpenHootDevBuildKey raw -o - "$PLIST" 2>/dev/null || true)" = "$DEV_KEY" ] &&
    codesign --verify --deep --strict "$APP"; then
    require_build_source_state "$BUILD_COMMIT" "$BUILD_SOURCE_STATE"
    cp "$APP/Contents/Resources/build-info.json" output/build-info/package.json
    echo "[dev] Reusing signed OpenHoot Dev (no build changes)"
    exit 0
  fi
  echo "[dev] Building OpenHoot Dev (incremental Debug)"
  build=(bash scripts/lib/swift.sh build -c debug)
  "${build[@]}"
else
  build=(bash scripts/lib/swift.sh build -c release --arch "$SWIFT_ARCH")
  "${build[@]}" --product OpenHoot
  "${build[@]}" --product OpenHootCore
fi
BIN=$("${build[@]}" --show-bin-path)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/licenses"
cp output/build-info/package.json "$APP/Contents/Resources/build-info.json"
cp "$BIN/OpenHoot" "$BIN/OpenHootCore" "$BIN/OpenHootPolish" "$APP/Contents/MacOS/"
# Keep Sparkle's updater tools and localized resources. This app runs without a sandbox,
# so it needs neither the optional XPC services nor any development files.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE_VERSION="$SPARKLE/Versions/B"
ditto --arch "$SWIFT_ARCH" "$BIN/Sparkle.framework" "$SPARKLE"
for part in Headers PrivateHeaders Modules XPCServices; do
  rm -f "${SPARKLE:?}/$part"
  rm -rf "${SPARKLE_VERSION:?}/$part"
done
cp packages/desktop/app/Resources/Info.plist "$PLIST"
# Only stable carries the plain badge. Preview and local builds use the red badge.
case "$BUILD_ENVIRONMENT" in production) ICON=Stable ;; *) ICON=Preview ;; esac
cp "assets/brand/AppIcon-$ICON.icns" "$APP/Contents/Resources/AppIcon.icns"
# Permission prompts follow the macOS language: English base Info.plist, Chinese in zh-Hans.lproj. Declaring
# zh-Hans also turns AppKit's own text (text field menus, standard panels) Chinese on a Chinese Mac.
for LOCALIZATION in en zh-Hans; do
  cp -R "packages/desktop/app/Resources/$LOCALIZATION.lproj" "$APP/Contents/Resources/"
done
if [ -n "${OPENHOOT_VERSION:-}" ]; then
  [[ "$OPENHOOT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid OPENHOOT_VERSION" >&2; exit 2; }
  plutil -replace CFBundleShortVersionString -string "$OPENHOOT_VERSION" "$PLIST"
fi
if [ -n "${OPENHOOT_BUILD_NUMBER:-}" ]; then
  [[ "$OPENHOOT_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid OPENHOOT_BUILD_NUMBER" >&2; exit 2; }
  plutil -replace CFBundleVersion -string "$OPENHOOT_BUILD_NUMBER" "$PLIST"
fi
cp LICENSE "$APP/Contents/Resources/licenses/OpenHoot-LICENSE.txt"
cp output/swift/polish/"$SWIFT_ARCH"/licenses/* output/swift/transcribe/"$SWIFT_ARCH"/licenses/* "$APP/Contents/Resources/licenses/"
for MODULE in Kit Configuration PageRendering; do
  RESOURCE="$BIN/OpenHoot_OpenHoot$MODULE.bundle"
  [ -d "$RESOURCE" ] || { echo "Missing runtime resource bundle: $(basename "$RESOURCE")" >&2; exit 1; }
  cp -R "$RESOURCE" "$APP/Contents/Resources/OpenHoot$MODULE.bundle"
done
for DEPENDENCY in output/swift/checkouts/*; do
  for LICENSE in "$DEPENDENCY"/LICENSE*; do
    [ ! -f "$LICENSE" ] || cp "$LICENSE" "$APP/Contents/Resources/licenses/$(basename "$DEPENDENCY")-$(basename "$LICENSE")"
  done
done
plutil -replace OpenHootEnvironment -string "$BUILD_ENVIRONMENT" "$PLIST"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
# Replace the whole array: plutil can insert at index 0 and leave the stable scheme registered too.
plutil -replace CFBundleURLTypes.0.CFBundleURLSchemes -json "[\"${BUNDLE_ID#ai.adastralab.}\"]" "$PLIST"
plutil -replace CFBundleName -string "$APP_NAME" "$PLIST"
plutil -replace CFBundleDisplayName -string "$APP_NAME" "$PLIST"
# No network signing/notarization in this build. Explicit identities fail visibly if unavailable.
require_build_source_state "$BUILD_COMMIT" "$BUILD_SOURCE_STATE"
plutil -replace OpenHootSourceCommit -string "$BUILD_COMMIT" "$PLIST"
plutil -replace OpenHootSourceDirty -bool "$BUILD_DIRTY" "$PLIST"
if [ "$MODE" = --dev ]; then plutil -replace OpenHootDevBuildKey -string "$DEV_KEY" "$PLIST"; fi
# Sign inside out. Sparkle is weak-linked so the hardened ad hoc app can run even if
# macOS refuses to load a framework without a matching Team ID. Only Release sets a feed.
for CODE in "$SPARKLE_VERSION/Autoupdate" "$SPARKLE_VERSION/Updater.app" "$SPARKLE" \
  "$APP/Contents/MacOS/OpenHootPolish" "$APP/Contents/MacOS/OpenHootCore"; do
  codesign --force --sign "$IDENTITY" --options runtime --timestamp=none "$CODE"
done
codesign --force --sign "$APP_IDENTITY" --options runtime --timestamp=none --entitlements packages/desktop/app/entitlements/app.plist "$APP"
codesign --verify --deep --strict "$APP"
if [ "$MODE" = --dev ]; then
  require_build_source_state "$BUILD_COMMIT" "$BUILD_SOURCE_STATE"
  exit 0
fi
ZIP="$DEST/openhoot-macos-$ARCH.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
(cd "$DEST" && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
require_build_source_state "$BUILD_COMMIT" "$BUILD_SOURCE_STATE"
write_build_record "$ZIP" "$BUILD_COMMIT" "$BUILD_DIRTY"
echo "Packaged $PWD/$ZIP"
