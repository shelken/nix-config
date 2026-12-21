{ myvars, secretVars, ... }:
{
  uci.packages = [ "luci-proto-wireguard" ];

  uci.settings = {
    network = {
      wg_remote = {
        _type = "interface";
        addresses = [ "10.99.0.1/30" ];
        mtu = "1420";
        private_key = "{{ sops.wireguard.router-private-key }}";
        proto = "wireguard";
      };

      wg_remote_vps_oc_arm = {
        _type = "wireguard_wg_remote";
        allowed_ips = [
          "10.99.0.2/32"
          "10.42.0.0/16"
        ];
        description = "vps-oc-arm";
        endpoint_host = secretVars.vpsOcArmIpv6;
        endpoint_port = toString myvars.networking.remoteWireguardPort;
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

      rule = [
        {
          _type = "rule";
          dest_ip = "10.99.0.1";
          dest_port = "179";
          family = "ipv4";
          name = "Allow-WG-Remote-BGP";
          proto = "tcp";
          src = "wg_remote";
          src_ip = "10.99.0.2";
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest_ip = "10.99.0.1";
          family = "ipv4";
          name = "Allow-WG-Remote-ICMP";
          proto = "icmp";
          src = "wg_remote";
          src_ip = "10.99.0.2";
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest_ip = myvars.networking.hostAddress."router-mine".address;
          dest_port = "53";
          family = "ipv4";
          name = "Allow-WG-Remote-DNS";
          proto = [
            "tcp"
            "udp"
          ];
          src = "wg_remote";
          src_ip = [
            "10.99.0.2"
            "10.42.0.0/16"
          ];
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest = "lan";
          dest_ip = myvars.networking.hostAddress."sakamoto-k8s".address;
          dest_port = "6443";
          family = "ipv4";
          name = "Allow-WG-Remote-K3s-API";
          proto = "tcp";
          src = "wg_remote";
          src_ip = [
            "10.99.0.2"
            "10.42.0.0/16"
          ];
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest = "lan";
          dest_ip = [
            myvars.networking.hostAddress."sakamoto-k8s".address
            myvars.networking.hostAddress."homelab-1".address
            myvars.networking.hostAddress."yuuko-k8s".address
          ];
          dest_port = "4240";
          family = "ipv4";
          name = "Allow-WG-Remote-Cilium-Health";
          proto = "tcp";
          src = "wg_remote";
          src_ip = "10.99.0.2";
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest = "lan";
          dest_ip = [
            myvars.networking.hostAddress."sakamoto-k8s".address
            myvars.networking.hostAddress."homelab-1".address
            myvars.networking.hostAddress."yuuko-k8s".address
          ];
          family = "ipv4";
          name = "Allow-WG-Remote-Cilium-Health-ICMP";
          proto = "icmp";
          src = "wg_remote";
          src_ip = "10.99.0.2";
          target = "ACCEPT";
        }
        {
          _type = "rule";
          dest = "lan";
          dest_ip = "10.42.0.0/16";
          family = "ipv4";
          name = "Allow-WG-Remote-PodCIDR";
          proto = "all";
          src = "wg_remote";
          target = "ACCEPT";
        }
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
          pinghosts = "10.99.0.2";
          pingperiod = "30s";
          pingsize = "standard";
          reset_failure_timer = "1";
        }
      ];
    };
  };
}
