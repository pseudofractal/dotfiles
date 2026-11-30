function template --description "Create a file or project from a template"
    argparse l/list h/help no-setup -- $argv
    or return 2

    set -l help_requested 0
    set -l help_topic ""
    if test (count $argv) -gt 0; and test "$argv[1]" = help
        set -e argv[1]
        if test (count $argv) -gt 0
            set help_topic $argv[1]
            set -e argv[1]
        end
        set help_requested 1
    end
    if set -q _flag_help; and test -z "$help_topic"; and test (count $argv) -gt 0
        set help_topic $argv[1]
        set -e argv[1]
    end

    set -l data_home $XDG_DATA_HOME
    test -n "$data_home"; or set data_home ~/.local/share
    set -l root $data_home/templates
    set -l manifest $root/manifest.tsv

    if not test -d $root; or not test -f $manifest
        echo "template: templates not installed at $root" >&2
        return 1
    end

    set -l entries
    for line in (string match -rv '^\s*(#|$)' <$manifest)
        set -l fields (string split '|' -- $line)
        if test (count $fields) -lt 4
            continue
        end
        set -a entries (string join '|' $fields[1..4])
    end

    if set -q _flag_help; or test $help_requested -eq 1
        if test -n "$help_topic"
            set -l chosen
            for entry in $entries
                set -l fields (string split '|' -- $entry)
                if test "$fields[1]" = "$help_topic"
                    set chosen $fields
                    break
                end
            end
            if test -z "$chosen"
                echo "template: unknown template '$help_topic'" >&2
                return 1
            end
            echo "Template:    $chosen[1]"
            echo "Kind:        $chosen[2]"
            echo "Source:      $root/$chosen[3]"
            echo "Description: $chosen[4]"
            if test "$chosen[2]" = project; and test -f "$root/$chosen[3]/setup.fish"
                echo "Setup:       runs $chosen[1]/setup.fish after copying"
            end
            return 0
        end

        echo "Usage: template [--no-setup] [--list] [help [template]] [template] [target]"
        echo
        echo "Create a file or project from a template."
        echo
        echo "Templates:"
        for entry in $entries
            set -l fields (string split '|' -- $entry)
            printf '  %-16s %s\n' $fields[1] $fields[4]
        end
        echo
        echo "Placeholders: {{name}} {{slug}} {{module}} {{camel}} {{title}} {{author}} {{email}} {{year}} {{date}} {{uuid}}"
        echo "Project templates run their setup.fish unless --no-setup is given."
        return 0
    end

    if set -q _flag_list
        for entry in $entries
            set -l fields (string split '|' -- $entry)
            printf '%-16s %s\n' $fields[1] $fields[4]
        end
        return 0
    end

    set -l template_id $argv[1]
    if test -z "$template_id"
        if not command -q fzf
            echo "template: fzf not found; pass a template id" >&2
            return 1
        end
        set -l selected (printf '%s\n' $entries | fzf --prompt='Template> ' --delimiter='\|' --with-nth=1,4)
        if test -z "$selected"
            return 130
        end
        set -l selected_fields (string split '|' -- $selected)
        set template_id $selected_fields[1]
    end

    set -l chosen
    for entry in $entries
        set -l fields (string split '|' -- $entry)
        if test "$fields[1]" = "$template_id"
            set chosen $fields
            break
        end
    end
    if test -z "$chosen"
        echo "template: unknown template '$template_id'" >&2
        return 1
    end

    set -l kind $chosen[2]
    set -l source $root/$chosen[3]
    set -l description $chosen[4]
    if not test -e "$source"
        echo "template: missing source $source" >&2
        return 1
    end

    set -l target $argv[2]
    if test "$kind" = project
        if test -z "$target"
            read -P "Directory name [$template_id]: " target
            test -n "$target"; or set target $template_id
        end
        if test -e "$target"
            echo "template: $target already exists" >&2
            return 1
        end
        mkdir -p $target
        cp -a $source/. $target/
        chmod -R u+w $target
        rm -f $target/setup.fish
    else if test "$kind" = file
        set -l default_name (path basename $source)
        if test -z "$target"
            read -P "Filename [$default_name]: " target
            test -n "$target"; or set target $default_name
        end
        if test -e "$target"
            echo "template: $target already exists" >&2
            return 1
        end
        cp $source $target
        chmod u+w $target
    else
        echo "template: unknown kind '$kind'" >&2
        return 1
    end

    set -l name (path basename $target)
    set -l stem $name
    if test "$kind" = file
        set stem (string replace -r '\.[^.]+$' '' -- $name)
    end
    set -l title (string replace -a '-' ' ' -- $stem)
    set -l first (string upper -- (string sub -l 1 -- $title))
    set title $first(string sub -s 2 -- $title)
    set -l slug (string lower -- $stem)
    set slug (string replace -ra '[^a-z0-9]+' '-' -- $slug)
    set slug (string replace -ra '^-+|-+$' '' -- $slug)
    set -l module (string lower -- $stem)
    set module (string replace -ra '[^a-z0-9]+' '_' -- $module)
    set module (string replace -ra '^_+|_+$' '' -- $module)
    string match -qr '^[0-9]' -- $module; and set module "_$module"
    set -l camel_parts (string split ' ' -- (string replace -ra '[^A-Za-z0-9]+' ' ' -- $stem))
    set -l camel ""
    for part in $camel_parts
        set camel $camel(string upper -- (string sub -l 1 -- $part))(string sub -s 2 -- $part)
    end
    string match -qr '^[0-9]' -- $camel; and set camel "_$camel"
    set -l author (git config --global user.name 2>/dev/null)
    test -n "$author"; or set author (whoami)
    set -l email (git config --global user.email 2>/dev/null)
    set -l year (date +%Y)
    set -l date (date +%F)
    set -l uuid (cat /proc/sys/kernel/random/uuid 2>/dev/null)

    # Rename paths that use placeholders, deepest entries first.
    for path in (find $target -depth -name '*{{*}}*')
        set -l base (path basename $path)
        set -l renamed $base
        set renamed (string replace -a '{{name}}' $stem -- $renamed)
        set renamed (string replace -a '{{slug}}' $slug -- $renamed)
        set renamed (string replace -a '{{module}}' $module -- $renamed)
        set renamed (string replace -a '{{camel}}' $camel -- $renamed)
        set renamed (string replace -a '{{title}}' $title -- $renamed)
        if test "$renamed" != "$base"
            mv $path (path dirname $path)/$renamed
        end
    end

    for file in (find $target -type f)
        sed -i \
            -e "s|{{name}}|$stem|g" \
            -e "s|{{slug}}|$slug|g" \
            -e "s|{{module}}|$module|g" \
            -e "s|{{camel}}|$camel|g" \
            -e "s|{{title}}|$title|g" \
            -e "s|{{author}}|$author|g" \
            -e "s|{{email}}|$email|g" \
            -e "s|{{year}}|$year|g" \
            -e "s|{{date}}|$date|g" \
            -e "s|{{uuid}}|$uuid|g" \
            $file
    end

    echo "Created $target from $template_id ($description)"

    if test "$kind" = project; and not set -q _flag_no_setup; and test -f "$source/setup.fish"
        echo "Running setup for $template_id..."
        if not fish -c 'cd $argv[1]; source $argv[2]' $target $source/setup.fish
            echo "template: setup failed; review $target" >&2
        end
    end
end
