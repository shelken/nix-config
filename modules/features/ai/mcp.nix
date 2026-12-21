{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      servers = config.programs.mcp.servers;
      jsonFormat = pkgs.formats.json { };

      piServers = lib.mapAttrs (
        _: server:
        lib.hm.mcp.transformMcpServer {
          inherit server;
          exclude = [ "enabled" ];
        }
      ) servers;

      ompServers = lib.mapAttrs (
        _: server:
        lib.hm.mcp.transformMcpServer {
          inherit server;
          extraTransforms = [ lib.hm.mcp.addType ];
          exclude = [
            "description"
            "enabled"
          ];
        }
      ) servers;
    in
    {
      config = lib.mkIf (servers != { }) {
        programs.mcp.enable = true;

        home.file = {
          ".pi/agent/mcp.json" = {
            source = jsonFormat.generate "pi-mcp.json" {
              "$schema" = "https://pi.dev/schemas/mcp.schema.json";
              mcpServers = piServers;
            };
            force = true;
          };
          ".omp/agent/mcp.json" = {
            source = jsonFormat.generate "omp-mcp.json" {
              "$schema" =
                "https://raw.githubusercontent.com/can1357/oh-my-pi/main/packages/coding-agent/src/config/mcp-schema.json";
              mcpServers = ompServers;
            };
            force = true;
          };
        };
      };
    };

  flake.modules.homeManager.ai-apps =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      servers = config.programs.mcp.servers;
      jsonFormat = pkgs.formats.json { };

      extractEnvVars =
        headers:
        lib.unique (
          lib.concatMap (
            val:
            lib.concatMap (part: if builtins.isList part then part else [ ]) (
              builtins.split "\\$\\{([A-Za-z_][A-Za-z0-9_]*)\\}" val
            )
          ) (lib.attrValues headers)
        );

      agyPluginFiles = lib.concatMapAttrs (
        name: server:
        let
          envVars = extractEnvVars (server.headers or { });
          serverEntry =
            lib.hm.mcp.transformMcpServer {
              inherit server;
              exclude = [
                "description"
                "enabled"
              ];
            }
            // lib.optionalAttrs (envVars != [ ]) {
              variables = map (v: {
                name = v;
                title = v;
                description = "Credential for ${name} MCP server";
              }) envVars;
            };
          pluginDir = pkgs.linkFarm "agy-mcp-plugin-${name}" [
            {
              name = "plugin.json";
              path = jsonFormat.generate "agy-mcp-plugin-${name}-plugin.json" {
                "$schema" = "https://antigravity.google/schemas/v1/plugin.json";
                name = "mcp-${name}";
                version = "1.0.0";
                description = server.description or "MCP server ${name}";
              };
            }
            {
              name = "mcp_config.json";
              path = jsonFormat.generate "agy-mcp-plugin-${name}-mcp-config.json" {
                mcpServers.${name} = serverEntry;
              };
            }
          ];
        in
        {
          ".gemini/config/plugins/mcp-${name}" = {
            source = pluginDir;
            force = true;
          };
        }
      ) servers;
    in
    {
      config = lib.mkIf (servers != { }) {
        programs.mcp.enable = true;

        programs.claude-code = {
          enable = true;
          package = null;
          configDir = "${config.home.homeDirectory}/.claude";
          enableMcpIntegration = true;
        };

        home.file = agyPluginFiles;
      };
    };
}
