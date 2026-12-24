#!/bin/bash
# Only the immediately preceding live build of this channel and architecture is a patch source.
# The appcast itself is public, so authenticate the old ZIP with the distribution key before unpacking.
stage_delta() {
  local feed=$1 arch=$2 build=$3 key=$4 full_size=$5 output=$6
  local previous="$WORK/previous.xml" zip="$WORK/previous.zip" old="$WORK/previous/OpenHoot.app"
  local target="$WORK/update-app/OpenHoot.app" patched="$WORK/patched.app" patch="$WORK/update.delta"
  local status from url signature plist length object prefix previous_id
  # The new ZIP has already passed verification. A replacement key cannot authenticate the old one.
  case "${OPENHOOT_SPARKLE_FULL_ONLY:-false}" in
    true) echo 'Full-only update requested, skipping the previous build' >&2; return 0 ;;
    false) ;;
    *) fail 'OPENHOOT_SPARKLE_FULL_ONLY must be true or false' ;;
  esac
  status=$(command_capture curl -sS --max-time 60 -o "$previous" -w '%{http_code}' "$feed") || fail 'Cannot fetch the previous update feed'
  case "$status" in
    404) echo 'First publication on this feed, offering the full ZIP' >&2; return ;;
    200) ;;
    *) fail "Previous update feed returned HTTP $status" ;;
  esac
  from=$(feed_build "$previous")
  [[ "$from" =~ ^[1-9][0-9]*$ ]] || fail 'Invalid previous build number'
  [ "$from" -lt "$build" ] || return 0
  # A signed build tied to a retired feed cannot seed a patch on the new host.
  if [ "${OPENHOOT_RELEASE_CHANNEL:-}" = stable ] && [ "$from" = "${OPENHOOT_STABLE_FULL_ONLY_FROM:-}" ]; then
    echo "Full-only stable transition from build $from, skipping the previous archive" >&2
    return 0
  fi
  # Read only the direct enclosure. Nested enclosures describe the previous build's own patches.
  url=$(xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@url)' "$previous") || fail 'Cannot parse previous feed'
  signature=$(xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$previous") || fail 'Cannot read previous signature'
  # Never apply a delta across bundle identities. Only accept packages from this exact feed.
  prefix="${feed%/*}/"
  if [[ "$url" == "$prefix"* && "${url#"$prefix"}" =~ ^([a-z0-9]+)-macos-$arch-$from-[0-9a-f]{12}\.zip$ ]] &&
    [ "${BASH_REMATCH[1]}" != openhoot ]; then
    echo 'Different app in this feed, offering the full ZIP' >&2
    return 0
  fi
  prefix="${feed%/*}/openhoot-macos-$arch-$from-"
  [[ "$url" == "$prefix"* && "${url#"$prefix"}" =~ ^[0-9a-f]{12}\.zip$ ]] || fail 'Unexpected previous archive URL'
  [[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || fail 'Invalid previous update signature'
  command_capture curl -fsS --max-time 120 -o "$zip" "$url" >/dev/null || fail 'Cannot fetch previous archive'
  command_capture swift "$ROOT/scripts/release/verify-update-signature.swift" "$key" "$signature" "$zip" >/dev/null || fail 'Previous archive signature mismatch'
  [ "$url" = "$prefix$(hash "$zip" | cut -c 1-12).zip" ] || fail 'Previous archive hash mismatch'
  command_capture ditto -x -k "$zip" "$WORK/previous" >/dev/null
  plist="$old/Contents/Info.plist"
  [ "$(plist_value "$plist" CFBundleVersion)" = "$from" ] || fail 'Previous App does not match this feed'
  # The first build that restores the updater requires a manual install from an offline app.
  if ! plutil -extract SUFeedURL raw -o - "$plist" >/dev/null 2>&1; then
    check_offline_plist "$plist"
    [ "$(plist_value "$plist" OpenHootEnvironment)" = "$(plist_value "$target/Contents/Info.plist" OpenHootEnvironment)" ] ||
      fail 'Previous App does not match this feed'
    echo 'Previous app has no updater, offering the full ZIP' >&2
    return 0
  fi
  [ "$(plist_value "$plist" SUFeedURL)" = "$feed" ] &&
    [ "$(plist_value "$plist" SUPublicEDKey)" = "$key" ] || fail 'Previous App does not match this feed'
  previous_id=$(plist_value "$plist" CFBundleIdentifier) || exit 1
  if [ "$previous_id" != "$(plist_value "$target/Contents/Info.plist" CFBundleIdentifier)" ]; then
    echo 'Different bundle identity, offering the full ZIP' >&2
    return 0
  fi

  # Sparkle 2.10.1 understands format 4. Verify a complete round trip before signing a smaller patch.
  command_capture "$BINARY_DELTA" create --version 4 "$old" "$target" "$patch" >/dev/null || fail 'Delta creation failed'
  length=$(wc -c < "$patch" | tr -d ' ')
  [ "$length" -gt 0 ] || fail 'Empty update patch'
  if [ "$length" -ge "$full_size" ]; then
    echo 'Patch would not save bandwidth, offering the full ZIP' >&2
    return
  fi
  command_capture "$BINARY_DELTA" apply "$old" "$patched" "$patch" >/dev/null || fail 'Delta application failed'
  command_capture codesign --verify --deep --strict "$patched" >/dev/null || fail 'Patched App signature is invalid'
  command_capture diff -qr "$target" "$patched" >/dev/null || fail 'Patched App differs from the signed App'
  signature=$(update_signature "$patch" "$key") || exit 1
  object="openhoot-macos-$arch-$from-$build-$(hash "$patch" | cut -c 1-12).delta"
  cp "$patch" "$output/$object"
  printf '<sparkle:deltas>\n'
  printf '<enclosure url="%s/%s" length="%s" type="application/octet-stream" sparkle:deltaFrom="%s" sparkle:edSignature="%s"/>\n' \
    "${feed%/*}" "$object" "$length" "$from" "$signature"
  printf '</sparkle:deltas>\n'
}

# Check the staged reference again on the Linux publisher, before writing anything to R2.
delta_object() {
  local feed=$1 directory=$2 base=$3 arch=$4 build=$5 from url object file
  from=$(sed -n 's|.*sparkle:deltaFrom="\([0-9]*\)".*|\1|p' "$feed")
  url=$(sed -n 's|^<enclosure url="\([^"]*\.delta\)".*|\1|p' "$feed")
  [[ "$from" =~ ^[1-9][0-9]*$ ]] && [ "$from" -lt "$build" ] || fail 'Invalid delta source build'
  object="macos/$arch/openhoot-macos-$arch-$from-$build-"
  [[ "$url" == "$base/$object"* && "${url#"$base/$object"}" =~ ^[0-9a-f]{12}\.delta$ ]] || fail 'Unexpected delta URL'
  file="$directory/${url##*/}"
  [ -s "$file" ] && [ ! -L "$file" ] || fail 'Appcast delta is missing'
  [ "$url" = "$base/$object$(hash "$file" | cut -c 1-12).delta" ] || fail 'Delta does not match the feed'
  printf '%s' "${url#"$base/"}"
}
