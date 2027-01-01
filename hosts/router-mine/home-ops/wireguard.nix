{
  lib,
  myvars,
  secretVars,
  ...
}:
let
  net = myvars.networking;
  wg = net.remote.wireguard;
  ip = name: net.hostAddress.${name}.address;
  routerWgIp = wg.routerIP;
  remoteNodeIp = wg.nodeIP;
  podCidr = net.cidrs.k8sPod;
  remoteSources = [
    remoteNodeIp
    podCidr
  ];
  homeK8sNodes = map ip (builtins.attrNames net.homeK8s.nodes);

  mkRule =
    attrs:
    {
      _type = "rule";
      family = "ipv4";
      src = "wg_remote";
      target = "ACCEPT";
    }
    // attrs;
in
{
  uci.packages = [ "luci-proto-wireguard" ];

  uci.settings = {
    network = {
      wg_remote = {
        _type = "interface";
        addresses = [ "${routerWgIp}/${toString wg.prefixLength}" ];
        mtu = "1420";
        private_key = "{{ sops.wireguard.router-private-key }}";
        proto = "wireguard";
      };

      wg_remote_vps_oc_arm = {
        _type = "wireguard_wg_remote";
        allowed_ips = [
          "${remoteNodeIp}/32"
          podCidr
        ];
        description = "vps-oc-arm";
        endpoint_host = secretVars.vpsOcArmIpv6;
        endpoint_port = toString wg.port;
        persistent_keepalive = "25";
        public_key = "{{ sops.wireguard.remote-public-key }}";
        route_allowed_ips = "0";
      };
    };

    firewall = {
      zone = [
        {
          _type = "zone";
          forward = "REJECT";
          input = "REJECT";
          name = "wg_remote";
          network = [ "wg_remote" ];
          output = "ACCEPT";
        }
      ];

      forwarding = [
        {
          _type = "forwarding";
          dest = "wg_remote";
          src = "lan";
        }
      ];

      nat = [
        {
          _type = "nat";
          dest_ip = remoteNodeIp;
          family = "ipv4";
          name = "SNAT-HK1Box-WG-Probe";
          proto = "icmp";
          snat_ip = routerWgIp;
          src = "wg_remote";
          src_ip = ip "hk1box";
          target = "SNAT";
        }
      ];

      rule = lib.mkOrder 400 [
        (mkRule {
          name = "Allow-WG-Remote-BGP";
          src_ip = remoteNodeIp;
          dest_ip = routerWgIp;
          proto = "tcp";
          dest_port = "179";
        })
        (mkRule {
          name = "Allow-WG-Remote-ICMP";
          src_ip = remoteNodeIp;
          dest_ip = routerWgIp;
          proto = "icmp";
        })
        (mkRule {
          name = "Allow-WG-Remote-DNS";
          src_ip = remoteSources;
          dest_ip = ip "router-mine";
          proto = [
            "tcp"
            "udp"
          ];
          dest_port = "53";
        })
        (mkRule {
          name = "Allow-WG-Remote-K3s-API";
          dest = "lan";
          src_ip = remoteSources;
          dest_ip = [ net.k8sApiVip ] ++ homeK8sNodes;
          proto = "tcp";
          dest_port = "6443";
        })
        (mkRule {
          name = "Allow-WG-Remote-Cilium-Health";
          dest = "lan";
          src_ip = remoteNodeIp;
          dest_ip = homeK8sNodes;
          proto = "tcp";
          dest_port = "4240";
        })
        (mkRule {
          name = "Allow-WG-Remote-Cilium-Health-ICMP";
          dest = "lan";
          src_ip = remoteNodeIp;
          dest_ip = homeK8sNodes;
          proto = "icmp";
        })
        (mkRule {
          name = "Allow-WG-Remote-PodCIDR";
          dest = "lan";
          dest_ip = podCidr;
          proto = "all";
        })
      ];
    };

    watchcat = {
      watchcat = [
        {
          _type = "watchcat";
          addressfamily = "ipv4";
          enabled = "1";
          interface = "wg_remote";
          mode = "restart_iface";
          period = "3m";
          pinghosts = remoteNodeIp;
          pingperiod = "30s";
          pingsize = "standard";
          reset_failure_timer = "1";
        }
      ];
    };
  };
}
