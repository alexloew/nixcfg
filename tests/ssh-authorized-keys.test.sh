#!/usr/bin/env bash
# Pure module data + isolated transaction fixtures; no real identity/decryption.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
nix_instantiate=${NIX_INSTANTIATE:-nix-instantiate}
checks=$("$nix_instantiate" --eval --strict --json \
  --option allow-import-from-derivation false "$root/tests/ssh-authorized-keys.nix")
jq -r 'to_entries[] | "\(if .value then "PASS" else "FAIL" end): \(.key)"' <<<"$checks"
jq -e 'length == 16 and all(.[]; . == true)' <<<"$checks" >/dev/null
if git -C "$root" check-ignore --no-index -q -- secrets/ssh-authorized-keys.enc.json; then
  printf 'FAIL: required ciphertext would be excluded from the Git flake\n' >&2
  exit 1
fi
for path in secrets/plaintext.json secrets/identity.txt secrets/nested/private.txt example.age; do
  git -C "$root" check-ignore --no-index -q -- "$path"
done
printf 'PASS: only the reviewed ciphertext is exempted from secret ignore rules\n'

fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/bin"
# Mock only crypto, public-key parsing and privileged ownership. Real filesystem
# operations exercise permissions, atomic replacement and failure cleanup.
cat > "$fixture/bin/sops" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $HOME == /nonexistent && $XDG_CONFIG_HOME == /nonexistent ]]
[[ ! ${SOPS_AGE_KEY+x} && ! ${SOPS_AGE_KEY_CMD+x} ]]
if [[ $1 == --config ]]; then
  config=$2
  [[ $3 == encrypt ]]
  jq -e '.authorized_keys == "fixture-public-key\n"' >/dev/null
  if grep -q fail-encryption "$config"; then
    printf 'simulated encryption failure\n' >&2
    exit 1
  fi
  printf '%s\n' '{"authorized_keys":"ENC[AES256_GCM,fixture]"}'
else
  [[ $1 == decrypt && $2 == --input-type && $3 == json ]]
  input=${!#}
  [[ $SOPS_AGE_KEY_FILE == "${input%/*}/identity" ]]
  if [[ -e $input.fail ]]; then
    printf 'SENSITIVE-DECRYPT-DIAGNOSTIC\n' >&2
    exit 1
  fi
  cat -- "$input"
fi
STUB
cat > "$fixture/bin/ssh-keygen" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $* == '-l -f /dev/stdin' ]]
record=$(cat)
case "$record" in
  fixture-public-key|fixture-other-public-key) exit 0 ;;
  *) printf 'SENSITIVE-VALIDATION-DIAGNOSTIC\n' >&2; exit 1 ;;
