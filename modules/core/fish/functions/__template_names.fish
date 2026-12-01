function __template_names --description "Print slug, module, camel, title, and crate forms of a name, one per line" --argument-names stem
    set -l slug (string lower -- $stem | string replace -ra '[^a-z0-9]+' '-' | string replace -ra '^-+|-+$' '')
    test -n "$slug"; or set slug project

    set -l module (string replace -a - _ -- $slug)
    string match -qr '^[0-9]' -- $module; and set module "_$module"

    set -l camel ""
    for part in (string split ' ' -- (string replace -ra '[^A-Za-z0-9]+' ' ' -- $stem | string trim))
        set camel $camel(string upper -- (string sub -l 1 -- $part))(string sub -s 2 -- $part)
    end
    test -n "$camel"; or set camel Project
    string match -qr '^[0-9]' -- $camel; and set camel "_$camel"

    set -l title (string replace -ra '[-_]+' ' ' -- $stem | string trim)
    test -n "$title"; or set title $stem
    set title (string upper -- (string sub -l 1 -- $title))(string sub -s 2 -- $title)

    # Cargo package names may not start with a digit.
    set -l crate $slug
    string match -qr '^[0-9]' -- $crate; and set crate "_$crate"

    printf '%s\n' $slug $module $camel $title $crate
end
