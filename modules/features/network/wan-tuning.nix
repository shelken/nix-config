{ config, ... }:
{
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.wan-tuning ];

  flake.modules.nixos.wan-tuning =
    { lib, ... }:
    {
      boot.kernel.sysctl."net.ipv4.tcp_fastopen" = 3;
      networking.timeServers = lib.mkForce [
        "time.cloudflare.com"
        "ntp.ubuntu.com"
      ];
    };
}
