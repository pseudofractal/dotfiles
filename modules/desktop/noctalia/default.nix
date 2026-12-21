{
  config,
  inputs,
  isNixOS,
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

  noctaliaSource = inputs.noctalia.outPath;

  # Noctalia's Nix-built noctalia-pam-helper links nixpkgs' libpam, which only
  # searches its own store path for PAM configs and rejects every password on
  # non-NixOS hosts. Build the helper from the same Noctalia source against
  # the host libpam at activation time. Fingerprint unlock talks to fprintd
  # directly, so use the host's system-auth service (no pam_fprintd) to keep
  # PAM from serialising password checks behind the fingerprint reader.
  pamHelperPath = "${config.home.homeDirectory}/.local/libexec/noctalia/noctalia-pam-helper";
  pamHelperServiceArg = lib.escapeShellArg ''-DNOCTALIA_PAM_SERVICE="system-auth"'';
  pamHelperWrapperArgs = lib.optionalString (!isNixOS) " --set NOCTALIA_PAM_HELPER_PATH ${lib.escapeShellArg pamHelperPath}";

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
      wrapProgram "$out/bin/noctalia" --prefix PATH : ${pickerPythonBin}/bin${pamHelperWrapperArgs}
    '';
  };
in {
  imports = [
    # keep-sorted start
    ./lrc_tty.nix
    inputs.noctalia.homeModules.default
    # keep-sorted end
  ];

  home.activation.installNoctaliaPamHelper = lib.mkIf (!isNixOS) (lib.hm.dag.entryAfter ["writeBoundary"] ''
    pam_helper_src="${noctaliaSource}/src/auth"
    pam_helper_dir="$HOME/.local/libexec/noctalia"
    pam_helper_state="$HOME/.local/state/noctalia-pam-helper"
    pam_helper_path="$pam_helper_dir/noctalia-pam-helper"
    pam_helper_current=""
    if [ -f "$pam_helper_state/source" ]; then
      pam_helper_current=$(cat "$pam_helper_state/source")
    fi

    if [[ -v DRY_RUN ]]; then
      :
    elif [ -x "$pam_helper_path" ] && [ "$pam_helper_current" = "$pam_helper_src" ]; then
      :
    elif [ ! -x /usr/bin/g++ ] || [ ! -f /usr/include/security/pam_appl.h ]; then
      echo "warning: cannot build the host Noctalia PAM helper; install gcc and PAM headers" >&2
    else
      $DRY_RUN_CMD mkdir -p "$pam_helper_dir" "$pam_helper_state"
      pam_helper_tmp="$pam_helper_path.tmp.$$"
      if env PATH="/usr/bin:/bin:$PATH" \
        /usr/bin/g++ -std=c++23 -O2 -Wall -Wextra \
        ${pamHelperServiceArg} \
        -I "${noctaliaSource}/src" \
        "$pam_helper_src/pam_helper_main.cpp" \
        -lpam -o "$pam_helper_tmp"; then
        chmod 0755 "$pam_helper_tmp"
        mv -f "$pam_helper_tmp" "$pam_helper_path"
        printf '%s\n' "$pam_helper_src" > "$pam_helper_state/source"
      else
        rm -f "$pam_helper_tmp"
        echo "warning: failed to build the host Noctalia PAM helper; keeping the existing helper" >&2
      fi
    fi
  '');

  programs.noctalia = {
    enable = true;
    systemd.enable = true;
    package = config.dotfiles.graphical.nixgl.maybeWrap {
      package = noctaliaWithPickerPython;
    };
    settings = allToml;
  };
}