esac
STUB
cat > "$fixture/bin/chown" <<'STUB'
#!/usr/bin/env bash
# Never require root in tests; insist production requested root:root.
[[ $1 == 0:0 && $2 == -- && $# -eq 3 ]]
STUB
real_mv=$(command -v mv)
cat > "$fixture/bin/mv" <<STUB
#!/usr/bin/env bash
if [[ -e "$fixture/fail-mv" ]]; then exit 1; fi
exec "$real_mv" "\$@"
STUB
chmod +x "$fixture/bin/"*
export PATH="$fixture/bin:$PATH"
identity="$fixture/identity"
input="$fixture/input.json"
output="$fixture/runtime/alexloewenthal"
printf 'placeholder, not an age identity\n' > "$identity"

payload() { jq -n --arg keys "$1" '{authorized_keys: $keys}' > "$input"; }
seed_stale() {
  mkdir -p "${output%/*}"
  rm -f -- "$output"
  printf 'stale-managed-key\n' > "$output"
}
no_staging_files() {
  local staged
  shopt -s nullglob
  staged=("${output%/*}"/.authorized-keys.*)
  [[ ${#staged[@]} -eq 0 ]]
}
run_decrypt() {
  SOPS_AGE_KEY=unwanted-inherited-value SOPS_AGE_KEY_CMD=unwanted-command \
    bash "$root/system/ssh-authorized-keys.sh" "$identity" "$input" "$output"
}
expect_failure() {
  if run_decrypt > "$fixture/log" 2>&1; then
    printf 'FAIL: unexpected decryption success\n' >&2
    exit 1
  fi
  [[ ! -e $output && ! -L $output ]]
  if grep -q 'SENSITIVE-' "$fixture/log"; then
    printf 'FAIL: sensitive diagnostic reached activation logs\n' >&2
    exit 1
  fi
  no_staging_files
}

payload $'fixture-public-key\n'
run_decrypt
cmp -s "$output" <(printf 'fixture-public-key\n')
[[ $(stat -c %a "$output") == 444 ]]
[[ $(stat -c %a "${output%/*}") == 755 ]]
no_staging_files
printf 'PASS: runtime success, exact bytes, read-only permissions and clean staging\n'

payload $'# comment\nfixture-public-key\n\nfixture-other-public-key\n'
run_decrypt
cmp -s "$output" <(printf '# comment\nfixture-public-key\n\nfixture-other-public-key\n')
printf 'PASS: multiple valid records and comments replace the previous file\n'

seed_stale
: > "$fixture/fail-mv"
expect_failure
rm "$fixture/fail-mv"
printf 'PASS: failed atomic replacement removes staging and stale authorization\n'

seed_stale
: > "$input.fail"
expect_failure
rm "$input.fail"
printf 'PASS: decryption failure removes stale keys without logging crypto diagnostics\n'

for data in '' '# comments only' 'invalid-record' $'fixture-public-key\ninvalid-record' \
  '-----BEGIN TEST PRIVATE KEY-----' '# AGE-SECRET-KEY-FAKE'; do
  seed_stale
  payload "$data"
  expect_failure
done
for json in '{}' '{"authorized_keys":null}' '{"authorized_keys":[]}' 'invalid-json'; do
  seed_stale
  printf '%s\n' "$json" > "$input"
  expect_failure
done
seed_stale
jq -n '{authorized_keys: ("fixture-public-key" + ([0] | implode) + "\n")}' > "$input"
expect_failure
printf 'PASS: empty, malformed, private-key, mixed-record and NUL payloads fail closed\n'

seed_stale
rm "$identity"
payload $'fixture-public-key\n'
expect_failure
printf 'placeholder, not an age identity\n' > "$identity"
printf 'PASS: missing identity cannot preserve stale managed authorization\n'

mkdir "$fixture/unrelated"
printf 'do not delete\n' > "$fixture/unrelated/alexloewenthal"
ln -s "$fixture/unrelated" "$fixture/linked-runtime"
if bash "$root/system/ssh-authorized-keys.sh" "$identity" "$input" \
  "$fixture/linked-runtime/alexloewenthal" > "$fixture/log" 2>&1; then
  exit 1
fi
cmp -s "$fixture/unrelated/alexloewenthal" <(printf 'do not delete\n')
printf 'PASS: a linked runtime directory cannot redirect installation or cleanup\n'

# Exercise encryption updates in a COPY; never rewrite the repository ciphertext.
copy="$fixture/repo"
mkdir -p "$copy/scripts" "$copy/system"
cp "$root/scripts/encrypt-ssh-authorized-keys.sh" "$copy/scripts/"
cp "$root/system/ssh-authorized-keys.sh" "$copy/system/"
cp "$root/.sops.yaml" "$copy/.sops.yaml"
printf 'fixture-public-key\n' | SOPS_AGE_KEY=unwanted-inherited-value \
  bash "$copy/scripts/encrypt-ssh-authorized-keys.sh" >/dev/null
cipher="$copy/secrets/ssh-authorized-keys.enc.json"
jq -e '.authorized_keys == "ENC[AES256_GCM,fixture]"' "$cipher" >/dev/null
before=$(sha256sum "$cipher")
if printf 'invalid-record\n' | bash "$copy/scripts/encrypt-ssh-authorized-keys.sh" \
  > "$fixture/log" 2>&1; then
  exit 1
fi
[[ $(sha256sum "$cipher") == "$before" ]]
printf 'fail-encryption\n' > "$copy/.sops.yaml"
if printf 'fixture-public-key\n' | bash "$copy/scripts/encrypt-ssh-authorized-keys.sh" \
  > "$fixture/log" 2>&1; then
  exit 1
fi
[[ $(sha256sum "$cipher") == "$before" ]]
staged=("$cipher".*)
[[ ${#staged[@]} -eq 0 ]]
printf 'PASS: encryption uses public input only; failed updates preserve ciphertext\n'
printf 'All 16 SSH module checks and transaction fixtures passed.\n'
