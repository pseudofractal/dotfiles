function __template_complete_ids
    for entry in (__template_entries 2>/dev/null)
        set -l fields (string split -m3 '|' -- $entry)
        printf '%s\t%s\n' $fields[1] $fields[4]
    end
end

complete -c template -f
complete -c template -s h -l help -d "Show help"
complete -c template -s l -l list -d "List templates"
complete -c template -s n -l dry-run -d "Show what would be created"
complete -c template -l no-setup -d "Skip the template's setup.fish"
complete -c template -l no-git -d "Do not git init / git add"
complete -c template -l no-cd -d "Stay in the current directory"
complete -c template -n __fish_is_first_token -a "help list" -d Command
complete -c template -n __fish_is_first_token -a "(__template_complete_ids)"
complete -c template -n '__fish_seen_subcommand_from help; and __fish_is_nth_token 2' -a "(__template_complete_ids)"
complete -c template -n 'not __fish_seen_subcommand_from help list; and __fish_is_nth_token 2' -F
