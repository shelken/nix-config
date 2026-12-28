{ lib, self, ... }:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.zram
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
    useDHCP = true;
    timeServers = lib.mkForce [
      "time.cloudflare.com"
      "ntp.ubuntu.com"
    ];
  };

  system.stateVersion = "26.05";
}
