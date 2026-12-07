# Pure local 1Password checks: no nixpkgs import or derivations.
let
  onePassword = import ../system/1password.nix { };
  system = import ../system/default.nix { config = { }; pkgs = { }; };
in
{
  cliEnabled = onePassword.programs._1password.enable;
  guiEnabled = onePassword.programs._1password-gui.enable;
  guiPolkitOwner = onePassword.programs._1password-gui.polkitPolicyOwners == [ "alexloewenthal" ];
  systemImports1Password = builtins.elem ../system/1password.nix system.imports;
}
