{ config, inputs, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.sops ];

  flake.modules.nixos.sops =
    {
      config,
      lib,
      options,
      ...
    }:
    let
      impermanenceEnabled = (options ? shelken.impermanence) && config.shelken.impermanence.enable;
    in
    {
      imports = [ inputs.sops-nix.nixosModules.sops ];

      sops.age = {
        keyFile = lib.mkMerge [
          (lib.mkDefault "/var/lib/sops-nix/key.txt")
          (lib.mkIf impermanenceEnabled (
            lib.mkOverride 900 "${config.shelken.impermanence.rootDir}/var/lib/sops-nix/key.txt"
          ))
        ];
        sshKeyPaths = lib.mkForce [ ];
      };
      sops.gnupg.sshKeyPaths = lib.mkForce [ ];
    };
}
