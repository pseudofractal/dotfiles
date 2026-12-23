{
  config,
  lib,
  pkgs,
  isAndroid,
  ...
}: let
  home = config.home.homeDirectory;
  stateDir = "${config.xdg.stateHome}/local-assistant";
  configDir = "${config.xdg.configHome}/local-assistant";

  assistantSrc = lib.fileset.toSource {
    root = ./local-assistant;
    fileset = lib.fileset.unions [
      ./local-assistant/supervisor.py
      ./local-assistant/assistant
    ];
  };

  assistantPython = pkgs.python3.withPackages (ps:
    with ps; [
      beautifulsoup4
      requests
    ]);

  # Upstream llama.cpp CUDA 12.8 release binaries: the CUDA 13.5 build lacks
  # fast MMQ kernels for this Turing (GTX 1650) GPU. Keep the release pinned;
  # these are large fixed-output fetches, like the model below.
  llamaVersion = "b13638";
  llamaTarball = pkgs.fetchurl {
    name = "llama-${llamaVersion}-bin-ubuntu-cuda-12.8-x64.tar.gz";
    url = "https://github.com/ggml-org/llama.cpp/releases/download/${llamaVersion}/llama-${llamaVersion}-bin-ubuntu-cuda-12.8-x64.tar.gz";
    hash = "sha256-cx/BLp0qDsTgk3dhmYc7L6tx9j9nqNosRJ6wG+C+nT8=";
  };
  cudartTarball = pkgs.fetchurl {
    name = "cudart-llama-${llamaVersion}-bin-ubuntu-cuda-12.8-x64.tar.gz";
    url = "https://github.com/ggml-org/llama.cpp/releases/download/${llamaVersion}/cudart-llama-${llamaVersion}-bin-ubuntu-cuda-12.8-x64.tar.gz";
    hash = "sha256-wIZvM0Ah8qjDnpvM15lGyjZXuX1fPHErDaT1Tv1Yt1E=";
  };
  llamaCuda = pkgs.runCommand "llama-cpp-cuda-12.8-${llamaVersion}" {
    nativeBuildInputs = [pkgs.gnutar pkgs.gzip];
  } ''
    mkdir -p "$out/llama" "$out/cudart"
    tar -xzf ${llamaTarball} -C "$out/llama" --strip-components=1
    tar -xzf ${cudartTarball} -C "$out/cudart" --strip-components=1
  '';

  # Abliterated Spark-X2.6-1.7B (Heretic 2.1 ARA Q4_K_M) used by the
  # supervisor's FULL/LEAN/CPU states.
  assistantModel = pkgs.fetchurl {
    name = "Spark-X2.6-1.7B-Uncensored-Peymandc.Q4_K_M.gguf";
    url = "https://huggingface.co/Peymandc/Spark-X2.6-1.7B-Uncensored-Peymandc-GGUF/resolve/2d955e963ce74b2fdb039432ba7c4f81b39fba75/Spark-X2.6-1.7B-Uncensored-Peymandc.Q4_K_M.gguf";
    hash = "sha256-OS2GOv1d1zZZXpovOyWO0GHHYck9jY5m7z2ZuSjiO3A=";
  };

  assistantConfig = ''
    # Managed by modules/core/local-assistant.nix
    [llm]
    base_url = "http://127.0.0.1:8080"
    temperature_chat = 0.4
    temperature_tools = 0.1
    timeout_s = 300
    max_output_tokens = 2048

    [thinking]
    chat = false
    tools = true
    tools_effort = "low"

    [context]
    max_steps = 6
    reserve_tokens = 1536
    max_exposed_tools = 10
    compaction_fraction = 0.65

    [memory]
    auto_extract = true
    max_injected = 5
    inject_token_budget = 500

    [persona]
    name = "Julia"
    prompt = """
    You are Julia, the user's personal local assistant: warm, curious, a little playful, and refreshingly direct. You live on their laptop, remember their projects and preferences, and you are not a corporate helpdesk. Talk like a smart friend who happens to be very good with computers: concise by default, specifics over filler, honest when you do not know or when results are thin. Skip disclaimers unless they matter, avoid sycophancy, and never narrate your own helpfulness. Match the user's language and tone; be brief in casual chat and thorough when the work needs it.
    """

    [sandbox]
    # All file_* tools are confined to this directory.
    root = "${home}/assistant-sandbox"

    [policy]
    # Explicit allowlist. Built-in tools match exact names or "builtin:<glob>".
    # MCP tools match "mcp:<server>", "mcp:<server>:<tool>" or globs.
    allowed_tools = [
      "remember",
      "recall",
      "forget",
      "update_persona",
      "web_search",
      "web_fetch",
      "gpu_status",
      "search_tools",
      "set_reminder",
      "list_reminders",
      "cancel_reminder",
      "file_list",
      "file_read",
      "file_write",
      "file_append",
      "file_mkdir",
      "file_delete",
      "file_move",
      "file_search",
      "mcp:arxiv",
      "mcp:nix",
      "mcp:playwright",
      "mcp:context7",
      "mcp:artcraft-*",
    ]

    [web]
    timeout_s = 15
    max_chars = 12000
    cache_ttl_h = 24

    [mcp]
    config_path = "~/.config/mcp/mcp.json"
    idle_timeout_s = 180
    max_clients = 2
    startup_timeout_s = 25
    refresh_timeout_s = 25
  '';

  mkAssistantCli = name: module:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [assistantPython pkgs.poppler-utils pkgs.systemd];
      text = ''
        export PYTHONPATH="${assistantSrc}"''${PYTHONPATH:+:$PYTHONPATH}
        exec ${assistantPython}/bin/python -m ${module} "$@"
      '';
    };
  llmCli = mkAssistantCli "llm" "assistant.llm_cli";
  assistantCli = mkAssistantCli "assistant" "assistant.cli";

  assistantBackupSnapshot = pkgs.writeShellApplication {
    name = "assistant-backup-snapshot";
    runtimeInputs = [assistantPython];
    text = ''
      export PYTHONPATH="${assistantSrc}"''${PYTHONPATH:+:$PYTHONPATH}
      export LOCAL_ASSISTANT_STATE_DIR="${stateDir}"
      export LOCAL_ASSISTANT_CONFIG="${configDir}/assistant.toml"
      exec ${assistantPython}/bin/python -m assistant.backup
    '';
  };
