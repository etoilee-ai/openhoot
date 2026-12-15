#!/bin/bash
# Drive an isolated copy of the built OpenHoot Dev App. Bash 3.2; macOS system tools only.
#   openhoot-verify.sh launch [--menu-only] | doctor | ax <args> | menu [item] | snapshot <name> | note <text>
#                   path home|evidence|app|pid | wait-exit [seconds] | stop | cleanup
# Every run copies output/OpenHoot.app to output/verify/runs/<id>/OpenHoot.app with its own OPENHOOT_HOME, so the
# executable path identifies this run's processes. Evidence lives in output/verify/evidence/<id>/ and
# survives cleanup. Never signals a process whose executable is not this run's copy.
# Launch options: OPENHOOT_VERIFY_LANGUAGE=en|zh-Hans (default en) pins the interface language for this
# launch only; OPENHOOT_VERIFY_ENV="NAME=value ..." adds App environment values (data and microphone
# settings cannot be overridden); OPENHOOT_VERIFY_APP picks another built OpenHoot.app.
set -euo pipefail
umask 077
# The App inherits the caller's PATH to find Codex/Claude; this script prefers the system tools.
APP_PATH=$PATH
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
TOOLS=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$TOOLS/../.." && pwd -P)
BASE="$ROOT/output/verify"
SOURCE_APP=${OPENHOOT_VERIFY_APP:-$ROOT/output/OpenHoot.app}
LANGUAGE=${OPENHOOT_VERIFY_LANGUAGE:-en}
DOMAIN=ai.adastralab.openhoot.dev
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
source "$ROOT/scripts/lib/desktop-processes.sh"

die() { echo "openhoot-verify: $*" >&2; exit 1; }
now() { /bin/date '+%Y-%m-%dT%H:%M:%S%z'; }

load_run() {
  RUN_ID=${OPENHOOT_VERIFY_RUN:-}
  if [ -z "$RUN_ID" ] && [ -f "$BASE/current" ]; then RUN_ID=$(cat "$BASE/current"); fi
  [ -n "$RUN_ID" ] || die "no current run; start one with: $0 launch"
  [[ "$RUN_ID" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]] || die "invalid run ID"
  RUN="$BASE/runs/$RUN_ID"
  EVIDENCE="$BASE/evidence/$RUN_ID"
  APP="$RUN/OpenHoot.app"
  EXECUTABLE="$APP/Contents/MacOS/OpenHoot"
  HELPER="$APP/Contents/MacOS/OpenHootCore"
  OPENHOOT_HOME_DIR="$RUN/home"
  [ -d "$EVIDENCE" ] || die "run $RUN_ID has no evidence directory"
  PID=
  [ ! -f "$RUN/pid" ] || PID=$(cat "$RUN/pid")
}

journal() { printf '%s %s\n' "$(now)" "$*" >> "$EVIDENCE/journal.txt"; }

# The App PID only while it still runs this run's executable; a stale or reused PID is never trusted.
live_pid() {
  [ -n "$PID" ] || return 1
  [ "$(ps -ww -p "$PID" -o comm= 2>/dev/null || true)" = "$EXECUTABLE" ]
}

ax_tool() {
  local source="$TOOLS/openhoot-ax.swift" digest tool
  digest=$(shasum -a 256 "$source" | cut -c1-16)
  tool="$BASE/tools/openhoot-ax-$digest"
  if [ ! -x "$tool" ]; then
    mkdir -p "$BASE/tools"
    swiftc -O "$source" -o "$tool.tmp" >&2 && mv -f "$tool.tmp" "$tool"
  fi
  printf '%s\n' "$tool"
}

plist() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null || echo '-'; }

# Every Dev copy shares one preferences domain. Compare digests without saving the preferences.
preference_digest() {
  defaults export "$DOMAIN" - 2>/dev/null | shasum -a 256 | cut -d ' ' -f 1 || true
}

