{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.vps =
    {
      config,
      lib,
      myvars,
      ...
    }:
    {
      imports = [
        nixos.server
        nixos.tailscale
      ];

      assertions = [
        {
          assertion = !config.networking.nftables.flushRuleset;
          message = "vps: 不得开启 nftables.flushRuleset，否则重载防火墙会清空 Tailscale、Docker 或 Cilium 自建表";
        }
      ];

      shelken.tailscale.authTags = [ "tag:vps" ];
      networking.nftables = {
        enable = true;
        flushRuleset = false;
      };
      services.openssh = {
        ports = [ myvars.networking.vpsSshPort ];
        openFirewall = lib.mkForce false;
      };

      boot.kernel.sysctl."net.ipv4.tcp_fastopen" = 3;
    };
}
