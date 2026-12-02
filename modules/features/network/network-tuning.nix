{ config, ... }:
{
  flake.modules.nixos.k8s.imports = [ config.flake.modules.nixos.network-tuning ];
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.network-tuning ];

  flake.modules.nixos.network-tuning = {
    boot.kernel.sysctl = {
      "fs.inotify.max_user_instances" = 8192;
      "fs.inotify.max_user_watches" = 1048576;
      "net.core.rmem_max" = 67108864;
      "net.core.wmem_max" = 67108864;
      "net.ipv4.tcp_rmem" = "4096 87380 33554432";
      "net.ipv4.tcp_wmem" = "4096 65536 33554432";
      "net.ipv4.tcp_mtu_probing" = 1;
    };
  };
}
