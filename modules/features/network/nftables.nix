{ config, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.nftables ];

  flake.modules.nixos.nftables.networking.nftables = {
    enable = true;
    flushRuleset = false;
  };
}
