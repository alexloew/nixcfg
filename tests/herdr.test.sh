#!/usr/bin/env bash
# Pure local package/wiring checks: no fetch/build, installer or activation.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
nix_instantiate=${NIX_INSTANTIATE:-nix-instantiate}
checks=$("$nix_instantiate" --eval --strict --json \
  --option allow-import-from-derivation false "$root/tests/herdr.nix")
jq -r 'to_entries[] | "\(if .value then "PASS" else "FAIL" end): \(.key)"' <<<"$checks"
jq -e 'length == 7 and all(.[]; . == true)' <<<"$checks" >/dev/null
printf 'All 7 Herdr configuration checks passed.\n'
