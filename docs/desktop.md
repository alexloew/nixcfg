# Desktop and display behavior

## Stack

The primary desktop is:

- **Login:** greetd with the DankMaterialShell greeter
- **Compositor:** Niri
- **Shell:** DankMaterialShell (DMS)
- **Fallback session:** GNOME remains installed and selectable
- **Graphics:** Intel iGPU drives displays; the NVIDIA RTX 500 Ada is available through PRIME offload

Niri owns outputs, workspaces, window rules and navigation. DMS owns the bar, launcher, notifications, theming, idle policy and its runtime layout fragments.

## Display topology

| Role | Output | Hardware | Logical position | Mode |
|---|---|---|---:|---|
| Left | `DP-1` | Dell AW3423DWF | `0,0` | 3440×1440 at 99.982 Hz |
| Center | `DP-2` | Dell AW2725DF | `3440,0` | 2560×1440 at 143.969 Hz |
| Right | `eDP-1` | Samsung laptop panel | `6000,0` when all outputs are present | 3840×2400 at scale 2 |

Output geometry is declared in `home/desktop/niri.nix`, matched by make/model/serial because connector names can swap. The display reconciler uses live kernel identity to assign workspaces and wallpapers and repair the known external pair's positions. It does not change modes, scale or transform.

## Named workspaces

| Key | Workspace | Preferred output | Application |
|---|---|---|---|
| `Super+1` | `notes` | AW2725DF / 27-inch, between `chat` and `media` | Obsidian |
| `Super+2` | `media` | AW2725DF / 27-inch, below `notes` | Spotify |
| `Super+3` | `web` | AW3423DWF / left, top | Chrome |
| `Super+4` | `terminal` | AW3423DWF / left, below `web` | Herdr Desktop |
| `Super+5` | `chat` | AW2725DF / center, top | Slack |

`Super+Shift+1` through `Super+Shift+5` move a column to the corresponding named workspace.

With both known external monitors connected, the managed workspaces form two side-by-side columns:

- **Left, 34-inch:** `web` above `terminal` — Chrome above Herdr Desktop.
- **27-inch:** `chat`, `notes`, `media` — Slack above Obsidian above Spotify.

Each app occupies its own full-size workspace. “Above” refers to workspace order in the overview, not two windows sharing the screen. The named-workspace keybindings remain unchanged. Opening the laptop lid does not move Obsidian: `notes` stays on the 27-inch. The laptop panel remains available for other workspaces.

With only the laptop panel connected, Niri cannot preserve multiple physical workspace columns. The reconciler therefore reproduces the accepted overview layout, excluding the extra empty workspace at the top:

| Index | Workspace | Windows |
|---:|---|---|
| 1 | `media` | Spotify |
| 2 | `web` | Obsidian, Chrome and Slack as horizontal window columns |
| 3 | `terminal` | Herdr Desktop |

The dock-only `notes` and `chat` names are removed after Obsidian and Slack merge into `web`. Niri retains its required empty spare workspace. This existing collapsed layout also applies to single-external fallback. When both known external monitors return, the reconciler restores the five workspaces onto those two monitors.

## Lid behavior

`system/hardware.nix` configures logind to suspend on lid close when undocked and to ignore the lid while docked. Niri consumes kernel lid events directly and owns the laptop panel's disconnect/reconnect state; its topology changes drive the Home Manager display watcher.

The greeter's Niri configuration keeps the laptop panel logically available while the lid is closed. This prevents a lid-closed, undocked boot from starting DMS with zero outputs. The setting is greeter-only; the logged-in session retains the normal lid and topology behavior below.

On resume, DMS keeps running and restores its own Wayland surfaces. The system does not restart graphical user services unconditionally: removing DMS's active lock surface makes Niri display its solid-red security fallback, while starting the display reconciler before any output is active creates a restart loop. The display watcher detects when the panel becomes available; a zero-output run exits successfully and waits for a later check.

There is deliberately no acpid-to-user-service lid bridge and no explicit `niri msg output eDP-1 off/on` pair. A lid-open event can arrive while systemd still has the user slice frozen; the user-manager call then fails, and an earlier explicit `off` would survive resume and leave Niri with no active output. Letting Niri consume the kernel lid state directly makes panel wake independent of user-service timing.

