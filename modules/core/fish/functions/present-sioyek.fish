function present-sioyek --description "Present a PDF with pdfpc controlling Sioyek"
    argparse no-console -- $argv
    or return 2

    if test (count $argv) -ne 1
        echo "Usage: present-sioyek [--no-console] <slides.pdf>" >&2
        return 2
    end

    set -l file (realpath -- $argv[1])
    if not test -f "$file"
        echo "present-sioyek: not a file: $argv[1]" >&2
        return 1
    end

    if not set -q _flag_no_console
        for cmd in pdfpc curl jq
            if not command -q $cmd
                echo "present-sioyek: missing $cmd" >&2
                return 1
            end
        end
    end

    set -l launched (__present_sioyek_open $file)
    if test -z "$launched"
        return 1
    end
    if set -q _flag_no_console
        return 0
    end
    set -l parts (string split ' ' $launched)
    set -l instance $parts[1]
    set -l sioyek_pid $parts[2]

    # Let Sioyek's fullscreen/focus transition finish before the console opens.
    sleep 1

    set -l port (random 18000 18999)
    set -l password (random 100000 999999)

    # Presenter console only; the projected slides come from Sioyek.
    pdfpc -S -V -p $port -c "option rest-passwd $password" $file &
    set -l pdfpc_pid $last_pid

    # Niri may leave the previously focused window in view; bring up the
    # presenter console explicitly.
    if command -q niri; and set -q NIRI_SOCKET
        for attempt in (seq 1 150)
            set -l window_id (niri msg --json windows 2>/dev/null | jq -r '[.[] | select(.title | startswith("pdfpc - presenter"))] | max_by(.id) | .id // empty')
            if test -n "$window_id"
                niri msg action focus-window --id "$window_id" >/dev/null 2>&1
                sleep 0.5
                niri msg action focus-window --id "$window_id" >/dev/null 2>&1
                break
            end
            sleep 0.1
        end
    end

    for attempt in (seq 1 50)
        sleep 0.1
        curl -s -u pdfpc:$password http://127.0.0.1:$port/api/helo >/dev/null
        and break
    end

    if command -q niri; and set -q NIRI_SOCKET
        set -l window_id (niri msg --json windows 2>/dev/null | jq -r '[.[] | select(.title | startswith("pdfpc - presenter"))] | max_by(.id) | .id // empty')
        test -n "$window_id"; and niri msg action focus-window --id "$window_id" >/dev/null 2>&1
        fish -c '
            sleep 2
            set -l window_id (niri msg --json windows 2>/dev/null | jq -r "[.[] | select(.title | startswith(\"pdfpc - presenter\"))] | max_by(.id) | .id // empty")
            if test -n "$window_id"
                niri msg action focus-window --id "$window_id" >/dev/null 2>&1
            end
        ' &
    end

    set -l last_slide -1
    while kill -0 $pdfpc_pid 2>/dev/null; and kill -0 $sioyek_pid 2>/dev/null
        set -l state (curl -s -u pdfpc:$password http://127.0.0.1:$port/api/state)
        set -l slide (echo $state | jq -r '.slide // empty')
        if test -n "$slide"; and test "$slide" != "$last_slide"
            set -l page (math $slide + 1)
            sioyek --instance-name $instance --execute-command goto_page_with_page_number --execute-command-data $page
            set last_slide $slide
        end
        sleep 0.1
    end

    sioyek --instance-name $instance --execute-command close_window 2>/dev/null
    kill $pdfpc_pid 2>/dev/null
end
