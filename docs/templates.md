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
- **Failure while building:** the result is built in a staging directory next
  to the target and moved into place at the end, so a failed run leaves no
  half-built project. Filling an empty directory moves the result in one entry
  at a time; if a move fails, the entries already moved are removed, so the
  directory is empty again. If the result is in place but the staging directory
  cannot be removed, the command prints its path and still succeeds.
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
setup fails, the project is kept, the command exits non-zero, and the retry
command is printed. A `setup.fish` must return a non-zero status when its work
fails, for example with `return $status` after the failing command.

## Placeholders

`{{name}}`, `{{slug}}`, `{{module}}`, `{{camel}}`, `{{crate}}`, `{{title}}`,
`{{author}}`, `{{email}}`, `{{year}}`, `{{date}}`, and `{{uuid}}` are replaced in
text file contents and in file and directory names. Values are inserted
literally, so `&`, `|`, and `\` are safe. Unknown `{{…}}` placeholders, in
contents or names, are left as-is and listed in a warning.

For a project named `my-app`:

| Placeholder  | Value    |
| ------------ | -------- |
| `{{name}}`   | `my-app` |
| `{{slug}}`   | `my-app` |
| `{{module}}` | `my_app` |
| `{{camel}}`  | `MyApp`  |
| `{{crate}}`  | `my-app` |
| `{{title}}`  | `My app` |

`{{author}}` and `{{email}}` come from `git config`; with no `user.email` the
email is empty.

In file contents, `{{name}}`, `{{title}}`, `{{author}}`, and `{{email}}` are
escaped for string literals: `\` becomes `\\` and `"` becomes `\"`. That keeps
TOML, Typst, Nix, and Python strings valid when a name has quotes. Markdown
renders those escapes as the original characters. File and directory names get
the values as they are.

Pick the placeholder by the syntax it fills: `{{module}}` for identifiers
(Python packages, Julia modules, Nix attribute paths), `{{crate}}` for the Cargo
package name (it gets a leading `_` when the name starts with a digit, since
Cargo rejects those), and `{{slug}}` for package and flake names.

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

`fish tests/template.fish` runs the command against the repository's templates
in a scratch directory. It covers rendering of every template with no
placeholders left in contents or names, name derivation, TOML and Typst
escaping, a missing `user.email`, digit-leading names, dry runs, existing
targets, quoted `cd` paths, setup status, failed renames, staging cleanup,
unknown-placeholder warnings, dotfile aliases, and git handling. Setup scripts
are tested with a fake `direnv`, so the default run does not touch Nix.

`TEMPLATE_BUILD_CHECKS=1 fish tests/template.fish` also builds the generated
Rust, python-uv, and julia projects in their Nix dev shells (`cargo run`,
`uv run pytest`, `Pkg.test()`) and parses the generated Nix files. It needs Nix
and network access.
