{ lib, myvars, ... }:
{
  uci.settings.firewall = {
    zone = [
      {
        _type = "zone";
        forward = "ACCEPT";
        input = "ACCEPT";
        masq_allow_invalid = "1";
        name = "zt";
        network = [ "zt" ];
        output = "ACCEPT";
      }
    ];

    forwarding = [
      {
        _type = "forwarding";
        dest = "zt";
        src = "lan";
      }
      {
        _type = "forwarding";
        dest = "lan";
        src = "zt";
      }
      {
        _type = "forwarding";
        dest = "iot";
        src = "zt";
      }
    ];

    rule = lib.mkOrder 200 [
      {
        _type = "rule";
        dest_port = "9993";
        enabled = "0";
        name = "open-port";
        src = "wan";
        target = "ACCEPT";
      }
      {
        _type = "rule";
        dest = "lan";
        dest_port = "9993";
        enabled = "0";
        name = "zt-9993";
        proto = [
          "tcp"
          "udp"
        ];
        src = "wan";
        target = "ACCEPT";
      }
      {
        _type = "rule";
        dest = "lan";
        dest_ip = [ myvars.networking.cidrs.k8sPod ];
        enabled = "0";
        name = "Allow-K8s-Pod-Zt-to-Lan";
        src = "zt";
        target = "ACCEPT";
      }
    ];
  };
}
