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
    home.shellAliases.magpie = "/Applications/magpie.app/Contents/MacOS/magpie";
    shelken.secrets.wrappers = [
      "agy"
      "claude"
      "codex"
    ];
    programs.mise.globalConfig.tools = {
      # renovate: datasource=github-releases depName=google-antigravity/antigravity-cli
      antigravity-cli = "1.5.30";
      # renovate: datasource=npm depName=@anthropic-ai/claude-code
      claude-code = "2.1.346";
    };
  };
}
