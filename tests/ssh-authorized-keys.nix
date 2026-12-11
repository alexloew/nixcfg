# Pure local data checks: no nixpkgs import, store realisation or private-key IO.
let
  contains = needle: text: builtins.replaceStrings [ needle ] [ "" ] text != text;
  recipient = "age1z9yrlyrhyh24r503zkvt73g37uxrsa9cs3606nqm842yl0s8eapqv6pnwr";
  module = import ../system/ssh-authorized-keys.nix {
    lib = {
      escapeShellArg = value: "'${value}'";
      makeBinPath = packages: builtins.concatStringsSep ":" (
        builtins.map (package: "${package}/bin") packages
      );
    };
    pkgs = {
      coreutils = "/fixture/coreutils";
      sops = "/fixture/sops";
      jq = "/fixture/jq";
      openssh = "/fixture/openssh";
      writeText = name: _: "/fixture/${name}";
      writeShellScript = name: _: "/fixture/${name}";
    };
  };
  network = import ../system/network.nix { config = { }; pkgs = { }; };
  activation = module.system.activationScripts.nixcfgSshAuthorizedKeys;
  cipher = builtins.fromJSON (builtins.readFile ../secrets/ssh-authorized-keys.enc.json);
  noBackend = name: (cipher.sops.${name} or [ ]) == [ ];
  policy = builtins.readFile ../.sops.yaml;
in
{
  networkImportsModule = builtins.elem ../system/ssh-authorized-keys.nix network.imports;
  noInlineKeys = (network.users.users.alexloewenthal.openssh.authorizedKeys.keys or [ ]) == [ ]
    && !(contains "ssh-ed25519 " (builtins.readFile ../system/network.nix));
  runtimeFileAdded = module.services.openssh.authorizedKeysFiles == [
    "/run/nixcfg-ssh-authorized-keys/%u"
  ];
  sshDefaultsPreserved = !(module.services.openssh ? settings)
    && !(module.services.openssh ? authorizedKeysInHomedir);
  identityPermissions = module.systemd.tmpfiles.rules == [
    "z /var/lib/sops-nix/nixcfg.txt 0600 root root -"
  ];
  globalSopsUntouched = !(module ? sops);
  falconUntouched = !(module ? nflx);
  activationOrdering = activation.deps == [ "users" "etc" ];
  noDryActivationDecryption = activation.supportsDryActivation == false;
  explicitIdentity = contains "'/var/lib/sops-nix/nixcfg.txt'" activation.text
    && !(contains "/var/lib/sops-nix/nixcfg-core" activation.text);
  runtimeOnlyTarget = contains "'/run/nixcfg-ssh-authorized-keys/alexloewenthal'" activation.text
    && contains "/fixture/ssh-authorized-keys.enc.json" activation.text;
  controlledTools = contains "PATH='/fixture/coreutils/bin:/fixture/sops/bin:/fixture/jq/bin:/fixture/openssh/bin'" activation.text
    && contains "/fixture/nixcfg-decrypt-ssh-authorized-keys" activation.text;
  encryptedData = contains "ENC[AES256_GCM," cipher.authorized_keys;
  selectedRecipientOnly = builtins.length cipher.sops.age == 1
    && (builtins.head cipher.sops.age).recipient == recipient;
  noOtherKeyBackends = builtins.all noBackend [ "kms" "gcp_kms" "azure_kv" "hc_vault" "hckms" "pgp" ];
  creationRuleScoped = contains recipient policy
    && contains "^secrets/ssh-authorized-keys\\.enc\\.json$" policy;
}
