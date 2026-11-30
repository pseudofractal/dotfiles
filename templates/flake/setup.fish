if command -q direnv
    direnv allow
else
    echo "Enter the Nix dev shell with:"
    echo "  nix develop"
end
