{ self, ... }:
{
  imports = [
    self.modules.nixos.vps
  ];

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "ext4";
      autoResize = true;
    };
    "/boot" = {
      device = "/dev/disk/by-label/ESP";
      fsType = "vfat";
    };
  };
  boot.growPartition = true;

  boot.loader = {
    systemd-boot = {
      enable = true;
      configurationLimit = 4;
    };
    efi.canTouchEfiVariables = false;
  };

  boot.kernelParams = [ "console=ttyS0" ];

  networking = {
    hostName = "vps-oc-amd";
    nftables = {
      enable = true;
      flushRuleset = false;
    };
    useDHCP = true;
  };

  system.stateVersion = "26.05";
}
