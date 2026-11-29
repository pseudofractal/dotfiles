{
  config,
  pkgs,
  ...
}: {
  home.packages = [
    (config.dotfiles.graphical.nixgl.maybeWrap {
      package = pkgs.freecad;
      bin = "freecad";
    })
    (config.dotfiles.graphical.nixgl.maybeWrap {
      # 2026.11-RC1-unstable-2026-11-25 segfaults (-11) in 149/2779 headless
      # Mesa llvmpipe EGL preview/SVG CTest cases inside the Nix sandbox.
      package = pkgs.openscad-unstable.overrideAttrs {doCheck = false;};
      bin = "openscad";
    })
    (config.dotfiles.graphical.nixgl.maybeWrap {
      package = pkgs.solvespace;
      bin = "solvespace";
    })
  ];
}
