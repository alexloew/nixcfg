#!/usr/bin/env bash
# Pure fixture tests: no Nix evaluation, compositor IPC or systemd operations.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/home/desktop/display-layout.sh"
layout_jq() { jq "$@"; }

fail() { echo "FAIL: $*" >&2; exit 1; }
assert_equal() { [ "$1" = "$2" ] || fail "$3 (expected $2, got $1)"; }
expect_status() {
  local expected=$1 actual=0
  shift
  "$@" || actual=$?
  assert_equal "$actual" "$expected" "exit status for $*"
}

# Only the fields the layout policy consumes. eDP-1 remains in inventory when
# the lid is closed, but has no logical geometry.
docked='{
  "DP-1":{"make":"Dell Inc.","model":"AW3423DWF","serial":"wide","logical":{"x":0,"y":0,"width":3440,"height":1440,"scale":1}},
  "DP-2":{"make":"Dell Inc.","model":"AW2725DF","serial":"small","logical":{"x":3440,"y":0,"width":2560,"height":1440,"scale":1}},
  "eDP-1":{"make":"Samsung","model":"0x4165","serial":null,"logical":null}
}'
swapped=$(jq '. as $o | .["DP-1"] = $o["DP-2"] | .["DP-2"] = $o["DP-1"]' <<<"$docked")
single=$(jq '.["DP-2"].logical = null' <<<"$docked")
opened=$(jq '.["eDP-1"].logical = {x:6000,y:0,width:1920,height:1200,scale:2}' <<<"$docked")
laptop=$(jq '.["DP-1"].logical = null | .["DP-2"].logical = null' <<<"$opened")
no_outputs=$(jq 'map_values(.logical = null)' <<<"$docked")
correct='[{"name":"web","output":"DP-1"},{"name":"terminal","output":"DP-1"},{"name":"chat","output":"DP-2"},{"name":"notes","output":"DP-2"},{"name":"media","output":"DP-2"}]'
wrong=$(jq 'map(.output = (if .output == "DP-1" then "DP-2" else "DP-1" end))' <<<"$correct")

