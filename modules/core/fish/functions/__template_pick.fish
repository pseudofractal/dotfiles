function __template_pick --description "Pick a template id with fzf, optionally pre-filtered by a query" --argument-names query
    command -q fzf; and isatty stdin; or return 1

    set -l selected (__template_entries | fzf \
        --prompt='Template> ' \
        --query="$query" \
        --delimiter='\|' \
        --with-nth=1,4 \
        --preview='fish -c "template help {1}"' \
        --preview-window='right,55%,wrap')
    test -n "$selected"; or return 130

    string split -m1 '|' -- $selected | head -n1
end
