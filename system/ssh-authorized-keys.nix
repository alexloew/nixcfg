# Endpoint-owned public keys, encrypted in Git and decrypted only at activation.
# Do not use users.*.openssh.authorizedKeys.keyFiles: it reads at build time.
{ lib, pkgs, ... }:

let
  identity = "/var/lib/sops-nix/nixcfg.txt";
  runtimeFile = "/run/nixcfg-ssh-authorized-keys/alexloewenthal";
  ciphertext = pkgs.writeText "ssh-authorized-keys.enc.json" (
    builtins.readFile ../secrets/ssh-authorized-keys.enc.json
  );
  decrypt = pkgs.writeShellScript "nixcfg-decrypt-ssh-authorized-keys" (
    builtins.readFile ./ssh-authorized-keys.sh
  );
  toolPath = lib.makeBinPath [ pkgs.coreutils pkgs.sops pkgs.jq pkgs.openssh ];
in
{
  # This option merges with NixOS's normal system and home-directory key files.
  services.openssh.authorizedKeysFiles = [ "/run/nixcfg-ssh-authorized-keys/%u" ];

  # Boot and switch activation both run after accounts and /etc are available.
  # The child process contains its PATH, error handling and cleanup traps.
  system.activationScripts.nixcfgSshAuthorizedKeys = {
    deps = [ "users" "etc" ];
    supportsDryActivation = false;
    text = ''
      ${pkgs.coreutils}/bin/env PATH=${lib.escapeShellArg toolPath} \
        ${decrypt} ${lib.escapeShellArg identity} ${ciphertext} \
        ${lib.escapeShellArg runtimeFile}
    '';
  };

  # Tighten the existing identity's permissions; never create or replace it.
  systemd.tmpfiles.rules = [ "z ${identity} 0600 root root -" ];
}
