command -q direnv; and direnv allow

if command -q julia
    julia --project=. -e 'using Pkg; Pkg.instantiate()'
end
