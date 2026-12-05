{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.aspects.programs.logseq.enable = lib.mkEnableOption "logseq";

  config = lib.mkIf config.aspects.programs.logseq.enable {
    aspects.base.backup.excludePaths = [ "/home/jocelyn/.config/Logseq" ];

    environment.systemPackages = with pkgs; [
      logseq
    ];

    aspects.base.persistence.homePaths = [
      ".config/Logseq"
      ".local/share/logseq"
      ".logseq"
    ];
  };
}
