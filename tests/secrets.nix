# Pure module checks: no nixpkgs import, derivations or private-key reads.
let
  secrets = import ../system/secrets.nix {
    pkgs = { age = "age"; sops = "sops"; };
  };
  cli = import ../system/1password.nix { };
  system = import ../system/default.nix { config = { }; pkgs = { }; };
  flake = import ../flake.nix;
in
{
  cliEnabled = cli.programs._1password.enable;
  noGuiDeclaration = !(cli.programs ? _1password-gui);
  existingKeyPath = secrets.sops.age.keyFile == "/var/lib/sops-nix/key.txt";
  runtimePathString = builtins.isString secrets.sops.age.keyFile;
  keyGenerationDisabled = secrets.sops.age.generateKey == false;
  noImplicitAgeSshKeys = secrets.sops.age.sshKeyPaths == [ ];
  noImplicitGpgSshKeys = secrets.sops.gnupg.sshKeyPaths == [ ];
  maintenanceTools = secrets.environment.systemPackages == [ "age" "sops" ];
  directoryPermissions = builtins.elem "d /var/lib/sops-nix 0700 root root -" secrets.systemd.tmpfiles.rules;
  existingKeyPermissions = builtins.elem "z /var/lib/sops-nix/key.txt 0600 root root -" secrets.systemd.tmpfiles.rules;
  noInventedSecrets = !(secrets.sops ? secrets) && !(secrets.sops ? defaultSopsFile);
  systemImportsSecrets = builtins.elem ../system/secrets.nix system.imports;
  systemImportsCli = builtins.elem ../system/1password.nix system.imports;
  declaredSopsInput = flake.inputs.sops-nix.url == "github:Mic92/sops-nix";
  followsExistingNixpkgs = flake.inputs.sops-nix.inputs.nixpkgs.follows == "nixpkgs";
  sopsModuleWired = builtins.replaceStrings
    [ "inputs.sops-nix.nixosModules.sops" ] [ "" ]
    (builtins.readFile ../flake.nix) != builtins.readFile ../flake.nix;
}
