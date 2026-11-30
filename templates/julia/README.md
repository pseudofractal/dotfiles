# {{title}}

Inside the Nix dev shell (`direnv allow`, or `nix develop`):

```fish
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. test/runtests.jl
```
