# SN Studio, and the timer that copies Drive's StarNote folder to ~/StarNote every 2 minutes.
# The `starnote` rclone remote is made once by hand (the app's Linux guide shows how); its token
# stays in ~/.config/rclone/rclone.conf, which rclone rewrites when the token refreshes.
{
  config,
  inputs,
  pkgs,
  ...
}: {
  imports = [inputs.sn-studio.homeManagerModules.default];

  programs.sn-studio = {
    enable = true;
    package = config.dotfiles.graphical.nixgl.maybeWrap {
      package = inputs.sn-studio.packages.${pkgs.stdenv.hostPlatform.system}.default;
      bin = "sn-studio";
    };
    sync.enable = true;
  };
}
