{
  config,
  inputs,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;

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
in {
  home.packages = [
    inputs.ytm-player.packages.${system}.default
    (config.dotfiles.graphical.nixgl.maybeWrap {
      package = mochyWithRuntimeDeps;
      bin = "mochy";
    })
  ];
}
