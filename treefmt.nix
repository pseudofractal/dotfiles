{
  lib,
  pkgs,
  ...
}: let
  fmtLib = import ./formatters/lib.nix {inherit lib pkgs;};
  inherit (fmtLib) defaultsDir mkFallbackFormatter;

  runicfmt = pkgs.writeShellScriptBin "runicfmt" ''
    exec ${pkgs.julia}/bin/julia --project="~/.julia/environments/apps/Runic" -e '
      using Runic
      exit(Runic.main(vcat(["--inplace"], ARGS)))
    ' "$@"
  '';

  alejandraFallback = mkFallbackFormatter {
    name = "fmt-alejandra";
    bin = lib.getExe pkgs.alejandra;
    projectConfigs = ["alejandra.toml"];
    fallbackArgs = ["--experimental-config" "${defaultsDir}/alejandra.default.toml"];
  };

  clangFormatFallback = mkFallbackFormatter {
    name = "fmt-clang-format";
    bin = "${pkgs.clang-tools}/bin/clang-format";
    baseArgs = ["-i"];
    projectConfigs = [".clang-format" "_clang-format"];
    fallbackArgs = ["--style=file:${defaultsDir}/clang-format.default.yaml"];
  };

  mdformatFallback = mkFallbackFormatter {
    name = "fmt-mdformat";
    bin = lib.getExe fmtLib.mdformatPkg;
    projectConfigs = [".mdformat.toml"];
    fallbackArgs = fmtLib.mdformatDefaultArgs;
  };

  qmlformatFallback = mkFallbackFormatter {
    name = "fmt-qmlformat";
    bin = "${pkgs.kdePackages.qtdeclarative}/bin/qmlformat";
    baseArgs = ["-i"];
    projectConfigs = [".qmlformat.ini"];
    fallbackArgs = ["--settings" "${defaultsDir}/qmlformat.default.ini"];
  };

  ruffFormatFallback = mkFallbackFormatter {
    name = "fmt-ruff-format";
    bin = lib.getExe pkgs.ruff;
    baseArgs = ["format"];
    projectConfigs = ["ruff.toml" ".ruff.toml"];
    extraProjectCheck = ''
      local pyproject
      if pyproject=$(find_up "$dir" "$repo_root" pyproject.toml); then
        if grep -qE '^\[tool\.ruff(\.|\])' "$pyproject"; then
          return 0
        fi
      fi
    '';
    fallbackArgs = ["--config" "${defaultsDir}/ruff.default.toml"];
  };

  shfmtFallback = mkFallbackFormatter {
    name = "fmt-shfmt";
    bin = lib.getExe pkgs.shfmt;
    baseArgs = ["-w"];
    projectConfigs = [".editorconfig"];
    fallbackArgs = ["-i" "2"];
  };

  sqlFormatterFallback = mkFallbackFormatter {
    name = "fmt-sql-formatter";
    bin = lib.getExe pkgs.sql-formatter;
    baseArgs = ["--fix"];
    projectConfigs = [".sql-formatter.json"];
    fallbackArgs = ["--config" "${defaultsDir}/sql-formatter.default.json"];
    perFile = true;
  };

  styluaFallback = mkFallbackFormatter {
    name = "fmt-stylua";
    bin = lib.getExe pkgs.stylua;
    projectConfigs = ["stylua.toml" ".stylua.toml" ".editorconfig"];
    fallbackArgs = ["--config-path" "${defaultsDir}/stylua.default.toml"];
  };

  taploFallback = mkFallbackFormatter {
    name = "fmt-taplo";
    bin = lib.getExe pkgs.taplo;
    baseArgs = ["format"];
    projectConfigs = ["taplo.toml" ".taplo.toml"];
    fallbackArgs = ["--config" "${defaultsDir}/taplo.default.toml"];
  };

  texfmtFallback = mkFallbackFormatter {
    name = "fmt-tex-fmt";
    bin = lib.getExe pkgs.tex-fmt;
    projectConfigs = ["tex-fmt.toml"];
    fallbackArgs = ["--config" "${defaultsDir}/tex-fmt.default.toml"];
  };

  yamlfmtFallback = mkFallbackFormatter {
    name = "fmt-yamlfmt";
    bin = lib.getExe pkgs.yamlfmt;
    projectConfigs = [".yamlfmt" ".yamlfmt.yml" ".yamlfmt.yaml" "yamlfmt.yml" "yamlfmt.yaml"];
    fallbackArgs = ["-conf" "${defaultsDir}/yamlfmt.default.yaml"];
  };
in {
  # Let treefmt find the Git worktree root.
  projectRootFile = null;
  settings.excludes = [
    "secrets.yaml"
    "templates/**"
  ];

  # Zero-config / opinionated formatters.
  programs = {
    fish_indent.enable = true;
    gofmt.enable = true;
    google-java-format.enable = true;
    keep-sorted.enable = true;
    ktfmt.enable = true;
    typstyle.enable = true;
  };

  settings.formatter =
    {
      alejandra = {
        command = lib.getExe alejandraFallback;
        includes = ["*.nix"];
      };

      biome = {
        command = lib.getExe fmtLib.biomeOrPrettier;
        includes = [
          # keep-sorted start
          "*.astro"
          "*.cjs"
          "*.css"
          "*.cts"
          "*.d.cts"
          "*.d.mts"
          "*.d.ts"
          "*.html"
          "*.js"
          "*.json"
          "*.jsonc"
          "*.jsx"
          "*.mjs"
          "*.mts"
          "*.svelte"
          "*.ts"
          "*.tsx"
          "*.vue"
          # keep-sorted end
        ];
      };

      clang-format = {
        command = lib.getExe clangFormatFallback;
        includes = [
          "*.c"
          "*.cc"
          "*.cpp"
          "*.h"
          "*.hh"
          "*.hpp"
          "*.glsl"
          "*.vert"
          "*.tesc"
          "*.tese"
          "*.geom"
          "*.frag"
          "*.comp"
        ];
      };

      julia = {
        command = lib.getExe runicfmt;
        includes = ["*.jl"];
      };

      keep-sorted.excludes = ["*.jl"];

      mdformat = {
        command = lib.getExe mdformatFallback;
        includes = ["*.md"];
      };

      qmlformat = {
        command = lib.getExe qmlformatFallback;
        includes = ["*.qml"];
      };

      ruff-format = {
        command = lib.getExe ruffFormatFallback;
        includes = ["*.py" "*.pyi"];
      };

      rustfmt = {
        command = lib.getExe fmtLib.rustfmtFallback;
        includes = ["*.rs"];
      };

      shfmt = {
        command = lib.getExe shfmtFallback;
        includes = ["*.sh" "*.bash" "*.envrc" "*.envrc.*"];
      };

      sql-formatter = {
        command = lib.getExe sqlFormatterFallback;
        includes = ["*.sql"];
      };

      stylua = {
        command = lib.getExe styluaFallback;
        includes = ["*.lua"];
      };

      taplo = {
        command = lib.getExe taploFallback;
        includes = ["*.toml"];
      };

      texfmt = {
        command = lib.getExe texfmtFallback;
        includes = ["*.tex" "*.sty" "*.cls" "*.bib" "*.cmh"];
      };

      yamlfmt = {
        command = lib.getExe yamlfmtFallback;
        includes = ["*.yaml" "*.yml"];
      };
    }
    // lib.optionalAttrs (!pkgs.stdenv.hostPlatform.isAarch64) {
      lean-fmt = {
        command = lib.getExe fmtLib.leanfmtFallback;
        includes = ["*.lean"];
        excludes = [".lake/**"];
      };
    };
}
