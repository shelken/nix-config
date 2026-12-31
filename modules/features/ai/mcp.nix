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
          extraTransforms = [
            (
              s:
              s
              // lib.optionalAttrs (s ? timeout && s.timeout != null) {
                timeout = s.timeout * 1.0 / 1000;
              }
            )
          ];
        }
      ) servers;

      ompServers = lib.mapAttrs (
        _: server:
        lib.hm.mcp.transformMcpServer {
          inherit server;
          extraTransforms = [ lib.hm.mcp.addType ];
          exclude = [ "description" ];
        }
      ) servers;
    in
    {
      config = lib.mkIf (servers != { }) {
        assertions = lib.mapAttrsToList (name: server: {
          assertion = (server.timeout or null) == null || server.timeout >= 1000;
          message = "programs.mcp.servers.${name}.timeout 必须 >= 1000 毫秒：Claude Code 下限 1000，pi 要求 > 0，omp 的 0 表示禁用超时";
        }) servers;

        programs.mcp.enable = true;

        shelken.dev.sandbox.hostOnlyFiles = {
          ".pi/agent/mcp.json" = "当前 MCP 服务器依赖宿主本地运行时，沙箱内不投影";
          ".omp/agent/mcp.json" = "当前 MCP 服务器依赖宿主本地运行时，沙箱内不投影";
        };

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

}
