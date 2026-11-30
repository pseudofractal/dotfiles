function present --description "Present a PDF with Sioyek slides and the pdfpc console"
    argparse no-console h/help -- $argv
    or return 2

    if set -q _flag_help
        echo "Usage: present [--no-console] [slides.pdf]"
        echo "Present a PDF with Sioyek slides and the pdfpc presenter console."
        echo "  --no-console  Use only Sioyek's presentation mode."
        return 0
    end

    if test (count $argv) -eq 0
        set -l roots ~/Downloads ~/Documents ~/GitHub ~/vault
        set -l dirs
        for root in $roots
            test -d "$root"; and set -a dirs "$root"
        end

        if test (count $dirs) -eq 0
            echo "present: none of the PDF search directories exist" >&2
            return 1
        end

        set -l selection (
            command fd --type f --extension pdf --hidden --exclude .git . $dirs \
                | command fzf --prompt='PDF> ' --height=90% --reverse --border \
                    --preview='pdfinfo -- {} 2>/dev/null | head -n 15' --preview-window='right:55%:wrap'
        )

        if test -z "$selection"
            return 130
        end

        set argv "$selection"
    end

    if test (count $argv) -ne 1
        echo "Usage: present [--no-console] [slides.pdf]" >&2
        return 2
    end

    if set -q _flag_no_console
        present-sioyek --no-console $argv[1]
    else
        present-sioyek $argv[1]
    end
end
