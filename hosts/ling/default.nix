{ self, ... }:
{
  imports = [ self.modules.darwin.desktop ];

  networking.hostName = "lingmac";
  shelken = { };
}