reset_fixture() {
  test_tick=0 test_limit=12 test_watching=false test_busy_until=0
  test_fail_outputs=false test_fail_workspaces=false test_fail_kernel=false
  test_kernel_override='' test_position_overrides='{}'
  test_position_calls=0 test_fail_position=false test_positions_apply=true
  test_position_commands=()
  test_position_swap_on_first=false test_resize_on_first=false test_geometry_drift_on_first=false
  test_repaired=false test_drift_tick=999 test_swap_on_first=false
  test_apply=true test_apply_request=false test_requests=0 test_arrangements=0
  test_window_tick=999 test_fix_on_request=0 test_service_active=true
  test_windows='[{"id":1,"app_id":"herdr-app"}]'
  test_new_windows='[{"id":1,"app_id":"herdr-app"},{"id":2,"app_id":"slack"}]'
  test_actual=$correct
  test_outputs=( "$docked" )
}
# Simulated time advances only in the parent shell, including between samples.
sleep() {
  test_tick=$((test_tick + 1))
  [ "$test_watching" = false ] || [ "$test_tick" -le "$test_limit" ]
}
niri_json() {
  local index=$test_tick
  case "$1" in
    outputs)
      [ "$test_fail_outputs" = false ] || return 1
      [ "$index" -lt "${#test_outputs[@]}" ] || index=$((${#test_outputs[@]} - 1))
      jq --argjson positions "$test_position_overrides" '
        with_entries(.key as $key |
          if .value.logical != null and $positions[$key] != null
          then .value.logical += $positions[$key] else . end)
      ' <<<"${test_outputs[$index]}"
      ;;
    workspaces)
      [ "$test_fail_workspaces" = false ] || return 1
      if [ "$test_tick" -ge "$test_drift_tick" ] && [ "$test_repaired" = false ]; then
        printf '%s\n' "$wrong"
      else
        printf '%s\n' "$test_actual"
      fi
      ;;
    windows)
      if [ "$test_tick" -ge "$test_window_tick" ]; then
        printf '%s\n' "$test_new_windows"
      else
        printf '%s\n' "$test_windows"
      fi
      ;;
    *) fail "unexpected IPC request: $*" ;;
  esac
}
# Existing scenarios use matching kernel metadata unless a test explicitly
# supplies stale compositor labels and a different live hardware identity.
layout_kernel_identities() {
  [ "$test_fail_kernel" = false ] || return 1
  if [ -n "$test_kernel_override" ]; then
    printf '%s\n' "$test_kernel_override"
  else
    jq 'with_entries(.value |= {make,model,serial})' <<<"$1"
  fi
}
layout_set_position() {
  [ "$#" -eq 3 ] || fail "unexpected position command: $*"
  test_position_calls=$((test_position_calls + 1))
  test_position_commands+=("$1:$2:$3")
  [ "$test_fail_position" = false ] || return 1
  if [ "$test_positions_apply" = true ]; then
    test_position_overrides=$(jq --arg connector "$1" --argjson x "$2" --argjson y "$3" \
      '.[$connector] = {x:$x,y:$y}' <<<"$test_position_overrides")
  fi
  if [ "$test_position_swap_on_first" = true ] && [ "$test_position_calls" -eq 1 ]; then
    test_outputs=( "$swapped" )
  fi
  if [ "$test_resize_on_first" = true ] && [ "$test_position_calls" -eq 1 ]; then
    test_outputs=( "$(jq '.["DP-1"].logical |= (.width = 1720 | .scale = 2)' <<<"$docked")" )
  fi
}
apply_expected_positions() {
  test_position_overrides=$(jq --argjson expected "$expected_positions" '. + $expected' <<<"$test_position_overrides")
}
layout_flock() {
  if [ "$1" = -n ] && [ "$test_tick" -le "$test_busy_until" ]; then return 1; fi
}
layout_service_is_running() { [ "$test_service_active" = true ]; }
apply_expected_placement() {
  test_actual=$(jq 'to_entries | map({name:.key,output:.value})' <<<"$expected_workspaces")
}
arrange_docked() {
  layout_positions_match || fail "app arrangement started before geometry was verified"
  test_arrangements=$((test_arrangements + 1))
  if [ "$test_apply" = true ]; then apply_expected_placement; fi
  if [ "$test_swap_on_first" = true ] && [ "$test_arrangements" -eq 1 ]; then
    test_outputs=( "$swapped" )
  fi
  if [ "$test_geometry_drift_on_first" = true ] && [ "$test_arrangements" -eq 1 ]; then
    test_position_overrides='{"DP-1":{"x":10,"y":0}}'
  fi
}
arrange_laptop() { arrange_docked; }
request_layout_reconciliation() {
  test_requests=$((test_requests + 1))
  if [ "$test_apply_request" = true ]; then
    apply_expected_placement
    apply_expected_positions
    test_repaired=true
    test_service_active=true
  elif [ "$test_requests" -eq "$test_fix_on_request" ]; then
    apply_expected_placement
  fi
}
run_watcher() { test_watching=true; watch_display_layout; }

reset_fixture
read_layout_outputs
assert_equal "$uw" DP-1 "ultrawide selection"
assert_equal "$aw" DP-2 "27-inch selection"
assert_equal "$edp" '' "closed panel excluded"
assert_equal "$(jq -r .notes <<<"$expected_workspaces")" DP-2 "Obsidian stays on the 27-inch with lid closed"
workspaces=$correct
layout_workspaces_match || fail "correct placement rejected"
workspaces=$(jq 'map(select(.name != "notes"))' <<<"$correct")
expect_status 1 layout_workspaces_match # docked notes is required even with the lid closed
workspaces=$(jq 'map(if .name == "notes" then .output = "DP-1" else . end)' <<<"$correct")
expect_status 1 layout_workspaces_match # reject notes alone on the wrong active external
workspaces=$wrong
expect_status 1 layout_workspaces_match
original_signature=$signature
# Connector enumeration order must not change the signature.
test_outputs=( "$(jq 'to_entries | reverse | from_entries' <<<"$docked")" )
read_layout_outputs
assert_equal "$signature" "$original_signature" "stable object ordering"
# Physical identities swapping the same connector keys must change it.
test_outputs=( "$swapped" )
read_layout_outputs
[ "$signature" != "$original_signature" ] || fail "identity swap invisible"
assert_equal "$uw" DP-2 "ultrawide follows identity"
test_outputs=( "$(jq '.["DP-1"].logical.x = 10' <<<"$docked")" )
read_layout_outputs
[ "$signature" != "$original_signature" ] || fail "geometry change invisible"
echo 'PASS: identity-aware signatures and swapped placement detection'

