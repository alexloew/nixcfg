{
  description = "NixOS Baseline flake with DetSys and Home Manager";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/*";
    fh.url = "https://flakehub.com/f/DeterminateSystems/fh/*.tar.gz";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nflx-nixcfg.url = "git+https://netflix.ghe.com/ncselinuxdesktop/nflx-nixcfg";

    # Dank Material Shell - Wayland desktop shell
    dms = {
      url = "github:AvengeMedia/DankMaterialShell/stable";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # dgop - System monitoring for DMS
    dgop = {
      url = "github:AvengeMedia/dgop";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Netflix corporate baseline: Smallstep, Fleet and Falcon.
    core = {
      url = "git+https://netflix.ghe.com/ncselinuxdesktop/nixcfg-core";
      inputs.nixpkgs.follows = "nixpkgs";
      # Both module import sites must use the same SOPS flake instance.
      inputs.sops-nix.follows = "sops-nix";
    };

    # herdr - terminal workspace manager / multiplexer for AI coding agents
    herdr = {
      url = "github:ogulcancelik/herdr";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # OpenLogi - Logitech HID++ device manager
    openlogi = {
      url = "github:AprilNEA/OpenLogi";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      determinate,
      fh,
      home-manager,
      dms,
      dgop,
      ...
    }@inputs:
    let
      system = "x86_64-linux";
      # Use the Hydra-built nixpkgs package so cache.nixos.org can substitute
      # Niri while keeping one shared build across the session, greeter, and IPC.
      niriPackage = nixpkgs.legacyPackages.${system}.niri;
    in
    {
      nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs niriPackage; };
        modules = [
          # Model-specific hardware defaults and future upstream quirks.
          inputs.nixos-hardware.nixosModules.lenovo-thinkpad-p16s-intel-gen3

          # Host configuration (branches to system modules)
          ./hosts/nixos

          # Determinate Systems Nix
          determinate.nixosModules.default
          { environment.systemPackages = [ fh.packages.x86_64-linux.default ]; }

          # Secret provisioning; the private age identity stays outside Nix.
          inputs.sops-nix.nixosModules.sops

          # Home Manager
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.extraSpecialArgs = { inherit inputs niriPackage; };
            home-manager.backupFileExtension = "bak";
            home-manager.users.alexloewenthal = import ./home;
          }

          # Netflix corporate baseline (Smallstep, Fleet and Falcon).
          inputs.core.nixosModules.corp-base
          {
            # Ciphertext only; provision the matching age identity separately
            # at /var/lib/sops-nix/nixcfg-core. Initial startup requires a reboot.
            nflx.core.falconSensor.secretsFile = "${inputs.core}/secrets/falcon.yaml";
            nflx.core.falconSensor.ageKeyFile = "/var/lib/sops-nix/nixcfg-core";
            nflx.core.falconSensor.cloud = "us-2";
          }

          # Orbit becomes active before osquery creates its manager socket.
          # Wait before Core's route helper applies the step-agent ACL; otherwise
          # its first start races osquery and makes activation report a failure.
          ({ config, lib, ... }: {
            systemd.services.step-agent-osquery-route = lib.mkIf config.nflx.core.deviceIdentity.osqueryExtension.enable {
              preStart = ''
                socket=${lib.escapeShellArg "${config.services.orbit.rootDirectory}/orbit-osquery.em"}
                for ((attempt = 0; attempt < 300; attempt++)); do
                  if [ -S "$socket" ]; then
                    exit 0
                  fi
                  sleep 0.1
                done
                echo "Timed out after 30s waiting for the Orbit osquery socket: $socket" >&2
                exit 1
              '';
            };
          })

          # Netflix modules
          inputs.nflx-nixcfg.nixosModules.newt
          inputs.nflx-nixcfg.nixosModules.pulse-vpn
          inputs.nflx-nixcfg.nixosModules.ai
          inputs.nflx-nixcfg.nixosModules.metatron
          inputs.nflx-nixcfg.nixosModules.python
          inputs.nflx-nixcfg.nixosModules.git
          inputs.nflx-nixcfg.nixosModules.ssh-agent
          inputs.nflx-nixcfg.nixosModules.gh
          {
            nflx = {
              username = "alexloewenthal";
              nix-ld.enable = true;
              vpn.pulse.url = "https://pcs.flxvpn.net/emp";
              ssh-agent.enable = true;
              vpn.pulse.browser-extensions = [ ];
              genai.disable-project-id-warning = true;
            };
          }

          # Overlays (kept in their own dir; see ./overlays)
          {
            nixpkgs.overlays = [
              (import ./overlays/openconnect-patched)
              (import ./overlays/opencode-node-modules)
            ];
          }

          # Split-tunnel routing fix for the emp-split gateway.
          #
          # nm-openconnect-pulse-sso's recovery layer force-adds a default route
          # via tun0 (post-connect add-default-route + reconnect
          # fix-default-route hooks, both gated behind enableRecovery). That is
          # correct for the full-tunnel /emp gateway, but on /emp-split it turns
          # the split tunnel into a full tunnel: external traffic gets pushed
          # into the tunnel, which the split gateway won't egress, so only
          # internal hosts are reachable. The module has no separate toggle, so
          # mask just these two hooks while keeping the rest of recovery
          # (auto-reconnect, suspend/resume, docker route narrowing, dns flush).
          # The gateway's own split-include routes (10/8, 172.16/16, ...) still
          # send internal traffic via tun0; external falls through to the LAN
          # default route.
          ({ lib, ... }: {
            environment.etc."vpnc/post-connect.d/add-default-route".enable = lib.mkForce false;
            environment.etc."vpnc/reconnect.d/fix-default-route".enable = lib.mkForce false;
          })
        ];
      };
    };
}
