{ config, lib, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.vps = {
    imports = [
      nixos.server
      nixos.tailscale
    ];

    shelken.tailscale.authTags = [ "tag:vps" ];
    services.openssh = {
      ports = [ 60223 ];
      openFirewall = lib.mkForce false;
    };
  };
}
