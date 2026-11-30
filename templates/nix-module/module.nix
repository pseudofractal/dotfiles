{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.{{name}};
in {
  options.{{name}} = {
    enable = lib.mkEnableOption "{{title}}";
    package = lib.mkPackageOption pkgs "hello" {};
  };

  config = lib.mkIf cfg.enable {
    home.packages = [cfg.package];
  };
}