reset_fixture
test_outputs=( "$opened" )
read_layout_outputs
assert_equal "$(jq -r .notes <<<"$expected_workspaces")" DP-2 "open lid does not move notes off the 27-inch"
apply_expected_placement
workspaces=$test_actual
layout_workspaces_match || fail "open lid placement rejected"
test_outputs=( "$docked" )
read_layout_outputs
layout_workspaces_match || fail "lid close must preserve the docked notes target"
workspaces=$(jq 'map(if .name == "notes" then .output = "eDP-1" else . end)' <<<"$correct")
expect_status 1 layout_workspaces_match # notes on the laptop is no longer docked policy
for fixture in "$single" "$laptop"; do
  test_outputs=( "$fixture" )
  read_layout_outputs
  assert_equal "$(jq 'keys | length' <<<"$expected_workspaces")" 3 "fallback workspace count"
  apply_expected_placement
  workspaces=$test_actual
  layout_workspaces_match || fail "fallback placement rejected"
  workspaces=$(jq --arg output "$fallback_output" '. + [{name:"notes",output:$output}]' <<<"$workspaces")
  expect_status 1 layout_workspaces_match # fallback must still remove dock-only names
done
echo 'PASS: lid-open/closed and single-output policy'

reset_fixture
test_outputs=( "$single" "$single" "$docked" )
wait_for_stable_layout_outputs
assert_equal "$test_tick" 5 "wait for final docked topology"
assert_equal "$aw" DP-2 "second monitor detected after reconnect"
reset_fixture
for ((i = 0; i < 20; i++)); do
  if ((i % 2)); then test_outputs[$i]=$single; else test_outputs[$i]=$docked; fi
done
expect_status 1 wait_for_stable_layout_outputs
assert_equal "$test_tick" 12 "bounded settle attempts"
echo 'PASS: staggered reconnect and bounded settling'

reset_fixture
test_actual=$wrong
reconcile_display_layout
assert_equal "$test_arrangements" 1 "swapped placement corrected"
reset_fixture
test_swap_on_first=true
reconcile_display_layout
assert_equal "$test_arrangements" 2 "topology change during moves retries"
assert_equal "$uw" DP-2 "retry refreshes connector mapping"
reset_fixture
test_actual=$wrong test_apply=false
expect_status 75 reconcile_display_layout
assert_equal "$test_arrangements" 3 "bounded correction attempts"
reset_fixture
test_outputs=( "$no_outputs" )
expect_status 2 reconcile_display_layout
assert_equal "$test_arrangements" 0 "no moves with zero outputs"
assert_equal "$test_position_calls" 0 "no position writes with zero outputs"
reset_fixture
test_fail_outputs=true
expect_status 75 reconcile_display_layout
assert_equal "$test_arrangements" 0 "IPC errors never imply usable topology"
echo 'PASS: final placement verification, retries and suspend deferral'

reset_fixture
run_watcher
assert_equal "$test_requests" 0 "correct layout produces no restarts"
reset_fixture
test_drift_tick=5 test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "workspace drift corrected without connector change"
reset_fixture
test_actual=$wrong
run_watcher
assert_equal "$test_requests" 3 "persistent mismatch has bounded request budget"
reset_fixture
test_actual=$wrong test_busy_until=99
run_watcher
assert_equal "$test_requests" 0 "in-flight layout never interrupted"
reset_fixture
test_window_tick=5
run_watcher
assert_equal "$test_requests" 1 "new managed window reconciled once"
reset_fixture
test_fail_workspaces=true
expect_status 1 run_watcher
assert_equal "$test_requests" 0 "workspace IPC failures do not request layout resets"
reset_fixture
test_fail_outputs=true
expect_status 1 run_watcher
assert_equal "$test_tick" 3 "output IPC failure reconnect is bounded"
assert_equal "$test_requests" 0 "output IPC failures do not request layout resets"
reset_fixture
test_outputs=( "$no_outputs" )
run_watcher
assert_equal "$test_requests" 0 "no requests with zero outputs"
echo 'PASS: self-healing watcher, no-op/busy guards and retry budget'

reset_fixture
test_outputs=( "$docked" "$docked" "$docked" "$docked" "$docked" "$swapped" )
test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "connector identity swap reconciled once"
assert_equal "$uw" DP-2 "watcher refreshes physical monitor mapping"
reset_fixture
moved=$(jq '.["DP-2"].logical.x = 3500' <<<"$docked")
test_outputs=( "$docked" "$docked" "$docked" "$docked" "$docked" "$moved" )
test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "geometry change reconciles even when placement matches"
reset_fixture
test_new_windows='[{"id":1,"app_id":"herdr-app"},{"id":2,"app_id":"firefox"}]'
test_window_tick=5
run_watcher
assert_equal "$test_requests" 0 "unmanaged windows do not trigger reflow"
reset_fixture
test_actual=$wrong test_busy_until=5 test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "drift after a busy pass is not lost"
reset_fixture
test_actual=$wrong test_fix_on_request=3 test_drift_tick=9 test_limit=14
run_watcher
assert_equal "$test_requests" 6 "successful placement re-arms the retry budget"
reset_fixture
test_service_active=false test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "failed service recovers even when placement already matches"
reset_fixture
test_service_active=false
run_watcher
assert_equal "$test_requests" 3 "service recovery is bounded"
echo 'PASS: settled topology changes, lock recovery and budget/service recovery'