DMS system sound effects are disabled as a suspend-safety workaround. When AC or a dock disappears, Qt Multimedia can leave DMS's QFFmpeg audio-renderer thread attached to the removed PipeWire sink and crash Quickshell after resume. This does not disable application audio, DMS volume controls or media widgets.

### Docked lid close

1. Niri disconnects `eDP-1` from the kernel lid state.
2. The topology watcher observes the changed active-output signature.
3. The topology-aware display service restarts.
4. Both external workspace columns remain unchanged; Obsidian stays on `notes`, between `chat` and `media` on the 27-inch.
5. The previously active window regains focus, with Chrome as the fallback.

### Lid open

1. Niri reconnects `eDP-1` directly from the kernel lid state.
2. The topology watcher restarts the display reconciler.
3. With both external monitors connected, the two external workspace columns remain unchanged, including `notes` on the 27-inch.
4. The laptop panel is available for other workspaces, and the previously active window regains focus, with Chrome as the fallback.

## Startup applications

`configure-displays.service` starts with the graphical session. It:

1. discovers and validates the socket belonging to the live Niri process;
2. checks that an output is active, captures the focused window, then launches missing Spotify, Obsidian, Chrome, Herdr Desktop and Slack processes;
3. samples outputs again after app startup, waiting for four matching snapshots 0.5 seconds apart;
4. restores contiguous left/right positions for the known external pair, then resamples before moving windows;
5. creates the two external workspace columns when docked or the accepted collapsed laptop layout;
6. normalizes workspace order, window-column order and sizes;
7. removes empty named workspaces that do not belong in the active topology;
8. verifies the topology, managed output positions and workspace ownership;
9. restores the captured window if it still exists, otherwise focuses Chrome; and
10. releases the layout lock and keeps `swaybg` running as the service process.

Focus comes from a single snapshot before app startup, not from the last window moved during layout. Reconnect can temporarily report no focused window, and the original window can close; both cases use Chrome as the fallback. The helper verifies actual focus after IPC and retries at most three times, including a short wait for queued focus events. It issues no focus command if neither target exists. Failed passes also attempt focus cleanup without masking their original exit status; zero-output deferrals skip focus entirely. Focus failure does not restart an otherwise correct layout, and no focus enforcement continues after the pass.

`display-topology-watcher.service` checks Niri and the kernel every two seconds instead of relying on output-change events. It waits for two matching output signatures before acting. Signatures include connector, kernel-reported make/model/serial and Niri's logical geometry, so monitors exchanging the same `DP-1`/`DP-2` names are not mistaken for an unchanged setup. Both processes exclude outputs whose `logical` field is null, including the laptop panel with the lid closed.

Monitor identity comes from live Extended Display Identification Data (EDID) in `/sys/class/drm/card*-*/edid`. Niri can retain a previous monitor's model and serial on a connector after resume while correctly reporting the new monitor's modes. Trusting those labels made verification accept physically swapped workspaces. The helper checks each active connector's EDID header, base-block checksum and identity descriptors. It rejects missing, incomplete or ambiguous identities rather than falling back to Niri's cached labels. The reconciler logs model/serial disagreements. Its internal manufacturer value is the EDID three-letter code, not Niri's expanded make name.

The workaround restores both **workspace placement and external monitor positions**. A temporary position command targets a connector, not a physical monitor. When connectors swap after wake, a previously correct override can reverse the monitors and leave a gap that blocks pointer crossing—even while workspace ownership is correct.

When both known external monitors are active, the reconciler places the physical AW3423DWF ultrawide at `(0,0)` and the AW2725DF at `(ultrawide logical width,0)`. Using observed logical width keeps their shared edge contiguous without changing resolution or scale. It sends position commands only for mismatched outputs. It sends no position commands for the laptop panel, unrelated displays or single-output fallback layouts; Niri retains their position policy. Missing or ambiguous identities and invalid widths defer reconciliation rather than guessing. Manual position changes to the managed external pair are also corrected.

This is not a compositor fix: it does not refresh Niri's identity cache or change resolution, refresh rate, scale, transform or lid policy.

