{ lib }:
let
  prefixLength = 24;
  vpsSshPort = 60223;
  k8sApiVip = "192.168.6.90";
  k3sServers = [
    "sakamoto-k8s"
    "homelab-1"
    "yuuko-k8s"
  ];

  groups = {
    workstations = {
      user = "shelken";
      hosts = {
        yuuko = "192.168.6.11";
        sakamoto = "192.168.6.144";
        mio = "192.168.6.248";
      };
    };

    homelab = {
      user = "shelken";
      hosts = {
        sakamoto-k8s = "192.168.6.80";
        homelab-1 = "192.168.6.110";
        yuuko-k8s = "192.168.6.81";
      };
    };

    infra = {
      user = "root";
      hosts = {
        hk1box = {
          address = "192.168.6.3";
          interface = "eth0";
        };
        pve = "192.168.6.213";
        router-home = "192.168.0.1";
        router-mine = "192.168.6.1";
        router-old = "192.168.8.1";
        vps-cc-ts = {
          address = "100.97.2.1";
          port = vpsSshPort;
        };
      };
    };
  };

  normalizeHost =
    groupDefaults: entry:
    let
      hostConf = if builtins.isString entry then { address = entry; } else entry;
    in
    {
      inherit prefixLength;
      port = 22;
      user = "root";
    }
    // groupDefaults
    // hostConf;

  hostAddress = lib.pipe groups [
    (lib.mapAttrsToList (
      _: group:
      let
        groupDefaults = builtins.removeAttrs group [ "hosts" ];
      in
      lib.mapAttrs (_: entry: normalizeHost groupDefaults entry) group.hosts
    ))
    (lib.foldl' (acc: hosts: acc // hosts) { })
  ];
  bgp = {
    routerAsn = 64513;
    k8sAsn = 64514;
    hk1boxAsn = 64515;
  };

  cidrs = {
    lan = "192.168.6.0/24";
    iot = "192.168.10.0/24";
    k8sLb = "192.168.69.0/24";
    k8sPod = "10.42.0.0/16";
    k8sService = "10.43.0.0/16";
    remoteWg = "10.99.0.0/30";
  };

  homeK8s = {
    apiVip = k8sApiVip;
    nodes = {
      sakamoto-k8s = "10.42.0.0/24";
      homelab-1 = "10.42.1.0/24";
      yuuko-k8s = "10.42.5.0/24";
    };
  };

  remote = {
    transport = "ts";
    podCidr = "10.42.2.0/24";
    wireguard = {
      port = 27419;
      cidr = cidrs.remoteWg;
      prefixLength = 30;
      routerIP = "10.99.0.1";
      nodeIP = "10.99.0.2";
    };
    tailscale = {
      routerIP = "100.97.3.185";
      nodeIP = "100.97.2.2";
    };
  };
in
{
  inherit
    prefixLength
    vpsSshPort
    k8sApiVip
    k3sServers
    hostAddress
    bgp
    cidrs
    homeK8s
    remote
    ;

  ssh = {
    extraConfig = lib.concatStringsSep "\n\n" (
      lib.mapAttrsToList (
        host: conf:
        lib.concatLines (
          [
            "Host ${host}"
            "  HostName ${conf.address}"
            "  Port ${toString conf.port}"
            "  User ${conf.user}"
          ]
          ++ lib.optional (conf ? proxyJump) "  ProxyJump ${conf.proxyJump}"
        )
      ) hostAddress
    );
  };
}
