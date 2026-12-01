function __template_sed_escape --description "Escape a value for the replacement part of sed s|pattern|replacement|g" --argument-names value
    # Backslashes first, so the escapes added for & and | are not escaped again.
    string replace -a -- '\\' '\\\\' "$value" | string replace -a -- '&' '\\&' | string replace -a -- '|' '\\|'
end
