{
  uci.packages = [
    "kmod-wireguard"
    "wireguard-tools"
    "luci-proto-wireguard"
  ];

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
        endpoint_port = "51820";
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
  };
}
