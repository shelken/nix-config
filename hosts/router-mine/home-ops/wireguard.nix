{ myvars, ... }:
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
        endpoint_host = "{{ sops.wireguard.remote-endpoint }}";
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
          forward = "ACCEPT";
          input = "ACCEPT";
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
        {
          _type = "forwarding";
          dest = "lan";
          src = "wg_remote";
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
