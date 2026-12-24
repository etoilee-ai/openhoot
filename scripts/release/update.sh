#!/bin/bash
# Sparkle update feeds: `appcast` signs a notarized archive on the macOS signer; `publish_update`
# uploads it to the R2 bucket that serves OPENHOOT_UPDATE_BASE_URL. Neither prints a credential.
# Earlier clients use a smaller patch when possible and can always use the ZIP. The DMG keeps one address per
# architecture (macos/<arch>/openhoot-macos-<arch>.dmg), replaced only when that feed moves forward.
SIGN_UPDATE=${SIGN_UPDATE:-$ROOT/output/release-tools/bin/sign_update}
BINARY_DELTA=${BINARY_DELTA:-$ROOT/output/release-tools/bin/BinaryDelta}
plist_value() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || fail "Signed App is missing $2"; }
update_public_key() {
  [[ "${OPENHOOT_SPARKLE_PUBLIC_KEY:-}" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail 'Missing or invalid release public key'
  printf '%s' "$OPENHOOT_SPARKLE_PUBLIC_KEY"
}
check_update_channel() {
  local expected identifier
  # A local signing run without a configured feed defaults to the production identity.
  case "${OPENHOOT_RELEASE_CHANNEL:-stable}" in
    preview) expected=preview; identifier=ai.adastralab.openhoot.preview ;;
    stable) expected=production; identifier=ai.adastralab.openhoot ;;
    *) fail 'Unknown release channel' ;;
  esac
  [ "$(plist_value "$1" OpenHootEnvironment)" = "$expected" ] || fail 'The App belongs to a different release channel'
  [ "$(plist_value "$1" CFBundleIdentifier)" = "$identifier" ] || fail "Expected the $identifier bundle identity for distribution"
}
# A signing rehearsal can exercise archive signing without shipping a live update client.
check_update_plist() {
  local plist=$1 feed=$2 key=$3
  check_update_channel "$plist"
  if [ "${OPENHOOT_VERIFY_ONLY:-false}" = true ]; then check_offline_plist "$plist"; return; fi
  [ "$(plist_value "$plist" SUFeedURL)" = "$feed" ] &&
    [ "$(plist_value "$plist" SUPublicEDKey)" = "$key" ] || fail 'Signed App does not match the update feed and key'
  [ "$(plutil -extract SUEnableAutomaticChecks raw -expect bool -o - "$plist")" = true ] &&
    [ "$(plutil -extract SUAutomaticallyUpdate raw -expect bool -o - "$plist")" = true ] &&
    [ "$(plutil -extract SUScheduledCheckInterval raw -expect integer -o - "$plist")" = 86400 ] &&
    [ "$(plutil -extract SUEnableSystemProfiling raw -expect bool -o - "$plist")" = false ] &&
    [ "$(plutil -extract SUSendProfileInfo raw -expect bool -o - "$plist")" = false ] || fail 'Unexpected update policy in signed App'
}
# Only a configured distribution channel exports a host, bucket and signing key.
update_host() {
  local channel=$1 base bucket key=''
  case "$channel" in
    preview) base=${OPENHOOT_UPDATE_DEV_BASE_URL:-}; bucket=${OPENHOOT_R2_DEV_BUCKET:-} ;;
    stable) base=${OPENHOOT_UPDATE_PROD_BASE_URL:-}; bucket=${OPENHOOT_R2_PROD_BUCKET:-} ;;
    *) fail 'Unknown release channel' ;;
  esac
  if [ -z "$base" ]; then
    # Merge previews publish only to the feed. A missing host would leave no download.
    if [ "$channel" = preview ] && [ "${GITHUB_EVENT_NAME:-}" = push ]; then
      fail 'Merge previews require OPENHOOT_UPDATE_DEV_BASE_URL'
    fi
    echo "No $channel update host configured; skipping feed publication" >&2
    return
  fi
  base=$(OPENHOOT_UPDATE_BASE_URL=$base update_base) || exit 1
  [[ "$bucket" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || fail "The $channel update host needs its R2 bucket name"
  # The publisher only needs the host and bucket. Validate a signer key before writing GITHUB_ENV.
  if [ -n "${OPENHOOT_SPARKLE_PUBLIC_KEY:-}" ]; then key=$(update_public_key) || exit 1; fi
  printf 'OPENHOOT_UPDATE_BASE_URL=%s\nOPENHOOT_R2_BUCKET=%s\n' "$base" "$bucket"
  [ -z "$key" ] || printf 'OPENHOOT_SPARKLE_PUBLIC_KEY=%s\n' "$key"
}
update_signature() {
  local file=$1 key=$2 signature
  ( umask 077; printf '%s' "$OPENHOOT_SPARKLE_PRIVATE_KEY" > "$WORK/update-signing.key" ) || fail 'Cannot stage signing key'
  signature=$(command_capture "$SIGN_UPDATE" --ed-key-file "$WORK/update-signing.key" -p "$file") || { rm -f "$WORK/update-signing.key"; fail 'Update signing failed'; }
  rm -f "$WORK/update-signing.key"
  signature=$(printf '%s' "$signature" | tr -d '[:space:]')
  [[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || fail 'Unexpected update signature'
  command_capture swift "$ROOT/scripts/release/verify-update-signature.swift" "$key" "$signature" "$file" >/dev/null || fail 'Update signature does not match the release public key'
  printf '%s' "$signature"
}
appcast() {
  local input=$1 output=$2 name arch dmg base plist short build minimum feed key signature object length
  name=$(basename "$input" .zip)
  [[ "$(basename "$input")" =~ ^openhoot-macos-(arm64|x64)\.zip$ ]] || fail 'Unexpected native package name'
  arch=${name#openhoot-macos-}
  # Signing writes the notarized DMG beside the ZIP from the same stapled App.
  dmg="${input%.zip}.dmg"
  [ -f "$dmg" ] || fail 'The signed DMG is missing beside the archive'
  [ -n "${OPENHOOT_SPARKLE_PRIVATE_KEY:-}" ] || fail 'OPENHOOT_SPARKLE_PRIVATE_KEY is required to sign the update'
  LC_ALL=C printf '%s' "$OPENHOOT_SPARKLE_PRIVATE_KEY" | LC_ALL=C grep -Eq '^[A-Za-z0-9+/=]+$' || fail 'OPENHOOT_SPARKLE_PRIVATE_KEY must be the base64 key exported by generate_keys'
  base=$(update_base) || exit 1
  [ -x "$SIGN_UPDATE" ] || fail 'Missing release signer in output/release-tools/bin'
  [ ! -e "$output" ] || fail 'Update output already exists; refusing to overwrite'
  command_capture ditto -x -k "$input" "$WORK/update-app" >/dev/null
  plist="$WORK/update-app/OpenHoot.app/Contents/Info.plist"
  [ -f "$plist" ] || fail 'Signed archive has no OpenHoot.app'
  short=$(plist_value "$plist" CFBundleShortVersionString) || exit 1
  build=$(plist_value "$plist" CFBundleVersion) || exit 1
  minimum=$(plist_value "$plist" LSMinimumSystemVersion) || exit 1
  key=$(update_public_key) || exit 1
  [[ "$short" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$build" =~ ^[1-9][0-9]*$ ]] && [[ "$minimum" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail 'Unexpected version metadata'
  feed=$(release_feed_name "${OPENHOOT_RELEASE_CHANNEL:-}") || exit 1
  feed="$base/macos/$arch/$feed"
  check_sparkle_bundle "$WORK/update-app/OpenHoot.app/Contents/Frameworks/Sparkle.framework"
  check_update_plist "$plist" "$feed" "$key"
  signature=$(update_signature "$input" "$key") || exit 1
  object="openhoot-macos-$arch-$build-$(hash "$input" | cut -c 1-12).zip"
  length=$(wc -c < "$input" | tr -d ' ')
  mkdir -p "$output"
  cp "$input" "$output/$object"
  cp "$dmg" "$output/$name.dmg"
  stage_delta "$feed" "$arch" "$build" "$key" "$length" "$output" > "$WORK/delta.xml"
  {
    printf '<?xml version="1.0" encoding="utf-8"?>\n'
    printf '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n'
    printf '<channel>\n<title>OpenHoot</title>\n<item>\n'
    printf '<title>OpenHoot %s (%s)</title>\n' "$short" "$build"
    printf '<pubDate>%s</pubDate>\n' "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
    printf '<sparkle:version>%s</sparkle:version>\n' "$build"
    printf '<sparkle:shortVersionString>%s</sparkle:shortVersionString>\n' "$short"
    printf '<sparkle:minimumSystemVersion>%s</sparkle:minimumSystemVersion>\n' "$minimum"
    printf '<enclosure url="%s/macos/%s/%s" length="%s" type="application/octet-stream" sparkle:edSignature="%s"/>\n' "$base" "$arch" "$object" "$length" "$signature"
    # Keep the full ZIP first for the website and older clients.
    cat "$WORK/delta.xml"
    printf '</item>\n</channel>\n</rss>\n'
  } > "$output/${feed##*/}"
  echo "Update feed for build $build: macos/$arch/$object"
}
feed_build() { sed -n 's|.*<sparkle:version>\([0-9][0-9]*\)</sparkle:version>.*|\1|p' "$1" | head -n 1; }
r2_put() {
  local file=$1 key=$2 type=$3 cache=$4
  command_capture curl -fsS --config "$WORK/r2.curl" --aws-sigv4 'aws:amz:auto:s3' \
    -H "x-amz-content-sha256: $(hash "$file")" -H "Content-Type: $type" -H "Cache-Control: $cache" \
    --upload-file "$file" "$OPENHOOT_R2_ENDPOINT/$OPENHOOT_R2_BUCKET/$key" >/dev/null
}
public_matches() {
  command_capture curl -fsS --max-time 120 -o "$WORK/public-copy" "$1/$2" >/dev/null || fail "Uploaded object is not publicly readable: $2"
  [ "$(hash "$WORK/public-copy")" = "$(hash "$3")" ] || fail "Public object differs from the upload: $2"
}
feed_archive() {
  sed -n 's|^<enclosure url="\([^"]*\.zip\)".*|\1|p' "$1"
}
publish_update() {
  local directory=$1 name base feed url object arch zip dmg build live status delta=''
  for name in OPENHOOT_R2_ACCESS_KEY_ID OPENHOOT_R2_SECRET_ACCESS_KEY OPENHOOT_R2_ENDPOINT OPENHOOT_R2_BUCKET; do
    [ -n "${!name:-}" ] || fail "$name is required to publish updates"
  done
  [[ "$OPENHOOT_R2_ACCESS_KEY_ID" =~ ^[A-Za-z0-9]+$ ]] && [[ "$OPENHOOT_R2_SECRET_ACCESS_KEY" =~ ^[A-Za-z0-9]+$ ]] || fail 'R2 credentials must be alphanumeric access keys'
  [[ "$OPENHOOT_R2_ENDPOINT" =~ ^https://[A-Za-z0-9.-]+$ ]] || fail 'OPENHOOT_R2_ENDPOINT must be the https S3 endpoint without a path'
  [[ "$OPENHOOT_R2_BUCKET" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] || fail 'Unexpected R2 bucket name'
  base=$(update_base) || exit 1
  feed=$(release_feed_name "${OPENHOOT_RELEASE_CHANNEL:-}") || exit 1
  feed="$directory/$feed"
  [ -f "$feed" ] || fail "Missing ${feed##*/}"
  url=$(feed_archive "$feed")
  build=$(feed_build "$feed")
  [[ "$url" == "$base/macos/"* ]] && [[ "$build" =~ ^[1-9][0-9]*$ ]] || fail 'Appcast does not belong to this update host'
  object=${url#"$base/"}
  [[ "$object" =~ ^macos/(arm64|x64)/openhoot-macos-(arm64|x64)-[0-9]+-[0-9a-f]{12}\.zip$ ]] || fail 'Unexpected update object name'
  zip="$directory/$(basename "$object")"
  [ -f "$zip" ] || fail 'Appcast archive is missing'
  arch=${object#macos/}; arch=${arch%%/*}
  [ "$object" = "macos/$arch/openhoot-macos-$arch-$build-$(hash "$zip" | cut -c 1-12).zip" ] || fail 'Archive does not match the feed'
  if grep -q 'sparkle:delta' "$feed"; then
    delta=$(delta_object "$feed" "$directory" "$base" "$arch" "$build") || exit 1
  fi
  dmg="macos/$arch/openhoot-macos-$arch.dmg"
  [ -f "$directory/${dmg##*/}" ] || fail 'Installer DMG is missing'
  # Never move a live feed backwards: a re-run or a late older build leaves it as it is.
  local feed_object="${object%/*}/${feed##*/}"
  status=$(command_capture curl -sS --max-time 60 -o "$WORK/live-appcast.xml" -w '%{http_code}' "$base/$feed_object") || fail 'Cannot read the live update feed'
  case "$status" in
    200) live=$(feed_build "$WORK/live-appcast.xml"); [[ "$live" =~ ^[0-9]+$ ]] || fail 'Live update feed has no build number' ;;
    404) live=0 ;;
    *) fail "Live update feed returned HTTP $status" ;;
  esac
  if [ "$build" = "$live" ] && [ "$(feed_archive "$WORK/live-appcast.xml")" != "$url" ]; then
    fail "Live build $live already belongs to a different archive"
  fi
  if [ "$build" -le "$live" ]; then
    echo "Live feed already serves build $live; keeping it instead of build $build"
    return
  fi
  ( umask 077; printf 'user = "%s:%s"\n' "$OPENHOOT_R2_ACCESS_KEY_ID" "$OPENHOOT_R2_SECRET_ACCESS_KEY" > "$WORK/r2.curl" )
  # Verify each download before publishing the feed. The DMG replaces
  # the one at its fixed address only here, after the no-rollback check, so it never goes back either.
  r2_put "$zip" "$object" application/zip 'public, max-age=31536000, immutable' || fail 'Archive upload failed'
  public_matches "$base" "$object" "$zip"
  if [ -n "$delta" ]; then
    r2_put "$directory/${delta##*/}" "$delta" application/octet-stream 'public, max-age=31536000, immutable' || fail 'Delta upload failed'
    public_matches "$base" "$delta" "$directory/${delta##*/}"
  fi
  r2_put "$directory/${dmg##*/}" "$dmg" application/x-apple-diskimage no-cache || fail 'DMG upload failed'
  public_matches "$base" "$dmg" "$directory/${dmg##*/}"
  r2_put "$feed" "$feed_object" 'application/xml; charset=utf-8' no-cache || fail 'Feed upload failed'
  public_matches "$base" "$feed_object" "$feed"
  rm -f "$WORK/r2.curl"
  echo "Published update build $build to $feed_object"
}
