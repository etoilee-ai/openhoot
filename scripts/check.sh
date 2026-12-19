#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# CI checks release workflow contracts on Linux beside the macOS jobs.
contracts() {
  bash tests/ci-checks.sh
  bash tests/release-plan.sh
  bash tests/release-cutover.sh
  bash tests/release-allocation.sh
  bash tests/release-publish.sh
  bash tests/release-promote.sh
  bash tests/release-notify.sh
}
# OPENHOOT_TEST_SCOPE=ci runs only the fast Swift tests: it skips tests/local-only-tests.txt, runs
# the rest one at a time so each duration is its own, and fails when one took longer than 1 s.
swift_tests() {
  local helper=$1 suites=$2 scope=${OPENHOOT_TEST_SCOPE:-all}
  set --
  [ "$suites" = all ] || set -- --filter "$suites"
  case "$scope" in
    all) OPENHOOT_TEST_HELPER="$helper" bash scripts/lib/swift.sh test "$@" ;;
    ci)
      local skip
      skip=$(bash scripts/checks/local-only-tests.sh pattern)
      [ -z "$skip" ] || set -- --skip "$skip" "$@"
      OPENHOOT_TEST_HELPER="$helper" bash scripts/lib/swift.sh test --no-parallel "$@" |
        bash scripts/checks/local-only-tests.sh durations 1
      ;;
    *) echo "OPENHOOT_TEST_SCOPE must be ci or unset, not $scope" >&2; exit 2 ;;
  esac
}
native() {
  # The native App still vendors a pinned browser asset; website uses pnpm dependencies.
  local resource=packages/desktop/src/OpenHootPageRendering/Resources/tailwind-browser.js
  local expected=2d0753619d37bb4452761b874ffc6ae6429e9e051eb26f44c5ac83c7362fc7b1 actual bin core_build_info
  local suites=all
  actual=$(shasum -a 256 "$resource")
  [ "${actual%% *}" = "$expected" ] || { echo 'Pinned Tailwind resource changed' >&2; exit 1; }
  bash scripts/checks/architecture.sh
  bash tests/dev-launch.sh
  bash tests/dev-onboarding.sh
  bash tests/dev-signing.sh
  bash tests/desktop-processes.sh
  bash tests/affected-tests.sh
  bash tests/local-only-tests.sh
  node --test tests/build-info.test.mjs tests/dev-session.test.mjs tests/desktop/*.test.mjs
  # OPENHOOT_TEST_BASE limits the Swift suites to those the commits since that revision can affect.
  if [ -n "${OPENHOOT_TEST_BASE:-}" ]; then
    suites=$(bash scripts/checks/affected-tests.sh "$OPENHOOT_TEST_BASE")
  fi
  bash scripts/lib/swift.sh build --product OpenHootCore
  bin=$(bash scripts/lib/swift.sh build --show-bin-path)
  core_build_info=$(shasum -a 256 "$bin/OpenHootCore.build-info.json")
  case "$suites" in
    none) echo "No Swift suite is affected since $OPENHOOT_TEST_BASE" ;;
    *) swift_tests "$bin/OpenHootCore" "$suites" ;;
  esac
  bash scripts/checks/transport.sh "$bin/OpenHootCore"
  [ "$core_build_info" = "$(shasum -a 256 "$bin/OpenHootCore.build-info.json")" ] || {
    echo 'Building test harnesses changed the helper build identity' >&2; exit 1;
  }
  bash tests/release-sign.sh
  bash tests/release-update.sh
}
case "${1:-all}" in
  all) [ "$#" -le 1 ] || exit 2; contracts; native ;;
  contracts) [ "$#" = 1 ] || exit 2; contracts ;;
  native) [ "$#" = 1 ] || exit 2; native ;;
  architecture) shift; exec bash scripts/checks/architecture.sh "$@" ;;
  transport) shift; exec bash scripts/checks/transport.sh "$@" ;;
  package) shift; exec bash scripts/checks/package.sh "$@" ;;
  release) [ "$#" = 1 ] || exit 2; bash tests/release-sign.sh; exec bash tests/release-update.sh ;;
  *)
    echo 'Usage: check.sh [all|contracts|native|architecture|transport <helper>|package [zip]|release]' >&2
    exit 2
    ;;
esac
