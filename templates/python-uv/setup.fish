command -q direnv; and direnv allow

if command -q uv
    uv sync
end
