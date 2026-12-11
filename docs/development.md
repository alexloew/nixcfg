# Development environment

## Shell and terminal

The interactive shell stack is:

- Zsh with completion, vi keybindings and fzf history search
- Starship prompt
- Herdr Desktop as the desktop terminal; Ghostty remains available
- tmux with `Ctrl+\` as the primary prefix
- Git, SSH and GitHub CLI configuration through Home Manager and shared Netflix modules

Useful tmux integrations include Yazi, Lazygit, popup shells and opening captured pane output in Helix. See [`cheatsheet.md`](cheatsheet.md) for keybindings.

## Editor

Helix is the primary editor. Language support includes:

| Language | Services |
|---|---|
| Python | Ruff, basedpyright, harper-ls |
| Rust | rust-analyzer, harper-ls |
| Nix | nil |
| Markdown | marksman, harper-ls |
| YAML | yaml-language-server |
| SQL | sqlfluff |

The configuration lives in `home/editors/helix.nix`.

## Command-line tools

`home/apps/cli.nix` supplies general utilities, including:

- Ripgrep, fzf, jq, tree, wget and unzip
- Yazi and Lazygit
- GCC, Make and pre-commit
- htop, btop, fastfetch and osquery
- PCI and video-device inspection tools
- Atlassian CLI and fallback Vim

`system/1password.nix` enables the 1Password CLI (`op`) and desktop app through the NixOS modules. GUI polkit integration is limited to `alexloewenthal`. Neither is a SOPS dependency. Vault sign-in remains user-managed; no vault credentials are stored in Nix configuration.

Run the 1Password configuration checks separately:

```bash
bash tests/1password.test.sh
```

These pure checks cover CLI and GUI enablement, the GUI polkit owner and the system import. They do not access a vault or test SOPS.

Shared Netflix modules provide organization-specific tools such as Newt, Metatron, Weep, Sourcegraph and the Netflix GitHub wrapper.

## Secret provisioning and recovery

`system/secrets.nix` configures sops-nix and installs the `age` and `sops` maintenance tools. It uses `nflx.core.falconSensor.ageKeyFile`, set to `/var/lib/sops-nix/nixcfg-core` in `flake.nix`, for the shared SOPS identity and its permission rule. This is a runtime path string, not a repository file or Nix store path.

Provision the matching existing private identity at that path before activation. Changing the configuration does not move, copy or create the key.

- `sops.age.generateKey = false` keeps automatic key generation disabled. Provision or restore this identity separately; a new identity cannot decrypt secrets encrypted to the old one.
- Tmpfiles rules keep the directory root-owned with mode `0700` and the existing key root-owned with mode `0600`. They do not create the key file or change its contents.
- SSH host-key discovery is disabled for both age and GnuPG; only the explicit age identity is configured.
- Core follows the root `sops-nix` input so both module import sites use the same SOPS instance.
- Keep a recovery copy in a secure vault, such as 1Password. Do not commit the private key or embed it in Nix expressions. Vault sign-in and backup remain manual.

`system/secrets.nix` does not declare application secrets. Core manages the Falcon secret declarations, and `flake.nix` selects its encrypted secrets file. For additional endpoint-owned secrets, add public `age1…` recipients to a local `.sops.yaml` and commit only SOPS-encrypted files. The private identity must remain outside Git and the Nix store.

Run the endpoint SOPS policy checks with Nix and jq available:

```bash
bash tests/secrets.test.sh
```

The SOPS checks cover the local identity policy, permissions, maintenance tools and module wiring. They do not test the 1Password CLI; Core’s own tests cover Falcon behavior. Both local test suites use stub values and local module data. They do not fetch inputs, evaluate the complete system, build packages or read private keys. Set `NIX_INSTANTIATE` if `nix-instantiate` is not on `PATH`.

### Encrypted SSH authorized keys

`system/network.nix` imports `system/ssh-authorized-keys.nix` instead of declaring public-key strings. The allowed keys live in `secrets/ssh-authorized-keys.enc.json`, encrypted to the public age recipient in `.sops.yaml`. The removed key is not included in that payload.

SSH authorization uses the existing private identity at `/var/lib/sops-nix/nixcfg.txt`, separately from Falcon's `/var/lib/sops-nix/nixcfg-core`. Provision the matching identity before activation; no key is generated, copied or replaced. Its tmpfiles rule sets `0600 root:root` without creating it.

At boot and switch activation, a child process decrypts and validates the public-key records, then atomically installs `/run/nixcfg-ssh-authorized-keys/alexloewenthal`. NixOS appends this runtime key source to its normal OpenSSH key files. The file is root-owned and mode `0444`: these are **public** keys, readable by the authenticating user but not writable by that user. Neither decrypted keys nor the private identity are placed in the Nix store. Dry activation does not decrypt anything.

A decryption or validation failure fails the activation snippet and removes the managed runtime file rather than preserving stale authorization. **Keep local console access and verify the identity before applying this change.** Other OpenSSH key sources are unchanged; existing sessions are not terminated. Encryption does not remove public keys from Git history or earlier system generations.

Update the encrypted file using public keys on stdin; this needs no private identity and writes no plaintext file:

```bash
bash scripts/encrypt-ssh-authorized-keys.sh < /path/to/authorized-public-keys
```

Before activation, verify decryption locally. This command displays only public-key fingerprints, not key bodies or the private identity:

```bash
(
  set -o pipefail
  sudo env SOPS_AGE_KEY_FILE=/var/lib/sops-nix/nixcfg.txt \
    sops decrypt --input-type json --output-type json secrets/ssh-authorized-keys.enc.json |
    jq -ej '.authorized_keys' | ssh-keygen -l -f /dev/stdin
)
```

Run `bash tests/ssh-authorized-keys.test.sh` for 16 pure module checks and isolated transaction fixtures. The fixtures mock crypto, key parsing and ownership; they test runtime permissions, replacement, cleanup, invalid/private-key rejection and failed encryption updates without accessing a real private identity. They do not establish that the provisioned identity can decrypt this ciphertext.

## Go development

`home/dev/go.nix` installs Go, gopls, golangci-lint, Delve and gotools. It sets:

```text
GOPATH=$HOME/go
GOBIN=$HOME/go/bin
```

`$HOME/go/bin` is added to the session path.

## Herdr

`home/dev/herdr.nix` installs the patched Herdr TUI from its flake, plus Herdr Core (`hc` / `herdr-core`) and Herdr Desktop from pinned nixpkgs. Core is version `0.1.18` at the current pin; adding it does not update inputs or run the upstream installer. The module also declares `~/.config/herdr/config.toml` through Home Manager. Settings use the Kanagawa theme, priority sorting, pane-border agent labels, symbol status indicators and terminal toasts, with sound and onboarding disabled.

An existing manual Core installation under `~/.local/bin` may take precedence over the managed package. Check with `type -a hc herdr-core` after activation. This configuration does not delete or modify manual installations; update the managed package through reviewed Nix changes, not `hc update`. Run `bash tests/herdr.test.sh` for seven pure checks covering package coexistence, the wrapper-detection patch and the existing agent integrations.

Edit settings in `home/dev/herdr.nix`, then build and activate as described in [`operations.md`](operations.md). The managed file is a read-only Nix-store symlink, so Herdr's settings UI cannot save changes to it. Sessions, snapshots, sockets, logs and plugin state remain writable and unmanaged.

On the first activation, Home Manager backs up an existing unmanaged `config.toml` as `config.toml.bak` using this flake's backup policy. If that backup already exists, preserve it under another name before activating; do not overwrite it.

### Agent integrations

`integrationTargets` in `home/dev/herdr.nix` declares the integrations Home Manager maintains:

| Agent | Configuration directory |
|---|---|
| Claude | `~/.claude` |
| Codex | `~/.codex` |
| OpenCode | `~/.config/opencode` |
| Hermes | `~/.hermes` |
| Pi | `~/.pi-nflx/agent` |

On each activation, after the shared agent-config updates, Home Manager creates any missing directories and runs the pinned Herdr package's integration installers. These use bundled assets and merge Herdr's registrations while preserving unrelated settings and hooks. Agent configuration stays writable. The activation respects Home Manager's dry-run mode and fails if an installer fails.

Pi targets the active Netflix agent directory, not `~/.pi/agent`, and leaves the existing `herdr-status` extension in place. Restart Pi or reload its extensions after activation to load the integration. Removing a target from `integrationTargets` stops future maintenance; it does not uninstall an existing integration.

A local package patch teaches Herdr's process detection to recognize wrapped AI-agent launchers. Review and remove the patch after equivalent behavior lands upstream.

## Distrobox and Podman

Rootless Podman is the container backend. NixOS configures:

- Docker command compatibility through Podman;
- DNS on the default Podman network;
- weekly pruning of dangling layers and build cache older than seven days;
- NVIDIA Container Device Interface generation; and
- `podman-compose`.

Home Manager declares mutable Distrobox environments in `home/dev/distrobox.nix`:

| Name | Image |
|---|---|
| `ubuntu` | `quay.io/toolbx/ubuntu-toolbox:26.04` |
| `fedora` | `registry.fedoraproject.org/fedora-toolbox:45` |
| `arch` | `quay.io/toolbx/arch-toolbox:latest` |

The boxes share `$HOME`, graphical/audio sockets and a read-only `/nix` mount. `nvidia=true` enables CUDA or explicit dGPU offload; the Intel iGPU still drives the desktop.

Create declared boxes:

```bash
distrobox assemble create --all
```

Common commands:

```bash
distrobox list
distrobox enter arch
distrobox rm arch

