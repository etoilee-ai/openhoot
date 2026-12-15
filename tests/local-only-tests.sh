#!/bin/bash
# Checks tests/local-only-tests.txt and the CI helpers built from it, without building Swift.
set -euo pipefail
cd "$(dirname "$0")/.."
list=tests/local-only-tests.txt
helper=scripts/checks/local-only-tests.sh
entries=$(grep -v -e '^#' -e '^[[:space:]]*$' "$list" || true)

fail() {
  echo "local-only-tests: $1" >&2
  exit 1
}

if [ -n "$entries" ]; then
  [ "$entries" = "$(printf '%s\n' "$entries" | LC_ALL=C sort -u)" ] || fail "$list is not sorted and unique"
  printf '%s\n' "$entries" | grep -Ev '^[A-Za-z]+Tests\.[A-Za-z0-9_]+/[A-Za-z0-9_]+(\([A-Za-z0-9_:]*\))?$' &&
    fail "the lines above are not Target.Suite/test identifiers"

  # A listed test that no longer exists only leaves a line that skips nothing, so it is reported
  # without failing the check.
  printf '%s\n' "$entries" | while IFS= read -r entry; do
    target=${entry%%.*}
    rest=${entry#*.}
    name=${rest#*/}
    name=${name%%(*}
    [ -d "tests/$target" ] || fail "$entry names a missing test target"
    grep -rqE "func ${name}[(<]" "tests/$target" || echo "warning: $entry is listed in $list but not found" >&2
  done
else
  # Nothing to skip: no pattern, which would otherwise skip every test.
  [ -z "$(bash "$helper" pattern)" ] || fail "an empty list gave a skip pattern"
fi

# The helper's skips, from a sample list beside a copy of it.
mkdir -p output
fixture=$(mktemp -d "$PWD/output/local-only-tests.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/scripts/checks" "$fixture/tests"
cp "$helper" "$fixture/scripts/checks/"
printf '%s\n' '# sample' 'OpenHootAppTests.SampleTests/waits(count:)' 'OpenHootCoreTests.CoreTests/testSlow' > "$fixture/tests/local-only-tests.txt"
pattern=$(bash "$fixture/$helper" pattern)
[ "$pattern" = '^(OpenHootAppTests\.SampleTests/waits\(count:\)|OpenHootCoreTests\.CoreTests/testSlow)(/|$)' ] ||
  fail "unexpected skip pattern: $pattern"

fast="Test Case '-[OpenHootCoreTests.CoreTests testFast]' passed (0.120 seconds).
✔ Test quick() passed after 0.300 seconds."
slow="Test Case '-[OpenHootCoreTests.CoreTests testSlow]' passed (1.500 seconds).
✔ Test waits(count:) with 3 test cases passed after 2.000 seconds.
✔ Suite Waiting passed after 9.000 seconds.
✔ Test run with 4 tests in 1 suite passed after 9.000 seconds."
[ "$(printf '%s\n' "$fast" | bash "$helper" durations 1)" = "$fast" ] || fail "fast output was not passed through"
if report=$(printf '%s\n' "$slow" | bash "$helper" durations 1 2>&1 >/dev/null); then
  fail "slow tests passed the duration limit"
fi
case "$report" in
  *OpenHootCoreTests.CoreTests\ testSlow*'waits(count:) with 3 test cases'*) ;;
  *) fail "unexpected duration report: $report" ;;
esac
case "$report" in
  *Suite* | *'Test run'*) fail "suite or run totals were reported: $report" ;;
esac
echo "local-only test list OK"
