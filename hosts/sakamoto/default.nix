{ pkgs, self, ... }:
let
  hostname = "sakamoto";
in
{
  imports = with self.modules.darwin; [
    desktop
    homelab
    github-runner
    utm
    node-exporter
  ];

  networking.hostName = hostname;
  networking.computerName = hostname;
  system.defaults.smb.NetBIOSName = hostname;
  homebrew.onActivation.autoUpdate = true;
  shelken = {
    secrets.enable = true;
    docker.imageGc.enable = true;
    githubRunner = {
      dataDir = "/Volumes/sakamoto-ci";
      extraPackages = [
        pkgs.nodejs
        pkgs.swiftlint
      ];
      instances.tinycast = {
        repo = "shelken/tinycast";
        labels = [ "sakamoto-macos" ];
      };
    };
    limaHost = {
      node = "sakamoto-k8s";
      externalDisk = "/Volumes/sakamoto-data";
    };
  };
}
