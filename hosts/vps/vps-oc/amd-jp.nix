{ inputs, self, ... }:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.sops
    self.modules.nixos.hysteria2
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
    useDHCP = true;
  };

  sops.defaultSopsFile = inputs.secrets + "/sops/secrets/hosts/vps-oc-amd.yaml";

  system.stateVersion = "26.05";
}
