if not command -q direnv
    echo "Run with the Nix toolchain:"
    echo "  nix develop -c julia --project=. -e 'using Pkg; Pkg.instantiate()'"
    return 1
end

direnv allow; or return $status
direnv exec . julia --project=. -e 'using Pkg; Pkg.instantiate()'
set -l instantiate_status $status
if test $instantiate_status -ne 0
    echo "Run with the Nix toolchain:"
    echo "  nix develop -c julia --project=. -e 'using Pkg; Pkg.instantiate()'"
end
return $instantiate_status
