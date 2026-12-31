{
  config,
  lib,
  self,
  inputs,
  mylib,
  myvars,
  ...
}:
let
  net = import (inputs.secrets + "/hosts/vps-cc/network.nix");
in
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.zram
    self.modules.nixos.hysteria2
    self.modules.nixos.disko
    self.modules.nixos.comin
    self.modules.nixos.docker
    ./apps
  ];

  shelken.comin.exporterListenAddress = myvars.networking.hostAddress.vps-cc-ts.address;

  shelken.hysteria2.bandwidth = {
    up = "160 mbps";
    down = "160 mbps";
  };

  shelken.disko = {
    device = "/dev/vda";
    layout = "btrfs";
    boot = "bios";
    swapSize = "4G";
  };

  networking = {
    usePredictableInterfaceNames = false;
    timeServers = lib.mkForce [
      "time.cloudflare.com"
      "ntp.ubuntu.com"
    ];
    useDHCP = false;
    nameservers = [
      "127.0.0.1"
      "8.8.8.8"
    ];
    resolvconf.extraConfig = "resolv_conf_local_only=NO";
    firewall = {
      allowedTCPPorts = [
        443
        8666
        5444
      ];
      allowedUDPPorts = [
        443
        3478
      ];
    };
    interfaces.${net.interface} = {
      inherit (net) mtu;
      tempAddress = "disabled";
      ipv4.addresses = [
        {
          inherit (net.ipv4) address prefixLength;
        }
      ];
      ipv6.addresses = map (address: {
        inherit address;
        inherit (net.ipv6) prefixLength;
      }) net.ipv6.addresses;
    };
    defaultGateway = {
      address = net.ipv4.gateway;
      interface = net.interface;
    };
    defaultGateway6 = {
      address = net.ipv6.gateway;
      interface = net.interface;
    };
  };

  systemd.services = {
    comin = {
      after = [ config.shelken.tailscale.readyUnit ];
      wants = [ config.shelken.tailscale.readyUnit ];
      serviceConfig.RestartSec = "5s";
    };
    docker = {
      after = [ "tailscaled.service" ];
      wants = [ "tailscaled.service" ];
    };
  };
  systemd.tmpfiles.rules = [ "d /data/docker 0755 root root -" ];
  shelken.impermanence = {
    enable = true;
    directories = [ "/data/docker" ];
  };

  sops.defaultSopsFile = mylib.mkSopsFile "hosts/vps-cc.yaml";

  # 服务商的路由器会发路由通告，内核据此在网卡上再生成自动地址，并排在静态地址之前。
  # 监听通配地址的 UDP 服务（hysteria2、derp 的 STUN）回包时，内核选自动地址当源地址，
  # 客户端请求的是固定地址，收到别的源地址的回包就丢弃。关掉通告与自动配置，只留静态地址
  boot.kernel.sysctl = {
    "net.ipv6.conf.${net.interface}.accept_ra" = 0;
    "net.ipv6.conf.${net.interface}.autoconf" = 0;
  };

  system.stateVersion = "26.05";
}
