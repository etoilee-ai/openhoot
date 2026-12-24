#!/bin/bash
set -euo pipefail
set +x
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/lib/release.sh"
source "$ROOT/scripts/lib/package-provenance.sh"
source "$ROOT/scripts/release/metadata.sh"
source "$ROOT/scripts/release/credentials.sh"
source "$ROOT/scripts/release/notarize.sh"
source "$ROOT/scripts/release/sign.sh"
source "$ROOT/scripts/release/delta.sh"
source "$ROOT/scripts/release/update.sh"
main() {
  if [ "${1:-}" = plan ]; then shift; exec bash "$ROOT/scripts/release/plan.sh" "$@"; fi
  if [ "${1:-}:$#" = update-host:2 ]; then update_host "$2"; return; fi
  UUID_PATTERN='^[a-fA-F0-9]{8}-([a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$'
  case "${1:-}:$#" in :0|setup:1|cleanup:1|sign:4|appcast:3|publish-update:2) ;; *) fail 'Usage: release.sh [setup|cleanup|sign <input.zip> <output-directory> <receipt-directory>|appcast <signed.zip> <output-directory>|publish-update <update-directory>|update-host <preview|stable>|plan]' ;; esac
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-release.XXXXXX")
  if [ "$#" = 0 ]; then RUNNER_TEMP="$WORK"; fi
  if [ -z "${RUNNER_TEMP:-}" ]; then rm -rf "$WORK"; fail 'RUNNER_TEMP is required for explicit credential steps'; fi
  STATE="$RUNNER_TEMP/openhoot-apple-signing"; KEYCHAIN="$STATE/release.keychain-db"
  trap finish EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [ "$#" = 0 ]; then
    cd "$ROOT"
    local arch
    case "$(uname -m)" in arm64) arch=arm64 ;; x86_64) arch=x64 ;; *) fail 'Unsupported architecture' ;; esac
    local input="$ROOT/output/openhoot-macos-$arch.zip"
    [ -f "$input" ] || fail 'Build the package first: bash scripts/build.sh'
    setup
    CLEANUP_ON_EXIT=true
    sign "$input" "$ROOT/output/signed-assets" "$ROOT/output/signing-receipts"
    bash "$ROOT/scripts/check.sh" package "$ROOT/output/signed-assets/openhoot-macos-$arch.zip"
    return
  fi
  case "${1:-}:$#" in
    setup:1) setup ;; cleanup:1) cleanup_credentials ;; sign:4) sign "$2" "$3" "$4" ;;
    appcast:3) appcast "$2" "$3" ;; publish-update:2) publish_update "$2" ;;
    *) fail 'Usage: release.sh [setup|cleanup|sign <input.zip> <output-directory> <receipt-directory>|appcast <signed.zip> <output-directory>|publish-update <update-directory>|update-host <preview|stable>|plan]' ;;
  esac
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
