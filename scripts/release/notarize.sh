#!/bin/bash
notarize() {
  local path=$1 receipt=$2 id status
  [ ! -e "$receipt" ] || fail 'Notary receipt exists; reconcile the earlier submission before retrying'
  json_new "$receipt"; json_set "$receipt" archive "$(basename "$path")"; json_set "$receipt" sha256 "$(hash "$path")"; json_set "$receipt" status submission-started
  command_capture xcrun notarytool submit "$path" "${AUTH[@]}" --output-format json > "$WORK/submission.json"
  id=$(json_get "$WORK/submission.json" id)
  [[ "$id" =~ $UUID_PATTERN ]] || fail 'No valid notary ID; inspect receipt before retrying'
  json_set "$receipt" id "$id"; json_set "$receipt" status submitted
  if ! command_capture xcrun notarytool wait "$id" "${AUTH[@]}" --timeout 20m --output-format json > "$WORK/completion.json"; then
    command_capture xcrun notarytool log "$id" "${AUTH[@]}" "${receipt%.json}.log.json" >/dev/null || true
    fail 'Notary wait failed; inspect saved submission ID'
  fi
  status=$(json_get "$WORK/completion.json" status) || status=unknown
  json_set "$receipt" status "$status"
  if [ "$status" != Accepted ]; then
    local message="Notarization was not Accepted ($status); inspect receipt"
    command_capture xcrun notarytool log "$id" "${AUTH[@]}" "${receipt%.json}.log.json" >/dev/null || message="$message; log retrieval failed"
    fail "$message"
  fi
  command_capture xcrun notarytool log "$id" "${AUTH[@]}" "${receipt%.json}.log.json" >/dev/null
}
staple() {
  local attempt
  # Both commands fetch the ticket from Apple, so a dropped connection retries either one (exit 68).
  for attempt in 1 2 3 4 5 6; do
    if command_capture xcrun stapler staple "$1" >/dev/null && command_capture xcrun stapler validate "$1" >/dev/null; then
      return
    fi
    [ "$attempt" != 6 ] || fail 'Stapling failed'
    sleep 10
  done
}
