#!/bin/bash
verify_signature() {
  local details
  details=$(command_capture codesign --display --verbose=4 "$1")
  printf '%s\n' "$details" | grep -qx "TeamIdentifier=$TEAM" || fail 'Unexpected signing team'
  printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application: ' || fail 'Developer ID required'
  printf '%s\n' "$details" | grep -Eq '^Timestamp=.+$' || fail 'Secure timestamp required'
  ! printf '%s\n' "$details" | grep -qx 'Timestamp=none' || fail 'Secure timestamp required'
  if [ "${2:-runtime}" = runtime ]; then
    printf '%s\n' "$details" | grep -Eq 'flags=0x[0-9a-f]+\([^)]*runtime' || fail 'Hardened runtime required'
  fi
}
verify_code() {
  command_capture codesign --verify --strict "$1" >/dev/null
  verify_signature "$1"
  command_capture codesign --display --entitlements - --xml "$1" > "$WORK/entitlements-output"
  sed -n '/<?xml/,/<\/plist>/p' "$WORK/entitlements-output" > "$WORK/entitlements.plist"
  if [ ! -s "$WORK/entitlements.plist" ]; then
    [ "$2" = false ] || fail 'Microphone entitlement missing'
  else
    plutil -convert xml1 "$WORK/entitlements.plist"
    local count
    count=$(grep -c '<key>' "$WORK/entitlements.plist" || true)
    if [ "$2" = true ]; then
      local entitlement
      local allowed=('com\.apple\.security\.device\.audio-input')
      [ "$count" = "${#allowed[@]}" ] || fail 'Unexpected code-signing entitlements'
      for entitlement in "${allowed[@]}"; do
        [ "$(plutil -extract "$entitlement" raw -expect bool -o - "$WORK/entitlements.plist" 2>/dev/null)" = true ] || fail 'Unexpected code-signing entitlements'
      done
    else [ "$count" = 0 ] || fail 'Unexpected helper entitlements'; fi
  fi
}
archive() { command_capture ditto -c -k --sequesterRsrc --keepParent "$1" "$2" >/dev/null; }
# Only trim our staged executables. Keep the verified build and its symbols intact for crash reports.
strip_release_binaries() {
  local bin="$1/Contents/MacOS"
  command_capture strip -S -x "$bin/OpenHoot" "$bin/OpenHootCore" "$bin/OpenHootPolish" >/dev/null ||
    fail 'Could not strip local and debug symbols before signing'
}
# Distribution metadata stays outside the offline executable.
check_offline_plist() {
  local plist=$1 key
  [ -f "$plist" ] || fail 'Missing Info.plist'
  for key in SUFeedURL SUPublicEDKey SUScheduledCheckInterval SUEnableAutomaticChecks SUAutomaticallyUpdate; do
    ! plutil -extract "$key" raw -o - "$plist" >/dev/null 2>&1 || fail 'Unexpected update settings in the App'
  done
}
sign() {
  local embedded=0 sourceCommit
  local input=$1 output=$2 receipts=$3 name arch sourceHash file magic app helper zip dmg attempt
  sourceCommit=$(read_build_commit "$input") || fail 'Cannot verify archive source revision'
  name=$(basename "$input" .zip)
  [[ "$(basename "$input")" =~ ^openhoot-macos-(arm64|x64)\.zip$ ]] || fail 'Unexpected native package name'
  arch=arm64; [ "$name" != openhoot-macos-x64 ] || arch=x86_64
  sourceHash=$(hash "$input")
  [ "$(cat "$input.sha256")" = "$sourceHash  $(basename "$input")" ] || fail 'Input archive checksum does not match'
  IDENTITY=$(json_get "$STATE/state.json" identity)
  [[ "$IDENTITY" =~ ^[a-fA-F0-9]{40}$ ]] && [ "$(json_get "$STATE/state.json" keychain)" = "$KEYCHAIN" ] && [ "$(json_get "$STATE/state.json" profile)" = openhoot-notary ] || fail 'Invalid signing state'
# shellcheck disable=SC2034 # The sourced notarization functions pass this argument array to notarytool.
  AUTH=(--keychain-profile openhoot-notary --keychain "$KEYCHAIN")
  FLAGS=(--force --sign "$IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp)
  mkdir -p "$output" "$receipts"
  zip="$output/$name.zip"; dmg="$output/$name.dmg"
  for file in "$zip" "$dmg" "$zip.sha256" "$dmg.sha256"; do [ ! -e "$file" ] || fail 'Release outputs already exist; refusing to overwrite'; done
  command_capture ditto -x -k "$input" "$WORK/unpacked" >/dev/null
  app="$WORK/unpacked/OpenHoot.app"; helper="$app/Contents/MacOS/OpenHootCore"
  [ -f "$app/Contents/MacOS/OpenHoot" ] && [ ! -L "$app/Contents/MacOS/OpenHoot" ] && [ -f "$helper" ] && [ ! -L "$helper" ] || fail 'Missing App or helper'
  while IFS= read -r -d '' file; do
    magic=$(od -An -tx1 -N4 "$file" | tr -d ' \n')
    case "$magic" in cffaedfe|feedfacf|cefaedfe|feedface|cafebabe|bebafeca|cafebabf|bfbafeca)
      embedded=$((embedded + 1))
      case "$file" in
        "$helper"|"$app/Contents/MacOS/OpenHootPolish"|"$app/Contents/MacOS/OpenHoot") ;;
        *) fail 'Unexpected embedded executable' ;;
      esac
      [ "$(command_capture lipo -archs "$file")" = "$arch" ] || fail 'Package architecture mismatch' ;;
    esac
  done < <(find "$app" -type f -print0)
  [ "$embedded" = 3 ] || fail 'Expected exactly three Mach-O executables: OpenHoot, OpenHootCore and OpenHootPolish'
  while IFS= read -r -d '' file; do
    case "$(basename "$file")" in *.env*) fail 'The App must not contain environment files or templates' ;; esac
  done < <(find "$app" -print0)
  # Local development builds carry ai.adastralab.openhoot.dev; only the shipped identity is distributed.
  [ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)" = ai.adastralab.openhoot ] ||
    fail 'Only the ai.adastralab.openhoot identity may be signed for distribution'
  check_offline_plist "$app/Contents/Info.plist"
  strip_release_binaries "$app"
  for file in "$app/Contents/MacOS/OpenHootPolish" "$helper"; do
    command_capture codesign "${FLAGS[@]}" "$file" >/dev/null; verify_code "$file" false
  done
  command_capture codesign "${FLAGS[@]}" --entitlements "$ROOT/packages/desktop/app/entitlements/app.plist" "$app" >/dev/null; verify_code "$app" true
  command_capture codesign --verify --deep --strict "$app" >/dev/null
  archive "$app" "$WORK/notary.zip"
  notarize "$WORK/notary.zip" "$receipts/$name-app.json"; staple "$app"
  command_capture codesign --verify --deep --strict "$app" >/dev/null
  command_capture spctl --assess --type execute --verbose=4 "$app" >/dev/null
  archive "$app" "$zip"
  mkdir "$WORK/dmg"
  command_capture ditto "$app" "$WORK/dmg/OpenHoot.app" >/dev/null
  ln -s /Applications "$WORK/dmg/Applications"
  for attempt in 1 2 3 4 5 6; do
    if command_capture hdiutil create -fs HFS+ -volname OpenHoot -srcfolder "$WORK/dmg" -format ULMO "$dmg" > "$WORK/image-output" 2>&1; then break; fi
    cat "$WORK/image-output" >&2
    [ "$attempt" != 6 ] && grep -q 'Resource busy' "$WORK/image-output" || fail 'DMG creation failed'
    rm -f "$dmg"; sleep 10
  done
  command_capture codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp "$dmg" >/dev/null
  verify_signature "$dmg" image
  notarize "$dmg" "$receipts/$name-dmg.json"; staple "$dmg"
  command_capture codesign --verify --strict "$dmg" >/dev/null
  command_capture spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg" >/dev/null
  command_capture hdiutil verify "$dmg" >/dev/null
  mkdir "$WORK/mounted"
  command_capture hdiutil attach -readonly -nobrowse -mountpoint "$WORK/mounted" "$dmg" >/dev/null
  MOUNT="$WORK/mounted"
  command_capture codesign --verify --deep --strict "$MOUNT/OpenHoot.app" >/dev/null
  command_capture xcrun stapler validate "$MOUNT/OpenHoot.app" >/dev/null
  command_capture spctl --assess --type execute --verbose=4 "$MOUNT/OpenHoot.app" >/dev/null
  command_capture hdiutil detach "$MOUNT" >/dev/null; MOUNT=
  for file in "$zip" "$dmg"; do printf '%s  %s\n' "$(hash "$file")" "$(basename "$file")" > "$file.sha256"; done
  file="$receipts/$name-provenance.json"; json_new "$file"
  json_set "$file" commit "$sourceCommit"; json_set "$file" inputSha256 "$sourceHash"
  json_set "$file" zipSha256 "$(hash "$zip")"; json_set "$file" dmgSha256 "$(hash "$dmg")"
}
