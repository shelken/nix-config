{ config, ... }:
{
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.zram ];

  flake.modules.nixos.zram = {
    zramSwap.enable = true;
  };
}
