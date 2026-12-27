{ config, ... }:
{
  flake.modules.darwin.dev-base.imports = [ config.flake.modules.darwin.node ];

  flake.modules.homeManager.node =
    {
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

      shelken.dev.tools = {
        node.package = "nodejs";
        # renovate: datasource=github-releases depName=oven-sh/bun
        bun.mise = "1.4.5";
        # EXTERNAL: TOFIX: Bun 复用过期的 DNS 记录会使 msb 跳过密钥替换，升级到包含 superradcompany/microsandbox#2313 的版本后移除
        bun.sandboxEnv.BUN_CONFIG_DNS_TIME_TO_LIVE_SECONDS = "0";
      };
    };
}
