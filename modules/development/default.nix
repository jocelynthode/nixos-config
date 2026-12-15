{ inputs, ... }:
{
  flake.nixosModules.developmentModule =
    {
      config,
      lib,
      ...
    }:
    {
      imports = [
        (inputs.import-tree.match "^/[^/]+/default\\.nix$" ./.)
      ];

      options.aspects.development.enable = lib.mkEnableOption "development";

      config = lib.mkIf config.aspects.development.enable {
        aspects = {
          development = {
            android.enable = lib.mkDefault true;
            containers.enable = lib.mkDefault true;
            libvirt.enable = lib.mkDefault true;
            ai = {
              mcp.enable = lib.mkDefault true;
              nono.enable = lib.mkDefault true;
              claude.enable = lib.mkDefault false;
              dsh.enable = lib.mkDefault false;
              gemini.enable = lib.mkDefault true;
              ollama.enable = lib.mkDefault false;
              opencode.enable = lib.mkDefault false;
              pi.enable = lib.mkDefault true;
            };
            qmk.enable = lib.mkDefault true;
            rust.enable = lib.mkDefault true;
          };
        };
      };
    };
}
