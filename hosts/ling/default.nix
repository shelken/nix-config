{ self, ... }:
let
  hostname = "lingmac";
in
{
  imports = [ self.modules.darwin.desktop ];

  networking.hostName = hostname;
  networking.computerName = hostname;
  system.defaults.smb.NetBIOSName = hostname;
  shelken = { };
}
