{ config, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.tcp-bbr ];

  flake.modules.nixos.tcp-bbr = {
    boot.kernelModules = [
      "sch_fq"
      "tcp_bbr"
    ];
    boot.kernel.sysctl = {
      "net.core.default_qdisc" = "fq";
      "net.ipv4.tcp_congestion_control" = "bbr";
    };
  };
}
