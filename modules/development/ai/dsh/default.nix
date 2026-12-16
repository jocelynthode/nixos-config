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

  approvalDir = "/home/jocelyn/.config/nono/approval-ui";

  nonoApprovalPatch = (pkgs.formats.yaml { }).generate "dsh-nono-approval.patch.yml" [
    {
      id = "dsh-tui-webserver";
      config = {
        host = "127.0.0.1";
        port = 17321;
      };
    }
    {
      insert = [
        {
          id = "nono-approval-bridge";
          name = "${pkgs.dsh-tui-nono-approval}/share/dsh-tui-nono-approval/index.js";
          config = {
            socketPath = "${approvalDir}/tui.sock";
          };
        }
      ];
    }
  ];

  nonoDsh = pkgs.writeShellApplication {
    name = "nono-dsh";
    runtimeInputs = with pkgs; [ coreutils ];
    text = ''
      approval_dir="${approvalDir}"
      webhook_socket="$approval_dir/webhook.sock"
      ui_socket="$approval_dir/tui.sock"
      log_file="$approval_dir/bridge.log"

      mkdir -p "$approval_dir"
      chmod 700 "$approval_dir"

      ${pkgs.nono-approval-bridge}/bin/nono-approval-bridge \
        --webhook-socket "$webhook_socket" \
        --ui-socket "$ui_socket" \
        --log-file "$log_file" &
      bridge_pid=$!
      bridge_ready=0

      cleanup() {
        status=$?
        trap - EXIT INT TERM HUP
        kill "$bridge_pid" 2>/dev/null || true
        wait "$bridge_pid" 2>/dev/null || true
        if [ "$bridge_ready" -eq 1 ]; then
          rm -f "$webhook_socket" "$ui_socket"
        fi
        exit "$status"
      }
      trap cleanup EXIT INT TERM HUP

      for _ in $(seq 1 60); do
        if ! kill -0 "$bridge_pid" 2>/dev/null; then
          echo "nono-dsh: approval bridge failed to start; see $log_file" >&2
          exit 1
        fi
        if [ -S "$webhook_socket" ] && [ -S "$ui_socket" ]; then
          bridge_ready=1
          break
        fi
        sleep 0.05
      done

      if [ "$bridge_ready" -ne 1 ]; then
        echo "nono-dsh: approval bridge sockets not ready; see $log_file" >&2
        exit 1
      fi

      nono_args=()
      dsh_args=()
      seen_separator=0
      for arg in "$@"; do
        if [ "$seen_separator" -eq 0 ] && [ "$arg" = "--" ]; then
          seen_separator=1
        elif [ "$seen_separator" -eq 0 ]; then
          nono_args+=("$arg")
        else
          dsh_args+=("$arg")
        fi
      done

      ${pkgs.nono}/bin/nono run \
        --silent \
        --profile dsh \
        --allow-cwd \
        --no-approval-view \
        "''${nono_args[@]}" \
        -- \
        ${pkgs.deepseek-harness}/bin/dsh tui \
        --patch ${nonoApprovalPatch} \
        "''${dsh_args[@]}"
    '';
  };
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
      home.packages = [
        pkgs.deepseek-harness
        nonoDsh
      ];

      home.file.".dsh/cordis.patch.yml" = lib.mkIf (mcpRows != [ ]) {
        source = (pkgs.formats.yaml { }).generate "dsh-cordis.patch.yml" mcpPatch;
      };
    };
  };
}
