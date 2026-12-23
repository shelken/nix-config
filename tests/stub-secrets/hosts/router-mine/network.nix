{
  lanMac = "02:00:00:00:00:01";
  usernetMac = "02:00:00:00:00:02";
  dhcpMacs = {
    pve = "02:00:00:00:01:01";
    mio-1 = "02:00:00:00:01:02";
    mio-2 = "02:00:00:00:01:03";
    k2p-mine = "02:00:00:00:01:04";
    mercury-1 = "02:00:00:00:01:05";
    yuuko-wifi = "02:00:00:00:01:06";
    yuuko = "02:00:00:00:01:07";
    sakamoto = "02:00:00:00:01:08";
    quest2 = "02:00:00:00:01:09";
    shelken6s = "02:00:00:00:01:0a";
  };
  interface = "eth0";
  ipv4 = {
    address = "192.0.2.1";
    prefixLength = 24;
    gateway = "192.0.2.254";
  };
  ipv6 = {
    prefixLength = 64;
    addresses = [ "2001:db8::1" ];
    gateway = "fe80::1";
  };
}
