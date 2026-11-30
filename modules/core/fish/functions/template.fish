function template --description "Create a file or project from a template"
    argparse l/list h/help -- $argv
    or return 2

    set -l data_home $XDG_DATA_HOME
    test -n "$data_home"; or set data_home ~/.local/share
    set -l root $data_home/templates
    set -l manifest $root/manifest.tsv

    if set -q _flag_help
        echo "Usage: template [--list] [template] [target]"
        echo "Copy a template into the current directory."
        echo "  --list  List templates and exit."
        return 0
    end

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
    set -l stem (string replace -r '\.[^.]+$' '' -- $name)
    set -l title (string replace -a '-' ' ' -- $stem)
    set -l first (string upper -- (string sub -l 1 -- $title))
    set title $first(string sub -s 2 -- $title)
    set -l author (git config --global user.name 2>/dev/null)
    test -n "$author"; or set author (whoami)
    set -l email (git config --global user.email 2>/dev/null)
    set -l year (date +%Y)
    set -l date (date +%F)
    set -l uuid (cat /proc/sys/kernel/random/uuid 2>/dev/null)

    for file in (find $target -type f)
        sed -i \
            -e "s|{{name}}|$stem|g" \
            -e "s|{{title}}|$title|g" \
            -e "s|{{author}}|$author|g" \
            -e "s|{{email}}|$email|g" \
            -e "s|{{year}}|$year|g" \
            -e "s|{{date}}|$date|g" \
            -e "s|{{uuid}}|$uuid|g" \
            $file
    end

    echo "Created $target from $template_id ($description)"
end
