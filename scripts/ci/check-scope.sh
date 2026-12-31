#!/bin/bash
# PR checkouts are merge commits. Their first parent is the base used for this run.
set -euo pipefail

# Only ordinary source and tests can reuse a fork's own run. Keep the build,
# test selection, smoke harnesses and other verification inputs under review.
fork_source() {
  case "$1" in
    */Package.swift|*/.*|*.config.*) return 1 ;;
    packages/core/src/*|packages/core/native/*|packages/connectors/src/*|packages/desktop/src/*)
      case "$1" in *.swift|*.c|*.cpp|*.h|*.m|*.mm|*.inc|*.html) return 0 ;; esac ;;
    tests/OpenHootAppTests/*.swift|tests/OpenHootCoreTests/*.swift|tests/OpenHootPageTests/*.swift|\
    packages/desktop/app/Resources/*.strings) return 0 ;;
  esac
  return 1
}

select_checks() {
  local file native=false
  while IFS= read -r -d '' file; do
    # Keep language checks even for a script outside its usual package.
    case "$file" in
      *.swift|*.sh|*.c|*.cpp|*.h|*.m|*.mm|*.js|*.mjs|*.cjs) native=true ;;
    esac
    case "$file" in
      README.md|AGENTS.md|CLAUDE.md|BUILD.md|CONTRIBUTING.md|SECURITY.md|THIRD_PARTY.md|\
      docs/*.md|docs/*.html|docs/images/*|.github/ISSUE_TEMPLATE/*|.github/pull_request_template.md|\
      .agents/skills/verify-openhoot/*.md|\
      packages/core/README.md|packages/connectors/README.md|packages/desktop/README.md) continue ;;
    esac
    if [ "${1:-}" = --fork ] && ! fork_source "$file"; then
      printf 'Fork verification does not cover %q.\n' "$file" >&2
      return 1
    fi
    native=true
  done
  printf 'native=%s\n' "$native"
}

if [ "${1:-}" = --fork ]; then
  select_checks --fork
elif [ "${GITHUB_EVENT_NAME:?}" = pull_request ]; then
  # Report both ends of moves. Keep filenames intact, including spaces and newlines.
  git diff --no-renames --name-only -z HEAD^1 HEAD -- | select_checks
else
  printf 'native=true\n'
fi
