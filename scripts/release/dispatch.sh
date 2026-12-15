#!/bin/bash
# Trigger the remote workflow; no local build or Apple credentials.
set -euo pipefail
[ "$#" = 1 ] || { echo 'Usage: dispatch.sh preview|stable' >&2; exit 2; }
case "$1" in preview|stable) ;; *) echo 'Expected preview or stable' >&2; exit 2 ;; esac
exec gh workflow run release.yml --repo etoilee-ai/openhoot --ref main -f "channel=$1"
