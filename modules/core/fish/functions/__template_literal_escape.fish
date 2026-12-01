function __template_literal_escape --description "Escape a value for a double-quoted TOML or Typst string" --argument-names value
    string replace -a -- '\\' '\\\\' "$value" | string replace -a -- '"' '\\"'
end
