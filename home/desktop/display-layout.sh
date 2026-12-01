# Shared layout policy. Adapters supplied by displays.nix: niri_json,
# layout_jq, layout_kernel_identities, layout_set_position, layout_flock,
# layout_service_is_running and request_layout_reconciliation.

read_layout_outputs() {
  local reported identities
  reported=$(niri_json outputs) || return 1
  identities=$(layout_kernel_identities "$reported") || return 1
  # Niri may refresh modes but keep the PREVIOUS monitor's model and serial.
  # Replace only local policy metadata; do not change compositor output state.
  outputs=$(layout_jq -c --argjson kernel "$identities" '
    with_entries(
      if .value.logical != null then
        .key as $connector |
        if $kernel[$connector] == null then error("missing kernel output identity")
        else .value += ($kernel[$connector] | {make, model, serial}) end
      else . end)
  ' <<<"$reported") || return 1
  identity_disagreements=$(layout_jq -c --argjson kernel "$identities" '
    [to_entries[] | select(.value.logical != null) |
      .key as $connector | $kernel[$connector] as $live |
      select(.value.model != $live.model or .value.serial != $live.serial) |
      {connector: $connector, reported: (.value | {model, serial}),
       kernel: ($live | {model, serial})}]
  ' <<<"$reported") || return 1
  # Connector names alone miss monitors exchanging connectors on resume.
  signature=$(layout_jq -ce '
    [to_entries[] | select(.value.logical != null) |
      {connector: .key, make: .value.make, model: .value.model,
       serial: .value.serial, logical: .value.logical}] | sort_by(.connector)
  ' <<<"$outputs") || return 1

  uw=$(layout_output_for_model AW3423DWF) || return 1
  aw=$(layout_output_for_model AW2725DF) || return 1
  edp=$(layout_output_for_model 0x4165) || return 1
  fallback_output=$edp
  if [ -z "$fallback_output" ]; then
    fallback_output=$(layout_jq -r '
      [to_entries[] | select(.value.logical != null) | .key] | sort | first // empty
    ' <<<"$outputs") || return 1
  fi

  expected_workspaces=$(layout_jq -cn --arg uw "$uw" --arg aw "$aw" \
    --arg edp "$edp" --arg fallback "$fallback_output" '
      if $uw != "" and $aw != "" then
        {web: $uw, terminal: $uw, chat: $aw, media: $aw}
        + (if $edp != "" then {notes: $edp} else {} end)
      elif $fallback != "" then
        {web: $fallback, terminal: $fallback, media: $fallback}
      else {} end
    ') || return 1

  # Restore only the known external pair. Use the observed LOGICAL width so
  # the shared edge stays contiguous without changing mode, scale or transform.
  expected_positions=$(layout_jq -ce --arg uw "$uw" --arg aw "$aw" '
    if $uw != "" and $aw != "" then
      .[$uw].logical.width as $width |
      if ($width | type == "number" and . > 0 and floor == .) then
        {($uw): {x: 0, y: 0}, ($aw): {x: $width, y: 0}}
      else error("invalid ultrawide logical width") end
    else {} end
  ' <<<"$outputs") || return 1
  # Position-only corrections must not trigger another app reflow once fixed.
  # Identity, size, scale and transform changes still require reconciliation.
  reflow_signature=$(layout_jq -c 'map(.logical |= del(.x, .y))' <<<"$signature")
}

layout_output_for_model() {
  layout_jq -r --arg model "$1" '
    [to_entries[] | select(.value.logical != null and .value.model == $model) | .key]
    | sort | if length > 1 then error("ambiguous active monitor model: " + $model)
      else first // empty end
  ' <<<"$outputs"
}

layout_workspaces_match() {
  layout_jq -e --argjson expected "$expected_workspaces" '
    . as $actual |
    all($expected | to_entries[];
      . as $target | any($actual[]; .name == $target.key and .output == $target.value))
    and all($actual[];
      if (.name == "notes" or .name == "chat" or .name == "layout-staging")
      then .name as $name | $expected | has($name)
      else true end)
  ' <<<"$workspaces" >/dev/null
}

layout_positions_match() {
  layout_jq -e --argjson expected "$expected_positions" '
    . as $outputs |
    all($expected | to_entries[];
      . as $target | $outputs[$target.key].logical as $actual |
      $actual != null and $actual.x == $target.value.x and $actual.y == $target.value.y)
  ' <<<"$outputs" >/dev/null
}

restore_layout_positions() {
  local changes connector x y
  changes=$(layout_jq -r --argjson expected "$expected_positions" '
    . as $outputs | $expected | to_entries[] |
    select(.value.x != $outputs[.key].logical.x or .value.y != $outputs[.key].logical.y) |
    [.key, .value.x, .value.y] | @tsv
  ' <<<"$outputs") || return 1
  while IFS=$'\t' read -r connector x y; do
    [ -n "$connector" ] || continue
    layout_set_position "$connector" "$x" "$y" || return 1
  done <<<"$changes"
}

wait_for_stable_layout_outputs() {
  local previous="" stable=0 sample
  # Four identical samples, 0.5s apart; give up after twelve samples.
  for ((sample = 0; sample < 12; sample++)); do
    if read_layout_outputs; then
      if [ "$signature" = "$previous" ]; then
        stable=$((stable + 1))
      else
        stable=0
      fi
      previous=$signature
      [ "$stable" -ge 3 ] && return 0
    else
      stable=0
      previous=""
    fi
    sleep 0.5
  done
  echo "Display topology did not settle; deferring layout" >&2
  return 1
}

reconcile_display_layout() {
  local attempt before
  for attempt in 1 2 3; do
    wait_for_stable_layout_outputs || continue
    if [ "$expected_workspaces" = '{}' ]; then
      echo "No active outputs; deferring display reconciliation"
      return 2
    fi
    if ! layout_positions_match; then
      before=$reflow_signature
      echo "Restoring physical monitor positions (attempt $attempt): $expected_positions"
      restore_layout_positions || continue
      # Position IPC can cause hotplug/config updates. Resample before moving
      # windows, and never reuse targets if monitor identity or size changed.
      wait_for_stable_layout_outputs || continue
      if [ "$reflow_signature" != "$before" ] || ! layout_positions_match; then
        echo "Display identity, dimensions or positions changed during position repair" >&2
        continue
      fi
    fi
    before=$signature
    echo "Reconciling display layout (attempt $attempt): $expected_workspaces"
    if [ "$identity_disagreements" != '[]' ]; then
      echo "Using live kernel EDID instead of stale Niri identities: $identity_disagreements"
    fi
    if [ -n "$uw" ] && [ -n "$aw" ]; then
      arrange_docked
    else
      arrange_laptop
    fi

    # Re-read both topology and placement: a monitor may have reconnected while
    # we were moving windows. Never treat a partial pass as success.
    if read_layout_outputs && [ "$signature" = "$before" ]; then
      if layout_positions_match && workspaces=$(niri_json workspaces) && layout_workspaces_match; then
        echo "Display positions and workspace placement verified: $expected_workspaces"
        return 0
      fi
    fi
    echo "Display topology, positions or workspace placement changed during reconciliation" >&2
  done
  echo "Display layout failed verification after three attempts" >&2
  return 75
}

managed_layout_window_ids() {
  layout_jq -c '
    [.[] | select((.app_id // "" | ascii_downcase) as $app |
      ["spotify", "md.obsidian", "md.obsidian.obsidian", "google-chrome", "herdr-app", "slack"]
      | index($app)) | .id] | sort
  '
}

watch_display_layout() {
  local candidate="" previous="" previous_reflow="" known_ids="" windows ids new_window changed topology_changed
  local attempts=0 failures=0 reason
  # Periodic validation also catches resume with no observable connector-set
  # change, and workspace drift after the final output event. It never touches
  # output modes or restarts DMS/the compositor.
  while sleep 2; do
    # The reconciler holds this lock through its entire layout pass. Its own
    # temporary staging workspaces must not trigger another restart.
    layout_flock -n 9 || continue
    if ! read_layout_outputs; then
      layout_flock -u 9
      candidate=""
      failures=$((failures + 1))
      if [ "$failures" -ge 3 ]; then
        echo "Display snapshot (IPC or kernel EDID) failed three times; retrying watcher" >&2
        return 1
      fi
      continue
    fi
    if [ "$signature" != "$candidate" ]; then
      candidate=$signature
      layout_flock -u 9
      continue
    fi
    if [ "$expected_workspaces" = '{}' ]; then
      previous=$signature
      previous_reflow=$reflow_signature
      attempts=0
      failures=0
      layout_flock -u 9
      continue
    fi
    if ! workspaces=$(niri_json workspaces) || ! windows=$(niri_json windows) \
      || ! ids=$(managed_layout_window_ids <<<"$windows"); then
      layout_flock -u 9
      failures=$((failures + 1))
      if [ "$failures" -ge 3 ]; then
        echo "Display IPC failed three times; reconnecting watcher" >&2
        return 1
      fi
      continue
    fi
    failures=0

    changed=false
    [ -z "$previous" ] || [ "$signature" = "$previous" ] || changed=true
    topology_changed=false
    [ -z "$previous_reflow" ] || [ "$reflow_signature" = "$previous_reflow" ] || topology_changed=true
    new_window=false
    if [ -n "$known_ids" ] && layout_jq -e --argjson known "$known_ids" \
      'any(.[]; . as $id | $known | index($id) == null)' <<<"$ids" >/dev/null; then
      new_window=true
    fi
    known_ids=$ids
    previous=$signature
    previous_reflow=$reflow_signature
    if [ "$changed" = true ] || [ "$new_window" = true ]; then
      attempts=0
    fi

    reason=""
    if ! layout_positions_match; then
      reason="physical monitor position mismatch"
    elif [ "$topology_changed" = true ]; then
      reason="settled output topology changed"
    elif [ "$new_window" = true ]; then
      reason="managed application window opened"
    elif ! layout_workspaces_match; then
      reason="workspace-to-monitor placement mismatch"
    elif ! layout_service_is_running; then
      reason="display reconciliation service is not running"
    else
      attempts=0
    fi
    layout_flock -u 9
    [ -n "$reason" ] || continue

    # Three requests at most for a persistent mismatch. Successful placement,
    # a new settled topology or a new managed window re-arms the budget.
    [ "$attempts" -lt 3 ] || continue
    attempts=$((attempts + 1))
    echo "Requesting display reconciliation ($attempts/3): $reason; expected=$expected_workspaces; positions=$expected_positions"
    request_layout_reconciliation || echo "Could not request display reconciliation" >&2
    if [ "$attempts" -eq 3 ]; then
      echo "Display retry budget exhausted if layout remains incorrect" >&2
    fi
  done
}
