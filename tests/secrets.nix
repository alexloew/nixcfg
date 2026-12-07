# Pure module checks: no nixpkgs import, derivations or private-key reads.
let
  mkSecrets = keyFile: import ../system/secrets.nix {
    pkgs = { age = "age"; sops = "sops"; };
    config.nflx.core.falconSensor.ageKeyFile = keyFile;
  };
  secrets = mkSecrets "/var/lib/sops-nix/nixcfg-core";
  alternateKeyPath = "/var/lib/sops-nix/test-identity";
  alternate = mkSecrets alternateKeyPath;
  system = import ../system/default.nix { config = { }; pkgs = { }; };
  flake = import ../flake.nix;
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
in
{
  existingKeyPath = secrets.sops.age.keyFile == "/var/lib/sops-nix/nixcfg-core";
  configuredKeyPathRespected = alternate.sops.age.keyFile == alternateKeyPath;
  runtimePathString = builtins.isString secrets.sops.age.keyFile;
  keyGenerationDisabled = secrets.sops.age.generateKey == false;
  noImplicitAgeSshKeys = secrets.sops.age.sshKeyPaths == [ ];
  noImplicitGpgSshKeys = secrets.sops.gnupg.sshKeyPaths == [ ];
  maintenanceTools = secrets.environment.systemPackages == [ "age" "sops" ];
  directoryPermissions = builtins.elem "d /var/lib/sops-nix 0700 root root -" secrets.systemd.tmpfiles.rules;
  existingKeyPermissions = builtins.elem "z /var/lib/sops-nix/nixcfg-core 0600 root root -" secrets.systemd.tmpfiles.rules;
  configuredKeyPermissionsRespected = builtins.elem "z ${alternateKeyPath} 0600 root root -" alternate.systemd.tmpfiles.rules;
  noInventedSecrets = !(secrets.sops ? secrets) && !(secrets.sops ? defaultSopsFile);
  systemImportsSecrets = builtins.elem ../system/secrets.nix system.imports;
  declaredSopsInput = flake.inputs.sops-nix.url == "github:Mic92/sops-nix";
  followsExistingNixpkgs = flake.inputs.sops-nix.inputs.nixpkgs.follows == "nixpkgs";
  coreSharesRootSops =
    flake.inputs.core.inputs.sops-nix.follows == "sops-nix"
    && lock.nodes.core.inputs.sops-nix == [ "sops-nix" ];
  sopsModuleWired = builtins.replaceStrings
    [ "inputs.sops-nix.nixosModules.sops" ] [ "" ]
    (builtins.readFile ../flake.nix) != builtins.readFile ../flake.nix;
}
