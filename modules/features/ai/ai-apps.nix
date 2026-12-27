{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai-apps ];

  flake.modules.darwin.ai-apps.homebrew = {
    casks = [
      "antigravity"
      "alma"
    ];
  };

  flake.modules.homeManager.ai-apps =
    {
      config,
      lib,
      ...
    }:
    let
      servers = config.programs.mcp.servers;
      hostInstructions = config.shelken.dev.ai.instructions.host;
    in
    lib.mkMerge [
      {
        home.file = {
          ".claude/CLAUDE.md" = hostInstructions;
          ".gemini/GEMINI.md" = hostInstructions;
        };
        home.shellAliases.magpie = "/Applications/magpie.app/Contents/MacOS/magpie";
        shelken.secrets.wrappers = [
          "agy"
          "claude"
        ];
        shelken.secrets.wrapperEnv = {
          agy.AGENT_HARNESS = "agy";
          claude.AGENT_HARNESS = "claude";
        };
        programs.mise.globalConfig.tools = {
          # renovate: datasource=github-releases depName=google-antigravity/antigravity-cli
          antigravity-cli = "1.5.30";
          # renovate: datasource=npm depName=@anthropic-ai/claude-code
          claude-code = "2.1.346";
        };
      }
      (lib.mkIf (servers != { }) {
        programs.mcp.enable = true;

        programs.claude-code = {
          enable = true;
          package = null;
          configDir = "${config.home.homeDirectory}/.claude";
          enableMcpIntegration = true;
        };
      })
    ];
}
