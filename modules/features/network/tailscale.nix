{ config, ... }:
{
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.tailscale ];

  flake.modules.nixos.tailscale = {
    networking.firewall = {
      trustedInterfaces = [ "tailscale0" ];
      checkReversePath = "loose";
    };

    services.tailscale = {
      enable = true;
      useRoutingFeatures = "client";
      openFirewall = true;
      extraSetFlags = [
        "--accept-routes"
        "--accept-dns=false"
      ];
    };
  };
}
