#!/usr/bin/env bash
# Pure local configuration checks: no system evaluation, fetch/build or key IO.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
nix_instantiate=${NIX_INSTANTIATE:-nix-instantiate}
checks=$("$nix_instantiate" --eval --strict --json \
  --option allow-import-from-derivation false "$root/tests/secrets.nix")
jq -r 'to_entries[] | "\(if .value then "PASS" else "FAIL" end): \(.key)"' <<<"$checks"
jq -e 'length == 16 and all(.[]; . == true)' <<<"$checks" >/dev/null
printf 'All 16 secrets/CLI configuration checks passed.\n'
