{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.server = {
    imports = [ nixos.core ];

    boot.kernelModules = [
      "sch_fq"
      "tcp_bbr"
    ];

    boot.kernel.sysctl = {
      "fs.inotify.max_user_watches" = 1048576;
      "net.core.rmem_max" = 67108864;
      "net.core.wmem_max" = 67108864;
      "net.ipv4.tcp_rmem" = "4096 87380 33554432";
      "net.ipv4.tcp_wmem" = "4096 65536 33554432";
      "net.ipv4.tcp_mtu_probing" = 1;
      "net.core.default_qdisc" = "fq";
      "net.ipv4.tcp_congestion_control" = "bbr";
    };

    services.journald.settings.Journal.SystemMaxUse = "2G";
  };
}
