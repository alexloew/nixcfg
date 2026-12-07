# 1Password CLI (op) and desktop app. Vault sign-in remains user-managed.
{ ... }:

{
  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ "alexloewenthal" ];
  };
}
