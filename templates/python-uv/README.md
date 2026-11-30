# {{title}}

Inside the Nix dev shell (`direnv allow`, or `nix develop`):

```fish
uv sync
uv run python -m {{module}}
uv run pytest
```
