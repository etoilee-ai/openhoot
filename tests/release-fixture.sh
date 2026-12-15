#!/bin/bash
# Real temporary Git repositories; no GitHub, Apple or provider requests.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-release-test.XXXXXX")
finish_fixture() {
  local status=$?
  if [ "$status" != 0 ] && [ -f "$WORK/errors" ]; then cat "$WORK/errors" >&2; fi
  rm -rf "$WORK"
  exit "$status"
}
trap finish_fixture EXIT
git init --bare -q -b main "$WORK/remote.git"
git init -q -b main "$WORK/repo"
cd "$WORK/repo"
git config user.name 'Release Test'
git config user.email release-test@example.invalid
git config commit.gpgsign false
git config tag.gpgsign false
mkdir -p scripts/release docs/guides "$WORK/bin"
cp "$ROOT"/scripts/release/{allocate.sh,metadata.sh,publish.sh,promote.sh,notify.sh,dispatch.sh} scripts/release/
printf '215 2026.10.4\n' > scripts/release/build-floor
printf 'Synthetic installation notes.\n' > docs/guides/release-install.md
git add scripts docs
git commit -qm 'Synthetic release source'
git remote add origin "$WORK/remote.git"
git push -qu origin main
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main GITHUB_RUN_ID=1001
export GITHUB_STEP_SUMMARY="$WORK/summary.md"
export FIXTURE_TIME=2026-11-14T07:30:45Z
cat > "$WORK/bin/date" <<'STUB'
#!/bin/bash
printf '%s\n' "$FIXTURE_TIME"
STUB
chmod +x "$WORK/bin/date"
export PATH="$WORK/bin:$PATH"
allocate() { bash scripts/release/allocate.sh "$@" 2>"$WORK/errors"; }
# What actions/checkout leaves on a runner dispatched on a reservation tag: after fetching every tag it
# refetches `+<commit>:<ref>`, so the annotated reservation becomes a lightweight tag (2026-11-15, build 237).
checkout_reservation() {
  git -c protocol.version=2 fetch -q --no-tags origin "+$GITHUB_SHA:$GITHUB_REF"
  [ "$(git cat-file -t "$GITHUB_REF")" = commit ]
}
field() { sed -n "s/^$1=//p"; }
reject() {
  if "$@" >"$WORK/unexpected" 2>"$WORK/errors"; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
