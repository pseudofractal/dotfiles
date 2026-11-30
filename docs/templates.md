# Templates

Templates live in `templates/` and are installed at `~/.local/share/templates`
(run `rebuild` after editing them). The `template` command copies one into the
current directory, filling in placeholders. `template help` has the full usage.

## Usage

```fish
template                          # pick a template with fzf (with preview)
template rust my-crate            # Rust project + Nix dev shell
template py my-app                # unique id prefixes work: py -> python-uv
template julia MyPackage          # Julia package + Nix dev shell
template julia .                  # fill the current empty directory
template typst notes.typ          # create a single file
template -n rust demo             # dry run: show what would be created
template help                     # usage, options, template list
template help rust                # one template: files and setup commands
template list
```

Options: `-l/--list`, `-h/--help`, `-n/--dry-run`, `--no-setup`, `--no-git`,
`--no-cd`. Tab completion covers options and template ids.

## Forgiving behavior

- **No template given, or a typo:** the fzf picker opens, pre-filtered with
  what you typed. A unique id prefix is accepted as-is.
- **No target given:** you are prompted; Enter accepts the default.
- **Target exists:** nothing is touched. An existing _empty_ directory is
  filled in place and named after the directory.
- **Failure at any step:** the result is built in a staging directory next to
  the target and moved into place at the end, so no half-built project is left.
- **Git:** a new project gets `git init` and `git add -A` (not committed), or
  `git add --intent-to-add` inside an existing repository. Nix flakes only see
  tracked files, so this keeps `use flake` working. `--no-git` skips it.
- **Directory:** after creating a project you end up inside it (`--no-cd`
  to stay).

## Setup and the Nix toolchain

Project templates run their `setup.fish` after copying unless `--no-setup` is
given. Setups run `direnv allow`, then run `uv sync` or `Pkg.instantiate()`
through `direnv exec`, so tools always come from the Nix dev shell. The Python
dev shell sets `UV_PYTHON` to the Nix Python and `UV_PYTHON_DOWNLOADS=never`,
so uv never provisions its own interpreter. If `direnv` is unavailable, setup
prints a `nix develop -c …` command to run instead of using system tools. If
setup fails, the project is kept and the retry command is printed.

## Placeholders

`{{name}}`, `{{slug}}`, `{{module}}`, `{{camel}}`, `{{title}}`, `{{author}}`,
`{{email}}`, `{{year}}`, `{{date}}`, and `{{uuid}}` are replaced in text file
contents and in file and directory names. Values containing `&`, `|`, or `\`
are safe. Unknown `{{…}}` placeholders are left as-is with a warning.

For a project named `my-app`:

| Placeholder  | Value    |
| ------------ | -------- |
| `{{name}}`   | `my-app` |
| `{{slug}}`   | `my-app` |
| `{{module}}` | `my_app` |
| `{{camel}}`  | `MyApp`  |
| `{{title}}`  | `My app` |

`{{author}}` and `{{email}}` come from `git config`.

## Adding a template

Add the files under `templates/<id>/` and one line to
`templates/manifest.tsv`:

```text
id|kind|source|description
```

`kind` is `project` (copy a directory) or `file` (copy one file). `source` is
relative to `templates/`.

For project templates, `setup.fish` is reserved: it is not copied, and it is
run in the new project directory after placeholders are replaced.

```text
flake|project|flake|Nix flake with devShell, formatter, and direnv
typst|file|typst/main.typ|Typst document
```

## Tests

`fish tests/template.fish` exercises the command against the repository's
templates in a scratch directory (rendering of every template, name
derivation, special characters, dry run, existing targets, git handling,
staging cleanup).
