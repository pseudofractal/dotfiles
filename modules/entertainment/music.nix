{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;
  ytmRsThemeDir = ./ytm-rs/themes;

  # Mochy links Nix's alsa-lib, which can't see the host's PipeWire ALSA plugin
  # in /usr/lib/alsa-lib, so point it at the PipeWire plugin built by Nix.
  # Animated covers fall back to ffmpeg, which Mochy otherwise finds only on PATH or in /usr/bin.
  mochyWithRuntimeDeps = pkgs.symlinkJoin {
    name = "mochy-runtime-deps";
    paths = [inputs.mochy.packages.${system}.default];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      wrapProgram $out/bin/mochy \
        --set ALSA_PLUGIN_DIR ${pkgs.pipewire}/lib/alsa-lib \
        --set MOCHY_FFMPEG ${pkgs.ffmpeg}/bin/ffmpeg
    '';
  };

  # ytm-rs links Nix's alsa-lib too: without the PipeWire ALSA plugin it only sees raw
  # ALSA cards and picks the HDMI output instead of the analog speakers.
  ytmRsWithRuntimeDeps = pkgs.symlinkJoin {
    name = "ytm-rs-runtime-deps";
    paths = [inputs.ytm-rs.packages.${system}.default];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      wrapProgram $out/bin/ytm-rs \
        --set ALSA_PLUGIN_DIR ${pkgs.pipewire}/lib/alsa-lib
    '';
  };
in {
  home.packages = [
    inputs.ytm-player.packages.${system}.default
    (config.dotfiles.graphical.nixgl.maybeWrap {
      package = mochyWithRuntimeDeps;
      bin = "mochy";
    })
    (config.dotfiles.graphical.nixgl.maybeWrap {
      package = ytmRsWithRuntimeDeps;
      bin = "ytm-rs";
    })
  ];

  xdg.dataFile = lib.listToAttrs (map (name: {
      name = "ytm-rs/themes/${name}";
      value.source = ytmRsThemeDir + "/${name}";
    })
    (builtins.attrNames (builtins.readDir ytmRsThemeDir)));
}
