#!/bin/bash
# Prints the `swift test --filter` for the Swift suites a change can affect: `all`, `none` or an
# expression (see affected-tests.swift). The change is the commits since the merge base with the
# given revision, or the listed repository paths.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "${1:-}" = --files ]; then
  shift
else
  base=${1:?Usage: affected-tests.sh <base revision> | --files <path>...}
  # Without rename detection a move lists both paths, so the old owner counts as changed too.
  changed=$(git diff --name-only --no-renames "$base...HEAD")
  set --
  while IFS= read -r file; do
    if [ -n "$file" ]; then set -- "$@" "$file"; fi
  done <<LIST
$changed
LIST
fi
bash scripts/lib/swift.sh package dump-package | swift scripts/checks/affected-tests.swift "$@"
