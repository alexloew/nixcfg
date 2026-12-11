#!/usr/bin/env bash
# Called by NixOS activation with a store-only PATH. Never print key contents.
set -euo pipefail

fail() {
  printf 'nixcfg SSH authorized keys: %s\n' "$*" >&2
  return 1
}

validate_keys() {
  local file=$1 line count=0
  local blank_or_comment='^[[:space:]]*(#|$)'
  while IFS= read -r line || [[ -n "$line" ]]; do
    # ssh-keygen also accepts private-key files: explicitly reject their markers.
    case "$line" in
      *"PRIVATE KEY"*|*"AGE-SECRET-KEY-"*)
        fail 'private identities are not authorized public keys'
        return 1
        ;;
    esac
    if [[ "$line" =~ $blank_or_comment ]]; then
      continue
    fi
    if ! printf '%s\n' "$line" | ssh-keygen -l -f /dev/stdin >/dev/null 2>&1; then
      fail 'invalid authorized public-key record (contents suppressed)'
      return 1
    fi
    count=$((count + 1))
  done < "$file" || return 1
  if (( count == 0 )); then
    fail 'at least one authorized public key is required'
    return 1
  fi
}

# Encryption tooling can validate public input without accessing an identity.
if [[ ${1-} == --validate && $# -eq 2 ]]; then
  validate_keys "$2"
  exit 0
fi
if [[ $# -ne 3 ]]; then
  fail 'expected identity path, encrypted JSON path and runtime output path'
  exit 2
fi
identity=$1
encrypted=$2
output=$3
directory=$(dirname -- "$output")

# The parent is under root-owned /run. Never follow a pre-existing directory link.
if [[ -L "$directory" ]]; then
  fail 'runtime directory must not be a symlink'
  exit 1
fi
install -d -m 0755 -- "$directory"
chown 0:0 -- "$directory"
temporary=
cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "$temporary" ]]; then
    rm -f -- "$temporary"
  fi
  if (( status != 0 )); then
    # Do not retain a revoked managed key if decryption/validation fails.
    rm -f -- "$output" || printf 'Could not remove stale SSH authorized keys\n' >&2
  fi
  exit "$status"
}
trap cleanup EXIT

if [[ ! -f "$identity" || ! -r "$identity" || ! -s "$identity" ]]; then
  fail 'provision the configured age identity before activation'
  exit 1
fi
temporary=$(mktemp "$directory/.authorized-keys.XXXXXX")

# No inherited credentials, default SSH identities or key-service configuration.
# Bound decryption, suppress diagnostics that might contain sensitive input, and
# validate the JSON string before making any plaintext readable to sshd.
if ! timeout 30s env -i PATH="$PATH" HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent \
  SOPS_AGE_KEY_FILE="$identity" \
  sops decrypt --input-type json --output-type json "$encrypted" 2>/dev/null |
  jq -ej '.authorized_keys | select(type == "string" and length > 0 and (contains("\u0000") | not))' \
    > "$temporary" 2>/dev/null; then
  fail 'decryption failed; managed SSH keys were not installed (details suppressed)'
  exit 1
fi
if ! validate_keys "$temporary"; then
  exit 1
fi
chown 0:0 -- "$temporary"
# These are PUBLIC keys, not identities. Root-owned and read-only so sshd can
# read them as the authenticating user without allowing that user to alter them.
chmod 0444 -- "$temporary"
mv -fT -- "$temporary" "$output"
temporary=
