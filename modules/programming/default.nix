{
  lib,
  pkgs,
  inputs,
  isAndroid,
  ...
}: let
  fmtLib = import ../../formatters/lib.nix {inherit lib pkgs;};
  treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs ../../treefmt.nix;
  smartTreefmt = fmtLib.mkSmartTreefmt treefmtEval.config.build.configFile;
  runicfmt = pkgs.writeShellScriptBin "runicfmt" ''
    exec ${pkgs.julia}/bin/julia --project="~/.julia/environments/apps/Runic" -e '
      using Runic
      exit(Runic.main(vcat(["--inplace"], ARGS)))
    ' "$@"
  '';
  jetls = pkgs.writeShellScriptBin "jetls" ''
    exec "$HOME/.julia/bin/jetls" "$@"
  '';
in {
  home.sessionVariables = {
    JETLS_JULIA_CMD = lib.getExe pkgs.julia;
    JUPYTER = lib.getExe pkgs.jupyter;
    TREEFMT_NO_CACHE = "true";
  };

  home.activation.updateJetls = lib.hm.dag.entryAfter ["writeBoundary"] ''
    if [[ ! -v DRY_RUN ]]; then
      jetls_project="$HOME/.julia/environments/apps/JETLS"

      if ! jetls_output=$(
        PATH="$HOME/.julia/bin:$PATH" \
        JULIA_LOAD_PATH="@:@stdlib" \
        ${lib.getExe pkgs.julia} \
          --startup-file=no \
          --project="$jetls_project" \
          -e '
            using LibGit2, Pkg

            # Pkg reuses the bare clone for JETLS and its vendored dependencies.
            # LibGit2 writes an index on each checkout, and an index left by
            # another tree makes the next checkout fail with a null-OID error.
            @eval Pkg.GitTools function checkout_tree_to_path(
              repo::LibGit2.GitRepo,
              tree::LibGit2.GitObject,
              path::String,
            )
              rm(joinpath(LibGit2.path(repo), "index"); force=true)
              return GC.@preserve path begin
                opts = LibGit2.CheckoutOptions(
                  checkout_strategy = LibGit2.Consts.CHECKOUT_FORCE,
                  target_directory = Base.unsafe_convert(Cstring, path),
                )
                LibGit2.checkout_tree(repo, tree, options=opts)
              end
            end

            url = "https://github.com/aviatesk/JETLS.jl"
            Pkg.Apps.with_apps_lock() do
              Pkg.Apps.add(; url, rev="release")
            end
          ' \
          2>&1
      ); then
        echo "warning: failed to update JETLS; keeping the existing installation" >&2
        printf '%s\n' "$jetls_output" >&2
      fi
    fi
  '';

  home.activation.installDebugAdapter = lib.hm.dag.entryAfter ["writeBoundary"] ''
    debug_adapter_project="$HOME/.julia/environments/apps/DebugAdapter"

    if test ! -f "$debug_adapter_project/Project.toml"; then
      mkdir -p "$debug_adapter_project"
      if ! JULIA_LOAD_PATH="@:@stdlib" ${lib.getExe pkgs.julia} \
        --startup-file=no \
        --project="$debug_adapter_project" \
        -e 'using Pkg; Pkg.add(PackageSpec(url="https://github.com/julia-vscode/DebugAdapter.jl"))'; then
        echo "warning: failed to install Julia DebugAdapter; keeping the existing environment"
      fi
    else
      if ! JULIA_LOAD_PATH="@:@stdlib" ${lib.getExe pkgs.julia} \
        --startup-file=no \
        --project="$debug_adapter_project" \
        -e 'using Pkg; Pkg.instantiate()'; then
        echo "warning: failed to instantiate Julia DebugAdapter; keeping the existing environment"
      fi
    fi
  '';

  imports = [
    # keep-sorted start
    ./claude-code.nix
    ./codex.nix
    ./copilot-cli.nix
    ./nvim
    ./opencode
    ./shared
    ./t3code.nix
    ./typesetting.nix
    ./zed.nix
    # keep-sorted end
  ];
  home.packages = with pkgs;
    [
      # keep-sorted start
      (lib.lowPrio jupyter)
      devenv
      elan
      jetls
      numbat
      runicfmt
      smartTreefmt
      # keep-sorted end
    ]
    ++ lib.optionals (!isAndroid) [
      fmtLib.leanFmtLsp
    ];
}