other_app_processes() {
  # Everything named OpenHoot/OpenHootCore that this run did not start; listed, never signalled.
  ps -ww -axo pid=,comm= | awk -v run="$BASE/runs/" '
    $0 ~ /\/Contents\/MacOS\/(OpenHoot|OpenHootCore)$/ && index($0, run) == 0 { print }'
}

launch() {
  local preferences=(-openhoot.interfaceLanguage "$LANGUAGE")
  case "$#:${1:-}" in
    0:) preferences+=(-openhoot.onboardingCompleted NO) ;;
    1:--menu-only) preferences+=(-openhoot.onboardingCompleted YES) ;;
    *) die "usage: $0 launch [--menu-only]" ;;
  esac
  # Skip automatic installation and keep manual download requests local to this launch.
  preferences+=(-openhoot.onboardingModelsRequested YES -openhoot.onboardingDownload '{}')
  [ -x "$SOURCE_APP/Contents/MacOS/OpenHoot" ] || die "missing $SOURCE_APP; build it with: bash scripts/build.sh"
  [ "$(plist "$SOURCE_APP" CFBundleIdentifier)" = "$DOMAIN" ] &&
    [ "$(plist "$SOURCE_APP" OpenHootEnvironment)" = development ] ||
    die "$SOURCE_APP is not a local development build ($DOMAIN); refusing to drive another identity"
  # A run directory exists until its cleanup, whether its App still runs, crashed or never started.
  local leftover
  leftover=$(ls "$BASE/runs" 2> /dev/null | head -n 1 || true)
  [ -z "$leftover" ] || die "run $leftover was not cleaned up; run: OPENHOOT_VERIFY_RUN=$leftover $0 cleanup"
  local pair
  case "$LANGUAGE" in
    en | zh-Hans) ;;
    *) die "OPENHOOT_VERIFY_LANGUAGE must be en or zh-Hans" ;;
  esac
  local extra=()
  for pair in ${OPENHOOT_VERIFY_ENV:-}; do
    case "$pair" in
      OPENHOOT_HOME=* | OPENHOOT_MODEL_HOME=* | OPENHOOT_PORT=* | OPENHOOT_CORE_PORT=* | OPENHOOT_NO_MIC=*)
        die "OPENHOOT_VERIFY_ENV may not override ${pair%%=*}" ;;
      *=*) extra+=(--env "$pair") ;;
      *) die "OPENHOOT_VERIFY_ENV entries must be NAME=value" ;;
    esac
  done
  RUN_ID=$(/bin/date '+%Y%m%d-%H%M%S')-$$
  RUN="$BASE/runs/$RUN_ID"
  EVIDENCE="$BASE/evidence/$RUN_ID"
  APP="$RUN/OpenHoot.app"
  EXECUTABLE="$APP/Contents/MacOS/OpenHoot"
  OPENHOOT_HOME_DIR="$RUN/home"
  mkdir -p "$RUN" "$EVIDENCE" "$OPENHOOT_HOME_DIR"
  chmod 700 "$OPENHOOT_HOME_DIR"
  ditto "$SOURCE_APP" "$APP"
  printf '%s\n' "$RUN_ID" > "$BASE/current"
  {
    echo "run=$RUN_ID"
    echo "source_app=$SOURCE_APP"
    echo "commit=$(plist "$APP" OpenHootSourceCommit) dirty=$(plist "$APP" OpenHootSourceDirty)"
    echo "head=$(git -C "$ROOT" rev-parse HEAD)"
    echo "openhoot_home=$OPENHOOT_HOME_DIR"
    echo "language=$LANGUAGE"
  } > "$EVIDENCE/run.txt"
  preference_digest > "$EVIDENCE/preferences.sha256"
  other_app_processes > "$EVIDENCE/other-openhoot-before.txt"
  "$(ax_tool)" front > "$EVIDENCE/front-before.txt"
  # LaunchServices starts a new copy in the background. Onboarding brings its own window forward.
  # Language and onboarding overrides apply to this process only, even after earlier setup.
  open -n -g --stdout "$EVIDENCE/app.stdout" --stderr "$EVIDENCE/app.stderr" \
    --env "PATH=$APP_PATH" --env "OPENHOOT_HOME=$OPENHOOT_HOME_DIR" --env OPENHOOT_PORT=0 --env OPENHOOT_NO_MIC=1 \
    ${extra[@]+"${extra[@]}"} \
    "$APP" --args "${preferences[@]}"
  journal "launch $APP"
  local attempts=0
  PID=
  while [ -z "$PID" ]; do
    PID=$(openhoot_desktop_pids "$EXECUTABLE" | head -n 1)
    [ -n "$PID" ] && break
    [ "$attempts" -lt 60 ] || die "the App did not start; see $EVIDENCE/app.stderr"
    sleep 0.5
    attempts=$((attempts + 1))
  done
  printf '%s\n' "$PID" > "$RUN/pid"
  echo "pid=$PID" >> "$EVIDENCE/run.txt"
  # After onboarding the main window stays closed. Both launch paths install the application menu.
  if ! "$(ax_tool)" wait "$PID" AXMenuBarItem "OpenHoot Dev" 30 > "$EVIDENCE/ready.txt"; then
    journal "launch not ready"
    die "pid $PID never installed the OpenHoot Dev application menu; run: $0 doctor"
  fi
  "$(ax_tool)" front > "$EVIDENCE/front-after-launch.txt"
  journal "ready pid=$PID $(cat "$EVIDENCE/ready.txt")"
  echo "run=$RUN_ID pid=$PID home=$OPENHOOT_HOME_DIR"
  echo "evidence=$EVIDENCE"
}

