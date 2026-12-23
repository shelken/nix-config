{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.nix-access-tokens ];

  # github: fetcher 拉私有 secrets 输入时由 nix 本体用 access-tokens 鉴权，不再 exec git
  # 走 credential helper。token 复用 gh-auth 的 cli-token，但配置归 nix 所有：
  # 谁消费谁声明（ADR 0013），故在此独立声明 sops 依赖，不寄生在 gh 模块。
  flake.modules.homeManager.nix-access-tokens =
    {
      config,
      lib,
      ...
    }:
    {
      config = lib.mkIf config.shelken.secrets.enable {
        sops.secrets."github/cli-token" = { };
        sops.templates."nix-access-tokens.conf" = {
          path = "${config.home.homeDirectory}/.config/nix/access-tokens.conf";
          content = "access-tokens = github.com=${config.sops.placeholder."github/cli-token"}\n";
          mode = "0600";
        };
        home.file.".config/nix/nix.conf".text = lib.mkAfter "!include access-tokens.conf\n";
      };
    };
}
