{ self, ... }:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.disko
    self.modules.nixos.sops
    self.modules.nixos.tailscale
    self.modules.nixos.hysteria2
    self.modules.nixos.k3s-remote-agent
  ];

  shelken.tailscale.authTags = [ "tag:vps" ];

  shelken.hysteria2.bandwidth = {
    up = "200 mbps";
    down = "200 mbps";
  };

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
