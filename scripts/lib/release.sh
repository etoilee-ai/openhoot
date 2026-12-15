#!/bin/bash
# Developer ID signing for distribution.
set -euo pipefail
set +x
umask 077
# shellcheck disable=SC2034 # The sourced signing and credential functions use TEAM.
TEAM=F35A6WMBBN
fail() { echo "$*" >&2; exit 1; }
# Keep credential command arguments and diagnostics out of CI logs.
command_capture() {
  local status=0
  "$@" </dev/null > "$WORK/stdout" 2> "$WORK/stderr" || status=$?
  if [ "$status" != 0 ]; then
    if [ "$1" = xcrun ] && [ "${2:-}" = notarytool ] && [ "${3:-}" = wait ] && plutil -lint "$WORK/stdout" >/dev/null 2>&1; then :
    else
      echo "$1 failed (exit $status)" >&2
      case "$1:${2:-}:${3:-}" in security:*|xcrun:notarytool:store-credentials|*/sign_update:*) ;; *) tail -c 8192 "$WORK/stderr" >&2 ;; esac
      return "$status"
    fi
  fi
  cat "$WORK/stdout"
  [ "$1" != codesign ] || cat "$WORK/stderr"
}
json_get() { plutil -extract "$2" raw -o - "$1"; }
json_new() { plutil -create xml1 "$1"; plutil -convert json "$1"; }
json_set() {
  local staging="$1.tmp"
  plutil -convert xml1 -o "$staging" "$1"
  plutil -replace "$2" -string "$3" "$staging" 2>/dev/null || plutil -insert "$2" -string "$3" "$staging"
  plutil -convert json "$staging"
  mv "$staging" "$1"
}
hash() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
# Public https root of the update host; signing writes feeds under it and publishing uploads there.
update_base() {
  local base=${OPENHOOT_UPDATE_BASE_URL:-}
  base=${base%/}
  [[ "$base" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~-]+)*$ ]] || fail 'OPENHOOT_UPDATE_BASE_URL must be an https URL'
  printf '%s' "$base"
}
finish() {
  local status=$?
  trap - EXIT
  if [ -n "${MOUNT:-}" ]; then command_capture hdiutil detach "$MOUNT" >/dev/null || status=1; fi
  if [ "${SETTING_UP:-false}" = true ] || [ "${CLEANUP_ON_EXIT:-false}" = true ]; then cleanup_credentials || status=1; fi
  rm -rf "$WORK"
  exit "$status"
}
