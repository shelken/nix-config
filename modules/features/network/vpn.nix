{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.vpn ];

  flake.modules.darwin.vpn.homebrew.casks = [
    "tailscale-app"
    "zerotier-one"
  ];
}