doctor() {
  load_run
  local status=0 tool helpers lock
  tool=$(ax_tool)
  echo "run $RUN_ID"
  if live_pid; then echo "ok    app pid $PID runs $EXECUTABLE"; else echo "FAIL  app pid ${PID:-?} is not running this run's copy"; status=1; fi
  echo "info  build commit=$(plist "$APP" OpenHootSourceCommit) dirty=$(plist "$APP" OpenHootSourceDirty) id=$(plist "$APP" CFBundleIdentifier) env=$(plist "$APP" OpenHootEnvironment)"
  echo "info  checkout HEAD=$(git -C "$ROOT" rev-parse HEAD)"
  # Compared with this run's copy, which ditto stamped with the build's own modification times.
  local sources="Package.swift Package.resolved packages/core packages/connectors packages/desktop"
  local built dirty changed file stale="" compiled="" undated=""
  built=$(plist "$APP" OpenHootSourceCommit)
  dirty=$(plist "$APP" OpenHootSourceDirty)
  if [ "$built" = - ] || ! git -C "$ROOT" cat-file -e "$built^{commit}" 2> /dev/null; then
    echo "WARN  cannot tell which commit this run's App was built from ($built); rebuild before trusting it"
  else
    # Every source that now differs from the build commit, committed or not, tracked or new.
    # shellcheck disable=SC2086
    changed=$(cd "$ROOT" && { git diff --name-only "$built" -- $sources; git ls-files --others --exclude-standard -- $sources; })
    for file in $changed; do
      # A clean build compiled exactly its commit. A dirty build compiled the working tree as it was, and
      # records only the commit: a file last written before the build is in the App, one written after is
      # not, and a deletion leaves nothing to date.
      if [ "$dirty" != true ]; then stale="$stale $file"
      elif [ ! -e "$ROOT/$file" ]; then undated="$undated $file"
      elif [ "$ROOT/$file" -nt "$APP/Contents/Info.plist" ]; then stale="$stale $file"
      else compiled="$compiled $file"
      fi
    done
    [ -z "$stale" ] || echo "WARN  sources changed after this run's App was built from $built (dirty=$dirty); rebuild:$stale"
    [ -z "$compiled" ] || echo "info  built from a dirty tree at $built; these differ from it but predate the build, so the App has them:$compiled"
    [ -z "$undated" ] || echo "info  deleted since $built; the build does not record when, so rebuild if any was deleted after it:$undated"
  fi
  lock="$OPENHOOT_HOME_DIR/.runtime/app.lock"
  if [ -f "$lock" ] && grep -Fq "\"pid\":$PID," "$lock"; then echo "ok    $lock is held by pid $PID"
  else echo "WARN  $lock does not name pid ${PID:-?}: $(tr -d '\n' < "$lock" 2>/dev/null | cut -c1-200)"; fi
  helpers=$(openhoot_desktop_pids "$HELPER" | tr '\n' ' ')
  if [ -n "$helpers" ]; then
    echo "info  core helper pid(s) $helpers"
    for pid in $helpers; do
      lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null |
        awk 'NR>1 {print "info  core listens on " $9 " (curl http://" $9 "/health)"}' || true
    done
  else echo "WARN  no local core helper"; fi
  if live_pid; then
    lsof -nP -a -p "$PID" -i 2>/dev/null | awk 'NR>1 {print "info  app socket " $8 " " $9 " " $10}' || true
    "$tool" windows "$PID" | awk '$3 == "onscreen=true" {print "info  window " $0}' || true
  fi
  "$tool" trust | sed 's/^/info  /'
  local front
  front=$("$tool" front)
  case "$front" in
    "pid=$PID "*) echo "WARN  this run's App is frontmost (it took focus): $front" ;;
    *) echo "ok    focus stays with $front" ;;
  esac
  lsof -nP -iTCP:47601 -sTCP:LISTEN 2>/dev/null |
    awk 'NR>1 {print "info  port 47601 owned by " $1 " pid " $2 " (not ours, never touched)"}' || true
  other_app_processes | sed 's/^/info  not ours, never touched: /' || true
  journal "doctor status=$status"
  return "$status"
}

