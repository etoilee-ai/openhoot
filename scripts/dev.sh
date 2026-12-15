#!/bin/bash
# Opens OpenHoot.app through LaunchServices, so macOS attributes the microphone to the app and not
# to the terminal. Development switches are passed on when set:
#   OPENHOOT_CORE_PORT=<port>  attach to a core on another port and never start one
#   OPENHOOT_NO_MIC=1          never open the microphone;  OPENHOOT_NO_MIC=tone  send a test tone instead
#   OPENHOOT_FORCE_PILL=1      draw the no-notch pill on this screen
#   OPENHOOT_REDUCE_MOTION=1   behave as with the system's Reduce Motion setting
#   OPENHOOT_PORT, OPENHOOT_HOME   the core's own settings; the app follows the port and hands both on
set -euo pipefail
cd "$(dirname "$0")/.."
APP=output/OpenHoot.app
case "$#:${1:-}" in
  0:) bash scripts/build.sh --stop-running-app ;;
  1:--onboarding)
    source scripts/verify/reset-onboarding.sh
    check_onboarding_scope
    OPENHOOT_ENV=dev bash scripts/build.sh --stop-running-app
    reset_dev_onboarding
    # Launch with the normal Dev defaults, without forwarding capture or diagnostic overrides.
    exec open -n --env "PATH=$PATH" "$APP"
    ;;
  *) echo "Usage: $0 [--onboarding]" >&2; exit 2 ;;
esac

ARGS=(--env "PATH=$PATH")
for NAME in OPENHOOT_CORE_PORT OPENHOOT_NO_MIC OPENHOOT_FORCE_PILL OPENHOOT_REDUCE_MOTION OPENHOOT_PORT OPENHOOT_HOME OPENHOOT_TRACE_REQUESTS OPENHOOT_TRACE_MAX_BYTES; do
  if [ -n "${!NAME:-}" ]; then ARGS+=(--env "$NAME=${!NAME}"); fi
done
# macOS ships bash 3.2, where an empty array counts as unset under `set -u`.
# Distinct checkouts can share a bundle ID; the App's atomic home lease handles duplicates.
open -n ${ARGS[@]+"${ARGS[@]}"} "$APP"
