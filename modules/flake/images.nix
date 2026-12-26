{
  self,
  inputs,
  lib,
  mylib,
  myvars,
  secretVars,
  ...
}:
let
  specialArgs = {
    inherit
      inputs
      self
      mylib
      myvars
      secretVars
      ;
  };
in
{
  perSystem =
    { system, ... }:
    lib.optionalAttrs (lib.hasSuffix "-linux" system) (
      let
        isAarch64 = lib.hasPrefix "aarch64-" system;
        vmSystem = mylib.nixosSystem {
          inherit
            inputs
            mylib
            myvars
            specialArgs
            system
            ;
          withHomeManager = false;
          nixos-modules = [
            self.modules.nixos.core
            self.modules.nixos.server-minimal
            self.modules.nixos.qemu-guest
            {
              boot.kernelParams = [
                "console=tty1"
                (if isAarch64 then "console=ttyAMA0,115200" else "console=ttyS0,115200")
              ];
              system.stateVersion = "26.05";
            }
          ];
        };
      in
      {
        packages.vm-image = vmSystem.config.system.build.images.qemu-efi;
      }
    );
}
