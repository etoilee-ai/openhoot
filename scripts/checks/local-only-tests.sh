#!/bin/bash
# CI runs only fast Swift tests. tests/local-only-tests.txt lists the slow ones, which run locally.
#   pattern            a `swift test --skip` regular expression that matches every listed test
#   durations LIMIT    copies `swift test` output from stdin to stdout, then fails when a test
#                      outside the list took longer than LIMIT seconds
set -euo pipefail
LIST="$(cd "$(dirname "$0")/../.." && pwd)/tests/local-only-tests.txt"

entries() {
  grep -v -e '^#' -e '^[[:space:]]*$' "$LIST" || true
}

# swift-testing compares the expression with an identifier that can go on past the test's name,
# so each alternative ends at a slash or at the end of the identifier.
pattern() {
  local alternatives
  alternatives=$(entries | sed 's/[][\.*^$(){}+?|]/\\&/g' | paste -sd '|' -)
  # An empty list has no pattern: an empty one would skip every test.
  [ -z "$alternatives" ] || printf '^(%s)(/|$)\n' "$alternatives"
}

durations() {
  awk -v limit="$1" '
    { print; fflush() }
    /Test Case .* passed \([0-9.]+ seconds\)/ {
      name = $0; sub(/^.*Test Case .-\[/, "", name); sub(/\]. passed.*$/, "", name)
      seconds = $0; sub(/^.* passed \(/, "", seconds); sub(/ seconds\).*$/, "", seconds)
      check(name, seconds)
    }
    / Test .* passed after [0-9.]+ seconds/ && !/ Test run with / {
      name = $0; sub(/^.* Test /, "", name); sub(/ passed after.*$/, "", name)
      seconds = $0; sub(/^.* passed after /, "", seconds); sub(/ seconds.*$/, "", seconds)
      check(name, seconds)
    }
    function check(name, seconds) {
      if (seconds + 0 > limit + 0) slow[++count] = sprintf("  %6.2f s  %s", seconds, name)
    }
    END {
      if (count == 0) exit 0
      printf "These tests took longer than %s s. Make them faster or add them to tests/local-only-tests.txt:\n", limit > "/dev/stderr"
      for (i = 1; i <= count; i++) print slow[i] > "/dev/stderr"
      exit 1
    }'
}

case "${1:-}" in
  pattern) [ "$#" = 1 ] || exit 2; pattern ;;
  durations) [ "$#" = 2 ] || exit 2; durations "$2" ;;
  *)
    echo 'Usage: local-only-tests.sh pattern | durations <seconds>' >&2
    exit 2
    ;;
esac
