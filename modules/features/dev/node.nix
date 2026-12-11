{ config, ... }:
{
  flake.modules.homeManager.tui.imports = [ config.flake.modules.homeManager.node ];

  flake.modules.homeManager.node =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      pathExtra = ''export PATH="$PATH:$HOME/.cache/.bun/bin:$HOME/.npm-global/bin"'';
    in
    {
      programs.zsh.envExtra = lib.mkIf config.programs.zsh.enable pathExtra;
      programs.bash.bashrcExtra = lib.mkIf config.programs.bash.enable pathExtra;

      home.packages = [ pkgs.pnpm ];
      xdg.configFile."npm/base.npmrc".text = lib.generators.toKeyValue { } {
        prefix = "\${HOME}/.npm-global";
        min-release-age = 3;
        fetch-timeout = 15000;
        fetch-retries = 1;
        fetch-retry-mintimeout = 500;
        fetch-retry-maxtimeout = 2000;
        maxsockets = 15;
      };

      home.sessionVariables = {
        NPM_CONFIG_GLOBALCONFIG = "${config.xdg.configHome}/npm/base.npmrc";
        BUN_CONFIG_HTTP_IDLE_TIMEOUT = "5";
        BUN_CONFIG_HTTP_RETRY_COUNT = "1";
      };
    };
}
