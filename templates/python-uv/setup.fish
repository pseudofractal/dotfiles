if not command -q direnv
    echo "Run with the Nix toolchain:"
    echo "  nix develop -c uv sync"
    return 1
end

direnv allow; or return $status
direnv exec . uv sync
set -l sync_status $status
if test $sync_status -ne 0
    echo "Run with the Nix toolchain:"
    echo "  nix develop -c uv sync"
end
return $sync_status
