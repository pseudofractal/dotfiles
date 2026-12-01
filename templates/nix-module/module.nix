{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.{{module}};
in {
  options.{{module}} = {
    enable = lib.mkEnableOption "{{title}}";
    package = lib.mkPackageOption pkgs "hello" {};
  };

  config = lib.mkIf cfg.enable {
    home.packages = [cfg.package];
  };
}
