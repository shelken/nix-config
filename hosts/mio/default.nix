{ self, ... }:
{
  imports = [
    self.modules.darwin.workstation
    self.modules.darwin.github-profile
    self.modules.darwin.nix-niks3
    self.modules.darwin.time-machine
    self.modules.darwin.dnscontrol
    self.modules.darwin.openwrt
  ];

  shelken.secrets.enable = true;
}
