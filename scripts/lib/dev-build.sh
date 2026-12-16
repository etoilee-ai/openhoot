#!/bin/bash
# Run only as the leader of the private build group created by dev-session.mjs.
set -euo pipefail

# The launcher holds the other end of fd 3. EOF also covers a SIGKILL, when the
# launcher cannot forward a signal. Bash keeps the group leader's $$ in a subshell.
: <&3
(IFS= read -r _ <&3 || kill -TERM -- "-$$") &
watcher=$!
exec 3<&-
trap 'kill "$watcher" 2>/dev/null || true' EXIT

if [ "${1:-}" = --onboarding ]; then
  source scripts/verify/reset-onboarding.sh
  check_onboarding_scope
fi
bash scripts/build.sh --dev
if [ "${1:-}" = --onboarding ]; then reset_dev_onboarding; fi
