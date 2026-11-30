function __template_root --description "Print the installed templates directory"
    set -l data_home $XDG_DATA_HOME
    test -n "$data_home"; or set data_home ~/.local/share
    echo $data_home/templates
end
