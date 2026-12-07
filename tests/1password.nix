# Pure local 1Password CLI checks: no nixpkgs import or derivations.
let
  cli = import ../system/1password.nix { };
  system = import ../system/default.nix { config = { }; pkgs = { }; };
in
{
  cliEnabled = cli.programs._1password.enable;
  noGuiDeclaration = !(cli.programs ? _1password-gui);
  systemImportsCli = builtins.elem ../system/1password.nix system.imports;
}
