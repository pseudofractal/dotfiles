{
  description = "My Dotfiles";

  # Binary caches are provided natively via modules/core/maintenance.nix
  # (nix.settings -> ~/.config/nix/nix.conf), so no flake nixConfig is needed.
  # Keeping nixConfig here triggers the flake trust flow and prints
  # "Using saved setting for ..." on every nix invocation.

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    nixpkgs-llama.url = "github:NixOS/nixpkgs/619c39f6eac5d1ed6b8f073a9414baf7034b2356";

    # Prebuilt upstream release tarballs; the flake's update bot follows the
    # latest tag for every Craft app once a day.
    artcraft = {
      url = "github:Hy4ri/artcraft-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-on-droid = {
      url = "github:nix-community/nix-on-droid";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    catppuccin = {
      url = "github:catppuccin/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixgl = {
      url = "github:nix-community/nixGL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-nix = {
      url = "git+https://codeberg.org/BANanaD3V/niri-nix";
    };
    nix-system-graphics = {
      url = "github:soupglasses/nix-system-graphics";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Pinned to the release that matches the Android APK. Uses its own nixpkgs
    # (no follows) so the package matches the build CI pushes to nectarlink.cachix.org.
    nectarlink = {
      url = "github:thtbee/nectarlink/v0.1.7-nightly.11";
    };
    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    vpkgs.url = "github:Vortriz/vpkgs";
    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Keep agent releases independent of the desktop's nixpkgs revision.
    llm-agents.url = "github:numtide/llm-agents.nix";
    t3code = {
      url = "github:ominit/t3code-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.treefmt-nix.follows = "treefmt-nix";
    };
    # viu's upstream flake passes combined makeWrapperArgs strings that newer nixpkgs rejects.
    viu.url = "git+https://github.com/Benexl/fastanime";
    noctalia = {
      url = "github:noctalia-dev/noctalia/cachix";
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    system-manager = {
      url = "github:numtide/system-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    kensaku = {
      url = "github:pseudofractal/kensaku";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # rmcl's flake omits pkg-config required by zstd-sys on newer nixpkgs.
    rmcl.url = "github:pseudofractal/rmcl";
    mnemosyne = {
      url = "github:pseudofractal/mnemosyne";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    papyri = {
      url = "git+ssh://git@github.com/pseudofractal/papyri";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    shiryoku = {
      url = "github:pseudofractal/shiryoku";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The local checkout until feat/live-sync is pushed; then github:pseudofractal/sn-studio.
    sn-studio = {
      url = "git+file:///home/pseudofractal/GitHub/sn-studio?ref=feat/live-sync";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vicinae = {
      url = "github:vicinaehq/vicinae";
    };
    vicinae-extensions = {
      url = "github:vicinaehq/extensions";
      flake = false;
    };
    ytm-player = {
      url = "github:peternaame-boop/ytm-player";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ytm-rs = {
      url = "github:grapedjuice/ytm-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Alpha native desktop build of Mochy; the Android app is a different project.
    mochy = {
      url = "github:ryukeicii/Mochy-Desktop";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Fork with Typst symbol table until fcitx/fcitx5-table-other#7 is merged.
    fcitx5-table-other = {
      url = "github:pseudofractal/fcitx5-table-other/add-typst-table";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    home-manager,
    nix-on-droid,
    treefmt-nix,
    ...
  } @ inputs: let
    system = "x86_64-linux";
    pkgs = import nixpkgs {inherit system;};
    treefmtEval = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
    mkHome = {
      hostname,
      pkgsInput ? nixpkgs,
    }:
      home-manager.lib.homeManagerConfiguration {
        pkgs = import pkgsInput {
          inherit system;
          config.allowUnfree = true;
          overlays = [inputs.niri-nix.overlays.niri-nix];
        };
        extraSpecialArgs = {
          inherit inputs hostname;
          isAndroid = false;
          isNixOS = false;
        };
        modules = [
          ./hosts/${hostname}/default.nix
        ];
      };

    mkDroid = {
      hostname,
      pkgsInput ? nixpkgs,
    }: let
      system = "aarch64-linux";
    in
      nix-on-droid.lib.nixOnDroidConfiguration {
        pkgs = import pkgsInput {
          inherit system;
          config.allowUnfree = true;
        };
        extraSpecialArgs = {inherit inputs hostname;};
        modules = [
          ./hosts/android/system.nix
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-bak";
            home-manager.extraSpecialArgs = {
              inherit inputs hostname system;
              isAndroid = true;
              isNixOS = false;
            };
            home-manager.config = ./hosts/android/home.nix;
          }
        ];
      };
  in {
    homeConfigurations."pseudofractal" = mkHome {
      hostname = "arch";
    };

    systemConfigs.arch = inputs.system-manager.lib.makeSystemConfig {
      modules = [./hosts/arch/system.nix];
      overlays = [inputs.niri-nix.overlays.niri-nix];
      specialArgs = {inherit inputs;};
      # Allow nixpkgs 27.05 until upstream system-manager adds it to supportedReleases.
      allowUnsupportedNixpkgs = true;
    };

    nixOnDroidConfigurations."koch" = mkDroid {
      hostname = "android";
    };

    formatter.${system} = treefmtEval.config.build.wrapper;

    packages.${system} = {
      locked-fonts-v3 = pkgs.callPackage ./tools/locked-fonts {};
      nectarlink-nightly = pkgs.callPackage ./tools/nectarlink-nightly.nix {};
      system-manager = inputs.system-manager.packages.${system}.default;
    };

    apps.${system}.nectarlink-nightly = {
      type = "app";
      program = "${self.packages.${system}.nectarlink-nightly}/bin/nectarlink-nightly";
      meta.description = "Update NectarLink to the latest nightly and queue its Android APK";
    };

    checks.${system}.formatting = treefmtEval.config.build.check self;
  };
}