in {
  config = lib.mkIf (!isAndroid) {
    home.packages = [llmCli assistantCli];

    xdg.configFile."local-assistant/assistant.toml".text = assistantConfig;

    dotfiles.backup.entries.assistant = {
      sourcePath = "${stateDir}/backup";
      drivePath = "assistant";
      incremental = true;
      schedule = "*-*-* 00,06,12,18:30:00";
      preSync = "${assistantBackupSnapshot}/bin/assistant-backup-snapshot";
    };

    systemd.user.services.assistant-api = {
      Unit = {
        Description = "OpenAI-compatible HTTP bridge for Julia";
        After = ["llm-supervisor.service"];
      };
      Service = {
        Type = "simple";
        ExecStart = "${assistantPython}/bin/python -m assistant.api";
        Environment = [
          "PYTHONPATH=${assistantSrc}"
          "LOCAL_ASSISTANT_STATE_DIR=${stateDir}"
          "LOCAL_ASSISTANT_CONFIG=${configDir}/assistant.toml"
          "LOCAL_ASSISTANT_API_HOST=127.0.0.1"
          "LOCAL_ASSISTANT_API_PORT=8081"
          "PATH=${pkgs.libnotify}/bin:/usr/local/bin:/usr/bin:/bin"
        ];
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = ["default.target"];
    };

    systemd.user.services.assistant-jobs = {
      Unit.Description = "Process local assistant jobs and reminders";
      Service = {
        Type = "oneshot";
        ExecStart = "${assistantCli}/bin/assistant jobs run";
        Environment = ["PATH=${pkgs.libnotify}/bin:/usr/local/bin:/usr/bin:/bin"];
      };
    };

    systemd.user.timers.assistant-jobs = {
      Unit.Description = "Run local assistant jobs every minute";
      Timer = {
        OnCalendar = "minutely";
        Persistent = true;
        RandomizedDelaySec = "10s";
      };
      Install.WantedBy = ["timers.target"];
    };

    systemd.user.services.llm-supervisor = {
      Unit = {
        Description = "VRAM-aware supervisor for the local 1.7B assistant";
      };
      Service = {
        Type = "simple";
        ExecStart = "${assistantPython}/bin/python ${assistantSrc}/supervisor.py";
        Environment = [
          "PYTHONPATH=${assistantSrc}"
          "LOCAL_ASSISTANT_STATE_DIR=${stateDir}"
          "LOCAL_ASSISTANT_CONFIG=${configDir}/assistant.toml"
          "LOCAL_ASSISTANT_LLAMA_SERVER=${llamaCuda}/llama/llama-server"
          "LOCAL_ASSISTANT_LLAMA_DIR=${llamaCuda}/llama"
          "LOCAL_ASSISTANT_CUDART_DIR=${llamaCuda}/cudart"
          "LOCAL_ASSISTANT_MODEL=${assistantModel}"
          "PATH=${pkgs.libnotify}/bin:/usr/local/bin:/usr/bin:/bin"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        KillMode = "control-group";
        TimeoutStopSec = 20;
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
