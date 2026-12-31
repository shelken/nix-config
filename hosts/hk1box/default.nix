{
  config,
  self,
  myvars,
  ...
}:
let
  inherit (myvars.networking.hostAddress.hk1box) interface;
in
{
  imports = [
    ./base.nix
    ./disk.nix
    ./image.nix
    ./sing-box.nix
    ./ts-stage2-probe.nix
    self.modules.nixos.server
    self.modules.nixos.zram
    self.modules.nixos.cfsm-agent
    self.modules.nixos.nix-icache-system
    self.modules.nixos.comin
    self.modules.nixos.tailscale
  ];

  shelken.tailscale = {
    authTags = [ "tag:router" ];
    authSecretFile = "hosts/hk1box.yaml";
    acceptRoutes = false;
    routingFeatures = "server";
    advertiseRoutes = [
      myvars.networking.cidrs.lan
      myvars.networking.cidrs.k8sLb
    ];
    snatSubnetRoutes = true;
  };

  assertions = [
    {
      assertion = !config.networking.nftables.flushRuleset;
      message = "hk1box: 不得开启 nftables.flushRuleset，否则重载防火墙会清空 sing-box（auto_redirect）自建表";
    }
  ];

  shelken.impermanence.enable = true;

  shelken.comin.buildDelay = 3600;

  systemd.services.tailscaled = {
    after = [ "time-sync.target" ];
    wants = [ "time-sync.target" ];
  };

  networking = {
    interfaces.${interface}.tempAddress = "disabled";
    nftables = {
      enable = true;
      # 开启 flushRuleset 会在重载时清空整个规则集，连 sing-box（auto_redirect）自己建的表一起删掉，导致代理中断；
      # 关掉后 NixOS 只删除、重建它自己声明的表
      flushRuleset = false;
      tables.tailscale-singbox-bypass = {
        family = "inet";
        content = ''
          chain output {
            type route hook output priority mangle; policy accept;
            meta mark & 0x00ff0000 == 0x00080000 counter meta mark set meta mark & 0xffffdfda | 0x00002024
          }
        '';
      };
    };
    firewall = {
      trustedInterfaces = [ interface ];
    };
  };

  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.${interface}.accept_ra" = 2;
    # 单臂：进出是同一个网口，内核默认会给客户端发 ICMP 重定向，
    # 叫它们以后直接找主路由，流量就绕过了这台（也就绕过了代理）
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
    "net.ipv4.conf.${interface}.send_redirects" = 0;
  };
}
