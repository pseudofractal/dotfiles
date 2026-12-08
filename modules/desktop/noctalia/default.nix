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

  # The NectarLink plugin's file picker runs `python3 -IB pick_files.py`,
  # which opens the FileChooser portal (yazi, via termfilechooser) through
  # libportal. The profile's python3 has no PyGObject, and -I ignores
  # PYTHONPATH, so put a python3 with both first on Noctalia's PATH. The
  # entry holds only python3, and launcher apps run as systemd services
  # (launch_apps_as_systemd_services), so they don't inherit it.
  pickerPython = pkgs.python3.withPackages (ps: [ps.pygobject3]);
  pickerPythonBin =
    pkgs.runCommand "noctalia-picker-python3" {
      nativeBuildInputs = [pkgs.makeWrapper];
    } ''
      makeWrapper ${pickerPython}/bin/python3 "$out/bin/python3" \
        --prefix GI_TYPELIB_PATH : ${lib.makeSearchPath "lib/girepository-1.0" [pkgs.glib.out pkgs.libportal]}
    '';

  noctalia = inputs.noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default;
  noctaliaWithPickerPython = pkgs.symlinkJoin {
    name = "noctalia-${noctalia.version}";
    inherit (noctalia) version meta;
    paths = [noctalia];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      wrapProgram "$out/bin/noctalia" --prefix PATH : ${pickerPythonBin}/bin
    '';
  };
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
      package = noctaliaWithPickerPython;
    };
    settings = allToml;
  };
}
