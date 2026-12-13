{
  uci.rawUci = [
    "uci set system.@system[0].log_remote='1'"
    "uci set system.@system[0].log_ip='192.168.69.66'"
    "uci set system.@system[0].log_port='1514'"
    "uci set system.@system[0].log_proto='tcp'"
    "uci set system.@system[0].log_hostname='router-mine'"
    "uci commit system"
  ];
}
