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
      ...
    }:
    let
      servers = config.programs.mcp.servers;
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
      };
    };
}
