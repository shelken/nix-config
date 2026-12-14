{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai-apps ];

  flake.modules.darwin.ai-apps.homebrew = {
    taps = [ ];
    casks = [
      "antigravity"
      "alma"
      "paseo"
    ];
  };

  flake.modules.homeManager.ai-apps = {
    home.shellAliases = {
      magpie = "/Applications/magpie.app/Contents/MacOS/magpie";
      agy = "sec-run agy";
    };
    programs.mise.globalConfig.tools = {
      # renovate: datasource=github-releases depName=google-antigravity/antigravity-cli
      antigravity-cli = "1.5.30";
      # renovate: datasource=github-releases depName=openai/codex
      codex = "0.177.4";
      # renovate: datasource=npm depName=@anthropic-ai/claude-code
      claude-code = "2.1.346";
    };
  };
}