ax() {
  load_run
  live_pid || die "app pid ${PID:-?} is not running; run: $0 doctor"
  local tool sub=${1:-} args="$*" result=0
  tool=$(ax_tool)
  case "$sub" in
    trust | front) "$tool" "$@" || result=$? ;;
    tree | find | wait | press | windows) shift; "$tool" "$sub" "$PID" "$@" || result=$? ;;
    *) die "usage: $0 ax tree [depth] | find|wait|press <role> <name> | windows | trust | front" ;;
  esac
  journal "ax $args -> $result"
  return "$result"
}

menu() {
  load_run
  live_pid || die "app pid ${PID:-?} is not running; run: $0 doctor"
  local name result=0
  name=menu-$(/bin/date '+%H%M%S')-$$
  "$(ax_tool)" menu "$PID" "$@" | tee "$EVIDENCE/$name.txt" || result=$?
  journal "menu ${1:-(list)} -> $result ($name.txt)"
  return "$result"
}

snapshot() {
  load_run
  local name=${1:?usage: $0 snapshot <name>} tool id
  live_pid || die "app pid ${PID:-?} is not running; run: $0 doctor"
  tool=$(ax_tool)
  "$tool" tree "$PID" > "$EVIDENCE/$name.ax.txt"
  "$tool" windows "$PID" > "$EVIDENCE/$name.windows.txt"
  lsof -nP -a -p "$PID" -i > "$EVIDENCE/$name.sockets.txt" 2>/dev/null || true
  # The result-page transition overlay waits on screen 2000 pt left of every display by design; a window
  # that lies on no display is not user-visible, whatever its coordinates.
  for id in $(awk '$3 == "onscreen=true" && $4 == "ondisplay=true" { sub("id=", "", $1); print $1 }' "$EVIDENCE/$name.windows.txt"); do
    screencapture -x -o -l "$id" "$EVIDENCE/$name-$id.png"
  done
  journal "snapshot $name"
  local file
  for file in "$EVIDENCE/$name"*; do
    [ -e "$file" ] && printf '%s\n' "$file"
  done
}