distrobox create \
  --name tumbleweed \
  --image registry.opensuse.org/opensuse/tumbleweed:latest

distrobox enter arch -- distrobox-export --app gimp
distrobox-host-exec systemctl status
```

Distrobox containers are mutable. Editing `assemble.ini` does not modify an existing container. Recreate deliberately when its base definition changes:

```bash
distrobox assemble create --replace --all
```

This discards and recreates matching containers; preserve any container-local work first.

## Virtual machines

NixOS enables libvirt with QEMU/KVM, UEFI, software TPM support and virt-manager. A oneshot service creates and starts libvirt's default NAT network when missing. Firewall and TCP MSS rules support VM traffic across the workstation VPN.

Launch the GUI:

```bash
virt-manager
```

Create a test VM from an ISO:

```bash
virt-install \
  --name nixos-test \
  --ram 4096 \
  --vcpus 2 \
  --cdrom /path/to/nixos.iso \
  --disk size=20 \
  --boot uefi
```

VM disks and configuration are mutable libvirt state. They are not rebuilt from this repository.

## Adding packages or modules

- Add user CLI/GUI packages under `home/apps/`.
- Add user-session tools under the relevant `home/` subtree.
- Add machine services under `system/`.
- Add host-specific overrides under `hosts/nixos/`.
- Add external sources in `flake.nix` and update only the named lock input where possible.

Follow [`operations.md`](operations.md) for syntax checks, builds and activation. Do not test changes by editing `/etc/nixos`.
