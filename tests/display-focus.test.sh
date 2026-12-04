#!/usr/bin/env bash
# Pure fixture tests: no compositor IPC, systemd operations or Nix evaluation.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/home/desktop/display-focus.sh"
layout_jq() { jq "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
assert_equal() { [ "$1" = "$2" ] || fail "$3 (expected $2, got $1)"; }
expect_status() {
  local expected=$1 actual=0
  shift
  "$@" || actual=$?
  assert_equal "$actual" "$expected" "exit status for $*"
}
reset_fixture() {
  unset layout_previous_window_id
  test_tick=0 test_read_fail_until=-1 test_focus_fail_count=0
  test_focus_ignore=false test_close_on_focus='' test_steal_tick=999
  test_focus_commands=()
  test_windows='[
    {"id":20,"app_id":"md.obsidian","is_focused":false},
    {"id":42,"app_id":"org.example.Editor","is_focused":true},
    {"id":10,"app_id":"google-chrome","is_focused":false}
  ]'
}
set_focused() {
  test_windows=$(jq --argjson id "$1" 'map(.is_focused = (.id == $id))' <<<"$test_windows")
}
focused_id() { jq -r '.[] | select(.is_focused) | .id' <<<"$test_windows"; }
niri_json() {
  [ "$1" = windows ] || fail "unexpected IPC query: $*"
  [ "$test_tick" -gt "$test_read_fail_until" ] || return 1
  printf '%s\n' "$test_windows"
}
layout_focus_window() {
  [ "$#" -eq 1 ] || fail "unexpected focus arguments: $*"
  test_focus_commands+=("$1")
  if [ "$1" = "$test_close_on_focus" ]; then
    test_windows=$(jq --argjson id "$1" 'map(select(.id != $id))' <<<"$test_windows")
    return 1
  fi
  [ "${#test_focus_commands[@]}" -gt "$test_focus_fail_count" ] || return 1
  [ "$test_focus_ignore" = false ] || return 0
  set_focused "$1"
}
sleep() {
  test_tick=$((test_tick + 1))
  if [ "$test_tick" -eq "$test_steal_tick" ]; then set_focused 20; fi
}

reset_fixture
capture_layout_focus
assert_equal "$layout_previous_window_id" 42 "capture the pre-layout window"
set_focused 20 # The last width adjustment focuses Obsidian.
restore_layout_focus
assert_equal "$(focused_id)" 42 "restore an unmanaged prior window too"
assert_equal "${test_focus_commands[*]}" 42 "do not recapture temporary layout focus"
reset_fixture
set_focused 20
capture_layout_focus
set_focused 42
restore_layout_focus
assert_equal "$(focused_id)" 20 "preserve Obsidian when it really was the prior choice"
reset_fixture
capture_layout_focus
restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 0 "already-correct focus needs no command"
echo 'PASS: pre-layout focus survives temporary layout focus changes'

reset_fixture
test_windows=$(jq 'map(.is_focused = false)' <<<"$test_windows")
capture_layout_focus
assert_equal "$layout_previous_window_id" '' "reconnect may have no focused window"
set_focused 20
restore_layout_focus
assert_equal "$(focused_id)" 10 "empty snapshot falls back to Chrome, not Obsidian"
reset_fixture
capture_layout_focus
test_windows=$(jq 'map(select(.id != 42))' <<<"$test_windows")
set_focused 20
restore_layout_focus
assert_equal "$(focused_id)" 10 "closed prior window falls back to Chrome"
reset_fixture
set_focused 20
restore_layout_focus
assert_equal "$(focused_id)" 10 "unset prior snapshot falls back to Chrome"
reset_fixture
test_read_fail_until=0
capture_layout_focus
assert_equal "$layout_previous_window_id" '' "failed initial query leaves no stale snapshot"
test_read_fail_until=-1
set_focused 20
restore_layout_focus
assert_equal "$(focused_id)" 10 "failed capture falls back once IPC recovers"
reset_fixture
set_focused 20
test_windows=$(jq 'map(if .id == 10 then .app_id = "GOOGLE-CHROME" else . end)
  + [{id:99,app_id:"google-chrome",is_focused:false}] | reverse' <<<"$test_windows")
restore_layout_focus
assert_equal "$(focused_id)" 10 "Chrome fallback is case-insensitive and deterministic"
echo 'PASS: missing, closed or unreadable prior focus uses Chrome fallback'

reset_fixture
capture_layout_focus
set_focused 20
test_close_on_focus=42
restore_layout_focus
assert_equal "${test_focus_commands[*]}" '42 10' "refresh inventory after a close during focus IPC"
assert_equal "$(focused_id)" 10 "Chrome wins after the previous window disappears"
reset_fixture
capture_layout_focus
set_focused 20
test_focus_fail_count=2
restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 3 "transient action failures retry within the budget"
assert_equal "$(focused_id)" 42 "recover prior focus after transient IPC failure"
reset_fixture
capture_layout_focus
set_focused 20
test_steal_tick=1
restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 2 "queued Obsidian focus is detected by verification"
assert_equal "$(focused_id)" 42 "restore again after a queued focus event"
echo 'PASS: window-close races, transient failures and queued focus events'

reset_fixture
capture_layout_focus
set_focused 20
test_focus_ignore=true
expect_status 1 restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 3 "ignored IPC acknowledgements never pass verification"
assert_equal "$test_tick" 3 "ignored actions have bounded retries"
reset_fixture
capture_layout_focus
set_focused 20
test_focus_fail_count=99
expect_status 1 restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 3 "persistent action failures are bounded"
reset_fixture
capture_layout_focus
test_read_fail_until=99
expect_status 1 restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 0 "unreadable inventory never guesses a focus target"
assert_equal "$test_tick" 3 "IPC read failures are bounded"
reset_fixture
test_windows='[{"id":20,"app_id":"md.obsidian","is_focused":true}]'
expect_status 1 restore_layout_focus
assert_equal "${#test_focus_commands[@]}" 0 "no prior window or Chrome means no arbitrary focus command"
assert_equal "$(focused_id)" 20 "missing fallback leaves the current window alone"
echo 'PASS: bounded failure handling without optimistic success or arbitrary focus'

reset_fixture
cleanup_status=0
cleanup_output=$(
  capture_layout_focus
  trap 'restore_layout_focus || true; printf "cleanup-focus=%s\n" "$(focused_id)"' EXIT
  set_focused 20
  exit 75
) || cleanup_status=$?
assert_equal "$cleanup_status" 75 "EXIT focus cleanup preserves layout failure status"
assert_equal "$cleanup_output" 'cleanup-focus=42' "failed layout still restores focus"
reset_fixture
cleanup_status=0
(
  capture_layout_focus
  trap 'restore_layout_focus || true' EXIT
  set_focused 20
  test_focus_ignore=true
  exit 75
) || cleanup_status=$?
assert_equal "$cleanup_status" 75 "failed focus cleanup must not mask the layout failure"
echo 'PASS: failed-pass cleanup preserves the original failure status'
echo 'All display focus regression tests passed.'
