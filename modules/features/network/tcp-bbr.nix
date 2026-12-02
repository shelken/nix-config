{ config, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.tcp-bbr ];

  flake.modules.nixos.tcp-bbr = {
    boot.kernelModules = [ "tcp_bbr" ];
    boot.kernel.sysctl."net.ipv4.tcp_congestion_control" = "bbr";
  };
}
