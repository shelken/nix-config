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
    networking.nftables = {
      enable = true;
      flushRuleset = false;
    };
    services.openssh = {
      ports = [ 60223 ];
      openFirewall = lib.mkForce false;
    };
  };
}
