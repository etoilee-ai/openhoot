#!/bin/bash
# Sourced only for scripts/dev.sh --onboarding. All checkouts share the Dev bundle ID.
readonly APP=output/OpenHoot.app
readonly DEV_DOMAIN=ai.adastralab.openhoot.dev

onboarding_error() { echo "OpenHoot Dev onboarding: $*" >&2; exit 1; }

check_onboarding_scope() {
  [ -z "${OPENHOOT_HOME:-}${OPENHOOT_MODEL_HOME:-}${OPENHOOT_CORE_PORT:-}${OPENHOOT_PORT:-}" ] ||
    onboarding_error 'Unset custom home and port settings before testing onboarding.'
  [ "${OPENHOOT_ENV:-dev}" = dev ] && [ -z "${OPENHOOT_RELEASE_CHANNEL:-}" ] ||
    onboarding_error 'Only local development builds support this command.'
  [ -n "${HOME:-}" ] && [ "$HOME" != / ] && [ "$(cd "$HOME" && pwd -P)" = "$HOME" ] ||
    onboarding_error 'Expected an absolute home directory without symbolic links.'
  [ ! -L output ] && [ ! -L "$APP" ] || onboarding_error 'Refusing a linked build directory.'
  check_dev_processes before-build
}

check_dev_processes() {
  local rows executable plist identifier
  rows=$(ps -ww -U "$UID" -o comm=)
  while read -r executable; do
    case "$executable" in
      */Contents/MacOS/OpenHoot|*/Contents/MacOS/OpenHootCore)
        plist="${executable%/MacOS/*}/Info.plist"
        identifier=$(plutil -extract CFBundleIdentifier raw -o - "$plist") ||
          onboarding_error "Cannot identify a running copy at $executable."
        if [ "${1:-}" = before-build ] && [ "${executable%/Contents/MacOS/*}" = "$(pwd -P)/$APP" ]; then
          [ "$identifier" = "$DEV_DOMAIN" ] || onboarding_error 'The running build is not OpenHoot Dev.'
        elif [ "$identifier" = "$DEV_DOMAIN" ]; then
          onboarding_error "Quit the other Dev copy at $executable and retry."
        fi
        ;;
    esac
  done <<< "$rows"
}

# DesktopLaunch uses the first 24 hex digits of the app path digest. Never recurse into
# unrelated projects or follow links. Validate the entire list before changing any settings.
collect_dev_settings() {
  local home=$1 folder file
  for folder in "$home" "$home/models" "$home/models/"{transcription,dictation,intent,polish}; do
    [ ! -L "$folder" ] && { [ ! -e "$folder" ] || [ -d "$folder" ]; } ||
      onboarding_error "Expected a directory without links at $folder."
  done
  for file in "$home/.env" "$home/executors.json" "$home/models/resuming-download" \
      "$home/models/dictation/settings.json" "$home/models/"{transcription,intent,polish}/selection.json; do
    [ ! -L "$file" ] || onboarding_error "Refusing a linked setting at $file."
    [ -e "$file" ] || continue
    [ -f "$file" ] && [ -w "${file%/*}" ] || onboarding_error "Cannot reset $file."
    settings+=("$file")
  done
}

reset_dev_onboarding() {
  local plist="$APP/Contents/Info.plist" root="$HOME/.openhoot-dev" home file backup domains
  local settings=()
  [ -x "$APP/Contents/MacOS/OpenHoot" ] &&
    [ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" = "$DEV_DOMAIN" ] &&
    [ "$(plutil -extract OpenHootEnvironment raw -o - "$plist")" = development ] ||
    onboarding_error 'The build is not OpenHoot Dev. Nothing was reset.'
  check_dev_processes
  collect_dev_settings "$root"
  for home in "$root"/*; do
    [[ "${home##*/}" =~ ^[0-9a-f]{24}$ ]] || continue
    collect_dev_settings "$home"
  done

  # A freshly built app may be unknown to Launch Services until its first launch.
  PATH="$PATH:/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support" \
    lsregister -f "$PWD/$APP"
  domains=$(defaults domains)
  tccutil reset All "$DEV_DOMAIN"
  "$APP/Contents/MacOS/OpenHoot" --reset-dev-login-item
  case ",${domains// /}," in
    *",$DEV_DOMAIN,"*) defaults delete "$DEV_DOMAIN" ;;
  esac
  for file in ${settings[@]+"${settings[@]}"}; do
    if [ "${file##*/}" = .env ]; then
      # Preserve user-supplied configuration and possible credentials outside the active path.
      backup=$(mktemp -d "${file%/*}/.before-onboarding.XXXXXX")
      mv "$file" "$backup/.env"
      echo "Saved the previous Dev environment in $backup/.env"
    else
      rm "$file"
    fi
  done
  echo 'Reset OpenHoot Dev permissions and preferences across all default development copies.'
}
