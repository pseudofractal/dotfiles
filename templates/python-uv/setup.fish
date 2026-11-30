command -q direnv; and direnv allow

if command -q direnv
    if direnv exec . uv sync
        exit 0
    end
end

echo "Run with the Nix toolchain:"
echo "  nix develop -c uv sync"
