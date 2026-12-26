{ self, ... }:
let
  hostname = "yuuko";
in
{
  imports = with self.modules.darwin; [
    desktop
    homelab
    dev-base
    disable-spotlight
    ai
    lm-studio
    gh-auth
    nix-access-tokens
  ];

  networking.hostName = hostname;
  networking.computerName = hostname;
  system.defaults.smb.NetBIOSName = hostname;
  shelken = {
    secrets.enable = true;
    limaHost.node = "yuuko-k8s";
  };
  homebrew.onActivation.autoUpdate = true;
}
