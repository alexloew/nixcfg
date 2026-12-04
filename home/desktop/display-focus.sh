# Focus policy for display reconciliation. Adapters supplied by displays.nix:
# niri_json, layout_jq and layout_focus_window. Capture once, before app startup;
# never recapture a temporary focus introduced by the layout operations.

capture_layout_focus() {
  local windows
  layout_previous_window_id=""
  windows=$(niri_json windows) || return 0
  layout_previous_window_id=$(layout_jq -r '
    [.[] | select(.is_focused == true) | .id | select(type == "number")]
    | first // empty
  ' <<<"$windows") || layout_previous_window_id=""
}

layout_window_is_focused() {
  # jq, not the shell, expands $id in this filter.
  # shellcheck disable=SC2016
  layout_jq -e --arg id "$1" '
    any(.[]; (.id | tostring) == $id and .is_focused == true)
  ' <<<"$2" >/dev/null
}

restore_layout_focus() {
  local attempt windows target
  # A prior window can close during layout or focus IPC. Refresh the window
  # inventory on every attempt and use Chrome only when that window is absent.
  # No focus polling survives this bounded, best-effort cleanup.
  for ((attempt = 0; attempt < 3; attempt++)); do
    if ! windows=$(niri_json windows); then
      sleep 0.2
      continue
    fi
    # jq, not the shell, expands $previous in this filter.
    # shellcheck disable=SC2016
    target=$(layout_jq -r --arg previous "${layout_previous_window_id:-}" '
      map(select(.id | type == "number")) |
      (([.[] | select((.id | tostring) == $previous)] | first)
       // ([.[] | select((.app_id // "" | ascii_downcase) == "google-chrome")]
           | sort_by(.id) | first)) | .id // empty
    ' <<<"$windows") || target=""
    if [ -z "$target" ]; then
      sleep 0.2
      continue
    fi
    if ! layout_window_is_focused "$target" "$windows"; then
      if ! layout_focus_window "$target"; then
        sleep 0.2
        continue
      fi
    fi
    # Give queued window/focus events a chance to run, then verify actual focus
    # rather than trusting a successful IPC acknowledgement.
    sleep 0.2
    if windows=$(niri_json windows) && layout_window_is_focused "$target" "$windows"; then
      return 0
    fi
  done
  echo "Could not verify previous-window or Chrome focus after three attempts" >&2
  return 1
}
