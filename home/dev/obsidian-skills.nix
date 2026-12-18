{ lib, pkgs, ... }:

let
  source = pkgs.fetchFromGitHub {
    owner = "obsidianmd";
    repo = "obsidian-skills";
    rev = "43d0e1faa2c671b07264cfd5e2406d6f5745eba5";
    hash = "sha256-Xk2U/52txz+Yei9IW0Uv24PmZIDKpasWYjt/bURRzKs=";
  };

  skills = [
    "defuddle"
    "json-canvas"
    "knap"
    "obsidian-bases"
    "obsidian-cli"
    "obsidian-headless"
    "obsidian-markdown"
  ];

  # Match PI_CODING_AGENT_DIR in herdr.nix.
  skillDir = ".pi-nflx/agent/skills";
in
{
  home.file = lib.listToAttrs (
    map (name: {
      name = "${skillDir}/${name}";
      value.source = "${source}/plugins/obsidian/skills/${name}";
    }) skills
  );
}
