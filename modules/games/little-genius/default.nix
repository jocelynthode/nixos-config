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
    # Upstream's postinst grants cap_sys_ptrace with setcap, which a store path
    # cannot carry. The wrapped binary, not bin/lg-linux-compat: file capabilities
    # do not survive the env wrapper's exec.
    security.wrappers.lg-linux-compat = {
      source = "${pkgs.little-genius}/bin/.lg-linux-compat-wrapped";
      capabilities = "cap_sys_ptrace+ep";
      owner = "root";
      group = "root";
    };

    # Inventory cache and the localStorage holding the user's marks and builds.
    aspects.base.persistence.homePaths = [
      ".config/org.avakot.littlegenius"
      ".local/share/Avakot.org/littleGenius"
      ".local/share/org.avakot.littlegenius"
    ];

    home-manager.users.jocelyn = _: {
      # Otherwise the app spawns the uncapped helper next to its own binary.
      home.sessionVariables.LITTLE_GENIUS_HELPER = "/run/wrappers/bin/lg-linux-compat";

      home.packages = with pkgs; [ little-genius ];
    };
  };
}
