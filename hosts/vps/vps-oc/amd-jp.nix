{ lib, self, ... }:
let
  btrfsOpts = [
    "compress=zstd"
    "noatime"
  ];
in
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.zram
  ];

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
      options = [ "subvol=@root" ] ++ btrfsOpts;
      autoResize = true;
    };
    "/home" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
      options = [ "subvol=@home" ] ++ btrfsOpts;
    };
    "/nix" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
      options = [ "subvol=@nix" ] ++ btrfsOpts;
    };
    "/var/log" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
      options = [ "subvol=@log" ] ++ btrfsOpts;
    };
    "/persist" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "btrfs";
      options = [ "subvol=@persist" ] ++ btrfsOpts;
      neededForBoot = true;
    };
    "/boot" = {
      device = "/dev/disk/by-label/ESP";
      fsType = "vfat";
      options = [ "umask=0077" ];
    };
  };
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
