{
  config,
  pkgs,
  inputs,
  lib,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;
  rawPackage = inputs.vicinae.packages.${system}.with-soulver or inputs.vicinae.packages.${system}.default;
  extSrc = name: inputs.vicinae-extensions + "/extensions/${name}";
  mkExtFrom = src: name: let
    pkg = builtins.fromJSON (builtins.readFile (src + "/package.json"));
  in
    inputs.vicinae.lib.${system}.mkVicinaeExtension {
      inherit src;
      pname = name;
      version = pkg.version or "0";
    };
  mkExt = name: mkExtFrom (extSrc name) name;
  extensionShellPath = "${lib.makeBinPath [pkgs.wl-mirror pkgs.wlr-randr pkgs.grim pkgs.slurp pkgs.imagemagick]}:${config.home.profileDirectory}/bin:/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin";
  raycastExt = {
    name,
    rev,
    hash,
  }:
    inputs.vicinae.lib.${system}.mkRayCastExtension {
      inherit name rev hash;
    };
  keybinds = pkgs.writeShellApplication {
    name = "keybinds";
    runtimeInputs = [pkgs.python3 pkgs.wl-clipboard];
    text = ''
      exec python3 ${./keybinds.py} --docs ${../../docs/keybinds} "$@"
    '';
  };
  ocrRegion = pkgs.writeShellApplication {
    name = "ocr-region";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.grim
      pkgs.libnotify
      pkgs.slurp
      pkgs.tesseract
      pkgs.wl-clipboard
    ];
    text = ''
      # Optional delay (e.g. when launched from Vicinae) so the launcher closes
      # before slurp grabs the screen.
      if [ -n "''${1:-}" ]; then
        sleep "$1"
      fi

      geom="$(slurp)" || exit 0
      img="$(mktemp "''${XDG_RUNTIME_DIR:-/tmp}/ocr-region-XXXXXX.png")"
      trap 'rm -f "$img"' EXIT

      if ! grim -g "$geom" "$img"; then
        notify-send -u critical "OCR" "Screenshot capture failed"
        exit 1
      fi

      if ! raw="$(tesseract "$img" stdout -l eng --psm 6 2>/dev/null)"; then
        notify-send -u critical "OCR" "Text recognition failed"
        exit 1
      fi

      text="$(printf '%s' "$raw" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
      if [ -z "$(printf '%s' "$text" | tr -d '[:space:]')" ]; then
        notify-send "OCR" "No text detected"
        exit 0
      fi

      printf '%s' "$text" | wl-copy
      preview="$(printf '%s' "$text" | tr '\n' ' ' | cut -c1-120)"
      notify-send "OCR Copied" "$preview"
    '';
  };
  # Version 0 keeps the install directory (and deeplink) stable.
  presentationsExtension = inputs.vicinae.lib.${system}.mkVicinaeExtension {
    src = lib.cleanSourceWith {
      src = ./vicinae-presentations;
      filter = path: _: let
        name = builtins.baseNameOf path;
      in
        name != "node_modules" && name != "dist" && name != "vicinae-env.d.ts";
    };
    pname = "presentations";
    version = "0";
  };
  keybindsExtension = inputs.vicinae.lib.${system}.mkVicinaeExtension {
    src = lib.cleanSourceWith {
      src = ./vicinae-keybinds;
      filter = path: _: let
        name = builtins.baseNameOf path;
      in
        name != "node_modules" && name != "dist";
    };
    pname = "keybindings";
    version = "0";
  };
  fontsExtension = inputs.vicinae.lib.${system}.mkVicinaeExtension {
    src = lib.cleanSourceWith {
      src = ./vicinae-fonts;
      filter = path: _: let
        name = builtins.baseNameOf path;
      in
        name != "node_modules" && name != "dist" && name != "vicinae-env.d.ts";
    };
    pname = "fonts";
    version = "0";
  };
in {
  home.packages = [keybinds ocrRegion pkgs.wtype];

  home.file.".local/share/vicinae/scripts/ocr-region.sh" = {
    executable = true;
    text = ''
      #!/usr/bin/env bash
      # @vicinae.schemaVersion 1
      # @vicinae.title OCR Region
      # @vicinae.description Select a screen region and copy recognized text to clipboard
      # @vicinae.mode silent
      # @vicinae.packageName OCR
      # @vicinae.keywords ["ocr", "tesseract", "screenshot", "text", "grab", "copy"]

      exec ${lib.getExe ocrRegion} 0.2
    '';
  };

  programs.vicinae = {
    enable = true;
    package = config.dotfiles.graphical.nixgl.maybeWrap {
      package = rawPackage;
      bin = "vicinae";
    };
    systemd = {
      enable = true;
      autoStart = true;
      environment = {
        PATH = extensionShellPath;
      };
    };
    extensions =
      map mkExt [
        "process-manager"
        "niri"
        "nix"
        "github"
        "wiktionary"
        "kaomojis"
        "bitwarden"
        "screen-mirror"
        "color-picker"
      ]
      ++ [
        (raycastExt {
          name = "google-translate";
          rev = "d2edae5a5babf0f8f714071f9cab9cc8e5e590bb";
          hash = "sha256-CskrY0L1kQBEFcFjkTsncr1RxTVqWou7kfSk+GU66cg=";
        })
        keybindsExtension
        presentationsExtension
        fontsExtension
      ];

    settings = {
      close_on_focus_loss = true;
      providers."@bl4zee1g/bitwarden".preferences.rbwPath = lib.getExe pkgs.rbw;
      # File search is disabled: the indexer scans the whole home directory
      # and repeatedly pins a full CPU core for minutes at a time.
      providers."files" = {
        enabled = false;
        preferences.autoIndexing = false;
      };
      launcher_window = {
        opacity = 0.95;
        material = "auto";
        size = {
          width = 900;
          height = 600;
        };
      };
      font = {
        normal = {
          family = "Maple Mono NF CN";
          size = 12;
        };
      };
    };
  };
}
