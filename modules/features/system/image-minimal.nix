{ config, lib, ... }:
{
  flake.modules.nixos.image-minimal = {
    imports = [
      config.flake.modules.nixos.core
      config.flake.modules.nixos.server-minimal
    ];

    home-manager.users = lib.mkForce { };
  };
}
