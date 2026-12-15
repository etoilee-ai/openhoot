#!/bin/bash
# Bash 3.2. Match executable paths exactly; never kill by process name, bundle ID, port or stale PID.
openhoot_desktop_pids() {
  local wanted=$1 rows pid executable
  rows=$(ps -ww -axo pid=,comm=) || return 1
  while read -r pid executable; do
    [ "$executable" != "$wanted" ] || printf '%s\n' "$pid"
  done <<< "$rows"
}

openhoot_stop_development_app() {
  local app=$1 pid current attempts=0 running
  if [ -d "$app" ]; then app=$(cd "$app" && pwd -P) || return 1; fi
  local executable="$app/Contents/MacOS/OpenHoot" helper="$app/Contents/MacOS/OpenHootCore"
  current=$(openhoot_desktop_pids "$executable") || return 1
  for pid in $current; do
    # Revalidate immediately before signalling; a previous snapshot is not authority to kill.
    running=$(ps -ww -p "$pid" -o comm=) || continue
    if [ "$running" = "$executable" ]; then
      kill -TERM "$pid" || return 1
    fi
  done
  while :; do
    current=$(openhoot_desktop_pids "$executable") || return 1
    running=$(openhoot_desktop_pids "$helper") || return 1
    [ -n "$current$running" ] || return 0
    if [ "$attempts" -ge 60 ]; then
      echo "OpenHoot is still shutting down in $app. Build cancelled; retry after its work has finished." >&2
      return 1
    fi
    sleep 0.5
    attempts=$((attempts + 1))
  done
}
