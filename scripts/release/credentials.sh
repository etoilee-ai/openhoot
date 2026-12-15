#!/bin/bash
cleanup_credentials() {
  local status=0
  if [ -e "$STATE/release.keychain-db" ]; then
    command_capture security delete-keychain "$STATE/release.keychain-db" >/dev/null || status=1
  fi
  rm -rf "$STATE" || status=1
  return "$status"
}
setup() {
  local name value keyID issuer password identity line
  for name in OPENHOOT_APPLE_CERTIFICATE_P12_BASE64 OPENHOOT_APPLE_CERTIFICATE_PASSWORD OPENHOOT_APPLE_API_KEY_P8_BASE64 OPENHOOT_APPLE_API_KEY_ID OPENHOOT_APPLE_API_ISSUER; do
    value=${!name:-}; [ -n "${value//[[:space:]]/}" ] || fail "Missing $name"
  done
  keyID=$OPENHOOT_APPLE_API_KEY_ID; issuer=$OPENHOOT_APPLE_API_ISSUER
  [[ "$keyID" =~ ^[A-Z0-9]{10}$ ]] && [[ "$issuer" =~ $UUID_PATTERN ]] || fail 'Invalid Apple API key ID or issuer format'
  [ ! -e "$STATE" ] || fail 'Signing directory already exists; clean up the previous attempt first'
  mkdir -m 700 "$STATE"; SETTING_UP=true
  printf '%s' "$OPENHOOT_APPLE_CERTIFICATE_P12_BASE64" | base64 -D > "$STATE/certificate.p12" 2>/dev/null || fail 'Invalid Apple credential encoding'
  printf '%s' "$OPENHOOT_APPLE_API_KEY_P8_BASE64" | base64 -D > "$STATE/AuthKey.p8" 2>/dev/null || fail 'Invalid Apple credential encoding'
  password=$(openssl rand -hex 32)
  command_capture security create-keychain -p "$password" "$KEYCHAIN" >/dev/null
  command_capture security set-keychain-settings -lut 21600 "$KEYCHAIN" >/dev/null
  command_capture security unlock-keychain -p "$password" "$KEYCHAIN" >/dev/null
  local search=()
  command_capture security list-keychains -d user > "$WORK/search"
  while IFS= read -r line; do
    line=$(printf '%s' "$line" | sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p')
    [ -z "$line" ] || search+=("$line")
  done < "$WORK/search"
  command_capture security list-keychains -d user -s "$KEYCHAIN" ${search[@]+"${search[@]}"} >/dev/null
  command_capture security import "$STATE/certificate.p12" -k "$KEYCHAIN" -P "$OPENHOOT_APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  command_capture security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$KEYCHAIN" >/dev/null
  identity=$(command_capture security find-identity -v -p codesigning "$KEYCHAIN" | sed -nE "s/.* ([A-Fa-f0-9]{40}) \"Developer ID Application: [^\"]+ \\($TEAM\\)\".*/\1/p")
  [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || fail "Exactly one Developer ID Application identity for $TEAM is required"
  command_capture xcrun notarytool store-credentials openhoot-notary --key "$STATE/AuthKey.p8" --key-id "$keyID" --issuer "$issuer" --keychain "$KEYCHAIN" --no-validate >/dev/null
  json_new "$STATE/state.json"
  json_set "$STATE/state.json" identity "$identity"
  json_set "$STATE/state.json" keychain "$KEYCHAIN"
  json_set "$STATE/state.json" profile openhoot-notary
  rm "$STATE/certificate.p12" "$STATE/AuthKey.p8"
# shellcheck disable=SC2034 # The shared exit trap reads SETTING_UP.
  SETTING_UP=false
}
