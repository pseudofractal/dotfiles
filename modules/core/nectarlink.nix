{
  inputs,
  isAndroid,
  lib,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;
  nectarlink-nightly = inputs.self.packages.${system}.nectarlink-nightly;
  # Upstream's nightly package, unmodified, so the binary cache serves it.
  nectarlink = inputs.nectarlink.packages.${system}.default;
in {
  config = lib.mkIf (!isAndroid) {
    home.packages =
      [nectarlink nectarlink-nightly]
      ++ (with pkgs; [
        # Runtime helpers the Linux build looks for. FUSE comes from the host:
        # Arch's setuid /usr/bin/fusermount3 must not be shadowed by Nix's copy.
        wl-clipboard
        xclip
        xdg-utils
      ]);

    home.activation.updateNectarlinkApk = lib.hm.dag.entryAfter ["writeBoundary"] ''
      nectarlink_nightly="${nectarlink-nightly}/bin/nectarlink-nightly"
      nectarlink_repo="${inputs.self.outPath}"
      nectarlink_systemctl="${pkgs.systemd}/bin/systemctl"
      nectarlink_uid="$("${pkgs.coreutils}/bin/id" -u)"
      nectarlink_service_state=unknown
      if [ -x "$nectarlink_systemctl" ]; then
        nectarlink_service_state=$(env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$nectarlink_uid}" \
          "$nectarlink_systemctl" --user show nectarlink.service --property=ActiveState --value 2>/dev/null) ||
          nectarlink_service_state=unknown
      fi

      nectarlink_queue=true
      if [[ -v DRY_RUN ]]; then
        echo "info: dry run; skipping the NectarLink APK queue"
        nectarlink_queue=false
      elif [[ -n "''${NECTARLINK_DEFER_APK_QUEUE:-}" ]]; then
        # rebuild restarts nectarlink.service after switching, then queues the
        # APK itself so the restart does not interrupt an in-flight transfer.
        nectarlink_queue=false
      elif [ "$nectarlink_service_state" != active ]; then
        if [ "$nectarlink_service_state" = unknown ]; then
          echo "warning: can't query the NectarLink service; trying the APK queue anyway"
        else
          echo "info: NectarLink service is $nectarlink_service_state; skipping the APK queue"
          nectarlink_queue=false
        fi
      fi

      if [ "$nectarlink_queue" = true ]; then
        if "$nectarlink_nightly" send --repo "$nectarlink_repo" --pending; then
          :
        else
          nectarlink_status=$?
          if [ "$nectarlink_status" -eq 4 ]; then
            echo "info: NectarLink APK queue is deferred; will retry on the next rebuild"
          else
            echo "warning: failed to queue the NectarLink APK; will retry on the next rebuild"
          fi
        fi
      fi
    '';

    # Start in the tray at login. Disable with:
    #   systemctl --user disable --now nectarlink.service
    systemd.user.services.nectarlink = {
      Unit = {
        Description = "NectarLink phone connection";
        After = ["graphical-session.target"];
        PartOf = ["graphical-session.target"];
      };
      Service = {
        ExecStart = "${nectarlink}/bin/nectarlink-desktop --minimized";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = ["graphical-session.target"];
    };
  };
}
