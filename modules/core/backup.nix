{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.dotfiles.backup;

  expandHome = path:
    if path == "~"
    then config.home.homeDirectory
    else if lib.hasPrefix "~/" path
    then "${config.home.homeDirectory}/${lib.removePrefix "~/" path}"
    else path;

  mkRcloneArgs = opts:
    [
      "${pkgs.rclone}/bin/rclone"
      "sync"
      (expandHome opts.sourcePath)
      "gdrive:${cfg.baseFolder}/${opts.drivePath}"
      "--config"
      config.sops.secrets.rclone_config.path
      "--fast-list"
      "--stats"
      "30s"
      "--log-level"
      "INFO"
    ]
    ++ lib.optionals opts.incremental [
      "--update"
      "--checksum"
    ];
in {
  options.dotfiles.backup = {
    enable = lib.mkEnableOption "rclone backup service";

    baseFolder = lib.mkOption {
      type = lib.types.str;
      description = "Base folder on Google Drive for all backups";
      example = "Backups";
    };

    entries = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          sourcePath = lib.mkOption {
            type = lib.types.str;
            description = "Local folder/file path to back up";
          };

          preSync = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Optional command (usually a script path) to prepare the source before syncing";
          };

          drivePath = lib.mkOption {
            type = lib.types.str;
            description = "Path inside base folder on Google Drive";
          };

          incremental = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Only upload changed files (--update --checksum)";
          };

          schedule = lib.mkOption {
            type = lib.types.str;
            description = "systemd OnCalendar expression";
            example = "*-*-* 02:00:00";
          };
        };
      });
      default = {};
      description = "Backup entries";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.rclone_config = {};

    systemd.user.services =
      lib.mapAttrs' (
        name: opts:
          lib.nameValuePair "rclone-backup-${name}" {
            Unit = {
              Description = "Rclone backup: ${name}";
              After = ["network-online.target"];
              Wants = ["network-online.target"];
            };
            Service = {
              Type = "oneshot";
              ExecStart = lib.hm.strings.escapeSystemdExecArgs (mkRcloneArgs opts);
            }
            // lib.optionalAttrs (opts.preSync != null) {
              ExecStartPre = opts.preSync;
            };
          }
      )
      cfg.entries;

    systemd.user.timers =
      lib.mapAttrs' (
        name: opts:
          lib.nameValuePair "rclone-backup-${name}" {
            Unit.Description = "Rclone backup timer: ${name}";
            Timer = {
              OnCalendar = opts.schedule;
              Persistent = true;
              RandomizedDelaySec = "5min";
            };
            Install.WantedBy = ["timers.target"];
          }
      )
      cfg.entries;

    programs.fish.functions =
      lib.mapAttrs' (
        name: opts:
          lib.nameValuePair "backup-${name}" {
            body = ''
              ${lib.optionalString (opts.preSync != null) ''
              printf '%sSnapshotting: %s%s\n' "$(set_color cyan)" ${lib.escapeShellArg name} "$(set_color normal)"
              ${opts.preSync}
              or begin
                printf '%sSnapshot failed: %s%s\n' "$(set_color red)" ${lib.escapeShellArg name} "$(set_color normal)" >&2
                return 1
              end
              ''}printf '%sStarting backup: %s%s\n' "$(set_color cyan)" ${lib.escapeShellArg name} "$(set_color normal)"
              ${lib.escapeShellArgs (mkRcloneArgs opts)}
              or begin
                printf '%sBackup failed: %s%s\n' "$(set_color red)" ${lib.escapeShellArg name} "$(set_color normal)" >&2
                return 1
              end
              printf '%sBackup complete: %s%s\n' "$(set_color green)" ${lib.escapeShellArg name} "$(set_color normal)"
            '';
            description = "Manually trigger rclone backup for ${name}";
          }
      )
      cfg.entries;
  };
}
