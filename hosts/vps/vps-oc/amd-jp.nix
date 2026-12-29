{
  lib,
  mylib,
  self,
  ...
}:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.zram
  ];

  fileSystems = mylib.btrfsLayout.labelFileSystems;
  boot.growPartition = true;
  shelken.impermanence.enable = true;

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
