{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai-apps ];

  flake.modules.darwin.ai-apps.homebrew = {
    taps = [ ];
    casks = [
      "chatgpt"
      "openusage"
      "antigravity"
      "alma"
      "t3-code@nightly"
    ];
  };

  flake.modules.homeManager.ai-apps = {
    home.shellAliases = {
      magpie = "/Applications/magpie.app/Contents/MacOS/magpie";
      agy = "sec-run agy";
    };
    programs.mise.globalConfig.tools = {
      # renovate: datasource=github-releases depName=google-antigravity/antigravity-cli
      antigravity-cli = "1.5.25";
      # renovate: datasource=github-releases depName=openai/codex
      codex = "0.174.0";
      # renovate: datasource=npm depName=@anthropic-ai/claude-code
      claude-code = "2.1.337";
    };
  };
}
