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
    services.openssh.ports = lib.mkDefault [
      22
      60223
    ];
  };
}
