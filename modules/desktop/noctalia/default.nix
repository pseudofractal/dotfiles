{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  readToml = file: builtins.readFile file;

  coreFiles = [
    ./shell.toml
    ./theme.toml
    ./wallpaper.toml
    ./bar.toml
    ./services.toml
    ./control-center.toml
  ];

  pluginFiles = [
    ./plugins/DotNetRob/cat.toml
    ./plugins/plugins.toml
  ];

  localPluginsSource = ''
    [[plugins.source]]
    name = "local-overrides"
    kind = "path"
    location = "${./plugins/local}"
    enabled = true
  '';

  allToml = lib.concatMapStringsSep "\n" readToml (coreFiles ++ pluginFiles) + "\n" + localPluginsSource;
in {
  imports = [
    # keep-sorted start
    ./lrc_tty.nix
    inputs.noctalia.homeModules.default
    # keep-sorted end
  ];

  programs.noctalia = {
    enable = true;
    systemd.enable = true;
    package = config.dotfiles.graphical.nixgl.maybeWrap {
      package = inputs.noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default;
    };
    settings = allToml;
  };
}
