{pkgs, ...}: let
  lockedFonts = pkgs.callPackage ../../tools/locked-fonts {};
in {
  home.packages = with pkgs; [
    lockedFonts
    maple-mono.NF-CN
  ];
  fonts.fontconfig.enable = true;
}
