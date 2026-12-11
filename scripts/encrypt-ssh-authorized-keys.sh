#!/usr/bin/env bash
# Read authorized PUBLIC keys on stdin; write only ciphertext to the repository.
# The .sops.yaml public recipient is sufficient; no private identity is read.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
target="$root/secrets/ssh-authorized-keys.enc.json"
public_keys=$(cat)
printf '%s\n' "$public_keys" |
  bash "$root/system/ssh-authorized-keys.sh" --validate /dev/stdin
mkdir -p -- "$(dirname -- "$target")"
temporary=$(mktemp "$target.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
printf '%s\n' "$public_keys" | jq -Rs '{authorized_keys: .}' |
  env -i PATH="$PATH" HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent \
    sops --config "$root/.sops.yaml" encrypt --filename-override "$target" \
      --input-type json --output-type json > "$temporary"
jq -e '.authorized_keys | startswith("ENC[AES256_GCM,")' "$temporary" >/dev/null
chmod 0644 -- "$temporary"
mv -fT -- "$temporary" "$target"
printf 'Encrypted authorized keys written; no private identity was read.\n'
