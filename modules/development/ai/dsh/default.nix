{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.aspects.development.ai.dsh;

  mcpServers = config.home-manager.users.jocelyn.programs.mcp.servers;

  isFileRef = value: lib.isAttrs value && value ? file;

  serverEnabled = server: (server.enabled or null) != false && !(server.disabled or false);

  enabledServers = lib.filterAttrs (_: serverEnabled) mcpServers;

  literalEnv = server: lib.filterAttrs (_: value: !isFileRef value) (server.env or { });

  envWrapper =
    name: server:
    pkgs.writeShellScript "dsh-mcp-${name}-env" ''
      ${lib.concatStrings (
        lib.mapAttrsToList (
          var: value:
          lib.optionalString (isFileRef value) ''
            export ${var}="$(cat ${lib.escapeShellArg value.file})"
          ''
        ) (server.env or { })
      )}
      exec ${lib.escapeShellArgs ([ server.command ] ++ (server.args or [ ]))}
    '';

  mcpRow =
    name: server:
    let
      wrapped = (server.env or { }) != literalEnv server;
      serverConfig =
        if server.url != null then
          {
            serverName = name;
            transport = "streamable-http";
            inherit (server) url;
          }
          // lib.optionalAttrs (server.headers != { }) { inherit (server) headers; }
        else
          {
            serverName = name;
            transport = "stdio";
            command = if wrapped then envWrapper name server else server.command;
            args = if wrapped then [ ] else server.args;
          }
          // lib.optionalAttrs (literalEnv server != { }) { env = literalEnv server; };
    in
    {
      id = "mcp-${name}";
      name = "@deepseek-ai/dsh-mcp-client";
      config = serverConfig;
    };

  mcpRows = lib.mapAttrsToList mcpRow enabledServers;

  mcpPatch = [
    { insert = mcpRows; }
  ];
in
{
  options.aspects.development.ai.dsh.enable = lib.mkEnableOption "dsh";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (name: builtins.match "[A-Za-z0-9_-]{1,32}" name != null) (
          lib.attrNames enabledServers
        );
        message = "aspects.development.ai.dsh: programs.mcp.servers names must match [A-Za-z0-9_-]{1,32} (DSH serverName rule)";
      }
    ];

    aspects.base.backup.excludePaths = [
      "/home/jocelyn/.dsh"
      "/home/jocelyn/.dsh-tui"
    ];

    aspects.base.persistence.homePaths = [
      ".dsh"
      ".dsh-tui"
    ];

    home-manager.users.jocelyn = _: {
      home.packages = with pkgs; [
        deepseek-harness
      ];

      home.file.".dsh/cordis.patch.yml" = lib.mkIf (mcpRows != [ ]) {
        source = (pkgs.formats.yaml { }).generate "dsh-cordis.patch.yml" mcpPatch;
      };
    };
  };
}
