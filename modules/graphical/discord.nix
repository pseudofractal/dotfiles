{
  config,
  lib,
  pkgs,
  ...
}: let
  discordPackage = config.dotfiles.graphical.nixgl.maybeWrap {
    package = pkgs.discord;
    bin = "discord";
  };
in {
  programs.discord = {
    enable = true;
    package = discordPackage;
    settings.SKIP_HOST_UPDATE = true;
  };

  xdg.dataFile = {
    "applications/discord.desktop".text = ''
      [Desktop Entry]
      Name=Discord
      GenericName=Instant Messenger
      Comment=All-in-one voice and text chat
      Exec=${lib.getExe' discordPackage "discord"}
      Icon=discord
      Terminal=false
      Type=Application
      Categories=Network;Chat;
      Keywords=discord;chat;voice;
      MimeType=x-scheme-handler/discord;
      StartupNotify=true
      StartupWMClass=discord
    '';
  };
}
