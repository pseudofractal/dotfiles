function __template_help --description "Print template usage, or details for one template" --argument-names topic
    set -l root (__template_root)

    if test -n "$topic"
        set -l entry (__template_resolve $topic)
        if test -z "$entry"
            echo "template: unknown template '$topic'" >&2
            echo "Run 'template list' to see what is available." >&2
            return 1
        end

        set -l fields (string split -m3 '|' -- $entry)
        set -l source $root/$fields[3]
        echo "Template:    $fields[1]"
        echo "Kind:        $fields[2]"
        echo "Description: $fields[4]"
        echo "Source:      $source"

        if test "$fields[2]" = project
            echo
            echo "Files:"
            for file in (find $source -type f ! -name setup.fish | sort | string replace "$source/" '')
                echo "  $file"
            end
            if test -f $source/setup.fish
                echo
                echo "Setup (runs after creation unless --no-setup):"
                for line in (string match -rv '^\s*$' <$source/setup.fish)
                    echo "  $line"
                end
            end
        end
        return 0
    end

    echo "Usage: template [options] [template] [target]"
    echo "       template help [template]"
    echo "       template list"
    echo
    echo "Create a file or project from a template. Every argument is optional:"
    echo "anything you leave out is asked for or worked out."
    echo
    echo "Options:"
    echo "  -l, --list      list templates and exit"
    echo "  -h, --help      show this help (or 'help <template>' for one template)"
    echo "  -n, --dry-run   show what would be created; write nothing"
    echo "      --no-setup  skip the template's setup.fish"
    echo "      --no-git    do not git init / git add the new project"
    echo "      --no-cd     stay in the current directory afterwards"
    echo
    echo "Templates:"
    for entry in (__template_entries)
        set -l fields (string split -m3 '|' -- $entry)
        printf '  %-14s %-8s %s\n' $fields[1] "($fields[2])" $fields[4]
    end
    echo
    echo "Examples:"
    echo "  template                       pick a template with fzf, then name it"
    echo "  template rust my-crate         new Rust project in ./my-crate"
    echo "  template py my-app             unique prefixes work (py -> python-uv)"
    echo "  template julia .               fill the current empty directory"
    echo "  template typst notes.typ       copy a single file"
    echo "  template -n rust demo          preview without writing anything"
    echo
    echo "When something is left out or wrong:"
    echo "  no template     fzf picker with a preview"
    echo "  typo in id      the picker opens pre-filtered with what you typed"
    echo "  no target       you are prompted; Enter accepts the default"
    echo "  target exists   nothing is touched, unless it is an empty directory"
    echo "  failed run      nothing half-built is left behind"
    echo
    echo "New projects get a git repository (or are added to the enclosing one)"
    echo "so Nix flakes can see their files, setup runs through the Nix dev shell,"
    echo "and you end up inside the new project."
    echo
    echo "Placeholders, replaced in file contents and file names. For a target"
    echo "named 'my-app':"
    echo "  {{name}} my-app  {{slug}} my-app  {{module}} my_app  {{camel}} MyApp"
    echo "  {{crate}} my-app  {{title}} 'My app'  {{author}} {{email}}"
    echo "  {{year}} {{date}} {{uuid}}"
    echo
    echo "Templates are installed at $root (source: templates/ in the dotfiles;"
    echo "run 'rebuild' to refresh). See docs/templates.md to add one."
end
