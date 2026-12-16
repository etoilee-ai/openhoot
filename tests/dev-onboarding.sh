#!/bin/bash
# No process in the launcher can resolve the real tccutil, defaults or open through this PATH.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p output
work=$(mktemp -d "$(pwd -P)/output/dev-onboarding.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts/verify" "$work/scripts/lib" "$work/bin" "$work/home"
cp scripts/dev.sh "$work/scripts/"
cp scripts/verify/reset-onboarding.sh "$work/scripts/verify/"
cp scripts/lib/{dev-session.mjs,dev-build.sh} "$work/scripts/lib/"
for tool in bash node dirname plutil mktemp mv rm; do ln -s "$(command -v "$tool")" "$work/bin/$tool"; done
cat > "$work/scripts/build.sh" <<'SH'
#!/bin/bash
set -eu
[ "$1" = --dev ] || exit 2
echo build >> "$EVENTS"
[ "${FAIL_BUILD:-0}" = 0 ] || exit 1
app=output/OpenHoot.app/Contents
/bin/mkdir -p "$app/MacOS"
/bin/cat > "$app/MacOS/OpenHoot" <<'APP'
#!/bin/bash
[ "$#" = 1 ] && [ "$1" = --reset-dev-login-item ] || exit 2
echo unregister >> "$EVENTS"
exit "${FAIL_LOGIN_ITEM:-0}"
APP
/bin/chmod +x "$app/MacOS/OpenHoot"
plutil -create xml1 "$app/Info.plist"
plutil -insert CFBundleIdentifier -string "${IDENTIFIER:-ai.adastralab.openhoot.dev}" "$app/Info.plist"
plutil -insert OpenHootEnvironment -string "${ENVIRONMENT:-development}" "$app/Info.plist"
SH
cat > "$work/bin/stub" <<'SH'
#!/bin/bash
set -eu
case "${0##*/}" in
  ps) printf '%s\n' "${RUNNING:-}" ;;
  lsregister) [ "$1" = -f ] && echo register >> "$EVENTS" ;;
  tccutil) echo "tccutil $*" >> "$EVENTS"; exit "${FAIL_TCC:-0}" ;;
  defaults)
    if [ "$1" = domains ]; then
      echo "ai.adastralab.openhoot, ${DOMAINS-ai.adastralab.openhoot.dev}, other.app"
    else echo "defaults $*" >> "$EVENTS"; fi ;;
  open)
    echo "open $1 ${!#}" >> "$EVENTS"
    for arg do
      case "$arg" in OPENHOOT_DEV_CONSOLE=*) printf stopped > "${arg#*=}.exit" ;; esac
    done ;;
esac
SH
chmod +x "$work/bin/stub"
for tool in ps tccutil defaults lsregister open; do ln -s stub "$work/bin/$tool"; done
run_reset() {
  : > "$work/events"
  env -i HOME="$work/home" PATH="$work/bin" EVENTS="$work/events" "$@" \
    /bin/bash "$work/scripts/dev.sh" --onboarding > "$work/log" 2>&1
}
reject_reset() {
  if run_reset "$@"; then echo 'Unsafe reset unexpectedly succeeded' >&2; exit 1; fi
  if grep -Eq '^(tccutil|defaults|open) ' "$work/events"; then cat "$work/events" >&2; exit 1; fi
}
root="$work/home/.openhoot-dev"
first="$root/0123456789abcdef01234567"
second="$root/ffffffffffffffffffffffff"
production="$work/home/.openhoot"
for dir in "$root" "$first" "$second" "$production" "$root/custom"; do
  mkdir -p "$dir/models/"{transcription,dictation,intent,polish} "$dir/state" "$dir/tasks"
  mkdir -p "$dir/models/transcription/example/.test.partial"
  echo partial > "$dir/models/transcription/example/.test.partial/model.part"
  touch "$dir"/models/{transcription,intent,polish}/selection.json "$dir/models/dictation/settings.json" \
    "$dir/models/resuming-download" "$dir/executors.json" "$dir/models/transcription/file.gguf" \
    "$dir/state/openhoot.sqlite" "$dir/tasks/keep"
  echo 'EXAMPLE=private' > "$dir/.env"
done
reject_reset OPENHOOT_ENV=prod
reject_reset OPENHOOT_HOME="$production"
reject_reset OPENHOOT_MODEL_HOME="$production"
reject_reset FAIL_BUILD=1
reject_reset IDENTIFIER=ai.adastralab.openhoot
reject_reset ENVIRONMENT=preview
other="$work/Another copy.app/Contents"
mkdir -p "$other"
cp "$work/output/OpenHoot.app/Contents/Info.plist" "$other/"
reject_reset RUNNING="$other/MacOS/OpenHoot"
reject_reset RUNNING="$other/MacOS/OpenHootCore"
plutil -replace CFBundleIdentifier -string ai.adastralab.openhoot "$other/Info.plist"
ln -s "$production/models" "$root/000000000000000000000000"
reject_reset
rm "$root/000000000000000000000000"
mv "$second/models/intent" "$second/models/saved"
ln -s "$production/models/intent" "$second/models/intent"
reject_reset
rm "$second/models/intent"
mv "$second/models/saved" "$second/models/intent"
if run_reset FAIL_TCC=1; then exit 1; fi
[ "$(tail -n 1 "$work/events")" = 'tccutil reset All ai.adastralab.openhoot.dev' ]
if run_reset FAIL_LOGIN_ITEM=1; then exit 1; fi
[ "$(tail -n 1 "$work/events")" = unregister ]
[ -f "$first/.env" ] && [ -f "$root/models/transcription/selection.json" ] || exit 1

run_reset RUNNING="$other/MacOS/OpenHoot" || { cat "$work/log" >&2; exit 1; }
diff -u - "$work/events" <<'EXPECTED'
build
register
tccutil reset All ai.adastralab.openhoot.dev
unregister
defaults delete ai.adastralab.openhoot.dev
open -n output/OpenHoot.app
EXPECTED
for dir in "$root" "$first" "$second"; do
  for file in "$dir"/models/{transcription,intent,polish}/selection.json "$dir/models/dictation/settings.json" \
      "$dir/models/resuming-download" "$dir/executors.json" "$dir/.env"; do
    [ ! -e "$file" ] || { echo "Setting survived: $file" >&2; exit 1; }
  done
  grep -Fxq 'EXAMPLE=private' "$dir"/.before-onboarding.*/.env
  test -f "$dir/models/transcription/file.gguf"
  grep -Fxq partial "$dir/models/transcription/example/.test.partial/model.part"
  test -f "$dir/state/openhoot.sqlite"
  test -f "$dir/tasks/keep"
done
test -f "$production/models/intent/selection.json"
test -f "$production/.env"
test -f "$root/custom/executors.json"
run_reset DOMAINS=''
[ "$(tail -n 1 "$work/events")" = 'open -n output/OpenHoot.app' ]
if grep -q '^defaults ' "$work/events"; then exit 1; fi
echo 'PASS Dev-only onboarding reset, build and process guards, settings scope and preserved data'
