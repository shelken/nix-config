{ config, self, ... }:
{
  imports = [
    self.modules.nixos.vps
    self.modules.nixos.disko
    self.modules.nixos.hysteria2
    self.modules.nixos.k3s-remote-agent
    self.modules.nixos.comin
  ];

  shelken.tailscale.acceptRoutes = false;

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

  shelken.comin.exporterListenAddress = config.shelken.k3sRemoteAgent.nodeIP;

  systemd.services.comin = {
    after = [ "wireguard-wg0.service" ];
    wants = [ "wireguard-wg0.service" ];
  };

  networking = {
    hostName = "vps-oc-arm";
    nftables.enable = true;
    useDHCP = true;
  };

  system.stateVersion = "26.05";
}
