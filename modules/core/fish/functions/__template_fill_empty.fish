function __template_fill_empty --description "Move staged entries into an empty directory, undoing its own moves on failure" --argument-names stage target
    if test (count (command ls -A -- $target)) -ne 0
        echo "template: $target is no longer empty; nothing was changed" >&2
        return 1
    end

    # Entries are moved one at a time, so a failure part way through can be undone.
    set -l moved_entries
    for entry in (command ls -A -- $stage)
        if not mv -- $stage/$entry $target/$entry
            for moved in $moved_entries
                command rm -rf -- $target/$moved
            end
            return 1
        end
        set -a moved_entries $entry
    end
end
