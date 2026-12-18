{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  mailRoot = "${config.home.homeDirectory}/mails";
  notmuchConfig = "${config.xdg.configHome}/notmuch/default/config";
  lieerPackage = pkgs.lieer.overridePythonAttrs (old: {
    patches =
      (old.patches or [])
      ++ [
        ../../patches/lieer-auth-host-ports.patch
        ../../patches/lieer-state-atomic-write.patch
      ];
  });
  llamaPkgs = import inputs.nixpkgs-llama {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
  llamaCppGpu = llamaPkgs.llama-cpp.override {cudaSupport = true;};
  mailTaxonomy = builtins.fromJSON (builtins.readFile ./mail-taxonomy.json);
  tagsForAccount = account:
    lib.attrNames mailTaxonomy.accounts.${account}.categories
    ++ lib.attrNames mailTaxonomy.flags;
  personalTags = tagsForAccount "personal";
  iiserTags = tagsForAccount "iiser";
  # The mail accounts are the taxonomy's account keys; every script below
  # derives its account list from here.
  accounts = lib.attrNames mailTaxonomy.accounts;
  lieer = {
    enable = true;
    sync.enable = true;
    settings.ignore_tags = ["ai-classified"];
    settings.ignore_remote_labels = [];
  };
  withGmiLock = prog: account: body: ''
    exec 9>"${gmiLockFile account}"
    if ! flock -n 9; then
      echo "${prog}: ${account} repo locked by another gmi instance; skipping" >&2
      exit 0
    fi
    ${body}
  '';
  queryMap = maildir: tags: ''
    inbox=path:"${maildir}/mail/**" and tag:inbox
    unread=path:"${maildir}/mail/**" and tag:unread
    flagged=path:"${maildir}/mail/**" and tag:flagged
    recent=path:"${maildir}/mail/**" and date:2w..
    all=path:"${maildir}/mail/**"
    sent=path:"${maildir}/mail/**" and tag:sent
    drafts=path:"${maildir}/mail/**" and tag:draft
    spam=path:"${maildir}/mail/**" and tag:spam
    trash=path:"${maildir}/mail/**" and tag:trash
    ${lib.concatMapStringsSep "\n" (tag: "${tag}=path:\"${maildir}/mail/**\" and tag:${tag}") tags}
  '';
  emailClassifierModel = pkgs.fetchurl {
    url = "https://huggingface.co/distil-labs/distil-email-classifier/resolve/4a6502a92b1a67f8549bb892dd533617d25e589a/model.gguf";
    hash = "sha256-1lLLP+NKgZajrlMuY0zFAzf1mUV12O8DH9U4inP41rY=";
  };
  gmiLockFile = account: "${mailRoot}/${account}/.gmi.lock";
  # Lieer's partial pull updates local tags from remote label changes but leaves
  # state.lastmod stale, so the next push re-fetches metadata for every pulled
  # message. After a pull with no pending local changes, advance lastmod so the
  # following push only handles classifier changes. Local edits are pushed first.
  lieerMarkSynced = pkgs.writeShellApplication {
    name = "lieer-mark-synced";
    runtimeInputs = [pkgs.notmuch pkgs.jq pkgs.coreutils];
    text = ''
      account="''${1:?Usage: lieer-mark-synced ACCOUNT}"
      state="${mailRoot}/$account/.state.gmailieer.json"
      if [[ ! -f "$state" ]]; then
        echo "lieer-mark-synced: missing $state" >&2
        exit 1
      fi
      rev="$(notmuch --config=${notmuchConfig} count --lastmod '*' | cut -f3)"
      tmp="$(mktemp "${mailRoot}/$account/.state.gmailieer.json.XXXXXX")"
      trap 'rm -f "$tmp"' EXIT
      umask 077
      jq --argjson rev "$rev" '.lastmod = $rev' "$state" > "$tmp"
      mv "$tmp" "$state"
      trap - EXIT
    '';
  };
  pullAndClassify = account: ''
    gmi push
    gmi pull
    ${lib.getExe lieerMarkSynced} ${account}
    ${lib.getExe mailClassify} --account ${account} --apply-tags --quiet
    gmi push
  '';
  lieerSync = account:
    pkgs.writeShellApplication {
      name = "lieer-sync-${account}";
      runtimeInputs = [lieerPackage pkgs.notmuch pkgs.util-linux];
      text = withGmiLock "lieer-sync-${account}" account ''
        ${pullAndClassify account}
      '';
    };
  lieerAuth = pkgs.writeShellApplication {
    name = "lieer-auth";
    runtimeInputs = [pkgs.coreutils lieerPackage pkgs.notmuch pkgs.util-linux];
    text = ''
      account="''${1:-}"
      shift || true

      force=0
      if [[ "''${1:-}" == "--force" ]]; then
        force=1
        shift
      fi

      if (( $# > 0 )); then
        echo "Usage: lieer-auth {iiser|personal|all} [--force]" >&2
        exit 2
      fi

      case "$account" in
        iiser|personal) accounts=("$account") ;;
        all) accounts=(iiser personal) ;;
        *)
          echo "Usage: lieer-auth {iiser|personal|all} [--force]" >&2
          exit 2
          ;;
      esac

      client_file="${config.xdg.configHome}/lieer/oauth-client.json"
      if [[ ! -r "$client_file" ]]; then
        echo "OAuth client JSON is missing or unreadable: $client_file" >&2
        exit 1
      fi

      umask 077
      export NOTMUCH_CONFIG=${config.xdg.configHome}/notmuch/default/config
      notmuch new

      auth_pids=()
      for account in "''${accounts[@]}"; do
        case "$account" in
          iiser)
            echo "Authorize the IISER mailbox: ms22174@iisermohali.ac.in"
            auth_login_hint="ms22174@iisermohali.ac.in"
            auth_ports=(8080 8090)
            ;;
          personal)
            echo "Authorize the personal mailbox: kshitishkumarratha@gmail.com"
            auth_login_hint="kshitishkumarratha@gmail.com"
            auth_ports=(8081 8091)
            ;;
        esac

        (
          args=(
            --path "${mailRoot}/$account"
            --credentials "$client_file"
            --auth-host-port "''${auth_ports[@]}"
            --auth-login-hint "$auth_login_hint"
          )
          if (( force )); then
            args+=(--force)
          fi

          flock "${mailRoot}/$account/.gmi.lock" gmi auth "''${args[@]}"
        ) &
        auth_pids+=("$!")
      done

      auth_failed=0
      for auth_pid in "''${auth_pids[@]}"; do
        if ! wait "$auth_pid"; then
          auth_failed=1
        fi
      done

      if (( auth_failed )); then
        echo "One or more Gmail authorizations failed." >&2
        exit 1
      fi
    '';
  };
  mailClassifyPython = pkgs.python3.withPackages (ps: [
    ps.google-auth
    ps.requests
  ]);
  mailClassify = pkgs.writeShellApplication {
    name = "mail-classify";
    runtimeInputs = [mailClassifyPython pkgs.notmuch pkgs.coreutils pkgs.util-linux];
    text = ''
      exec ${mailClassifyPython}/bin/python3 ${./mail_classify.py} \
        --config ${./mail-taxonomy.json} \
        "$@"
    '';
  };
  mailRelabel = pkgs.writeShellApplication {
    name = "mail-relabel";
    runtimeInputs = [pkgs.python3 lieerPackage pkgs.notmuch pkgs.coreutils pkgs.util-linux];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./mail_relabel.py} \
        --config ${./mail-taxonomy.json} \
        --gmi ${lieerPackage}/bin/gmi \
        "$@"
    '';
  };
  emailToggle = pkgs.writeShellApplication {
    name = "email-toggle";
    runtimeInputs = [pkgs.systemd pkgs.curl];
    text = ''
      timers=(${lib.concatMapStringsSep " " (account: "lieer-${account}.timer") accounts} email-classify-backfill.timer)
      jobs=(${lib.concatMapStringsSep " " (account: "lieer-${account}.service") accounts} email-classify-backfill.service)
      clear_failed() {
        systemctl --user reset-failed "''${jobs[@]}" email-classifier.service email-classifier-gpu.service 2>/dev/null || true
      }
      wait_for_port_free() {
        for _ in $(seq 1 60); do
          if ! curl --silent --max-time 2 http://127.0.0.1:8013/health >/dev/null 2>&1; then
            return 0
          fi
          sleep 2
        done
        echo "port 8013 still busy after 2 minutes" >&2
        return 1
      }
      case "''${1:-toggle}" in
        off)
          systemctl --user stop "''${timers[@]}" "''${jobs[@]}" email-classifier.service email-classifier-gpu.service
          clear_failed
          ;;
        on)
          systemctl --user stop email-classifier.service email-classifier-gpu.service
          wait_for_port_free
          systemctl --user start email-classifier.service "''${timers[@]}"
          ;;
        full)
          systemctl --user stop email-classifier.service email-classifier-gpu.service
          wait_for_port_free
          systemctl --user start email-classifier-gpu.service "''${timers[@]}"
          systemctl --user --no-block start "''${jobs[@]}"
          echo "email fetching and classification: full speed (NVIDIA GPU, CPU service stopped)"
          ;;
        toggle)
          if systemctl --user is-active --quiet "''${timers[1]}"; then
            systemctl --user stop "''${timers[@]}" "''${jobs[@]}" email-classifier.service email-classifier-gpu.service
            clear_failed
            echo "email fetching and classification: off"
          else
            systemctl --user stop email-classifier-gpu.service
            systemctl --user restart email-classifier.service
            systemctl --user start "''${timers[@]}"
            echo "email fetching and classification: on"
          fi
          ;;
        *)
          echo "Usage: email-toggle [on|off|full|toggle]" >&2
          exit 2
          ;;
      esac
    '';
  };
  aercAccount = {
    account,
    address,
    maildir,
    passwordFile,
    queryMapFile,
    tags,
  }: {
    source = "notmuch://";
    maildir-account-path = maildir;
    query-map = queryMapFile;
    default = "inbox";
    folders-sort = ["inbox" "unread" "flagged" "recent"] ++ tags ++ ["all" "sent" "drafts" "spam" "trash"];
    from = "Kshitish Kumar Ratha <${address}>";
    outgoing = "smtps://${lib.strings.escapeURL address}@smtp.gmail.com:465";
    outgoing-cred-cmd = "${lib.getExe' pkgs.coreutils "cat"} ${passwordFile}";
    check-mail = "5m";
    check-mail-cmd = "${pkgs.systemd}/bin/systemctl --user --no-block start lieer-${account}.service";
    check-mail-timeout = "10m";
    cache-headers = true;
  };
  classifyBackfill = pkgs.writeShellApplication {
    name = "classify-backfill";
    runtimeInputs = [pkgs.gawk lieerPackage pkgs.notmuch pkgs.util-linux];
    text = ''
        minAvailKB=$((4 * 1024 * 1024))
        avail_kb="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
        if (( avail_kb < minAvailKB )); then
          echo "classify-backfill: only $((avail_kb / 1024)) MiB available, keeping 4 GiB buffer; skipping" >&2
          exit 0
        fi
      ${lib.concatMapStringsSep "\n" (account: ''
        (
        ${withGmiLock "classify-backfill" account ''
          cd "${mailRoot}/${account}"
          ${pullAndClassify account}
        ''}
        )'')
      accounts}
    '';
  };
  # Each entry pairs a stock bind line with its notmuch-label replacement.
  # Keeping them together (instead of two parallel lists) makes the
  # correspondence explicit and impossible to miscount.
  gmailTagBinds = [
    {
      pattern = "[messages]\n";
      replacement = "[messages]\nRd = :read<Enter>\n* = :modify-labels !flagged<Enter>\nl = :modify-labels<space>\n";
    }
    {
      pattern = "[view]\n";
      replacement = "[view]\n* = :modify-labels !flagged<Enter>\nl = :modify-labels<space>\n";
    }
    {
      pattern = "D = :delete<Enter>";
      replacement = "D = :modify-labels +trash -inbox<Enter>";
    }
    {
      pattern = "d = :choose -o y 'Really delete this message' delete-message<Enter>";
      replacement = "d = :modify-labels +trash -inbox<Enter>";
    }
    {
      pattern = "a = :archive flat<Enter>";
      replacement = "a = :modify-labels -inbox<Enter>";
    }
    {
      pattern = "A = :unmark -a<Enter>:mark -T<Enter>:archive flat<Enter>";
      replacement = "A = :unmark -a<Enter>:mark -T<Enter>:modify-labels -inbox<Enter>";
    }
    {
      pattern = "A = :archive flat<Enter>";
      replacement = "A = :modify-labels -inbox<Enter>";
    }
  ];