reset_fixture
# Exact failure shape from the live incident: the IPC labels remain unchanged,
# while the physical devices on those connectors have exchanged identities.
read_layout_outputs
cached_signature=$signature
test_kernel_override=$(jq 'with_entries(.value |= {make,model,serial})' <<<"$swapped")
# Mode sizes are fresh even while model/serial labels are stale.
test_outputs=( "$(jq '.["DP-1"].logical.width = 2560 | .["DP-2"].logical.width = 3440' <<<"$docked")" )
read_layout_outputs
assert_equal "$uw" DP-2 "live EDID overrides stale ultrawide label"
assert_equal "$aw" DP-1 "live EDID overrides stale 27-inch label"
[ "$signature" != "$cached_signature" ] || fail "kernel-only identity change invisible"
assert_equal "$(jq length <<<"$identity_disagreements")" 2 "stale identities diagnosed"
workspaces=$correct
expect_status 1 layout_workspaces_match
workspaces=$wrong
layout_workspaces_match || fail "physical placement rejected with stale Niri labels"
test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "stale-label placement self-heals once"
# A correct physical layout stays untouched even while IPC labels are stale.
test_requests=0 test_tick=0
run_watcher
assert_equal "$test_requests" 0 "correct physical layout is a no-op with stale labels"
reconcile_display_layout
assert_equal "$test_actual" "$(jq 'to_entries | map({name:.key,output:.value})' <<<"$expected_workspaces")" "reconciler follows live identity"
reset_fixture
test_fail_kernel=true
expect_status 1 read_layout_outputs
expect_status 1 run_watcher
assert_equal "$test_requests" 0 "unreadable kernel identity never falls back to stale Niri"
reset_fixture
test_fail_kernel=true
expect_status 75 reconcile_display_layout
assert_equal "$test_arrangements" 0 "no moves without a valid kernel identity"
assert_equal "$test_position_calls" 0 "no position writes without a valid kernel identity"
echo 'PASS: kernel EDID overrides stale compositor labels without unsafe fallback'

# Resume regression: workspace ownership is correct, but connector-bound
# overrides put the physical ultrawide on the right with an 880-pixel gap.
gap=$(jq '.["DP-1"].logical.x = 3440 | .["DP-2"].logical.x = 0' <<<"$docked")
reset_fixture
test_outputs=( "$gap" )
read_layout_outputs
workspaces=$correct
layout_workspaces_match || fail "incident fixture must have correct workspaces"
expect_status 1 layout_positions_match
original_reflow_signature=$reflow_signature
reconcile_display_layout
assert_equal "$test_position_calls" 2 "repair both connector-bound overrides"
assert_equal "${test_position_commands[*]}" 'DP-1:0:0 DP-2:3440:0' "identity-based position-only commands"
assert_equal "$reflow_signature" "$original_reflow_signature" "position repair preserves size/scale/identity"
assert_equal "$test_arrangements" 1 "arrange apps only after successful geometry repair"
layout_positions_match || fail "positions not restored"
reconcile_display_layout
assert_equal "$test_position_calls" 2 "correct positions never rewritten"
reset_fixture
test_outputs=( "$gap" )
test_apply_request=true
run_watcher
assert_equal "$test_requests" 1 "geometry-only fault fixed even with correct workspaces"
reset_fixture
test_outputs=( "$gap" )
run_watcher
assert_equal "$test_requests" 3 "persistent geometry mismatch has bounded requests"
assert_equal "$test_position_calls" 0 "only the locked worker writes positions"
echo 'PASS: correct workspaces plus blocked pointer repaired without feedback loop'

