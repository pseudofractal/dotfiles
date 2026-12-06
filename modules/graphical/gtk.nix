{
  config,
  pkgs,
  ...
}: let
  themePackage = pkgs.magnetic-catppuccin-gtk.override {
    accent = ["teal"];
    shade = "dark";
  };
in {
  gtk = {
    enable = true;
    colorScheme = "dark";
    theme = {
      name = "Catppuccin-GTK-Teal-Dark";
      package = themePackage;
    };
    gtk4.theme = config.gtk.theme;
    # Replace legacy adw-colors CSS overrides so magnetic-catppuccin-gtk controls GTK3 colors.
    gtk3.extraCss = "/* Managed by Home Manager */\n";
  };
}
