{ self, ... }:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.disko
  ];

  shelken.disko = {
    device = "/dev/sda";
    layout = "ext4";
    boot = "uefi";
  };

  boot.loader = {
    systemd-boot = {
      enable = true;
      configurationLimit = 4;
    };
    efi.canTouchEfiVariables = false;
  };

  boot.kernelParams = [ "console=ttyAMA0" ];

  networking = {
    hostName = "vps-oc-arm";
    useDHCP = true;
  };

  system.stateVersion = "26.05";
}
