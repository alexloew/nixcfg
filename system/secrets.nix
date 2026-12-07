# SOPS provisioning with an existing machine identity kept outside the store.
{ pkgs, ... }:

{
  environment.systemPackages = with pkgs; [ age sops ];

  sops = {
    age = {
      keyFile = "/var/lib/sops-nix/key.txt";
      generateKey = false; # Use your existing identity.
      sshKeyPaths = [ ];
    };
    # Do not implicitly derive additional identities from SSH host keys.
    gnupg.sshKeyPaths = [ ];
  };

  # Manage permissions without creating, copying or replacing the private key.
  systemd.tmpfiles.rules = [
    "d /var/lib/sops-nix 0700 root root -"
    "z /var/lib/sops-nix/key.txt 0600 root root -"
  ];
}