note() {
  load_run
  journal "note $*"
}

path() {
  load_run
  case "${1:-}" in
    home) echo "$OPENHOOT_HOME_DIR" ;;
    evidence) echo "$EVIDENCE" ;;
    app) echo "$APP" ;;
    pid) echo "${PID:-}" ;;
    *) die "usage: $0 path home|evidence|app|pid" ;;
  esac
}

# For journeys that quit the App themselves: waits, never signals.
wait_exit() {
  load_run
  local seconds=${1:-30} waited=0
  while live_pid || [ -n "$(openhoot_desktop_pids "$HELPER")" ]; do
    if [ "$waited" -ge $((seconds * 2)) ]; then
      journal "wait-exit timed out after ${seconds}s"
      die "this run's App or helper is still running after ${seconds}s"
    fi
    sleep 0.5
    waited=$((waited + 1))
  done
  journal "exited (waited $((waited / 2))s)"
  echo "run $RUN_ID has exited"
}

stop() {
  load_run
  if ! live_pid && [ -z "$(openhoot_desktop_pids "$HELPER")" ]; then echo "run $RUN_ID is not running"; return 0; fi
  # SIGTERM reaches the App's own quit path (applicationWillTerminate, which stops its helper).
  # Only this run's copy is matched, by exact executable path.
  if ! openhoot_stop_development_app "$APP" 2>> "$EVIDENCE/journal.txt"; then
    journal "stop timed out"
    die "this run's App or helper did not exit within 30 s; see $0 doctor (never force-killed)"
  fi
  journal "stopped"
  echo "stopped run $RUN_ID"
}

cleanup() {
  load_run
  stop
  [ ! -d "$OPENHOOT_HOME_DIR/logs" ] || { rm -rf "$EVIDENCE/home-logs"; cp -R "$OPENHOOT_HOME_DIR/logs" "$EVIDENCE/home-logs"; }
  ls -laR "$OPENHOOT_HOME_DIR" > "$EVIDENCE/home-listing.txt" 2>/dev/null || true
  if [ -f "$EVIDENCE/preferences.sha256" ] && [ "$(cat "$EVIDENCE/preferences.sha256")" != "$(preference_digest)" ]; then
    journal "WARN $DOMAIN preferences changed during the run (other Dev copies also write there)"
  fi
  other_app_processes > "$EVIDENCE/other-openhoot-after.txt"
  if ! diff -q "$EVIDENCE/other-openhoot-before.txt" "$EVIDENCE/other-openhoot-after.txt" > /dev/null; then
    journal "WARN other OpenHoot processes changed during the run (not caused by cleanup, which only signals this run's copy)"
  fi
  [ ! -x "$LSREGISTER" ] || "$LSREGISTER" -u "$APP" > /dev/null 2>&1 || true
  rm -rf "$RUN"
  [ "$(cat "$BASE/current" 2>/dev/null)" != "$RUN_ID" ] || rm -f "$BASE/current"
  journal "cleanup removed $RUN"
  echo "removed $RUN; evidence kept in $EVIDENCE:"
  ls "$EVIDENCE" | sed "s|^|  |"
  grep ' WARN ' "$EVIDENCE/journal.txt" || true
}

COMMAND=${1:-}
[ -z "$COMMAND" ] || shift
case "$COMMAND" in
  help|-h|--help) sed -n '2,10p' "$0" ;;
  launch) launch "$@" ;;
  doctor) doctor ;;
  ax) ax "$@" ;;
  menu) menu "$@" ;;
  snapshot) snapshot "$@" ;;
  note) note "$@" ;;
  path) path "$@" ;;
  wait-exit) wait_exit "$@" ;;
  stop) stop ;;
  cleanup) cleanup ;;
  *) sed -n '2,10p' "$0" >&2; exit 2 ;;
esac
