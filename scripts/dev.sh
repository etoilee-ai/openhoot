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
ARGS=(--env "PATH=$PATH")
case "$#:${1:-}" in
  0:)
    for NAME in OPENHOOT_CORE_PORT OPENHOOT_NO_MIC OPENHOOT_FORCE_PILL OPENHOOT_REDUCE_MOTION OPENHOOT_PORT OPENHOOT_HOME OPENHOOT_TRACE_REQUESTS OPENHOOT_TRACE_MAX_BYTES; do
      if [ -n "${!NAME:-}" ]; then ARGS+=(--env "$NAME=${!NAME}"); fi
    done
    ;;
  1:--onboarding) ;; # Keep the normal Dev defaults for the first setup step.
  *) echo "Usage: $0 [--onboarding]" >&2; exit 2 ;;
esac
exec node scripts/lib/dev-session.mjs --build "$@" "${ARGS[@]}" output/OpenHoot.app
