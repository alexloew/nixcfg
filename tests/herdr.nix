# Pure local Herdr package/wiring checks: no nixpkgs import or installer.
let
  contains = needle: text: builtins.replaceStrings [ needle ] [ "" ] text != text;
  module = import ../home/dev/herdr.nix {
    config.home.homeDirectory = "/home/fixture";
    lib = {
      escapeShellArg = value: value;
      escapeShellArgs = builtins.concatStringsSep " ";
      hm.dag.entryAfter = after: script: { inherit after script; };
    };
    pkgs = {
      stdenv.hostPlatform.system = "x86_64-linux";
      herdr-core = "nixpkgs-herdr-core";
      herdr-desktop = "nixpkgs-herdr-desktop";
      coreutils = "coreutils";
      formats.toml = _: { generate = _: value: value; };
    };
    inputs.herdr.packages.x86_64-linux.default.overrideAttrs = override:
      (override { patches = [ "upstream.patch" ]; }) // {
        __toString = _: "patched-herdr";
      };
  };
  packages = builtins.map builtins.toString module.home.packages;
  activation = module.home.activation.herdrIntegrations;
in
{
  coreInstalled = builtins.elem "nixpkgs-herdr-core" packages;
  desktopRetained = builtins.elem "nixpkgs-herdr-desktop" packages;
  tuiRetained = builtins.elem "patched-herdr" packages;
  onlyIntendedPackages = builtins.length packages == 3;
  wrapperPatchRetained = (builtins.head module.home.packages).patches == [
    "upstream.patch"
    ../home/dev/herdr-agent-detection-wrappers.patch
  ];
  integrationsRetained = activation.after == [
    "linkGeneration"
    "installPiNflxExtensions"
    "updateClaudeConfig"
    "updateClaudeMcpServers"
    "updateCodexConfig"
    "updateHermesConfig"
    "updateOpenCodeConfig"
  ] && contains "for target in claude codex opencode hermes pi; do" activation.script
    && contains "run patched-herdr/bin/herdr integration install" activation.script;
  noCoreInstaller = !(contains "releases.herdr.dev/core/install.sh" activation.script)
    && !(contains "hc update" activation.script);
}