The watcher requests reconciliation for a settled identity/size/scale/transform change, a new managed application window, incorrect managed output positions or workspace ownership, or a stopped display service. Position-only changes do not cause another app reflow once geometry is correct. This catches swapped workspace groups and pointer-blocking gaps after resume even when connector names remain unchanged. Unrelated workspaces are not checked.

### Resume recovery and loop prevention

- A shared runtime lock prevents the watcher from interrupting an in-progress layout pass. Temporary staging workspaces cannot trigger another restart. A crash releases the lock, and `swaybg` does not inherit it.
- The reconciler samples outputs after app startup rather than acting on an earlier snapshot. Each settling attempt uses at most twelve samples. After position commands, it settles again and checks identity, dimensions and positions before moving windows. It retries a failed position repair, changed topology or incorrect final assignment up to three times.
- The watcher makes at most three requests for a persistent mismatch. Correct positions and workspace ownership with a running service, a new settled topology or a new managed window resets that budget. An already-correct layout does not trigger a restart.
- Verification failure exits with status 75 and logs the expected assignments. Systemd does not automatically restart that status; the watcher's bounded budget controls recovery instead.
- Watcher IPC reads and output-position commands have a five-second timeout. Three consecutive failed snapshots, including unreadable or ambiguous kernel identities, restart the watcher so it retries live state and rediscovers the Niri socket. Neither process restarts DMS or the compositor, changes output modes or overrides lid handling.

Application placement uses observed Wayland app IDs:

| Application | App ID |
|---|---|
| Spotify | `spotify` |
| Obsidian | `md.obsidian.Obsidian` (also accepts legacy `md.Obsidian`) |
| Chrome | `google-chrome` |
| Herdr Desktop | `herdr-app` |
| Slack | `slack` (rules also accept `Slack`) |

Window rules provide initial placement. The reconciler normalizes existing windows whenever it starts, making topology changes idempotent. Evaluation alone does not move windows.

## Configuration ownership

| Concern | File |
|---|---|
| Declared output mode, scale, transform and baseline position | `home/desktop/niri.nix` |
| Live identity-based position recovery for the external pair | `home/desktop/display-layout.sh` |
| Named workspace/output mapping | `home/desktop/niri.nix` |
| App placement and opacity | `home/desktop/niri.nix` |
| Lid suspend policy and native panel handling | `system/hardware.nix` and Niri |
| Service wiring, app reflow, wallpaper and startup | `home/desktop/displays.nix` |
| Topology settling, placement validation and bounded recovery | `home/desktop/display-layout.sh` |
| Live kernel EDID identity and validation | `home/desktop/display-edid.sh` |
| DMS bar, theme and idle policy | `home/desktop/dms.nix` |
| Greeter | `system/desktop/dms-greeter.nix` |
| P16s hardware profile, GPU drivers and PRIME offload | `flake.nix` (`nixos-hardware`) |
| NVIDIA suspend and runtime power policy | `system/nvidia.nix` |

There is deliberately no DRM hotplug udev rule that restarts `configure-displays.service`. A previous rule formed a modeset/uevent restart loop during boot. Niri applies declared output configuration natively when outputs connect; the reconciler repairs only the known external pair's positions when stale identity or connector overrides leave them wrong.

## Inspect the live layout

Manual commands use the terminal's `NIRI_SOCKET`. A stale value can report "No such file or directory" even while Niri is running; discover and validate a live socket before issuing manual IPC. The services do this themselves rather than trusting their inherited environment.

```bash
niri msg outputs
niri msg --json workspaces | jq .
niri msg --json windows | jq .
systemctl --user status configure-displays.service
systemctl --user status display-topology-watcher.service
```

Run the fixture regression tests with Bash, jq and GNU coreutils installed. They do not contact Niri or systemd, evaluate Nix, or change the desktop:

```bash
bash tests/display-edid.test.sh
bash tests/display-layout.test.sh
bash tests/display-docked.test.sh
bash tests/display-focus.test.sh
```

Validate generated KDL before activation:

```bash
niri validate --config /path/to/generated/config.kdl
```

See [`cheatsheet.md`](cheatsheet.md) for navigation and screenshot keybindings.
