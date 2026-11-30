# Templates

Templates live in `templates/` and are installed at `~/.local/share/templates`.
The `template` command lists them, copies the selected one into the current
directory, and prompts for a target name.

## Usage

```fish
template                          # pick a template with fzf
template flake my-project         # create a project directory
template rust my-crate            # Rust project + Nix dev shell
template python-uv my-app         # Python project managed by uv
template julia MyPackage          # Julia package + Nix dev shell
template typst notes.typ          # create a single file
template --no-setup rust my-crate # copy without running setup.fish
template help                     # usage and template list
template help rust                # details for one template
template --list
```

Project templates run their `setup.fish` after copying unless `--no-setup` is
given. The current setups run `direnv allow`, then run `uv sync` or
`Pkg.instantiate()` through `direnv exec` so the tools come from the Nix dev
shell. If `direnv` is unavailable, setup prints the commands to run instead of
falling back to system tools.

## Placeholders

`{{name}}`, `{{slug}}`, `{{module}}`, `{{camel}}`, `{{title}}`, `{{author}}`,
`{{email}}`, `{{year}}`, `{{date}}`, and `{{uuid}}` are replaced in file
contents and file names.

For a project named `my-app`:

| Placeholder  | Value    |
| ------------ | -------- |
| `{{name}}`   | `my-app` |
| `{{slug}}`   | `my-app` |
| `{{module}}` | `my_app` |
| `{{camel}}`  | `MyApp`  |
| `{{title}}`  | `My app` |

## Adding a template

Add the files under `templates/<id>/` and one line to
`templates/manifest.tsv`:

```text
id|kind|source|description
```

`kind` is `project` (copy a directory) or `file` (copy one file). `source` is
relative to `templates/`.

For project templates, `setup.fish` is reserved: it is not copied, and it is
run in the new project directory after placeholders are replaced. Use
`--no-setup` to skip it.

```text
flake|project|flake|Nix flake with devShell, formatter, and direnv
typst|file|typst/main.typ|Typst document
```
