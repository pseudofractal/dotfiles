{
  lib,
  pkgs,
}: let
  defaultsDir = ./defaults;

  leanFmt = pkgs.callPackage ./lean-fmt.nix {};

  mdformatPkg = pkgs.mdformat.withPlugins (ps: [ps.mdformat-myst]);

  # Shared shell helpers for discovering project roots and nearest ancestor configs
  # without ever escaping above the repository root or $HOME.
  discoveryHelpers = ''
    find_repo_root() {
      local dir="$1"
      while [ "$dir" != "/" ] && [ "$dir" != "''${HOME:-}" ]; do
        if [ -e "$dir/.git" ]; then
          printf '%s\n' "$dir"
          return 0
        fi
        local parent
        parent=$(dirname -- "$dir")
        [ "$parent" = "$dir" ] && break
        dir="$parent"
      done
      printf '%s\n' ""
    }

    find_up() {
      local dir="$1"
      local stop="$2"
      shift 2
      while :; do
        local name
        for name in "$@"; do
          if [ -f "$dir/$name" ]; then
            printf '%s\n' "$dir/$name"
            return 0
          fi
        done
        if [ -n "$stop" ] && [ "$dir" = "$stop" ]; then
          return 1
        fi
        if [ "$dir" = "/" ] || [ "$dir" = "''${HOME:-}" ]; then
          return 1
        fi
        local parent
        parent=$(dirname -- "$dir")
        [ "$parent" = "$dir" ] && return 1
        dir="$parent"
      done
    }
  '';

  # Generic wrapper: prefers a project config walking up to the repo root,
  # and falls back to `fallbackArgs` only for files without one.
  mkFallbackFormatter = {
    name,
    bin,
    baseArgs ? [],
    projectConfigs,
    fallbackArgs,
    extraProjectCheck ? "",
    perFile ? false,
  }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.coreutils pkgs.gnugrep];
      text = ''
        ${discoveryHelpers}

        has_project_config() {
          local dir="$1"
          local repo_root="$2"
          if find_up "$dir" "$repo_root" ${lib.escapeShellArgs projectConfigs} >/dev/null; then
            return 0
          fi
          ${extraProjectCheck}
          return 1
        }

        declare -A dir_has_config=()
        project_files=()
        default_files=()

        for file in "$@"; do
          abs_file=$(realpath -m -- "$file")
          file_dir=$(dirname -- "$abs_file")
          if [ -z "''${dir_has_config[$file_dir]+x}" ]; then
            repo_root=$(find_repo_root "$file_dir")
            if has_project_config "$file_dir" "$repo_root"; then
              dir_has_config[$file_dir]=1
            else
              dir_has_config[$file_dir]=0
            fi
          fi
          if [ "''${dir_has_config[$file_dir]}" = "1" ]; then
            project_files+=("$file")
          else
            default_files+=("$file")
          fi
        done

        ${
          if perFile
          then ''
            for file in "''${project_files[@]}"; do
              ${lib.escapeShellArg bin} ${lib.escapeShellArgs baseArgs} "$file"
            done
            for file in "''${default_files[@]}"; do
              ${lib.escapeShellArg bin} ${lib.escapeShellArgs (baseArgs ++ fallbackArgs)} "$file"
            done
          ''
          else ''
            if [ ''${#project_files[@]} -gt 0 ]; then
              ${lib.escapeShellArg bin} ${lib.escapeShellArgs baseArgs} "''${project_files[@]}"
            fi
            if [ ''${#default_files[@]} -gt 0 ]; then
              ${lib.escapeShellArg bin} ${lib.escapeShellArgs (baseArgs ++ fallbackArgs)} "''${default_files[@]}"
            fi
          ''
        }
      '';
    };

  # Web formatter:
  # 1. Project biome.json / biome.jsonc -> Biome with project config
  # 2. Project Prettier config (.prettierrc*, prettier.config.*, or package.json "prettier")
  #    -> project node_modules/.bin/prettier if present, else pkgs.prettier
  # 3. Otherwise -> Biome with formatters/defaults/biome.json
  biomeOrPrettier = pkgs.writeShellApplication {
    name = "fmt-biome-or-prettier";
    runtimeInputs = [pkgs.coreutils pkgs.gnugrep];
    text = ''
      ${discoveryHelpers}

      prettier_configs=(
        .prettierrc
        .prettierrc.json
        .prettierrc.yml
        .prettierrc.yaml
        .prettierrc.json5
        .prettierrc.js
        .prettierrc.cjs
        .prettierrc.mjs
        .prettierrc.toml
        prettier.config.js
        prettier.config.cjs
        prettier.config.mjs
      )

      detect_web_mode() {
        local dir="$1"
        local repo_root="$2"
        if find_up "$dir" "$repo_root" biome.json biome.jsonc >/dev/null; then
          printf 'biome-project\n'
          return 0
        fi
        local prettier_cfg
        if prettier_cfg=$(find_up "$dir" "$repo_root" "''${prettier_configs[@]}"); then
          printf 'prettier:%s\n' "$(dirname -- "$prettier_cfg")"
          return 0
        fi
        local pkg_json
        if pkg_json=$(find_up "$dir" "$repo_root" package.json); then
          if grep -qE '"prettier"[[:space:]]*:' "$pkg_json"; then
            printf 'prettier:%s\n' "$(dirname -- "$pkg_json")"
            return 0
          fi
        fi
        printf 'biome-default\n'
      }

      resolve_prettier() {
        local search_dir="$1"
        local repo_root="$2"
        local dir="$search_dir"
        while :; do
          if [ -x "$dir/node_modules/.bin/prettier" ]; then
            printf '%s\n' "$dir/node_modules/.bin/prettier"
            return 0
          fi
          if [ -n "$repo_root" ] && [ "$dir" = "$repo_root" ]; then
            break
          fi
          if [ "$dir" = "/" ] || [ "$dir" = "''${HOME:-}" ]; then
            break
          fi
          local parent
          parent=$(dirname -- "$dir")
          [ "$parent" = "$dir" ] && break
          dir="$parent"
        done
        printf '%s\n' ${lib.escapeShellArg (lib.getExe pkgs.prettier)}
      }

      declare -A dir_mode=()
      biome_project_files=()
      biome_default_files=()
      declare -A prettier_groups=()

      for file in "$@"; do
        abs_file=$(realpath -m -- "$file")
        file_dir=$(dirname -- "$abs_file")
        if [ -z "''${dir_mode[$file_dir]+x}" ]; then
          repo_root=$(find_repo_root "$file_dir")
          dir_mode[$file_dir]=$(detect_web_mode "$file_dir" "$repo_root")
        fi
        mode="''${dir_mode[$file_dir]}"
        case "$mode" in
          biome-project)
            biome_project_files+=("$file")
            ;;
          prettier:*)
            prettier_root="''${mode#prettier:}"
            prettier_groups["$prettier_root"]+="$file"$'\n'
            ;;
          *)
            biome_default_files+=("$file")
            ;;
        esac
      done

      if [ ''${#biome_project_files[@]} -gt 0 ]; then
        ${lib.escapeShellArg (lib.getExe pkgs.biome)} format --write --no-errors-on-unmatched "''${biome_project_files[@]}"
      fi

      for prettier_root in "''${!prettier_groups[@]}"; do
        repo_root=$(find_repo_root "$prettier_root")
        prettier_bin=$(resolve_prettier "$prettier_root" "$repo_root")
        mapfile -t group_files < <(printf '%s' "''${prettier_groups[$prettier_root]}")
        if [ ''${#group_files[@]} -gt 0 ]; then
          "$prettier_bin" --write --ignore-unknown "''${group_files[@]}"
        fi
      done

      if [ ''${#biome_default_files[@]} -gt 0 ]; then
        ${lib.escapeShellArg (lib.getExe pkgs.biome)} format --write --no-errors-on-unmatched --config-path ${lib.escapeShellArg "${defaultsDir}/biome.default.json"} "''${biome_default_files[@]}"
      fi
    '';
  };

  # Rust formatter: respects project rustfmt.toml/.rustfmt.toml and Cargo.toml edition,
  # falling back to formatters/defaults/rustfmt.toml when no project rustfmt config exists.
  rustfmtFallback = pkgs.writeShellApplication {
    name = "fmt-rustfmt";
    runtimeInputs = [pkgs.coreutils pkgs.gnugrep pkgs.gnused];
    text = ''
      ${discoveryHelpers}

      detect_cargo_edition() {
        local dir="$1"
        local repo_root="$2"
        local cargo_toml
        if cargo_toml=$(find_up "$dir" "$repo_root" Cargo.toml); then
          sed -nE 's/^[[:space:]]*edition[[:space:]]*=[[:space:]]*"([0-9]{4})".*/\1/p' "$cargo_toml" | head -n1
        fi
      }

      for file in "$@"; do
        abs_file=$(realpath -m -- "$file")
        file_dir=$(dirname -- "$abs_file")
        repo_root=$(find_repo_root "$file_dir")
        cargo_edition=$(detect_cargo_edition "$file_dir" "$repo_root" || true)

        if project_cfg=$(find_up "$file_dir" "$repo_root" rustfmt.toml .rustfmt.toml); then
          args=()
          if ! grep -qE '^[[:space:]]*edition[[:space:]]*=' "$project_cfg"; then
            args+=(--edition "''${cargo_edition:-2024}")
          fi
          ${lib.escapeShellArg (lib.getExe pkgs.rustfmt)} "''${args[@]}" "$file"
        else
          args=(--config-path ${lib.escapeShellArg "${defaultsDir}/rustfmt.default.toml"})
          if [ -n "$cargo_edition" ]; then
            args+=(--edition "$cargo_edition")
          fi
          ${lib.escapeShellArg (lib.getExe pkgs.rustfmt)} "''${args[@]}" "$file"
        fi
      done
    '';
  };

  # mdformat does not have a --config flag; parse formatters/defaults/mdformat.default.toml at eval time
  # so the file stays the single source of truth for default flags when no .mdformat.toml exists.
  mdformatDefaults = builtins.fromTOML (builtins.readFile "${defaultsDir}/mdformat.default.toml");
  mdformatDefaultArgs =
    lib.optionals (mdformatDefaults ? wrap) ["--wrap" (toString mdformatDefaults.wrap)]
    ++ lib.optionals (mdformatDefaults.number or false) ["--number"]
    ++ lib.optionals (mdformatDefaults ? end_of_line) ["--end-of-line" mdformatDefaults.end_of_line]
    ++ lib.optionals (mdformatDefaults.plugin.tables.compact_tables or false) ["--compact-tables"]
    ++ lib.optionals (mdformatDefaults.plugin.footnote.keep_footnote_orphans or false) ["--keep-footnote-orphans"];

  # Lean 4 formatter (treefmt / CLI): prefers project-local .lake/packages/lean-fmt,
  # falls back to Nix-built lean-fmt + formatters/defaults/lean-fmt.toml.
  leanfmtFallback = pkgs.writeShellApplication {
    name = "fmt-lean-fmt";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      ${discoveryHelpers}

      find_lean_root() {
        local dir="$1"
        local repo_root="$2"
        local marker
        if marker=$(find_up "$dir" "$repo_root" lean-toolchain lakefile.toml lakefile.lean); then
          dirname -- "$marker"
          return 0
        fi
        return 1
      }

      for file in "$@"; do
        abs_file=$(realpath -m -- "$file")
        file_dir=$(dirname -- "$abs_file")
        repo_root=$(find_repo_root "$file_dir")

        if ! lean_root=$(find_lean_root "$file_dir" "$repo_root"); then
          # Standalone .lean file outside a Lean project; lean-fmt requires lean-toolchain.
          continue
        fi
        if [ ! -f "$lean_root/lean-toolchain" ]; then
          continue
        fi

        local_bin="$lean_root/.lake/packages/lean-fmt/.lake/build/bin/lean-fmt"
        config_args=()
        if ! find_up "$file_dir" "$lean_root" .lean-fmt.toml lean-fmt.toml >/dev/null; then
          config_args=(--config ${lib.escapeShellArg "${defaultsDir}/lean-fmt.default.toml"})
        fi

        if [ -x "$local_bin" ]; then
          "$local_bin" format --no-cache --root "$lean_root" "''${config_args[@]}" "$abs_file"
        else
          PATH="${lib.makeBinPath [pkgs.lean4]}:$PATH" \
            ${lib.escapeShellArg (lib.getExe leanFmt)} format --no-cache --root "$lean_root" "''${config_args[@]}" "$abs_file"
        fi
      done
    '';
  };

  # Lean 4 LSP wrapper for Neovim: prefers project-local lean-fmt binary & config,
  # falling back to the global Nix-built lean-fmt + formatters/defaults/lean-fmt.toml.
  leanFmtLsp = pkgs.writeShellApplication {
    name = "lean-fmt-lsp";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      root=""
      args=("$@")
      i=0
      while [ $i -lt ''${#args[@]} ]; do
        case "''${args[$i]}" in
          --root)
            if [ $((i + 1)) -lt ''${#args[@]} ]; then
              root="''${args[$((i + 1))]}"
            fi
            i=$((i + 2))
            ;;
          --root=*)
            root="''${args[$i]#--root=}"
            i=$((i + 1))
            ;;
          *)
            i=$((i + 1))
            ;;
        esac
      done

      if [ -z "$root" ]; then
        root="$PWD"
      fi

      has_config_flag=0
      for arg in "$@"; do
        case "$arg" in
          --config|--config=*) has_config_flag=1 ;;
        esac
      done

      config_args=()
      if [ "$has_config_flag" -eq 0 ] && [ ! -f "$root/.lean-fmt.toml" ] && [ ! -f "$root/lean-fmt.toml" ]; then
        config_args=(--config ${lib.escapeShellArg "${defaultsDir}/lean-fmt.default.toml"})
      fi

      local_bin="$root/.lake/packages/lean-fmt/.lake/build/bin/lean-fmt"
      if [ -x "$local_bin" ]; then
        exec "$local_bin" lsp "''${config_args[@]}" "$@"
      fi

      export PATH="${lib.makeBinPath [pkgs.lean4]}:$PATH"
      exec ${lib.escapeShellArg (lib.getExe leanFmt)} lsp "''${config_args[@]}" "$@"
    '';
  };

  # Smart treefmt wrapper for global PATH / editors:
  # - If the project has its own treefmt.toml / .treefmt.toml, use it.
  # - Otherwise use our global default treefmt.toml.
  # - Works on standalone files outside git repos by setting --tree-root.
  mkSmartTreefmt = defaultConfigFile:
    pkgs.writeShellApplication {
      name = "treefmt";
      runtimeInputs = [pkgs.coreutils];
      text = ''
        ${discoveryHelpers}

        has_config_file=0
        has_tree_root=0
        target_path=""
        skip_next=0

        for arg in "$@"; do
          if [ "$skip_next" -eq 1 ]; then
            skip_next=0
            continue
          fi
          case "$arg" in
            -h|--help|-V|--version|--init)
              exec ${lib.escapeShellArg (lib.getExe pkgs.treefmt)} "$@"
              ;;
            --config-file)
              has_config_file=1
              skip_next=1
              ;;
            --config-file=*)
              has_config_file=1
              ;;
            -C|--tree-root|--tree-root-file|--working-dir)
              has_tree_root=1
              skip_next=1
              ;;
            -C=*|--tree-root=*|--tree-root-file=*|--working-dir=*)
              has_tree_root=1
              ;;
            --formatters|--on-unmatched|--walk|--cpu-profile|--excludes|--stdin)
              skip_next=1
              ;;
            -*)
              ;;
            *)
              if [ -z "$target_path" ]; then
                target_path="$arg"
              fi
              ;;
          esac
        done

        if [ "$has_config_file" -eq 1 ]; then
          exec ${lib.escapeShellArg (lib.getExe pkgs.treefmt)} "$@"
        fi

        start_dir="$PWD"
        if [ -n "$target_path" ]; then
          abs_target=$(realpath -m -- "$target_path")
          if [ -d "$abs_target" ]; then
            start_dir="$abs_target"
          else
            start_dir=$(dirname -- "$abs_target")
          fi
        fi

        repo_root=$(find_repo_root "$start_dir")
        if find_up "$start_dir" "$repo_root" treefmt.toml .treefmt.toml >/dev/null; then
          exec ${lib.escapeShellArg (lib.getExe pkgs.treefmt)} "$@"
        fi

        extra_args=(--config-file=${lib.escapeShellArg defaultConfigFile})
        if [ "$has_tree_root" -eq 0 ] && [ -z "$repo_root" ]; then
          extra_args+=(--tree-root="$start_dir")
        fi

        exec ${lib.escapeShellArg (lib.getExe pkgs.treefmt)} "''${extra_args[@]}" "$@"
      '';
    };
in {
  inherit
    biomeOrPrettier
    defaultsDir
    leanFmt
    leanFmtLsp
    leanfmtFallback
    mdformatDefaultArgs
    mdformatPkg
    mkFallbackFormatter
    mkSmartTreefmt
    rustfmtFallback
    ;
}
