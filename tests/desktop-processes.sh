#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/desktop-processes.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
app='/work/tree with spaces/output/OpenHoot.app'
cat > "$scratch/processes" <<EOF
100 $app/Contents/MacOS/OpenHoot
101 $app/Contents/MacOS/OpenHoot
102 $app/Contents/MacOS/OpenHootCore
200 /Applications/OpenHoot.app/Contents/MacOS/OpenHoot
201 /work/other/output/OpenHoot.app/Contents/MacOS/OpenHoot
202 $app.copy/Contents/MacOS/OpenHoot
EOF
ps() {
  if [ "$2" = -p ]; then
    awk -v pid="$3" '$1 == pid {sub(/^[^ ]+ /, ""); print}' "$scratch/processes"
  else cat "$scratch/processes"; fi
}
kill() {
  [ "$1" = -TERM ]
  printf '%s\n' "$2" >> "$scratch/signalled"
  awk -v pid="$2" '$1 != pid' "$scratch/processes" > "$scratch/next"
  mv "$scratch/next" "$scratch/processes"
}
sleep() {
  # The helper finishes by itself after its parent receives TERM.
  awk '$1 != 102' "$scratch/processes" > "$scratch/next"
  mv "$scratch/next" "$scratch/processes"
}
openhoot_stop_development_app "$app"
[ "$(cat "$scratch/signalled")" = $'100\n101' ]
[ "$(wc -l < "$scratch/processes" | tr -d ' ')" = 3 ]
# A helper that will not finish cancels the build; it is never force-killed.
echo "102 $app/Contents/MacOS/OpenHootCore" >> "$scratch/processes"
sleep() { :; }
if openhoot_stop_development_app "$app" 2> "$scratch/error"; then exit 1; fi
[ "$(cat "$scratch/signalled")" = $'100\n101' ]
grep -q 'Build cancelled' "$scratch/error"
echo 'PASS exact-path desktop restart, duplicate apps, unrelated apps and shutdown timeout'
