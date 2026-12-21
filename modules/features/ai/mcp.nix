{ config, ... }:
{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.mcp-options ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.mcp-options ];

  flake.modules.homeManager.mcp-options =
    { lib, ... }:
    let
      inherit (lib) mkOption types;
      serverType = types.submodule {
        options = {
          url = mkOption {
            type = types.str;
            description = "Streamable HTTP MCP 端点 URL";
          };
          bearerTokenEnvVar = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "承载 Bearer Token 的环境变量名（由 sec-run 或宿主变量存储提供，不落明文）";
          };
          description = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = "服务用途的一句话说明（用于 pi 系统提示与 agy plugin 元信息）";
          };
        };
      };
    in
    {
      options.shelken.dev.ai.mcpServers = mkOption {
        type = types.attrsOf serverType;
        default = { };
        description = "跨宿主（pi / omp / claude / codex / agy）统一声明的 Streamable HTTP MCP 服务器";
      };
    };

  flake.modules.homeManager.ai =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      servers = config.shelken.dev.ai.mcpServers;
      jsonFormat = pkgs.formats.json { };

      authHeader =
        s:
        lib.optionalAttrs (s.bearerTokenEnvVar != null) {
          headers.Authorization = "Bearer \${${s.bearerTokenEnvVar}}";
        };

      piMcpFile = jsonFormat.generate "pi-mcp.json" {
        "$schema" = "https://pi.dev/schemas/mcp.schema.json";
        mcpServers = lib.mapAttrs (
          _: s:
          {
            inherit (s) url;
          }
          // authHeader s
          // lib.optionalAttrs (s.description != null) { inherit (s) description; }
        ) servers;
      };

      ompMcpFile = jsonFormat.generate "omp-mcp.json" {
        "$schema" =
          "https://raw.githubusercontent.com/can1357/oh-my-pi/main/packages/coding-agent/src/config/mcp-schema.json";
        mcpServers = lib.mapAttrs (
          _: s:
          {
            type = "http";
            inherit (s) url;
          }
          // authHeader s
        ) servers;
      };

      claudeDesired = builtins.toJSON (
        lib.mapAttrs (
          _: s:
          {
            type = "http";
            inherit (s) url;
          }
          // authHeader s
        ) servers
      );

      codexDesired = builtins.toJSON (
        lib.mapAttrs (
          _: s:
          {
            inherit (s) url;
          }
          // lib.optionalAttrs (s.bearerTokenEnvVar != null) {
            bearer_token_env_var = s.bearerTokenEnvVar;
          }
        ) servers
      );

      agyPluginFiles = lib.concatMapAttrs (
        name: s:
        let
          pluginJson = jsonFormat.generate "agy-mcp-plugin-${name}-plugin.json" {
            name = "mcp-${name}";
            version = "1.0.0";
            description = if s.description != null then s.description else "MCP server ${name}";
          };
          mcpConfigJson = jsonFormat.generate "agy-mcp-plugin-${name}-mcp-config.json" {
            mcpServers.${name} = {
              inherit (s) url;
            }
            // authHeader s
            // lib.optionalAttrs (s.bearerTokenEnvVar != null) {
              variables = [
                {
                  name = s.bearerTokenEnvVar;
                  title = s.bearerTokenEnvVar;
                  description = "Bearer token for ${name} MCP server";
                }
              ];
            };
          };
          pluginDir = pkgs.runCommand "agy-mcp-plugin-${name}" { } ''
            mkdir -p "$out"
            cp ${pluginJson} "$out/plugin.json"
            cp ${mcpConfigJson} "$out/mcp_config.json"
          '';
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
        home.file = {
          ".pi/agent/mcp.json".source = piMcpFile;
          ".omp/agent/mcp.json".source = ompMcpFile;
        }
        // agyPluginFiles;

        home.activation.syncClaudeMcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          f="${config.home.homeDirectory}/.claude.json"
          if [ -f "$f" ]; then
            ${pkgs.python3}/bin/python3 - "$f" ${lib.escapeShellArg claudeDesired} <<'PY'
          import json, os, stat, sys, tempfile

          path, desired = sys.argv[1], json.loads(sys.argv[2])
          with open(path, encoding="utf-8") as fh:
              data = json.load(fh)

          mcp = data.get("mcpServers")
          if not isinstance(mcp, dict):
              mcp = {}
          updated = dict(mcp)
          updated.update(desired)
          if updated == mcp and "mcpServers" in data:
              sys.exit(0)

          data["mcpServers"] = updated
          mode = stat.S_IMODE(os.stat(path).st_mode)
          fd, tmp = tempfile.mkstemp(prefix=".claude.json.", dir=os.path.dirname(path))
          try:
              with os.fdopen(fd, "w", encoding="utf-8") as out:
                  json.dump(data, out, ensure_ascii=False, indent=2)
                  out.write("\n")
              os.chmod(tmp, mode)
              os.replace(tmp, path)
          except Exception:
              if os.path.exists(tmp):
                  os.unlink(tmp)
              raise
          PY
          fi
        '';

        home.activation.syncCodexMcp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          f="${config.home.homeDirectory}/.codex/config.toml"
          if [ -f "$f" ]; then
            ${pkgs.python3}/bin/python3 - "$f" ${lib.escapeShellArg codexDesired} <<'PY'
          import json, os, re, stat, sys, tempfile, tomllib

          path, desired = sys.argv[1], json.loads(sys.argv[2])
          with open(path, encoding="utf-8") as fh:
              original = fh.read()

          text = original
          for name, cfg in desired.items():
              lines = [f"[mcp_servers.{name}]", f"url = {json.dumps(cfg['url'])}"]
              if "bearer_token_env_var" in cfg:
                  lines.append(f"bearer_token_env_var = {json.dumps(cfg['bearer_token_env_var'])}")
              block = "\n".join(lines) + "\n"
              pat = re.compile(rf"(?ms)^\[mcp_servers\.{re.escape(name)}\]\n.*?(?=^\[|\Z)")
              if pat.search(text):
                  text = pat.sub(lambda m: block + ("\n" if m.end() < len(text) else ""), text, count=1)
              else:
                  text = (text.rstrip("\n") + "\n\n" + block) if text.strip() else block

          if text == original:
              sys.exit(0)

          tomllib.loads(text)
          mode = stat.S_IMODE(os.stat(path).st_mode)
          fd, tmp = tempfile.mkstemp(prefix=".config.toml.", dir=os.path.dirname(path))
          try:
              with os.fdopen(fd, "w", encoding="utf-8") as out:
                  out.write(text)
              os.chmod(tmp, mode)
              os.replace(tmp, path)
          except Exception:
              if os.path.exists(tmp):
                  os.unlink(tmp)
              raise
          PY
          fi
        '';
      };
    };
}
