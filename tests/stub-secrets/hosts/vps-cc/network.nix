{
  lanMac = "02:00:00:00:00:01";
  usernetMac = "02:00:00:00:00:02";
  dhcpMacs = { };
  interface = "eth0";
  mtu = 1500;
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
