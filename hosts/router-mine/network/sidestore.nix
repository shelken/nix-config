{
  uci.files = [
    {
      path = "/etc/sidestore.nft";
      keep = true;
      content = ''
        table ip sidestore
        flush table ip sidestore

        table ip sidestore {
          chain prerouting {
            type filter hook prerouting priority -350; policy accept;
            ip daddr 10.7.0.1 counter ip daddr set ip saddr ip saddr set 10.7.0.1 notrack
          }
        }
      '';
    }
  ];

  uci.settings.firewall.sidestore = {
    _type = "include";
    type = "nftables";
    path = "/etc/sidestore.nft";
    position = "ruleset-prepend";
  };
}
