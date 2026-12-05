{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.aspects.games.little-genius.enable =
    lib.mkEnableOption "Little Genius (Soulframe companion)";

  config = lib.mkIf config.aspects.games.little-genius.enable {
    # Inventory cache and the localStorage holding the user's marks and builds.
    aspects.base.persistence.homePaths = [
      ".config/org.avakot.littlegenius"
      ".local/share/Avakot.org/littleGenius"
      ".local/share/org.avakot.littlegenius"
    ];

    home-manager.users.jocelyn = _: {
      home.packages = with pkgs; [ little-genius ];
    };
  };
}
