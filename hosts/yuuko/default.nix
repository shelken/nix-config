{ self, ... }:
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
    node-exporter
  ];

  shelken = {
    secrets.enable = true;
    limaHost.node = "yuuko-k8s";
  };
}