in {
  accounts.email.maildirBasePath = mailRoot;

  accounts.email.accounts = {
    iiser = {
      address = "ms22174@iisermohali.ac.in";
      userName = "ms22174@iisermohali.ac.in";
      realName = "Kshitish Kumar Ratha";
      primary = true;
      flavor = "gmail.com";
      maildir.path = "iiser";
      passwordCommand = [
        "${pkgs.coreutils}/bin/cat"
        config.sops.secrets."mail/app-passwords/google/iiser".path
      ];

      imap = {
        host = "imap.gmail.com";
        port = 993;
        tls.enable = true;
      };
      smtp = {
        host = "smtp.gmail.com";
        port = 465;
        tls.enable = true;
      };
      folders = {
        inbox = "INBOX";
        sent = null;
        drafts = "[Gmail]/Drafts";
        trash = "[Gmail]/Trash";
      };
      inherit lieer;
      notmuch.enable = true;
    };

    personal = {
      address = "kshitishkumarratha@gmail.com";
      userName = "kshitishkumarratha@gmail.com";
      realName = "Kshitish Kumar Ratha";
      flavor = "gmail.com";
      maildir.path = "personal";
      passwordCommand = [
        "${pkgs.coreutils}/bin/cat"
        config.sops.secrets."mail/app-passwords/google/personal".path
      ];

      imap = {
        host = "imap.gmail.com";
        port = 993;
        tls.enable = true;
      };
      smtp = {
        host = "smtp.gmail.com";
        port = 465;
        tls.enable = true;
      };
      folders = {
        inbox = "INBOX";
        sent = null;
        drafts = "[Gmail]/Drafts";
        trash = "[Gmail]/Trash";
      };
      inherit lieer;
      notmuch.enable = true;
    };
  };

  programs.notmuch = {
    enable = true;
    settings.new.tags = [];
  };

  services.lieer.enable = true;

  home.sessionVariables.NOTMUCH_CONFIG = "${config.xdg.configHome}/notmuch/default/config";

  home.packages = [lieerAuth lieerMarkSynced mailClassify mailRelabel emailToggle];

  home.activation.lieerMaildirs = lib.hm.dag.entryAfter ["writeBoundary"] ''
    mkdir -p \
      "${mailRoot}/iiser/mail/cur" \
      "${mailRoot}/iiser/mail/new" \
      "${mailRoot}/iiser/mail/tmp" \
      "${mailRoot}/personal/mail/cur" \
      "${mailRoot}/personal/mail/new" \
      "${mailRoot}/personal/mail/tmp"
  '';

  systemd.user.services = {
    lieer-iiser = {
      Unit.ConditionPathExists = lib.mkForce "${mailRoot}/iiser/.credentials.gmailieer.json";
      Service.ExecStart = lib.mkForce "${lib.getExe (lieerSync "iiser")}";
    };
    lieer-personal = {
      Unit.ConditionPathExists = lib.mkForce "${mailRoot}/personal/.credentials.gmailieer.json";
      Service.ExecStart = lib.mkForce "${lib.getExe (lieerSync "personal")}";
    };
  };

  systemd.user.services.email-classifier = {
    Unit.Description = "Local email classification model (CPU)";
    Service = {
      ExecStart = "${llamaPkgs.llama-cpp}/bin/llama-server --model ${emailClassifierModel} --host 127.0.0.1 --port 8013 --alias email-classifier --parallel 1 --ctx-size 8192 --batch-size 128 --n-gpu-layers 0";
      Restart = "on-failure";
      RestartSec = 3;
      TimeoutStopSec = "5min";
      Nice = 19;
      CPUQuota = "5%";
    };
    Install.WantedBy = ["default.target"];
  };

  systemd.user.services.email-classifier-gpu = {
    Unit.Description = "Local email classification model (NVIDIA GPU)";
    Service = {
      ExecStart = "${llamaCppGpu}/bin/llama-server --model ${emailClassifierModel} --host 127.0.0.1 --port 8013 --alias email-classifier --parallel 1 --ctx-size 8192 --batch-size 128 --n-gpu-layers 99";
      Environment = [
        "LD_LIBRARY_PATH=/usr/lib:/usr/lib64"
        "GGML_BACKEND_PATH=${llamaCppGpu}/bin/libggml-cuda.so"
      ];
      Restart = "on-failure";
      RestartSec = 3;
      Nice = 19;
      CPUQuota = "200%";
    };
  };

  systemd.user.services.email-classify-backfill = {
    Unit.Description = "Low-priority email classification backfill";
    Unit.ConditionACPower = true;
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe classifyBackfill;
      Nice = 19;
      CPUWeight = 10;
      IOSchedulingClass = "idle";
    };
  };

  systemd.user.timers.email-classify-backfill = {
    Unit.Description = "Low-priority email classification backfill";
    Timer = {
      OnCalendar = "*:0/10";
      RandomizedDelaySec = 120;
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };

  home.file."${config.xdg.configHome}/aerc/binds.conf" = {
    force = true;
    text =
      lib.replaceStrings
      (map (bind: bind.pattern) gmailTagBinds)
      (map (bind: bind.replacement) gmailTagBinds)
      (builtins.readFile "${config.programs.aerc.package}/share/aerc/binds.conf");
  };

  programs.aerc = {
    enable = true;
    extraAccounts = {
      "Gmail (IISER)" = aercAccount {
        account = "iiser";
        address = "ms22174@iisermohali.ac.in";
        maildir = "iiser";
        passwordFile = config.sops.secrets."mail/app-passwords/google/iiser".path;
        queryMapFile = "${config.xdg.configHome}/aerc/notmuch-iiser";
        tags = iiserTags;
      };
      "Gmail (Personal)" = aercAccount {
        account = "personal";
        address = "kshitishkumarratha@gmail.com";
        maildir = "personal";
        passwordFile = config.sops.secrets."mail/app-passwords/google/personal".path;
        queryMapFile = "${config.xdg.configHome}/aerc/notmuch-personal";
        tags = personalTags;
      };
    };
    extraConfig = {
      compose.editor = lib.getExe pkgs.neovim;
      general.unsafe-accounts-conf = true;
      viewer.pager = "${lib.getExe pkgs.bat} --paging=always --pager=builtin --style=plain --color=always --strip-ansi=never";
      filters = {
        ".headers" = "colorize";
        "message/delivery-status" = "colorize";
        "message/rfc822" = "colorize";
        "text/calendar" = "calendar";
        "text/html" = "! html";
        "text/plain" = "colorize";
      };
    };
    stylesets."catppuccin-mocha" = lib.mkForce ''
      *.default=true
      *.normal=true

      default.fg=#cdd6f4
      default.bg=#1e1e2e

      title.fg=#89b4fa
      title.bg=#1e1e2e
      title.bold=true

      error.fg=#f38ba8
      warning.fg=#fab387
      success.fg=#a6e3a1

      tab.fg=#a6adc8
      tab.bg=#313244
      tab.selected.fg=#1e1e2e
      tab.selected.bg=#89b4fa
      tab.selected.bold=true

      border.fg=#585b70
      border.bold=true

      msglist_default.fg=#cdd6f4
      msglist_default.bg=#1e1e2e
      msglist_read.fg=#bac2de
      msglist_unread.fg=#f5c2e7
      msglist_unread.bold=true
      msglist_deleted.fg=#f38ba8
      msglist_flagged.fg=#f9e2af
      msglist_flagged.bold=true
      msglist_marked.fg=#1e1e2e
      msglist_marked.bg=#94e2d5
      msglist_result.fg=#89b4fa
      msglist_result.bold=true
      msglist_*.selected.fg=#1e1e2e
      msglist_*.selected.bg=#89b4fa
      msglist_*.selected.bold=true

      dirlist_default.fg=#cdd6f4
      dirlist_default.bg=#1e1e2e
      dirlist_unread.fg=#94e2d5
      dirlist_*.selected.fg=#1e1e2e
      dirlist_*.selected.bg=#94e2d5
      dirlist_*.selected.bold=true

      statusline_default.fg=#cdd6f4
      statusline_default.bg=#313244
      statusline_error.fg=#f38ba8
      statusline_warning.fg=#fab387
      statusline_success.fg=#a6e3a1
      statusline_error.bold=true
      statusline_success.bold=true

      selector_focused.fg=#cdd6f4
      selector_focused.bg=#45475a
      completion_default.fg=#cdd6f4
      completion_default.bg=#313244
      completion_default.selected.fg=#1e1e2e
      completion_default.selected.bg=#cba6f7

      part_switcher.fg=#cdd6f4
      part_switcher.bg=#313244
      part_switcher.selected.fg=#1e1e2e
      part_switcher.selected.bg=#cba6f7
      part_switcher.selected.bold=true
      part_filename.fg=#f9e2af
      part_filename.bg=#313244
      part_filename.selected.fg=#1e1e2e
      part_filename.selected.bg=#cba6f7
      part_mimetype.fg=#89b4fa
      part_mimetype.bg=#313244
      part_mimetype.selected.fg=#1e1e2e
      part_mimetype.selected.bg=#cba6f7

      [viewer]
      url.fg=#89b4fa
      url.underline=true
      header.fg=#89b4fa
      header.bold=true
      signature.fg=#9399b2
      signature.dim=true
      diff_meta.fg=#cba6f7
      diff_meta.bold=true
      diff_chunk.fg=#89b4fa
      diff_chunk_func.fg=#89b4fa
      diff_chunk_func.bold=true
      diff_add.fg=#a6e3a1
      diff_del.fg=#f38ba8
      diff_whitespace.bg=#f38ba8
      quote_*.fg=#6c7086
      quote_1.fg=#9399b2
    '';
  };

  xdg.configFile = {
    "aerc/notmuch-iiser".text = queryMap "iiser" iiserTags;
    "aerc/notmuch-personal".text = queryMap "personal" personalTags;
  };
}
