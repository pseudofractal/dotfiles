function __template_resolve --description "Print the manifest entry for an id or unique id prefix" --argument-names query
    test -n "$query"; or return 1

    set -l prefix_matches
    for entry in (__template_entries)
        set -l id (string split -m1 '|' -- $entry)[1]
        if test "$id" = "$query"
            echo $entry
            return 0
        end
        string match -q -- "$query*" $id; and set -a prefix_matches $entry
    end

    test (count $prefix_matches) -eq 1; or return 1
    echo $prefix_matches
end
