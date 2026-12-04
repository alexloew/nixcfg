#!/usr/bin/env bash
# Exercise the real docked arrangement with fixture adapters only. No Nix
# evaluation, compositor IPC, systemd calls or changes to the desktop.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
assert_equal() { [ "$1" = "$2" ] || fail "$3 (expected $2, got $1)"; }

extract_docked_function() {
  local line capture=false
  while IFS= read -r line; do
    [ "$line" != '    arrange_docked() {' ] || capture=true
    [ "$capture" = true ] || continue
    printf '%s\n' "$line"
    [ "$line" != '    }' ] || return 0
  done < "$root/home/desktop/displays.nix"
  fail 'could not extract arrange_docked'
}
function_source=$(extract_docked_function)
# Replace only the Nix package interpolation with a fixture command adapter.
# shellcheck disable=SC2016
niri_command='${niri}/bin/niri'
function_source=${function_source//"$niri_command"/fixture_niri}
# shellcheck disable=SC2016
[[ $function_source != *'${niri}'* ]] || fail 'unreplaced compositor command'
# Only trusted function source from displays.nix enters this fixture.
# shellcheck disable=SC1090
source <(printf '%s\n' "$function_source")

declare -A ensured=() owners=() indices=() app_targets=() widths=() heights=() removed=()
focus_commands=()
ensure_named_workspace() { ensured["$1"]=$2; }
remove_named_workspace() { removed["$1"]=true; }
move_app_to_workspace() { app_targets["$1"]=$2; }
set_app_column_width() { widths["$1"]=$2; }
set_app_window_height() { heights["$1"]=$2; }
fixture_niri() {
  [ "$1" = msg ] && [ "$2" = action ] || fail "unexpected compositor request: $*"
  shift 2
  case "$1" in
    move-workspace-to-monitor)
      [ "$#" -eq 4 ] && [ "$2" = --reference ] || fail "bad monitor move: $*"
      owners["$3"]=$4
      ;;
    move-workspace-to-index)
      [ "$#" -eq 4 ] && [ "$2" = --reference ] || fail "bad index move: $*"
      indices["$3"]=$4
      ;;
    focus-workspace) focus_commands+=("$2") ;;
    *) fail "unexpected compositor action: $*" ;;
  esac
}

for topology in closed open swapped swapped-open; do
  ensured=() owners=() indices=() app_targets=() widths=() heights=() removed=()
  focus_commands=()
  uw=DP-1 aw=DP-2 edp=''
  case "$topology" in open|swapped-open) edp=eDP-1 ;; esac
  case "$topology" in swapped|swapped-open) uw=DP-2; aw=DP-1 ;; esac
  arrange_docked
  for workspace in chat notes media; do
    assert_equal "${ensured[$workspace]-missing}" "$aw" "$workspace creation on physical 27-inch"
    assert_equal "${owners[$workspace]-missing}" "$aw" "$workspace ownership on physical 27-inch"
  done
  for workspace in web terminal; do
    assert_equal "${owners[$workspace]-missing}" "$uw" "$workspace ownership on physical ultrawide"
  done
  assert_equal "${indices[chat]-missing}" 1 'Slack above Obsidian'
  assert_equal "${indices[notes]-missing}" 2 'Obsidian between Slack and Spotify'
  assert_equal "${indices[media]-missing}" 3 'Spotify below Obsidian'
  assert_equal "${indices[web]-missing}" 1 'Chrome above Herdr'
  assert_equal "${indices[terminal]-missing}" 2 'Herdr below Chrome'
  assert_equal "${app_targets[md.Obsidian]-missing}" notes 'Obsidian has its own docked workspace'
  assert_equal "${app_targets[google-chrome]-missing}" web 'Chrome stays on web'
  assert_equal "${app_targets[herdr-app]-missing}" terminal 'Herdr stays on terminal'
  assert_equal "${app_targets[slack]-missing}" chat 'Slack stays on chat'
  assert_equal "${app_targets[spotify]-missing}" media 'Spotify stays on media'
  for app in md.Obsidian google-chrome herdr-app slack spotify; do
    assert_equal "${widths[$app]-missing}" '100%' "$app full column width"
    assert_equal "${heights[$app]-missing}" '100%' "$app full window height"
  done
  assert_equal "${removed[notes]-false}" false 'docked notes must not be removed'
  assert_equal "${removed[layout-staging]-false}" true 'temporary staging name removed'
  assert_equal "${focus_commands[*]}" 'chat web' 'initial visible external workspaces'
  printf 'PASS: docked %s arrangement (panel=%s)\n' "$topology" "${edp:-closed}"
done

preferred_output() {
  local line found=false
  while IFS= read -r line; do
    if [[ $line == *"_args = [ \"$1\" ];"* ]]; then found=true; fi
    if [ "$found" = true ] && [[ $line == *open-on-output* ]]; then
      printf '%s\n' "${line#*= }"
      return 0
    fi
  done < "$root/home/desktop/niri.nix"
  fail "missing preferred output for $1"
}
notes_output=$(preferred_output notes)
chat_output=$(preferred_output chat)
media_output=$(preferred_output media)
web_output=$(preferred_output web)
assert_equal "$notes_output" "$chat_output" 'initial notes rule matches Slack monitor'
assert_equal "$media_output" "$chat_output" 'initial media rule matches Slack monitor'
[ "$notes_output" != "$web_output" ] || fail 'notes rule must not target the ultrawide'
echo 'PASS: initial Niri workspace rules agree with docked reconciliation'
echo 'All docked arrangement regression tests passed.'
