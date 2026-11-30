function __present_sioyek_open --description "Open a PDF in Sioyek presentation mode"
    for cmd in sioyek pgrep
        if not command -q $cmd
            echo "present: missing $cmd" >&2
            return 1
        end
    end

    set -l file (realpath -- $argv[1])
    set -l instance "sioyek-present-"(random 1000 9999)

    sioyek --new-instance --instance-name $instance $file
    set -l sioyek_pid ""
    for attempt in (seq 1 50)
        sleep 0.1
        set sioyek_pid (pgrep -f -- "[s]ioyek --new-instance --instance-name $instance" | head -n 1)
        test -n "$sioyek_pid"; and break
    end
    if test -z "$sioyek_pid"
        echo "present: Sioyek did not start" >&2
        return 1
    end

    # Sioyek ignores presentation mode if the document is still loading.
    sleep 1
    for attempt in (seq 1 50)
        sioyek --instance-name $instance --execute-command 'turn_on_presentation_mode;toggle_fullscreen' 2>/dev/null
        and break
        sleep 0.1
    end

    # The usual Sioyek config enables custom colors at startup. Toggle them
    # off so the slides keep their original palette.
    sleep 0.5
    sioyek --instance-name $instance --execute-command toggle_custom_color 2>/dev/null

    echo "$instance $sioyek_pid"
end
