#!/bin/bash
# Verify private-key access in a disposable keychain. A second fixture authorizes codesign
# so the signing and requirement checks can run without presenting a Keychain dialog.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/dev-signing.sh
umask 077
scratch=$(mktemp -d)
scratch=$(cd "$scratch" && pwd -P)
protected="$scratch/Protected fixture.keychain-db"
approved="$scratch/Approved fixture.keychain-db"
cleanup() {
  local keychain
  for keychain in "$protected" "$approved"; do
    if [ -f "$keychain" ]; then /usr/bin/security delete-keychain "$keychain"; fi
  done
  rm -rf "$scratch"
}
trap cleanup EXIT
signing_dir="$scratch/OpenHoot Dev/signing"
mkdir -p "$signing_dir/lock" # An abandoned PID directory must not block startup.
security create-keychain -p fixture "$protected"
# Scope default-keychain discovery to our fixture without changing the user's default.
fixture_keychain=$protected
security() {
  case "$1" in
    default-keychain)
      [ "$*" = 'default-keychain -d user' ] || return 1
      printf '    "%s"\n' "$fixture_keychain"
      ;;
    import)
      if [ "$fixture_keychain" = "$approved" ]; then set -- "$@" -T /usr/bin/codesign; fi
      /usr/bin/security "$@"
      ;;
    *) /usr/bin/security "$@" ;;
  esac
}
# An interrupted holder leaves the file but the kernel releases its lock.
crash_status=0
{ /bin/bash -c 'exec 9>>"$1/identity.lock"; /usr/bin/lockf -t 0 9 && kill -KILL "$$"' _ \
  "$signing_dir"; } 2>/dev/null || crash_status=$?
test "$crash_status" = 137
openhoot_dev_signing_identity "$signing_dir" > "$scratch/first" &
first_pid=$!
openhoot_dev_signing_identity "$signing_dir" > "$scratch/second" &
second_pid=$!
wait "$first_pid"
wait "$second_pid"
first=$(cat "$scratch/first")
[[ "$first" =~ ^[A-F0-9]{40}$ ]]
test "$first" = "$(cat "$scratch/second")"
test "$first" = "$(openhoot_dev_signing_identity "$signing_dir")"
test "$first" = "$(openhoot_dev_signing_hash "$protected" 'OpenHoot Dev Local Signing')"
test ! -e "$signing_dir/password"
test ! -e "$signing_dir/openhoot-dev-signing.keychain-db"

# The actual signing ACL must require consent even while the keychain is unlocked.
security dump-keychain -a "$protected" > "$scratch/acl"
/usr/bin/awk '
  /authorizations / { signing = ($0 ~ / sign( |$)/) }
  signing && /applications/ { found++; if ($0 !~ /applications \(0\):/) exit 1 }
  END { if (found != 1) exit 1 }
' "$scratch/acl"
xcrun swift -suppress-warnings tests/dev-signing-access.swift "$protected"
echo 'PASS concurrent and interrupted setup reuses one consent-protected identity'

# Only this disposable fixture grants noninteractive access. Do not replace the user search
# list on cleanup: delete-keychain removes this entry and preserves intervening changes.
security create-keychain -p fixture "$approved"
fixture_keychain=$approved
pin="$signing_dir/identity.sha1"
openhoot_dev_signing_create "$approved" 'Existing Development'
existing=$(openhoot_dev_signing_hash "$approved" 'Existing Development')
[[ "$existing" =~ ^[A-F0-9]{40}$ ]]
printf '%s\n' "$existing" | tr 'A-F' 'a-f' > "$pin"
test "$(openhoot_dev_signing_identity "$signing_dir")" = "$existing"
test -z "$(openhoot_dev_signing_hash "$approved" 'OpenHoot Dev Local Signing')"
rm "$pin"
identity=$(openhoot_dev_signing_identity "$signing_dir")
test "$identity" = "$(openhoot_dev_signing_hash "$approved" 'OpenHoot Dev Local Signing')"
# A selected identity takes priority even when a default already exists.
printf '%s\n' "$existing" > "$pin"
test "$(openhoot_dev_signing_identity "$signing_dir")" = "$existing"
for invalid in '' 'not-a-fingerprint' "$first"; do
  printf '%s\n' "$invalid" > "$pin"
  if openhoot_dev_signing_identity "$signing_dir" > "$scratch/result" 2> "$scratch/error"; then exit 1; fi
  test ! -s "$scratch/result"
  grep -Fq 'identity.sha1' "$scratch/error"
done
rm "$pin"
echo 'PASS explicit local identity survives a name change and never silently falls back'
unset -f security
security set-key-partition-list -s -S apple-tool:,apple:,codesign: -k fixture "$approved" >/dev/null
listed=$(security list-keychains -d user)
search=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  keychain_path=$(sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' <<< "$line")
  [ -n "$keychain_path" ] || { echo 'Unexpected keychain search list entry' >&2; exit 1; }
  if [ "$keychain_path" != "$approved" ]; then search+=("$keychain_path"); fi
done <<< "$listed"
security list-keychains -d user -s ${search[@]+"${search[@]}"} "$approved"

for build in 0 1; do
  app="$scratch/build-$build/Fixture.app"
  mkdir -p "$app/Contents/MacOS"
  cp packages/desktop/app/Resources/Info.plist "$app/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string org.example.openhoot-signing-test "$app/Contents/Info.plist"
  printf 'int main(void) { return %s; }\n' "$build" | cc -x c - -o "$app/Contents/MacOS/OpenHoot"
  cp "$app/Contents/MacOS/OpenHoot" "$app/Contents/MacOS/OpenHootCore"
  codesign --force --sign - --options runtime --timestamp=none "$app/Contents/MacOS/OpenHootCore"
  codesign --force --sign "$identity" --options runtime --timestamp=none \
    --entitlements packages/desktop/app/entitlements/app.plist "$app"
  codesign --verify --deep --strict "$app"
  codesign -d -r- "$app" > "$scratch/requirement-$build" 2>&1
done
one=$(sed -n 's/^designated => //p' "$scratch/requirement-0")
two=$(sed -n 's/^designated => //p' "$scratch/requirement-1")
fingerprint=$(printf '%s' "$identity" | tr 'A-F' 'a-f')
expected="identifier \"org.example.openhoot-signing-test\" and certificate leaf = H\"$fingerprint\""
test "$one" = "$expected" || { echo "Unexpected requirement: $one" >&2; exit 1; }
test "$one" = "$two"
codesign --verify --strict -R "=$one" "$scratch/build-1/Fixture.app"
echo 'PASS distinct builds with ad-hoc nested code satisfy the same certificate requirement'
