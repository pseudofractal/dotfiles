function __template_entries --description "Print manifest entries as id|kind|source|description"
    set -l manifest (__template_root)/manifest.tsv
    test -f $manifest; or return 1

    for line in (string match -rv '^\s*(#|$)' <$manifest)
        set -l fields (string split -m3 '|' -- $line)
        test (count $fields) -eq 4; or continue
        echo (string join '|' $fields)
    end
end
