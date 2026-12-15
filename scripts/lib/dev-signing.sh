#!/bin/bash
# Bash 3.2. Keep the development identity in the user's default keychain.
openhoot_dev_signing_hash() {
  security find-identity -p codesigning "$1" |
    sed -nE "s/^[[:space:]]*[0-9]+\) ([A-F0-9]{40}) \"$2\".*$/\1/p" | sort -u
}

openhoot_dev_signing_create() (
  set -euo pipefail
  umask 077
  local keychain=$1 name=$2 work pem
  work=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-dev-signing.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  pem="$work/$name.pem"

  # security import needs a seekable file. Unlink it before writing any key material.
  # The importer and writer have separate offsets. The symlink supplies the Keychain dialog label.
  exec 3>"$pem" 4<"$pem"
  rm "$pem"
  ln -s /dev/fd/4 "$pem"
  printf '%s\n' '[req]' 'distinguished_name=dn' '[dn]' > "$work/openssl.cnf"
  /usr/bin/openssl req -config "$work/openssl.cnf" -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -subj "/CN=$name" \
    -addext 'basicConstraints=critical,CA:FALSE' -addext 'keyUsage=critical,digitalSignature' \
    -addext 'extendedKeyUsage=critical,codeSigning' -keyout /dev/fd/3 >&3 2>"$work/openssl.log" || {
    cat "$work/openssl.log" >&2
    exit 1
  }
  exec 3>&-
  # Non-extractable key, with no application preauthorized to sign. Keychain handles consent.
  security import "$pem" -f pemseq -k "$keychain" -x -T '' >/dev/null
)

openhoot_dev_signing_identity() (
  set -euo pipefail
  umask 077
  local signing_dir=$1 pin="$1/identity.sha1"
  local name keychain hash
  PATH=/usr/bin:/bin
  keychain=$(security default-keychain -d user | sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p')
  [ -f "$keychain" ] || { echo 'Cannot locate the default keychain for OpenHoot Dev signing.' >&2; exit 1; }

  mkdir -p "$signing_dir"
  # The kernel releases the lock when its descriptor closes, including after a crash.
  exec 9>>"$signing_dir/identity.lock"
  /usr/bin/lockf -t 60 9
  # A developer can keep the same certificate across checkouts and app renames.
  # Never replace a selected identity with a new key if it becomes unavailable.
  if [ -e "$pin" ] || [ -L "$pin" ]; then
    if [ -f "$pin" ] && hash=$(LC_ALL=C tr 'a-f' 'A-F' < "$pin") &&
      [[ "$hash" =~ ^[A-F0-9]{40}$ ]] &&
      security find-identity -p codesigning "$keychain" | grep -E "^[[:space:]]*[0-9]+\\) $hash " >/dev/null; then
      printf '%s\n' "$hash"
      exit 0
    fi
    echo "Check the signing certificate fingerprint in $pin and its key in the default keychain." >&2
    exit 1
  fi
  name='OpenHoot Dev Local Signing'
  hash=$(openhoot_dev_signing_hash "$keychain" "$name")
  if [ -z "$hash" ]; then
    if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
      echo "Found \"$name\" but its signing key is unavailable. Check the default keychain or set OPENHOOT_SIGN_IDENTITY." >&2
      exit 1
    fi
    openhoot_dev_signing_create "$keychain" "$name"
    hash=$(openhoot_dev_signing_hash "$keychain" "$name")
  fi
  [[ "$hash" =~ ^[A-F0-9]{40}$ ]] || {
    echo "Expected one \"$name\" identity. Check the default keychain or set OPENHOOT_SIGN_IDENTITY." >&2
    exit 1
  }
  printf '%s\n' "$hash"
)

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  openhoot_dev_signing_identity "$HOME/Library/Application Support/OpenHoot Dev/signing"
fi
