#!/usr/bin/env bash
# Binary EDID fixtures only. Never reads the host's DRM tree.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/home/desktop/display-edid.sh"
layout_jq() { jq "$@"; }
layout_od() { od "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_failure() { if "$@"; then fail "unexpected success: $*"; fi; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
LAYOUT_DRM_ROOT=$tmp/drm
mkdir -p "$LAYOUT_DRM_ROOT"

write_edid() {
  local file=$1 model=$2 serial=$3 i value octal text offset tag sum=0
  local -a bytes=()
  for ((i = 0; i < 128; i++)); do bytes[$i]=0; done
  for i in 1 2 3 4 5 6; do bytes[$i]=255; done
  bytes[8]=16 bytes[9]=172 # DEL manufacturer code
  bytes[10]=101 bytes[11]=65 # product ID 0x4165
  bytes[12]=${4:-123} # numeric serial fallback
  for tag in 252 255; do
    if [ "$tag" -eq 252 ]; then offset=54; text=$model; else offset=72; text=$serial; fi
    [ -n "$text" ] || continue
    bytes[$((offset + 3))]=$tag
    for ((i = 0; i < 13; i++)); do
      value=32
      if [ "$i" -lt "${#text}" ]; then printf -v value '%d' "'${text:$i:1}"; fi
      bytes[$((offset + 5 + i))]=$value
    done
  done
  for value in "${bytes[@]}"; do sum=$((sum + value)); done
  bytes[127]=$(((256 - sum % 256) % 256))
  for value in "${bytes[@]}"; do
    printf -v octal '\\%03o' "$value"
    printf '%b' "$octal"
  done > "$file"
}
connector() {
  local name=$1 model=$2 serial=$3
  mkdir -p "$LAYOUT_DRM_ROOT/$name"
  printf 'connected\n' > "$LAYOUT_DRM_ROOT/$name/status"
  write_edid "$LAYOUT_DRM_ROOT/$name/edid" "$model" "$serial"
}
active='{"DP-1":{"logical":{"x":0}},"DP-2":{"logical":{"x":3440}},"eDP-1":{"logical":null}}'
# The real failure: physical DP-1 is the 27-inch and DP-2 the ultrawide.
connector card1-DP-1 AW2725DF small
connector card1-DP-2 AW3423DWF wide
identities=$(read_drm_output_identities "$active")
jq -e '.["DP-1"].model == "AW2725DF" and .["DP-1"].serial == "small"
  and .["DP-2"].model == "AW3423DWF" and .["DP-2"].serial == "wide"
  and .["DP-1"].make == "DEL" and (has("eDP-1") | not)' <<<"$identities" >/dev/null \
  || fail 'binary EDID identity decode'
echo 'PASS: model, serial, manufacturer and connector identities decoded'

# Laptop EDIDs often have no text descriptors. Use the actual product ID and
# numeric serial rather than borrowing potentially stale compositor strings.
connector card1-eDP-1 '' ''
identities=$(read_drm_output_identities '{"eDP-1":{"logical":{"x":0}}}')
jq -e '.["eDP-1"].model == "0x4165" and .["eDP-1"].serial == "123"' \
  <<<"$identities" >/dev/null || fail 'product/serial fallback'
write_edid "$LAYOUT_DRM_ROOT/card1-eDP-1/edid" '' '' 0
identities=$(read_drm_output_identities '{"eDP-1":{"logical":{"x":0}}}')
jq -e '.["eDP-1"].serial == null' <<<"$identities" >/dev/null || fail 'absent panel serial'
echo 'PASS: descriptor-less panel fallback and absent serial'

# Ignore incomplete EDID on an inactive panel, but reject it for an active one.
printf 'bad' > "$LAYOUT_DRM_ROOT/card1-eDP-1/edid"
read_drm_output_identities "$active" >/dev/null
expect_failure read_drm_output_identities '{"eDP-1":{"logical":{"x":0}}}'
write_edid "$LAYOUT_DRM_ROOT/card1-eDP-1/edid" '' ''
printf '\001' | dd of="$LAYOUT_DRM_ROOT/card1-eDP-1/edid" bs=1 seek=20 conv=notrunc status=none
expect_failure read_drm_output_identities '{"eDP-1":{"logical":{"x":0}}}'
echo 'PASS: invalid length/checksum rejected without inactive-panel false alarms'

printf 'disconnected\n' > "$LAYOUT_DRM_ROOT/card1-DP-2/status"
expect_failure read_drm_output_identities "$active"
printf 'connected\n' > "$LAYOUT_DRM_ROOT/card1-DP-2/status"
connector card2-DP-1 AW3423DWF other
expect_failure read_drm_output_identities "$active"
# No EDID is needed for a completely inactive session during suspend.
empty=$(read_drm_output_identities '{"DP-1":{"logical":null}}')
[ "$empty" = '{}' ] || fail 'zero-output handling'
echo 'PASS: missing/ambiguous active connectors rejected; zero outputs allowed'

echo 'All kernel EDID regression tests passed.'
