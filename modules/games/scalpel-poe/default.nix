{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.aspects.games.scalpel-poe;
in
{
  options.aspects.games.scalpel-poe.enable = lib.mkEnableOption "Scalpel (Path of Exile overlay)";

  config = lib.mkIf cfg.enable {
    aspects.base.backup.excludePaths = [ "/home/jocelyn/.config/scalpel" ];

    aspects.base.persistence.homePaths = [
      ".config/scalpel"
    ];

    home-manager.users.jocelyn = _: {
      home.packages = [ pkgs.scalpel-poe ];
    };
  };
}
