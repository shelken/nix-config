{ config, ... }:
{
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.qemu-guest ];

  flake.modules.nixos.qemu-guest =
    { modulesPath, ... }:
    {
      imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
    };
}
