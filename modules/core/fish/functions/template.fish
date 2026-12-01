function template --description "Create a file or project from a template"
    argparse l/list h/help n/dry-run no-setup no-git no-cd -- $argv
    or begin
        echo "Run 'template help' for usage." >&2
        return 2
    end

    set -l show_help 0
    set -l show_list 0
    set -q _flag_help; and set show_help 1
    set -q _flag_list; and set show_list 1
    if test "$argv[1]" = help
        set -e argv[1]
        set show_help 1
    else if test "$argv[1]" = list
        set -e argv[1]
        set show_list 1
    end

    if test $show_help -eq 1
        __template_help $argv[1]
        return
    end

    set -l root (__template_root)
    set -l entries (__template_entries 2>/dev/null)
    if test (count $entries) -eq 0
        echo "template: no templates found at $root" >&2
        echo "Run 'rebuild' to install them from the dotfiles repo." >&2
        return 1
    end

    if test $show_list -eq 1
        for entry in $entries
            set -l fields (string split -m3 '|' -- $entry)
            printf '%-14s %s\n' $fields[1] $fields[4]
        end
        return 0
    end

    if test (count $argv) -gt 2
        echo "template: unexpected argument '$argv[3]'" >&2
        echo "Usage: template [options] [template] [target]" >&2
        return 2
    end

    # Resolve the template: exact id, unique prefix, or ask.
    set -l template_query $argv[1]
    set -l entry (__template_resolve "$template_query")
    if test -z "$entry"
        if test -n "$template_query"
            echo "template: no template matches '$template_query'" >&2
        end
        set -l picked (__template_pick "$template_query")
        set -l pick_status $status
        if test $pick_status -eq 130
            return 130
        else if test $pick_status -ne 0
            echo "Available templates:" >&2
            printf '  %s\n' (string replace -r '\|.*' '' -- $entries) >&2
            return 1
        end
        set entry (__template_resolve $picked)
    end

    set -l fields (string split -m3 '|' -- $entry)
    set -l template_id $fields[1]
    set -l kind $fields[2]
    set -l source $root/$fields[3]
    set -l description $fields[4]
    if not test -e "$source"
        echo "template: $template_id is listed but $source is missing" >&2
        echo "Run 'rebuild' to refresh the installed templates." >&2
        return 1
    end
    if test "$kind" != project; and test "$kind" != file
        echo "template: $template_id has unknown kind '$kind'" >&2
        return 1
    end
    if test -n "$template_query"; and test "$template_query" != "$template_id"
        echo "template: using '$template_id' for '$template_query'"
    end

    # Resolve the target, asking for it when it is missing.
    set -l target $argv[2]
    set -l default_target $template_id
    test "$kind" = file; and set default_target (path basename $source)
    if test -z "$target"
        if not isatty stdin
            echo "template: no target given and input is not a terminal" >&2
            return 2
        end
        read -P "Name [$default_target]: " target
        test -n "$target"; or set target $default_target
    end

    set -l display_target $target
    set -l fill_empty_dir 0
    if test -d "$target"; and test "$kind" = project; and test (count (command ls -A -- $target)) -eq 0
        set fill_empty_dir 1
    else if test -e "$target"
        echo "template: $target already exists; nothing was changed" >&2
        if test "$kind" = project
            echo "Pick another name, or use an empty directory." >&2
        else
            echo "Pick another name." >&2
        end
        return 1
    end
    set target (path resolve -- $target)
    set -l parent (path dirname $target)

    # Derive the placeholder values from the target name.
    set -l name (path basename $target)
    set -l stem $name
    test "$kind" = file; and set stem (string replace -r '(.)\.[^.]+$' '$1' -- $name)
    set -l derived (__template_names $stem)
    set -l author (command git config --get user.name 2>/dev/null)
    test -n "$author"; or set author (whoami)
    set -l email (command git config --get user.email 2>/dev/null)
    set -l today (date +%F)
    set -l uuid (command cat /proc/sys/kernel/random/uuid 2>/dev/null)

    # Every value is quoted so an empty one (no git user.email) keeps its slot.
    set -l keys name slug module camel crate title author email year date uuid
    set -l values "$stem" "$derived[1]" "$derived[2]" "$derived[3]" "$derived[5]" "$derived[4]" "$author" "$email" (string sub -l 4 -- "$today") "$today" "$uuid"

    # File names take the values as they are. Contents put the free-text values
    # inside string literals (TOML, Typst, Nix, Python), so quotes and backslashes are escaped.
    set -l name_literal (__template_literal_escape "$stem")
    set -l title_literal (__template_literal_escape "$derived[4]")
    set -l author_literal (__template_literal_escape "$author")
    set -l email_literal (__template_literal_escape "$email")
    set -l literal_values "$name_literal" "$derived[1]" "$derived[2]" "$derived[3]" "$derived[5]" "$title_literal" "$author_literal" "$email_literal" (string sub -l 4 -- "$today") "$today" "$uuid"

    # Build everything in a staging directory so a failure leaves nothing behind.
    set -l stage
    if set -q _flag_dry_run
        set stage (mktemp -d)
    else
        mkdir -p $parent; or return 1
        set stage $parent/.template-$fish_pid
        mkdir $stage; or begin
            echo "template: cannot create the staging directory $stage" >&2
            return 1
        end
    end

    if test "$kind" = project
        cp -rP --preserve=mode $source/. $stage/
        and chmod -R u+w $stage
        and command rm -f $stage/setup.fish
    else
        cp --preserve=mode $source $stage/$name
        and chmod u+w $stage/$name
    end
    or begin
        command rm -rf $stage
        echo "template: failed to copy $source" >&2
        return 1
    end

    for path in (find $stage -depth -name '*{{*}}*')
        set -l base (path basename $path)
        set -l renamed $base
        for i in (seq (count $keys))
            set renamed (string replace -a -- "{{$keys[$i]}}" "$values[$i]" $renamed)
        end
        if test "$renamed" != "$base"
            set -l renamed_path (path dirname $path)/$renamed
            # mv would move a directory inside an existing directory of the same name, so refuse first.
            if test -e $renamed_path
                command rm -rf $stage
                echo "template: cannot rename $base to $renamed; $renamed already exists in the template" >&2
                return 1
            end
            mv -- $path $renamed_path
            or begin
                command rm -rf $stage
                echo "template: failed to rename $base to $renamed" >&2
                return 1
            end
        end
    end

    set -l sed_args
    for i in (seq (count $keys))
        set -l sed_value (__template_sed_escape "$literal_values[$i]")
        set -a sed_args -e "s|{{$keys[$i]}}|$sed_value|g"
    end
    set -l files (grep -rlIZ -F '{{' -- $stage | string split0)
    if test (count $files) -gt 0
        sed -i $sed_args -- $files
        or begin
            command rm -rf $stage
            echo "template: failed to fill in placeholders" >&2
            return 1
        end
    end

    # Anything still in braces is a placeholder this template does not know.
    set -l unknown_in_files (grep -rIohE '\{\{[A-Za-z_][A-Za-z0-9_]*\}\}' -- $stage | sort -u)
    set -l unknown_in_names (find $stage -name '*{{*}}*' | string replace -r '.*/' '')
    set -l unknown $unknown_in_files $unknown_in_names
    if test (count $unknown) -gt 0
        echo "template: unknown placeholders left as-is: $unknown" >&2
    end

    if set -q _flag_dry_run
        echo "Would create $display_target from $template_id ($description):"
        for created in (find $stage -mindepth 1 | sort | string replace "$stage/" '')
            echo "  $created"
        end
        command rm -rf $stage
        return 0
    end

    if test "$kind" = file
        mv -- $stage/$name $target
    else if test $fill_empty_dir -eq 1
        __template_fill_empty $stage $target
    else
        mv -- $stage $target
    end
    set -l move_status $status

    if test $move_status -ne 0
        command rm -rf $stage
        echo "template: failed to move the result into place" >&2
        return 1
    end

    # The result is in place. A staging directory that cannot be removed is reported, not fatal.
    set -l cleanup_failed 0
    if test "$kind" = file
        command rmdir $stage; or set cleanup_failed 1
    else if test $fill_empty_dir -eq 1
        command rm -rf $stage; or set cleanup_failed 1
    end
    if test $cleanup_failed -eq 1
        echo "template: could not remove the staging directory "(string escape -- $stage) >&2
    end

    echo "Created $display_target from $template_id ($description)"
    test "$kind" = project; or return 0

    # Nix flakes only see tracked files, so make sure git knows about them.
    if not set -q _flag_no_git; and command -q git
        if command git -C $target rev-parse --is-inside-work-tree >/dev/null 2>&1
            command git -C $target add --intent-to-add -- . >/dev/null 2>&1
            and echo "Marked new files as intent-to-add in the enclosing git repository"
        else
            command git -C $target init -q
            and command git -C $target add -A
            and echo "Initialized a git repository (files staged, not committed)"
        end
    end

    set -l setup_failed 0
    if not set -q _flag_no_setup; and test -f $source/setup.fish
        echo "Running setup for $template_id..."
        if not fish -c 'cd $argv[1]; source $argv[2]' $target $source/setup.fish
            set setup_failed 1
            echo "template: setup failed; the project was still created" >&2
            echo "Retry with: cd "(string escape -- $display_target)"; source "(string escape -- $source/setup.fish) >&2
        end
    end

    if not set -q _flag_no_cd
        cd $target
    else if test "$display_target" != .
        echo "Next: cd "(string escape -- $display_target)
    end

    return $setup_failed
end
