{
  config,
  lib,
  ...
}: let
  cfg = config.{{name}};
in {
  options.{{name}} = {
    enable = lib.mkEnableOption "{{title}}";
  };

  config = lib.mkIf cfg.enable {
  };
}
