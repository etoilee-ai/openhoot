#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
select_for() { bash scripts/checks/affected-tests.sh --files "$@" 2>/dev/null; }
expect() {
  local actual=$1 expected=$2
  [ "$actual" = "$expected" ] || { printf 'Expected %s, got %s\n' "$expected" "$actual" >&2; exit 1; }
}
expect_match() {
  local actual=$1 pattern=$2
  printf '%s' "$actual" | grep -Eq "$pattern" || {
    printf 'Expected a match for %s in %s\n' "$pattern" "$actual" >&2; exit 1;
  }
}
expect_no_match() {
  local actual=$1 pattern=$2
  if printf '%s' "$actual" | grep -Eq "$pattern"; then
    printf 'Unexpected %s in %s\n' "$pattern" "$actual" >&2; exit 1
  fi
}

expect "$(bash scripts/checks/affected-tests.sh HEAD 2>/dev/null)" none
expect "$(select_for docs/guides/ci.md packages/website/package.json)" none
expect "$(select_for packages/core/src/OpenHootLocalSpeech/Missing.swift Package.swift)" all
# The local-only list and its helper decide which tests CI runs.
expect "$(select_for tests/local-only-tests.txt)" all
expect "$(select_for scripts/checks/local-only-tests.sh)" all
expect "$(select_for tests/OpenHootCoreTests/CoreProblemTests.swift)" '^(OpenHootCoreTests\.(CoreProblemTests)/)'
# A helper without tests or a test resource can change any suite of its target.
expect "$(select_for tests/OpenHootCoreTests/CoreFixtureAssembly.swift)" '^(OpenHootCoreTests\.)'
expect "$(select_for tests/OpenHootAppTests/Resources/Missing.json)" '^(OpenHootAppTests\.)'
# A deleted test file runs its target, so remaining uses of what it declared are compiled.
expect "$(select_for tests/OpenHootCoreTests/Deleted.swift)" '^(OpenHootCoreTests\.)'
# Shared fixtures select the suites that name them.
expect_match "$(select_for tests/telemetry-catalog.json)" '^\^\(OpenHootCoreTests\\\.\([^)]*TelemetryCatalogTests'
expect_match "$(select_for tests/metrickit-payloads/deep-stack.json)" 'CrashDiagnosticsTests'
expect_no_match "$(select_for tests/fixtures/usage-events.json)" 'CrashDiagnosticsTests'
# A module change selects the importers of it and of every module depending on it.
views=$(select_for packages/desktop/src/OpenHootViews/Missing.swift)
expect_match "$views" 'OpenHootAppTests\\\.\('
expect_no_match "$views" 'OpenHootCoreTests'
expect_match "$(select_for packages/connectors/src/OpenHootConnectorExecution/MCPHeaderRelay.swift)" 'MCPHeaderRelayTests'
speech=$(select_for packages/core/src/OpenHootLocalSpeech/Missing.swift)
expect_match "$speech" 'OpenHootCoreTests\\\.\('
# CoreProblemTests scans every core source for problem codes.
expect_match "$speech" 'CoreProblemTests'
# A suite that launches the built helper is selected by a change to it, though none imports it.
service=$(select_for packages/core/src/OpenHootCoreService/Missing.swift)
expect_match "$service" 'OpenHootCoreTests\\\.\([^)]*OfflineHelperTests'
expect_no_match "$speech" 'ConnectorLibraryTests'
echo 'PASS affected Swift suite selection'
