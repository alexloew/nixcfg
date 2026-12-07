#!/usr/bin/env bash
# Pure local CLI checks: no system evaluation, fetch/build or vault access.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
nix_instantiate=${NIX_INSTANTIATE:-nix-instantiate}
checks=$("$nix_instantiate" --eval --strict --json \
  --option allow-import-from-derivation false "$root/tests/1password.nix")
jq -r 'to_entries[] | "\(if .value then "PASS" else "FAIL" end): \(.key)"' <<<"$checks"
jq -e 'length == 3 and all(.[]; . == true)' <<<"$checks" >/dev/null
printf 'All 3 1Password CLI configuration checks passed.\n'
