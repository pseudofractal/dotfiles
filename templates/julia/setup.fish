command -q direnv; and direnv allow

if command -q direnv
    if direnv exec . julia --project=. -e 'using Pkg; Pkg.instantiate()'
        exit 0
    end
end

echo "Run with the Nix toolchain:"
echo "  nix develop -c julia --project=. -e 'using Pkg; Pkg.instantiate()'"
