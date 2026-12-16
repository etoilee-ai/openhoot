#!/bin/bash
# Bind the archive digest to the source revision captured by build.sh.
build_source_state() {
  {
    git status --porcelain
    git diff --binary HEAD
    git ls-files --others --exclude-standard -z | while IFS= read -r -d '' path; do
      if [ -L "$path" ]; then
        # Fingerprint the link itself, including links to shared resource directories.
        readlink "$path" | git hash-object --stdin || return 1
      else
        git hash-object --no-filters -- "$path" || return 1
      fi
    done
  } | shasum -a 256 | cut -d ' ' -f 1
}
require_build_source_state() {
  [ "$(git rev-parse HEAD)" = "$1" ] && [ "$(build_source_state)" = "$2" ] || {
    echo 'Source changed during build; rebuild before signing' >&2
    return 1
  }
}
capture_build_source_state() {
  BUILD_COMMIT=$(git rev-parse HEAD)
  BUILD_SOURCE_STATE=$(build_source_state)
  BUILD_DIRTY=false
# shellcheck disable=SC2034 # BUILD_DIRTY is a build result read by the desktop packager.
  [ -z "$(git status --porcelain)" ] || BUILD_DIRTY=true
  # Bracket the dirty observation, including edits made before compilation begins.
  require_build_source_state "$BUILD_COMMIT" "$BUILD_SOURCE_STATE"
}
write_build_record() {
  local archive=$1 commit=$2 dirty=$3 record="$1.build.json"
  plutil -create xml1 "$record.tmp"
  plutil -insert commit -string "$commit" "$record.tmp"
  plutil -insert sha256 -string "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" "$record.tmp"
  plutil -insert dirty -bool "$dirty" "$record.tmp"
  plutil -convert json "$record.tmp"
  mv "$record.tmp" "$record"
}
read_build_commit() {
  local archive=$1 record="$1.build.json" commit digest dirty
  commit=$(plutil -extract commit raw -expect string -o - "$record") || return 1
  digest=$(plutil -extract sha256 raw -expect string -o - "$record") || return 1
  dirty=$(plutil -extract dirty raw -expect bool -o - "$record") || return 1
  [[ "$commit" =~ ^[a-fA-F0-9]{40}$ ]] && [ "$dirty" = false ] &&
    [ "$digest" = "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" ] || {
      echo 'Build record requires a clean source revision and matching archive digest; rebuild before signing' >&2
      return 1
    }
  if [ -n "${GITHUB_SHA:-}" ] && [ "$GITHUB_SHA" != "$commit" ]; then
    echo 'Build source commit does not match GITHUB_SHA' >&2
    return 1
  fi
  printf '%s\n' "$commit"
}
