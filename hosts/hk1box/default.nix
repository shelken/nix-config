{
  config,
  lib,
  pkgs,
  self,
  myvars,
  ...
}:
let
  net = myvars.networking;
  inherit (net.hostAddress.hk1box) interface;
  isTs = net.remoteTransport == "ts";
  homePodCidrs = lib.attrValues net.homePodCidrs;
  tailscaleGuardCidrs = [
    net.cidrs.lan
    "192.168.10.0/24"
    net.cidrs.k8sLb
  ]
  ++ homePodCidrs;
  k8sNosnatDests = [
    net.hostAddress.router-mine.address
    net.hostAddress.sakamoto-k8s.address
    net.hostAddress.homelab-1.address
    net.hostAddress.yuuko-k8s.address
    net.k8sApiVip
    net.cidrs.k8sLb
    net.cidrs.k8sPod
  ];
in
{
  imports = [
    ./base.nix
    ./bird.nix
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
    acceptRoutes = isTs;
    routingFeatures = "server";
    advertiseRoutes = [
      net.cidrs.lan
      net.cidrs.k8sLb
    ]
    ++ lib.optionals isTs homePodCidrs;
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

  systemd.services = {
    tailscaled = {
      after = [ "time-sync.target" ];
      wants = [ "time-sync.target" ];
    };

    tailscale-route-guard = lib.mkIf isTs {
      description = "TS 模式下优先于 Tailscale table 52 保留本地与家庭路由走 main 表";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.iproute2 ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = lib.concatMapStringsSep "\n" (cidr: ''
        ip rule del pref 5260 to ${cidr} lookup main 2>/dev/null || true
        ip rule add pref 5260 to ${cidr} lookup main
      '') tailscaleGuardCidrs;
    };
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
      tables.tailscale-k8s-nosnat = {
        family = "ip";
        content = ''
          chain postrouting {
            type filter hook postrouting priority 90; policy accept;
            oifname "${interface}" ip saddr { ${net.remoteTailscale.remoteIP}, ${net.cidrs.k8sPod} } ip daddr { ${lib.concatStringsSep ", " k8sNosnatDests} } meta mark & 0x00ff0000 == 0x00040000 counter meta mark set meta mark & 0xff00ffff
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
