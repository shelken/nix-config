{
  config,
  lib,
  self,
  ...
}:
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
    layout = "btrfs";
    boot = "uefi";
  };
  shelken.impermanence.enable = true;

  boot.loader = {
    systemd-boot.configurationLimit = 4;
    efi.canTouchEfiVariables = false;
  };

  boot.kernelParams = [ "console=ttyAMA0" ];

  shelken.comin.exporterListenAddress = config.shelken.k3sRemoteAgent.nodeIP;

  systemd.services.comin = {
    after = [ config.shelken.k3sRemoteAgent.tunnelUnit ];
    wants = [ config.shelken.k3sRemoteAgent.tunnelUnit ];
  };

  networking = {
    useDHCP = true;
    timeServers = lib.mkForce [
      "time.cloudflare.com"
      "ntp.ubuntu.com"
    ];
  };

  system.stateVersion = "26.05";
}
