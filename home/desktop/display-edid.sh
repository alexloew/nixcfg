# Kernel identity reader for the native DRM session. Niri can retain an old
# model/serial on a connector after suspend even while its modes are refreshed.
# Adapters: layout_jq and layout_od. No compositor or sysfs writes.

decode_layout_edid() {
  layout_jq -Rsc --arg connector "$1" '
    [splits("\\s+") | select(length > 0) | tonumber] as $b |
    if ($b | length) != 128 or $b[0:8] != [0,255,255,255,255,255,255,0]
       or (($b | add) % 256) != 0
    then error("invalid or incomplete EDID for " + $connector) else
      def descriptor($tag):
        [range(54; 126; 18) as $i |
          select($b[$i:$i+3] == [0,0,0] and $b[$i+3] == $tag) |
          $b[$i+5:$i+18] | map(select(. != 0 and . != 10 and . != 13)) |
          implode | gsub("^ +| +$"; "") | select(length > 0)] | first;
      def hex4:
        [((. / 4096) | floor) % 16, ((. / 256) | floor) % 16,
         ((. / 16) | floor) % 16, . % 16] |
        map(. as $digit | "0123456789abcdef"[$digit:$digit+1]) | join("");
      ($b[8] * 256 + $b[9]) as $vendor |
      ($b[12] + 256 * $b[13] + 65536 * $b[14] + 16777216 * $b[15]) as $serial |
      {connector: $connector,
       make: ([((($vendor / 1024) | floor) % 32) + 64,
               ((($vendor / 32) | floor) % 32) + 64, ($vendor % 32) + 64] | implode),
       model: (descriptor(252) // ("0x" + (($b[10] + 256 * $b[11]) | hex4))),
       serial: (descriptor(255) // (if $serial == 0 then null else $serial | tostring end))}
    end
  '
}

read_drm_output_identities() {
  local active_outputs=$1 dir entry connector status bytes identity
  local root=${LAYOUT_DRM_ROOT:-/sys/class/drm}
  local -a records=()
  for dir in "$root"/card*-*; do
    [ -d "$dir" ] && [ -r "$dir/status" ] || continue
    entry=${dir##*/}
    [[ $entry =~ ^card[0-9]+-(.+)$ ]] || continue
    connector=${BASH_REMATCH[1]}
    # Do not require EDID for a disconnected or lid-disabled Niri output.
    layout_jq -e --arg connector "$connector" \
      '.[$connector].logical != null' <<<"$active_outputs" >/dev/null || continue
    IFS= read -r status < "$dir/status" || return 1
    [ "$status" = connected ] || continue
    bytes=$(layout_od -An -v -tu1 -N128 "$dir/edid") || return 1
    identity=$(decode_layout_edid "$connector" <<<"$bytes") || return 1
    records+=("$identity")
  done

  # Connector names can exist on multiple GPUs. Reject ambiguity and missing
  # active identities instead of silently trusting the stale compositor cache.
  printf '%s\n' "${records[@]}" | layout_jq -sce --argjson outputs "$active_outputs" '
    group_by(.connector) |
    if any(.[]; length != 1) then error("ambiguous DRM connector identity") else
      map({key: .[0].connector, value: .[0]}) | from_entries | . as $identities |
      if all($outputs | to_entries[] | select(.value.logical != null);
             .key as $key | $identities | has($key))
      then $identities else error("missing active DRM connector EDID") end
    end
  '
}
