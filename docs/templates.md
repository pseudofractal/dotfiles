# Templates

Templates live in `templates/` and are installed at `~/.local/share/templates`.
The `template` command lists them, copies the selected one into the current
directory, and prompts for a target name.

## Usage

```fish
template                         # pick a template with fzf
template flake my-project        # create a project directory
template typst notes.typ         # create a single file
template --list
```

`{{name}}`, `{{title}}`, `{{author}}`, `{{email}}`, `{{year}}`, `{{date}}`, and
`{{uuid}}` are replaced in the copied files.

## Adding a template

Add the files under `templates/<id>/` and one line to
`templates/manifest.tsv`:

```text
id|kind|source|description
```

`kind` is `project` (copy a directory) or `file` (copy one file). `source` is
relative to `templates/`. For example:

```text
flake|project|flake|Nix flake with devShell, formatter, and direnv
typst|file|typst/main.typ|Typst document
```