# The same repair follows the physical monitors after their connector names
# exchange again. No special meaning is attached to DP-1 or DP-2.
reset_fixture
test_outputs=( "$(jq '. as $o | .["DP-1"] = $o["DP-2"] | .["DP-2"] = $o["DP-1"]' <<<"$gap")" )
test_actual=$wrong
reconcile_display_layout
assert_equal "${test_position_commands[*]}" 'DP-2:0:0 DP-1:3440:0' "repair follows EDID after another swap"
# If identity changes during position IPC, settle again and recompute targets
# before app arrangement instead of trusting the obsolete connector map.
reset_fixture
test_outputs=( "$gap" )
test_position_swap_on_first=true
reconcile_display_layout
assert_equal "$uw" DP-2 "identity refreshed during position repair"
assert_equal "$test_arrangements" 1 "no app moves with obsolete identity targets"
layout_positions_match || fail "mid-repair identity swap not corrected"
reset_fixture
test_outputs=( "$gap" )
test_resize_on_first=true
reconcile_display_layout
assert_equal "$(jq -r --arg output "$aw" '.[$output].logical.x' <<<"$outputs")" 1720 "resize during repair refreshes shared edge"
assert_equal "$test_arrangements" 1 "no app moves with obsolete dimensions"
echo 'PASS: connector/identity/dimension changes during position repair are resampled'

reset_fixture
test_outputs=( "$gap" )
test_fail_position=true
expect_status 75 reconcile_display_layout
assert_equal "$test_position_calls" 3 "failed position command bounded to three passes"
assert_equal "$test_arrangements" 0 "no app moves after position command failure"
reset_fixture
test_outputs=( "$gap" )
test_positions_apply=false
expect_status 75 reconcile_display_layout
assert_equal "$test_position_calls" 6 "successful but ignored commands are verified and bounded"
assert_equal "$test_arrangements" 0 "no app moves if positions remain wrong"
reset_fixture
test_geometry_drift_on_first=true
reconcile_display_layout
assert_equal "$test_position_calls" 1 "geometry drift during window moves is repaired"
assert_equal "$test_arrangements" 2 "final geometry drift retries reconciliation"
echo 'PASS: position IPC failure, ignored changes and final drift never pass verification'

# Logical width, not the physical mode width, defines the shared edge. Leave
# scale/transform alone; Niri remains responsible for those settings.
reset_fixture
test_outputs=( "$(jq '.["DP-1"].logical |= (.width = 1720 | .height = 720 | .scale = 2)' <<<"$docked")" )
reconcile_display_layout
assert_equal "${test_position_commands[*]}" 'DP-2:1720:0' "flush shared edge uses observed logical width"
assert_equal "$(jq '.["DP-1"].logical.scale' <<<"$outputs")" 2 "scale preserved"
reset_fixture
resized=$(jq '.["DP-1"].logical |= (.width = 1720 | .height = 720 | .scale = 2) | .["DP-2"].logical.x = 1720' <<<"$docked")
test_outputs=( "$docked" "$docked" "$docked" "$docked" "$docked" "$resized" )
run_watcher
assert_equal "$test_requests" 1 "size/scale changes still trigger app reflow"
for fixture in "$single" "$laptop"; do
  reset_fixture
  test_outputs=( "$fixture" )
  reconcile_display_layout
  assert_equal "$test_position_calls" 0 "fallback positions untouched"
done
reset_fixture
test_outputs=( "$(jq '.["DP-1"].logical.x = 3440 | .["DP-2"].logical.x = 0' <<<"$opened")" )
reconcile_display_layout
assert_equal "$(jq -c '.["eDP-1"].logical' <<<"$outputs")" "$(jq -c '.["eDP-1"].logical' <<<"$opened")" "open laptop panel position/scale untouched"
assert_equal "$test_position_calls" 2 "only external pair repositioned with lid open"
reset_fixture
unmanaged=$(jq '.["HDMI-A-1"] = {make:"Other",model:"Unmanaged",serial:"other",logical:{x:9000,y:20,width:1920,height:1080,scale:1}}' <<<"$gap")
test_outputs=( "$unmanaged" )
reconcile_display_layout
assert_equal "$(jq -c '.["HDMI-A-1"].logical' <<<"$outputs")" "$(jq -c '.["HDMI-A-1"].logical' <<<"$unmanaged")" "unrelated display geometry untouched"
assert_equal "${test_position_commands[*]}" 'DP-1:0:0 DP-2:3440:0' "no unrelated output position command"
for width in null 0 -1 1.5 '"3440"'; do
  reset_fixture
  test_outputs=( "$(jq --argjson width "$width" '.["DP-1"].logical.width = $width' <<<"$docked")" )
  expect_status 1 read_layout_outputs
  assert_equal "$test_position_calls" 0 "invalid logical width never emits a position command"
done
reset_fixture
test_outputs=( "$(jq '.["DP-3"] = .["DP-1"]' <<<"$docked")" )
expect_status 1 read_layout_outputs
assert_equal "$test_position_calls" 0 "duplicate monitor model never guessed"
echo 'PASS: logical sizing, unchanged fallback/panel policy and invalid identity/dimensions'

echo 'All display layout regression tests passed.'
