#!/bin/bash
# Exercise the actual Sparkle tools on disposable ad-hoc Apps, without Apple credentials or a server.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release.sh
unset OPENHOOT_VERIFY_ONLY OPENHOOT_SPARKLE_FULL_ONLY
TEST=$(mktemp -d "$ROOT/output/delta-test.XXXXXX")
trap 'rm -rf "$TEST"' EXIT
case "$(uname -m)" in arm64) ARCH=arm64 ;; x86_64) ARCH=x64 ;; *) exit 2 ;; esac
OPENHOOT_RELEASE_CHANNEL=preview
OPENHOOT_UPDATE_BASE_URL=https://updates.example.test
read -r OPENHOOT_SPARKLE_PRIVATE_KEY OPENHOOT_SPARKLE_PUBLIC_KEY < <(swift -e '
  import CryptoKit
  import Foundation
  let key = Curve25519.Signing.PrivateKey()
  print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
')
PREFIX="$OPENHOOT_UPDATE_BASE_URL/macos/$ARCH"
curl() {
  local dest=''
  while [ "$#" -gt 1 ]; do
    if [ "$1" = -o ]; then dest=$2; fi
    shift
  done
  case "$1" in
    "$PREFIX/appcast-preview.xml")
      if [ -f "$TEST/1/feed/appcast-preview.xml" ]; then cp "$TEST/1/feed/appcast-preview.xml" "$dest"; printf 200
      else printf 404; fi ;;
    "$PREFIX/"*.zip) cp "$TEST/1/feed/${1##*/}" "$dest" ;;
    *) fail 'Unexpected download' ;;
  esac
}
for version in 1 2; do
  WORK="$TEST/$version"
  APP="$WORK/OpenHoot.app"
  NAME="$WORK/openhoot-macos-$ARCH"
  mkdir "$WORK"
  ditto output/OpenHoot.app "$APP"
  plutil -replace CFBundleVersion -string "$version" "$APP/Contents/Info.plist"
  plutil -replace OpenHootEnvironment -string preview "$APP/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string ai.adastralab.openhoot.preview "$APP/Contents/Info.plist"
  configure_updates "$APP/Contents/Info.plist" "$ARCH"
  if [ "$version" = 2 ]; then
    strip_release_binaries "$APP"
    for helper in OpenHootCore OpenHootPolish; do
      codesign --force --sign - --options runtime --timestamp=none "$APP/Contents/MacOS/$helper"
    done
  fi
  codesign --force --sign - --options runtime --timestamp=none --entitlements packages/desktop/app/entitlements/app.plist "$APP"
  archive "$APP" "$NAME.zip"
  printf fixture > "$NAME.dmg"
  appcast "$NAME.zip" "$WORK/feed"
done
delta_object "$WORK/feed/appcast-preview.xml" "$WORK/feed" "$OPENHOOT_UPDATE_BASE_URL" "$ARCH" 2 >/dev/null
test -d "$WORK/patched.app"
echo 'PASS Sparkle generated, applied, code-verified and signed a smaller delta for the stripped app'
