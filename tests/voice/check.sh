#!/bin/bash
# A single non-production test entry point. The default never opens a browser.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "$#" -gt 1 ]; then
  echo "Usage: bash tests/voice/check.sh [loop|browser|again|routing|probe|dual|live|dual-live]" >&2
  exit 2
fi
# Don't hold SwiftPM's build lock during a long model run. Only the browser
# suite runs directly. The Swift wrapper still builds and validates the code.
run_browser_case() {
  local bundle="output/swift/debug/OpenHootAppTests.xctest"
  if [ -x "$bundle/Contents/MacOS/OpenHootAppTests" ]; then
    xcrun xctest -XCTest "OpenHootAppTests.VoiceBrowserTests/$1" "$bundle"
  else
    bash scripts/lib/swift.sh test --skip-build --filter "VoiceBrowserTests.$1"
  fi 2>&1 | awk -v name="$1" '
    /Displaying process arguments and environment/ { hide = 1 }
    !hide { print; fflush() }
    /Test Case .* passed/ && index($0, name) { ok = 1 }
    END {
      if (!ok) {
        print "No passing result for " name ". Check the error or refresh the test build."
        exit 1
      }
    }'
}

unset OPENHOOT_BROWSER_CHECK OPENHOOT_DUAL_PROBE
case "${1:-loop}" in
  loop)
    filter='VoiceDecisionTests|VoiceFeedbackLoopTests|VoiceLoopbackTests|VoiceDirectiveTests|VoiceLine|VoiceStrokeTests|VoiceOverviewPreferenceTests|VoiceASRPauseTests|VoiceMultipleCommandTests|VoiceInputFenceTests|VoiceFreshTargetTests|VoiceCompactClickTests|DirectVoiceTests|VoiceSocketTests|VoicePicturesTests|WindowMotionTests|ComputerUseTests|ComputerUseInterruptionTests|DesktopVoiceSchedulingTests'
    ;;
  browser)
    node --test tests/voice/audit.test.mjs
    filter='VoiceBrowserTests.testOffline'
    export OPENHOOT_BROWSER_CHECK=offline
    ;;
  again)
    echo "Using the last test build. Run browser after changing Swift."
    export OPENHOOT_BROWSER_CHECK=offline
    node --test tests/voice/audit.test.mjs
    run_browser_case testOfflineVideoAndInput
    run_browser_case testOfflineLoopThroughBrowserAndSocket
    exit 0
    ;;
  routing|probe|dual)
    if [ -n "${CI:-}" ]; then
      echo "Live voice verification is local only." >&2
      exit 2
    fi
    if [ "$1" = routing ]; then
      echo "Uses up to seven synthetic ChatGPT sends for stream routing and prewarm continuation."
      export OPENHOOT_BROWSER_CHECK=routing
      exec bash scripts/lib/swift.sh test --filter VoiceRoutingTests.testSignedRouting
    fi
    if [ "$1" = dual ]; then
      echo "Uses two synthetic text requests, one on each of two ChatGPT WebSockets."
      export OPENHOOT_BROWSER_CHECK=dual
      exec bash scripts/lib/swift.sh test --filter VoiceConcurrencyTests.testTerraSockets
    fi
    echo "Uses a ChatGPT subscription for two synthetic text requests on one WebSocket."
    export OPENHOOT_BROWSER_CHECK=probe
    exec bash scripts/lib/swift.sh test --filter VoiceConcurrencyTests.testTerraLanes
    ;;
  live|dual-live)
    if [ -n "${CI:-}" ]; then
      echo "Live voice verification is local only." >&2
      exit 2
    fi
    echo "Uses a ChatGPT subscription and sends the test goal and isolated game images."
    bash scripts/lib/swift.sh test --filter VoiceFeedbackLoopTests
    if [ "$1" = dual-live ]; then
      echo "Adds two synthetic text requests before the game, outside OPENHOOT_GAME_LIMIT."
      export OPENHOOT_DUAL_PROBE=1
    fi
    export OPENHOOT_BROWSER_CHECK=terra
    run_browser_case testTerraWithIsolatedBrowser
    exit 0
    ;;
  *)
    echo "Usage: bash tests/voice/check.sh [loop|browser|again|routing|probe|dual|live|dual-live]" >&2
    exit 2
    ;;
esac
exec bash scripts/lib/swift.sh test --filter "$filter"
